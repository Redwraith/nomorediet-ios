import Foundation
import SwiftData

// Everything that comes from the ring, the iPhone's own sensors and the glasses lives in its own store
// (sensori.store): the diary, the weight and the logged sets stay in theirs, untouched by these models.
// A set counted by a sensor is written twice: as a normal SetLog (what the plan and the coach read) and as a
// DetectedSet here (how it was counted, how sure we are, what the user corrected).

enum SourceKind: String, Codable, CaseIterable, Identifiable {
    case anello, iphone, orologio, fotocamera, simulato
    var id: String { rawValue }
    var title: String {
        switch self {
        case .anello: "Anello"
        case .iphone: "iPhone"
        case .orologio: "Apple Watch"
        case .fotocamera: "Fotocamera"
        case .simulato: "Simulato"
        }
    }
}

@Model
final class SensorDevice {
    var uid: String = ""
    var kindRaw: String = SourceKind.anello.rawValue
    var name: String = ""
    var hardware: String = ""
    var firmware: String = ""
    var battery: Int = -1
    /// Samples per second really received, not the declared ones.
    var measuredHz: Double = 0
    var lastSeen: Date = Date.now

    init(uid: String, kind: SourceKind, name: String) {
        self.uid = uid
        self.kindRaw = kind.rawValue
        self.name = name
        self.lastSeen = .now
    }
}

/// One recording: a whole workout, or a test set whose reps the user declared. The raw samples are in `file`.
@Model
final class SensorSession {
    var uid: String = UUID().uuidString
    var day: String = ""
    var sourceRaw: String = SourceKind.anello.rawValue
    var startedAt: Date = Date.now
    var endedAt: Date?
    var samples: Int = 0
    var hz: Double = 0
    var file: String = ""
    /// Test sets only.
    var exercise: String = ""
    var mode: String = ""
    var declaredReps: Int = 0
    var countedReps: Int = -1

    init(day: String, source: SourceKind, startedAt: Date = .now) {
        self.uid = UUID().uuidString
        self.day = day
        self.sourceRaw = source.rawValue
        self.startedAt = startedAt
    }

    var source: SourceKind { SourceKind(rawValue: sourceRaw) ?? .anello }
}

/// One repetition of a detected set.
struct RepMark: Codable, Hashable {
    /// Seconds from the start of the set.
    var at: Double
    /// Seconds from the previous one.
    var seconds: Double
}

@Model
final class DetectedSet {
    enum Status: String, Codable {
        /// Written in the plan but not sure: one tap confirms or corrects it.
        case provvisoria
        /// Sure enough to stand on its own, or confirmed by the user.
        case confermata, corretta
        /// The user said there was no set.
        case eliminata
    }

    var uid: String = UUID().uuidString
    var session: String = ""
    var day: String = ""
    var exercise: String = ""
    var index: Int = 1
    /// `createdAt` of the SetLog written in the plan: the link between the two stores.
    var logDate: Date = Date.now
    var sourceRaw: String = SourceKind.anello.rawValue
    var startedAt: Date = Date.now
    var endedAt: Date = Date.now
    /// What the engine counted, before the personal correction.
    var counted: Int = 0
    var reps: Int = 0
    var kg: Double = 0
    var plannedMin: Int = 0
    var plannedMax: Int = 0
    var plannedKg: Double = 0
    /// Reps done after taking weight off, in the dropset of the last set.
    var dropReps: Int = 0
    /// Real rest before this set, in seconds (0 = first set, or unknown).
    var restBefore: Double = 0
    var duration: Double = 0
    var tension: Double = 0
    var tempo: Double = 0
    var slowdown: Double = 0
    /// How the hand was held (g), to recognise the exercise in the next rounds.
    var gx: Double = 0
    var gy: Double = 0
    var gz: Double = 0
    var note: String = ""
    var confidenceRaw: String = CountConfidence.bassa.rawValue
    var statusRaw: String = Status.provvisoria.rawValue
    var repsData: Data = Data()

    init(day: String, exercise: String, index: Int, source: SourceKind) {
        self.uid = UUID().uuidString
        self.day = day
        self.exercise = exercise
        self.index = index
        self.sourceRaw = source.rawValue
    }

    var source: SourceKind { SourceKind(rawValue: sourceRaw) ?? .anello }
    var confidence: CountConfidence {
        get { CountConfidence(rawValue: confidenceRaw) ?? .bassa }
        set { confidenceRaw = newValue.rawValue }
    }
    var status: Status {
        get { Status(rawValue: statusRaw) ?? .provvisoria }
        set { statusRaw = newValue.rawValue }
    }
    var marks: [RepMark] {
        get { (try? JSONDecoder().decode([RepMark].self, from: repsData)) ?? [] }
        set { repsData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }
}

/// Counted against real, from the plan or from a test set: what the personal model learns from.
@Model
final class SetCorrection {
    /// Uid of the detected set or test recording: correcting the same set twice keeps one row.
    var origin: String = ""
    var exercise: String = ""
    var sourceRaw: String = SourceKind.anello.rawValue
    var counted: Int = 0
    var actual: Int = 0
    var at: Date = Date.now

    init(origin: String, exercise: String, source: SourceKind, counted: Int, actual: Int) {
        self.origin = origin
        self.exercise = exercise
        self.sourceRaw = source.rawValue
        self.counted = counted
        self.actual = actual
        self.at = .now
    }
}

/// What the plan asked for on a day, kept to compare it with what was done (the plan itself changes every week).
@Model
final class SetPlan {
    var day: String = ""
    var exercise: String = ""
    var sets: Int = 0
    var minReps: Int = 0
    var maxReps: Int = 0
    var kg: Double = 0
    var rest: Int = 0

    init(day: String, exercise: String, sets: Int, minReps: Int, maxReps: Int, kg: Double, rest: Int) {
        self.day = day
        self.exercise = exercise
        self.sets = sets
        self.minReps = minReps
        self.maxReps = maxReps
        self.kg = kg
        self.rest = rest
    }
}

/// Battery, heart rate, SpO2, steps and sleep read from the ring. They stay here: calories keep using Apple Health.
@Model
final class HealthReading {
    enum Kind: String, Codable, CaseIterable { case battito, spo2, passi, sonno }
    var kindRaw: String = Kind.battito.rawValue
    var value: Double = 0
    var at: Date = Date.now
    var device: String = ""
    var detail: String = ""

    init(kind: Kind, value: Double, at: Date = .now, device: String, detail: String = "") {
        self.kindRaw = kind.rawValue
        self.value = value
        self.at = at
        self.device = device
        self.detail = detail
    }
    var kind: Kind { Kind(rawValue: kindRaw) ?? .battito }
}

/// A photo from the glasses (or chosen from the library), from its arrival to the diary.
@Model
final class MealPhoto {
    enum Status: String, Codable {
        /// Waiting for a connection or for an AI engine.
        case attesa
        /// Recognised: the user adds it to the diary with one tap.
        case pronta
        case salvata, scartata
        /// Recognition failed more than once: to be done by hand.
        case daRivedere
    }

    /// Same photo imported twice: same key, one row.
    @Attribute(.unique) var key: String = ""
    var source: String = ""
    var takenAt: Date = Date.now
    var importedAt: Date = Date.now
    @Attribute(.externalStorage) var image: Data?
    var statusRaw: String = Status.attesa.rawValue
    var dish: String = ""
    var note: String = ""
    var itemsData: Data = Data()
    var attempts: Int = 0

    init(key: String, source: String, takenAt: Date, image: Data) {
        self.key = key
        self.source = source
        self.takenAt = takenAt
        self.importedAt = .now
        self.image = image
    }

    var status: Status {
        get { Status(rawValue: statusRaw) ?? .attesa }
        set { statusRaw = newValue.rawValue }
    }
    var items: [SavedMeal.Item] {
        get { (try? JSONDecoder().decode([SavedMeal.Item].self, from: itemsData)) ?? [] }
        set { itemsData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }
    var kcal: Double { items.reduce(0) { $0 + $1.per100.kcal * $1.grams / 100 } }
}

/// First version of the sensor store. The next one adds a SensorSchemaV2 and a stage here.
enum SensorSchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)
    static var models: [any PersistentModel.Type] {
        [SensorDevice.self, SensorSession.self, DetectedSet.self, SetCorrection.self, SetPlan.self, HealthReading.self, MealPhoto.self]
    }
}

enum SensorMigration: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [SensorSchemaV1.self] }
    static var stages: [MigrationStage] { [] }
}

@MainActor
final class SensorStore: ObservableObject {
    static let shared = SensorStore()
    let container: ModelContainer
    /// The store on disk could not be opened: the app works, sensor data of this run are not kept.
    let temporary: Bool
    var context: ModelContext { container.mainContext }

    /// `url` nil with `inMemory` false = the app's own store.
    init(inMemory: Bool = false, url: URL? = nil) {
        let schema = Schema(versionedSchema: SensorSchemaV1.self)
        let folder = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let disk = ModelConfiguration("sensori", schema: schema, url: url ?? folder.appending(path: "sensori.store"))
        let memory = ModelConfiguration("sensori", schema: schema, isStoredInMemoryOnly: true)
        if !inMemory, let opened = try? ModelContainer(for: schema, migrationPlan: SensorMigration.self, configurations: disk) {
            container = opened
            temporary = false
        } else {
            if !inMemory { DebugLog.shared.add("error", "sensori", "Archivio sensori non apribile: uso la memoria per questa volta.") }
            // an empty in-memory store of a valid schema always opens
            container = try! ModelContainer(for: schema, configurations: memory)
            temporary = true
        }
    }

    func fetch<T: PersistentModel>(_ type: T.Type = T.self, sort: [SortDescriptor<T>] = [], where filter: Predicate<T>? = nil) -> [T] {
        (try? context.fetch(FetchDescriptor<T>(predicate: filter, sortBy: sort))) ?? []
    }

    func save() {
        do { try context.save() } catch { DebugLog.shared.add("error", "sensori", "Salvataggio non riuscito: \(error.localizedDescription)") }
        objectWillChange.send()
    }

    // MARK: Sets

    func detected(on day: String) -> [DetectedSet] {
        fetch(sort: [SortDescriptor(\DetectedSet.startedAt)], where: #Predicate<DetectedSet> { $0.day == day })
    }

    /// The detection behind a logged set, if a sensor counted it.
    func detected(for log: SetLog) -> DetectedSet? {
        detected(on: log.day).first { $0.exercise == log.exercise && $0.status != .eliminata && abs($0.logDate.timeIntervalSince(log.createdAt)) < 0.01 }
    }

    func profile(_ exercise: String, source: SourceKind) -> RepProfile {
        let raw = source.rawValue
        let rows = fetch(sort: [SortDescriptor(\SetCorrection.at)], where: #Predicate<SetCorrection> { $0.exercise == exercise && $0.sourceRaw == raw })
        return RepProfile(initial: SensorSupport.startingOffset(exercise, source: source), differences: rows.map { $0.actual - $0.counted })
    }

    func learn(origin: String, exercise: String, source: SourceKind, counted: Int, actual: Int) {
        guard counted > 0, actual > 0 else { return }
        if let old = fetch(where: #Predicate<SetCorrection> { $0.origin == origin }).first {
            old.actual = actual
        } else {
            context.insert(SetCorrection(origin: origin, exercise: exercise, source: source, counted: counted, actual: actual))
        }
        save()
    }

    /// How precise the count has been on this phone, with this device: only sets the user checked.
    struct Accuracy: Equatable {
        var exercise: String
        var sets: Int
        var exact: Int
        var withinOne: Int
        var meanError: Double
        var maxError: Int
        /// Enough real sets, and good enough, to trust the count without looking.
        var reliable: Bool { sets >= 20 && Double(withinOne) / Double(sets) >= 0.95 && maxError <= 2 }
    }

    nonisolated static func accuracy(_ rows: [(exercise: String, counted: Int, actual: Int)]) -> [Accuracy] {
        Dictionary(grouping: rows, by: \.exercise).map { name, all in
            let errors = all.map { abs($0.counted - $0.actual) }
            return Accuracy(exercise: name, sets: all.count, exact: errors.filter { $0 == 0 }.count, withinOne: errors.filter { $0 <= 1 }.count,
                            meanError: Double(errors.reduce(0, +)) / Double(max(1, errors.count)), maxError: errors.max() ?? 0)
        }
        .sorted { $0.exercise < $1.exercise }
    }

    func accuracy(source: SourceKind) -> [Accuracy] {
        let raw = source.rawValue
        return Self.accuracy(fetch(where: #Predicate<SetCorrection> { $0.sourceRaw == raw }).map { ($0.exercise, $0.counted, $0.actual) })
    }

    // MARK: Plan snapshot

    func remember(_ plan: SetPlan) {
        let day = plan.day, exercise = plan.exercise
        if let old = fetch(where: #Predicate<SetPlan> { $0.day == day && $0.exercise == exercise }).first {
            old.sets = plan.sets
            old.minReps = plan.minReps
            old.maxReps = plan.maxReps
        } else {
            context.insert(plan)
        }
    }

    func device(uid: String, kind: SourceKind, name: String) -> SensorDevice {
        if let old = fetch(where: #Predicate<SensorDevice> { $0.uid == uid }).first { return old }
        let new = SensorDevice(uid: uid, kind: kind, name: name)
        context.insert(new)
        return new
    }
}
