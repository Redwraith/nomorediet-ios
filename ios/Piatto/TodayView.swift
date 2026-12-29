import SwiftData
import SwiftUI

/// Shared navigation state: selected tab, open sheets and the day shown.
final class AppState: ObservableObject {
    enum Tab: Hashable { case oggi, progressi, allenamento, coach, profilo }
    enum Sheet: Identifiable {
        case addFood(MealSlot, AddFoodView.Mode)
        case weight(WeightSheet.Mode)
        case debug
        var id: String {
            switch self {
            case .addFood(let slot, let mode): "food-\(slot.rawValue)-\(mode)"
            case .weight(let mode): "weight-\(mode)"
            case .debug: "debug"
            }
        }
    }
    @Published var tab = Tab.oggi
    @Published var sheet: Sheet?
    @Published var day = DayId.today
    /// Open today's workout session (arriving at the gym, Siri).
    @Published var openWorkout = false
}

struct TodayView: View {
    @EnvironmentObject private var app: AppState

    var body: some View {
        // rebuilt when the day changes, so only that week's food is read from the database
        DayView(day: app.day)
    }
}

/// One day of the diary: the week strip, the gauge, "Cosa hai mangiato?" and the four meals.
struct DayView: View {
    var day: String
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var store: ProfileStore
    @Environment(\.modelContext) private var context
    @Query private var entries: [FoodEntry]
    @Query private var dayInfos: [DayInfo]
    @Query private var weights: [WeightEntry]
    @State private var showReview = false

    init(day: String) {
        self.day = day
        let monday = DayId.string(SetWave.mondayOf(DayId.date(day)))
        let sunday = DayId.shift(monday, by: 6)
        _entries = Query(filter: #Predicate<FoodEntry> { $0.day >= monday && $0.day <= sunday }, sort: \.createdAt)
        _dayInfos = Query(filter: #Predicate<DayInfo> { $0.day >= monday && $0.day <= sunday })
        _weights = Query(filter: #Predicate<WeightEntry> { $0.day == day }, sort: \.createdAt, order: .reverse)
    }

    private func dayGoals(_ day: String) -> Goals {
        Nutrition.goals(store.profile, kind: DayKind.of(day, saved: dayInfos.first { $0.day == day }?.kind, profile: store.profile))
    }

    /// What is left of the week's calories, and how to even out a heavy day.
    private func weekLine(_ eaten: [String: Double]) -> String {
        WeekBudget.line(WeekBudget.status(today: DayId.today, eaten: eaten, floor: Nutrition.floor(store.profile)) { dayGoals($0).kcal })
    }

    var body: some View {
        // worked out once per redraw, then handed to the pieces
        let mine = entries.filter { $0.day == day }
        let totals = mine.reduce(Nutrients.zero) { $0 + $1.nutrients }
        let eaten = entries.reduce(into: [String: Double]()) { $0[$1.day, default: 0] += $1.nutrients.kcal }
        let goals = dayGoals(day)
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    WeekStrip(day: day, eaten: eaten) { dayGoals($0).kcal }
                    RingsCard(totals: totals, goals: goals, big: store.profile.simpleMode)
                    if day == DayId.today {
                        GlassesChip()
                        MealInboxBanner()
                    }
                    SayMealCard()
                    meals(mine)
                    if day == DayId.today {
                        Text(weekLine(eaten)).font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6)
                            .accessibilityIdentifier("week-budget")
                        ReviewBanner(open: $showReview)
                    }
                    weightRow
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(AppBackground(heat: totals.kcal / max(goals.kcal, 1)))
            .demoAnchor()
            .pageTitle(DayId.label(day))
            .task { ReviewStore.shared.refresh(context: context) }
            .sheet(isPresented: $showReview) { ReviewSheet() }
            .onChange(of: mine.count) { _, _ in Sync.afterFoodChange(context: context, day: day) }
        }
    }

    /// The four meals in one card: an empty one is a single line to tap.
    private func meals(_ mine: [FoodEntry]) -> some View {
        VStack(spacing: 0) {
            ForEach(MealSlot.allCases) { slot in
                mealSection(slot, mine.filter { $0.slot == slot })
                if slot != MealSlot.allCases.last { Divider().padding(.leading, 60) }
            }
        }
        .padding(.vertical, 6)
        .glassCard(18)
    }

    private func mealSection(_ slot: MealSlot, _ items: [FoodEntry]) -> some View {
        let kcal = items.reduce(0) { $0 + $1.nutrients.kcal }
        return VStack(alignment: .leading, spacing: 4) {
            Button { app.sheet = .addFood(slot, .search) } label: {
                HStack(spacing: 14) {
                    Image(systemName: slot.icon).font(.body).foregroundStyle(items.isEmpty ? Color.secondary : Theme.accent)
                        .frame(width: 32)
                    Text(slot.title).font(.cardTitle).lineLimit(1).minimumScaleFactor(0.7)
                    Spacer()
                    if kcal > 0 { Text("\(kcal.it()) kcal").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary) }
                    Image(systemName: "plus").font(.subheadline.weight(.bold)).foregroundStyle(Theme.accent)
                        .frame(width: 34, height: 34).background(Theme.background, in: Circle())
                }
                .padding(.vertical, 8)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Aggiungi a \(slot.title)")
            .accessibilityIdentifier("add-\(slot.rawValue)")
            ForEach(items) { entry in
                EntryRow(entry: entry)
                    .padding(.leading, 46)
                    .contextMenu {
                        ForEach(MealSlot.allCases.filter { $0 != slot }) { other in
                            Button("Sposta in \(other.title)") { entry.slot = other }
                        }
                        Button("Duplica") {
                            context.insert(FoodEntry(day: day, slot: slot, name: entry.name, grams: entry.grams, per100: entry.per100))
                        }
                        Button("Elimina", role: .destructive) { withAnimation { context.delete(entry) } }
                    }
            }
            if !items.isEmpty { Spacer().frame(height: 6) }
        }
        .padding(.horizontal, 14)
    }

    private var weightRow: some View {
        Button { app.sheet = .weight(.type) } label: {
            HStack(spacing: 14) {
                Image(systemName: "scalemass.fill").foregroundStyle(Theme.accent).frame(width: 32)
                Text(weights.first.map { "Peso: \($0.kg.it(1)) kg" } ?? "Registra il peso di oggi").font(.cardTitle)
                Spacer()
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(14)
            .frame(minHeight: 56)
            .glassCard(18)
        }
        .buttonStyle(PressStyle())
        .accessibilityIdentifier("weight-row")
    }
}

/// Monday to Sunday, each day with its own small bar: tap to open it, arrows for the other weeks.
struct WeekStrip: View {
    var day: String
    var eaten: [String: Double]
    var goal: (String) -> Double
    @EnvironmentObject private var app: AppState
    private static let letters = ["L", "M", "M", "G", "V", "S", "D"]

    var body: some View {
        let monday = DayId.string(SetWave.mondayOf(DayId.date(day)))
        HStack(spacing: 2) {
            arrow("chevron.left", "Settimana precedente", to: DayId.shift(day, by: -7), enabled: true)
            ForEach(0..<7, id: \.self) { i in
                let id = DayId.shift(monday, by: i)
                cell(id, Self.letters[i]).disabled(id > DayId.today)
            }
            arrow("chevron.right", "Settimana successiva", to: min(DayId.shift(day, by: 7), DayId.today), enabled: DayId.shift(monday, by: 7) <= DayId.today)
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    private func arrow(_ icon: String, _ label: String, to target: String, enabled: Bool) -> some View {
        Button { app.day = target } label: { Image(systemName: icon).font(.footnote.weight(.bold)).frame(width: 24, height: 54) }
            .buttonStyle(PressStyle()).foregroundStyle(.secondary).opacity(enabled ? 1 : 0.25).disabled(!enabled)
            .accessibilityLabel(label)
    }

    private func cell(_ id: String, _ letter: String) -> some View {
        let selected = id == day, future = id > DayId.today
        let share = (eaten[id] ?? 0) / max(goal(id), 1)
        return Button { app.day = id } label: {
            VStack(spacing: 5) {
                Text(letter).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Text(String(Int(id.suffix(2)) ?? 0)).font(.subheadline.weight(selected ? .heavy : .medium).width(.expanded)).monospacedDigit()
                Capsule().fill(Color.primary.opacity(0.1))
                    .overlay(alignment: .leading) {
                        GeometryReader { g in Capsule().fill(Theme.heat(share)).frame(width: g.size.width * min(share, 1)) }
                    }
                    .frame(width: 22, height: 4)
            }
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(selected ? Theme.card : .clear, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .opacity(future ? 0.35 : 1)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("\(DayId.label(id))\(share > 0 ? ", \((share * 100).it())% dell'obiettivo" : "")")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Small meal photos, decoded once.
enum Thumbnails {
    private static let cache = NSCache<NSData, UIImage>()
    static func image(_ data: Data) -> UIImage? {
        if let hit = cache.object(forKey: data as NSData) { return hit }
        guard let image = UIImage(data: data) else { return nil }
        cache.setObject(image, forKey: data as NSData)
        return image
    }
}

struct EntryRow: View {
    @Bindable var entry: FoodEntry
    @State private var editing = false

    var body: some View {
        Button { editing = true } label: {
            HStack(spacing: 12) {
                if let data = entry.photo, let image = Thumbnails.image(data) {
                    Image(uiImage: image).resizable().scaledToFill().frame(width: 42, height: 42)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name).font(.subheadline).lineLimit(2).multilineTextAlignment(.leading)
                    Text("\(entry.grams.it()) g · \(entry.nutrients.protein.it()) g proteine")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(entry.nutrients.kcal.it())").font(.subheadline.monospacedDigit().weight(.semibold))
            }
            .padding(.vertical, 5)
        }
        .buttonStyle(PressStyle())
        .accessibilityHint("Tocca per cambiare i grammi")
        .sheet(isPresented: $editing) {
            AmountSheet(name: entry.name, per100: entry.per100, grams: entry.grams, portions: []) { grams in
                entry.grams = grams
            }
            .presentationDetents([.medium])
        }
    }
}

/// The day at a glance: what is left to eat, and the three macros.
struct RingsCard: View {
    var totals: Nutrients
    var goals: Goals
    var big: Bool

    var body: some View {
        let left = goals.kcal - totals.kcal
        let side: CGFloat = big ? 250 : 206
        VStack(spacing: 0) {
            ZStack {
                HeatGauge(progress: totals.kcal / max(goals.kcal, 1), width: big ? 24 : 19)
                VStack(spacing: 2) {
                    Text(left >= 0 ? "Puoi ancora mangiare" : "Hai superato di").font(.caption).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Text(abs(left).it())
                        .font(.display(big ? 56 : 44)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .contentTransition(.numericText(value: left))
                    Text("kcal").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 32)
                VStack {
                    Spacer()
                    Text("\(totals.kcal.it()) di \(goals.kcal.it())").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .padding(.bottom, 12)
            }
            .frame(width: side, height: side)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .accessibilityElement(children: .combine)
            HStack(alignment: .top, spacing: 18) {
                MacroBar(name: "Proteine", value: totals.protein, goal: goals.protein, color: Theme.blue)
                MacroBar(name: "Carboidrati", value: totals.carbs, goal: goals.carbs, color: Theme.straw)
                MacroBar(name: "Grassi", value: totals.fat, goal: goals.fat, color: Theme.violet)
            }
        }
        .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 16)
        .frame(maxWidth: .infinity)
        .glassCard(22, hero: true)
        .animation(.spring(response: 0.6, dampingFraction: 0.8), value: totals)
    }
}

struct Ring: View {
    var progress: Double
    var color: Color
    var width: CGFloat

    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.15), lineWidth: width)
            Circle().trim(from: 0, to: min(progress, 1))
                .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

struct MacroBar: View {
    var name: String
    var value: Double
    var goal: Double
    var color: Color
    var unit = "g"
    var digits = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(name).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value.it(digits)).font(.headline.width(.expanded)).monospacedDigit().contentTransition(.numericText(value: value))
                Text("/ \(goal.it(digits)) \(unit)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            Capsule().fill(color.opacity(0.18))
                .overlay(alignment: .leading) {
                    GeometryReader { g in Capsule().fill(color).frame(width: g.size.width * min(value / max(goal, 1), 1)) }
                }
                .frame(height: 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
