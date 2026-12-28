import SwiftUI

/// Game layer over the whole app: every point earned pops up as "+25 XP" and flies into the level bar;
/// a new level gets one hero moment (badge with overshoot and a burst of sparks).
/// Curves and durations follow motion-design-craft: entries ease out fast, exits at ~60% of the entry,
/// springs for physical things, one hero moment only. With "Riduci movimento" everything just fades.
enum GameFX {
    struct Event: Equatable, Identifiable {
        let id = UUID()
        var points: Int
        var label: String
        var levelUp: Int?
    }

    static let notification = Notification.Name("tempraGameFX")

    static func post(points: Int, label: String, levelUp: Int?) {
        let event = Event(points: points, label: label, levelUp: levelUp)
        DispatchQueue.main.async { NotificationCenter.default.post(name: notification, object: event) }
    }

    // Springs (response/damping-fraction equivalents of the skill's damping/stiffness/mass table).
    static let pop = Animation.spring(response: 0.32, dampingFraction: 0.55)      // badge, points
    static let snap = Animation.spring(response: 0.28, dampingFraction: 0.78)     // chips, bars
    static let heavy = Animation.spring(response: 0.5, dampingFraction: 0.82)     // panels
    static let enter = Animation.timingCurve(0.16, 1, 0.3, 1, duration: 0.45)
    static let exit = Animation.timingCurve(0.6, 0, 0.9, 0.35, duration: 0.27)
}

struct GameFXOverlay: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var toasts: [GameFX.Event] = []
    @State private var hero: GameFX.Event?

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 6) {
                ForEach(toasts) { XPToast(event: $0) }
            }
            .padding(.top, 8)
            if let hero, let level = hero.levelUp {
                LevelUpView(level: level) { withAnimation(GameFX.exit) { self.hero = nil } }
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity))
            }
        }
        .allowsHitTesting(hero != nil)
        .onReceive(NotificationCenter.default.publisher(for: GameFX.notification)) { note in
            guard let event = note.object as? GameFX.Event else { return }
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : GameFX.pop) { toasts.append(event) }
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
            if event.levelUp != nil {
                // the hero moment lands after the points, not with them
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    withAnimation(reduceMotion ? .easeOut(duration: 0.2) : GameFX.heavy) { hero = event }
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                withAnimation(GameFX.exit) { toasts.removeAll { $0.id == event.id } }
            }
        }
    }
}

/// "+25 XP · Allenamento": pops in from 0.92 with overshoot, then rises and fades.
struct XPToast: View {
    var event: GameFX.Event
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "star.fill").foregroundStyle(.yellow)
                .symbolEffect(.bounce, value: event.id)
            Text("+\(event.points) XP").font(.headline.monospacedDigit())
            Text(event.label).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.35)))
        .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
        .transition(reduceMotion ? .opacity : .asymmetric(
            insertion: .scale(scale: 0.92).combined(with: .opacity).combined(with: .offset(y: -8)),
            removal: .opacity.combined(with: .offset(y: -24))))
        .accessibilityElement(children: .combine)
    }
}

/// The one hero moment: new level badge, sparks bursting from it, tap to close.
struct LevelUpView: View {
    var level: Int
    var close: () -> Void
    @State private var burst = false
    @State private var landed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea().onTapGesture(perform: close)
            ZStack {
                if !reduceMotion {
                    ForEach(0..<14, id: \.self) { i in
                        let angle = Double(i) / 14 * 2 * .pi + Double(i % 3) * 0.12
                        Circle()
                            .fill(i % 2 == 0 ? Theme.accent : .yellow)
                            .frame(width: i % 3 == 0 ? 9 : 6)
                            .offset(x: burst ? cos(angle) * (120 + Double(i % 4) * 14) : 0,
                                    y: burst ? sin(angle) * (120 + Double(i % 4) * 14) : 0)
                            .opacity(burst ? 0 : 1)
                            .animation(.timingCurve(0.16, 1, 0.3, 1, duration: 0.9).delay(Double(i % 4) * 0.02), value: burst)
                    }
                }
                VStack(spacing: 10) {
                    Image(systemName: "crown.fill").font(.system(size: 54)).foregroundStyle(.yellow)
                        .symbolEffect(.bounce, value: landed)
                    Text("Livello \(level)").font(.system(size: 40, weight: .heavy, design: .rounded)).tracking(-0.5)
                    Text(Hero.title).font(.headline).foregroundStyle(Theme.accent)
                    Text("Tocca per continuare").font(.caption).foregroundStyle(.secondary).padding(.top, 4)
                }
                .padding(28)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 28))
                .scaleEffect(landed || reduceMotion ? 1 : 0.92)
            }
            .onTapGesture(perform: close)
        }
        .onAppear {
            withAnimation(.timingCurve(0.55, 0, 0.2, 1.12, duration: 0.5)) { landed = true }
            burst = true
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// A progress bar that fills with a spring and glows briefly when it grows.
struct GameBar: View {
    var value: Double
    var tint: Color = Theme.accent
    @State private var shown = 0.0
    @State private var glow = false

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.18))
                Capsule().fill(tint.gradient)
                    .frame(width: max(8, g.size.width * min(max(shown, 0), 1)))
                    .shadow(color: tint.opacity(glow ? 0.7 : 0), radius: glow ? 8 : 0)
            }
        }
        .frame(height: 10)
        .onAppear { withAnimation(GameFX.snap.delay(0.1)) { shown = value } }
        .onChange(of: value) { old, new in
            withAnimation(GameFX.snap) { shown = new }
            guard new > old else { return }
            withAnimation(.easeOut(duration: 0.15)) { glow = true }
            withAnimation(.easeOut(duration: 0.5).delay(0.2)) { glow = false }
        }
    }
}

/// Cards enter with a short stagger the first time a screen appears (scale 0.96 → 1, never from 0).
struct StaggerIn: ViewModifier {
    var index: Int
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown || reduceMotion ? 1 : 0.96)
            .offset(y: shown || reduceMotion ? 0 : 10)
            .onAppear {
                guard !shown else { return }
                withAnimation(GameFX.enter.delay(Double(min(index, 6)) * 0.06)) { shown = true }
            }
    }
}

extension View {
    func staggerIn(_ index: Int) -> some View { modifier(StaggerIn(index: index)) }
}

/// Level and XP at a glance, at the top of Oggi and Allenamento; it refills live when points arrive.
struct LevelStrip: View {
    @State private var xp = Hero.xp

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "shield.lefthalf.filled").foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("\(Hero.title) · liv. \(Hero.level)").font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("\(xp) / \(Hero.nextLevelXP) XP").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .contentTransition(.numericText(value: Double(xp)))
                }
                HeatBar(value: Double(xp) / Double(max(Hero.nextLevelXP, 1)), height: 8)
            }
        }
        .padding(12)
        .glassCard(16)
        .onReceive(NotificationCenter.default.publisher(for: GameFX.notification)) { _ in
            withAnimation(GameFX.snap) { xp = Hero.xp }
        }
        .accessibilityElement(children: .combine)
    }
}
