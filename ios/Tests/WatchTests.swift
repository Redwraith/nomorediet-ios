import SwiftData
import XCTest
@testable import Nomorediet

/// The session at the wrist, with simulated reps: no watch needed.
@MainActor
final class WatchWorkoutTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func item(_ label: String, _ block: Int, _ name: String, sets: Int = 2, counting: WatchPlan.Counting = .misurato, offset: Int = 0) -> WatchPlan.Item {
        .init(label: label, block: block, name: name, range: "8–12", sets: sets, target: 10, kg: 20, step: 2.5, rest: 90, counting: counting, offset: offset)
    }

    private func plan(_ items: [WatchPlan.Item], known: [UUID] = []) -> WatchPlan {
        WatchPlan(date: WatchPlan.dayId(start), days: [.init(name: "Giorno 1", focus: "", items: items)], today: 0, known: known)
    }

    private func workout(_ items: [WatchPlan.Item]) -> WatchWorkout {
        let w = WatchWorkout(defaults: nil)
        w.receive(plan(items))
        return w
    }

    /// Half a second at a time, as the sensor does.
    private func feed(_ w: WatchWorkout, _ samples: [MotionSample], from offset: Double = 0, until: Double = .infinity) {
        var i = 0
        while i < samples.count, samples[i].t <= until {
            var batch: [MotionSample] = []
            let end = samples[i].t + 0.5
            while i < samples.count, samples[i].t < end { batch.append(samples[i]); i += 1 }
            let now = start.addingTimeInterval(offset + (batch.last?.t ?? 0))
            w.add(batch, now: now)
            w.tick(now: now)
        }
    }

    private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

    /// "Inizia" just before every set and "Fine" just after, as with a finger.
    func testAWholeSessionWithTheButton() {
        let w = workout([item("A1", 0, "Curl"), item("A2", 0, "Alzate"), item("B1", 1, "Rematore", sets: 1)])
        var sent: [WatchSet] = []
        w.onSend = { sent.append($0) }
        w.start(now: start)
        XCTAssertEqual(w.phase, .ready)
        let signal = SimulatedSignal.signal(sets: [10, 12, 9, 11, 8].map { .init(reps: $0) }, hz: 50, rest: 40, seed: 7)
        var from = 0.0
        for truth in signal.truth {
            feed(w, signal.samples.filter { $0.t > from }, until: truth.start - 2)
            XCTAssertNotEqual(w.phase, .exercise)
            w.begin(now: at(truth.start - 2))
            XCTAssertEqual(w.phase, .exercise)
            feed(w, signal.samples.filter { $0.t > truth.start - 2 }, until: truth.end + 1.5)
            w.finishSet(now: at(truth.end + 1.5))
            from = truth.end + 1.5
        }
        XCTAssertEqual(sent.map(\.exercise), ["Curl", "Alzate", "Curl", "Alzate", "Rematore"])
        for (set, truth) in zip(sent, signal.truth) {
            XCTAssertEqual(Double(set.reps), Double(truth.reps), accuracy: 1)
            XCTAssertNotNil(set.counted)
            XCTAssertEqual(set.end.timeIntervalSince(start), truth.end, accuracy: 3)
        }
        XCTAssertEqual(w.phase, .finished)
    }

    /// The defect: the rest had started and the watch went on counting.
    func testNothingIsCountedOutsideTheTwoTaps() {
        let w = workout([item("A1", 0, "Curl"), item("B1", 1, "Rematore")])
        w.start(now: start)
        let signal = SimulatedSignal.signal(sets: [.init(reps: 10), .init(reps: 12)], hz: 50, rest: 30, seed: 7)
        // a whole set before "Inizia"
        feed(w, signal.samples, until: signal.truth[0].end + 15)
        XCTAssertEqual(w.phase, .ready)
        XCTAssertNil(w.live)
        w.begin(now: at(1000))
        w.finishSet(now: at(1030))
        guard case .rest = w.phase else { return XCTFail("\(w.phase)") }
        // and one during the rest
        feed(w, signal.samples, from: 1031, until: signal.truth[0].end + 15)
        XCTAssertEqual(w.session.count, 1)
        XCTAssertNil(w.live)
        XCTAssertNotEqual(w.phase, .exercise)
    }

    func testTheOtherExerciseWaitsForItsOwnTap() {
        let w = workout([item("A1", 0, "Curl"), item("A2", 0, "Alzate")])
        w.start(now: start)
        w.finishSet(now: at(1))                     // "Fine" without "Inizia" writes nothing
        XCTAssertTrue(w.session.isEmpty)
        w.begin(now: at(2))
        w.finishSet(now: at(2.5))                   // a double tap does not start and end together
        XCTAssertEqual(w.phase, .exercise)
        w.finishSet(now: at(40))
        XCTAssertEqual(w.item?.label, "A2")
        XCTAssertEqual(w.phase, .ready)             // no rest inside a jump set, but no count either
        w.begin(now: at(40.5))
        XCTAssertEqual(w.phase, .ready)
        w.begin(now: at(50))
        w.finishSet(now: at(90))
        XCTAssertEqual(w.phase, .rest(from: at(90), until: at(180)))
        w.begin(now: at(120))                       // the rest can be cut short
        XCTAssertEqual(w.phase, .exercise)
        XCTAssertEqual(w.item?.label, "A1")
    }

    func testAForgottenFineIsRemembered() {
        let w = workout([item("A1", 0, "Curl")])
        var reminders = 0
        w.onEvent = { if case .stillOpen = $0 { reminders += 1 } }
        w.start(now: start)
        w.begin(now: at(0))
        let signal = SimulatedSignal.signal(sets: [.init(reps: 10)], hz: 50, rest: 40, seed: 2)
        feed(w, signal.samples)
        XCTAssertEqual(reminders, 1)
        XCTAssertEqual(w.phase, .exercise)
        XCTAssertEqual(Double(w.live ?? 0), 10, accuracy: 1)
        w.finishSet(now: at(signal.samples.last!.t))
        XCTAssertEqual(Double(w.last?.reps ?? 0), 10, accuracy: 1)
        XCTAssertEqual(w.last?.end.timeIntervalSince(start) ?? 0, signal.truth[0].end, accuracy: 3)
    }

    func testStartedByMistakeAndNotRecognised() {
        let w = workout([item("A1", 0, "Curl")])
        w.start(now: start)
        w.begin(now: at(1))
        w.cancelSet()
        XCTAssertEqual(w.phase, .ready)
        XCTAssertTrue(w.session.isEmpty)
        w.begin(now: at(5))
        XCTAssertEqual(w.shownReps, 0)
        w.finishSet(now: at(30))
        XCTAssertTrue(w.missed)                     // the reps planned, said clearly
        XCTAssertEqual(w.last?.reps, 10)
        w.correct(w.last!.id, reps: 8, kg: 20)
        XCTAssertFalse(w.missed)
    }

    func testStillHandsAreTyped() {
        let w = workout([item("A1", 0, "Leg press", counting: .no)])
        w.start(now: start)
        w.begin(now: start)
        let signal = SimulatedSignal.signal(sets: [.init(reps: 10)], hz: 50, rest: 30, seed: 2)
        feed(w, signal.samples)
        XCTAssertTrue(w.session.isEmpty)
        XCTAssertNil(w.live)
        w.set(reps: 12)
        w.set(kg: 140)
        w.finishSet(now: start.addingTimeInterval(200))
        XCTAssertEqual(w.last?.reps, 12)
        XCTAssertEqual(w.last?.kg, 140)
        XCTAssertNil(w.last?.counted)
        XCTAssertEqual(w.kg, 140)                   // the next set keeps the load chosen
        guard case let .rest(_, until) = w.phase else { return XCTFail("\(w.phase)") }
        XCTAssertEqual(until, start.addingTimeInterval(290))
        w.tick(now: start.addingTimeInterval(289))
        XCTAssertNotEqual(w.phase, .ready)
        w.tick(now: start.addingTimeInterval(290))
        XCTAssertEqual(w.phase, .ready)
    }

    func testTheOffsetLearnedOnThePhone() {
        let w = workout([item("A1", 0, "Lento", offset: 1)])
        w.start(now: start)
        let signal = SimulatedSignal.signal(sets: [.init(reps: 10)], hz: 50, rest: 30, seed: 2)
        w.begin(now: start)
        feed(w, signal.samples)
        w.finishSet(now: start.addingTimeInterval(signal.samples.last!.t))
        XCTAssertEqual(w.last.map { $0.reps - ($0.counted ?? 0) }, 1)
        XCTAssertEqual(w.last?.corrected, false)
    }

    /// The iPhone is in the locker: the watch goes on alone, then the two agree without counting anything twice.
    func testAnIPhoneThatAnswersLater() {
        let items = [item("A1", 0, "Leg press", counting: .no)]
        let w = workout(items)
        w.start(now: start)
        w.begin(now: start)
        w.finishSet(now: start.addingTimeInterval(60))
        XCTAssertEqual(w.done(items[0], now: start), 1)
        var fresh = items
        fresh[0].done = 1
        fresh[0].kg = 17.5                           // brought down on the iPhone
        w.receive(plan(fresh, known: [w.session[0].id]))
        XCTAssertEqual(w.done(fresh[0], now: start), 1)
        XCTAssertEqual(w.kg, 17.5)
        w.finishSet(now: start.addingTimeInterval(200))
        XCTAssertEqual(w.phase, .rest(from: start.addingTimeInterval(60), until: start.addingTimeInterval(150)))
        w.begin(now: start.addingTimeInterval(200))
        w.finishSet(now: start.addingTimeInterval(230))
        XCTAssertEqual(w.phase, .finished)
    }

    func testCorrectAndDelete() {
        let w = workout([item("A1", 0, "Curl"), item("A2", 0, "Alzate")])
        var sent: [WatchSet] = []
        w.onSend = { sent.append($0) }
        w.start(now: start)
        w.begin(now: start)
        w.finishSet(now: start.addingTimeInterval(40))
        w.correct(w.last!.id, reps: 7, kg: 17.5)
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent[1].id, sent[0].id)
        XCTAssertEqual(sent[1].reps, 7)
        w.remove(w.last!.id)
        XCTAssertEqual(sent.last?.deleted, true)
        XCTAssertEqual(w.item?.label, "A1")
        XCTAssertEqual(w.number(now: start.addingTimeInterval(50)), 1)
        XCTAssertTrue(w.session.isEmpty)
    }

    /// Load, reps and sets changed from the list, before starting.
    func testTheListChangesTheSession() {
        let items = [item("A1", 0, "Curl"), item("A2", 0, "Alzate"), item("B1", 1, "Rematore")]
        let w = workout(items)
        var edits: [WatchSetsEdit] = []
        w.onSets = { edits.append($0) }
        w.change(items[2], kg: 42.5, now: start)
        w.change(items[2], goal: 7, now: start)
        w.change(items[0], sets: 3)
        XCTAssertEqual(edits, [WatchSetsEdit(day: "Giorno 1", block: "A", sets: 3)])
        XCTAssertEqual(w.day?.items.map(\.sets), [3, 3, 2])
        w.start(at: w.day?.items[2], now: start)
        XCTAssertEqual(w.item?.label, "B1")
        XCTAssertEqual(w.kg, 42.5)
        XCTAssertEqual(w.reps, 7)
        w.start(at: w.day?.items[0], now: start)     // in the middle of the session it only moves there
        XCTAssertEqual(w.item?.label, "A1")
        w.begin(now: at(5))
        w.start(at: w.day?.items[1], now: at(6))     // not during a set
        XCTAssertEqual(w.item?.label, "A1")
        w.stop()
        w.start(at: w.day?.items[2], now: at(86400)) // tomorrow the plan speaks again
        XCTAssertEqual(w.kg, 20)
    }

    /// The plan changed on the iPhone in the middle of a session.
    func testAPlanChangedDuringTheSession() {
        let curl = item("A1", 0, "Curl"), side = item("A2", 0, "Alzate"), row = item("B1", 1, "Rematore")
        let w = workout([curl, side, row])
        w.start(now: start)
        w.receive(plan([item("A1", 0, "Panca", sets: 4), side, row]), now: start)           // swapped
        XCTAssertEqual(w.item?.name, "Panca")
        XCTAssertEqual(w.item?.sets, 4)
        XCTAssertEqual(w.phase, .ready)
        w.receive(plan([item("A1", 0, "Alzate"), item("B1", 1, "Rematore"), item("C1", 2, "Panca", sets: 3)]), now: start)   // moved
        XCTAssertEqual(w.item?.label, "C1")
        XCTAssertEqual(w.item?.sets, 3)
        // other days before this one: the session stays where it was
        var moved = plan([curl, row])
        moved.days.insert(.init(name: "Nuovo", focus: "", items: [side]), at: 0)
        w.receive(moved, now: start)
        XCTAssertEqual(w.day?.name, "Giorno 1")
        XCTAssertEqual(w.item?.name, "Curl")
        // during a set nothing moves: it is written with the exercise that was being done
        w.begin(now: at(5))
        var sent: [WatchSet] = []
        w.onSend = { sent.append($0) }
        w.receive(plan([row]), now: at(6))
        XCTAssertEqual(w.phase, .exercise)
        XCTAssertEqual(w.item?.name, "Curl")
        w.finishSet(now: at(20))
        XCTAssertEqual(sent.map(\.exercise), ["Curl"])
        XCTAssertEqual(w.item?.name, "Rematore")
        // nothing left to do
        var ended = false
        w.onEvent = { if case .finished = $0 { ended = true } }
        w.receive(plan([]), now: at(30))
        XCTAssertEqual(w.phase, .finished)
        XCTAssertTrue(ended)
    }

    /// Reps turned with the crown before "Inizia" are the goal: they must not hide the count.
    func testTheGoalDoesNotReplaceTheCount() {
        let w = workout([item("A1", 0, "Curl")])
        w.start(now: start)
        w.set(reps: 15)
        w.begin(now: start)
        let signal = SimulatedSignal.signal(sets: [.init(reps: 10)], hz: 50, rest: 30, seed: 2)
        feed(w, signal.samples)
        w.finishSet(now: at(signal.samples.last!.t))
        XCTAssertEqual(Double(w.last?.reps ?? 0), 10, accuracy: 1)
    }

    /// The defect: the plan finished, and only "0 serie" to see. The sets come back from the iPhone's diary too.
    func testTheFinishedPlanCanBeSeenAndCorrected() {
        let old = UUID()
        var one = item("A1", 0, "Curl", sets: 1), two = item("B1", 1, "Leg press", sets: 1, counting: .no)
        one.done = 1
        one.log = [.init(id: old, reps: 9, kg: 20, at: at(-600))]
        two.log = []
        let w = workout([one, two])
        var sent: [WatchSet] = []
        w.onSend = { sent.append($0) }
        XCTAssertFalse(w.isComplete(now: start))
        w.start(now: start)
        XCTAssertEqual(w.item?.label, "B1")
        w.begin(now: start)
        w.finishSet(now: at(60))
        XCTAssertTrue(w.isComplete(now: at(60)))
        w.close()
        func sets(_ i: Int) -> [WatchPlan.Done] { w.sets(of: w.day!.items[i], now: at(60)) }
        XCTAssertEqual(sets(0).map(\.reps), [9])
        XCTAssertEqual(sets(1).map(\.reps), [10])
        w.correct(old, reps: 11, kg: 22.5)
        XCTAssertEqual(sets(0).map(\.reps), [11])
        XCTAssertEqual(sent.last?.id, old)
        XCTAssertEqual(sent.last?.at, at(-600))
        w.remove(old)
        XCTAssertTrue(sets(0).isEmpty)
        XCTAssertEqual(w.done(w.day!.items[0], now: at(60)), 0)
        XCTAssertFalse(w.isComplete(now: at(60)))
        // the iPhone confirms the other one: seen once
        let mine = sets(1)[0]
        two.done = 1
        two.log = [mine]
        w.receive(plan([one, two], known: [mine.id]))
        XCTAssertEqual(sets(1), [mine])
        // all done: starting shows the end, choosing an exercise adds a set
        w.start(now: at(100))
        XCTAssertEqual(w.phase, .finished)
        w.start(at: w.day?.items[1], now: at(100))
        XCTAssertTrue(w.isExtra(now: at(100)))
        w.begin(now: at(101))
        w.finishSet(now: at(130))
        XCTAssertEqual(w.phase, .finished)
        XCTAssertEqual(w.sets(of: w.day!.items[1], now: at(130)).count, 2)
    }

    func testBusyMachine() {
        let w = workout([item("A1", 0, "Curl"), item("B1", 1, "Rematore")])
        w.start(now: start)
        w.skipExercise(now: start)
        XCTAssertEqual(w.item?.label, "B1")
        XCTAssertEqual(w.phase, .ready)
        XCTAssertTrue(w.session.isEmpty)
    }
}

/// The iPhone side: what arrives from the wrist becomes sets of the diary, once.
@MainActor
final class WatchOnTheIPhoneTests: XCTestCase {
    private let curl = "Curl su panca inclinata"
    private var container: ModelContainer!
    private var auto: AutoSets!

    override func setUp() async throws {
        container = try ModelContainer(for: FoodEntry.self, WeightEntry.self, SavedMeal.self, CustomFood.self, SetLog.self, DayInfo.self,
                                       configurations: ModelConfiguration("orologio", isStoredInMemoryOnly: true))
        auto = AutoSets(store: SensorStore(inMemory: true))
        AutoSets.fromWatch = []
    }

    override func tearDown() async throws { AutoSets.fromWatch = [] }

    private var logs: [SetLog] { (try? container.mainContext.fetch(FetchDescriptor<SetLog>(sortBy: [SortDescriptor(\.createdAt)]))) ?? [] }

    private func set(_ reps: Int, kg: Double = 12, counted: Int? = nil, ago: Double = 60) -> WatchSet {
        let end = Date.now.addingTimeInterval(-ago)
        return WatchSet(day: DayId.string(end), exercise: curl, reps: reps, kg: kg, start: end.addingTimeInterval(-30), end: end, counted: counted,
                        confidence: .media, orientation: [0, 1, 0], times: [1, 4, 7, 10])
    }

    func testASetArrivesOnceHoweverManyTimesItIsSent() {
        let first = set(12, counted: 12)
        auto.add(watch: first, context: container.mainContext)
        auto.add(watch: first, context: container.mainContext)
        XCTAssertEqual(logs.map(\.reps), [12])
        XCTAssertEqual(logs.first?.kg, 12)
        XCTAssertEqual(AutoSets.fromWatch, [first.id])
        let mark = auto.store.detected(on: first.day).first
        XCTAssertEqual(mark?.source, .orologio)
        XCTAssertEqual(mark?.confidence, .media)
        XCTAssertEqual(mark?.status, .provvisoria)
    }

    func testACorrectionAtTheWristTeachesTheCount() {
        var one = set(12, counted: 12)
        auto.add(watch: one, context: container.mainContext)
        one.reps = 13
        one.kg = 14
        one.corrected = true
        auto.add(watch: one, context: container.mainContext)
        XCTAssertEqual(logs.map(\.reps), [13])
        XCTAssertEqual(logs.first?.kg, 14)
        XCTAssertEqual(auto.store.profile(curl, source: .orologio).differences, [1])
        one.deleted = true
        auto.add(watch: one, context: container.mainContext)
        XCTAssertTrue(logs.isEmpty)
        // the same deleted set, arrived again
        auto.add(watch: one, context: container.mainContext)
        XCTAssertTrue(logs.isEmpty)
    }

    func testTypedAtTheWristIsCertain() {
        let typed = set(10)
        auto.add(watch: typed, context: container.mainContext)
        XCTAssertEqual(auto.store.detected(on: typed.day).first?.status, .confermata)
        XCTAssertTrue(auto.store.profile(curl, source: .orologio).differences.isEmpty)
    }

    func testPressedOnBothIsOneSet() {
        let w = set(11, kg: 15, counted: 11, ago: 20)
        let log = SetLog(day: w.day, exercise: curl, index: 1, reps: 10, kg: 15, rir: 2)
        log.createdAt = w.end.addingTimeInterval(5)
        container.mainContext.insert(log)
        auto.add(watch: w, context: container.mainContext)
        XCTAssertEqual(logs.map(\.reps), [11])
    }

    /// A set written on the iPhone goes to the wrist with an id of its own, and comes back corrected.
    func testASetOfTheIPhoneCorrectedAtTheWrist() throws {
        let name = try XCTUnwrap(WatchPlan.current(context: container.mainContext).days.first?.items.first?.name)
        let log = SetLog(day: DayId.today, exercise: name, index: 1, reps: 10, kg: 15, rir: 2)
        container.mainContext.insert(log)
        try container.mainContext.save()
        func sent() -> WatchPlan.Done? { WatchPlan.current(context: container.mainContext).days.first?.items.first { $0.name == name }?.log?.first }
        let done = try XCTUnwrap(sent())
        XCTAssertEqual(done.id, sent()?.id)
        let copy = try JSONDecoder().decode(WatchPlan.Done.self, from: JSONEncoder().encode(done))
        var set = WatchSet(id: copy.id, day: DayId.today, exercise: name, reps: 12, kg: 17.5, start: copy.at, end: copy.at, at: copy.at)
        auto.add(watch: set, context: container.mainContext)
        XCTAssertEqual(logs.map(\.reps), [12])
        XCTAssertEqual(logs.first?.kg, 17.5)
        set.deleted = true
        auto.add(watch: set, context: container.mainContext)
        XCTAssertTrue(logs.isEmpty)
    }

    func testSetsChangedAtTheWrist() throws {
        let day = try XCTUnwrap(WorkoutPlan.days.first), block = try XCTUnwrap(day.blocks.first).label
        let before = SessionRules.adjustment(day: day.name, block: block)
        defer { SessionRules.setAdjustment(before, day: day.name, block: block) }
        func sets() -> Int? { WatchPlan.current(context: container.mainContext).days.first?.items.filter { $0.set == block }.map(\.sets).max() }
        let wanted = try XCTUnwrap(sets()) + 1
        for _ in 0..<2 { WatchLink.shared.apply(WatchSetsEdit(day: day.name, block: block, sets: wanted)) }
        XCTAssertEqual(sets(), wanted)
    }

    /// Every change of the plan is told at once, and what is sent has it.
    func testAChangeToThePlanReachesTheWrist() throws {
        let store = PlanStore.shared, days = store.customDays, source = store.source
        defer { store.customDays = days; store.source = source }
        func names() -> [String] { WatchPlan.current(context: container.mainContext).days.first?.items.map(\.name) ?? [] }
        func told(_ change: () -> Void) {
            let said = expectation(forNotification: PlanStore.changed, object: nil)
            said.assertForOverFulfill = false
            change()
            wait(for: [said], timeout: 1)
        }
        store.customDays = WorkoutPlan.nomoredietDays
        store.source = .custom
        let first = try XCTUnwrap(names().first)
        var edited = store.customDays
        edited[0].blocks[0].exercises[0].name = "Esercizio nuovo"
        told { store.customDays = edited }
        XCTAssertEqual(names().first, "Esercizio nuovo")
        edited[0].blocks.removeFirst()
        told { store.customDays = edited }
        XCTAssertFalse(names().contains("Esercizio nuovo"))
        XCTAssertFalse(names().contains(first))
        let kept = try XCTUnwrap(names().first)
        let option = ExerciseSwaps.Option(name: "Pec deck", pattern: "fly", cue: "")
        told { ExerciseSwaps.set(option, for: kept) }
        XCTAssertTrue(names().contains("Pec deck"))
        told { ExerciseSwaps.set(nil, for: kept) }
        XCTAssertEqual(names().first, kept)
        let block = edited[0].blocks[0].label, day = edited[0].name, before = SessionRules.adjustment(day: day, block: block)
        told { SessionRules.setAdjustment(before, day: day, block: block) }
    }

    func testThePlanForTheWrist() throws {
        let day = DayId.today
        let plan = WatchPlan.current(context: container.mainContext, day: day)
        XCTAssertEqual(plan.days.count, WorkoutPlan.days.count)
        XCTAssertTrue(plan.days.indices.contains(plan.today))
        for (sent, own) in zip(plan.days, WorkoutPlan.days) {
            XCTAssertEqual(sent.items.count, own.blocks.flatMap(\.exercises).count)
            XCTAssertTrue(sent.items.allSatisfy { $0.sets > 0 && $0.target > 0 && $0.step > 0 && $0.rest > 0 })
        }
        // the system refuses contexts over a few tens of KB
        XCTAssertLessThan(try JSONEncoder().encode(plan).count, 40_000)
    }
}
