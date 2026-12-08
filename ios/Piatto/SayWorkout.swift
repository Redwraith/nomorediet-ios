import SwiftData
import SwiftUI

/// "Cosa hai fatto?": write or dictate the exercises, sets and kilos done, check what was understood, save.
/// Reuses the coach's reader: the offline parser first ("panca 60 kg 4x8"), the AI only for free sentences,
/// and a set is kept only if the user's own words contain its numbers and exercise (CoachChat.validated).
struct SayWorkoutCard: View {
    @Environment(\.modelContext) private var context
    @State private var text = ""
    @State private var listening = false
    @State private var working = false
    @State private var message: String?
    @State private var pending: [ToldSets] = []
    @State private var lastSaved: [SetLog] = []
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Cosa hai fatto?").font(.headline)
            TextField("Es. panca piana 60 kg 4 serie da 8, lat machine 45 kg 3x12", text: $text, axis: .vertical)
                .lineLimit(2...6)
                .focused($focused)
                .padding(10)
                .background(Theme.background, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityIdentifier("say-workout-text")
            HStack(spacing: 10) {
                Button {} label: {
                    Label(listening ? "Ti ascolto…" : "Tieni premuto e parla", systemImage: listening ? "waveform" : "mic.fill")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .glassButton()
                .tint(listening ? .red : Theme.accent)
                .simultaneousGesture(DragGesture(minimumDistance: 0)
                    .onChanged { _ in if !listening { startListening() } }
                    .onEnded { _ in stopListening() })
                .accessibilityIdentifier("say-workout-mic")
                Button { Task { await analyze() } } label: {
                    if working { ProgressView().frame(width: 44, height: 44) } else {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 40))
                    }
                }
                .disabled(working || text.trimmingCharacters(in: .whitespacesAndNewlines).count < 3)
                .accessibilityLabel("Leggi le serie")
                .accessibilityIdentifier("say-workout-send")
            }
            if !pending.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Ho capito:").font(.subheadline.weight(.semibold))
                    ForEach(Array(pending.enumerated()), id: \.offset) { _, item in
                        Text("• \(ExerciseSwaps.match(item.exercise) ?? item.exercise.capitalized): "
                             + (item.repsList.map { "\($0.count) serie da " + $0.map(String.init).joined(separator: ", ") } ?? "\(item.sets) × \(item.reps)")
                             + (item.kg > 0 ? " con \(item.kg.it(1)) kg" : " a corpo libero"))
                            .font(.subheadline)
                    }
                    HStack {
                        Button("Annulla", role: .cancel) { pending = []; message = nil; text = "" }.glassButton()
                        Spacer()
                        Button { save() } label: { Label("Salva", systemImage: "checkmark") }
                            .glassProminentButton()
                            .accessibilityIdentifier("say-workout-save")
                    }
                }
            }
            if let message {
                Text(message).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !lastSaved.isEmpty {
                Button("Annulla l'ultimo salvataggio", role: .destructive) { undo() }.font(.footnote)
            }
        }
        .padding(14)
        .glassCard(18)
    }

    private func startListening() {
        listening = true
        focused = false
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        SpeechListener.shared.start { error in
            if let error { message = error; listening = false }
        }
    }

    private func stopListening() {
        guard listening else { return }
        listening = false
        SpeechListener.shared.stop { said in
            guard !said.isEmpty else { message = "Non ho sentito nulla, riprova."; return }
            text = text.isEmpty ? said : text + ", " + said
            Task { await analyze() }
        }
    }

    private func analyze() async {
        let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard said.count >= 3, !working else { return }
        focused = false
        working = true
        message = nil
        defer { working = false }
        var told = WorkoutTextParser.parse(said)
        if told.isEmpty {
            // a free sentence ("ho fatto quattro serie di panca con sessanta chili"): ask the coach's AI
            if let answer = try? await CoachAI.reply(to: said, history: [], situation: "") {
                told = CoachChat.validated(answer.1, against: said)
            }
        }
        guard !told.isEmpty else {
            message = "Non ho capito: scrivi esercizio, chili, serie e ripetizioni, per esempio \"squat 80 kg 4x6\"."
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            return
        }
        pending = told
    }

    private func save() {
        let before = Set(((try? context.fetch(FetchDescriptor<SetLog>())) ?? []).map(\.persistentModelID))
        let saved = CoachChat.record(pending, context: context)
        lastSaved = ((try? context.fetch(FetchDescriptor<SetLog>())) ?? []).filter { !before.contains($0.persistentModelID) }
        pending = []
        text = ""
        message = saved.isEmpty ? "Niente da salvare." : "Salvato ✓ " + saved.joined(separator: " · ")
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    private func undo() {
        withAnimation { for log in lastSaved { context.delete(log) } }
        lastSaved = []
        message = "Salvataggio annullato."
    }
}
