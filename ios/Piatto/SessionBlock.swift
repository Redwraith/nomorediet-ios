import SwiftData
import SwiftUI

/// Today's load of an exercise: the automatic progression when there is history, else an estimate of what the user can lift.
struct StartLoad: Equatable {
    var kg: Double
    var reps: Int
    var estimated: Bool
}

enum LoadAdvisor {
    /// `logs` in the order the sets were done. Only the days with this exercise are read.
    static func start(_ e: Exercise, dayName: String, logs: [SetLog], profile: Profile = ProfileStore.shared.profile) -> StartLoad {
        let days = Set(logs.filter { $0.exercise == e.name }.map(\.day))
        let same = logs.filter { days.contains($0.day) }.map { (day: $0.day, exercise: $0.exercise, kg: $0.kg, reps: $0.reps) }
        let t = AutoProgress.target(e, history: WorkoutPlan.history(of: e.name, dayName: dayName, logs: same))
        let reps = t.kind == .first ? (e.minReps + e.maxReps) / 2 : t.reps
        if t.kind != .first, t.kg > 0 { return StartLoad(kg: t.kg, reps: reps, estimated: false) }
        let own = logs.filter { $0.exercise == e.name }.map { (kg: $0.kg, reps: $0.reps) }
        let s = Strength.suggest(e, reps: reps, logs: own, bodyKg: profile.weightKg, female: profile.sex == .donna)
        return StartLoad(kg: s.kg, reps: reps, estimated: s.estimated)
    }
}

enum SetLogger {
    /// What follows a set, pressed or counted by itself: the day is a training day, the creatine reminder knows.
    @MainActor static func reward(context: ModelContext) {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        Hero.award(.workout)
        Supplements.markTrained()
        let day = DayId.today
        let infos = (try? context.fetch(FetchDescriptor<DayInfo>(predicate: #Predicate { $0.day == day }))) ?? []
        if let info = infos.first { info.kind = .training } else { context.insert(DayInfo(day: day, kind: .training)) }
    }
}

/// One jump set of the session: two exercises alternated, one row each with today's target, the sets done and big
/// − / + for kg and reps, and ONE button "Serie N fatta" that records the set of both, then starts the rest.
/// Set N is done when both exercises have done their N-th set; when one of them is ahead (sets told by voice) or has
/// fewer sets, the button records only the one that is behind.
/// A set under the rep range lowers the load written for the next one; it never goes up during the session.
/// Closed, it is one line: only the jump set being done takes space.
struct SessionBlockCard: View {
    var block: ExerciseBlock
    var index: Int
    var dayName: String
    var phase: Progression.Phase
    /// Today's sets, oldest first.
    var logs: [SetLog]
    var history: SetHistory
    var open: Bool
    var toggle: () -> Void
    var swapped: () -> Void
    @Environment(\.modelContext) private var context
    @ObservedObject private var timer = RestTimer.shared
    @AppStorage("rest.extra") private var restExtra = 0
    @State private var kg: [String] = []
    @State private var reps: [String] = []
    @State private var swapping: Exercise?
    @State private var showCue: String?
    @State private var editing: SetLog?
    @State private var adjust = 0
    /// Today's load of each exercise: worked out once, sets done today do not change it.
    @State private var starts: [String: StartLoad] = [:]
    /// Exercises whose load came down after the last set, with the reason to show.
    @State private var lowered: [String: String] = [:]
    @ObservedObject private var auto = AutoSets.shared
    @ObservedObject private var sensors = SensorStore.shared

    private var exercises: [(original: Exercise, today: Exercise)] {
        block.exercises.map { ($0, ExerciseSwaps.resolved(SessionRules.apply($0, block: index, phase: phase, adjust: adjust))) }
    }
    private var isPair: Bool { block.exercises.count > 1 }

    private func today(_ name: String) -> [SetLog] { logs.filter { $0.exercise == name } }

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
    private var totalSets: Int { exercises.map(\.today.sets).max() ?? 3 }

    var body: some View {
        let over = finished
        VStack(alignment: .leading, spacing: 14) {
            header(over)
            if open { details(over).transition(.opacity) }
        }
        .padding(16)
        .glassCard(18, hero: open)
        .onAppear {
            adjust = SessionRules.adjustment(day: dayName, block: block.label)
            prefill()
        }
        // the load in the field is the one written by the automatic count, and the other way round
        .onChange(of: kg) { _, values in
            for (i, value) in values.enumerated() where i < exercises.count {
                if let v = value.italianDouble { auto.typed(exercises[i].today.name, kg: v) }
            }
        }
        .onChange(of: auto.loads) { _, loads in
            for i in exercises.indices where i < kg.count {
                if let v = loads[exercises[i].today.name], kg[i].italianDouble != v { kg[i] = v.it(1) }
            }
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

    private func header(_ finished: Bool) -> some View {
        Button(action: toggle) {
            HStack(spacing: 12) {
                BlockBadge(label: block.label, size: 38, done: finished)
                VStack(alignment: .leading, spacing: 2) {
                    Text(isPair ? "Jump set \(block.label)" : "Esercizio \(block.label)").font(.cardTitle)
                    if !open {
                        ForEach(exercises, id: \.today.name) { Text($0.today.name).font(.footnote).foregroundStyle(.secondary) }
                    } else {
                        Text("\(totalSets) serie, \(block.restSeconds) s di recupero").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 6)
                if !open, !finished {
                    let count = exercises.indices.map(done).min() ?? 0
                    if count > 0 { Text("\(count)/\(totalSets)").font(.subheadline.monospacedDigit().weight(.semibold)).foregroundStyle(Theme.accent) }
                }
                Image(systemName: "chevron.down").font(.footnote.weight(.bold)).foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(open ? 180 : 0))
            }
        }
        .buttonStyle(PressStyle())
        .accessibilityIdentifier("block-\(block.label)")
        .accessibilityValue(open ? "aperto" : finished ? "finito" : "chiuso")
    }

    @ViewBuilder private func details(_ finished: Bool) -> some View {
        let turn = round, nextSet = (turn.first.map(done) ?? 0) + 1
        let ready = turn.allSatisfy { i in i < reps.count && (Int(reps[i]) ?? 0) > 0 }
        ForEach(Array(exercises.enumerated()), id: \.offset) { i, pair in
            row(i, pair.original, pair.today)
            if i < exercises.count - 1 {
                HStack(spacing: 8) {
                    Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1)
                    Label("poi subito", systemImage: "arrow.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary).fixedSize()
                    Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1)
                }
                .accessibilityHidden(true)
            }
        }
        if nextSet <= totalSets + 1 {
            Button { logSet() } label: {
                VStack(spacing: 1) {
                    Text(finished ? "Aggiungi una serie extra" : "Serie \(nextSet) fatta")
                    // one of the two is ahead: say which one this records
                    if isPair, turn.count == 1, let i = turn.first {
                        Text("solo \(exercises[i].today.name)").font(.caption).opacity(0.85).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .glassProminentButton()
            .disabled(!ready)
            .accessibilityIdentifier("set-done-\(block.label)")
        }
        // fewer / more sets for this block, kept for next time
        HStack(spacing: 14) {
            Text("Serie di questo jump set").font(.footnote).foregroundStyle(.secondary)
            Spacer()
            Button { change(-1) } label: { Image(systemName: "minus").frame(width: 34, height: 34).background(Theme.background, in: Circle()) }
                .disabled(totalSets <= 1).accessibilityLabel("Togli una serie")
            Text("\(totalSets)").font(.cardTitle).monospacedDigit()
            Button { change(1) } label: { Image(systemName: "plus").frame(width: 34, height: 34).background(Theme.background, in: Circle()) }
                .disabled(totalSets >= 10).accessibilityLabel("Aggiungi una serie")
        }
        .font(.footnote.weight(.bold))
        .buttonStyle(PressStyle())
    }

    @ViewBuilder private func row(_ i: Int, _ original: Exercise, _ e: Exercise) -> some View {
        let done = today(e.name)
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(e.name).font(.headline).multilineTextAlignment(.leading)
                    Text("\(e.sets) serie da \(e.reps) ripetizioni").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button { withAnimation(.snappy) { showCue = showCue == e.name ? nil : e.name } } label: { Image(systemName: "questionmark") }
                    .glassButton().controlSize(.small)
                    .accessibilityLabel("Come si fa")
                Button { swapping = e } label: { Image(systemName: "arrow.left.arrow.right") }
                    .glassButton().controlSize(.small)
                    .accessibilityLabel("Cambia esercizio")
            }
            if showCue == e.name {
                Text(e.cue + (e.stretch.isEmpty ? "" : "\n" + e.stretch)).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // one mark per set: tap a done one to correct it
            HStack(spacing: 6) {
                ForEach(done) { set in
                    Button { editing = set } label: {
                        // "?" = counted by a sensor and still to be checked
                        let doubt = sensors.detected(for: set)?.status == .provvisoria
                        Text("\(set.kg.it(set.kg == set.kg.rounded() ? 0 : 1))×\(set.reps)" + (doubt ? "?" : ""))
                            .font(.caption.monospacedDigit().weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                            .foregroundStyle(doubt ? Color.primary : Color.white)
                            .frame(maxWidth: 74, minHeight: 28)
                            .background(doubt ? AnyShapeStyle(Color.orange.opacity(0.3)) : AnyShapeStyle(Theme.action), in: Capsule())
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel("Serie \(set.index): \(set.reps) ripetizioni con \(set.kg.it(1)) kg. Tocca per correggere")
                }
                ForEach(0..<max(0, e.sets - done.count), id: \.self) { _ in
                    Capsule().fill(Color.primary.opacity(0.1)).frame(maxWidth: 74).frame(height: 28)
                }
                .accessibilityHidden(true)
            }
            if let why = lowered[e.name] {
                Label(why, systemImage: "arrow.down.circle").font(.footnote.weight(.semibold)).foregroundStyle(Theme.bronze)
                    .fixedSize(horizontal: false, vertical: true)
            } else if e.dropset != nil, done.count == e.sets - 1 {
                Label("Ultima serie: quando non ce la fai più, togli un quarto del peso e continua.", systemImage: "arrow.down.right")
                    .font(.footnote.weight(.semibold)).foregroundStyle(Theme.bronze).fixedSize(horizontal: false, vertical: true)
            } else if done.isEmpty, starts[e.name]?.estimated == true {
                Text("Il peso è una stima: correggilo dopo la prima serie.").font(.footnote).foregroundStyle(.secondary)
            }
            if i < kg.count {
                HStack(spacing: 10) {
                    StepField(text: $kg[i], unit: "kg", step: AutoProgress.step(for: e.name, kg: kg[i].italianDouble ?? 0), decimals: 1, id: "kg-\(block.label)\(i + 1)")
                    StepField(text: $reps[i], unit: "ripetizioni", step: 1, minimum: 1, id: "reps-\(block.label)\(i + 1)")
                }
            }
        }
    }

    private func change(_ delta: Int) {
        adjust += delta
        SessionRules.setAdjustment(adjust, day: dayName, block: block.label)
        swapped()
    }

    private func prefill() {
        guard kg.count != exercises.count else { return }
        var loads: [String] = [], goals: [String] = []
        let all = history.all(context)
        for pair in exercises {
            let start = LoadAdvisor.start(pair.today, dayName: dayName, logs: all)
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
        SetLogger.reward(context: context)
        timer.start(seconds: max(15, block.restSeconds + restExtra), next: exercises.first?.today.name ?? "")
        try? context.save()
        auto.refreshNext()
    }
}
