import SwiftUI

/// Tempra's look: tempered steel. Heated steel runs through fixed colours (straw, bronze, violet, blue): they are the
/// app's one signature, used only where something is progressing or where the main action is. Everything else is
/// quiet graphite, or pale steel in light mode.
enum Theme {
    static func dyn(_ dark: UInt, _ light: UInt) -> Color {
        func rgb(_ v: UInt) -> UIColor {
            UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }
        let d = rgb(dark), l = rgb(light)
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? d : l })
    }

    // Temper colours, in the order the steel takes them.
    static let straw = dyn(0xF2C063, 0xC98B14)
    static let bronze = dyn(0xE08347, 0xB9572A)
    static let violet = dyn(0xA56BD6, 0x7A3FA6)
    static let blue = dyn(0x5C9BEB, 0x2563B4)
    static let temper = [straw, bronze, violet, blue]

    /// Interactive text and icons.
    static let accent = dyn(0x93C2F5, 0x1D5CA6)
    /// Inset areas inside a card (text fields, steppers).
    static let background = Color.primary.opacity(0.07)
    static let card = dyn(0x171B22, 0xFFFFFF)
    static let canvas = dyn(0x0B0D12, 0xE9EDF2)

    /// The colour the steel has at this point (0 = just heated, 1 = tempered).
    static func heat(_ progress: Double) -> Color {
        switch progress {
        case ..<0.3: straw
        case ..<0.6: bronze
        case ..<0.9: violet
        default: blue
        }
    }

    /// Filled behind white text: the same colours, deep enough to read on in both modes.
    static let action = LinearGradient(colors: [Color(red: 0.70, green: 0.33, blue: 0.16), Color(red: 0.49, green: 0.24, blue: 0.62),
                                                Color(red: 0.16, green: 0.39, blue: 0.73)],
                                       startPoint: .leading, endPoint: .trailing)
    static let bar = LinearGradient(colors: temper, startPoint: .leading, endPoint: .trailing)
}

extension Font {
    /// Wide, heavy figures and titles.
    static func display(_ size: CGFloat, _ weight: Font.Weight = .heavy) -> Font { .system(size: size, weight: weight).width(.expanded) }
    static let cardTitle = Font.headline.width(.expanded)
    static let bigTitle = Font.title2.weight(.bold).width(.expanded)
}

/// The backdrop: steel with the heat still on its top edge. No blur and no animation, so scrolling stays free.
struct AppBackground: View {
    /// How far the day is: moves the glow from straw to blue.
    var heat = 0.75
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let strength = scheme == .dark ? 0.30 : 0.22
        ZStack {
            Theme.canvas
            RadialGradient(colors: [Theme.heat(heat).opacity(strength), .clear], center: UnitPoint(x: 0.1, y: -0.08), startRadius: 0, endRadius: 420)
            RadialGradient(colors: [Theme.heat(heat + 0.3).opacity(strength * 0.8), .clear], center: UnitPoint(x: 1, y: 0), startRadius: 0, endRadius: 360)
        }
        .ignoresSafeArea()
    }
}

extension View {
    /// A solid card with a lit top edge. Solid on purpose: a live blur behind every card is what made long screens stutter.
    func glassCard(_ radius: CGFloat = 18, hero: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius >= 18 ? 26 : radius, style: .continuous)
        return self
            .background { shape.fill(Theme.card.shadow(.drop(color: .black.opacity(hero ? 0.16 : 0.07), radius: hero ? 14 : 6, y: hero ? 8 : 3))) }
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.18), .white.opacity(0.03)], startPoint: .top, endPoint: .bottom), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }

    /// The main action of a card.
    func glassProminentButton() -> some View { buttonStyle(TemperButtonStyle()) }

    /// A secondary action.
    func glassButton() -> some View { buttonStyle(SteelButtonStyle()) }

    /// The page title on the same line as the buttons: the content starts higher.
    func pageTitle(_ title: String) -> some View { navigationTitle(title).toolbarTitleDisplayMode(.inlineLarge) }

    /// Lists and forms on the app's own backdrop.
    func steelList() -> some View { scrollContentBackground(.hidden).background(AppBackground(heat: 0.4)) }

    /// While scrolling down the tab bar gets out of the way (iOS 26 and later).
    @ViewBuilder func tabBarShrinks() -> some View {
        if #available(iOS 26.0, *) { self.tabBarMinimizeBehavior(.onScrollDown) } else { self }
    }

    /// Cards settle as they come in from the edges while scrolling (transforms only, done by the GPU).
    func settles() -> some View {
        scrollTransition(.interactive(timingCurve: .easeOut), axis: .vertical) { content, phase in
            content.opacity(phase.isIdentity ? 1 : 0.55).scaleEffect(phase.isIdentity ? 1 : 0.965)
        }
    }
}

private struct Pressable: ViewModifier {
    var pressed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .scaleEffect(pressed && !reduceMotion ? 0.965 : 1)
            .brightness(pressed ? -0.04 : 0)
            .animation(.spring(response: 0.22, dampingFraction: 0.7), value: pressed)
    }
}

struct TemperButtonStyle: ButtonStyle {
    @Environment(\.controlSize) private var size
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let small = size == .small || size == .mini
        configuration.label
            .font(small ? .subheadline.weight(.semibold) : .headline)
            .foregroundStyle(.white)
            .padding(.horizontal, small ? 14 : 20)
            .frame(minHeight: small ? 36 : 50)
            .background(Theme.action, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 1))
            .opacity(enabled ? 1 : 0.4)
            .contentShape(Capsule())
            .modifier(Pressable(pressed: configuration.isPressed))
    }
}

struct SteelButtonStyle: ButtonStyle {
    @Environment(\.controlSize) private var size
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let small = size == .small || size == .mini
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(configuration.role == .destructive ? Color.red : Theme.accent)
            .padding(.horizontal, small ? 12 : 16)
            .frame(minHeight: small ? 36 : 44)
            .background(Color.primary.opacity(0.08), in: Capsule())
            .opacity(enabled ? 1 : 0.4)
            .contentShape(Capsule())
            .modifier(Pressable(pressed: configuration.isPressed))
    }
}

/// Plain button that answers to the finger.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle()).modifier(Pressable(pressed: configuration.isPressed))
    }
}

/// The big gauge of the day: steel heating from straw to blue as the calories fill up.
struct HeatGauge: View {
    var progress: Double
    var width: CGFloat = 20
    /// Share of the circle the gauge covers, open at the bottom.
    private let span = 0.74
    @State private var shown = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let start = 90 + (1 - span) * 180
        ZStack {
            Circle().trim(from: 0, to: span)
                .stroke(Color.primary.opacity(0.09), style: StrokeStyle(lineWidth: width, lineCap: .round))
            Circle().trim(from: 0, to: span * min(max(shown, 0.004), 1))
                .stroke(AngularGradient(stops: [.init(color: Theme.straw, location: 0), .init(color: Theme.bronze, location: 0.26),
                                                .init(color: Theme.violet, location: 0.5), .init(color: Theme.blue, location: 0.74),
                                                .init(color: Theme.blue, location: 0.86), .init(color: Theme.straw, location: 0.87)],
                                        center: .center),
                        style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
        .rotationEffect(.degrees(start))
        .padding(width / 2)
        .onAppear { withAnimation(reduceMotion ? nil : .spring(response: 0.9, dampingFraction: 0.85).delay(0.1)) { shown = progress } }
        .onChange(of: progress) { _, new in withAnimation(reduceMotion ? nil : .spring(response: 0.7, dampingFraction: 0.8)) { shown = new } }
        .accessibilityHidden(true)
    }
}

/// − value + with big targets; tapping the number types it.
struct StepField: View {
    @Binding var text: String
    var unit: String
    var step: Double
    var decimals = 0
    var minimum = 0.0
    var id = ""

    private func change(_ sign: Double) {
        let value = max(minimum, (text.italianDouble ?? 0) + sign * step)
        withAnimation(.snappy(duration: 0.2)) { text = decimals == 0 ? value.it() : value.kg }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    var body: some View {
        HStack(spacing: 0) {
            Button { change(-1) } label: { Image(systemName: "minus").frame(width: 42, height: 56) }
                .accessibilityLabel("Meno \(unit)")
            VStack(spacing: 0) {
                TextField("0", text: $text)
                    .keyboardType(decimals > 0 ? .decimalPad : .numberPad)
                    .multilineTextAlignment(.center)
                    .font(.display(21, .bold)).monospacedDigit()
                    .minimumScaleFactor(0.6)
                    .accessibilityIdentifier(id)
                Text(unit).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6)
            }
            Button { change(1) } label: { Image(systemName: "plus").frame(width: 42, height: 56) }
                .accessibilityLabel("Più \(unit)")
        }
        .font(.headline)
        .foregroundStyle(.primary)
        .buttonStyle(PressStyle())
        .background(Theme.background, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}

/// Icon over its name, the size of a thumb: every "how do you want to do it?" of the app.
struct ActionTile: View {
    var title: String
    var icon: String
    var on = false
    var id = ""
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: icon).font(.title3).frame(height: 24)
                Text(title).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, minHeight: 68)
            .foregroundStyle(on ? Color.white : Theme.accent)
            .background(on ? AnyShapeStyle(Theme.action) : AnyShapeStyle(Theme.background), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .accessibilityIdentifier(id)
    }
}

/// Shown under an error about money: takes you where credit is added, or where the monthly limit is raised.
struct CreditLink: View {
    var message: String?
    @ObservedObject private var ai = AIGuard.shared

    static let anthropic = URL(string: "https://platform.claude.com/settings/billing")!
    static let jev = JevAI.keyPage

    enum Problem { case credit, budget, daily }
    static func problem(_ message: String?) -> Problem? {
        guard let m = message?.lowercased() else { return nil }
        if m.contains("credito") || m.contains("credit balance") { return .credit }
        if m.contains("budget ai del mese") { return .budget }
        if m.contains("analisi oggi, il massimo") { return .daily }
        return nil
    }

    var body: some View {
        switch Self.problem(message) {
        case .credit:
            Link(destination: Self.anthropic) { Label("Ricarica i crediti", systemImage: "creditcard") }
                .glassProminentButton().controlSize(.small)
        case .budget:
            Button { ai.settings.monthlyBudgetUSD = min(ai.settings.monthlyBudgetUSD + 5, AIGuard.maxMonthlyBudgetCeiling) } label: {
                Label("Alza il limite di 5 $", systemImage: "arrow.up.circle")
            }
            .glassProminentButton().controlSize(.small)
        case .daily:
            Button { ai.settings.dailyMaxCalls = min(ai.settings.dailyMaxCalls + 10, AIGuard.maxDailyCallsCeiling) } label: {
                Label("Altre 10 analisi al giorno", systemImage: "arrow.up.circle")
            }
            .glassProminentButton().controlSize(.small)
        case nil: EmptyView()
        }
    }
}
