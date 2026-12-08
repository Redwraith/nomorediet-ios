import SwiftData
import SwiftUI

/// Once a day the AI reads the last 14 days (weight trend, calories eaten, sets done) and proposes how to adapt:
/// a calorie target change and/or a change to the workout plan. Nothing changes until the user taps "Applica".
/// One Haiku request a day (~2-3K tokens in, ~300 out: well under 1 cent).
@MainActor
final class AdaptStore: ObservableObject {
    static let shared = AdaptStore()

    struct Advice: Codable, Equatable {
        var day: String
        var summary: String
        var kcalTarget: Double?
        var planRequest: String?
        var resolved = false
    }

    @Published private(set) var advice: Advice?
    @Published private(set) var working = false
    private static let key = "adapt.advice.v1"

    private init() {
        advice = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Advice.self, from: $0) }
    }

    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(advice), forKey: Self.key) }

    static let system = """
    Sei il coach di Tempra. Ogni giorno leggi gli ultimi 14 giorni dell'utente e decidi se adattare il piano.
    - Guarda la tendenza del peso (non le singole pesate), le calorie medie mangiate rispetto all'obiettivo e il volume di allenamento.
    - Proponi un nuovo obiettivo calorico (kcal_target) solo se i dati lo giustificano: cambi di al massimo 150 kcal; altrimenti null.
    - Proponi una modifica alla scheda (plan_request, scritta come richiesta in italiano, es. "aggiungi una serie alla panca") solo
      se un esercizio è fermo da settimane o il volume è chiaramente troppo alto o basso; altrimenti null.
    - summary: 2-3 frasi in italiano, concrete, con i numeri. Se mancano dati, dillo e non proporre cambi.
    """

    static let schema: [String: Any] = [
        "type": "object", "additionalProperties": false, "required": ["summary", "kcal_target", "plan_request"],
        "properties": [
            "summary": ["type": "string"],
            "kcal_target": ["anyOf": [["type": "number"], ["type": "null"]]],
            "plan_request": ["anyOf": [["type": "string"], ["type": "null"]]],
        ],
    ]

    /// The data the AI reads: compact, one line per day.
    static func history(context: ModelContext) -> String {
        let since = DayId.shift(DayId.today, by: -14)
        let weights = (try? context.fetch(FetchDescriptor<WeightEntry>(predicate: #Predicate { $0.day >= since }))) ?? []
        let foods = (try? context.fetch(FetchDescriptor<FoodEntry>(predicate: #Predicate { $0.day >= since }))) ?? []
        let sets = (try? context.fetch(FetchDescriptor<SetLog>(predicate: #Predicate { $0.day >= since }))) ?? []
        var lines: [String] = []
        for offset in stride(from: -14, through: 0, by: 1) {
            let day = DayId.shift(DayId.today, by: offset)
            var parts: [String] = []
            if let w = weights.filter({ $0.day == day }).map(\.kg).last { parts.append("peso \(w.it(1)) kg") }
            let kcal = foods.filter { $0.day == day }.reduce(0) { $0 + $1.per100.kcal * $1.grams / 100 }
            if kcal > 0 { parts.append("mangiate \(Int(kcal)) kcal") }
            let done = sets.filter { $0.day == day }
            if !done.isEmpty {
                let byExercise = Dictionary(grouping: done, by: \.exercise)
                parts.append("allenamento: " + byExercise.map { name, s in
                    "\(name) \(s.count)×(\(s.map { "\($0.kg.it(1))kg×\($0.reps)" }.joined(separator: ",")))"
                }.sorted().joined(separator: "; "))
            }
            if !parts.isEmpty { lines.append(day + ": " + parts.joined(separator: " · ")) }
        }
        let p = ProfileStore.shared.profile
        return "OBIETTIVO: \(p.goal) · obiettivo calorico attuale \(Int(Nutrition.dailyTarget(p))) kcal\n"
            + (lines.isEmpty ? "Nessun dato negli ultimi 14 giorni." : lines.joined(separator: "\n"))
    }

    /// Asks once per day (when the app opens), only with a Claude key and at least 3 days of data.
    func refreshIfNeeded(context: ModelContext) async {
        guard advice?.day != DayId.today, !working, FoodAI.hasKey else { return }
        let data = Self.history(context: context)
        guard data.components(separatedBy: "\n").count >= 4 else { return }
        working = true
        defer { working = false }
        do {
            let r = try await Haiku.json(system: [Self.system], user: data, schema: Self.schema, maxTokens: 2000, label: "Adattamento")
            let kcal = (r["kcal_target"] as? NSNumber)?.doubleValue
            let current = Nutrition.dailyTarget(ProfileStore.shared.profile)
            // never more than 150 kcal at a time, whatever the model says
            let safe = kcal.map { min(max($0, current - 150), current + 150).rounded() }
            advice = Advice(day: DayId.today, summary: r["summary"] as? String ?? "",
                            kcalTarget: safe.flatMap { abs($0 - current) >= 25 ? $0 : nil },
                            planRequest: (r["plan_request"] as? String).flatMap { $0.isEmpty ? nil : $0 })
            save()
        } catch {
            DebugLog.shared.add("warn", "ai", "Adattamento: \(error.localizedDescription)")
        }
    }

    func resolve(apply: Bool) async -> String? {
        guard var a = advice, !a.resolved else { return nil }
        a.resolved = true
        advice = a
        save()
        guard apply else { return nil }
        if let kcal = a.kcalTarget { ProfileStore.shared.profile.manualKcal = kcal }
        if let request = a.planRequest, let p = try? await PlanAI.propose(request), !p.changes.isEmpty {
            PlanAI.apply(p)
            return "Applicato: " + p.changes.joined(separator: "; ")
        }
        return "Applicato ✓"
    }
}

/// The daily advice, in Oggi.
struct AdaptCard: View {
    @Environment(\.modelContext) private var context
    @ObservedObject private var store = AdaptStore.shared
    @State private var message: String?

    var body: some View {
        Group {
            if let a = store.advice, a.day == DayId.today, !a.summary.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Il coach ha letto i tuoi ultimi 14 giorni", systemImage: "brain.head.profile").font(.headline)
                    Text(a.summary).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    if let kcal = a.kcalTarget { Label("Nuovo obiettivo: \(Int(kcal)) kcal al giorno", systemImage: "flame.fill").font(.footnote) }
                    if let plan = a.planRequest { Label("Scheda: " + plan, systemImage: "dumbbell.fill").font(.footnote) }
                    if !a.resolved && (a.kcalTarget != nil || a.planRequest != nil) {
                        HStack {
                            Button("Non ora") { Task { _ = await store.resolve(apply: false) } }.glassButton()
                            Spacer()
                            Button { Task { message = await store.resolve(apply: true) } } label: { Label("Applica", systemImage: "checkmark") }
                                .glassProminentButton()
                                .accessibilityIdentifier("adapt-apply")
                        }
                    }
                    if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                }
                .padding(14)
                .glassCard(18)
            }
        }
        .task { await store.refreshIfNeeded(context: context) }
    }
}
