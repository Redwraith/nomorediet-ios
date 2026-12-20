import CoreMotion
import Foundation

/// Anything that sends accelerations: the ring, the iPhone, a simulator. Callbacks arrive on the main thread.
protocol MotionSource: AnyObject {
    var kind: SourceKind { get }
    var name: String { get }
    var onSamples: (([MotionSample]) -> Void)? { get set }
    /// nil = receiving; otherwise what is missing, to show to the user.
    var onProblem: ((String?) -> Void)? { get set }
    func start()
    func stop()
}

/// Which exercises a device can count. A ring or a watch sees only the hands: with the hands still there is no signal,
/// whatever the algorithm. The measured ones come from docs/SENSORI-FATTIBILITA.md (other people, smartwatch on the wrist).
enum SensorSupport: String {
    case misurato, daVerificare, no

    var title: String {
        switch self {
        case .misurato: "Conteggio misurato su dati reali di altre persone"
        case .daVerificare: "Conteggio da verificare: controlla le prime serie"
        case .no: "Qui le mani stanno ferme: segna tu le ripetizioni o usa la fotocamera"
        }
    }

    static func of(_ exercise: Exercise, source: SourceKind) -> SensorSupport {
        let n = FoodDatabase.normalize(exercise.name)
        func has(_ words: [String]) -> Bool { words.contains { n.contains($0) } }
        if has(["plank"]) { return .no }
        switch source {
        case .simulato: return .misurato
        case .iphone, .fotocamera: return .daVerificare     // it depends on where the phone is
        case .anello, .orologio:
            if ["leg_ext", "leg_curl", "calf", "adduct", "abduct"].contains(exercise.pattern) { return .no }
            if has(["leg press", "pressa", "hack", "leg extension", "leg curl", "adduct", "abduct", "calf", "polpacc"]) { return .no }
            let dumbbells = n.contains("manubr")
            switch exercise.pattern {
            case "curl", "raise_l", "tri_oh", "tri_push": return .misurato
            case "push_v", "pull_h", "squat", "lunge": return dumbbells ? .misurato : .daVerificare
            default: return has(["piegament", "push-up", "crunch"]) ? .misurato : .daVerificare
            }
        }
    }

    /// Reps the wrist count misses on average, from the tuning workouts of the dataset.
    static func startingOffset(_ exercise: String, source: SourceKind) -> Int {
        guard source == .anello || source == .orologio else { return 0 }
        let n = FoodDatabase.normalize(exercise)
        return n.contains("piegament") || n.contains("push-up") || (n.contains("lento") && n.contains("manubr")) ? 1 : 0
    }
}

/// The iPhone's accelerometer: in a pocket (legs), in an armband, on the weight stack. iOS stops it when the screen
/// locks, so the session keeps the screen on. Useful today, before any ring.
final class PhoneMotionSource: MotionSource {
    let kind = SourceKind.iphone
    let name = "iPhone"
    var onSamples: (([MotionSample]) -> Void)?
    var onProblem: ((String?) -> Void)?
    private let manager = CMMotionManager()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        return q
    }()
    /// Only touched on `queue`.
    private var buffer: [MotionSample] = []

    func start() {
        guard manager.isAccelerometerAvailable else {
            onProblem?("Accelerometro non disponibile su questo dispositivo")
            return
        }
        onProblem?(nil)
        manager.accelerometerUpdateInterval = 1.0 / 50
        manager.startAccelerometerUpdates(to: queue) { [weak self] data, _ in
            guard let self, let data else { return }
            self.buffer.append(MotionSample(t: data.timestamp, x: data.acceleration.x, y: data.acceleration.y, z: data.acceleration.z))
            guard self.buffer.count >= 25 else { return }
            let batch = self.buffer
            self.buffer = []
            DispatchQueue.main.async { self.onSamples?(batch) }
        }
    }

    func stop() { manager.stopAccelerometerUpdates() }
}

/// A wrist that does the sets it is told to: for the tests and for "Prova senza dispositivi".
/// What it shows says nothing about the precision on a real person.
final class SimulatedMotionSource: MotionSource {
    struct PlannedSet: Equatable {
        var reps: Int
        var seconds = 3.0
        /// A pause after half of the reps, in seconds.
        var pause = 0.0
        /// How the hand is turned, in radians: every exercise has its own.
        var tilt = 0.0
    }

    let kind = SourceKind.simulato
    let name = "Dispositivo simulato"
    var onSamples: (([MotionSample]) -> Void)?
    var onProblem: ((String?) -> Void)?
    private let samples: [MotionSample]
    private let speed: Double
    private var timer: Timer?
    private var position = 0

    init(sets: [PlannedSet], hz: Double = 25, rest: Double = 40, speed: Double = 1, seed: UInt64 = 1) {
        samples = Self.signal(sets: sets, hz: hz, rest: rest, seed: seed).samples
        self.speed = speed
    }

    func start() {
        onProblem?(nil)
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] t in
            guard let self, self.position < self.samples.count else { return t.invalidate() }
            let until = self.samples[self.position].t + 0.1 * self.speed
            var end = self.position
            while end < self.samples.count, self.samples[end].t < until { end += 1 }
            let batch = Array(self.samples[self.position..<end])
            self.position = end
            self.onSamples?(batch)
        }
    }

    func stop() { timer?.invalidate() }

    /// The whole workout at once, with the sets really in it (start, end, reps).
    static func signal(sets: [PlannedSet], hz: Double, rest: Double, seed: UInt64) -> (samples: [MotionSample], truth: [(start: Double, end: Double, reps: Int)]) {
        var random = SeededRandom(state: seed)
        var angle = 0.2, t = 0.0
        var samples: [MotionSample] = []
        var truth: [(start: Double, end: Double, reps: Int)] = []

        func noise() -> Double {
            let a = Double.random(in: -1...1, using: &random), b = Double.random(in: -1...1, using: &random)
            return (a + b) * 0.015
        }
        func move(_ seconds: Double, walking: Double, tilt: Double = 0, _ shape: (Double) -> Double) {
            let start = t, base = angle
            for k in 1...max(1, Int(seconds * hz)) {
                let s = Double(k) / hz
                t = start + s
                angle = base + shape(s)
                let step = walking * sin(2 * Double.pi * 1.9 * s)
                let y = 0.1, z = cos(angle) + step
                samples.append(MotionSample(t: t, x: sin(angle) + noise(), y: y * cos(tilt) - z * sin(tilt) + noise(), z: y * sin(tilt) + z * cos(tilt) + noise()))
            }
        }
        func pauseBetweenSets() {
            let size = Double.random(in: -0.5...0.5, using: &random)
            let gesture = rest * 0.2
            move(rest * 0.4, walking: 0) { _ in 0 }
            move(gesture, walking: 0.15) { s in size * sin(Double.pi * s / gesture) }
            move(rest * 0.4, walking: 0) { _ in 0 }
        }

        pauseBetweenSets()
        for set in sets {
            let start = t
            for k in 0..<set.reps {
                let late = 1 + 0.25 * Double(max(0, k - set.reps + 3)) / 3     // the last ones slow down
                let seconds = set.seconds * Double.random(in: 0.94...1.06, using: &random) * late
                let size = Double.random(in: 0.95...1.05, using: &random)
                move(seconds, walking: 0, tilt: set.tilt) { s in size * (1 - cos(2 * Double.pi * min(s / seconds, 1))) / 2 }
                if set.pause > 0, k == set.reps / 2 - 1 { move(set.pause, walking: 0, tilt: set.tilt) { _ in 0 } }
            }
            truth.append((start: start, end: t, reps: set.reps))
            pauseBetweenSets()
        }
        return (samples, truth)
    }
}

struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Raw samples on file, in the CSV that `tools/sensori` reads (t,x,y,z in seconds and g), with the labels beside it.
/// Files stay in the app's folder until the user exports or deletes them.
final class MotionRecorder {
    static var folder: URL { URL.applicationSupportDirectory.appending(path: "sensori", directoryHint: .isDirectory) }

    let url: URL
    private(set) var count = 0
    private var first: Double?
    private var last = 0.0
    private var pending = "t,x,y,z\n"

    init?(name: String) {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        url = Self.folder.appending(path: name + ".csv")
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { return nil }
    }

    var hz: Double { count > 2 && last > 0 ? Double(count - 1) / last : 0 }

    func add(_ samples: [MotionSample]) {
        for s in samples {
            let t0 = first ?? s.t
            first = t0
            last = s.t - t0
            count += 1
            pending += String(format: "%.4f,%.5f,%.5f,%.5f\n", last, s.x, s.y, s.z)
        }
        if pending.utf8.count > 32_000 { flush() }
    }

    func flush() {
        guard !pending.isEmpty, let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(pending.utf8))
            pending = ""
        } catch {
            DebugLog.shared.add("error", "sensori", "Registrazione non scritta: \(error.localizedDescription)")
        }
    }

    func close(source: String, exercise: String = "", startedAt: Date, labels: [[String: Any]] = []) {
        flush()
        let head: [String: Any] = ["sorgente": source, "esercizio": exercise, "inizio": startedAt.ISO8601Format(), "campioni": count,
                                   "hz": (hz * 100).rounded() / 100, "etichette": labels]
        if let data = try? JSONSerialization.data(withJSONObject: head, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: Self.labels(of: url))
        }
    }

    static func labels(of file: URL) -> URL { file.deletingPathExtension().appendingPathExtension("etichette.json") }

    /// Whole workouts weigh a few MB each: the last twenty stay.
    static func prune(keep: Int = 20) {
        let workouts = files.filter { $0.pathExtension == "csv" && $0.lastPathComponent.hasPrefix("seduta-") }
        for file in workouts.dropLast(keep) {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: labels(of: file))
        }
    }

    /// Oldest first: the names start with the date.
    static var files: [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
