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

final class GlassesLinkTests: XCTestCase {
    private func frame(_ command: UInt8, _ content: [UInt8]) -> Data { GlassesProtocol.packet(command, content) }

    func testCommandsAreTheOnesTheRealGlassesAnswered() {
        XCTAssertEqual([UInt8](GlassesProtocol.shoot(2)), [188, 65, 5, 0, 60, 156, 2, 1, 6, 2, 2])
        XCTAssertEqual([UInt8](GlassesProtocol.shoot(4)), [188, 65, 5, 0, 191, 62, 2, 1, 6, 4, 4])
        XCTAssertEqual([UInt8](GlassesProtocol.page(3)), [188, 253, 5, 0, 25, 116, 1, 3, 0, 3, 0])
        XCTAssertEqual([UInt8](GlassesProtocol.battery), [188, 66, 1, 0, 126, 128, 1])
    }

    func testTheNoticeOfTheG6CarriesThePages() {
        var reader = GlassesProtocol.Reader()
        XCTAssertEqual(reader.add(frame(0x73, [2, 0, 0x18, 1, 0])).first?.readyPages, 24)
        XCTAssertEqual(reader.add(frame(0x42, [0x63, 0])).first?.batteryPercent, 99)
    }

    /// Only the volume of their own messages changes: music and calls go back exactly as they were read.
    func testSilencingTheGlassesLeavesMusicAndCallsAlone() {
        XCTAssertEqual([UInt8](GlassesProtocol.readVolume), [0xBC, 0x51, 1, 0, 0x7E, 0x80, 1])
        let read: [UInt8] = [1, 1, 0, 16, 9, 2, 1, 15, 11, 3, 0, 16, 12, 1]
        let volume = GlassesProtocol.Volume(.init(command: 0x51, content: read))
        XCTAssertEqual(volume?.messages, 12)
        XCTAssertEqual(volume.map { [UInt8]($0.settingMessages(to: 0).dropFirst(6)) }, [2, 1, 0, 16, 9, 2, 1, 15, 11, 3, 0, 16, 0, 1])
        XCTAssertEqual(volume.map { [UInt8]($0.settingMessages(to: 200))[18] }, 16)
        XCTAssertNil(GlassesProtocol.Volume(.init(command: 0x51, content: [1, 0])))
        XCTAssertNil(GlassesProtocol.Volume(.init(command: 0x51, content: [UInt8](repeating: 0, count: 14))))
    }

    func testTheButtonOfTheGlassesSaysHowManyPhotosTheyHold() {
        var reader = GlassesProtocol.Reader()
        // as received by the iPhone on 28/12/2026, one press after the other
        XCTAssertEqual(reader.add(frame(0x73, [1, 1, 0, 0, 0, 0, 0, 1])).first?.photosHeld, 1)
        XCTAssertEqual(reader.add(frame(0x73, [1, 2, 0, 0, 0, 0, 0, 1])).first?.photosHeld, 2)
        XCTAssertNil(reader.add(frame(0x73, [2, 0, 0x18, 1, 0])).first?.photosHeld)
        XCTAssertNil(reader.add(frame(0x41, [2, 1, 6, 0xFF, 0xFF])).first?.photosHeld)
    }

    func testAPictureInPiecesWithALostOne() throws {
        let jpeg: [UInt8] = [0xFF, 0xD8] + (0..<2500).map { UInt8($0 % 200) } + [0xFF, 0xD9]
        let pages = stride(from: 0, to: jpeg.count, by: 1013).map { Array(jpeg[$0..<min($0 + 1013, jpeg.count)]) }
        func answer(_ n: Int) -> Data { frame(0xFD, [1, UInt8(pages.count), 0, UInt8(n), 0] + pages[n]) }
        var reader = GlassesProtocol.Reader(), picture = GlassesProtocol.Picture(pages: 1)
        func feed(_ data: Data, dropping lost: Int? = nil) {
            for (i, start) in stride(from: 0, to: data.count, by: 180).enumerated() where i != lost {
                for f in reader.add(data[start..<min(start + 180, data.count)]) { if let page = f.picturePage { _ = picture.add(page) } }
            }
        }
        feed(answer(0))
        XCTAssertEqual(picture.next, 1)
        feed(answer(1), dropping: 2)
        XCTAssertEqual(picture.next, 1, "a page with a hole is not a page")
        XCTAssertNil(picture.jpeg)
        reader.reset()
        feed(answer(0))
        XCTAssertEqual(picture.next, 1, "a page already received changes nothing")
        feed(answer(1))
        feed(answer(2))
        XCTAssertTrue(picture.complete)
        XCTAssertEqual(try XCTUnwrap(picture.jpeg), Data(jpeg))
    }

    func testOnlyGlassesThatWereAwayAreAnnounced() {
        let now = Date.now
        XCTAssertTrue(GlassesLink.isNews(lostAt: nil, now: now))
        XCTAssertFalse(GlassesLink.isNews(lostAt: now.addingTimeInterval(-5), now: now))
        XCTAssertTrue(GlassesLink.isNews(lostAt: now.addingTimeInterval(-600), now: now))
    }

    func testASmallPictureReachesTheAIBigger() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        func plain(_ w: CGFloat, _ h: CGFloat) -> UIImage { UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: format).image { $0.fill(CGRect(x: 0, y: 0, width: w, height: h)) } }
        let sent = try XCTUnwrap(plain(640, 480).jpegForAI().flatMap { UIImage(data: $0) })
        XCTAssertEqual(sent.size, CGSize(width: 1280, height: 960))
        XCTAssertTrue(MealRecognizer.isSmall(plain(640, 480)))
        let big = try XCTUnwrap(plain(3264, 2448).jpegForAI().flatMap { UIImage(data: $0) })
        XCTAssertEqual(big.size.width, 1568)
        XCTAssertFalse(MealRecognizer.isSmall(plain(3264, 2448)))
    }

    @MainActor func testTheGlassesPictureIsKeptAsItArrived() {
        let store = SensorStore(inMemory: true)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: CGSize(width: 640, height: 480), format: format).jpegData(withCompressionQuality: 0.6) { $0.fill(CGRect(x: 0, y: 0, width: 640, height: 480)) }
        MealInbox(store: store, real: false, recognise: { try await MockGlasses.recognise($0) }).add([IncomingPhoto(key: "intera", takenAt: .now, data: data)], from: GlassesLink.source)
        XCTAssertEqual(store.fetch(MealPhoto.self).first?.image, data)
    }

    func testTheRingIsNotAPairOfGlasses() {
        XCTAssertTrue(GlassesProtocol.isGlasses("DPVR G6_0000"))
        XCTAssertFalse(GlassesProtocol.isGlasses("R02_1A2B"))
        XCTAssertFalse(GlassesProtocol.isGlasses(nil))
    }

    @MainActor func testTheBigCopyOfTheSameShotIsNotASecondMeal() async throws {
        let inbox = MealInbox(store: SensorStore(inMemory: true), real: false, recognise: { try await MockGlasses.recognise($0) })
        let at = Date.now
        inbox.add([IncomingPhoto(key: "diretta", takenAt: at, data: MockGlasses.picture)], from: GlassesLink.source)
        let copy = IncomingPhoto(key: "libreria", takenAt: at.addingTimeInterval(8), data: MockGlasses.picture)
        let later = IncomingPhoto(key: "altra", takenAt: at.addingTimeInterval(600), data: MockGlasses.picture)
        XCTAssertEqual(inbox.notDirect([copy, later]).map(\.key), ["altra"])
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
