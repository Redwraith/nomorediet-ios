import SwiftUI

/// Keeps the plan in jump sets: two exercises alternated, never the same muscle.
enum JumpSets {
    /// Exercises on their own in a day.
    static func singles(_ day: WorkoutDay) -> Int { day.blocks.filter { $0.exercises.count == 1 }.count }

    private static func compatible(_ a: Exercise, _ b: Exercise) -> Bool {
        let pa = VolumeGroup.pattern(of: a), pb = VolumeGroup.pattern(of: b)
        guard let ga = VolumeGroup.main(pa), let gb = VolumeGroup.main(pb) else { return pa != pb }
        return ga != gb && !VolumeGroup.indirect(pa).contains(gb) && !VolumeGroup.indirect(pb).contains(ga)
    }

    /// Pairs the exercises that are alone, in the order of the plan. Blocks already paired stay as they are, and an
    /// exercise with no suitable companion stays alone. Labels become A, B, C… again.
    static func paired(_ day: WorkoutDay) -> WorkoutDay {
        var left = day.blocks, out: [ExerciseBlock] = []
        while !left.isEmpty {
            var block = left.removeFirst()
            if block.exercises.count == 1, let i = left.firstIndex(where: { $0.exercises.count == 1 && compatible(block.exercises[0], $0.exercises[0]) }) {
                let other = left.remove(at: i)
                block.exercises.append(other.exercises[0])
                block.restSeconds = max(block.restSeconds, other.restSeconds)
            }
            out.append(block)
        }
        var result = day
        result.blocks = out.enumerated().map { i, block in
            var b = block
            b.label = i < 26 ? String(Character(UnicodeScalar(UInt8(65 + i)))) : block.label
            return b
        }
        return result
    }

    static func canPair(_ days: [WorkoutDay]) -> Bool { days.contains { singles(paired($0)) < singles($0) } }
}

/// In Allenamento, only when some exercise is on its own and could be alternated with another.
struct JumpSetHint: View {
    @ObservedObject private var plan = PlanStore.shared
    @State private var before: [WorkoutDay]?

    var body: some View {
        if let before {
            HStack {
                Label("Ora sono in jump set", systemImage: "checkmark.circle.fill").font(.subheadline.weight(.semibold))
                Spacer()
                Button("Annulla") { plan.customDays = before; self.before = nil }.glassButton().controlSize(.small)
            }
            .padding(14).glassCard(18)
        } else if plan.isCustom, JumpSets.canPair(plan.customDays) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Alcuni esercizi sono da soli").font(.cardTitle)
                Text("Posso abbinarli in jump set: due esercizi alternati, mai lo stesso muscolo.").font(.subheadline).foregroundStyle(.secondary)
                Button("Abbina in jump set") {
                    before = plan.customDays
                    plan.customDays = plan.customDays.map(JumpSets.paired)
                }
                .glassButton()
                .accessibilityIdentifier("pair-jumpsets")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16).glassCard(18)
        }
    }
}

/// The jump sets of a session, readable at a glance: A, B, C… each with its two exercises.
struct JumpSetList: View {
    var day: WorkoutDay
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 12) {
            ForEach(day.blocks) { block in
                HStack(alignment: .top, spacing: 12) {
                    BlockBadge(label: block.label, size: compact ? 24 : 32)
                    let names = block.exercises.map { ExerciseSwaps.resolved($0).name }
                    if compact {
                        Text(names.joined(separator: " + ")).font(.footnote).foregroundStyle(.secondary).padding(.top, 3)
                    } else {
                        VStack(alignment: .leading, spacing: 2) { ForEach(names, id: \.self) { Text($0).font(.subheadline) } }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct BlockBadge: View {
    var label: String
    var size: CGFloat = 32
    var done = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.34, style: .continuous).fill(done ? AnyShapeStyle(Theme.action) : AnyShapeStyle(Color.primary.opacity(0.1)))
            if done { Image(systemName: "checkmark").font(.system(size: size * 0.42, weight: .bold)).foregroundStyle(.white) }
            else { Text(label).font(.display(size * 0.46)) }
        }
        .frame(width: size, height: size)
    }
}
