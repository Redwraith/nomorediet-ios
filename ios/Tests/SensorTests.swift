import SwiftData
import XCTest
@testable import Nomorediet

/// The engine against the Python one, where it is measured on real workouts (tools/sensori).
final class RepEngineTests: XCTestCase {
    private struct Vector: Decodable {
        struct Found: Decodable {
            var inizio, fine: Double
            var ripetizioni: Int
            var periodo, somiglianza, periodicita: Double
            var accordo: Int
            var confidenza: String
            var orientamento: [Double]
        }
        struct Bounded: Decodable {
            var inizio, fine: Double
            var ripetizioni: Int
            var periodicita, periodo: Double
        }
        var nome: String
        var ms, x, y, z: [Int]
        var serie: [Found]
        var delimitate: [Bounded]

        var samples: [MotionSample] {
            ms.indices.map { MotionSample(t: Double(ms[$0]) / 1000, x: Double(x[$0]) / 512, y: Double(y[$0]) / 512, z: Double(z[$0]) / 512) }
        }
    }

    func testSameNumbersAsPython() throws {
        let url = try XCTUnwrap(Bundle(for: RepEngineTests.self).url(forResource: "rep-vectors", withExtension: "json"))
        let vectors = try JSONDecoder().decode([Vector].self, from: Data(contentsOf: url))
        XCTAssertEqual(vectors.count, 4)
        for v in vectors {
            var engine = RepEngine()
            let sets = engine.add(v.samples) + engine.finish()
            XCTAssertEqual(sets.map(\.reps), v.serie.map(\.ripetizioni), v.nome)
            for (a, b) in zip(sets, v.serie) {
                XCTAssertEqual(a.start, b.inizio, accuracy: 0.05, v.nome)
                XCTAssertEqual(a.end, b.fine, accuracy: 0.05, v.nome)
                XCTAssertEqual(a.period, b.periodo, accuracy: 0.01, v.nome)
                XCTAssertEqual(a.similarity, b.somiglianza, accuracy: 0.002, v.nome)
                XCTAssertEqual(a.periodicity, b.periodicita, accuracy: 0.002, v.nome)
                XCTAssertEqual(a.disagreement, b.accordo, v.nome)
                XCTAssertEqual(a.confidence.rawValue, b.confidenza, v.nome)
                for k in 0..<3 { XCTAssertEqual(a.orientation[k], b.orientamento[k], accuracy: 0.002, v.nome) }
            }
        }
    }

    private func count(_ set: SimulatedMotionSource.PlannedSet, hz: Double, seed: UInt64) -> [CountedSet] {
        var engine = RepEngine()
        return engine.add(SimulatedMotionSource.signal(sets: [set], hz: hz, rest: 40, seed: seed).samples) + engine.finish()
    }

    /// 5, 8, 10, 15 reps: normal, slow, with a pause in the middle, at the watch's rate and at the stock ring's one.
    func testSimulatedSets() {
        for hz in [50, 4.17] {
            for reps in [5, 8, 10, 15] {
                for (seed, kind) in [(3.0, 0.0), (4.5, 0.0), (3.0, 2.0)].enumerated() {
                    let sets = count(.init(reps: reps, seconds: kind.0, pause: kind.1), hz: hz, seed: UInt64(seed + reps))
                    let label = "\(reps) reps, \(kind.0) s, pause \(kind.1), \(hz) Hz"
                    XCTAssertEqual(sets.count, 1, label)
                    // five reps with a pause leave two on one side: too few to be recognised as reps
                    let least = kind.1 > 0 && reps == 5 ? 2 : reps - 1
                    XCTAssertTrue((least...(reps + 1)).contains(sets.first?.reps ?? 0), "\(label): \(sets.map(\.reps))")
                }
            }
        }
    }

    func testLiveIsTheSameAsAllAtOnce() {
        let signal = SimulatedMotionSource.signal(sets: [.init(reps: 10), .init(reps: 8, seconds: 4)], hz: 25, rest: 40, seed: 3).samples
        var whole = RepEngine(), live = RepEngine()
        let expected = whole.add(signal) + whole.finish()
        var got: [CountedSet] = []
        var seen: [Int] = []
        for start in stride(from: 0, to: signal.count, by: 9) {
            got += live.add(Array(signal[start..<min(start + 9, signal.count)]))
            if let now = live.current() { seen.append(now.reps) }
        }
        got += live.finish()
        XCTAssertEqual(got.map(\.reps), expected.map(\.reps))
        XCTAssertGreaterThanOrEqual(seen.max() ?? 0, 6)      // the provisional count follows the set
    }

    func testRestAndWalkingAreNotSets() {
        var engine = RepEngine()
        XCTAssertEqual(engine.add(SimulatedMotionSource.signal(sets: [], hz: 25, rest: 300, seed: 5).samples) + engine.finish(), [])
        var walk = RepEngine()
        let steps = (0..<4500).map { i -> MotionSample in
            let t = Double(i) / 25, swing = 0.35 * sin(2 * Double.pi * 0.95 * t)
            return MotionSample(t: t, x: sin(swing), y: 0, z: cos(swing) + 0.15 * sin(2 * Double.pi * 1.9 * t))
        }
        XCTAssertEqual(walk.add(steps) + walk.finish(), [])
    }

    /// Walking slowly, one swing of the arm lasts more than 1.25 s and used to look like a rep.
    func testSlowWalkingIsNotASet() {
        let samples = (0..<4500).map { k -> MotionSample in
            let t = Double(k) / 50, a = 0.5 * sin(2 * Double.pi * t / 1.4)
            return MotionSample(t: t, x: sin(a), y: 0, z: cos(a) + 0.25 * sin(2 * Double.pi * t / 0.7))
        }
        var blind = RepSettings()
        blind.steps = 9
        var before = RepEngine(settings: blind), now = RepEngine()
        XCTAssertFalse((before.add(samples) + before.finish()).isEmpty)
        XCTAssertEqual(now.add(samples) + now.finish(), [])
    }

    func testMemoryStaysSmall() {
        var engine = RepEngine()
        let still = (0..<25 * 1800).map { MotionSample(t: Double($0) / 25, x: 0, y: 0, z: 1) }
        for start in stride(from: 0, to: still.count, by: 250) { _ = engine.add(Array(still[start..<start + 250])) }
        XCTAssertEqual(engine.now, 1800, accuracy: 1)
    }

    func testBoundedCount() {
        let s = SimulatedMotionSource.signal(sets: [.init(reps: 8)], hz: 25, rest: 40, seed: 2)
        let set = s.samples.filter { $0.t >= s.truth[0].start && $0.t <= s.truth[0].end }
        XCTAssertEqual(Double(RepEngine.count(set)?.reps ?? 0), 8, accuracy: 1)
        XCTAssertNil(RepEngine.count([]))
    }

    func testTheProfileNeedsMoreThanOneCorrection() {
        XCTAssertEqual(RepProfile(differences: [1]).apply(8), 8)
        XCTAssertEqual(RepProfile(differences: [1, 1, 1]).apply(8), 9)
        XCTAssertEqual(RepProfile(differences: [7, 7, 7, 7, 7]).apply(8), 10)    // beyond two it is not a habit
        XCTAssertEqual(RepProfile(initial: 1).apply(8), 9)
        XCTAssertEqual(RepProfile(initial: 1, differences: [0, 0, 0]).apply(8), 8)
    }

    func testQualityAndFusion() {
        let set = CountedSet(start: 0, end: 30, reps: 8, period: 3, similarity: 0.95, periodicity: 0.9, times: [1.5, 4.5, 7.5, 10.5, 13.5, 16.5, 21, 25.5], disagreement: 0)
        XCTAssertEqual(set.confidence, .alta)
        let quality = SetQuality(set)
        XCTAssertEqual(quality.slowdown, 0.5, accuracy: 0.01)
        XCTAssertTrue(quality.note.contains("50%"))
        let a = RepFusion.Estimate(reps: 9, confidence: .media, start: 0, end: 30), b = RepFusion.Estimate(reps: 9, confidence: .bassa, start: 2, end: 31)
        XCTAssertTrue(RepFusion.sameSet(a, b))
        XCTAssertEqual(RepFusion.combine(a, b).confidence, .alta)
        let c = RepFusion.Estimate(reps: 10, confidence: .alta, start: 0, end: 30)
        XCTAssertEqual(RepFusion.combine(a, c), RepFusion.Estimate(reps: 10, confidence: .bassa, start: 0, end: 30))
    }
}

final class RingProtocolTests: XCTestCase {
    private func data(_ hex: String) -> Data {
        Data(stride(from: 0, to: hex.count, by: 2).compactMap { i -> UInt8? in
            let a = hex.index(hex.startIndex, offsetBy: i)
            return UInt8(hex[a..<hex.index(a, offsetBy: 2)], radix: 16)
        })
    }

    /// Packets recorded from a real R02 lying still: what comes out must be gravity.
    func testRealPacketsMeasureGravity() throws {
        for hex in ["a10312030b0d170400000000000000ec", "a103110a0b01160800000000000000e9"] {
            guard case let .acceleration(x, y, z)? = RingProtocol.read(data(hex)) else { return XCTFail(hex) }
            XCTAssertEqual((x * x + y * y + z * z).squareRoot(), 1, accuracy: 0.05)
        }
        XCTAssertEqual(RingProtocol.read(data("a10312030b0d170400000000000000ec")), .acceleration(x: 372.0 / 512, y: 291.0 / 512, z: 189.0 / 512))
    }

    func testCommandsAndAnswers() {
        XCTAssertEqual(RingProtocol.battery, data("03000000000000000000000000000003"))
        XCTAssertEqual(RingProtocol.raw(true), data("a1040000000000000000000000000" + "0a5"))
        XCTAssertEqual(RingProtocol.read(RingProtocol.packet(0x03, [64, 1])), .battery(percent: 64, charging: true))
        XCTAssertEqual(RingProtocol.read(RingProtocol.packet(0x69, [1, 0, 72])), .measure(type: 1, value: 72, error: 0))
        XCTAssertEqual(RingProtocol.read(RingProtocol.packet(0x43, [0x26, 0x12, 0x20, 40, 0, 1, 10, 0, 200, 1, 44, 1])),
                       .steps(day: "2026-12-20", quarter: 40, steps: 456, metres: 300))
        var broken = RingProtocol.packet(0x03, [64])
        broken[1] = 65
        XCTAssertNil(RingProtocol.read(broken))
        XCTAssertNil(RingProtocol.read(Data([3, 3])))
        XCTAssertTrue(RingProtocol.isRing("R02_A1B2"))
        XCTAssertFalse(RingProtocol.isRing("AirPods"))
    }

    func testSleepInTwoPieces() {
        let night: [UInt8] = [0, 10, 0x82, 0x05, 0x86, 0x01, 2, 60, 3, 45, 4, 20]
        let message = Data([0xBC, 0x27, UInt8(night.count + 1), 0, 0, 0, 1] + night)
        var reader = RingProtocol.SleepReader()
        XCTAssertNil(reader.add(Data(message.prefix(9))))
        XCTAssertEqual(reader.add(Data(message.dropFirst(9))), [RingProtocol.Night(daysAgo: 0, start: 1410, end: 390, light: 60, deep: 45, rem: 20)])
    }

    func testVerdictOnTheRealRate() {
        XCTAssertTrue(RingProtocol.verdict(hz: 25).hasPrefix("Buona"))
        XCTAssertTrue(RingProtocol.verdict(hz: 4.17).hasPrefix("Al limite"))
        XCTAssertTrue(RingProtocol.verdict(hz: 1).hasPrefix("Non basta"))
        XCTAssertTrue(RingProtocol.verdict(hz: 0).hasPrefix("Nessun"))
    }
}

/// From the samples to the sets of the plan, with the real models in memory.
@MainActor
final class AutoSetsTests: XCTestCase {
    /// Samples are handed over by the test, and time runs with them.
    private final class FeedSource: MotionSource {
        let kind: SourceKind
        let name = "prova"
        var onSamples: (([MotionSample]) -> Void)?
        var onProblem: ((String?) -> Void)?
        var started = false
        init(_ kind: SourceKind = .anello) { self.kind = kind }
        func start() { started = true }
        func stop() { started = false }
    }

    private struct Gym {
        let container: ModelContainer
        let auto: AutoSets
        let sources: [FeedSource]
        let day: WorkoutDay
        @MainActor var context: ModelContext { container.mainContext }

        @MainActor var logs: [SetLog] {
            (try? container.mainContext.fetch(FetchDescriptor<SetLog>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        }
    }

    private func exercise(_ name: String, _ pattern: String) -> Exercise {
        Exercise(name: name, pattern: pattern, sets: 3, reps: "6-10", rir: "1-2", cue: "", stretch: "")
    }

    private func gym(_ exercises: [Exercise]? = nil, sources: [FeedSource]? = nil) throws -> Gym {
        let container = try ModelContainer(for: FoodEntry.self, WeightEntry.self, SavedMeal.self, CustomFood.self, SetLog.self, DayInfo.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let day = WorkoutDay(name: "Giorno di prova", focus: "", blocks: [
            ExerciseBlock(label: "A", restSeconds: 90, exercises: exercises ?? [exercise("Curl con manubri", "curl"), exercise("Alzate laterali con manubri", "raise_l")]),
            ExerciseBlock(label: "B", restSeconds: 60, exercises: [exercise("Rematore con manubri", "pull_h")]),
        ])
        let sources = sources ?? [FeedSource()]
        let auto = AutoSets(store: SensorStore(inMemory: true))
        auto.begin(day, phase: .finished, context: container.mainContext, sources: sources, rewards: false)
        return Gym(container: container, auto: auto, sources: sources, day: day)
    }

    /// Half past eleven in the morning: no test runs across midnight.
    private let start = Calendar.current.startOfDay(for: .now).addingTimeInterval(11.5 * 3600)

    private func feed(_ gym: Gym, _ samples: [MotionSample], only: Int? = nil, from offset: Double = 0) {
        var i = 0
        while i < samples.count {
            let until = samples[i].t + 1
            var batch: [MotionSample] = []
            while i < samples.count, samples[i].t < until { batch.append(samples[i]); i += 1 }
            let now = start.addingTimeInterval(offset + (batch.last?.t ?? 0))
            gym.auto.clock = { now }
            for (k, source) in gym.sources.enumerated() where only == nil || only == k { source.onSamples?(batch) }
        }
    }

    private func signal(_ reps: [Int], rest: Double = 40, seed: UInt64 = 1, alternate: Bool = true) -> (samples: [MotionSample], truth: [(start: Double, end: Double, reps: Int)]) {
        // the two exercises of a jump set hold the hand in two ways
        let sets = reps.enumerated().map { SimulatedMotionSource.PlannedSet(reps: $0.element, tilt: alternate && $0.offset % 2 == 1 ? 1.2 : 0) }
        return SimulatedMotionSource.signal(sets: sets, hz: 25, rest: rest, seed: seed)
    }

    /// A missed set must not put all the following ones on the wrong exercise.
    func testAMissedSetDoesNotShiftTheOthers() throws {
        let gym = try gym()
        func set(_ reps: Int, _ tilt: Double) -> SimulatedMotionSource.PlannedSet { .init(reps: reps, tilt: tilt) }
        // curl, raise, (curl not seen), raise, curl, raise
        let plan = [set(10, 0), set(10, 1.2), set(10, 1.2), set(10, 0), set(10, 1.2)]
        feed(gym, SimulatedMotionSource.signal(sets: plan, hz: 25, rest: 40, seed: 4).samples)
        let curl = "Curl con manubri", raise = "Alzate laterali con manubri"
        XCTAssertEqual(gym.logs.map(\.exercise), [curl, raise, raise, curl, raise])
        let marks = gym.auto.store.detected(on: DayId.today)
        XCTAssertTrue(marks[2].note.contains("forse manca una serie di \(curl)"))
        // still wrong somewhere? One tap moves it, with the other exercise's load
        gym.auto.typed(curl, kg: 18)
        gym.auto.move(marks[4], to: curl)
        XCTAssertEqual(gym.logs.map(\.exercise), [curl, raise, raise, curl, curl])
        XCTAssertEqual(gym.logs.filter { $0.exercise == curl }.map(\.index), [1, 2, 3])
        XCTAssertEqual(gym.logs.last?.kg, 18)
    }

    func testWhichExercise() {
        let a = SIMD3(1.0, 0, 0), b = SIMD3(0, 1.0, 0)
        XCTAssertEqual(ExerciseMatch.which(a, seen: [:], expected: "x"), "x")
        XCTAssertEqual(ExerciseMatch.which(a, seen: ["a": [a], "b": [b]], expected: "b"), "a")
        XCTAssertEqual(ExerciseMatch.which(a, seen: ["a": [a]], expected: "new"), "a")
        XCTAssertEqual(ExerciseMatch.which(b, seen: ["a": [a]], expected: "new"), "new")
        // not clear: the plan decides
        XCTAssertEqual(ExerciseMatch.which((a + b) / 2, seen: ["a": [a], "b": [b]], expected: "b"), "b")
    }

    /// Blocks after A end with a dropset: its tail belongs to the last set, not to the next exercise.
    func testTheTailOfADropsetIsNotAnotherSet() throws {
        let gym = try gym()
        for name in ["Curl con manubri", "Alzate laterali con manubri"] {
            for i in 1...10 {
                let log = SetLog(day: DayId.today, exercise: name, index: i, reps: 8, kg: 10, rir: 2)
                log.createdAt = start.addingTimeInterval(-600)
                gym.context.insert(log)
            }
        }
        for i in 1...2 {
            let log = SetLog(day: DayId.today, exercise: "Rematore con manubri", index: i, reps: 12, kg: 20, rir: 2)
            log.createdAt = start.addingTimeInterval(Double(i - 5) * 60)
            gym.context.insert(log)
        }
        feed(gym, signal([12, 8], rest: 13, alternate: false).samples)
        gym.auto.end()
        let rows = gym.logs.filter { $0.exercise == "Rematore con manubri" }
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(Double(rows.last?.reps ?? 0), 12, accuracy: 1)
        XCTAssertEqual(Double(gym.auto.store.detected(on: DayId.today).last?.dropReps ?? 0), 8, accuracy: 1)
        XCTAssertEqual(gym.logs.count, 23)
    }

    func testSetsGoInThePlanByThemselves() throws {
        let gym = try gym()
        XCTAssertTrue(gym.sources[0].started)
        XCTAssertEqual(gym.auto.next?.label, "A1")
        let s = signal([10, 8, 9])
        feed(gym, s.samples)
        // a jump set alternates its two exercises
        XCTAssertEqual(gym.logs.map(\.exercise), ["Curl con manubri", "Alzate laterali con manubri", "Curl con manubri"])
        XCTAssertEqual(gym.logs.map(\.index), [1, 1, 2])
        for (log, real) in zip(gym.logs, s.truth) {
            XCTAssertLessThanOrEqual(abs(log.reps - real.reps), 1)
            XCTAssertGreaterThan(log.kg, 0)
            XCTAssertEqual(log.createdAt.timeIntervalSince(start), real.end, accuracy: 3)
        }
        let marks = gym.auto.store.detected(on: DayId.today)
        XCTAssertEqual(marks.count, 3)
        XCTAssertEqual(marks[1].restBefore, s.truth[1].start - s.truth[0].end, accuracy: 4)
        XCTAssertEqual(marks[0].duration, s.truth[0].end - s.truth[0].start, accuracy: 4)
        XCTAssertEqual(marks[0].marks.count, marks[0].counted)
        // sure only when the engine is
        for m in marks { XCTAssertEqual(m.status == .confermata, m.confidence == .alta) }
        XCTAssertEqual(gym.auto.next?.label, "A2")
        gym.auto.end()
        XCTAssertFalse(gym.auto.running)
        XCTAssertFalse(gym.sources[0].started)
        XCTAssertEqual(gym.auto.store.fetch(SensorSession.self).count, 1)
        XCTAssertEqual(gym.auto.store.fetch(SetPlan.self).count, 3)
    }

    func testOneTapCorrectsThePlanAndTeaches() throws {
        let gym = try gym()
        feed(gym, signal([10]).samples)
        let mark = try XCTUnwrap(gym.auto.last)
        let counted = mark.counted
        gym.auto.correct(mark, reps: counted + 1)
        gym.auto.correct(mark, kg: 14)
        gym.auto.correct(mark, rir: 1)
        XCTAssertEqual(gym.logs.first?.reps, counted + 1)
        XCTAssertEqual(gym.logs.first?.kg, 14)
        XCTAssertEqual(gym.logs.first?.rir, 1)
        XCTAssertEqual(mark.status, .corretta)
        // corrected twice, one lesson
        gym.auto.correct(mark, reps: counted + 2)
        XCTAssertEqual(gym.auto.store.profile(mark.exercise, source: .anello).differences, [2])
        // the next set of that exercise starts from the corrected load
        XCTAssertEqual(gym.auto.loads[mark.exercise], 14)
        XCTAssertEqual(gym.auto.store.accuracy(source: .anello).first?.maxError, 2)
    }

    func testAnUncertainCountDoesNotLowerTheLoad() throws {
        let gym = try gym()
        gym.auto.typed("Curl con manubri", kg: 16)
        feed(gym, signal([5]).samples)
        let mark = try XCTUnwrap(gym.auto.last)
        XCTAssertEqual(mark.kg, 16)
        if mark.status == .provvisoria { XCTAssertEqual(gym.auto.loads[mark.exercise], 16) }
        gym.auto.correct(mark, reps: 4)                 // now it is sure: under the range, the next one is lighter
        XCTAssertEqual(gym.auto.loads[mark.exercise], 14)
    }

    func testNotASetGoesAway() throws {
        let gym = try gym()
        feed(gym, signal([10, 8, 9]).samples)
        let first = try XCTUnwrap(gym.auto.store.detected(on: DayId.today).first)
        gym.auto.remove(first)
        XCTAssertEqual(gym.logs.count, 2)
        XCTAssertEqual(gym.logs.filter { $0.exercise == "Curl con manubri" }.map(\.index), [1])
        XCTAssertTrue(gym.auto.store.fetch(SetCorrection.self).isEmpty)
        XCTAssertFalse(gym.auto.toCheck(on: DayId.today).contains { $0.uid == first.uid })
    }

    /// The user presses "Serie fatta" out of habit before the sensor has closed the set: one set, not two.
    func testTheButtonAndTheSensorDoNotCountTwice() throws {
        let gym = try gym()
        let s = signal([10])
        let end = s.truth[0].end + 3
        feed(gym, s.samples.filter { $0.t <= end })
        XCTAssertTrue(gym.logs.isEmpty)
        let log = SetLog(day: DayId.today, exercise: "Curl con manubri", index: 1, reps: 10, kg: 12, rir: 2)
        log.createdAt = start.addingTimeInterval(end)
        gym.context.insert(log)
        feed(gym, s.samples.filter { $0.t > end })
        XCTAssertEqual(gym.logs.count, 1)
        XCTAssertEqual(gym.auto.store.detected(for: log)?.status, .confermata)
        // corrected from the history: the sensor's copy follows, and learns
        log.reps = 11
        gym.auto.edited(log)
        XCTAssertEqual(gym.auto.store.detected(for: log)?.reps, 11)
        XCTAssertEqual(gym.auto.store.fetch(SetCorrection.self).first?.actual, 11)
    }

    func testTwoDevicesOneSet() throws {
        let gym = try gym(sources: [FeedSource(.anello), FeedSource(.iphone)])
        feed(gym, signal([10]).samples)
        XCTAssertEqual(gym.logs.count, 1)
        let mark = try XCTUnwrap(gym.auto.store.detected(on: DayId.today).first)
        XCTAssertEqual(mark.confidence, .alta)          // two devices, same number
        XCTAssertEqual(mark.status, .confermata)
    }

    func testExercisesWithStillHandsStayToTheButton() throws {
        let gym = try gym([exercise("Leg press 45°", "squat"), exercise("Alzate laterali con manubri", "raise_l")])
        XCTAssertEqual(gym.auto.support("Leg press 45°"), .no)
        feed(gym, signal([10]).samples)
        XCTAssertEqual(gym.logs.map(\.exercise), ["Alzate laterali con manubri"])
        gym.auto.add(cameraReps: 12, seconds: 40)
        XCTAssertEqual(gym.logs.filter { $0.exercise == "Leg press 45°" }.map(\.reps), [12])
        XCTAssertEqual(gym.auto.last?.source, .fotocamera)
    }

    func testNextSetOfThePlan() {
        func slot(_ block: Int, _ name: String, sets: Int = 2) -> PlanSlot {
            var e = exercise(name, "curl")
            e.sets = sets
            return PlanSlot(block: block, label: name, exercise: e, rest: 60, dayName: "x")
        }
        let slots = [slot(0, "a1"), slot(0, "a2"), slot(1, "b1", sets: 1)]
        func next(_ done: [String: Int], _ last: String? = nil) -> String? {
            AutoPlan.next(slots, done: done, last: last, sees: { _ in true }).map { "\($0.slot.label)-\($0.set)" }
        }
        XCTAssertEqual(next([:]), "a1-1")
        XCTAssertEqual(next(["a1": 1], "a1"), "a2-1")
        XCTAssertEqual(next(["a1": 1, "a2": 1], "a2"), "a1-2")
        XCTAssertEqual(next(["a1": 2, "a2": 2], "a2"), "b1-1")
        XCTAssertEqual(next(["b1": 1], "b1"), "a1-1")        // started from B: A is still to be done
        XCTAssertNil(next(["a1": 2, "a2": 2, "b1": 1], "b1"))
        XCTAssertTrue(AutoPlan.roundDone(slots, block: 0, set: 1, done: ["a1": 1, "a2": 1]))
        XCTAssertFalse(AutoPlan.roundDone(slots, block: 0, set: 1, done: ["a1": 1]))
    }

    func testSupportedExercises() {
        func level(_ name: String, _ pattern: String) -> SensorSupport { SensorSupport.of(exercise(name, pattern), source: .anello) }
        XCTAssertEqual(level("Curl con manubri", "curl"), .misurato)
        XCTAssertEqual(level("Panca piana con bilanciere", "push_h"), .daVerificare)
        XCTAssertEqual(level("Leg curl sdraiato", "leg_curl"), .no)
        XCTAssertEqual(level("Leg press 45°", "squat"), .no)
        XCTAssertEqual(level("Plank", "core"), .no)
        XCTAssertEqual(SensorSupport.startingOffset("Lento avanti con manubri", source: .anello), 1)
        XCTAssertEqual(SensorSupport.startingOffset("Lento avanti con manubri", source: .iphone), 0)
    }
}

@MainActor
final class SensorStoreTests: XCTestCase {
    /// What the app already had (diary, weight, sets) is not touched, and sensor data survive a restart.
    func testTheOldStoreStaysAsItWas() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let main = ModelConfiguration(url: folder.appending(path: "default.store")), sensors = folder.appending(path: "sensori.store")
        func open() throws -> ModelContainer {
            try ModelContainer(for: FoodEntry.self, WeightEntry.self, SavedMeal.self, CustomFood.self, SetLog.self, DayInfo.self, configurations: main)
        }
        do {
            let old = try open()
            old.mainContext.insert(SetLog(day: "2026-12-01", exercise: "Curl", index: 1, reps: 10, kg: 12, rir: 2))
            old.mainContext.insert(WeightEntry(day: "2026-12-01", kg: 86, source: "manuale"))
            try old.mainContext.save()
        }
        do {
            let store = SensorStore(url: sensors)
            XCTAssertFalse(store.temporary)
            let mark = DetectedSet(day: "2026-12-01", exercise: "Curl", index: 1, source: .anello)
            mark.marks = [RepMark(at: 1.5, seconds: 3)]
            store.context.insert(mark)
            store.context.insert(HealthReading(kind: .battito, value: 62, device: "x"))
            store.save()
        }
        let store = SensorStore(url: sensors)
        XCTAssertFalse(store.temporary)
        XCTAssertEqual(store.detected(on: "2026-12-01").first?.marks, [RepMark(at: 1.5, seconds: 3)])
        XCTAssertEqual(store.fetch(HealthReading.self).first?.kind, .battito)
        let again = try open()
        XCTAssertEqual(try again.mainContext.fetch(FetchDescriptor<SetLog>()).map(\.reps), [10])
        XCTAssertEqual(try again.mainContext.fetch(FetchDescriptor<WeightEntry>()).map(\.kg), [86])
    }

    func testReliableOnlyWithEnoughRealSets() {
        let good = SensorStore.accuracy((0..<20).map { ("Curl", 10, $0 == 0 ? 11 : 10) })
        XCTAssertEqual(good.first?.reliable, true)
        XCTAssertEqual(good.first?.exact, 19)
        XCTAssertEqual(SensorStore.accuracy((0..<19).map { _ in ("Curl", 10, 10) }).first?.reliable, false)
        XCTAssertEqual(SensorStore.accuracy((0..<40).map { ("Curl", 10, $0 == 0 ? 14 : 10) }).first?.reliable, false)
    }

    func testTheRecordingCanBeReadAgain() throws {
        let recorder = try XCTUnwrap(MotionRecorder(name: "test-\(UUID().uuidString)"))
        defer {
            try? FileManager.default.removeItem(at: recorder.url)
            try? FileManager.default.removeItem(at: MotionRecorder.labels(of: recorder.url))
        }
        recorder.add((0..<5).map { MotionSample(t: 100 + Double($0) / 4, x: 0.1, y: -0.2, z: 1) })
        recorder.close(source: "prova", exercise: "Curl", startedAt: .now, labels: [["ripetizioni": 10]])
        let lines = try String(contentsOf: recorder.url, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 6)
        XCTAssertEqual(lines.first, "t,x,y,z")
        XCTAssertEqual(lines.last, "1.0000,0.10000,-0.20000,1.00000")
        XCTAssertEqual(recorder.hz, 4, accuracy: 0.01)
        let labels = try JSONSerialization.jsonObject(with: Data(contentsOf: MotionRecorder.labels(of: recorder.url))) as? [String: Any]
        XCTAssertEqual(labels?["esercizio"] as? String, "Curl")
    }
}

@MainActor
final class MealInboxTests: XCTestCase {
    private func diary() throws -> ModelContainer {
        try ModelContainer(for: FoodEntry.self, WeightEntry.self, SavedMeal.self, CustomFood.self, SetLog.self, DayInfo.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    func testFromTheGlassesToTheDiary() async throws {
        let lunch = Calendar.current.startOfDay(for: .now).addingTimeInterval(13 * 3600)
        let inbox = MealInbox(store: SensorStore(inMemory: true), real: false, recognise: { try await MockGlasses.recognise($0) })
        let photos = try await MockGlasses(shots: [lunch]).photos(after: .distantPast)
        inbox.add(photos, from: "Occhiali simulati")
        inbox.add(photos, from: "Occhiali simulati")                      // the same photo twice
        XCTAssertEqual(inbox.pending.count, 1)
        await inbox.process()
        let photo = try XCTUnwrap(inbox.pending.first)
        XCTAssertEqual(photo.status, .pronta)
        XCTAssertEqual(photo.kcal, 363.5, accuracy: 0.1)
        let container = try diary()
        var items = photo.items
        items[0].grams = 150                                               // corrected by hand
        inbox.save(photo, items: items, context: container.mainContext)
        let entries = try container.mainContext.fetch(FetchDescriptor<FoodEntry>())
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(Set(entries.map(\.slot)), [.pranzo])
        XCTAssertEqual(entries.first { $0.name == "Pasta cotta" }?.grams, 150)
        XCTAssertTrue(inbox.pending.isEmpty)
        inbox.save(photo, context: container.mainContext)                  // a second tap adds nothing
        XCTAssertEqual(try container.mainContext.fetch(FetchDescriptor<FoodEntry>()).count, 2)
    }

    func testWithoutAConnectionTheQueueWaits() async throws {
        var online = false
        let inbox = MealInbox(store: SensorStore(inMemory: true), real: false, recognise: { image in
            guard online else { throw FoodAI.Failure.network("offline") }
            return try await MockGlasses.recognise(image)
        })
        inbox.add(try await MockGlasses(shots: [.now, .now.addingTimeInterval(-600)]).photos(after: .distantPast), from: "prova")
        await inbox.process()
        XCTAssertEqual(inbox.pending.map(\.status), [.attesa, .attesa])
        XCTAssertEqual(inbox.pending.map(\.attempts), [0, 0])
        online = true
        await inbox.process()
        XCTAssertEqual(inbox.pending.map(\.status), [.pronta, .pronta])
    }

    func testNoFoodIsDiscardedAndErrorsStopAfterThree() async throws {
        let notFood = MealInbox(store: SensorStore(inMemory: true), real: false, recognise: { _ in throw FoodAI.Failure.notFood("un computer") })
        notFood.add(try await MockGlasses(shots: [.now]).photos(after: .distantPast), from: "prova")
        await notFood.process()
        XCTAssertTrue(notFood.pending.isEmpty)
        let broken = MealInbox(store: SensorStore(inMemory: true), real: false, recognise: { _ in throw FoodAI.Failure.empty })
        broken.add(try await MockGlasses(shots: [.now]).photos(after: .distantPast), from: "prova")
        for _ in 0..<3 { await broken.process() }
        XCTAssertEqual(broken.pending.first?.status, .daRivedere)
    }
}
