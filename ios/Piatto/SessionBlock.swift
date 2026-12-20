import SwiftData
import SwiftUI

/// One block of the session (a single exercise, or a jump set of two) in a compact card:
/// one row per exercise with today's target, the sets done and the kg / reps fields, and ONE button
/// "Serie N fatta" that records the set of every exercise of the block, then starts the rest.
/// In a jump set, set N is done when both exercises have done their N-th set; when one of them is ahead (sets told
/// by voice) or has fewer sets, the button records only the one that is behind.
/// A set under the rep range lowers the load written for the next one; it never goes up during the session.
struct SessionBlockCard: View {
    var block: ExerciseBlock
    var index: Int
    var dayName: String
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
    @State private var adjust = 0
    /// Today's load of each exercise: worked out once, sets done today do not change it.
    @State private var starts: [String: Start] = [:]
    /// Exercises whose load came down after the last set, with the reason to show.
    @State private var lowered: [String: String] = [:]
    @ObservedObject private var profile = ProfileStore.shared

    private var exercises: [(original: Exercise, today: Exercise)] {
        block.exercises.map { ($0, ExerciseSwaps.resolved(SessionRules.apply($0, block: index, phase: phase, adjust: adjust))) }
    }

    private func logs(_ name: String) -> [SetLog] {
        allLogs.filter { $0.exercise == name }.sorted { $0.createdAt < $1.createdAt }
    }
    private func today(_ name: String) -> [SetLog] { logs(name).filter { $0.day == DayId.today } }

    /// Today's target from the sessions done so far. Only the days with this exercise are read.
    private func target(_ e: Exercise) -> AutoProgress.Target {
        let days = Set(allLogs.filter { $0.exercise == e.name }.map(\.day))
        let all = allLogs.filter { days.contains($0.day) }.sorted { $0.createdAt < $1.createdAt }
            .map { (day: $0.day, exercise: $0.exercise, kg: $0.kg, reps: $0.reps) }
        return AutoProgress.target(e, history: WorkoutPlan.history(of: e.name, dayName: dayName, logs: all))
    }

    private func done(_ i: Int) -> Int { today(exercises[i].today.name).count }
    /// Every set planned for today is done.
    private var finished: Bool { exercises.indices.allSatisfy { done($0) >= exercises[$0].today.sets } }
    /// Exercises the button records: among those with sets left, the ones with the fewest done.
    private var round: [Int] {
        let open = exercises.indices.filter { done($0) < exercises[$0].today.sets }
        let pool = open.isEmpty ? Array(exercises.indices) : Array(open)
        let low = pool.map(done).min() ?? 0
        return pool.filter { done($0) == low }
    }
    private var nextSet: Int { (round.first.map(done) ?? 0) + 1 }
    private var totalSets: Int { exercises.map(\.today.sets).max() ?? 3 }
    private var ready: Bool { round.allSatisfy { i in i < reps.count && (Int(reps[i]) ?? 0) > 0 } }
    private var buttonTitle: String {
        let names = round.map { "\(block.label)\($0 + 1)" }.joined(separator: " + ")
        let title = finished ? "Serie extra" : "Serie \(nextSet) fatta"
        return block.exercises.count > 1 ? "\(title): \(names)" : title
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(block.exercises.count > 1 ? "Jump set \(block.label)" : "Esercizio \(block.label)").font(.title3.bold())
                Spacer(minLength: 8)
                // fewer / more sets for this block, kept for next time
                HStack(spacing: 4) {
                    Button { change(-1) } label: { Image(systemName: "minus.circle") }.disabled(totalSets <= 1)
                        .accessibilityLabel("Togli una serie")
                    Text("\(totalSets) serie").font(.subheadline.monospacedDigit())
                    Button { change(1) } label: { Image(systemName: "plus.circle") }.disabled(totalSets >= 10)
                        .accessibilityLabel("Aggiungi una serie")
                }
                .buttonStyle(.plain).foregroundStyle(Theme.accent)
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
                    Label(buttonTitle, systemImage: finished ? "plus" : "checkmark").frame(maxWidth: .infinity)
                }
                .glassProminentButton()
                .disabled(!ready)
                .accessibilityIdentifier("set-done-\(block.label)")
            }
        }
        .padding(14)
        .glassCard(18)
        .onAppear {
            adjust = SessionRules.adjustment(day: dayName, block: block.label)
            prefill()
        }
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
            Text(goal(e))
                .font(.subheadline.monospacedDigit()).foregroundStyle(Theme.accent)
            if let drop = e.dropset {
                Label("Dropset: " + drop, systemImage: "arrow.down.right").font(.caption).foregroundStyle(.orange)
            }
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
            if let why = lowered[e.name] {
                Label(why, systemImage: "arrow.down.circle").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if i < kg.count {
                HStack(spacing: 8) {
                    TextField("kg", text: $kg[i]).keyboardType(.decimalPad).textFieldStyle(.roundedBorder)
                    TextField("ripetizioni", text: $reps[i]).keyboardType(.numberPad).textFieldStyle(.roundedBorder)
                }
            }
        }
    }

    /// Today's load: the automatic progression when there is history, else an estimate of what the user can lift.
    private struct Start {
        var kg: Double
        var reps: Int
        var estimated: Bool
    }

    private func goal(_ e: Exercise) -> String {
        guard let s = starts[e.name] else { return "\(e.sets) × \(e.reps)" }
        return "\(e.sets) × \(e.reps) · \(s.kg.it(1)) kg" + (s.estimated ? " (stima, correggi dopo la 1ª)" : "")
    }

    private func suggestion(_ e: Exercise) -> Start {
        let t = target(e)
        let reps = t.kind == .first ? (e.minReps + e.maxReps) / 2 : t.reps
        if t.kind != .first, t.kg > 0 { return Start(kg: t.kg, reps: reps, estimated: false) }
        let s = Strength.suggest(e, reps: reps, logs: logs(e.name).map { (kg: $0.kg, reps: $0.reps) },
                                 bodyKg: profile.profile.weightKg, female: profile.profile.sex == .donna)
        return Start(kg: s.kg, reps: reps, estimated: s.estimated)
    }

    private func change(_ delta: Int) {
        adjust += delta
        SessionRules.setAdjustment(adjust, day: dayName, block: block.label)
        swapped()
    }

    private func prefill() {
        guard kg.count != exercises.count else { return }
        var loads: [String] = [], goals: [String] = []
        for pair in exercises {
            let start = suggestion(pair.today)
            starts[pair.today.name] = start
            if let last = today(pair.today.name).last {
                // back to a session already started: go on from the last set, not from the first one
                let next = AutoProgress.nextLoad(pair.today, kg: last.kg, reps: last.reps)
                loads.append(next.it(1))
                goals.append("\(next < last.kg ? pair.today.minReps : start.reps)")
            } else {
                loads.append(start.kg.it(1))
                goals.append("\(start.reps)")
            }
        }
        kg = loads
        reps = goals
    }

    private func logSet() {
        for i in round {
            guard i < reps.count, let r = Int(reps[i]), r > 0 else { continue }
            let e = exercises[i].today, used = kg[i].italianDouble ?? 0, before = done(i)
            context.insert(SetLog(day: DayId.today, exercise: e.name, index: before + 1, reps: r, kg: used, rir: 2))
            let next = AutoProgress.nextLoad(e, kg: used, reps: r)
            if next < used {
                kg[i] = next.it(1)
                reps[i] = "\(e.minReps)"
                lowered[e.name] = before + 1 < e.sets ? "Sotto le \(e.minReps) ripetizioni: la prossima con \(next.it(1)) kg" : nil
            } else {
                lowered[e.name] = nil
            }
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
