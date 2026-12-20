import XCTest
@testable import Nomorediet

/// One test for each rule of docs/REGOLE-COACH.md.
final class LoadBetweenSetsTests: XCTestCase {
    private let press = Exercise(name: "Chest press alla macchina", pattern: "push_h", sets: 3, reps: "6–10", rir: "1–2", cue: "", stretch: "")
    private func session(_ day: String, _ sets: [(Double, Int)]) -> AutoProgress.Session {
        AutoProgress.Session(day: day, sets: sets.map { (kg: $0.0, reps: $0.1) })
    }

    func testUnderTheRangeTheNextSetIsLighter() {
        XCTAssertEqual(AutoProgress.nextLoad(press, kg: 40, reps: 5), 35)    // 37 → 35 with 2.5 kg plates
        XCTAssertEqual(AutoProgress.nextLoad(press, kg: 100, reps: 5), 92.5)
        XCTAssertEqual(AutoProgress.nextLoad(press, kg: 35, reps: 4), 30)    // still short: down again
        let dumbbells = Exercise(name: "Panca piana manubri presa neutra", pattern: "push_h", sets: 3, reps: "6–10", rir: "1", cue: "", stretch: "")
        XCTAssertEqual(AutoProgress.nextLoad(dumbbells, kg: 24, reps: 5), 22)
    }

    func testTheLoadNeverGoesUpDuringASession() {
        XCTAssertEqual(AutoProgress.nextLoad(press, kg: 40, reps: 6), 40)
        XCTAssertEqual(AutoProgress.nextLoad(press, kg: 40, reps: 15), 40)
        XCTAssertEqual(AutoProgress.nextLoad(press, kg: 0, reps: 3), 0)      // body weight
        XCTAssertEqual(AutoProgress.nextLoad(press, kg: 1, reps: 3), 1)      // nothing lighter
    }

    func testTirednessInTheLastSetsKeepsTheStartingLoad() {
        let t = AutoProgress.target(press, history: [session("2026-12-01", [(40, 8), (40, 5), (35, 7)])])
        XCTAssertEqual(t.kg, 40)
        XCTAssertEqual(t.reps, 8)
        XCTAssertNotEqual(t.kind, .moreLoad)
    }

    func testTwiceInARowStartsFromTheLightestLoad() {
        let t = AutoProgress.target(press, history: [session("2026-12-01", [(40, 8), (40, 5), (35, 7)]), session("2026-12-08", [(40, 7), (40, 5), (35, 6)])])
        XCTAssertEqual(t.kind, .lower)
        XCTAssertEqual(t.kg, 35)
    }

    func testFirstSetUnderTheRangeStartsLighter() {
        let lowered = AutoProgress.target(press, history: [session("2026-12-01", [(40, 5), (35, 7), (35, 6)])])
        XCTAssertEqual(lowered.kind, .lower)
        XCTAssertEqual(lowered.kg, 35)
        // never lightened and still short at the end: one step down anyway
        XCTAssertEqual(AutoProgress.target(press, history: [session("2026-12-01", [(40, 5), (40, 4)])]).kg, 35)
    }

    func testTheSetsPlannedTodayDecideTheRaise() {
        // the five-set week ends tired, but the three sets of the new wave were all at the top
        let t = AutoProgress.target(press, history: [session("2026-12-01", [(40, 10), (40, 10), (40, 10), (40, 9), (40, 8)])])
        XCTAssertEqual(t.kind, .moreLoad)
        XCTAssertEqual(t.kg, 42.5)
    }

    func testEachRepRangeFollowsItsOwnSessions() {
        let store = PlanStore.shared, before = store.customDays, source = store.source
        defer { store.customDays = before; store.source = source }
        store.customDays = WorkoutPlan.nomoredietDays
        store.source = .custom
        XCTAssertTrue(WorkoutPlan.hasTwoRanges("Leg curl seduto"))
        XCTAssertFalse(WorkoutPlan.hasTwoRanges("Alzate laterali al cavo"))
        let logs: [(day: String, exercise: String, kg: Double, reps: Int)] = [
            ("2026-12-08", "Leg press 45°", 120, 8), ("2026-12-08", "Leg curl seduto", 50, 8),
            ("2026-12-11", "Stacco rumeno con manubri", 24, 8), ("2026-12-11", "Leg press 45° singola piedi alti", 60, 12), ("2026-12-11", "Leg curl seduto", 35, 13)]
        XCTAssertEqual(WorkoutPlan.history(of: "Leg curl seduto", dayName: "Giorno 2", logs: logs).map(\.top), [50])
        XCTAssertEqual(WorkoutPlan.history(of: "Leg curl seduto", dayName: "Giorno 4", logs: logs).map(\.top), [35])
        // one range only: every session counts
        let raises: [(day: String, exercise: String, kg: Double, reps: Int)] = [("2026-12-07", "Alzate laterali al cavo", 6, 12), ("2026-12-10", "Alzate laterali al cavo", 6, 13)]
        XCTAssertEqual(WorkoutPlan.history(of: "Alzate laterali al cavo", dayName: "Giorno 1", logs: raises).count, 2)
    }
}

final class PlanVolumeTests: XCTestCase {
    private let plan = WorkoutPlan.nomoredietDays

    func testTempraPlanFollowsItsOwnRules() {
        XCTAssertEqual(PlanCheck.issues(plan), [])
    }

    func testMainGroupsGetAboutTwelveSetsAWeek() {
        let week = PlanVolume.weekly(plan)
        for group in [VolumeGroup.petto, .dorso, .spalle, .bicipiti, .quadricipiti, .femorali] {
            XCTAssertGreaterThanOrEqual(week[group] ?? 0, 12, group.rawValue)
            XCTAssertLessThanOrEqual(week[group] ?? 0, PlanVolume.deficitCeiling, group.rawValue)
        }
        XCTAssertGreaterThanOrEqual(week[.tricipiti] ?? 0, PlanVolume.floor)
        XCTAssertGreaterThanOrEqual(week[.glutei] ?? 0, PlanVolume.floor)
    }

    func testIndirectWorkCountsHalf() {
        let day = WorkoutDay(name: "G", focus: "", blocks: [ExerciseBlock(label: "A", restSeconds: 90, exercises: [
            Exercise(name: "Lat machine presa neutra", pattern: "pull_v", sets: 3, reps: "6–10", rir: "1", cue: "", stretch: "")])])
        let week = PlanVolume.weekly([day], waveSets: 4)
        XCTAssertEqual(week[.dorso], 4)
        XCTAssertEqual(week[.bicipiti], 2)
    }

    func testCheckFindsPairsForTheSameMuscleAndTooManySets() {
        let curl = Exercise(name: "Curl con manubri", pattern: "curl", sets: 3, reps: "12–15", rir: "1", cue: "", stretch: "")
        let scott = Exercise(name: "Curl alla panca Scott", pattern: "curl", sets: 3, reps: "12–15", rir: "1", cue: "", stretch: "")
        let issues = PlanCheck.issues([WorkoutDay(name: "G", focus: "", blocks: [ExerciseBlock(label: "A", restSeconds: 90, exercises: [curl, scott])])])
        XCTAssertEqual(issues.count, 3) // 10 sets at the peak, same muscle in the pair, nothing in the stretched position
    }

    func testLessVolumeTakesTwoSetsAndNeverGoesUnderEight() {
        let less = PlanVolume.change(.petto, more: false, days: plan, deficit: true)
        XCTAssertEqual(less.count, 2)
        XCTAssertTrue(less.allSatisfy { $0.sets == 2 })
        var lighter = plan
        for c in less {
            for d in lighter.indices where lighter[d].name == c.day {
                for b in lighter[d].blocks.indices {
                    for e in lighter[d].blocks[b].exercises.indices where lighter[d].blocks[b].exercises[e].name == c.exercise {
                        lighter[d].blocks[b].exercises[e].sets = c.sets
                    }
                }
            }
        }
        let before = PlanVolume.weekly(plan)[.petto] ?? 0, after = PlanVolume.weekly(lighter)[.petto] ?? 0
        XCTAssertEqual(before - after, 2)
        XCTAssertGreaterThanOrEqual(after, PlanVolume.floor)
        // a group already small is left alone
        let small = [WorkoutDay(name: "G", focus: "", blocks: [plan[0].blocks[0], plan[0].blocks[2]])]
        XCTAssertTrue(PlanVolume.change(.spalle, more: false, days: small, deficit: false).isEmpty)
    }

    func testMoreVolumeStopsAtTheSessionLimit() {
        // chest already has 5 + 2 sets in the heaviest week: no room without passing 7 in a session
        XCTAssertTrue(PlanVolume.change(.petto, more: true, days: plan, deficit: false).isEmpty)
    }

    func testOneSideAtATimeWeighsHalf() {
        XCTAssertEqual(Strength.ratio("Leg press 45° singola piedi alti"), Strength.ratio("Leg press 45°") / 2)
        XCTAssertLessThan(Strength.ratio("Alzate laterali al cavo"), 0.15)
    }
}

final class CycleReviewTests: XCTestCase {
    private func sets(_ loads: [(String, Double, Int)]) -> [SetPoint] { loads.map { SetPoint(day: $0.0, exercise: "x", kg: $0.1, reps: $0.2) } }

    func testStrengthChangeComparesFirstAndLastSessions() throws {
        XCTAssertNil(CycleReview.strengthChange(sets([("2026-12-01", 40, 8)])))
        let up = try XCTUnwrap(CycleReview.strengthChange(sets([("2026-12-01", 40, 8), ("2026-12-08", 40, 9), ("2026-12-15", 40, 10)])))
        XCTAssertGreaterThan(up, 1)
        let flat = try XCTUnwrap(CycleReview.strengthChange(sets([("2026-12-01", 40, 8), ("2026-12-08", 40, 9), ("2026-12-15", 40, 8)])))
        XCTAssertEqual(flat, 0, accuracy: 0.001)
        // four sessions: best of the first two against best of the last two
        let four = try XCTUnwrap(CycleReview.strengthChange(sets([("2026-12-01", 40, 8), ("2026-12-04", 40, 10), ("2026-12-08", 40, 10), ("2026-12-11", 40, 7)])))
        XCTAssertEqual(four, 0, accuracy: 0.001)
    }

    func testVolumeGoesDownOnlyWhenStuckAndTired() {
        XCTAssertNil(CycleReview.verdict(changes: [], tired: true, painful: false))
        XCTAssertEqual(CycleReview.verdict(changes: [0, 3], tired: true, painful: false), .less)
        XCTAssertEqual(CycleReview.verdict(changes: [0, -1], tired: false, painful: false), .swap)
        XCTAssertEqual(CycleReview.verdict(changes: [2, 3, 0], tired: true, painful: false), .more)
        XCTAssertEqual(CycleReview.verdict(changes: [2, 3], tired: true, painful: true), .keep)
    }

    func testFatigueSignals() {
        let today = "2026-12-20"
        XCTAssertTrue(CycleReview.fatigue([], today: today, strengthDown: false).isEmpty)
        let fine = [CheckIn(day: "2026-12-10", energy: 4, sleep: 4), CheckIn(day: "2026-12-18", energy: 4, sleep: 4)]
        XCTAssertTrue(CycleReview.fatigue(fine, today: today, strengthDown: false).isEmpty)
        XCTAssertEqual(CycleReview.fatigue(fine + [CheckIn(day: "2026-12-19", energy: 2, sleep: 4)], today: today, strengthDown: false), ["energia bassa"])
        XCTAssertEqual(CycleReview.fatigue(fine + [CheckIn(day: "2026-12-19", energy: 4, sleep: 2)], today: today, strengthDown: false), ["sonno peggiorato"])
        XCTAssertEqual(CycleReview.fatigue([CheckIn(day: "2026-12-19", energy: 4, sleep: 4, pains: [.spalle])], today: today, strengthDown: true),
                       ["dolori a spalle", "forza in calo"])
        // older than two weeks: forgotten
        XCTAssertTrue(CycleReview.fatigue([CheckIn(day: "2026-12-01", energy: 1, sleep: 1, pains: [.petto])], today: today, strengthDown: false).isEmpty)
    }

    func testStrengthIsDownWithTwoCompoundLifts() {
        XCTAssertFalse(CycleReview.strengthDown([-3, 1, 0]))
        XCTAssertTrue(CycleReview.strengthDown([-3, -2.5, 4]))
    }

    func testCycleStartsWithTheThreeSetWeek() {
        let start = SetWave.mondayOf(DayId.date("2026-12-07"))
        XCTAssertEqual(DayId.string(SetWave.cycleStart(on: DayId.date("2026-12-09"), start: start)), "2026-12-07")
        XCTAssertEqual(DayId.string(SetWave.cycleStart(on: DayId.date("2026-12-27"), start: start)), "2026-12-07")
        XCTAssertEqual(DayId.string(SetWave.cycleStart(on: DayId.date("2026-12-28"), start: start)), "2026-12-28")
    }
}

final class PhaseReviewTests: XCTestCase {
    private let start = "2026-11-30" // Monday

    /// Three weigh-ins a week with the given weekly averages, and a diary complete on `logged` days out of 21.
    private func review(_ goal: Profile.Goal, _ means: [Double], logged: Int = 21, strengthDown: Bool = false, perWeek: Int = 3) -> PhaseReview.Result {
        var weights: [(day: String, kg: Double)] = []
        for (week, kg) in means.enumerated() {
            for i in 0..<perWeek { weights.append((day: DayId.shift(start, by: week * 7 + i * 2), kg: kg)) }
        }
        var kcal: [String: Double] = [:]
        for i in 0..<logged { kcal[DayId.shift(start, by: i)] = 1900 }
        return PhaseReview.review(.init(goal: goal, start: start, weights: weights, kcalByDay: kcal, target: 2000, strengthDown: strengthDown))
    }

    func testCutPace() {
        XCTAssertEqual(review(.dimagrire, [86, 84.8, 83.6]).verdict, .tooFast)   // −1.4% a week
        XCTAssertEqual(review(.dimagrire, [86, 85.4, 84.8]).verdict, .onTrack)   // −0.7%
        XCTAssertEqual(review(.dimagrire, [86, 85.7, 85.4]).verdict, .slow)      // −0.35%
        XCTAssertEqual(review(.dimagrire, [86, 86, 85.9]).verdict, .stalled)
    }

    func testWithoutEnoughDataNothingChanges() {
        XCTAssertEqual(review(.dimagrire, [86, 86, 86], logged: 12).verdict, .record)
        XCTAssertEqual(review(.dimagrire, [86, 86, 86], perWeek: 2).verdict, .record)
        XCTAssertNil(review(.dimagrire, [86, 86, 86], perWeek: 2).rate)
        // between 70% and 80% of the diary a stall is not judged
        XCTAssertEqual(review(.dimagrire, [86, 86, 86], logged: 16).verdict, .record)
        // half a day of food does not count as a diary day
        let half = PhaseReview.review(.init(goal: .dimagrire, start: start, weights: [], kcalByDay: [start: 900], target: 2000, strengthDown: false))
        XCTAssertEqual(half.diary, 0)
    }

    func testFallingStrengthComesFirst() {
        XCTAssertEqual(review(.dimagrire, [86, 85.4, 84.8], strengthDown: true).verdict, .recover)
        XCTAssertEqual(review(.dimagrire, [86, 84.8, 83.6], strengthDown: true).verdict, .tooFast)
    }

    func testLeanBulkPace() {
        XCTAssertEqual(review(.massa, [80, 80.1, 80.2]).verdict, .onTrack)       // 0.43 kg a month
        XCTAssertEqual(review(.massa, [80, 80.5, 81]).verdict, .gainFast)
        XCTAssertEqual(review(.massa, [80, 80, 80]).verdict, .gainSlow)
    }

    func testClosingTheCut() {
        XCTAssertEqual(PhaseReview.closingWeeks(cutWeeks: 11), 2)
        XCTAssertEqual(PhaseReview.closingWeeks(cutWeeks: 12), 4)
    }

    func testABreakPutsCaloriesAtMaintenanceUntilItsLastDay() {
        var p = Profile()
        p.goal = .dimagrire
        p.manualKcal = 1800
        p.pauseUntil = DayId.today
        XCTAssertEqual(Nutrition.dailyTarget(p), Nutrition.maintenance(p).rounded())
        p.pauseUntil = DayId.shift(DayId.today, by: -1)
        XCTAssertEqual(Nutrition.dailyTarget(p), 1800)
    }
}

final class WeekBudgetTests: XCTestCase {
    func testAHeavyDayIsSpreadOverTheRestOfTheWeek() {
        // Wednesday; Monday 600 over, Tuesday on plan
        let s = WeekBudget.status(today: "2026-12-16", eaten: ["2026-12-14": 2600, "2026-12-15": 2000, "2026-12-16": 500], floor: 1500) { _ in 2000 }
        XCTAssertEqual(s.balance, 600)
        XCTAssertEqual(s.perDay, 120)
        XCTAssertEqual(s.left, 14000 - 2600 - 2000 - 500)
        XCTAssertTrue(WeekBudget.line(s).contains("120"))
    }

    func testAForgottenDayIsNotASaving() {
        let s = WeekBudget.status(today: "2026-12-16", eaten: ["2026-12-14": 400], floor: 1500) { _ in 2000 }
        XCTAssertEqual(s.balance, 0)
        XCTAssertTrue(WeekBudget.line(s).contains("in linea"))
    }

    func testNobodyIsAskedToEatUnderTheFloor() {
        let s = WeekBudget.status(today: "2026-12-20", eaten: ["2026-12-19": 4500], floor: 1800) { _ in 2000 }
        XCTAssertEqual(s.perDay, 200)
        // already at the floor: says so instead of "in linea"
        let atFloor = WeekBudget.status(today: "2026-12-20", eaten: ["2026-12-19": 2600], floor: 2000) { _ in 2000 }
        XCTAssertEqual(atFloor.perDay, 0)
        XCTAssertFalse(WeekBudget.line(atFloor).contains("in linea"))
    }
}

@MainActor
final class CoachProposalTests: XCTestCase {
    func testProposalsSurviveSaving() throws {
        let option = CoachProposal.Option(label: "ok", actions: [
            .sets([SetChange(day: "Giorno 1", exercise: "Curl", sets: 2)]), .keepSwap(original: "a", name: nil), .kcal(nil), .kcal(2100),
            .steps(9000), .pause(until: "2026-12-27", thenBulk: true), .goal("massa"), .plan(WorkoutPlan.nomoredietDays)])
        var proposal = CoachProposal(id: "x", icon: "flag", title: "t", why: "w", options: [option])
        proposal.state = .accepted("ok")
        let back = try JSONDecoder().decode(CoachProposal.self, from: JSONEncoder().encode(proposal))
        XCTAssertEqual(back, proposal)
    }

    func testAcceptedChangesCanBeUndone() {
        let store = ProfileStore.shared, before = store.profile
        defer { store.profile = before }
        for action in [CoachAction.kcal(2345), .steps(9999), .pause(until: "2099-01-01", thenBulk: true), .goal(Profile.Goal.massa.rawValue)] {
            let back = ReviewStore.inverse(action)
            ReviewStore.apply(action)
            XCTAssertNotEqual(store.profile, before)
            ReviewStore.apply(back)
            XCTAssertEqual(store.profile.manualKcal, before.manualKcal)
            XCTAssertEqual(store.profile.stepGoal, before.stepGoal)
            XCTAssertEqual(store.profile.pauseUntil, before.pauseUntil)
            XCTAssertEqual(store.profile.goal, before.goal)
        }
    }

    func testSetChangesAreAppliedAndUndone() {
        let store = PlanStore.shared, before = store.customDays
        defer { store.customDays = before }
        store.customDays = WorkoutPlan.nomoredietDays
        let change = CoachAction.sets([SetChange(day: "Giorno 1", exercise: "Curl su panca inclinata", sets: 2)])
        let back = ReviewStore.inverse(change)
        ReviewStore.apply(change)
        XCTAssertEqual(store.customDays[0].blocks[3].exercises[0].sets, 2)
        ReviewStore.apply(back)
        XCTAssertEqual(store.customDays, WorkoutPlan.nomoredietDays)
    }
}
