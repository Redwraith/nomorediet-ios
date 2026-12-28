import SwiftData
import SwiftUI

// The coach's proposals. Once per three-week cycle the app looks back at food, weight, sets and check-ins with the
// rules of CoachRules.swift and proposes what to change. Nothing changes until the user accepts, and every accepted
// change can be undone. No AI and no tokens: it works offline and without credit.

// MARK: - Model

enum CoachAction: Codable, Equatable {
    case sets([SetChange])
    /// Another exercise kept in the plan in place of `original` (nil = back to the plan's one).
    case keepSwap(original: String, name: String?)
    /// Daily calories fixed by hand (nil = back to the calculation).
    case kcal(Double?)
    case steps(Double?)
    case pause(until: String?, thenBulk: Bool)
    case goal(String)
    case plan([WorkoutDay])
}

struct CoachProposal: Codable, Identifiable, Equatable {
    struct Option: Codable, Equatable {
        var label: String
        var actions: [CoachAction]
    }
    enum State: Codable, Equatable { case open, rejected, accepted(String) }

    var id: String
    var icon: String
    var title: String
    var why: String
    var options: [Option]
    var state = State.open
    /// How to go back, filled in when accepted.
    var undo: [CoachAction] = []
}

// MARK: - Check-ins

enum CheckIns {
    private static let key = "coach.checkins.v1"
    static var all: [CheckIn] {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([CheckIn].self, from: $0) } ?? []
    }
    static var today: CheckIn? { all.first { $0.day == DayId.today } }
    static func save(_ c: CheckIn) {
        let kept = Array((all.filter { $0.day != c.day } + [c]).sorted { $0.day < $1.day }.suffix(200))
        UserDefaults.standard.set(try? JSONEncoder().encode(kept), forKey: key)
    }
}

// MARK: - Store

@MainActor
final class ReviewStore: ObservableObject {
    static let shared = ReviewStore()

    private struct Saved: Codable {
        /// Monday of the cycle in which the last review was made.
        var cycle = ""
        var notes: [String] = []
        var proposals: [CoachProposal] = []
        var seen = true
    }

    @Published private var saved: Saved {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: Self.key) }
    }
    private static let key = "coach.review.v1"
    private static let cutKey = "coach.cut.start"
    private static let planKey = "coach.plan.2026-12"
    private static let planId = "scheda"

    private init() {
        saved = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }

    var notes: [String] { saved.notes }
    var proposals: [CoachProposal] { saved.proposals }
    var openCount: Int { saved.proposals.filter { $0.state == .open }.count }
    /// Something new to read in Oggi.
    var hasNews: Bool { openCount > 0 || !saved.seen }
    func markSeen() { if !saved.seen { saved.seen = true } }

    /// One line for the coach's chat, so the AI explains these numbers instead of making up others.
    var forChat: String? {
        let accepted = saved.proposals.compactMap { p -> String? in
            if case .accepted(let label) = p.state { return "\(p.title): \(label)" }
            return nil
        }
        let parts = saved.notes + accepted
        return parts.isEmpty ? nil : "Ultima revisione del ciclo: " + parts.joined(separator: " ")
    }

    // MARK: When to look

    func refresh(context: ModelContext) {
        PlanStore.shared.migrateToSinglePlan()
        proposePlanOnce()
        trackCut()
        proposeBulkAfterBreak()
        let start = SetWave.cycleStart()
        let cycle = DayId.string(start)
        guard saved.cycle != cycle else { return }
        review(context: context, cycle: cycle)
    }

    /// The revised plan is offered once, next to the one in use: accepting replaces it, undoing brings it back.
    private func proposePlanOnce() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.planKey), ProfileStore.shared.profile.sex == .uomo else { return }
        defaults.set(true, forKey: Self.planKey)
        let new = WorkoutPlan.nomoredietDays
        guard PlanStore.shared.customDays != new else { return }
        saved.proposals.insert(CoachProposal(
            id: Self.planId, icon: "dumbbell.fill", title: "Scheda rivista",
            why: "Quasi gli stessi esercizi, distribuiti meglio: circa 12 serie a settimana per i gruppi principali, mai più di 7 per muscolo a seduta, "
                + "spalle in due sedute, recuperi più lunghi e jump set che non usano lo stesso muscolo. Entrano croci dal basso e alzate posteriori, "
                + "esce la lat singola. Carichi e storico restano.",
            options: [.init(label: "Usa questa scheda", actions: [.plan(new)])]), at: 0)
        saved.seen = false
    }

    /// First day of the current cut, to know when a break is due.
    private func trackCut() {
        let defaults = UserDefaults.standard
        if ProfileStore.shared.profile.goal == .dimagrire {
            if defaults.string(forKey: Self.cutKey) == nil { defaults.set(DayId.today, forKey: Self.cutKey) }
        } else {
            defaults.removeObject(forKey: Self.cutKey)
        }
    }

    private static func weeks(from day: String, to end: String) -> Int {
        max(0, (Calendar.current.dateComponents([.day], from: DayId.date(day), to: DayId.date(end)).day ?? 0) / 7)
    }

    private func proposeBulkAfterBreak() {
        let p = ProfileStore.shared.profile
        guard p.pauseThenBulk == true, let until = p.pauseUntil, until < DayId.today,
              !saved.proposals.contains(where: { $0.id == "bulk-" + until }) else { return }
        let base = Nutrition.maintenance(p).rounded()
        saved.proposals.append(CoachProposal(
            id: "bulk-" + until, icon: "arrow.up.forward.circle.fill", title: "Pronto per la fase di massa",
            why: "Il mantenimento è finito. Con un surplus piccolo si cresce senza mettere troppo grasso: punta a 0,25–1 kg al mese.",
            options: [200.0, 300.0, 400.0].map { extra in
                CoachProposal.Option(label: "+\(Int(extra)) kcal",
                                     actions: [.goal(Profile.Goal.massa.rawValue), .kcal(base + extra), .pause(until: nil, thenBulk: false)])
            }))
        saved.seen = false
    }

    // MARK: Review of the last three weeks

    private func review(context: ModelContext, cycle: String) {
        let from = DayId.shift(cycle, by: -21), today = DayId.today
        let logs = (try? context.fetch(FetchDescriptor<SetLog>(predicate: #Predicate { $0.day >= from && $0.day < cycle }, sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        let foods = (try? context.fetch(FetchDescriptor<FoodEntry>(predicate: #Predicate { $0.day >= from && $0.day < cycle }))) ?? []
        let weights = (try? context.fetch(FetchDescriptor<WeightEntry>(predicate: #Predicate { $0.day >= from && $0.day < cycle }))) ?? []
        guard !logs.isEmpty || !foods.isEmpty || !weights.isEmpty else { return }

        let profile = ProfileStore.shared.profile
        let points = logs.filter { Progression.phase(on: DayId.date($0.day)) != .deload }
            .map { SetPoint(day: $0.day, exercise: $0.exercise, kg: $0.kg, reps: $0.reps) }
        let byExercise = Dictionary(grouping: points, by: \.exercise)

        // how each exercise of the plan moved
        var moves: [(original: Exercise, name: String, group: VolumeGroup, change: Double)] = []
        for exercise in PlanStore.shared.days.flatMap({ $0.blocks.flatMap(\.exercises) }) {
            let now = ExerciseSwaps.resolved(exercise)
            guard !moves.contains(where: { $0.name == now.name }), let group = VolumeGroup.main(now),
                  let change = CycleReview.strengthChange(byExercise[now.name] ?? []) else { continue }
            moves.append((original: exercise, name: now.name, group: group, change: change))
        }
        let down = CycleReview.strengthDown(moves.filter { PlanParser.isCompound($0.name) }.map(\.change))
        let checkIns = CheckIns.all
        let tired = CycleReview.fatigue(checkIns, today: today, strengthDown: down)
        let painful = Set(CycleReview.painful(checkIns, today: today))

        var notes: [String] = []
        var proposals: [CoachProposal] = []
        var kcalByDay: [String: Double] = [:]
        for food in foods { kcalByDay[food.day, default: 0] += food.nutrients.kcal }
        food(profile, from: from, weights: weights.map { (day: $0.day, kg: $0.kg) }, kcalByDay: kcalByDay, strengthDown: down,
             cycle: cycle, notes: &notes, proposals: &proposals)
        if saved.proposals.contains(where: { $0.id == Self.planId && $0.state == .open }) {
            // sets are worked out on the plan in use: first the user chooses which one that is
            notes.append("Scegli prima la scheda qui sotto: serie ed esercizi li rivedo alla fine del prossimo ciclo.")
        } else {
            training(moves, tired: tired, painful: painful, profile: profile, cycle: cycle, notes: &notes, proposals: &proposals)
        }

        // the plan and the bulk proposals still open stay; those of the last cycle leave
        let kept = saved.proposals.filter { $0.state == .open && ($0.id == Self.planId || $0.id.hasPrefix("bulk-")) }
        saved = Saved(cycle: cycle, notes: notes, proposals: kept + proposals, seen: false)
        DebugLog.shared.add("info", "coach", "Revisione dal \(from): \(proposals.count) proposte, \(moves.count) esercizi valutati")
    }

    private func food(_ p: Profile, from: String, weights: [(day: String, kg: Double)], kcalByDay: [String: Double], strengthDown: Bool,
                      cycle: String, notes: inout [String], proposals: inout [CoachProposal]) {
        // a break in course: calories are already decided
        if let until = p.pauseUntil, until >= DayId.today {
            notes.append("Sei a mantenimento fino al \(Self.short(until)): le calorie restano queste.")
            return
        }
        let target = Nutrition.dailyTarget(p).rounded()
        let result = PhaseReview.review(.init(goal: p.goal, start: from, weights: weights, kcalByDay: kcalByDay, target: target, strengthDown: strengthDown))
        let pace = result.rate.map { ($0 > 0 ? "+" : "") + $0.it(2) + "% a settimana" } ?? ""
        func add(_ id: String, _ icon: String, _ title: String, _ why: String, _ options: [CoachProposal.Option]) {
            proposals.append(CoachProposal(id: id + "-" + cycle, icon: icon, title: title, why: why, options: options))
        }
        func kcal(_ delta: Double) -> CoachProposal.Option {
            let sign = delta > 0 ? "+" : "−"
            return CoachProposal.Option(label: "\(sign)\(Int(abs(delta))) kcal (\(Int(target + delta)) al giorno)", actions: [.kcal(target + delta)])
        }
        switch result.verdict {
        case .record:
            notes.append("Per giudicare le calorie mi servono almeno 3 pesate a settimana e il diario quasi tutti i giorni (ora \(Int((result.diary * 100).rounded()))%). Per due settimane segna tutto: le calorie restano uguali.")
        case .onTrack:
            notes.append("Peso in linea con l'obiettivo (\(pace)): si continua così.")
        case .slow:
            notes.append("Il peso scende piano (\(pace)) ma scende: si continua così.")
        case .recover:
            notes.append("La forza è calata: prima recupera. Dormi di più e tieni le calorie uguali.")
        case .tooFast:
            add("kcal", "tortoise.fill", "Stai scendendo troppo in fretta", "Peso \(pace): oltre l'1% a settimana si rischia di perdere muscolo.", [kcal(100), kcal(200)])
        case .stalled:
            let lowest = Nutrition.floor(p)
            var options: [CoachProposal.Option] = []
            for cut in [-100.0, -200.0] where target + cut >= lowest { options.append(kcal(cut)) }
            let steps = (((HealthCache.shared.avgSteps ?? p.avgSteps ?? 6000) + 2000) / 500).rounded() * 500
            options.append(.init(label: "2.000 passi in più (\(steps.it()))", actions: [.steps(steps)]))
            add("kcal", "flag.fill", "Il peso è fermo", "Peso \(pace) con il diario completo. Scegli tu come ripartire: basta una di queste.", options)
        case .gainFast:
            add("kcal", "tortoise.fill", "Stai salendo in fretta", "Circa \((result.kgPerMonth ?? 0).it(1)) kg al mese: oltre 1 kg è soprattutto grasso.", [kcal(-100)])
        case .gainSlow:
            add("kcal", "hare.fill", "Stai salendo poco", "Circa \((result.kgPerMonth ?? 0).it(1)) kg al mese: sotto 0,25 kg il surplus non basta.", [kcal(100)])
        }

        guard p.goal == .dimagrire, let cut = UserDefaults.standard.string(forKey: Self.cutKey) else { return }
        let total = Self.weeks(from: cut, to: DayId.today)
        let sinceBreak = Self.weeks(from: max(cut, p.pauseUntil ?? cut), to: DayId.today)
        let closing = PhaseReview.closingWeeks(cutWeeks: total)
        let close = CoachProposal.Option(label: "Chiudi il cut: \(closing) settimane a mantenimento",
                                         actions: [.pause(until: DayId.shift(DayId.today, by: closing * 7 - 1), thenBulk: true)])
        let lastWeek = weights.sorted { $0.day < $1.day }.suffix(7).map(\.kg)
        if lastWeek.count >= 3, lastWeek.reduce(0, +) / Double(lastWeek.count) <= p.targetKg {
            add("cut", "checkmark.seal.fill", "Peso obiettivo raggiunto", "Ora conviene stabilizzarlo a mantenimento, poi si può pensare alla massa.", [close])
        } else if sinceBreak >= 8 {
            add("cut", "pause.circle.fill", "Una pausa dal cut", "Sono \(sinceBreak) settimane in deficit: una settimana a mantenimento aiuta a recuperare e a tenere duro.",
                [.init(label: "1 settimana a mantenimento", actions: [.pause(until: DayId.shift(DayId.today, by: 6), thenBulk: false)]), close])
        }
    }

    private func training(_ moves: [(original: Exercise, name: String, group: VolumeGroup, change: Double)], tired: [String], painful: Set<VolumeGroup>,
                          profile: Profile, cycle: String, notes: inout [String], proposals: inout [CoachProposal]) {
        let days = PlanStore.shared.customDays
        let deficit = Nutrition.dailyTarget(profile) < Nutrition.maintenance(profile) * 0.95
        let inPlan = Set(days.flatMap { $0.blocks.flatMap(\.exercises) }.map { ExerciseSwaps.resolved($0).name })
        var growing: [String] = [], resting: [String] = []
        for group in VolumeGroup.allCases {
            let mine = moves.filter { $0.group == group }
            guard let verdict = CycleReview.verdict(changes: mine.map(\.change), tired: !tired.isEmpty, painful: painful.contains(group)) else { continue }
            let name = group.rawValue.prefix(1).uppercased() + group.rawValue.dropFirst()
            switch verdict {
            case .keep:
                resting.append(group.rawValue)
            case .more, .less:
                let more = verdict == .more
                let changes = PlanVolume.change(group, more: more, days: days, deficit: deficit)
                guard !changes.isEmpty else { if more { growing.append(group.rawValue) }; continue }
                let where_ = changes.map { "\($0.exercise) (\($0.day))" }.joined(separator: ", ")
                let reason: String
                if more {
                    reason = "I carichi salgono: c'è spazio per crescere. Una serie in più per \(where_)."
                } else {
                    reason = "Gli esercizi sono fermi e ci sono segnali di stanchezza: \(tired.joined(separator: ", ")). Una serie in meno per \(where_)."
                }
                proposals.append(CoachProposal(
                    id: "volume-\(group.rawValue)-\(cycle)", icon: more ? "plus.circle.fill" : "minus.circle.fill",
                    title: more ? "\(name): qualche serie in più" : "\(name): meno serie", why: reason,
                    options: [CoachProposal.Option(label: "\(changes.count) serie in \(more ? "più" : "meno") a settimana", actions: [.sets(changes)])]))
            case .swap:
                guard let stuck = mine.filter({ $0.change < 1 }).min(by: { $0.change < $1.change }) else { continue }
                let pattern = VolumeGroup.pattern(of: stuck.original)
                guard let other = ExerciseSwaps.alternatives(for: stuck.original).first(where: {
                    $0.pattern == pattern && $0.name != stuck.name && !inPlan.contains($0.name)
                }) else { continue }
                proposals.append(CoachProposal(
                    id: "cambio-\(group.rawValue)-\(cycle)", icon: "arrow.triangle.2.circlepath", title: "\(name): cambia un esercizio",
                    why: "\(stuck.name) non sale da tre settimane. Stesse serie, stimolo diverso: \(other.name).",
                    options: [.init(label: "Passa a \(other.name)", actions: [.keepSwap(original: stuck.original.name, name: other.name)])]))
            }
        }
        if !growing.isEmpty { notes.append("Carichi in salita: \(growing.joined(separator: ", ")). Le serie sono già quelle giuste.") }
        if !resting.isEmpty { notes.append("Niente serie in più per \(resting.joined(separator: ", ")) finché fa male.") }
        if moves.isEmpty { notes.append("Segna le serie di almeno due sedute per esercizio: al prossimo ciclo ti dico come adattare la scheda.") }
    }

    private static func short(_ day: String) -> String {
        DayId.date(day).formatted(.dateTime.day().month(.wide).locale(Locale(identifier: "it_IT")))
    }

    // MARK: Answers

    func accept(_ id: String, option: CoachProposal.Option) {
        guard let i = saved.proposals.firstIndex(where: { $0.id == id }), saved.proposals[i].state == .open else { return }
        var back: [CoachAction] = []
        for action in option.actions {
            back.insert(Self.inverse(action), at: 0)
            Self.apply(action)
        }
        saved.proposals[i].undo = back
        saved.proposals[i].state = .accepted(option.label)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    func reject(_ id: String) {
        guard let i = saved.proposals.firstIndex(where: { $0.id == id }), saved.proposals[i].state == .open else { return }
        saved.proposals[i].state = .rejected
    }

    /// Takes back an answer: an accepted change is undone, then the proposal can be answered again.
    func undo(_ id: String) {
        guard let i = saved.proposals.firstIndex(where: { $0.id == id }) else { return }
        if case .accepted = saved.proposals[i].state {
            for action in saved.proposals[i].undo { Self.apply(action) }
        }
        saved.proposals[i].undo = []
        saved.proposals[i].state = .open
    }

    /// The action that brings back what `action` is about to change.
    static func inverse(_ action: CoachAction) -> CoachAction {
        let p = ProfileStore.shared.profile
        switch action {
        case .sets(let changes):
            return .sets(changes.compactMap { c in
                exercise(c.exercise, on: c.day).map { SetChange(day: c.day, exercise: c.exercise, sets: $0.sets) }
            })
        case .keepSwap(let original, _): return .keepSwap(original: original, name: ExerciseSwaps.kept(for: original))
        case .kcal: return .kcal(p.manualKcal)
        case .steps: return .steps(p.stepGoal)
        case .pause: return .pause(until: p.pauseUntil, thenBulk: p.pauseThenBulk ?? false)
        case .goal: return .goal(p.goal.rawValue)
        case .plan: return .plan(PlanStore.shared.customDays)
        }
    }

    private static func exercise(_ name: String, on day: String) -> Exercise? {
        PlanStore.shared.customDays.first { $0.name == day }?.blocks.flatMap(\.exercises).first { $0.name == name }
    }

    static func apply(_ action: CoachAction) {
        let store = ProfileStore.shared
        switch action {
        case .sets(let changes):
            var days = PlanStore.shared.customDays
            for c in changes {
                for d in days.indices where days[d].name == c.day {
                    for b in days[d].blocks.indices {
                        for e in days[d].blocks[b].exercises.indices where days[d].blocks[b].exercises[e].name == c.exercise {
                            days[d].blocks[b].exercises[e].sets = c.sets
                        }
                    }
                }
            }
            PlanStore.shared.customDays = days
        case .keepSwap(let original, let name):
            let option = name.map { ExerciseSwaps.Option(name: $0, pattern: PlanParser.pattern(for: $0), cue: "") }
            ExerciseSwaps.set(option, for: original, always: true)
        case .kcal(let value): store.profile.manualKcal = value
        case .steps(let value): store.profile.stepGoal = value
        case .pause(let until, let thenBulk):
            store.profile.pauseUntil = until
            store.profile.pauseThenBulk = thenBulk
        case .goal(let raw): if let goal = Profile.Goal(rawValue: raw) { store.profile.goal = goal }
        case .plan(let days):
            guard !days.isEmpty else { return }
            PlanStore.shared.customDays = days
            PlanStore.shared.source = .custom
        }
    }
}

// MARK: - Views

/// One line in Oggi, only when there is something to read or decide. The sheet belongs to the screen, not to this
/// line: answering the last proposal hides the line but must not close the sheet.
struct ReviewBanner: View {
    @Binding var open: Bool
    @ObservedObject private var store = ReviewStore.shared

    private var title: String {
        switch store.openCount {
        case 0: return "Il tuo ciclo, in breve"
        case 1: return "Il coach ha una proposta"
        default: return "Il coach ha \(store.openCount) proposte"
        }
    }

    var body: some View {
        if store.hasNews {
            Button { open = true } label: {
                HStack(spacing: 10) {
                    Image(systemName: "checklist").foregroundStyle(Theme.accent)
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .contentShape(Rectangle())
                .glassCard(16)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("review-banner")
        }
    }
}

struct ReviewSheet: View {
    @ObservedObject private var store = ReviewStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if store.notes.isEmpty && store.proposals.isEmpty {
                        Text("Ancora niente da rivedere. Alla fine di ogni ciclo di 3 settimane guardo peso, diario, carichi e come ti senti, e ti dico cosa cambierei.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    ForEach(store.notes, id: \.self) { note in
                        Label(note, systemImage: "checkmark.circle").font(.subheadline)
                    }
                    ForEach(store.proposals) { ProposalCard(proposal: $0) }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            .background(AppBackground())
            .navigationTitle("Il tuo ciclo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fine") { dismiss() } } }
        }
        .onDisappear { store.markSeen() }
    }
}

struct ProposalCard: View {
    var proposal: CoachProposal
    @ObservedObject private var store = ReviewStore.shared

    private var newPlan: [WorkoutDay]? {
        for option in proposal.options {
            for action in option.actions { if case .plan(let days) = action { return days } }
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(proposal.title, systemImage: proposal.icon).font(.headline)
            Text(proposal.why).font(.subheadline).foregroundStyle(.secondary)
            if let newPlan { PlanPreview(days: newPlan) }
            switch proposal.state {
            case .open:
                ForEach(proposal.options, id: \.label) { option in
                    Button { store.accept(proposal.id, option: option) } label: { Text(option.label).frame(maxWidth: .infinity) }
                        .glassProminentButton()
                        .accessibilityIdentifier("proposal-accept")
                }
                Button("No, lascia così") { store.reject(proposal.id) }
                    .font(.subheadline).frame(maxWidth: .infinity)
                    .accessibilityIdentifier("proposal-reject")
            case .accepted(let label):
                answer("Fatto: \(label)", icon: "checkmark.circle.fill", button: "Annulla")
            case .rejected:
                answer("Lasciato com'era", icon: "minus.circle", button: "Ripensaci")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassCard(18)
    }

    private func answer(_ text: String, icon: String, button: String) -> some View {
        HStack {
            Label(text, systemImage: icon).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
            Spacer(minLength: 8)
            Button(button) { store.undo(proposal.id) }.glassButton().controlSize(.small)
        }
    }
}

/// The proposed plan, day by day.
struct PlanPreview: View {
    var days: [WorkoutDay]

    private func line(_ block: ExerciseBlock, first: Bool) -> String {
        let names = block.exercises.map(\.name).joined(separator: " + ")
        let sets = first ? "3-4-5 serie" : "\(block.exercises.first?.sets ?? 3) × 12–15"
        return "\(block.label) · \(names) · \(sets)"
    }

    var body: some View {
        DisclosureGroup("Vedi la scheda") {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(days) { day in
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(day.name) · \(day.focus)").font(.subheadline.weight(.semibold))
                        ForEach(Array(day.blocks.enumerated()), id: \.element.id) { index, block in
                            Text(line(block, first: index == 0)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
        }
        .font(.subheadline.weight(.semibold))
    }
}

/// Energy, sleep and pains in a few taps: saved as soon as the first two are told.
struct CheckInView: View {
    @State private var energy: Int?
    @State private var sleep: Int?
    @State private var pains: Set<VolumeGroup> = []

    private let groups: [VolumeGroup] = [.petto, .dorso, .spalle, .bicipiti, .tricipiti, .quadricipiti, .femorali, .glutei]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            scale("Energia", value: $energy)
            scale("Sonno", value: $sleep)
            Text("Qualcosa fa male? Tocca dove").font(.subheadline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], spacing: 8) {
                ForEach(groups, id: \.self) { group in
                    let on = pains.contains(group)
                    Button {
                        if on { pains.remove(group) } else { pains.insert(group) }
                        save()
                    } label: {
                        Text(group.rawValue.capitalized).font(.caption).frame(maxWidth: .infinity).padding(.vertical, 8)
                            .background(on ? Color.orange.opacity(0.35) : Color.secondary.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .onAppear {
            guard let saved = CheckIns.today else { return }
            energy = saved.energy
            sleep = saved.sleep
            pains = Set(saved.pains)
        }
    }

    private func scale(_ title: String, value: Binding<Int?>) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.subheadline).frame(width: 64, alignment: .leading)
            ForEach(1...5, id: \.self) { n in
                let on = value.wrappedValue == n
                Button { value.wrappedValue = n; save() } label: {
                    Text("\(n)").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 40)
                        .foregroundStyle(on ? Color.white : Color.primary)
                        .background(on ? AnyShapeStyle(Theme.action) : AnyShapeStyle(Theme.background), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(title) \(n) su 5")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }

    private func save() {
        guard let energy, let sleep else { return }
        CheckIns.save(CheckIn(day: DayId.today, energy: energy, sleep: sleep, pains: VolumeGroup.allCases.filter(pains.contains)))
    }
}
