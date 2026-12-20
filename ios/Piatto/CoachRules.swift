import Foundation

// The coach's rules: deterministic, no AI, no network. Every rule has its id, thresholds and source in
// docs/REGOLE-COACH.md, and a test in CoachRulesTests. The ids are never shown in the app.

// MARK: - Weekly volume

/// Muscle groups the coach counts sets for.
enum VolumeGroup: String, Codable, CaseIterable {
    case petto, dorso, spalle, bicipiti, tricipiti, quadricipiti, femorali, glutei, adduttori, polpacci, addome

    /// The movement pattern of an exercise; one added by the AI may not have it, so it is read from the name.
    static func pattern(of exercise: Exercise) -> String {
        exercise.pattern.isEmpty ? PlanParser.pattern(for: exercise.name) : exercise.pattern
    }

    /// The group a movement trains directly.
    static func main(_ pattern: String) -> VolumeGroup? {
        switch pattern {
        case "push_h", "fly": return .petto
        case "pull_v", "pull_h", "pullover": return .dorso
        case "push_v", "raise_l", "rear_fly", "face_pull": return .spalle
        case "curl": return .bicipiti
        case "tri_oh", "tri_push": return .tricipiti
        case "squat", "lunge", "leg_ext": return .quadricipiti
        case "leg_curl", "hinge": return .femorali
        case "hip_thrust", "abductor": return .glutei
        case "adductor": return .adduttori
        case "calf": return .polpacci
        case "core": return .addome
        default: return nil
        }
    }

    static func main(_ exercise: Exercise) -> VolumeGroup? { main(pattern(of: exercise)) }

    /// Groups that work along: their sets count half.
    static func indirect(_ pattern: String) -> [VolumeGroup] {
        switch pattern {
        case "push_h": return [.tricipiti, .spalle]
        case "push_v": return [.tricipiti]
        case "pull_v", "pull_h": return [.bicipiti]
        case "squat", "lunge", "hinge": return [.glutei]
        default: return []
        }
    }
}

/// New number of sets for one exercise of the plan.
struct SetChange: Codable, Equatable {
    var day: String
    var exercise: String
    var sets: Int
}

enum PlanVolume {
    /// Direct sets per group and session, weekly ceiling (lower in a calorie deficit) and the floor a cut never crosses.
    static let perSession = 7
    static let ceiling = 21.0
    static let deficitCeiling = 18.0
    static let floor = 8.0
    /// Average and peak of jump set A over the 3-4-5 wave.
    static let averageWave = 4
    static let peakWave = 5

    /// Direct sets of each group in one session.
    static func direct(_ day: WorkoutDay, waveSets: Int) -> [VolumeGroup: Int] {
        var out: [VolumeGroup: Int] = [:]
        for (index, block) in day.blocks.enumerated() {
            for exercise in block.exercises {
                guard let group = VolumeGroup.main(exercise) else { continue }
                out[group, default: 0] += SessionRules.plannedSets(exercise, block: index, waveSets: waveSets)
            }
        }
        return out
    }

    /// Weekly sets of each group, indirect work counted half.
    static func weekly(_ days: [WorkoutDay], waveSets: Int = averageWave) -> [VolumeGroup: Double] {
        var out: [VolumeGroup: Double] = [:]
        for day in days {
            for (index, block) in day.blocks.enumerated() {
                for exercise in block.exercises {
                    let pattern = VolumeGroup.pattern(of: exercise)
                    let sets = Double(SessionRules.plannedSets(exercise, block: index, waveSets: waveSets))
                    if let group = VolumeGroup.main(pattern) { out[group, default: 0] += sets }
                    for group in VolumeGroup.indirect(pattern) { out[group, default: 0] += sets / 2 }
                }
            }
        }
        return out
    }

    /// Up to two sets a week more or fewer for a group, one per exercise. Every exercise is written with 2 or 3 sets
    /// (the user's own rule): the jump sets after A change first, then A, which keeps its 3-4-5 wave one set lower.
    static func change(_ group: VolumeGroup, more: Bool, days: [WorkoutDay], deficit: Bool) -> [SetChange] {
        var places: [(d: Int, b: Int, e: Int)] = []
        for d in days.indices.reversed() {
            for b in days[d].blocks.indices {
                for e in days[d].blocks[b].exercises.indices where VolumeGroup.main(days[d].blocks[b].exercises[e]) == group {
                    places.append((d: d, b: b, e: e))
                }
            }
        }
        var plan = days
        var out: [SetChange] = []
        for place in places.filter({ $0.b > 0 }) + places.filter({ $0.b == 0 }) where out.count < 2 {
            let exercise = plan[place.d].blocks[place.b].exercises[place.e]
            let written = min(3, max(exercise.sets, 1))
            let next = more ? written + 1 : written - 1
            guard next == 2 || next == 3 else { continue }
            var trial = plan
            trial[place.d].blocks[place.b].exercises[place.e].sets = next
            let week = weekly(trial)[group] ?? 0
            let session = direct(trial[place.d], waveSets: peakWave)[group] ?? 0
            if more {
                guard week <= (deficit ? deficitCeiling : ceiling), session <= perSession else { continue }
            } else {
                guard week >= floor else { continue }
            }
            plan = trial
            out.append(SetChange(day: plan[place.d].name, exercise: exercise.name, sets: next))
        }
        return out
    }
}

/// What does not fit the method in a plan: shown next to a change asked to the AI, and checked by the tests on
/// Tempra's own plan.
enum PlanCheck {
    /// Loads the muscle when it is long.
    static func isLengthened(_ exercise: Exercise) -> Bool {
        let n = exercise.name.lowercased()
        switch VolumeGroup.pattern(of: exercise) {
        case "fly", "tri_oh", "hinge", "squat", "lunge", "adductor", "pull_v", "pull_h", "pullover": return true
        case "push_h": return n.contains("manubri") || n.contains("chest press")
        case "raise_l", "rear_fly": return n.contains("cavo") || n.contains("cavi")
        case "curl": return n.contains("inclinata") || n.contains("bayesian") || n.contains("matter")
        case "leg_curl": return n.contains("sedut")
        case "leg_ext": return n.contains("reclinat")
        default: return false
        }
    }

    static func issues(_ days: [WorkoutDay]) -> [String] {
        var out: [String] = []
        var trained = Set<VolumeGroup>(), lengthened = Set<VolumeGroup>()
        for day in days {
            let sets = PlanVolume.direct(day, waveSets: PlanVolume.peakWave)
            for group in VolumeGroup.allCases {
                if let n = sets[group], n > PlanVolume.perSession {
                    out.append("\(day.name): \(n) serie di \(group.rawValue) nella settimana da 5, meglio non più di \(PlanVolume.perSession) a seduta.")
                }
            }
            for block in day.blocks {
                let groups = block.exercises.compactMap { VolumeGroup.main($0) }
                if Set(groups).count < groups.count {
                    out.append("\(day.name), jump set \(block.label): i due esercizi lavorano lo stesso muscolo.")
                }
                for exercise in block.exercises {
                    let pattern = VolumeGroup.pattern(of: exercise)
                    let main = VolumeGroup.main(pattern)
                    if let main { trained.insert(main) }
                    if isLengthened(exercise) {
                        if let main { lengthened.insert(main) }
                        lengthened.formUnion(VolumeGroup.indirect(pattern))
                    }
                }
            }
        }
        for group in VolumeGroup.allCases where trained.contains(group) && !lengthened.contains(group) && group != .polpacci && group != .addome {
            out.append("Manca un esercizio in allungamento per \(group.rawValue).")
        }
        return out
    }
}

// MARK: - Strength and fatigue

/// One logged set, as the rules read it.
struct SetPoint: Equatable {
    var day: String
    var exercise: String
    var kg: Double
    var reps: Int
}

/// How the user feels, told with a few taps at the end of a workout: 1 (bad) to 5 (great).
struct CheckIn: Codable, Equatable {
    var day: String
    var energy: Int
    var sleep: Int
    var pains: [VolumeGroup] = []
}

enum CycleReview {
    /// Change (%) of the best estimated 1RM between the first and the last sessions: two against two when there are
    /// at least four, one against one with two or three (an exercise done once a week has three in a 3-week cycle).
    static func strengthChange(_ sets: [SetPoint]) -> Double? {
        let days = Dictionary(grouping: sets.filter { $0.kg > 0 && $0.reps > 0 }, by: \.day)
        let best: [Double] = days.keys.sorted().map { day in
            (days[day] ?? []).map { Strength.oneRepMax(kg: $0.kg, reps: $0.reps) }.max() ?? 0
        }
        guard best.count >= 2 else { return nil }
        let n = best.count >= 4 ? 2 : 1
        let first = best.prefix(n).max() ?? 0, last = best.suffix(n).max() ?? 0
        guard first > 0 else { return nil }
        return (last - first) / first * 100
    }

    /// Strength is falling when at least two compound lifts lost 2.5% or more.
    static func strengthDown(_ compoundChanges: [Double]) -> Bool { compoundChanges.filter { $0 <= -2.5 }.count >= 2 }

    /// Signs that the body is not recovering, in plain words (empty = none).
    static func fatigue(_ checkIns: [CheckIn], today: String, strengthDown: Bool) -> [String] {
        var out: [String] = []
        let recent = checkIns.filter { $0.day > DayId.shift(today, by: -14) && $0.day <= today }.sorted { $0.day < $1.day }
        if let last = recent.last {
            if last.energy <= 2 { out.append("energia bassa") }
            let before = checkIns.filter { $0.day < last.day && $0.day >= DayId.shift(last.day, by: -21) }.map { Double($0.sleep) }
            if before.count >= 2, before.reduce(0, +) / Double(before.count) - Double(last.sleep) >= 2 { out.append("sonno peggiorato") }
        }
        let pains = painful(checkIns, today: today)
        if !pains.isEmpty { out.append("dolori a " + pains.map(\.rawValue).joined(separator: ", ")) }
        if strengthDown { out.append("forza in calo") }
        return out
    }

    /// Groups that hurt in the last 14 days.
    static func painful(_ checkIns: [CheckIn], today: String) -> [VolumeGroup] {
        let recent = checkIns.filter { $0.day > DayId.shift(today, by: -14) && $0.day <= today }
        return VolumeGroup.allCases.filter { group in recent.contains { $0.pains.contains(group) } }
    }

    enum Verdict: Equatable { case more, keep, swap, less }

    /// What to do with the volume of a group next cycle, from how its exercises moved. Nil without data.
    /// - at least half of them not up by 1%: fewer sets if the body is tired, else same sets with other exercises;
    /// - going up: more sets, unless that group hurts.
    static func verdict(changes: [Double], tired: Bool, painful: Bool) -> Verdict? {
        guard !changes.isEmpty else { return nil }
        let flat = changes.filter { $0 < 1 }.count
        if flat * 2 >= changes.count { return tired ? .less : .swap }
        return painful ? .keep : .more
    }
}

// MARK: - Phase review (calories)

enum PhaseReview {
    struct Input {
        var goal: Profile.Goal
        /// First day (Monday) of the three full weeks reviewed.
        var start: String
        var weights: [(day: String, kg: Double)]
        var kcalByDay: [String: Double]
        /// Average daily calories of the plan.
        var target: Double
        var strengthDown: Bool
    }

    enum Verdict: Equatable { case record, tooFast, recover, onTrack, slow, stalled, gainFast, gainSlow }

    struct Result: Equatable {
        var verdict: Verdict
        /// Weight change per week, % of body weight (negative = losing). Nil with too few weigh-ins.
        var rate: Double?
        /// Kilos per month at this pace.
        var kgPerMonth: Double?
        /// Share of days with a diary that counts.
        var diary: Double
        var weighIns: [Int]
    }

    /// A diary day counts when it has at least half of the plan's calories.
    static func review(_ input: Input) -> Result {
        let days = (0..<21).map { DayId.shift(input.start, by: $0) }
        let valid = days.filter { (input.kcalByDay[$0] ?? 0) >= input.target * 0.5 }.count
        let diary = Double(valid) / 21
        let weeks: [[Double]] = (0..<3).map { week in
            let inWeek = Set(days[(week * 7)..<(week * 7 + 7)])
            return input.weights.filter { inWeek.contains($0.day) }.map(\.kg)
        }
        let counts = weeks.map(\.count)
        guard counts.allSatisfy({ $0 >= 3 }) else {
            return Result(verdict: .record, rate: nil, kgPerMonth: nil, diary: diary, weighIns: counts)
        }
        let means = weeks.map { $0.reduce(0, +) / Double($0.count) }
        // least squares through three equally spaced points: the middle one does not change the slope
        let slope = (means[2] - means[0]) / 2
        let rate = slope / (means.reduce(0, +) / 3) * 100
        let monthly = slope / 7 * 30.4
        func result(_ v: Verdict) -> Result { Result(verdict: v, rate: rate, kgPerMonth: monthly, diary: diary, weighIns: counts) }

        guard diary >= 0.7 else { return result(.record) }
        let loss = -rate
        if input.strengthDown { return result(loss > 1 ? .tooFast : .recover) }
        switch input.goal {
        case .dimagrire:
            if loss > 1 { return result(.tooFast) }
            if loss >= 0.5 { return result(.onTrack) }
            if loss >= 0.25 { return result(.slow) }
            return result(diary > 0.8 ? .stalled : .record)
        case .ricomposizione, .mantenere:
            return result(loss > 1 ? .tooFast : .onTrack)
        case .massa:
            if monthly > 1 { return result(.gainFast) }
            if monthly < 0.25 { return result(diary > 0.8 ? .gainSlow : .record) }
            return result(.onTrack)
        }
    }

    /// Weeks of maintenance that close a cut: 4 after twelve weeks or more, else 2.
    static func closingWeeks(cutWeeks: Int) -> Int { cutWeeks >= 12 ? 4 : 2 }
}

// MARK: - Weekly calorie budget

/// The week counts, not the single meal: what is left until Sunday and how to even out a heavy day.
enum WeekBudget {
    struct Status: Equatable {
        /// Calories left for the rest of the week, today included.
        var left: Double
        /// How far past days went over (+) or under (−) the plan.
        var balance: Double
        /// What to take off (+) or add (−) each day until Sunday to even it out.
        var perDay: Double
    }

    /// `goal`: the plan's calories for a day (training and rest days differ). Past days logged only in part count as
    /// on plan: a forgotten dinner is not a saving. Nobody is asked to eat below `floor`.
    static func status(today: String, eaten: [String: Double], floor: Double, goal: (String) -> Double) -> Status {
        let monday = DayId.string(SetWave.mondayOf(DayId.date(today)))
        var balance = 0.0, left = 0.0, days = 0.0
        for i in 0..<7 {
            let day = DayId.shift(monday, by: i)
            let plan = goal(day), kcal = eaten[day] ?? 0
            if day < today {
                if kcal >= plan * 0.5 { balance += kcal - plan }
            } else {
                left += plan
                days += 1
            }
        }
        // today is always in the week, so there is at least one day
        let perDay = min(balance / max(days, 1), max(0, left / max(days, 1) - floor))
        return Status(left: max(0, left - balance - (eaten[today] ?? 0)), balance: balance, perDay: perDay)
    }

    /// One line for Oggi.
    static func line(_ s: Status) -> String {
        let left = "Settimana: restano \(s.left.it()) kcal"
        if s.balance > 150 {
            let less = (s.perDay / 10).rounded() * 10
            return left + (less >= 30 ? " · togline \(less.it()) al giorno da carboidrati e grassi, proteine uguali"
                : " · sei \(s.balance.it()) oltre: va bene così, non scendere sotto il minimo")
        }
        if s.balance < -300 { return left + " · puoi aggiungerne \(((-s.perDay / 10).rounded() * 10).it()) al giorno" }
        return left + " · in linea"
    }
}
