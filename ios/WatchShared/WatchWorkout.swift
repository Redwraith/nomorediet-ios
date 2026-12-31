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
        /// The exercise is on screen and waits for "Inizia": nothing is counted.
        case ready
        /// Between "Inizia" and "Fine": the only moment when reps are counted.
        case exercise
        case rest(from: Date, until: Date)
        case finished
    }

    enum Event {
        case began
        /// A set has been written.
        case logged
        /// The reps have stopped for a while and "Fine" has not been pressed.
        case stillOpen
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
    /// The last set was to be counted and no reps were recognised: it has the reps planned, to be checked.
    @Published private(set) var missed = false
    /// Sets of this session, for the last screen.
    @Published private(set) var session: [WatchSet] = []

    /// Vibrations.
    var onEvent: (Event) -> Void = { _ in }
    /// To the iPhone, now or as soon as it can be reached.
    var onSend: (WatchSet) -> Void = { _ in }
    var onSets: (WatchSetsEdit) -> Void = { _ in }

    /// Written here, not yet confirmed by the iPhone.
    private var outbox: [WatchSet] = []
    private var engine = RepEngine()
    /// The user has set the reps by hand: the count does not overwrite them.
    private var typed = false
    /// Loads and reps chosen here, by exercise: they last until tomorrow, also if the app is closed.
    private struct Choices: Codable {
        var day = ""
        var loads: [String: Double] = [:]
        var goals: [String: Int] = [:]
    }
    private var choices = Choices()
    private var began = Date.distantPast
    /// The same button starts and ends: a double tap must not do both.
    private var lockedUntil = Date.distantPast
    /// Sets the engine has closed since "Inizia".
    private var heard: [CountedSet] = []
    private var lastLook = 0.0
    private let defaults: UserDefaults?

    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        if let data = defaults?.data(forKey: WatchPlan.key) { plan = try? JSONDecoder().decode(WatchPlan.self, from: data) }
        if let data = defaults?.data(forKey: "outbox") { outbox = (try? JSONDecoder().decode([WatchSet].self, from: data)) ?? [] }
        if let data = defaults?.data(forKey: "choices") { choices = (try? JSONDecoder().decode(Choices.self, from: data)) ?? Choices() }
        dayIndex = plan?.today ?? 0
    }

    var day: WatchPlan.Day? {
        guard let days = plan?.days, !days.isEmpty else { return nil }
        return days[min(max(dayIndex, 0), days.count - 1)]
    }

    var isRunning: Bool { phase != .idle }

    // MARK: Plan

    /// A new plan from the iPhone. In the middle of a session it follows the changes without touching the set being done.
    func receive(_ new: WatchPlan, now: Date = .now) {
        let current = day?.name
        plan = new
        outbox.removeAll { new.known.contains($0.id) }
        save()
        guard phase != .idle else {
            dayIndex = new.today
            return
        }
        // days added, removed or moved: the session stays on its own
        if let i = new.days.firstIndex(where: { $0.name == current }) { dayIndex = i }
        guard let old = item, let items = day?.items else { return }
        if let fresh = items.first(where: { $0.id == old.id }) ?? items.first(where: { $0.name == old.name }) {
            // the load comes down on the iPhone after a set under the range: unless it was chosen here
            if choices.loads[fresh.name] == nil { kg = fresh.kg }
            if fresh.target != old.target, phase != .exercise, !typed { reps = goal(fresh) }
            item = fresh
            return
        }
        // swapped or removed: a set already begun ends as it is, otherwise what took its place, or the next one
        switch phase {
        case .ready, .rest:
            let swapped = items.first { $0.label == old.label && done($0, now: now) < $0.sets }
            if let other = swapped ?? next(after: old, now: now) {
                prepare(other)
            } else {
                phase = .finished
                onEvent(.finished)
            }
        case .idle, .exercise, .finished: break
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

    /// Today's sets of an exercise, oldest first: those in the diary and those the iPhone has not received yet.
    func sets(of item: WatchPlan.Item, now: Date = .now) -> [WatchPlan.Done] {
        let today = WatchPlan.dayId(now)
        let mine = { (list: [WatchSet]) in list.filter { $0.day == today && $0.exercise == item.name } }
        var out = plan?.date == today ? item.log ?? mine(session).map(\.done) : []
        for set in mine(outbox) {
            out.removeAll { $0.id == set.id }
            if !set.deleted { out.append(set.done) }
        }
        return out.sorted { $0.at < $1.at }
    }

    /// Every set the day asks for is done.
    func isComplete(now: Date = .now) -> Bool {
        guard let items = day?.items, !items.isEmpty else { return false }
        return items.allSatisfy { done($0, now: now) >= $0.sets }
    }

    // MARK: Changes to the plan of today

    func load(_ item: WatchPlan.Item) -> Double { choices.loads[item.name] ?? item.kg }
    func goal(_ item: WatchPlan.Item) -> Int { choices.goals[item.name] ?? item.target }

    /// Yesterday's choices do not count today.
    func expire(now: Date = .now) {
        let today = WatchPlan.dayId(now)
        guard phase == .idle || phase == .finished, choices.day != today else { return }
        choices = Choices(day: today)
    }

    func change(_ exercise: WatchPlan.Item, kg value: Double, now: Date = .now) {
        expire(now: now)
        choices.loads[exercise.name] = min(max(value, 0), 500)
        if item?.name == exercise.name { kg = load(exercise) }
        save()
    }

    func change(_ exercise: WatchPlan.Item, goal value: Int, now: Date = .now) {
        expire(now: now)
        choices.goals[exercise.name] = min(max(value, 1), 100)
        if item?.name == exercise.name, phase != .exercise { reps = goal(exercise) }
        save()
    }

    /// Sets belong to the jump set, as on the iPhone: its exercises go together.
    func change(_ exercise: WatchPlan.Item, sets value: Int) {
        guard var p = plan, let day, let d = p.days.firstIndex(where: { $0.id == day.id }) else { return }
        let mine = p.days[d].items.indices.filter { p.days[d].items[$0].block == exercise.block }
        let wanted = min(max(value, 1), 10), now = mine.map { p.days[d].items[$0].sets }.max() ?? wanted
        guard wanted != now else { return }
        for i in mine { p.days[d].items[i].sets = min(max(p.days[d].items[i].sets + wanted - now, 1), 10) }
        plan = p
        refreshItem()
        save()
        onSets(WatchSetsEdit(day: day.name, block: exercise.set, sets: wanted))
    }

    private func refreshItem() {
        if let now = item, let fresh = day?.items.first(where: { $0.id == now.id }) { item = fresh }
    }

    /// The jump set in progress first, then the next ones in order; inside it, the exercise that is behind.
    private func next(after last: WatchPlan.Item?, now: Date) -> WatchPlan.Item? {
        let open = (day?.items ?? []).filter { done($0, now: now) < $0.sets }
        guard let first = open.first else { return nil }
        let block = open.contains { $0.block == last?.block } ? last?.block : first.block
        return open.filter { $0.block == block }.min { done($0, now: now) < done($1, now: now) }
    }

    // MARK: Session

    /// From the exercise chosen, or from the first one with sets left. During a session it moves to that exercise.
    func start(at chosen: WatchPlan.Item? = nil, now: Date = .now) {
        if phase == .exercise { return }
        if phase != .idle, phase != .finished {
            guard let chosen else { return }
            prepare(chosen)
            phase = .ready
            return
        }
        expire(now: now)
        session = []
        last = nil
        missed = false
        lockedUntil = .distantPast
        guard let first = chosen ?? next(after: nil, now: now) else {
            phase = .finished
            return
        }
        prepare(first)
        phase = .ready
    }

    private func prepare(_ new: WatchPlan.Item) {
        item = new
        reps = goal(new)
        kg = load(new)
        typed = false
        live = nil
    }

    /// The exercise already has all its sets.
    func isExtra(now: Date = .now) -> Bool { item.map { done($0, now: now) >= $0.sets } ?? false }

    /// Set number shown: "Serie 2 di 3".
    func number(now: Date = .now) -> Int { item.map { min(done($0, now: now) + 1, $0.sets) } ?? 1 }

    func set(reps value: Int) {
        reps = min(max(value, 1), 100)
        typed = true
    }

    func set(kg value: Double) {
        guard let item else { return }
        kg = min(max(value, 0), 500)
        choices.loads[item.name] = kg
    }

    /// What the big number shows: the count of the set being done, else the reps to do or those just typed.
    var shownReps: Int {
        if typed || phase != .exercise || item?.counting == .no { return reps }
        return live ?? 0
    }

    /// "Inizia A1": from here the wrist counts, and only until "Fine".
    func begin(now: Date = .now) {
        guard now >= lockedUntil else { return }
        switch phase {
        case .ready, .rest: break
        case .idle, .exercise, .finished: return
        }
        engine = RepEngine()
        heard = []
        lastLook = 0
        live = nil
        // reps chosen before starting are the goal: the count still has the last word
        if item?.counting != .no { typed = false }
        began = now
        lockedUntil = now.addingTimeInterval(1)
        phase = .exercise
        onEvent(.began)
    }

    /// Pressed by mistake: nothing is written.
    func cancelSet() {
        guard phase == .exercise else { return }
        live = nil
        phase = .ready
    }

    /// "Fine A1".
    func finishSet(now: Date = .now) {
        guard phase == .exercise, let item, now >= lockedUntil else { return }
        let length = engine.now
        // in between there may be a gesture that looked like a set: the real one has more reps
        let found = item.counting == .no ? nil : (heard + engine.finish()).max { $0.reps < $1.reps }
        write(item, found: found, start: found.map { now.addingTimeInterval($0.start - length) } ?? began, now: now)
    }

    /// Accelerations of the wrist. Outside a set they are thrown away: resting and walking about are nobody's reps.
    func add(_ samples: [MotionSample], now: Date = .now) {
        guard phase == .exercise, let item, item.counting != .no else { return }
        let ended = engine.add(samples)
        if !ended.isEmpty {
            // still for a while after the last rep: the set stays open until "Fine", with a reminder
            if heard.isEmpty { onEvent(.stillOpen) }
            heard += ended
        }
        guard engine.now - lastLook >= 1 else { return }
        lastLook = engine.now
        guard let most = (heard + [engine.current()].compactMap { $0 }).map(\.reps).max() else { return }
        let shown = max(1, most + item.offset)
        if shown != live { live = shown }
    }

    private func write(_ item: WatchPlan.Item, found: CountedSet?, start: Date, now: Date) {
        let counted = found.map { max(1, $0.reps + item.offset) }
        let end = found.map { min(now, start.addingTimeInterval($0.end - $0.start)) } ?? now
        var set = WatchSet(day: WatchPlan.dayId(now), exercise: item.name, reps: typed ? reps : counted ?? reps, kg: kg, start: start, end: end)
        if let found {
            set.counted = found.reps
            set.confidence = found.confidence
            set.orientation = [found.orientation.x, found.orientation.y, found.orientation.z]
            set.times = found.times.map { $0 - found.start }
            set.corrected = typed && reps != counted
        }
        missed = found == nil && !typed && item.counting != .no
        outbox.append(set)
        session.append(set)
        last = set
        lockedUntil = now.addingTimeInterval(1)
        live = nil
        save()
        onSend(set)

        let block = (day?.items ?? []).filter { $0.block == item.block }
        let round = done(item, now: now)
        let roundOver = block.allSatisfy { done($0, now: now) >= min(round, $0.sets) }
        guard let following = next(after: item, now: now) else {
            phase = .finished
            onEvent(.finished)
            return
        }
        prepare(following)
        // inside a jump set there is no rest: the other exercise waits for its own "Inizia"
        phase = roundOver && item.rest > 0 ? .rest(from: now, until: now.addingTimeInterval(Double(item.rest))) : .ready
        onEvent(.logged)
    }

    /// Once a second.
    func tick(now: Date = .now) {
        guard case let .rest(_, until) = phase, now >= until else { return }
        phase = .ready
        onEvent(.restOver)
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
        prepare(other)
        phase = .ready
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

    // MARK: Corrections, of the last set or of any set of today

    private func find(_ id: UUID) -> WatchSet? {
        if let set = session.first(where: { $0.id == id }) ?? outbox.first(where: { $0.id == id }) { return set }
        guard let plan else { return nil }
        for item in plan.days.flatMap(\.items) {
            if let set = item.log?.first(where: { $0.id == id }) {
                return WatchSet(id: id, day: plan.date, exercise: item.name, reps: set.reps, kg: set.kg, start: set.at, end: set.at, at: set.at)
            }
        }
        return nil
    }

    func correct(_ id: UUID, reps: Int, kg: Double) {
        guard var set = find(id), reps > 0, set.reps != reps || set.kg != kg else { return }
        if set.reps != reps { set.corrected = set.counted != nil }
        set.reps = reps
        if set.kg != kg {
            set.kg = kg
            // the load of the last set is the one of the next
            if last?.id == id {
                choices.loads[set.exercise] = kg
                if item?.name == set.exercise { self.kg = kg }
            }
        }
        if last?.id == id {
            last = set
            missed = false
        }
        replace(set)
    }

    /// There was no set. If it was the last one of the session, back to that exercise.
    func remove(_ id: UUID) {
        guard var set = find(id) else { return }
        set.deleted = true
        replace(set)
        session.removeAll { $0.id == id }
        guard last?.id == id else { return }
        last = nil
        missed = false
        switch phase {
        case .ready, .rest:
            guard let back = day?.items.first(where: { $0.name == set.exercise }) else { return }
            prepare(back)
            phase = .ready
        case .idle, .exercise, .finished: break
        }
    }

    private func replace(_ set: WatchSet) {
        if let i = outbox.firstIndex(where: { $0.id == set.id }) { outbox[i] = set }
        if let i = session.firstIndex(where: { $0.id == set.id }) { session[i] = set }
        // the iPhone had already written it: the plan here is brought up to date until its next one
        if var p = plan {
            let known = p.known.contains(set.id)
            for d in p.days.indices {
                for i in p.days[d].items.indices where p.days[d].items[i].name == set.exercise {
                    let k = p.days[d].items[i].log?.firstIndex { $0.id == set.id }
                    if set.deleted, known || k != nil { p.days[d].items[i].done = max(0, p.days[d].items[i].done - 1) }
                    guard let k else { continue }
                    if set.deleted { p.days[d].items[i].log?.remove(at: k) } else { p.days[d].items[i].log?[k] = set.done }
                }
            }
            plan = p
            refreshItem()
        }
        save()
        onSend(set)
    }

    private func save() {
        // a week is more than enough for an iPhone left at home
        outbox.removeAll { $0.end < Date.now.addingTimeInterval(-7 * 86400) }
        defaults?.set(try? JSONEncoder().encode(plan), forKey: WatchPlan.key)
        defaults?.set(try? JSONEncoder().encode(outbox), forKey: "outbox")
        defaults?.set(try? JSONEncoder().encode(choices), forKey: "choices")
    }
}

extension WatchSet {
    var done: WatchPlan.Done { .init(id: id, reps: reps, kg: kg, at: end) }
}
