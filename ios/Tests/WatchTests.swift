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

    func testAWholeSessionWithoutTouchingTheWatch() {
        let w = workout([item("A1", 0, "Curl"), item("A2", 0, "Alzate"), item("B1", 1, "Rematore", sets: 1)])
        var sent: [WatchSet] = [], rests = 0
        w.onSend = { sent.append($0) }
        w.onEvent = { if case .restOver = $0 { rests += 1 } }
        w.start(now: start)
        let signal = SimulatedSignal.signal(sets: [10, 12, 9, 11, 8].map { .init(reps: $0) }, hz: 50, rest: 40, seed: 7)
        feed(w, signal.samples)
        XCTAssertEqual(sent.map(\.exercise), ["Curl", "Alzate", "Curl", "Alzate", "Rematore"])
        for (set, truth) in zip(sent, signal.truth) {
            XCTAssertEqual(Double(set.reps), Double(truth.reps), accuracy: 1)
            XCTAssertEqual(set.end.timeIntervalSince(start), truth.end, accuracy: 3)
        }
        XCTAssertEqual(w.phase, .finished)
        // 40 s between sets: the rest of 90 s is cut short by the next set, nobody has to press anything
        XCTAssertEqual(rests, 0)
    }

    func testTheButtonTakesTheCountAndThenItIsTheOtherExercise() {
        let w = workout([item("A1", 0, "Curl"), item("A2", 0, "Alzate")])
        w.start(now: start)
        let signal = SimulatedSignal.signal(sets: [.init(reps: 9)], hz: 50, rest: 30, seed: 2)
        let pressed = signal.truth[0].end + 1.5
        feed(w, signal.samples, until: pressed)
        XCTAssertEqual(Double(w.live ?? 0), 9, accuracy: 1)
        w.finishSet(now: start.addingTimeInterval(pressed))
        XCTAssertEqual(Double(w.last?.reps ?? 0), 9, accuracy: 1)
        XCTAssertNotNil(w.last?.counted)
        XCTAssertEqual(w.item?.label, "A2")
        XCTAssertEqual(w.phase, .exercise)          // no rest inside a jump set
        // what is left of the same movement does not become another set
        feed(w, signal.samples.filter { $0.t > pressed })
        XCTAssertEqual(w.session.count, 1)
    }

    func testStillHandsAreTyped() {
        let w = workout([item("A1", 0, "Leg press", counting: .no)])
        w.start(now: start)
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
        XCTAssertNotEqual(w.phase, .exercise)
        w.tick(now: start.addingTimeInterval(290))
        XCTAssertEqual(w.phase, .exercise)
    }

    func testTheOffsetLearnedOnThePhone() {
        let w = workout([item("A1", 0, "Lento", offset: 1)])
        w.start(now: start)
        let signal = SimulatedSignal.signal(sets: [.init(reps: 10)], hz: 50, rest: 30, seed: 2)
        feed(w, signal.samples)
        XCTAssertEqual(w.last.map { $0.reps - ($0.counted ?? 0) }, 1)
        XCTAssertEqual(w.last?.corrected, false)
    }

    /// The iPhone is in the locker: the watch goes on alone, then the two agree without counting anything twice.
    func testAnIPhoneThatAnswersLater() {
        let items = [item("A1", 0, "Leg press", counting: .no)]
        let w = workout(items)
        w.start(now: start)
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
        w.skipRest(now: start.addingTimeInterval(200))
        w.finishSet(now: start.addingTimeInterval(230))
        XCTAssertEqual(w.phase, .finished)
    }

    func testCorrectAndDelete() {
        let w = workout([item("A1", 0, "Curl"), item("A2", 0, "Alzate")])
        var sent: [WatchSet] = []
        w.onSend = { sent.append($0) }
        w.start(now: start)
        w.finishSet(now: start.addingTimeInterval(40))
        w.correctLast(reps: 7, kg: 17.5)
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent[1].id, sent[0].id)
        XCTAssertEqual(sent[1].reps, 7)
        w.deleteLast(now: start.addingTimeInterval(50))
        XCTAssertEqual(sent.last?.deleted, true)
        XCTAssertEqual(w.item?.label, "A1")
        XCTAssertEqual(w.number(now: start.addingTimeInterval(50)), 1)
        XCTAssertTrue(w.session.isEmpty)
    }

    /// The count writes the set while the finger is on its way to the button.
    func testATapRightAfterTheAutomaticCountIsIgnored() {
        let w = workout([item("A1", 0, "Curl"), item("A2", 0, "Alzate")])
        w.start(now: start)
        let signal = SimulatedSignal.signal(sets: [.init(reps: 10)], hz: 50, rest: 40, seed: 2)
        var t = 0.0
        while w.session.isEmpty, t < 120 {
            let batch = signal.samples.filter { $0.t >= t && $0.t < t + 0.5 }
            t += 0.5
            w.add(batch, now: start.addingTimeInterval(t))
        }
        XCTAssertEqual(w.session.count, 1)
        w.finishSet(now: start.addingTimeInterval(t + 1))
        XCTAssertEqual(w.session.count, 1)
        w.finishSet(now: start.addingTimeInterval(t + 20))
        XCTAssertEqual(w.session.count, 2)
    }

    func testBusyMachine() {
        let w = workout([item("A1", 0, "Curl"), item("B1", 1, "Rematore")])
        w.start(now: start)
        w.skipExercise(now: start)
        XCTAssertEqual(w.item?.label, "B1")
        XCTAssertTrue(w.session.isEmpty)
    }
}

/// The iPhone side: what arrives from the wrist becomes sets of the diary, once.
@MainActor
final class WatchOnTheIPhoneTests: XCTestCase {
    private let name = "Curl su panca inclinata"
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
        return WatchSet(day: DayId.string(end), exercise: name, reps: reps, kg: kg, start: end.addingTimeInterval(-30), end: end, counted: counted,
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
        XCTAssertEqual(auto.store.profile(name, source: .orologio).differences, [1])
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
        XCTAssertTrue(auto.store.profile(name, source: .orologio).differences.isEmpty)
    }

    func testPressedOnBothIsOneSet() {
        let w = set(11, kg: 15, counted: 11, ago: 20)
        let log = SetLog(day: w.day, exercise: name, index: 1, reps: 10, kg: 15, rir: 2)
        log.createdAt = w.end.addingTimeInterval(5)
        container.mainContext.insert(log)
        auto.add(watch: w, context: container.mainContext)
        XCTAssertEqual(logs.map(\.reps), [11])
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
