import Foundation
import simd

/// Finds the sets and counts the reps in a 3-axis accelerometer stream (ring, watch, iPhone).
///
/// Same steps and same numbers as `tools/sensori/tempra_sensori/conteggio.py`, which is where they are measured on
/// real workouts (docs/SENSORI-FATTIBILITA.md); `RepEngineTests` checks that the two agree.
/// The reps written in the plan never enter the count: an engine that knows the answer always looks precise.
struct MotionSample: Equatable {
    /// Seconds, on any clock that only goes forward.
    var t: Double
    /// Acceleration in g, gravity included.
    var x: Double
    var y: Double
    var z: Double
    var vector: SIMD3<Double> { SIMD3(x, y, z) }
}

enum CountConfidence: String, Codable {
    case alta, media, bassa
}

struct CountedSet: Equatable {
    /// Seconds from the first sample of the engine.
    var start: Double
    var end: Double
    /// As counted, before any personal correction.
    var reps: Int
    /// Seconds per rep.
    var period: Double
    var similarity: Double
    var periodicity: Double
    var times: [Double]
    /// Difference between counting the tops and counting the bottoms of the movement.
    var disagreement: Int
    /// How the hand was held on average, in g: enough to tell two exercises apart.
    var orientation = SIMD3<Double>.zero

    var confidence: CountConfidence {
        if similarity >= 0.93, disagreement == 0, periodicity >= 0.8 { return .alta }
        return similarity >= 0.85 && disagreement <= 1 ? .media : .bassa
    }
}

struct RepSettings {
    var smooth = 0.3            // s, moving average applied twice
    var window = 8.0            // s
    var hop = 0.5               // s
    var periodicity = 0.6       // minimum autocorrelation
    var amplitude = 0.05        // g
    var minPeriod = 1.25        // s per rep: a walking step takes about 1 s and stays out
    var maxPeriod = 6.5
    var pause = 2.5             // s between two active stretches of the same set
    var join = 6.0              // s: closer than this, two sets are one set with a pause
    var similarity = 0.6        // each rep against the median rep
    var ratio = 0.45            // its size against the median one
    var peak = 0.45             // prominence, as a share of the amplitude
    var minReps = 4
    var half = 3                // reps on each side, when there is a pause in the middle
    var minDuration = 6.0       // s
    var steps = 0.5             // autocorrelation of the magnitude at the rhythm of the steps: above it, this is walking
    var jolt = 0.1              // g: how much every step has to shake
    var stride = 1.2            // s: two steps, the slowest rhythm looked for; a rep lasts at least 1.25
}

struct RepEngine {
    static let fs = 25.0
    let settings: RepSettings
    private var x: [SIMD3<Double>] = []
    /// Samples already thrown away from the head of `x`.
    private var dropped = 0
    private(set) var origin: Double?
    private var last: MotionSample?
    private var nextWindow = 0
    private var spans: [(start: Double, end: Double)] = []
    /// The last set found: it can still go on after a pause.
    private var pending: CountedSet?
    private var previousEnd = 0.0

    init(settings: RepSettings = RepSettings()) { self.settings = settings }

    /// Seconds of signal received so far.
    var now: Double { Double(dropped + x.count) / Self.fs }

    /// Adds samples and returns the sets that have just ended (about 12 s after their last rep).
    mutating func add(_ samples: [MotionSample]) -> [CountedSet] {
        for s in samples { resample(s) }
        return advance(all: false)
    }

    /// End of the workout: returns the set still open too.
    mutating func finish() -> [CountedSet] { advance(all: true) }

    /// The set being done right now, with a provisional count.
    func current() -> CountedSet? {
        guard let span = spans.last, now - span.end <= 4, let found = analyse(span) else { return nil }
        return joined(found)
    }

    // MARK: Windows

    /// The samples of a ring are not evenly spaced: linear interpolation on a 25 Hz grid.
    private mutating func resample(_ s: MotionSample) {
        guard let t0 = origin, let l = last else {
            origin = s.t
            last = s
            x.append(s.vector)
            return
        }
        guard s.t > l.t else { return }
        while true {
            let n = Double(dropped + x.count)
            guard n <= (s.t - t0) * Self.fs + 1e-9 else { break }
            let f = min(1, max(0, (t0 + n / Self.fs - l.t) / (s.t - l.t)))
            x.append(l.vector + (s.vector - l.vector) * f)
        }
        last = s
    }

    private mutating func advance(all: Bool) -> [CountedSet] {
        var out: [CountedSet] = []
        let w = Int(settings.window * Self.fs), hop = Int(settings.hop * Self.fs), margin = Int(settings.smooth * Self.fs) + 1
        while nextWindow + w + (all ? 0 : margin) <= dropped + x.count {
            let a = nextWindow
            nextWindow += hop
            if active(a, w, margin) {
                let start = Double(a) / Self.fs + settings.window / 4, end = Double(a + w) / Self.fs - settings.window / 4
                if let l = spans.last, start - l.end <= settings.pause {
                    spans[spans.count - 1].end = end
                } else {
                    spans.append((start, end))
                }
            }
            out += ended(at: Double(a + w) / Self.fs, all: false)
        }
        if all { out += ended(at: now, all: true) }
        prune()
        return out
    }

    /// Something repeats in this window, slower than a walking step.
    private func active(_ a: Int, _ w: Int, _ margin: Int) -> Bool {
        let i = a - dropped
        let b0 = max(0, i - 2 * margin), b1 = min(x.count, i + w + 2 * margin)
        let smooth = smoothed(Array(x[b0..<b1]))
        let l = RepMath.centered(Array(smooth[(i - b0)..<(i - b0 + w)]))
        let amplitude = (l.reduce(0) { $0 + simd_length_squared($1) } / Double(l.count)).squareRoot()
        guard amplitude >= settings.amplitude else { return false }
        let axis = RepMath.axis(l)
        var p = l.map { simd_dot($0, axis) }
        let slow = RepMath.average(p, width: 3 * Self.fs)
        for k in p.indices { p[k] -= slow[k] * 0.5 }
        let mean = p.reduce(0, +) / Double(p.count)
        guard let found = RepMath.period(p.map { $0 - mean }, fs: Self.fs, max: settings.maxPeriod) else { return false }
        guard found.score >= settings.periodicity, found.seconds >= settings.minPeriod else { return false }
        return !Self.walking(Array(x[i..<min(x.count, i + w)]), settings)
    }

    /// Every step shakes the whole body: in the magnitude of the acceleration, which does not depend on how the wrist is
    /// turned, the rhythm of one step or two is there when walking and not when lifting. Raw samples at 25 Hz.
    static func walking(_ raw: [SIMD3<Double>], _ s: RepSettings = RepSettings()) -> Bool {
        let m = RepMath.detrended(RepMath.average(raw.map { simd_length($0) }, width: 3), width: fs)
        guard (m.reduce(0) { $0 + $1 * $1 } / Double(max(1, m.count))).squareRoot() >= s.jolt else { return false }
        return (RepMath.period(m, fs: fs, max: s.stride, min: 0.32)?.score ?? 0) >= s.steps
    }

    private mutating func ended(at time: Double, all: Bool) -> [CountedSet] {
        var out: [CountedSet] = []
        while let first = spans.first, all || spans.count > 1 || time - first.end > 12 {
            spans.removeFirst()
            guard let found = analyse(first) else { continue }
            previousEnd = found.end
            let whole = joined(found)
            if whole == found, let p = pending { out.append(p) }
            pending = whole
        }
        // a set has ended when no other rep has come for a while
        if let p = pending, all || (spans.isEmpty && time - p.end > 10) {
            out.append(p)
            pending = nil
        }
        return out
    }

    /// The pending set and this one, when only a short pause divides them.
    private func joined(_ n: CountedSet) -> CountedSet {
        guard let p = pending, n.start - p.end < settings.join else { return n }
        return CountedSet(start: p.start, end: n.end, reps: p.reps + n.reps, period: p.period, similarity: min(p.similarity, n.similarity),
                          periodicity: min(p.periodicity, n.periodicity), times: p.times + n.times, disagreement: p.disagreement + n.disagreement,
                          orientation: p.orientation)
    }

    /// Two minutes stay in memory, or the open stretch with what surrounds it.
    private mutating func prune() {
        var keep = now - 120
        if let first = spans.first { keep = min(keep, first.start - 30) }
        let extra = Int(keep * Self.fs) - dropped
        guard extra > 25 * 60 else { return }
        x.removeFirst(extra)
        dropped += extra
    }

    private func smoothed(_ v: [SIMD3<Double>]) -> [SIMD3<Double>] {
        let width = settings.smooth * Self.fs
        return RepMath.average(RepMath.average(v, width: width), width: width)
    }

    // MARK: One set

    private func analyse(_ span: (start: Double, end: Double)) -> CountedSet? {
        let s = settings, fs = Self.fs
        let before = Int(previousEnd * fs) - dropped     // what already belongs to another set is not counted twice
        let i = max(0, before, Int(span.start * fs) - dropped), j = min(x.count, Int(span.end * fs) - dropped)
        guard Double(j - i) >= 3 * fs else { return nil }
        let around = Int(25 * fs)
        let l0 = max(0, i - around - 40), l1 = min(x.count, j + around + 40)
        let l = smoothed(Array(x[l0..<l1]))
        let core = Array(l[(i - l0)..<(j - l0)])
        let mean = RepMath.mean(core)
        let axis = RepMath.axis(core.map { $0 - mean })
        let p = core.map { simd_dot($0 - mean, axis) }
        guard let rhythm = RepMath.period(RepMath.detrended(p, width: 3 * fs), fs: fs, max: s.maxPeriod), rhythm.seconds >= s.minPeriod else { return nil }
        let T = rhythm.seconds
        let e = Int(min(25, 8 * T) * fs)
        let lo = max(0, i - e, before), hi = min(x.count, j + e)
        let y = l[(lo - l0)..<(hi - l0)].map { $0 - mean }
        let z = RepMath.detrended(y.map { simd_dot($0, axis) }, width: 1.6 * T * fs)
        let c0 = i - lo, c1 = j - lo
        let inside = Array(z[c0..<c1])
        let amplitude = RepMath.percentile(inside, 0.9) - RepMath.percentile(inside, 0.1)
        let h = Int(T * fs / 2)

        var tries: [(score: Double, peaks: [Int])] = []
        var paused = false
        for sign in [1.0, -1.0] {
            let peaks = RepMath.peaks(z.map { $0 * sign }, distance: 0.6 * T * fs, prominence: s.peak * amplitude)
            let sure = peaks.filter { $0 >= c0 && $0 <= c1 && $0 - h >= 0 && $0 + h < y.count }
            guard sure.count >= 3 else { continue }
            let model = RepMath.medianWindow(y, at: sure, half: h)
            var votes: [Int: Double] = [:]
            var runs: [[Int]] = []
            for k in peaks {
                let vote = RepMath.similarity(y, at: k, half: h, model: model)
                votes[k] = vote.shape
                guard vote.shape >= s.similarity, vote.size >= s.ratio, vote.size <= 1 / s.ratio else { continue }
                if let l = runs.last?.last, Double(k - l) <= max(1.9 * T, T + s.pause) * fs {
                    runs[runs.count - 1].append(k)
                } else {
                    runs.append([k])
                }
            }
            // a pause in the middle leaves two groups close together: one set, if both are made of reps
            var groups: [(peaks: [Int], lastRun: Int)] = []
            for r in runs {
                if let g = groups.last, let end = g.peaks.last, min(r.count, g.lastRun) >= s.half, Double(r[0] - end) / fs - T < s.join {
                    groups[groups.count - 1] = (g.peaks + r, r.count)
                } else {
                    groups.append((r, r.count))
                }
            }
            var group: [Int] = []
            for g in groups where g.peaks.count > group.count { group = g.peaks }
            if group.count > (runs.map(\.count).max() ?? 0) { paused = true }
            if group.count >= s.minReps {
                tries.append((group.reduce(0) { $0 + (votes[$1] ?? 0) } / Double(group.count), group))
            }
        }
        guard var best = tries.first else { return nil }
        if tries.count == 2 {
            let other = tries[1]
            // the two ways almost always agree: when they differ by one, or there is a pause, the shorter one has lost
            // the reps at the edges
            if best.peaks.count != other.peaks.count, paused || abs(best.peaks.count - other.peaks.count) == 1 {
                if other.peaks.count > best.peaks.count { best = other }
            } else if other.score > best.score {
                best = other
            }
        }
        let offset = dropped + lo
        let start = Double(offset + best.peaks[0]) / fs - T / 2, end = Double(offset + best.peaks[best.peaks.count - 1]) / fs + T / 2
        guard end - start >= s.minDuration else { return nil }
        return CountedSet(start: start, end: end, reps: best.peaks.count, period: T, similarity: best.score, periodicity: rhythm.score,
                          times: best.peaks.map { Double(offset + $0) / fs },
                          disagreement: tries.count == 2 ? abs(tries[0].peaks.count - tries[1].peaks.count) : 2, orientation: mean)
    }

    /// Reps of a stretch whose start and end are known (a button, a timer): much easier than finding the set.
    static func count(_ samples: [MotionSample], settings s: RepSettings = RepSettings()) -> (reps: Int, periodicity: Double, period: Double)? {
        var grid = RepEngine(settings: s)
        for sample in samples { grid.resample(sample) }
        guard grid.x.count > 50 else { return nil }
        let l = RepMath.centered(grid.smoothed(grid.x))
        let axis = RepMath.axis(l)
        let p = l.map { simd_dot($0, axis) }
        guard let rhythm = RepMath.period(RepMath.detrended(p, width: 3 * fs), fs: fs, max: 7) else { return nil }
        let z = RepMath.detrended(p, width: 1.6 * rhythm.seconds * fs)
        let amplitude = RepMath.percentile(z, 0.9) - RepMath.percentile(z, 0.1)
        let tops = RepMath.peaks(z, distance: 0.6 * rhythm.seconds * fs, prominence: s.peak * amplitude).count
        let bottoms = RepMath.peaks(z.map { -$0 }, distance: 0.6 * rhythm.seconds * fs, prominence: s.peak * amplitude).count
        return (abs(tops - bottoms) <= 1 ? max(tops, bottoms) : (tops + bottoms) / 2, rhythm.score, rhythm.seconds)
    }
}

enum RepMath {
    static func mean(_ v: [SIMD3<Double>]) -> SIMD3<Double> {
        v.reduce(SIMD3<Double>.zero) { $0 + $1 } / Double(max(1, v.count))
    }

    static func centered(_ v: [SIMD3<Double>]) -> [SIMD3<Double>] {
        let m = mean(v)
        return v.map { $0 - m }
    }

    /// Centred moving average; at the ends the window is shorter.
    static func average(_ v: [SIMD3<Double>], width: Double) -> [SIMD3<Double>] {
        let h = max(1, Int(width) | 1) / 2, n = v.count
        var sum = [SIMD3<Double>](repeating: .zero, count: n + 1)
        for i in 0..<n { sum[i + 1] = sum[i] + v[i] }
        return (0..<n).map { i in
            let a = max(0, i - h), b = min(n, i + h + 1)
            return (sum[b] - sum[a]) / Double(b - a)
        }
    }

    static func average(_ v: [Double], width: Double) -> [Double] {
        let h = max(1, Int(width) | 1) / 2, n = v.count
        var sum = [Double](repeating: 0, count: n + 1)
        for i in 0..<n { sum[i + 1] = sum[i] + v[i] }
        return (0..<n).map { i in
            let a = max(0, i - h), b = min(n, i + h + 1)
            return (sum[b] - sum[a]) / Double(b - a)
        }
    }

    static func detrended(_ v: [Double], width: Double) -> [Double] {
        let slow = average(v, width: width)
        return v.indices.map { v[$0] - slow[$0] }
    }

    /// Direction in which the signal varies the most (power iteration on the covariance).
    static func axis(_ v: [SIMD3<Double>]) -> SIMD3<Double> {
        var cx = SIMD3<Double>.zero, cy = SIMD3<Double>.zero, cz = SIMD3<Double>.zero
        for p in v {
            cx += p * p.x
            cy += p * p.y
            cz += p * p.z
        }
        var a = SIMD3<Double>(1, 0.7, 0.4)
        for _ in 0..<60 {
            let next: SIMD3<Double> = cx * a.x + cy * a.y + cz * a.z
            a = next / (simd_length(next) + 1e-12)
        }
        return a
    }

    /// The shortest period among the almost best ones, with its autocorrelation.
    static func period(_ s: [Double], fs: Double, max maxSeconds: Double, min minSeconds: Double = 0.6, prefer: Double = 0.85) -> (seconds: Double, score: Double)? {
        let n = s.count
        let lo = Swift.max(2, Int(minSeconds * fs)), hi = Swift.min(Int(maxSeconds * fs), Int(Double(n) * 0.6))
        guard hi > lo + 2 else { return nil }
        var squares = [Double](repeating: 0, count: n + 1)
        for i in 0..<n { squares[i + 1] = squares[i] + s[i] * s[i] }
        var r = [Double](repeating: 0, count: hi + 1)
        for k in lo...hi {
            var product = 0.0
            for i in 0..<(n - k) { product += s[i] * s[i + k] }
            r[k] = product / (squares[n - k] * (squares[n] - squares[k]) + 1e-12).squareRoot()
        }
        let tops = ((lo + 1)..<hi).filter { r[$0] >= r[$0 - 1] && r[$0] > r[$0 + 1] && r[$0] > 0.15 }
        guard let best = tops.map({ r[$0] }).max(), let k = tops.first(where: { r[$0] >= prefer * best }) else { return nil }
        return (Double(k) / fs, r[k])
    }

    /// Maxima at least `distance` apart, the highest first, without those that do not stand out enough.
    static func peaks(_ s: [Double], distance: Double, prominence: Double) -> [Int] {
        guard s.count > 2 else { return [] }
        let tops: [Int] = (1..<(s.count - 1)).filter { (i: Int) -> Bool in s[i] >= s[i - 1] && s[i] > s[i + 1] }
        let candidates = tops.sorted { (a: Int, b: Int) -> Bool in s[a] != s[b] ? s[a] > s[b] : a < b }
        var kept: [Int] = []
        for i in candidates where kept.allSatisfy({ Double(abs(i - $0)) >= distance }) { kept.append(i) }
        kept.sort()
        while true {
            var worst: (value: Double, at: Int)?
            for (q, i) in kept.enumerated() {
                let a = q > 0 ? kept[q - 1] : 0, b = q + 1 < kept.count ? kept[q + 1] : s.count - 1
                let left = s[i] - (s[a...i].min() ?? s[i]), right = s[i] - (s[i...b].min() ?? s[i])
                let value = q > 0 && q < kept.count - 1 ? min(left, right) : max(left, right)
                if value < prominence, worst == nil || value < worst!.value { worst = (value, q) }
            }
            guard let worst else { return kept }
            kept.remove(at: worst.at)
        }
    }

    static func percentile(_ s: [Double], _ q: Double) -> Double {
        guard !s.isEmpty else { return 0 }
        let o = s.sorted(), p = Double(o.count - 1) * q
        let i = Int(p)
        return o[i] + (o[min(i + 1, o.count - 1)] - o[i]) * (p - Double(i))
    }

    static func median(_ v: [Double]) -> Double {
        let o = v.sorted()
        guard !o.isEmpty else { return 0 }
        return o.count % 2 == 1 ? o[o.count / 2] : (o[o.count / 2 - 1] + o[o.count / 2]) / 2
    }

    /// The median rep: what one repetition of this set looks like.
    static func medianWindow(_ y: [SIMD3<Double>], at centers: [Int], half h: Int) -> [SIMD3<Double>] {
        (-h...h).map { k in
            let points = centers.map { y[$0 + k] }
            return SIMD3(median(points.map(\.x)), median(points.map(\.y)), median(points.map(\.z)))
        }
    }

    /// Shape (correlation) and size of the movement around `p`, against the model.
    static func similarity(_ y: [SIMD3<Double>], at p: Int, half h: Int, model: [SIMD3<Double>]) -> (shape: Double, size: Double) {
        let a = max(0, p - h), b = min(y.count, p + h + 1)
        guard Double(b - a) >= 1.4 * Double(h) else { return (0, 0) }
        let w = centered(Array(y[a..<b])), m = centered(Array(model[(a - (p - h))..<(b - (p - h))]))
        var product = 0.0, ww = 0.0, mm = 0.0
        for k in w.indices {
            product += simd_dot(w[k], m[k])
            ww += simd_length_squared(w[k])
            mm += simd_length_squared(m[k])
        }
        let nw = ww.squareRoot(), nm = mm.squareRoot()
        return (product / (nw * nm + 1e-12), nw / (nm + 1e-12))
    }
}

/// Which exercise a set is of, between the one the plan expects and the ones already seen today. In a jump set the order
/// alone is not enough: one set the sensor has missed would put all the following ones on the wrong exercise.
enum ExerciseMatch {
    /// g: closer than this it is the same exercise as before, even if the plan expects one never seen.
    static let near = 0.15
    /// The other exercise has to be much closer than the expected one.
    static let clear = 0.6

    static func which(_ orientation: SIMD3<Double>, seen: [String: [SIMD3<Double>]], expected: String) -> String {
        let distances = seen.filter { !$0.value.isEmpty }.mapValues { simd_length(orientation - RepMath.mean($0)) }
        guard let closest = distances.min(by: { $0.value < $1.value }) else { return expected }
        if closest.key == expected { return expected }
        if let own = distances[expected] { return closest.value < clear * own ? closest.key : expected }
        return closest.value < near ? closest.key : expected
    }
}

/// What the user's corrections teach about one exercise: the median difference between real and counted reps over the
/// last five, where the starting value is worth two votes. One correction alone moves nothing (on real data it made the
/// next counts worse), three that agree do. Never more than two reps: beyond that it is a mistake, not a habit.
struct RepProfile: Equatable {
    var initial = 0
    /// Real minus counted, oldest first.
    var differences: [Int] = []

    var offset: Int {
        let o = (differences.suffix(5) + [initial, initial]).sorted()
        let a = o[(o.count - 1) / 2], b = o[o.count / 2]
        return max(-2, min(2, abs(a - initial) <= abs(b - initial) ? a : b))
    }

    func apply(_ counted: Int) -> Int { max(1, counted + offset) }
}

/// What a set looked like besides its reps: facts read from the signal, not advice.
struct SetQuality: Equatable {
    var duration: Double
    /// Seconds of movement, without the pauses.
    var tension: Double
    var tempo: Double
    /// How much slower the last two reps were than the first half (0.3 = 30%).
    var slowdown: Double

    init(_ set: CountedSet) {
        duration = set.end - set.start
        let gaps = zip(set.times.dropFirst(), set.times).map { $0 - $1 }
        let typical = RepMath.median(gaps)
        tempo = gaps.isEmpty ? set.period : typical
        tension = min(duration, gaps.reduce(tempo) { $0 + min($1, 1.5 * typical) })
        if gaps.count >= 5 {
            let early = RepMath.median(Array(gaps.prefix(gaps.count / 2))), late = gaps.suffix(2).reduce(0, +) / 2
            slowdown = early > 0 ? late / early - 1 : 0
        } else {
            slowdown = 0
        }
    }

    var note: String {
        var parts: [String] = ["\(tempo.it(1)) s a ripetizione"]
        if slowdown >= 0.25 { parts.append("ultime due più lente del \((slowdown * 100).it())%") }
        if duration - tension > 3 { parts.append("pausa di \((duration - tension).it()) s dentro la serie") }
        return parts.joined(separator: " · ")
    }
}

/// Two devices on the same set (ring and iPhone, say).
enum RepFusion {
    struct Estimate: Equatable {
        var reps: Int
        var confidence: CountConfidence
        var start: Double
        var end: Double
    }

    static func sameSet(_ a: Estimate, _ b: Estimate) -> Bool {
        min(a.end, b.end) - max(a.start, b.start) > 0.5 * min(a.end - a.start, b.end - b.start)
    }

    /// Same number: one step more certain. Different: the more certain one wins and the set stays to be checked.
    static func combine(_ a: Estimate, _ b: Estimate) -> Estimate {
        func rank(_ c: CountConfidence) -> Int { c == .alta ? 2 : c == .media ? 1 : 0 }
        var out = rank(b.confidence) > rank(a.confidence) ? b : a
        if a.reps == b.reps {
            out.confidence = max(rank(a.confidence), rank(b.confidence)) >= 1 ? .alta : .media
        } else {
            out.confidence = .bassa
        }
        return out
    }
}
