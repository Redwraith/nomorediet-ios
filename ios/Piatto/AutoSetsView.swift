import SwiftUI

/// On top of the session while a device is counting: what it sees now, and the last set to check with one tap.
struct AutoSetsCard: View {
    @ObservedObject var auto: AutoSets
    @State private var camera: AutoSets.Next?
    @State private var cameraStart = Date.now

    var body: some View {
        if auto.running {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: auto.problem != nil ? "exclamationmark.triangle.fill" : auto.live != nil ? "waveform" : "sensor.tag.radiowaves.forward.fill")
                        .foregroundStyle(auto.problem != nil ? Color.orange : Theme.accent)
                    if let problem = auto.problem {
                        Text(problem).font(.subheadline)
                    } else if let live = auto.live {
                        Text("\(live)").font(.system(size: 34, weight: .heavy, design: .rounded)).monospacedDigit()
                            .contentTransition(.numericText())
                        Text("sto contando").font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Text("Conto da solo: inizia quando vuoi").font(.subheadline)
                    }
                    Spacer(minLength: 4)
                    Button("Ferma") { auto.end() }.font(.caption).buttonStyle(.plain).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                if let next = auto.next {
                    Text("Adesso: \(next.label) \(next.exercise) · serie \(next.set) di \(next.of) · \(next.kg.it(1)) kg")
                        .font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("auto-next")
                    if let support = auto.support(next.exercise), support != .misurato {
                        Text(support.title).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if support == .no, RepCounterView.supports(next.pattern) {
                            Button { cameraStart = .now; camera = next } label: { Label("Conta con la fotocamera", systemImage: "camera.viewfinder") }
                                .glassButton().controlSize(.small)
                        }
                    }
                }
                if let last = auto.last {
                    Divider()
                    SetCheckRow(set: last, auto: auto)
                }
            }
            .padding(14)
            .glassCard(18)
            .fullScreenCover(item: $camera) { next in
                RepCounterView(pattern: next.pattern, exercise: next.exercise, target: 0) { result in
                    camera = nil
                    if let full = result?["full"] as? Int { auto.add(cameraReps: full, seconds: Date.now.timeIntervalSince(cameraStart)) }
                }
                .ignoresSafeArea()
            }
        }
    }
}

extension AutoSets.Next: Identifiable {
    var id: String { "\(exercise)-\(set)" }
}

struct ConfidenceBadge: View {
    var set: DetectedSet

    private var text: String {
        switch set.status {
        case .corretta: "corretta da te"
        case .confermata: "ok"
        case .eliminata: "eliminata"
        case .provvisoria: "da controllare · certezza \(set.confidence.rawValue)"
        }
    }

    var body: some View {
        Text(text).font(.caption2.weight(.semibold))
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background((set.status == .provvisoria ? Color.orange : Theme.accent).opacity(0.18), in: Capsule())
    }
}

/// One detected set with quick buttons: reps, weight, effort, "there was no set".
struct SetCheckRow: View {
    var set: DetectedSet
    @ObservedObject var auto: AutoSets

    var body: some View {
        let step = AutoProgress.step(for: set.exercise, kg: set.kg)
        let rpe = 10 - auto.rir(set)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                // a tap on the name moves the set to another exercise of the session
                Menu {
                    ForEach(auto.exercises.filter { $0 != set.exercise }, id: \.self) { name in
                        Button(name) { auto.move(set, to: name) }
                    }
                } label: {
                    Text("\(set.exercise) · serie \(set.index)").font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading)
                }
                .disabled(auto.exercises.isEmpty)
                .accessibilityHint("Tocca se era un altro esercizio")
                Spacer(minLength: 6)
                ConfidenceBadge(set: set)
            }
            HStack(spacing: 10) {
                counter("\(set.reps)", unit: "rip", less: "Una ripetizione in meno", more: "Una ripetizione in più") { auto.correct(set, reps: set.reps + $0) }
                counter(set.kg.it(1), unit: "kg", less: "Meno peso", more: "Più peso") { auto.correct(set, kg: set.kg + Double($0) * step) }
                Spacer(minLength: 0)
                if set.status == .provvisoria {
                    Button { auto.confirm(set) } label: { Label("Giusta", systemImage: "checkmark") }
                        .glassProminentButton().controlSize(.small)
                        .accessibilityIdentifier("auto-confirm")
                }
            }
            HStack(spacing: 6) {
                Text("RPE").font(.caption).foregroundStyle(.secondary)
                ForEach(6...10, id: \.self) { value in
                    Button("\(value)") { auto.correct(set, rir: 10 - value) }
                        .font(.caption.monospacedDigit().weight(value == rpe ? .bold : .regular))
                        .frame(minWidth: 30, minHeight: 30)
                        .background(value == rpe ? Theme.accent.opacity(0.3) : Color.secondary.opacity(0.12), in: Circle())
                        .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
                Button(role: .destructive) { auto.remove(set) } label: { Text("Non era una serie").font(.caption) }
                    .buttonStyle(.plain).foregroundStyle(.red)
            }
            let rest = set.restBefore > 0 ? " · recupero \(set.restBefore.it()) s" : ""
            Text("\(set.duration.it()) s · sotto tensione \(set.tension.it()) s\(rest)\(set.note.isEmpty ? "" : " · " + set.note)")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func counter(_ value: String, unit: String, less: String, more: String, change: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 6) {
            Button { change(-1) } label: { Image(systemName: "minus.circle.fill").font(.title3) }.accessibilityLabel(less)
            VStack(spacing: 0) {
                Text(value).font(.headline.monospacedDigit())
                Text(unit).font(.caption2).foregroundStyle(.secondary)
            }
            .frame(minWidth: 34)
            Button { change(1) } label: { Image(systemName: "plus.circle.fill").font(.title3) }.accessibilityLabel(more)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.accent)
    }
}

/// At the end of the workout: the sets counted without certainty, all in one place.
struct SetsToCheck: View {
    var day: String
    @ObservedObject private var auto = AutoSets.shared
    @ObservedObject private var store = SensorStore.shared
    @Environment(\.modelContext) private var context

    var body: some View {
        let sets = auto.toCheck(on: day)
        if !sets.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Serie da controllare: \(sets.count)").font(.headline)
                    Spacer()
                    Button("Tutte giuste") { for set in sets { auto.confirm(set) } }.glassButton().controlSize(.small)
                }
                ForEach(sets, id: \.uid) { SetCheckRow(set: $0, auto: auto) }
            }
            .padding(14)
            .glassCard(18)
            .onAppear { auto.use(context) }
        }
    }
}
