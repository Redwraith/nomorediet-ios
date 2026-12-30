import SwiftData
import SwiftUI

/// One exercise of today's session, as it has to be done today.
struct PlanSlot: Equatable {
    var block: Int
    /// "A1", "B2".
    var label: String
    var exercise: Exercise
    var rest: Int
    var dayName: String
}

/// Which set of the plan a detected set is. The sensor says "somebody did 9 reps": the plan says of what.
enum AutoPlan {
    static func slots(_ day: WorkoutDay, phase: Progression.Phase) -> [PlanSlot] {
        var out: [PlanSlot] = []
        for (i, block) in day.blocks.enumerated() {
            let adjust = SessionRules.adjustment(day: day.name, block: block.label)
            for (k, planned) in block.exercises.enumerated() {
                let today = ExerciseSwaps.resolved(SessionRules.apply(planned, block: i, phase: phase, adjust: adjust))
                out.append(PlanSlot(block: i, label: "\(block.label)\(k + 1)", exercise: today, rest: block.restSeconds, dayName: day.name))
            }
        }
        return out
    }

    /// The set to do now: the block in progress first, then the next ones in order; inside a jump set, the exercise that
    /// is behind. Exercises the sensor cannot see are skipped: those stay to the button.
    static func next(_ slots: [PlanSlot], done: [String: Int], last: String?, sees: (Exercise) -> Bool) -> (slot: PlanSlot, set: Int)? {
        func count(_ s: PlanSlot) -> Int { done[s.exercise.name] ?? 0 }
        let open = slots.filter { count($0) < $0.exercise.sets && sees($0.exercise) }
        guard let first = open.first else { return nil }
        let current = slots.first { $0.exercise.name == last }?.block
        let block = open.contains { $0.block == current } ? (current ?? first.block) : first.block
        let pool = open.filter { $0.block == block }
        guard let slot = pool.min(by: { count($0) < count($1) }) else { return nil }
        return (slot, count(slot) + 1)
    }

    /// Every exercise of the block has done this set: time to rest. In the middle of a jump set there is no rest.
    static func roundDone(_ slots: [PlanSlot], block: Int, set: Int, done: [String: Int]) -> Bool {
        slots.filter { $0.block == block }.allSatisfy { (done[$0.exercise.name] ?? 0) >= min(set, $0.exercise.sets) }
    }
}

/// Counts the sets from the sensors and writes them in today's plan, without touching the phone.
/// Uncertain counts are written too, marked as provisional: one tap confirms or corrects them, and what the user
/// corrects teaches the count of that exercise.
@MainActor
final class AutoSets: ObservableObject {
    static let shared = AutoSets(store: .shared)

    struct Next: Equatable {
        var label: String
        var exercise: String
        var pattern: String
        var set: Int
        var of: Int
        var kg: Double
    }

    /// One device with its own engine.
    private final class Lane {
        let source: MotionSource
        var engine = RepEngine()
        var recorder: MotionRecorder?
        var lastLook = 0.0
        let session: SensorSession
        init(source: MotionSource, session: SensorSession) {
            self.source = source
            self.session = session
        }
    }

    @Published private(set) var running = false
    /// Reps of the set being done, provisional.
    @Published private(set) var live: Int?
    @Published private(set) var problem: String?
    @Published private(set) var next: Next?
    /// The last set written, to check or correct.
    @Published private(set) var last: DetectedSet?
    /// Load of the next set of each exercise: the one in the fields of the plan.
    @Published private(set) var loads: [String: Double] = [:]

    let store: SensorStore
    /// Replaced in the tests and in the simulation, where time runs faster.
    var clock: () -> Date = { .now }
    private var lanes: [Lane] = []
    private var slots: [PlanSlot] = []
    private var context: ModelContext?
    private var rewards = true
    private var lastActivity = Date.now

    init(store: SensorStore) { self.store = store }

    // MARK: Session

    /// The engine on the iPhone: since 6.5 only the simulated session uses it, the real sets are counted by the watch.
    func begin(_ day: WorkoutDay, phase: Progression.Phase, context: ModelContext, sources: [MotionSource], rewards: Bool = true) {
        let slots = AutoPlan.slots(day, phase: phase)
        if running, self.slots.first?.dayName == day.name {
            self.slots = slots
            refreshNext()
            return
        }
        end()
        guard !sources.isEmpty else { return }
        self.slots = slots
        self.context = context
        self.rewards = rewards
        loads = [:]
        last = nil
        running = true
        lastActivity = clock()
        let today = DayId.string(clock())
        for source in sources {
            let session = SensorSession(day: today, source: source.kind, startedAt: clock())
            store.context.insert(session)
            let lane = Lane(source: source, session: session)
            if rewards {
                lane.recorder = MotionRecorder(name: "seduta-\(clock().formatted(.iso8601.timeSeparator(.omitted).dateTimeSeparator(.standard)))-\(source.kind.rawValue)")
                session.file = lane.recorder?.url.lastPathComponent ?? ""
            }
            lanes.append(lane)
            source.onProblem = { [weak self] text in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.problem = text
                }
            }
            source.onSamples = { [weak self, weak lane] samples in
                MainActor.assumeIsolated {
                    guard let self, let lane else { return }
                    self.receive(samples, from: lane)
                }
            }
        }
        refreshNext()
        for slot in slots {
            store.remember(SetPlan(day: today, exercise: slot.exercise.name, sets: slot.exercise.sets, minReps: slot.exercise.minReps,
                                   maxReps: slot.exercise.maxReps, kg: load(slot), rest: slot.rest))
        }
        store.save()
        if lanes.contains(where: { $0.source.kind == .iphone }) { UIApplication.shared.isIdleTimerDisabled = true }
        for lane in lanes { lane.source.start() }
    }

    /// The set still open is written, the recordings are closed.
    func end() {
        guard running else { return }
        for lane in lanes {
            lane.source.stop()
            lane.source.onSamples = nil
            lane.source.onProblem = nil
            for set in lane.engine.finish() { found(set, from: lane) }
            lane.session.endedAt = clock()
            lane.session.samples = lane.recorder?.count ?? 0
            lane.session.hz = lane.recorder?.hz ?? 0
            let name = lane.source.name, start = lane.session.startedAt
            lane.recorder?.close(source: name, startedAt: start, labels: labels(since: start, source: lane.source.kind))
        }
        if lanes.contains(where: { $0.source.kind == .iphone }) { UIApplication.shared.isIdleTimerDisabled = false }
        lanes = []
        running = false
        live = nil
        problem = nil
        next = nil
        store.save()
        if rewards { MotionRecorder.prune() }
    }

    /// The plan changed (exercise swapped, one set more): same session, new list.
    func update(_ day: WorkoutDay, phase: Progression.Phase) {
        guard running else { return }
        slots = AutoPlan.slots(day, phase: phase)
        refreshNext()
    }

    /// What was really done goes beside the raw signal, so each workout becomes test data.
    private func labels(since start: Date, source: SourceKind) -> [[String: Any]] {
        let sets = store.detected(on: DayId.string(start)).filter { $0.source == source && $0.startedAt >= start }
        return sets.map { mark -> [String: Any] in
            ["esercizio": mark.exercise, "inizio": mark.startedAt.timeIntervalSince(start), "fine": mark.endedAt.timeIntervalSince(start),
             "ripetizioni": mark.reps, "contate": mark.counted, "stato": mark.statusRaw]
        }
    }

    // MARK: Samples

    private func receive(_ samples: [MotionSample], from lane: Lane) {
        guard running else { return }
        lane.recorder?.add(samples)
        for set in lane.engine.add(samples) { found(set, from: lane) }
        guard lane.engine.now - lane.lastLook >= 1 else { return }
        lane.lastLook = lane.engine.now
        let now = lane.engine.current()?.reps
        if now != nil { lastActivity = clock() }
        if lane === lanes.first, now != live { live = now }
        // forgotten on: half an hour without a set ends the session
        if clock().timeIntervalSince(lastActivity) > 1800 { end() }
    }

    /// Logged sets, in the order they were done.
    private func fetch(_ filter: Predicate<SetLog>?) -> [SetLog] {
        guard let context else { return [] }
        return (try? context.fetch(FetchDescriptor<SetLog>(predicate: filter, sortBy: [SortDescriptor(\.createdAt)]))) ?? []
    }

    private func todayLogs() -> [SetLog] {
        let day = DayId.string(clock())
        return fetch(#Predicate { $0.day == day })
    }

    private func sees(_ kind: SourceKind) -> (Exercise) -> Bool {
        return { exercise in SensorSupport.of(exercise, source: kind) != .no }
    }

    private func found(_ set: CountedSet, from lane: Lane) {
        let now = clock(), kind = lane.source.kind
        let start = now.addingTimeInterval(set.start - lane.engine.now), end = now.addingTimeInterval(set.end - lane.engine.now)
        let day = DayId.string(now)
        lastActivity = now
        live = nil
        let detected = store.detected(on: day)

        // the same set from the other device: the two counts are compared, not written twice
        if let other = detected.last(where: { $0.source != kind && $0.status != .eliminata && Self.overlap($0, start, end) }) {
            merge(set, kind: kind, into: other)
            return
        }

        let logs = todayLogs()
        // the user has just pressed "Serie fatta": that is this set, not another one
        if let manual = logs.last(where: { $0.createdAt >= start && $0.createdAt <= now }), !detected.contains(where: { abs($0.logDate.timeIntervalSince(manual.createdAt)) < 0.01 }) {
            let mark = DetectedSet(day: day, exercise: manual.exercise, index: manual.index, source: kind)
            fill(mark, set: set, start: start, end: end, session: lane.session.uid)
            mark.reps = manual.reps
            mark.kg = manual.kg
            mark.logDate = manual.createdAt
            mark.status = .confermata
            store.context.insert(mark)
            store.save()
            refreshNext()
            return
        }

        let done = Dictionary(grouping: logs, by: \.exercise).mapValues(\.count)
        let seen = orientations(in: detected, session: lane.session.uid)
        // the last set has a dropset: what starts again right after it is its tail, not the next exercise
        if let before = detected.last(where: { $0.status != .eliminata }), start.timeIntervalSince(before.endedAt) < Self.dropPause,
           let slot = slots.first(where: { $0.exercise.name == before.exercise }), slot.exercise.dropset != nil, before.index >= slot.exercise.sets,
           ExerciseMatch.which(set.orientation, seen: seen, expected: before.exercise) == before.exercise {
            before.dropReps += set.reps
            before.endedAt = end
            before.note += " · dropset: altre \(set.reps)"
            store.save()
            startRest(after: slot, set: before.index, done: done, end: end)
            return
        }
        guard var target = AutoPlan.next(slots, done: done, last: logs.last?.exercise, sees: sees(kind)) else {
            DebugLog.shared.add("info", "sensori", "Serie da \(set.reps) non scritta: la scheda di oggi è già completa.")
            return
        }
        // in a jump set the movement has the last word on the order: a missed set must not shift the others
        let partners = slots.filter { $0.block == target.slot.block && (done[$0.exercise.name] ?? 0) < $0.exercise.sets }
        let expected = target.slot.exercise.name
        let known = seen.filter { entry in partners.contains { $0.exercise.name == entry.key } }
        let recognised = ExerciseMatch.which(set.orientation, seen: known, expected: expected)
        if recognised != expected, let slot = partners.first(where: { $0.exercise.name == recognised }) {
            target = (slot, (done[recognised] ?? 0) + 1)
        }
        let support = SensorSupport.of(target.slot.exercise, source: kind), name = target.slot.exercise.name
        let reps = store.profile(name, source: kind).apply(set.reps)
        // sure by itself only where the count has been measured: on other people, or on this phone with enough checked sets
        let trusted = set.confidence == .alta && (support == .misurato || store.accuracy(source: kind).contains { $0.exercise == name && $0.reliable })
        let mark = DetectedSet(day: day, exercise: name, index: target.set, source: kind)
        fill(mark, set: set, start: start, end: end, session: lane.session.uid)
        mark.reps = reps
        mark.status = trusted ? .confermata : .provvisoria
        if recognised != expected { mark.note += " · riconosciuta dal movimento: forse manca una serie di \(expected)" }
        if let before = detected.last(where: { $0.status != .eliminata && $0.endedAt < start }) {
            let rest = start.timeIntervalSince(before.endedAt)
            mark.restBefore = rest < 1800 ? rest : 0
        }
        write(mark, slot: target.slot, done: done, end: end)
    }

    /// How the hand was held in the sets of this session, by exercise. Another day the ring may be turned on the finger.
    private func orientations(in detected: [DetectedSet], session: String) -> [String: [SIMD3<Double>]] {
        let valid = detected.filter { $0.session == session && $0.status != .eliminata && ($0.gx != 0 || $0.gy != 0 || $0.gz != 0) }
        return Dictionary(grouping: valid, by: \.exercise).mapValues { sets in sets.map { SIMD3($0.gx, $0.gy, $0.gz) } }
    }

    /// Seconds to take the weight off: longer than this, it is another set.
    private static let dropPause = 20.0

    private static func overlap(_ mark: DetectedSet, _ start: Date, _ end: Date) -> Bool {
        let common = min(mark.endedAt, end).timeIntervalSince(max(mark.startedAt, start))
        let shorter = min(mark.endedAt.timeIntervalSince(mark.startedAt), end.timeIntervalSince(start))
        return common > 0.5 * shorter
    }

    private func fill(_ mark: DetectedSet, set: CountedSet, start: Date, end: Date, session: String) {
        let quality = SetQuality(set)
        mark.session = session
        mark.startedAt = start
        mark.endedAt = end
        mark.counted = set.reps
        mark.duration = quality.duration
        mark.tension = quality.tension
        mark.tempo = quality.tempo
        mark.slowdown = quality.slowdown
        mark.note = quality.note
        mark.confidence = set.confidence
        mark.gx = set.orientation.x
        mark.gy = set.orientation.y
        mark.gz = set.orientation.z
        var previous = set.start
        mark.marks = set.times.map { t in
            defer { previous = t }
            return RepMark(at: t - set.start, seconds: t - previous)
        }
    }

    /// In the plan as a normal set, and beside it how it was counted.
    private func write(_ mark: DetectedSet, slot: PlanSlot, done: [String: Int], end: Date) {
        guard let context else { return }
        let e = slot.exercise
        mark.kg = load(slot)
        mark.plannedMin = e.minReps
        mark.plannedMax = e.maxReps
        mark.plannedKg = mark.kg
        let log = SetLog(day: mark.day, exercise: e.name, index: mark.index, reps: mark.reps, kg: mark.kg, rir: 2)
        log.createdAt = end
        mark.logDate = end
        context.insert(log)
        try? context.save()
        store.context.insert(mark)
        // a count to be checked never lowers the load
        if mark.status == .confermata { loads[e.name] = AutoProgress.nextLoad(e, kg: mark.kg, reps: mark.reps) }
        store.save()
        last = mark
        var after = done
        after[e.name, default: 0] += 1
        if rewards {
            SetLogger.reward(context: context)
            startRest(after: slot, set: mark.index, done: after, end: end)
            CoachVoice.shared.speak("\(mark.reps) ripetizioni")
        }
        refreshNext()
    }

    /// The rest runs from the end of the set, not from when it was recognised.
    private func startRest(after slot: PlanSlot, set: Int, done: [String: Int], end: Date) {
        guard rewards, AutoPlan.roundDone(slots, block: slot.block, set: set, done: done) else { return }
        let left = Double(slot.rest + UserDefaults.standard.integer(forKey: "rest.extra")) - clock().timeIntervalSince(end)
        guard left > 5 else { return }
        let following = AutoPlan.next(slots, done: done, last: slot.exercise.name, sees: { _ in true })
        RestTimer.shared.start(seconds: Int(left), next: following?.slot.exercise.name ?? "")
    }

    private func merge(_ set: CountedSet, kind: SourceKind, into mark: DetectedSet) {
        guard mark.status == .provvisoria else { return }
        let reps = store.profile(mark.exercise, source: kind).apply(set.reps)
        let a = RepFusion.Estimate(reps: mark.reps, confidence: mark.confidence, start: 0, end: 1)
        let b = RepFusion.Estimate(reps: reps, confidence: set.confidence, start: 0, end: 1)
        let both = RepFusion.combine(a, b)
        mark.reps = both.reps
        mark.confidence = both.confidence
        mark.note += " · \(kind.title): \(reps)"
        if both.confidence == .alta { mark.status = .confermata }
        log(of: mark)?.reps = both.reps
        try? context?.save()
        store.save()
    }

    /// Reps counted by the camera, for the exercises where the hands stay still.
    func add(cameraReps reps: Int, seconds: Double) {
        guard running, reps > 0 else { return }
        let logs = todayLogs(), now = clock(), day = DayId.string(now)
        let done = Dictionary(grouping: logs, by: \.exercise).mapValues(\.count)
        guard let target = AutoPlan.next(slots, done: done, last: logs.last?.exercise, sees: { _ in true }) else { return }
        let mark = DetectedSet(day: day, exercise: target.slot.exercise.name, index: target.set, source: .fotocamera)
        mark.counted = reps
        mark.reps = reps
        mark.startedAt = now.addingTimeInterval(-seconds)
        mark.endedAt = now
        mark.duration = seconds
        mark.confidence = .media
        write(mark, slot: target.slot, done: done, end: now)
    }

    /// A set done with the watch app, or its correction: the same id is the same set.
    func add(watch set: WatchSet, context: ModelContext) {
        use(context)
        let id = set.id.uuidString
        if set.at == nil, !Self.fromWatch.contains(set.id) { Self.fromWatch.append(set.id) }
        if let old = store.fetch(where: #Predicate<DetectedSet> { $0.uid == id }).first {
            guard old.status != .eliminata else { return }
            if set.deleted { return remove(old) }
            if old.kg != set.kg { correct(old, kg: set.kg) }
            if old.reps != set.reps { correct(old, reps: set.reps) }
            return
        }
        let day = set.day, exercise = set.exercise, before = store.detected(on: day)
        // a set written on the iPhone, corrected from the wrist
        if let at = set.at {
            guard let log = fetch(#Predicate { $0.day == day && $0.exercise == exercise }).first(where: { abs($0.createdAt.timeIntervalSince(at)) < 0.01 }) else { return }
            if set.deleted {
                context.delete(log)
                renumber(exercise, day: day)
            } else {
                log.reps = set.reps
                log.kg = set.kg
            }
            try? context.save()
            return WatchLink.shared.refresh()
        }
        guard !set.deleted, set.reps > 0 else { return }
        // a ring or the iPhone was counting too: one set, with the number the user has seen at the wrist
        if let other = before.last(where: { $0.source != .orologio && $0.status != .eliminata && Self.overlap($0, set.start, set.end) }) {
            other.uid = id
            return correct(other, reps: set.reps)
        }
        rememberPlan(of: exercise, on: day)
        let logs = fetch(#Predicate { $0.day == day && $0.exercise == exercise })
        let mark = DetectedSet(day: day, exercise: exercise, index: logs.count + 1, source: .orologio)
        fill(mark, set: CountedSet(set), start: set.start, end: set.end, session: "watch-" + day)
        mark.uid = id
        mark.confidence = set.confidence
        mark.reps = set.reps
        mark.kg = set.kg
        if set.counted == nil { mark.note = "segnata al polso" }
        if let previous = before.last(where: { $0.status != .eliminata && $0.endedAt <= set.start }) {
            let rest = set.start.timeIntervalSince(previous.endedAt)
            mark.restBefore = rest < 1800 ? rest : 0
        }
        // pressed on the iPhone too, for the same set
        if let manual = logs.last(where: { $0.createdAt >= set.start && $0.createdAt <= set.end.addingTimeInterval(30) }), store.detected(for: manual) == nil {
            mark.index = manual.index
            mark.logDate = manual.createdAt
            manual.reps = set.reps
            manual.kg = set.kg
        } else {
            let log = SetLog(day: day, exercise: exercise, index: mark.index, reps: set.reps, kg: set.kg, rir: 2)
            log.createdAt = set.end
            mark.logDate = set.end
            context.insert(log)
            if day == DayId.string(clock()) { SetLogger.reward(context: context) }
        }
        // typed by the user = certain; counted = certain only where the count has been measured
        let reliable = store.accuracy(source: .orologio).contains { $0.exercise == exercise && $0.reliable }
        let measured = set.confidence == .alta && (reliable || SensorSupport.measuredAtTheWrist(exercise))
        mark.status = set.corrected ? .corretta : set.counted == nil || measured ? .confermata : .provvisoria
        store.context.insert(mark)
        if set.corrected { learned(mark) } else { settle(mark) }
    }

    /// What the session asked for, for "Previsto e fatto": written with its first set.
    private func rememberPlan(of exercise: String, on day: String) {
        guard day == DayId.string(clock()), store.fetch(where: #Predicate<SetPlan> { $0.day == day && $0.exercise == exercise }).isEmpty else { return }
        let phase = Progression.phase(), logs = fetch(nil)
        guard let slots = WorkoutPlan.days.map({ AutoPlan.slots($0, phase: phase) }).first(where: { $0.contains { $0.exercise.name == exercise } }) else { return }
        for slot in slots {
            let e = slot.exercise
            store.remember(SetPlan(day: day, exercise: e.name, sets: e.sets, minReps: e.minReps, maxReps: e.maxReps,
                                   kg: LoadAdvisor.start(e, dayName: slot.dayName, logs: logs).kg, rest: slot.rest))
        }
    }

    // MARK: Load and next set

    /// Load written in the field by the user, or the one worked out from the last sessions.
    private func load(_ slot: PlanSlot) -> Double {
        let e = slot.exercise
        if let kg = loads[e.name] { return kg }
        let logs = fetch(nil), today = DayId.string(clock())
        var kg = LoadAdvisor.start(e, dayName: slot.dayName, logs: logs).kg
        if let last = logs.last(where: { $0.exercise == e.name && $0.day == today }) { kg = AutoProgress.nextLoad(e, kg: last.kg, reps: last.reps) }
        loads[e.name] = kg
        return kg
    }

    /// The user wrote another load in the plan.
    func typed(_ exercise: String, kg: Double) {
        guard running, loads[exercise] != kg else { return }
        loads[exercise] = kg
        refreshNext()
    }

    /// Also after a set logged by hand.
    func refreshNext() {
        guard running else { return }
        let logs = todayLogs()
        let done = Dictionary(grouping: logs, by: \.exercise).mapValues(\.count)
        // the strip shows the real next set, even when the sensor cannot see it
        next = AutoPlan.next(slots, done: done, last: logs.last?.exercise, sees: { _ in true }).map {
            Next(label: $0.slot.label, exercise: $0.slot.exercise.name, pattern: $0.slot.exercise.pattern, set: $0.set, of: $0.slot.exercise.sets, kg: load($0.slot))
        }
    }

    /// Whether the devices in use can see an exercise.
    func support(_ name: String) -> SensorSupport? {
        guard let e = slots.first(where: { $0.exercise.name == name })?.exercise else { return nil }
        let levels = lanes.map { SensorSupport.of(e, source: $0.source.kind) }
        for level in [SensorSupport.misurato, .daVerificare] where levels.contains(level) { return level }
        return levels.first
    }

    // MARK: Corrections

    private func log(of mark: DetectedSet) -> SetLog? {
        let day = mark.day, exercise = mark.exercise
        return fetch(#Predicate { $0.day == day && $0.exercise == exercise }).first { abs($0.createdAt.timeIntervalSince(mark.logDate)) < 0.01 }
    }

    /// The store of the plan is needed also after the session has ended (the list at the end of the workout).
    func use(_ context: ModelContext) { if self.context == nil { self.context = context } }

    func confirm(_ mark: DetectedSet) {
        if mark.status == .provvisoria { mark.status = .confermata }
        learned(mark)
    }

    func correct(_ mark: DetectedSet, reps: Int) {
        guard reps > 0, reps <= 100 else { return }
        mark.reps = reps
        mark.status = .corretta
        log(of: mark)?.reps = reps
        learned(mark)
    }

    func correct(_ mark: DetectedSet, kg: Double) {
        mark.kg = max(0, kg)
        log(of: mark)?.kg = mark.kg
        settle(mark)
    }

    func correct(_ mark: DetectedSet, rir: Int) {
        log(of: mark)?.rir = rir
        settle(mark)
    }

    func rir(_ mark: DetectedSet) -> Int { log(of: mark)?.rir ?? 2 }

    /// Exercises of today's session, to move a set written on the wrong one.
    var exercises: [String] { slots.map(\.exercise.name) }

    /// The set was of another exercise: it moves there with that exercise's load, and the next ones are recognised by it.
    func move(_ mark: DetectedSet, to exercise: String) {
        guard exercise != mark.exercise, let slot = slots.first(where: { $0.exercise.name == exercise }), let log = log(of: mark) else { return }
        let before = mark.exercise
        mark.exercise = exercise
        mark.kg = load(slot)
        mark.plannedMin = slot.exercise.minReps
        mark.plannedMax = slot.exercise.maxReps
        mark.plannedKg = mark.kg
        log.exercise = exercise
        log.kg = mark.kg
        try? context?.save()
        for name in [before, exercise] { renumber(name, day: mark.day) }
        mark.index = log.index
        settle(mark)
    }

    private func renumber(_ exercise: String, day: String) {
        for (i, set) in fetch(#Predicate { $0.day == day && $0.exercise == exercise }).enumerated() { set.index = i + 1 }
    }

    /// There was no set: out of the plan. It teaches nothing about the reps of that exercise.
    func remove(_ mark: DetectedSet) {
        if let log = log(of: mark) { context?.delete(log) }
        mark.status = .eliminata
        renumber(mark.exercise, day: mark.day)
        if last?.uid == mark.uid { last = nil }
        settle(mark)
    }

    /// Corrected from the history or from the chips of the plan instead of the strip.
    func edited(_ log: SetLog) {
        guard let mark = store.detected(for: log) else { return }
        mark.kg = log.kg
        if mark.reps != log.reps {
            mark.reps = log.reps
            mark.status = .corretta
        }
        confirm(mark)
    }

    func deleted(_ log: SetLog) {
        guard let mark = store.detected(for: log) else { return }
        mark.status = .eliminata
        if last?.uid == mark.uid { last = nil }
        store.save()
    }

    private func learned(_ mark: DetectedSet) {
        store.learn(origin: mark.uid, exercise: mark.exercise, source: mark.source, counted: mark.counted, actual: mark.reps)
        settle(mark)
    }

    /// Saves, and brings the next load up to date when this was the last set of its exercise.
    private func settle(_ mark: DetectedSet) {
        if running, let slot = slots.first(where: { $0.exercise.name == mark.exercise }), let newest = todayLogs().last(where: { $0.exercise == mark.exercise }) {
            let sure = mark.status == .confermata || mark.status == .corretta
            loads[mark.exercise] = sure ? AutoProgress.nextLoad(slot.exercise, kg: newest.kg, reps: newest.reps) : newest.kg
        }
        try? context?.save()
        store.save()
        refreshNext()
        WatchLink.shared.refresh()
    }

    /// Sets of a day still to be checked.
    func toCheck(on day: String) -> [DetectedSet] { store.detected(on: day).filter { $0.status == .provvisoria } }
}

extension CountedSet {
    /// As the watch sent it.
    init(_ set: WatchSet) {
        let gaps = zip(set.times.dropFirst(), set.times).map { $0 - $1 }, o = set.orientation
        self.init(start: 0, end: set.end.timeIntervalSince(set.start), reps: set.counted ?? 0, period: gaps.isEmpty ? 0 : RepMath.median(gaps),
                  similarity: 0, periodicity: 0, times: set.times, disagreement: 0, orientation: o.count == 3 ? SIMD3(o[0], o[1], o[2]) : .zero)
    }
}
