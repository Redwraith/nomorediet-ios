import Foundation
import SwiftUI

/// What a message to the AI is about. Jev decides it in a fraction of a second (no Claude tokens spent on
/// routing); without Jev, a few keywords do.
enum ChatIntent: String {
    case plan       // change the workout plan
    case food       // something eaten, for the diary
    case sets       // sets done, for the workout log
    case question   // anything else: the coach answers

    static func classify(_ text: String) async -> ChatIntent {
        if JevAI.isReady {
            let q = JevAI.Choice(
                instructions: "Cosa chiede l'utente con il messaggio in `messaggio`?",
                criteria: [
                    ("plan", "vuole cambiare la scheda di allenamento: aggiungere, togliere o sostituire esercizi, serie, ripetizioni, recuperi, giorni, o adattarla ai macchinari"),
                    ("food", "racconta cosa ha mangiato o bevuto, da registrare nel diario"),
                    ("sets", "racconta serie, chili o ripetizioni che ha appena fatto"),
                    ("question", "fa una domanda o chiacchiera"),
                ])
            if let a = try? await JevAI.ask(state: ["messaggio": text], questions: ["intent": q], timeout: 4)["intent"],
               a.confidence >= 0.55, let intent = ChatIntent(rawValue: a.choice) {
                return intent
            }
        }
        let t = FoodDatabase.normalize(text)
        let planWords = ["scheda", "sostituisci", "cambia esercizio", "togli ", "aggiungi esercizio", "metti al posto", "occupat", "giorno di", "recupero di"]
        if planWords.contains(where: t.contains) { return .plan }
        if !WorkoutTextParser.parse(text).isEmpty { return .sets }
        let foodWords = ["ho mangiato", "mangiato", "colazione", "pranzo", "cena", "spuntino", "ho bevuto"]
        if foodWords.contains(where: t.contains) { return .food }
        return .question
    }
}

/// Changes the workout plan from a request in plain words, with Claude Haiku 5.5. The answer is the whole new
/// plan; nothing is applied until the user taps "Applica".
enum PlanAI {
    struct Proposal: Equatable {
        var reply: String
        var days: [WorkoutDay]
        var changes: [String]
    }

    static let system = """
    Sei il coach di Tempra. Modifichi la scheda di allenamento dell'utente come chiede, in italiano.
    Regole:
    - Cambia SOLO quello che l'utente chiede; tutto il resto resta identico (stessi nomi, serie, ripetizioni, recuperi).
    - Rispetta i macchinari indicati come occupati o non disponibili: usa alternative con attrezzi liberi.
    - Nomi degli esercizi in italiano, come in palestra. reps come intervallo ("8-10") o numero; rir come "1-2".
    - Ogni blocco ha 1 esercizio, o 2 se in jump set. label dei blocchi: A, B, C… in ordine.
    - changes: elenco breve di cosa hai cambiato. reply: una o due frasi.
    - Jump set: mai due esercizi per lo stesso muscolo nello stesso blocco. Il blocco A segue l'onda 3-4-5 serie; gli
      altri fanno 2 o 3 serie da 12-15. Non più di 7 serie dirette per muscolo a seduta, contando 5 serie per il blocco A.
    - Tra alternative uguali preferisci quella che carica il muscolo in allungamento, ai cavi o alle macchine.
    - Se quello che chiede l'utente va contro queste due regole, fallo lo stesso e dillo in reply.
    - Se la richiesta non riguarda la scheda o è impossibile, restituisci la scheda invariata e spiegalo in reply.
    """

    static var schema: [String: Any] {
        let exercise: [String: Any] = [
            "type": "object", "additionalProperties": false,
            "required": ["name", "sets", "reps", "rir", "cue"],
            "properties": [
                "name": ["type": "string"], "sets": ["type": "integer"], "reps": ["type": "string"],
                "rir": ["type": "string"], "cue": ["type": "string"],
            ],
        ]
        let block: [String: Any] = [
            "type": "object", "additionalProperties": false, "required": ["label", "rest_seconds", "exercises"],
            "properties": ["label": ["type": "string"], "rest_seconds": ["type": "integer"], "exercises": ["type": "array", "items": exercise]],
        ]
        let day: [String: Any] = [
            "type": "object", "additionalProperties": false, "required": ["name", "focus", "blocks"],
            "properties": ["name": ["type": "string"], "focus": ["type": "string"], "blocks": ["type": "array", "items": block]],
        ]
        return [
            "type": "object", "additionalProperties": false, "required": ["reply", "changes", "days"],
            "properties": [
                "reply": ["type": "string"],
                "changes": ["type": "array", "items": ["type": "string"]],
                "days": ["type": "array", "items": day],
            ],
        ]
    }

    /// The plan as compact JSON for the model.
    static func encode(_ days: [WorkoutDay]) -> String {
        let plain: [[String: Any]] = days.map { d in
            ["name": d.name, "focus": d.focus, "blocks": d.blocks.map { b in
                ["label": b.label, "rest_seconds": b.restSeconds, "exercises": b.exercises.map { e in
                    ["name": e.name, "sets": e.sets, "reps": e.reps, "rir": e.rir, "cue": e.cue] as [String: Any]
                }] as [String: Any]
            }]
        }
        let data = (try? JSONSerialization.data(withJSONObject: plain, options: [.sortedKeys])) ?? Data()
        return String(data: data, encoding: .utf8) ?? "[]"
    }

    /// Rebuilds days from the model's answer, keeping what the app knows about exercises that did not change.
    static func decode(_ raw: [[String: Any]], old: [WorkoutDay]) -> [WorkoutDay] {
        let known = Dictionary(old.flatMap { $0.blocks.flatMap(\.exercises) }.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        return raw.compactMap { d in
            guard let name = d["name"] as? String else { return nil }
            let blocks: [ExerciseBlock] = (d["blocks"] as? [[String: Any]] ?? []).compactMap { b in
                let exercises: [Exercise] = (b["exercises"] as? [[String: Any]] ?? []).compactMap { e in
                    guard let n = e["name"] as? String, !n.isEmpty else { return nil }
                    var ex = known[n.lowercased()] ?? Exercise(name: n, pattern: PlanParser.pattern(for: n), sets: 3, reps: "8-12", rir: "1-2", cue: "", stretch: "")
                    ex.sets = max(1, min(10, (e["sets"] as? NSNumber)?.intValue ?? ex.sets))
                    ex.reps = e["reps"] as? String ?? ex.reps
                    ex.rir = e["rir"] as? String ?? ex.rir
                    if let cue = e["cue"] as? String, !cue.isEmpty { ex.cue = cue }
                    return ex
                }
                guard !exercises.isEmpty else { return nil }
                return ExerciseBlock(label: b["label"] as? String ?? "?", restSeconds: (b["rest_seconds"] as? NSNumber)?.intValue ?? 90, exercises: exercises)
            }
            guard !blocks.isEmpty else { return nil }
            return WorkoutDay(name: name, focus: d["focus"] as? String ?? "", blocks: blocks)
        }
    }

    @MainActor static func propose(_ request: String) async throws -> Proposal {
        PlanStore.shared.migrateToSinglePlan()
        let old = PlanStore.shared.customDays.isEmpty ? WorkoutPlan.days : PlanStore.shared.customDays
        let busy = Equipment.busyNow.map(\.title).sorted()
        let context = "SCHEDA ATTUALE (JSON):\n" + encode(old)
            + "\nMACCHINARI OCCUPATI O NON DISPONIBILI ORA: " + (busy.isEmpty ? "nessuno" : busy.joined(separator: ", "))
        let parsed = try await Haiku.json(system: [system, context], user: request, schema: schema, maxTokens: 12000, label: "Scheda")
        let days = decode(parsed["days"] as? [[String: Any]] ?? [], old: old)
        return Proposal(reply: parsed["reply"] as? String ?? "",
                        days: days.isEmpty ? old : days,
                        changes: parsed["changes"] as? [String] ?? [])
    }

    static func apply(_ proposal: Proposal) {
        guard !proposal.days.isEmpty else { return }
        PlanStore.shared.customDays = proposal.days
        PlanStore.shared.source = .custom
    }
}

/// One structured request to Claude Haiku 5.5, with the app's budget guard. Stable text first, so it is cached.
enum Haiku {
    @MainActor static func json(system: [String], user: String, schema: [String: Any], maxTokens: Int, label: String) async throws -> [String: Any] {
        guard let key = Keychain.read() else { throw FoodAI.Failure.noKey }
        let body: [String: Any] = [
            "model": FoodAI.model,
            "max_tokens": maxTokens,
            "cache_control": ["type": "ephemeral"],
            "system": system.map { ["type": "text", "text": $0] },
            "output_config": ["effort": "low", "format": ["type": "json_schema", "schema": schema]],
            "messages": [["role": "user", "content": user]],
        ]
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let guardian = AIGuard.shared
        try guardian.begin()
        defer { guardian.end() }
        var outcome = "errore"
        var tokensIn = 0, tokensOut = 0
        defer { guardian.record(inputTokens: tokensIn, outputTokens: tokensOut, outcome: label + " · " + outcome) }
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await URLSession.shared.data(for: request) } catch {
            outcome = "rete"; throw FoodAI.Failure.network(error.localizedDescription)
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let usage = json["usage"] as? [String: Any] {
            tokensIn = (usage["input_tokens"] as? Int ?? 0) + (usage["cache_read_input_tokens"] as? Int ?? 0) + (usage["cache_creation_input_tokens"] as? Int ?? 0)
            tokensOut = usage["output_tokens"] as? Int ?? 0
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            outcome = "HTTP \(status)"
            if status == 401 || status == 403 { throw FoodAI.Failure.badKey }
            if let credit = FoodAI.creditProblem((json["error"] as? [String: Any])?["message"] as? String ?? "") { throw credit }
            throw FoodAI.Failure.server((json["error"] as? [String: Any])?["message"] as? String ?? "HTTP \(status)")
        }
        if json["stop_reason"] as? String == "refusal" { outcome = "rifiuto"; throw FoodAI.Failure.refused }
        if json["stop_reason"] as? String == "max_tokens" { outcome = "troncata"; throw FoodAI.Failure.server("risposta troppo lunga, riprova.") }
        let output = (json["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        guard let parsed = (try? JSONSerialization.jsonObject(with: Data(output.utf8))) as? [String: Any] else {
            outcome = "non leggibile"; throw FoodAI.Failure.server("risposta non leggibile, riprova.")
        }
        outcome = "ok"
        return parsed
    }
}

/// "Chiedi al coach di cambiare la scheda": in the Allenamento tab, written or spoken.
struct PlanChatCard: View {
    @State private var text = ""
    @State private var listening = false
    @State private var working = false
    @State private var message: String?
    @State private var proposal: PlanAI.Proposal?
    @State private var previous: [WorkoutDay]?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Cambia la scheda con l'AI", systemImage: "sparkles").font(.cardTitle)
            TextField("Es. togli lo stacco, metti leg press 4x10; la panca è occupata", text: $text, axis: .vertical)
                .lineLimit(2...5)
                .focused($focused)
                .padding(10)
                .background(Theme.background, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .accessibilityIdentifier("plan-chat-text")
            HStack(spacing: 10) {
                Button { if listening { stop() } else { start() } } label: {
                    Label(listening ? "Ti ascolto: tocca per finire" : "Parla", systemImage: listening ? "waveform" : "mic.fill")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .glassButton()
                .tint(listening ? .red : Theme.accent)
                Button { Task { await ask() } } label: {
                    if working { ProgressView().frame(width: 44, height: 44) } else {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 40))
                    }
                }
                .disabled(working || text.trimmingCharacters(in: .whitespacesAndNewlines).count < 3)
                .accessibilityLabel("Chiedi la modifica")
                .accessibilityIdentifier("plan-chat-send")
            }
            if let proposal {
                PlanProposalView(proposal: proposal) {
                    previous = PlanStore.shared.customDays
                    PlanAI.apply(proposal)
                    self.proposal = nil
                    message = "Scheda aggiornata ✓"
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                } discard: { self.proposal = nil; message = nil }
            }
            if let message {
                Text(message).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                CreditLink(message: message)
            }
            if let previous, proposal == nil {
                Button("Torna alla scheda di prima", role: .destructive) {
                    PlanStore.shared.customDays = previous
                    self.previous = nil
                    message = "Scheda ripristinata."
                }.font(.footnote)
            }
        }
        .padding(14)
        .glassCard(18)
    }

    private func start() {
        listening = true; focused = false
        SpeechListener.shared.start { error in if let error { message = error; listening = false } }
    }

    private func stop() {
        guard listening else { return }
        listening = false
        SpeechListener.shared.stop { said in
            guard !said.isEmpty else { message = "Non ho sentito nulla, riprova."; return }
            text = text.isEmpty ? said : text + ", " + said
            Task { await ask() }
        }
    }

    private func ask() async {
        let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard said.count >= 3, !working else { return }
        focused = false; working = true; message = nil
        defer { working = false }
        do {
            proposal = try await PlanAI.propose(said)
            text = ""
        } catch {
            message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

/// The proposed change, with Applica / Annulla.
struct PlanProposalView: View {
    var proposal: PlanAI.Proposal
    var apply: () -> Void
    var discard: () -> Void

    /// What the change breaks of the method, leaving out what was already so.
    private var warnings: [String] {
        let before = Set(PlanCheck.issues(PlanStore.shared.customDays))
        return PlanCheck.issues(proposal.days).filter { !before.contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !proposal.reply.isEmpty { Text(proposal.reply).font(.subheadline) }
            ForEach(proposal.changes, id: \.self) { Text("• " + $0).font(.footnote) }
            ForEach(warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange) }
            HStack {
                Button("Annulla", role: .cancel, action: discard).glassButton()
                Spacer()
                Button(action: apply) { Label("Applica", systemImage: "checkmark") }
                    .glassProminentButton()
                    .disabled(proposal.changes.isEmpty)
                    .accessibilityIdentifier("plan-apply")
            }
        }
        .padding(10)
        .background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}
