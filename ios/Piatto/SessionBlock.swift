import SwiftData
import SwiftUI

/// One block of the session (a single exercise, or a jump set of two) in a compact card:
/// one row per exercise with today's target, the sets done and the kg / reps fields, and ONE button
/// "Serie N fatta" that records the set of every exercise of the block, then starts the rest.
/// In a jump set, set N is done when both exercises have done their N-th set.
struct SessionBlockCard: View {
    var block: ExerciseBlock
    var phase: Progression.Phase
    var swapped: () -> Void
    @Environment(\.modelContext) private var context
    @Query private var allLogs: [SetLog]
    @StateObject private var timer = RestTimer.shared
    @AppStorage("rest.extra") private var restExtra = 0
    @State private var kg: [String] = []
    @State private var reps: [String] = []
    @State private var swapping: Exercise?
    @State private var showCue: String?
    @State private var editing: SetLog?

    private var exercises: [(original: Exercise, today: Exercise)] {
        block.exercises.map { ($0, ExerciseSwaps.resolved(WorkoutPlan.prescribed($0, phase: phase))) }
    }

    private func logs(_ name: String) -> [SetLog] {
        allLogs.filter { $0.exercise == name }.sorted { $0.createdAt < $1.createdAt }
    }
    private func today(_ name: String) -> [SetLog] { logs(name).filter { $0.day == DayId.today } }

    /// Today's target from the sessions done so far.
    private func target(_ e: Exercise) -> AutoProgress.Target {
        AutoProgress.target(e, history: AutoProgress.sessions(logs(e.name).map { (day: $0.day, kg: $0.kg, reps: $0.reps) }))
    }

    /// The next set number of the block: the fewest sets done among its exercises, plus one.
    private var nextSet: Int { (exercises.map { today($0.today.name).count }.min() ?? 0) + 1 }
    private var totalSets: Int { exercises.map(\.today.sets).max() ?? 3 }
    private var ready: Bool { exercises.indices.allSatisfy { i in i < reps.count && Int(reps[i]) != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(block.exercises.count > 1 ? "Jump set \(block.label)" : "Esercizio \(block.label)").font(.title3.bold())
                Text("serie \(min(nextSet, totalSets)) di \(totalSets)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button {
                    timer.start(seconds: block.restSeconds, next: exercises.first?.today.name ?? "")
                } label: {
                    Label("\(block.restSeconds) s", systemImage: "timer").font(.subheadline.weight(.semibold)).fixedSize()
                }
                .buttonStyle(.plain).foregroundStyle(Theme.accent)
                .accessibilityIdentifier("rest-start-\(block.label)")
            }
            ForEach(Array(exercises.enumerated()), id: \.offset) { i, pair in
                row(i, pair.original, pair.today)
                if i < exercises.count - 1 { Divider() }
            }
            if nextSet <= totalSets + 1 {
                Button { logSet() } label: {
                    Label(block.exercises.count > 1 ? "Serie \(nextSet) fatta: \(block.label)1 + \(block.label)2" : "Serie \(nextSet) fatta",
                          systemImage: "checkmark")
                        .frame(maxWidth: .infinity)
                }
                .glassProminentButton()
                .disabled(!ready)
                .accessibilityIdentifier("set-done-\(block.label)")
            }
        }
        .padding(14)
        .glassCard(18)
        .onAppear(perform: prefill)
        .sheet(item: $editing) { SetEditSheet(set: $0).presentationDetents([.medium]) }
        .sheet(item: $swapping) { e in
            let original = exercises.first { $0.today.name == e.name }?.original ?? e
            SwapSheet(original: original, current: e) { option, always in
                ExerciseSwaps.set(option, for: original.name, always: always)
                swapping = nil
                swapped()
            }
            .presentationDetents([.medium, .large])
        }
    }

    @ViewBuilder private func row(_ i: Int, _ original: Exercise, _ e: Exercise) -> some View {
        let done = today(e.name)
        let t = target(e)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Button { swapping = e } label: {
                    Text("\(block.label)\(i + 1) · \(e.name)").font(.headline).multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Tocca per cambiare esercizio")
                Spacer(minLength: 6)
                Button { showCue = showCue == e.name ? nil : e.name } label: { Image(systemName: "info.circle") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel("Come si fa")
            }
            Text(t.kind == .first ? "\(e.sets) × \(e.reps) · prima volta: scegli un carico da \(e.reps) ripetizioni"
                 : "\(e.sets) × \(e.reps) · oggi \(t.kg.it(1)) kg × \(t.reps)")
                .font(.subheadline.monospacedDigit()).foregroundStyle(Theme.accent)
            if showCue == e.name {
                Text(e.cue + (e.stretch.isEmpty ? "" : "\n" + e.stretch)).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !done.isEmpty {
                // the sets done today, tap one to correct it
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(done) { set in
                            Button { editing = set } label: {
                                Text("\(set.kg.it(1))×\(set.reps)").font(.caption.monospacedDigit())
                                    .padding(.horizontal, 8).padding(.vertical, 4)
                                    .background(Theme.accent.opacity(0.15), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            if i < kg.count {
                HStack(spacing: 8) {
                    TextField("kg", text: $kg[i]).keyboardType(.decimalPad).textFieldStyle(.roundedBorder)
                    TextField("ripetizioni", text: $reps[i]).keyboardType(.numberPad).textFieldStyle(.roundedBorder)
                }
            }
        }
    }

    private func prefill() {
        guard kg.count != exercises.count else { return }
        kg = exercises.map { pair in
            let t = target(pair.today)
            if t.kind != .first, t.kg > 0 { return t.kg.it(1) }
            return logs(pair.today.name).last.map { $0.kg.it(1) } ?? ""
        }
        reps = exercises.map { pair in
            let t = target(pair.today)
            return t.kind == .first ? "" : "\(t.reps)"
        }
    }

    private func logSet() {
        for (i, pair) in exercises.enumerated() {
            guard i < reps.count, let r = Int(reps[i]) else { continue }
            let name = pair.today.name
            context.insert(SetLog(day: DayId.today, exercise: name, index: today(name).count + 1, reps: r, kg: kg[i].italianDouble ?? 0, rir: 2))
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        Hero.award(.workout)
        Supplements.markTrained()
        let day = DayId.today
        let infos = (try? context.fetch(FetchDescriptor<DayInfo>(predicate: #Predicate { $0.day == day }))) ?? []
        if let info = infos.first { info.kind = .training } else { context.insert(DayInfo(day: day, kind: .training)) }
        timer.start(seconds: max(15, block.restSeconds + restExtra), next: exercises.first?.today.name ?? "")
    }
}
