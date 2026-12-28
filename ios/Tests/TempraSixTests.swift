import SwiftData
import XCTest
@testable import Nomorediet

final class JumpSetsTests: XCTestCase {
    private func exercise(_ name: String, _ pattern: String) -> Exercise {
        Exercise(name: name, pattern: pattern, sets: 3, reps: "8–12", rir: "1", cue: "", stretch: "")
    }
    private func single(_ label: String, _ name: String, _ pattern: String) -> ExerciseBlock {
        ExerciseBlock(label: label, restSeconds: 60, exercises: [exercise(name, pattern)])
    }

    func testEverySessionOfTheTempraPlanIsMadeOfJumpSets() {
        for day in WorkoutPlan.nomoredietDays {
            for block in day.blocks {
                XCTAssertEqual(block.exercises.count, 2, "\(day.name) \(block.label)")
                let groups = block.exercises.compactMap { VolumeGroup.main($0) }
                XCTAssertEqual(Set(groups).count, groups.count, "\(day.name) \(block.label): stesso muscolo")
            }
            XCTAssertEqual(JumpSets.paired(day), day, "una scheda già in jump set non cambia")
        }
        XCTAssertFalse(JumpSets.canPair(WorkoutPlan.nomoredietDays))
    }

    func testSinglesArePairedNeverOnTheSameMuscle() {
        let day = WorkoutDay(name: "Prova", focus: "", blocks: [
            single("A", "Panca", "push_h"), single("B", "Croci ai cavi", "fly"), single("C", "Lat machine", "pull_v"), single("D", "Alzate laterali", "raise_l")])
        let out = JumpSets.paired(day)
        XCTAssertEqual(out.blocks.map { $0.exercises.map(\.name) }, [["Panca", "Lat machine"], ["Croci ai cavi", "Alzate laterali"]])
        XCTAssertEqual(out.blocks.map(\.label), ["A", "B"])
        XCTAssertEqual(out.blocks.flatMap(\.exercises).count, 4)
    }

    func testAnExerciseWithoutCompanionStaysAlone() {
        let day = WorkoutDay(name: "Prova", focus: "", blocks: [single("A", "Panca", "push_h"), single("B", "Croci ai cavi", "fly")])
        XCTAssertEqual(JumpSets.paired(day).blocks.map(\.exercises.count), [1, 1])
        XCTAssertFalse(JumpSets.canPair([day]))
    }
}

final class GlassesTests: XCTestCase {
    private let g6 = GlassesSignature(make: "DPVR", model: "G6", width: 3264, height: 2448, filename: "DPVR_20261228_1201.jpg")

    func testTheCameraWrittenInThePhotoDecides() {
        XCTAssertEqual(g6.prefix, "dpvr_")
        XCTAssertTrue(g6.matches(GlassesSignature(make: "dpvr ", model: "G6", width: 1600, height: 1200, filename: "altro.jpg")))
        XCTAssertFalse(g6.matches(GlassesSignature(make: "Apple", model: "iPhone 15 Pro", width: 3264, height: 2448, filename: "DPVR_1.jpg")))
        XCTAssertFalse(g6.matches(GlassesSignature(width: 3264, height: 2448, filename: "DPVR_1.jpg")))
    }

    func testWithoutACameraSizeAndNameMustAgree() {
        let plain = GlassesSignature(width: 1920, height: 1080, filename: "GL_001.jpg")
        XCTAssertTrue(plain.matches(GlassesSignature(width: 1080, height: 1920, filename: "GL_002.jpg")))
        XCTAssertFalse(plain.matches(GlassesSignature(width: 1920, height: 1080, filename: "IMG_002.jpg")))
        XCTAssertFalse(plain.matches(GlassesSignature(width: 1280, height: 720, filename: "GL_003.jpg")))
        XCTAssertFalse(plain.matches(GlassesSignature(make: "Apple", width: 1920, height: 1080, filename: "GL_004.jpg")))
        XCTAssertFalse(plain.mayMatch(GlassesSignature(width: 10, height: 10, filename: "IMG_1.jpg")))
    }

    @MainActor func testADishFromTheGlassesCanBeTakenBack() async throws {
        let container = try ModelContainer(for: FoodEntry.self, WeightEntry.self, SavedMeal.self, CustomFood.self, SetLog.self, DayInfo.self,
                                           configurations: ModelConfiguration("occhiali", isStoredInMemoryOnly: true))
        let context = container.mainContext
        let inbox = MealInbox(store: SensorStore(inMemory: true), real: false, recognise: { try await MockGlasses.recognise($0) })
        let lunch = Calendar.current.date(bySettingHour: 13, minute: 0, second: 0, of: .now)!
        context.insert(FoodEntry(day: DayId.today, slot: .pranzo, name: "Mela", grams: 150, per100: Nutrients(kcal: 52)))
        inbox.add(try await MockGlasses(shots: [lunch]).photos(after: .distantPast), from: "prova")
        await inbox.process()
        let photo = try XCTUnwrap(inbox.pending.first)
        inbox.save(photo, context: context)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<FoodEntry>()), 3)
        inbox.undo(photo, context: context)
        XCTAssertEqual(try context.fetch(FetchDescriptor<FoodEntry>()).map(\.name), ["Mela"])
        XCTAssertTrue(inbox.pending.isEmpty)
    }
}

final class CreditTests: XCTestCase {
    func testOutOfCreditIsRecognised() {
        let failure = FoodAI.creditProblem("Your credit balance is too low to access the Anthropic API. Please go to Plans & Billing to upgrade or purchase credits.")
        XCTAssertEqual(CreditLink.problem(failure?.errorDescription), .credit)
        XCTAssertNil(FoodAI.creditProblem("Overloaded"))
        XCTAssertEqual(CreditLink.problem(AIGuard.Block.budget(5).errorDescription), .budget)
        XCTAssertEqual(CreditLink.problem(AIGuard.Block.daily(25).errorDescription), .daily)
        XCTAssertNil(CreditLink.problem("Aggiunto ✓ Pranzo: pasta"))
        XCTAssertNil(CreditLink.problem(nil))
    }
}
