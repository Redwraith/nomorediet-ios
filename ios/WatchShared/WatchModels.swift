import Foundation

/// What the iPhone tells the watch: every day of the plan with today's sets, reps and loads already worked out.
/// The watch decides nothing about the training: the plan, the wave and the progression stay on the iPhone.
struct WatchPlan: Codable, Equatable {
    enum Counting: String, Codable {
        case misurato, daVerificare
        /// The hands stay still: the reps are typed.
        case no
    }

    /// A set already in the diary, to look at and correct from the wrist.
    struct Done: Codable, Equatable, Identifiable {
        var id: UUID
        var reps: Int
        var kg: Double
        var at: Date
    }

    struct Item: Codable, Equatable, Identifiable {
        /// "A1", "B2".
        var label: String
        /// Position of the jump set in the day.
        var block: Int
        var name: String
        /// "6–10".
        var range: String
        var sets: Int
        /// Reps to aim for today.
        var target: Int
        var kg: Double
        var step: Double
        /// Seconds of rest once every exercise of the jump set has done its set.
        var rest: Int
        var counting: Counting
        /// What the user's corrections taught about this exercise at the wrist.
        var offset = 0
        var dropset = false
        /// Sets already in the diary on `date`.
        var done = 0
        /// Those sets, one by one. nil = an iPhone with an older version.
        var log: [Done]?
        /// "A" of "A1".
        var set: String { String(label.prefix { !$0.isNumber }) }
        var id: String { "\(block)-\(label)-\(name)" }
    }

    struct Day: Codable, Equatable, Identifiable {
        var name: String
        var focus: String
        var items: [Item]
        var id: String { name }
        var sets: Int { items.reduce(0) { $0 + $1.sets } }
    }

    /// The day `done` refers to (yyyy-MM-dd): the day after, the counts start again from zero.
    var date: String
    var days: [Day]
    /// The one to do now.
    var today: Int
    /// Sets of the watch the iPhone has already written.
    var known: [UUID] = []

    static let key = "plan"
}

/// One set done with the watch. Sent again with the same id when it is corrected or deleted.
struct WatchSet: Codable, Equatable, Identifiable {
    var id = UUID()
    var day: String
    var exercise: String
    var reps: Int
    var kg: Double
    var start: Date
    var end: Date
    /// What the engine counted, before the personal correction. nil = typed by the user.
    var counted: Int?
    var confidence = CountConfidence.bassa
    var orientation: [Double] = []
    /// Seconds of each rep from the start of the set.
    var times: [Double] = []
    /// The user changed the number the watch had counted.
    var corrected = false
    var deleted = false
    /// When the iPhone wrote it: only for a set of its own diary corrected here.
    var at: Date?

    static let key = "set"
    static let askKey = "ask"
    static let finishKey = "finish"
}

/// Sets of a jump set changed at the wrist: the number wanted, so arriving twice does no harm.
struct WatchSetsEdit: Codable, Equatable {
    var day: String
    /// "A".
    var block: String
    var sets: Int

    static let key = "sets"
}

extension WatchPlan {
    static func dayId(_ date: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
