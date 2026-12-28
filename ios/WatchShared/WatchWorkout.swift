import Foundation
#if canImport(Combine)
import Combine
#endif

/// The session as the watch lives it: which exercise, how many reps, how much rest. No sensors, no screen and no
/// connection in here: they are plugged in from outside, so the whole session can be tested.
@MainActor
final class WatchWorkout: ObservableObject {
    enum Phase: Equatable {
        case idle
        case exercise
        case rest(from: Date, until: Date)
        case finished
    }

    enum Event {
        /// A set has been written, pressed or counted by itself.
        case logged(automatic: Bool)
        case restOver, finished
    }

    @Published private(set) var plan: WatchPlan?
    @Published private(set) var phase = Phase.idle
    @Published private(set) var dayIndex = 0
    @Published private(set) var item: WatchPlan.Item?
    /// Reps the engine sees right now, provisional.
    @Published private(set) var live: Int?
    @Published private(set) var reps = 0
    @Published private(set) var kg = 0.0
    @Published private(set) var last: WatchSet?
    /// Sets of this session, for the last screen.
    @Published private(set) var session: [WatchSet] = []

    /// Vibrations.
    var onEvent: (Event) -> Void = { _ in }
    /// To the iPhone, now or as soon as it can be reached.
    var onSend: (WatchSet) -> Void = { _ in }

    /// Written here, not yet confirmed by the iPhone.
    private var outbox: [WatchSet] = []
    private var engine = RepEngine()
    /// The user has set the reps by hand: the count does not overwrite them.
    private var typed = false
    private var loads: [String: Double] = [:]
    private var exerciseSince = Date.distantPast
    private var lockedUntil = Date.distantPast
    private var lastEnd = Date.distantPast
    private var lastLook = 0.0
    private let defaults: UserDefaults?

    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        if let data = defaults?.data(forKey: WatchPlan.key) { plan = try? JSONDecoder().decode(WatchPlan.self, from: data) }
        if let data = defaults?.data(forKey: "outbox") { outbox = (try? JSONDecoder().decode([WatchSet].self, from: data)) ?? [] }
        dayIndex = plan?.today ?? 0
    }

    var day: WatchPlan.Day? {
        guard let days = plan?.days, !days.isEmpty else { return nil }
        return days[min(max(dayIndex, 0), days.count - 1)]
    }

    var isRunning: Bool { phase != .idle }

    // MARK: Plan

    /// A new plan from the iPhone. In the middle of a session it updates loads and sets done, not what is on screen.
    func receive(_ new: WatchPlan) {
        plan = new
        outbox.removeAll { new.known.contains($0.id) }
        save()
        if phase == .idle {
            dayIndex = new.today
        } else if let now = item, let fresh = day?.items.first(where: { $0.id == now.id }) {
            // the load comes down on the iPhone after a set under the range: unless it was chosen here
            if loads[fresh.name] == nil { kg = fresh.kg }
            item = fresh
        }
    }

    func choose(day index: Int) {
        guard phase == .idle, let n = plan?.days.count, n > 0 else { return }
        dayIndex = (index % n + n) % n
    }

    func done(_ item: WatchPlan.Item, now: Date = .now) -> Int {
        let today = WatchPlan.dayId(now)
        let written = plan?.date == today ? item.done : 0
        let known = Set(plan?.known ?? [])
        return written + outbox.filter { $0.day == today && $0.exercise == item.name && !$0.deleted && !known.contains($0.id) }.count
    }

    /// The jump set in progress first, then the next ones in order; inside it, the exercise that is behind.
    private func next(after last: WatchPlan.Item?, now: Date) -> WatchPlan.Item? {
        let open = (day?.items ?? []).filter { done($0, now: now) < $0.sets }
        guard let first = open.first else { return nil }
        let block = open.contains { $0.block == last?.block } ? last?.block : first.block
        return open.filter { $0.block == block }.min { done($0, now: now) < done($1, now: now) }
    }

    // MARK: Session

    func start(now: Date = .now) {
        guard phase == .idle || phase == .finished else { return }
        session = []
        last = nil
        loads = [:]
        lastEnd = now
        engine = RepEngine()
        lastLook = 0
        guard let first = next(after: nil, now: now) else {
            phase = .finished
            return
        }
        prepare(first, now: now)
        phase = .exercise
    }

    private func prepare(_ new: WatchPlan.Item, now: Date) {
        item = new
        reps = new.target
        kg = loads[new.name] ?? new.kg
        typed = false
        live = nil
        exerciseSince = now
    }

    /// Set number shown: "Serie 2 di 3".
    func number(now: Date = .now) -> Int { item.map { min(done($0, now: now) + 1, $0.sets) } ?? 1 }

    func set(reps value: Int) {
        reps = min(max(value, 1), 100)
        typed = true
    }

    func set(kg value: Double) {
        guard let item else { return }
        kg = min(max(value, 0), 500)
        loads[item.name] = kg
    }

    /// What the big number shows: the count while it is running, else the reps to do or those just typed.
    var shownReps: Int { typed ? reps : live ?? reps }

    /// "Fatta".
    func finishSet(now: Date = .now) {
        // the watch has just written this set by itself: the tap was meant for that one
        guard phase == .exercise, let item, now >= lockedUntil else { return }
        let length = engine.now
        let found = item.counting == .no ? nil : engine.finish().last { now.addingTimeInterval($0.start - length) >= lastEnd }
        engine = RepEngine()
        lastLook = 0
        if let found {
            write(item, found: found, start: now.addingTimeInterval(found.start - length), end: now, automatic: false, now: now)
        } else {
            write(item, found: nil, start: max(exerciseSince, now.addingTimeInterval(-90)), end: now, automatic: false, now: now)
        }
    }

    /// Accelerations of the wrist. A set that ends is written by itself.
    func add(_ samples: [MotionSample], now: Date = .now) {
        guard phase != .idle, phase != .finished else { return }
        let sets = engine.add(samples)
        for found in sets {
            guard let item, item.counting != .no, phase != .finished else { continue }
            let start = now.addingTimeInterval(found.start - engine.now), end = now.addingTimeInterval(found.end - engine.now)
            guard start >= lastEnd else { continue }
            write(item, found: found, start: start, end: end, automatic: true, now: now)
        }
        guard engine.now - lastLook >= 1 else { return }
        lastLook = engine.now
        let seen = item?.counting == .no ? nil : engine.current()
        let mine = seen.flatMap { now.addingTimeInterval($0.start - engine.now) >= lastEnd ? $0.reps : nil }
        // the first set after the rest has started: no need to press anything
        if mine != nil, case .rest = phase { phase = .exercise }
        let shown = mine.map { max(1, $0 + (item?.offset ?? 0)) }
        if shown != live { live = shown }
    }

    private func write(_ item: WatchPlan.Item, found: CountedSet?, start: Date, end: Date, automatic: Bool, now: Date) {
        let counted = found.map { max(1, $0.reps + item.offset) }
        var set = WatchSet(day: WatchPlan.dayId(now), exercise: item.name, reps: typed ? reps : counted ?? reps, kg: kg, start: start, end: end)
        if let found {
            set.counted = found.reps
            set.confidence = found.confidence
            set.orientation = [found.orientation.x, found.orientation.y, found.orientation.z]
            set.times = found.times.map { $0 - found.start }
            set.corrected = typed && reps != counted
        }
        outbox.append(set)
        session.append(set)
        last = set
        lastEnd = end
        lockedUntil = automatic ? now.addingTimeInterval(3) : now.addingTimeInterval(1)
        save()
        onSend(set)

        let block = (day?.items ?? []).filter { $0.block == item.block }
        let round = done(item, now: now)
        let roundOver = block.allSatisfy { done($0, now: now) >= min(round, $0.sets) }
        guard let following = next(after: item, now: now) else {
            live = nil
            phase = .finished
            onEvent(.finished)
            return
        }
        prepare(following, now: now)
        let until = end.addingTimeInterval(Double(item.rest))
        // inside a jump set there is no rest: straight to the other exercise
        phase = roundOver && until > now.addingTimeInterval(3) ? .rest(from: end, until: until) : .exercise
        onEvent(.logged(automatic: automatic))
    }

    /// Once a second.
    func tick(now: Date = .now) {
        guard case let .rest(_, until) = phase, now >= until else { return }
        phase = .exercise
        exerciseSince = now
        onEvent(.restOver)
    }

    func skipRest(now: Date = .now) {
        guard case .rest = phase else { return }
        phase = .exercise
        exerciseSince = now
    }

    func addRest(_ seconds: Double) {
        guard case let .rest(from, until) = phase else { return }
        phase = .rest(from: from, until: until.addingTimeInterval(seconds))
    }

    /// The machine is busy, or this exercise is not for today: the next one, without writing anything.
    func skipExercise(now: Date = .now) {
        guard let items = day?.items, let item, let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        let order = items[(i + 1)...] + items[..<i]
        guard let other = order.first(where: { done($0, now: now) < $0.sets }) else { return }
        prepare(other, now: now)
        phase = .exercise
    }

    func stop() {
        live = nil
        phase = .finished
    }

    func close() {
        phase = .idle
        item = nil
        last = nil
        dayIndex = plan?.today ?? dayIndex
    }

    // MARK: Corrections of the last set

    func correctLast(reps: Int, kg: Double) {
        guard var set = last, reps > 0, set.reps != reps || set.kg != kg else { return }
        if set.reps != reps { set.corrected = set.counted != nil }
        set.reps = reps
        if set.kg != kg {
            set.kg = kg
            loads[set.exercise] = kg
            if item?.name == set.exercise { self.kg = kg }
        }
        replace(set)
        last = set
    }

    /// There was no set: back to that exercise.
    func deleteLast(now: Date = .now) {
        guard var set = last else { return }
        set.deleted = true
        replace(set)
        session.removeAll { $0.id == set.id }
        last = nil
        // the iPhone had already written it: one less until its next plan
        if let known = plan?.known, known.contains(set.id) { uncount(set.exercise) }
        if let back = day?.items.first(where: { $0.name == set.exercise }) {
            prepare(back, now: now)
            phase = .exercise
        }
    }

    private func uncount(_ exercise: String) {
        guard var p = plan else { return }
        for d in p.days.indices {
            for i in p.days[d].items.indices where p.days[d].items[i].name == exercise { p.days[d].items[i].done = max(0, p.days[d].items[i].done - 1) }
        }
        plan = p
    }

    private func replace(_ set: WatchSet) {
        if let i = outbox.firstIndex(where: { $0.id == set.id }) { outbox[i] = set }
        if let i = session.firstIndex(where: { $0.id == set.id }) { session[i] = set }
        save()
        onSend(set)
    }

    private func save() {
        // a week is more than enough for an iPhone left at home
        outbox.removeAll { $0.end < Date.now.addingTimeInterval(-7 * 86400) }
        defaults?.set(try? JSONEncoder().encode(plan), forKey: WatchPlan.key)
        defaults?.set(try? JSONEncoder().encode(outbox), forKey: "outbox")
    }
}
