import SwiftData
import SwiftUI
import UserNotifications

struct WorkoutTab: View {
    @EnvironmentObject private var app: AppState
    @ObservedObject private var timer = RestTimer.shared
    @ObservedObject private var plan = PlanStore.shared
    /// The last sessions are enough to know what comes next.
    @Query(Self.latest) private var logs: [SetLog]
    @State private var path: [WorkoutDay] = []
    @State private var tool: Tool?
    @Namespace private var zoom
    /// The card the session grows out of.
    @State private var origin = "today"

    /// A choice made today with the arrows ("I skipped A1, go back to it").
    @AppStorage("workout.pick." + DayId.today) private var pick = -1

    private static var latest: FetchDescriptor<SetLog> {
        var d = FetchDescriptor<SetLog>(sortBy: [SortDescriptor(\SetLog.createdAt, order: .reverse)])
        d.fetchLimit = 400
        return d
    }

    enum Tool: String, Identifiable {
        case tell, ask, edit, history, timer
        var id: String { rawValue }
    }

    var body: some View {
        let days = WorkoutPlan.days
        let index = WorkoutPlan.current(logs: logs.map { (day: $0.day, exercise: $0.exercise) }, pick: pick >= 0 ? pick : nil)
        let next = days.indices.contains(index) ? days[index] : WorkoutPlan.nomoredietDays[0]
        // the one that comes after the last session done, whatever the arrows show
        let own = pick >= 0 ? WorkoutPlan.current(logs: logs.map { (day: $0.day, exercise: $0.exercise) }) : index
        let suggested = days.indices.contains(own) ? days[own] : next
        NavigationStack(path: $path) {
            ScrollView {
                VStack(spacing: 16) {
                    if timer.isRunning { RestTimerBanner(timer: timer) }
                    todayCard(next, suggested: suggested, index: index, count: days.count)
                    LevelStrip()
                    JumpSetHint()
                    tools
                    Text("Tutta la scheda").font(.bigTitle).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                    ForEach(days) { day in
                        Button { origin = day.id; path = [day] } label: { DayCard(day: day, next: day == next, done: doneSets(day)) }
                            .buttonStyle(PressStyle())
                            .matchedTransitionSource(id: day.id, in: zoom)
                            .settles()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 32)
            }
            .background(AppBackground(heat: 0.35))
            .demoAnchor()
            .pageTitle("Allenamento")
            .navigationDestination(for: WorkoutDay.self) { day in
                WorkoutDayView(day: day).navigationTransition(.zoom(sourceID: origin, in: zoom))
            }
            .onAppear { plan.migrateToSinglePlan(); openIfAsked(next) }
            .task { await ExerciseCatalog.shared.loadIfNeeded() }
            .onChange(of: app.openWorkout) { _, _ in openIfAsked(next) }
            .onChange(of: pick) { _, _ in WatchLink.shared.refresh() }
            .sheet(item: $tool) { tool in
                switch tool {
                case .timer: TimerSheet().presentationDetents([.medium, .large])
                case .history: SetHistoryView()
                case .edit: PlanBuilderView()
                case .tell: ToolSheet(title: "Racconta l'allenamento") { SayWorkoutCard() }
                case .ask: ToolSheet(title: "Cambia la scheda") { PlanChatCard() }
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: WorkoutPlan.text, subject: Text("Scheda Tempra"), preview: SharePreview(WorkoutPlan.name)) {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
            }
        }
    }

    /// Today's workout: what it trains, its jump sets and one big button. The arrows go back to a skipped one.
    private func todayCard(_ day: WorkoutDay, suggested: WorkoutDay, index: Int, count: Int) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(day.name).font(.display(30)).lineLimit(2).minimumScaleFactor(0.7)
                    Text(day.focus).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    arrow("chevron.left", "Allenamento precedente", "workout-prev") { choose(index - 1, count) }
                    arrow("chevron.right", "Allenamento successivo", "workout-next") { choose(index + 1, count) }
                }
            }
            WaveRow()
            JumpSetList(day: day)
            Button { origin = "today"; path = [day] } label: { Label("Inizia", systemImage: "play.fill").frame(maxWidth: .infinity) }
                .glassProminentButton()
                .accessibilityIdentifier("workout-start")
            if day.name != suggested.name {
                Button("Oggi tocca a \(suggested.name): torna lì") { pick = -1 }.font(.footnote.weight(.semibold)).frame(maxWidth: .infinity)
            }
        }
        .padding(18)
        .glassCard(18, hero: true)
        .matchedTransitionSource(id: "today", in: zoom)
        .animation(.snappy(duration: 0.25), value: day)
    }

    private func arrow(_ icon: String, _ label: String, _ id: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.subheadline.weight(.bold)).frame(width: 40, height: 40).background(Theme.background, in: Circle())
        }
        .buttonStyle(PressStyle()).foregroundStyle(Theme.accent)
        .accessibilityLabel(label).accessibilityIdentifier(id)
    }

    private func choose(_ index: Int, _ count: Int) {
        let n = max(count, 1)
        pick = ((index % n) + n) % n
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private var tools: some View {
        VStack(spacing: 0) {
            toolRow(.tell, "Racconta l'allenamento", "Scrivi o detta le serie fatte", "text.bubble")
            Divider().padding(.leading, 60)
            toolRow(.ask, "Cambia la scheda", "Chiedilo all'AI con parole tue", "sparkles")
            Divider().padding(.leading, 60)
            toolRow(.edit, "Modifica a mano", "Giorni, esercizi, serie e recupero", "slider.horizontal.3")
            Divider().padding(.leading, 60)
            toolRow(.history, "Storico", "Correggi o elimina una serie", "clock.arrow.circlepath")
            Divider().padding(.leading, 60)
            toolRow(.timer, "Timer", "Recupero libero", "timer")
        }
        .padding(.vertical, 4)
        .glassCard(18)
    }

    private func toolRow(_ id: Tool, _ title: String, _ subtitle: String, _ icon: String) -> some View {
        Button { tool = id } label: { MenuRow(title: title, subtitle: subtitle, icon: icon) }
            .buttonStyle(PressStyle())
            .accessibilityIdentifier(id == .edit ? "plan-builder" : "workout-\(id.rawValue)")
    }

    /// Arriving at the gym (or a Siri request) opens today's session directly.
    private func openIfAsked(_ day: WorkoutDay) {
        guard app.openWorkout else { return }
        app.openWorkout = false
        origin = "today"
        path = [day]
    }

    private func doneSets(_ day: WorkoutDay) -> Int {
        let names = Set(day.blocks.flatMap { $0.exercises.flatMap { [$0.name, ExerciseSwaps.resolved($0).name] } })
        let today = DayId.today
        return logs.filter { $0.day == today && names.contains($0.exercise) }.count
    }
}

/// Icon, title and one line of explanation: the row used by every menu of the app.
struct MenuRow: View {
    var title: String
    var subtitle = ""
    var icon: String
    var badge = ""

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.body.weight(.medium)).foregroundStyle(Theme.accent).frame(width: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                if !subtitle.isEmpty { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 6)
            if !badge.isEmpty { Text(badge).font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
    }
}

/// A card on its own page.
struct ToolSheet<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView { content.padding(16) }
                .background(AppBackground(heat: 0.35))
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fine") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Where the 3 → 4 → 5 wave of jump set A is this week.
struct WaveRow: View {
    var body: some View {
        let now = SetWave.sets()
        HStack(spacing: 8) {
            ForEach(3...5, id: \.self) { n in
                Text("\(n)").font(.subheadline.weight(.heavy).width(.expanded))
                    .foregroundStyle(n == now ? Color.white : Color.secondary)
                    .frame(width: 34, height: 28)
                    .background(n == now ? AnyShapeStyle(Theme.action) : AnyShapeStyle(Theme.background), in: Capsule())
            }
            Text("serie nel jump set A, questa settimana").font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Questa settimana il jump set A fa \(now) serie")
    }
}

struct DayCard: View {
    var day: WorkoutDay
    var next: Bool
    var done: Int

    var body: some View {
        let total = WorkoutPlan.totalSets(day, phase: Progression.phase())
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(day.name).font(.cardTitle)
                    Text(day.focus).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                Text(done > 0 ? "\(done) di \(total)" : next ? "Oggi" : "\(total) serie")
                    .font(.caption.weight(.semibold)).foregroundStyle(next || done > 0 ? Theme.accent : Color.secondary)
            }
            JumpSetList(day: day, compact: true)
        }
        .padding(16)
        .glassCard(18)
    }
}

/// Every set ever logged, read once per session and only when a load has to be worked out.
final class SetHistory {
    private var logs: [SetLog]?
    func all(_ context: ModelContext) -> [SetLog] {
        if let logs { return logs }
        let read = (try? context.fetch(FetchDescriptor<SetLog>(sortBy: [SortDescriptor(\SetLog.createdAt)]))) ?? []
        logs = read
        return read
    }
}

/// The session: one jump set open at a time, the next one opens by itself.
struct WorkoutDayView: View {
    var day: WorkoutDay
    @ObservedObject private var timer = RestTimer.shared
    @Query(Self.today) private var logs: [SetLog]
    @State private var finished = false
    @State private var celebrated = false
    @State private var open: String?
    @State private var history = SetHistory()
    @State private var tool: Tool?
    /// Bumped when an exercise is swapped, to redraw the cards.
    @State private var swaps = 0
    @State private var busy = Equipment.busyNow
    @State private var adaptMessage: String?
    @Environment(\.modelContext) private var context

    enum Tool: String, Identifiable {
        case busy, tell, edit, timer
        var id: String { rawValue }
    }

    private static var today: FetchDescriptor<SetLog> {
        let day = DayId.today
        return FetchDescriptor<SetLog>(predicate: #Predicate { $0.day == day }, sortBy: [SortDescriptor(\SetLog.createdAt)])
    }

    /// Sets done today for this day's exercises, and how many the day asks for.
    private var progress: (done: Int, total: Int, kg: Double) {
        let names = WorkoutPlan.names(day, on: DayId.today)
        let mine = logs.filter { names.contains($0.exercise) }
        return (mine.count, WorkoutPlan.totalSets(day, phase: Progression.phase()), mine.reduce(0) { $0 + $1.kg * Double($1.reps) })
    }

    private func isDone(_ index: Int, phase: Progression.Phase) -> Bool {
        let block = day.blocks[index]
        let adjust = SessionRules.adjustment(day: day.name, block: block.label)
        return block.exercises.allSatisfy { e in
            let today = ExerciseSwaps.resolved(SessionRules.apply(e, block: index, phase: phase, adjust: adjust))
            return logs.filter { $0.exercise == today.name }.count >= today.sets
        }
    }

    private func firstOpen(_ phase: Progression.Phase) -> String? {
        day.blocks.indices.first { !isDone($0, phase: phase) }.map { day.blocks[$0].label }
    }

    var body: some View {
        let phase = Progression.phase(), now = progress
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 14) {
                    header(now)
                    WatchStartRow()
                    ForEach(Array(day.blocks.enumerated()), id: \.element.id) { i, block in
                        SessionBlockCard(block: block, index: i, dayName: day.name, phase: phase, logs: logs, history: history, open: open == block.label,
                                         toggle: { withAnimation(.snappy(duration: 0.3)) { open = open == block.label ? nil : block.label } },
                                         swapped: { swaps += 1 })
                            .id(block.label)
                    }
                    tools
                    Button {
                        timer.stop()
                        Supplements.workoutFinished()
                        finished = true
                    } label: { Text("Termina allenamento").frame(maxWidth: .infinity) }
                        .glassButton()
                        .accessibilityIdentifier("workout-finish")
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 32)
                .id(swaps)
            }
            .demoAnchor()
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: now.done) { old, done in
                guard done > old, let current = open, let i = day.blocks.firstIndex(where: { $0.label == current }), isDone(i, phase: phase) else { return }
                // this jump set is over: open the next one and bring it up
                withAnimation(.snappy(duration: 0.35)) { open = firstOpen(phase) }
                if let next = open { withAnimation(.snappy(duration: 0.45).delay(0.1)) { proxy.scrollTo(next, anchor: .top) } }
            }
        }
        .background(AppBackground(heat: Double(now.done) / Double(max(now.total, 1))))
        // the running timer stays under the thumb while scrolling
        .safeAreaInset(edge: .bottom) {
            if timer.isRunning {
                RestTimerBanner(timer: timer).padding(.horizontal, 16).padding(.bottom, 6)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: timer.isRunning)
        .navigationTitle(day.name)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $tool) { tool in
            switch tool {
            case .timer: TimerSheet().presentationDetents([.medium, .large])
            case .edit: PlanBuilderView()
            case .tell: ToolSheet(title: "Racconta l'allenamento") { SayWorkoutCard() }
            case .busy: ToolSheet(title: "Attrezzi occupati") { equipment }
            }
        }
        .onAppear {
            if open == nil { open = firstOpen(phase) }
            #if DEBUG
            if UITestSupport.arguments.contains("-finished") { finished = true }
            if UITestSupport.arguments.contains("-rest") { timer.start(seconds: 95, next: "Lat machine presa neutra") }
            #endif
        }
        .sheet(isPresented: $finished) {
            FinishedView(sets: now.done, kg: now.kg)
                .presentationDetents([.large])
        }
        // the last set of the day: congratulations without having to tap "Termina"
        .onChange(of: now.done) { _, done in
            guard done >= now.total, now.total > 0, !celebrated else { return }
            celebrated = true
            timer.stop()
            Supplements.workoutFinished()
            finished = true
        }
    }

    private func header(_ progress: (done: Int, total: Int, kg: Double)) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(progress.done)").font(.display(34)).monospacedDigit().contentTransition(.numericText(value: Double(progress.done)))
                Text("di \(progress.total) serie").font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                if progress.kg > 0 { Text("\(progress.kg.it()) kg sollevati").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary) }
            }
            HeatBar(value: Double(progress.done) / Double(max(progress.total, 1)))
        }
        .padding(.horizontal, 4).padding(.top, 4)
        .accessibilityElement(children: .combine)
    }

    private var tools: some View {
        VStack(spacing: 0) {
            toolRow(.busy, "Un attrezzo è occupato?", "Cambio io gli esercizi di oggi", "exclamationmark.triangle")
            Divider().padding(.leading, 60)
            toolRow(.tell, "Racconta l'allenamento", "Scrivi o detta le serie fatte", "text.bubble")
            Divider().padding(.leading, 60)
            toolRow(.edit, "Aggiungi o togli esercizi", "", "plus.square.on.square")
            Divider().padding(.leading, 60)
            toolRow(.timer, "Timer", "", "timer")
        }
        .padding(.vertical, 4)
        .glassCard(18)
    }

    private func toolRow(_ id: Tool, _ title: String, _ subtitle: String, _ icon: String) -> some View {
        Button { tool = id } label: { MenuRow(title: title, subtitle: subtitle, icon: icon) }
            .buttonStyle(PressStyle())
            .accessibilityIdentifier(id == .edit ? "plan-edit-day" : "session-\(id.rawValue)")
    }

    /// Mark what is busy in the gym; one tap swaps today's exercises that need it.
    private var equipment: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Tocca quello che non puoi usare adesso.").font(.subheadline).foregroundStyle(.secondary)
            EquipmentChips(busy: $busy)
            Button {
                let n = ExerciseSwaps.adapt(day, busy: busy)
                adaptMessage = n == 0 ? "Gli esercizi di oggi usano già attrezzi liberi." : "Ho cambiato \(n) esercizi, solo per oggi."
                swaps += 1
            } label: { Text("Cambia gli esercizi di oggi").frame(maxWidth: .infinity) }
                .glassProminentButton()
                .disabled(busy.isEmpty)
                .accessibilityIdentifier("equip-adapt")
            if let adaptMessage { Text(adaptMessage).font(.footnote).foregroundStyle(.secondary) }
        }
        .padding(16)
        .glassCard(18)
        .onChange(of: busy) { _, _ in adaptMessage = nil }
    }
}

/// A bar that takes the temper colours as it fills.
struct HeatBar: View {
    var value: Double
    var height: CGFloat = 10

    var body: some View {
        Capsule().fill(Color.primary.opacity(0.1))
            .overlay {
                GeometryReader { g in
                    // the colours belong to the whole length: the bar uncovers them
                    Theme.bar.mask(alignment: .leading) { Capsule().frame(width: max(0, g.size.width * min(max(value, 0), 1))) }
                }
            }
            .frame(height: height)
            .animation(.spring(response: 0.5, dampingFraction: 0.8), value: value)
            .accessibilityHidden(true)
    }
}

/// "Bravo, ce l'hai fatta": shown when the last set is logged or the workout is ended.
struct FinishedView: View {
    var sets: Int
    var kg: Double
    @Environment(\.dismiss) private var dismiss
    @State private var progress = 0.0
    @State private var landed = false

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                ZStack {
                    HeatGauge(progress: progress, width: 22)
                    VStack(spacing: 0) {
                        Text(landed ? kg.it() : "0").font(.display(46)).monospacedDigit().contentTransition(.numericText(value: landed ? kg : 0))
                            .lineLimit(1).minimumScaleFactor(0.5)
                        Text("kg sollevati").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 36)
                }
                .frame(width: 230, height: 230)
                .padding(.top, 12)
                VStack(spacing: 6) {
                    Text("Bravo, ce l'hai fatta!").font(.display(28)).multilineTextAlignment(.center)
                    Text("\(sets) serie completate").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
                if !Supplements.creatineTakenToday {
                    Label("Ricordati la creatina: 5 g adesso.", systemImage: "pills.fill").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.bronze)
                }
                SetsToCheck(day: DayId.today)
                // two taps now are what the coach reads at the end of the cycle
                VStack(alignment: .leading, spacing: 12) {
                    Text("Come stai oggi?").font(.cardTitle)
                    CheckInView()
                }
                .padding(16)
                .glassCard(18)
                Button { dismiss() } label: { Text("Fine").frame(maxWidth: .infinity) }.glassProminentButton()
                    .accessibilityIdentifier("workout-finished-close")
            }
            .padding(20)
        }
        .background(AppBackground(heat: progress))
        .onAppear {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            progress = 1
            withAnimation(.spring(response: 0.9, dampingFraction: 0.9).delay(0.25)) { landed = true }
        }
    }
}

/// Rest timer between the two exercises of a jump set, mirrored in a Live Activity.
final class RestTimer: ObservableObject {
    static let shared = RestTimer()
    @Published private(set) var end: Date?
    @Published private(set) var next = ""
    private(set) var started = Date.now
    private var tick: Timer?

    var isRunning: Bool { end.map { $0 > .now } ?? false }

    func start(seconds: Int, next: String) {
        let end = Date.now.addingTimeInterval(TimeInterval(seconds))
        started = .now
        self.end = end
        self.next = next
        LiveTimer.start(end: end, next: next)
        scheduleDone(at: end)
        tick?.invalidate()
        tick = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] t in
            guard let self, let end = self.end else { return t.invalidate() }
            if end <= .now {
                t.invalidate()
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                self.stop()
            }
        }
    }

    func add(_ seconds: Int) {
        guard let end else { return }
        start(seconds: max(5, Int(end.timeIntervalSinceNow) + seconds), next: next)
    }

    func stop() {
        end = nil
        tick?.invalidate()
        LiveTimer.stop()
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["rest"])
    }

    /// A notification in case the app is in the background when the rest ends.
    private func scheduleDone(at date: Date) {
        let content = UNMutableNotificationContent()
        content.title = "Recupero finito"
        content.body = "Tocca a: \(next)"
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "rest", content: content, trigger: trigger))
    }
}

struct RestTimerBanner: View {
    @ObservedObject var timer: RestTimer

    var body: some View {
        if let end = timer.end, end > .now {
            VStack(spacing: 10) {
                HStack(spacing: 14) {
                    Text(timerInterval: Date.now...end, countsDown: true)
                        .font(.display(34)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .frame(minWidth: 96, alignment: .leading)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Recupero").font(.caption).foregroundStyle(.secondary)
                        Text(timer.next.isEmpty ? "Timer" : timer.next).font(.subheadline.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button { timer.add(15) } label: { Text("+15") }.glassButton().controlSize(.small).accessibilityLabel("Aggiungi 15 secondi")
                    Button { withAnimation(.snappy) { timer.stop() } } label: { Image(systemName: "forward.fill") }.glassButton().controlSize(.small)
                        .accessibilityLabel("Salta il recupero")
                }
                // drawn by the system: no timer of ours redraws the screen
                ProgressView(timerInterval: timer.started...end, countsDown: true, label: { EmptyView() }, currentValueLabel: { EmptyView() })
                    .tint(Theme.straw)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .glassCard(22, hero: true)
        }
    }
}

/// Free timer: presets or a custom time, shown in the Dynamic Island and on Apple Watch.
struct TimerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var timer = RestTimer.shared
    @AppStorage("rest.extra") private var restExtra = 0
    @State private var minutes = 1
    @State private var seconds = 30
    private let presets = [30, 45, 60, 90, 120, 180, 300]

    var body: some View {
        NavigationStack {
            Form {
                if timer.isRunning { RestTimerBanner(timer: timer).listRowInsets(EdgeInsets()) }
                Section("Avvio rapido") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 72))], spacing: 8) {
                        ForEach(presets, id: \.self) { s in
                            Button(s < 60 ? "\(s) s" : s % 60 == 0 ? "\(s / 60) min" : "\(s / 60):\(String(format: "%02d", s % 60))") {
                                start(s)
                            }
                            .glassButton()
                        }
                    }
                    .padding(.vertical, 4)
                }
                Section("Personalizzato") {
                    HStack {
                        Picker("Minuti", selection: $minutes) { ForEach(0..<16) { Text("\($0) min").tag($0) } }.pickerStyle(.wheel)
                        Picker("Secondi", selection: $seconds) { ForEach(Array(stride(from: 0, to: 60, by: 5)), id: \.self) { Text("\($0) s").tag($0) } }.pickerStyle(.wheel)
                    }
                    .frame(height: 120)
                    Button("Avvia \(minutes) min \(seconds) s") { start(minutes * 60 + seconds) }
                        .disabled(minutes * 60 + seconds < 5)
                }
                Section {
                    Stepper("Recupero automatico: \(restExtra >= 0 ? "+" : "")\(restExtra) s", value: $restExtra, in: -60...120, step: 15)
                        .onChange(of: restExtra) { PlanStore.tellChanged() }
                } footer: {
                    Text("Si aggiunge al recupero della scheda quando segni una serie. Il timer compare nella Dynamic Island, sulla schermata di blocco e sull'Apple Watch.")
                }
            }
            .steelList()
            .navigationTitle("Timer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Chiudi") { dismiss() } } }
        }
    }

    private func start(_ s: Int) {
        timer.start(seconds: s, next: timer.isRunning ? timer.next : "")
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        dismiss()
    }
}

/// Alternatives for a busy machine, each with its animation.
struct SwapSheet: View {
    var original: Exercise
    var current: Exercise
    /// The chosen option (nil = the plan's exercise) and whether it stays in the plan.
    var pick: (ExerciseSwaps.Option?, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var always = false
    @State private var busy = Equipment.busyNow
    @State private var browsingAll = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle(isOn: $always) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Tienilo sempre nella scheda")
                            Text(always ? "Lo trovi al posto di \(original.name) ogni settimana."
                                        : "Vale solo per oggi: la prossima volta torna \(original.name).")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("swap-always")
                    if current.name != original.name || ExerciseSwaps.kept(for: original.name) != nil {
                        Button("Torna a \(original.name)") { pick(nil, true) }
                    }
                } footer: { Text("Stesse serie e ripetizioni, stessi muscoli.") }
                Section {
                    EquipmentChips(busy: $busy)
                } header: { Text("Cosa è occupato adesso?") } footer: {
                    Text("Gli esercizi con un attrezzo occupato finiscono in fondo alla lista.")
                }
                Section {
                    Button { browsingAll = true } label: {
                        Label("Scegli tra tutti gli esercizi", systemImage: "list.bullet.rectangle.portrait")
                    }
                    .accessibilityIdentifier("swap-all")
                } footer: { Text("Tutti i gruppi muscolari, il catalogo completo o un esercizio scritto da te.") }
                Section("Stesso muscolo") {
                    ForEach(ExerciseSwaps.available(for: original, busy: busy), id: \.self) { option in
                        let free = Equipment.isFree(option.name, busy: busy)
                        Button { pick(option.name == original.name ? nil : option, always) } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(option.name).font(.headline)
                                    if !free { Text("Attrezzo occupato").font(.caption.weight(.semibold)).foregroundStyle(.orange) }
                                    Text(option.cue).font(.caption).foregroundStyle(.secondary)
                                }
                                .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 4)
                                if option.name == current.name { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                            }
                            .opacity(free ? 1 : 0.5)
                        }
                        .buttonStyle(.plain)
                    }
                }
                CatalogSwapSection(pattern: original.pattern) { pick($0, always) }
            }
            .steelList()
            .navigationTitle("Al posto di \(original.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Chiudi") { dismiss() }.accessibilityIdentifier("swap-close") } }
            .sheet(isPresented: $browsingAll) {
                ExercisePicker(taken: [original.name.lowercased()]) { option in
                    // the picker closes itself; then this sheet closes with the choice
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { pick(option, always) }
                }
            }
        }
    }
}

/// Toggles for the equipment that is busy right now; saved for today.
struct EquipmentChips: View {
    @Binding var busy: Set<Equipment>

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8)], spacing: 8) {
            ForEach(Equipment.allCases) { item in
                let isBusy = busy.contains(item)
                Button {
                    if isBusy { busy.remove(item) } else { busy.insert(item) }
                    Equipment.busyNow = busy
                    UISelectionFeedbackGenerator().selectionChanged()
                } label: {
                    Label(item.title, systemImage: isBusy ? "xmark.circle.fill" : item.icon)
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .foregroundStyle(isBusy ? Color.orange : Color.primary)
                        .background(isBusy ? Color.orange.opacity(0.18) : Theme.background, in: Capsule())
                        .strikethrough(isBusy)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.title + (isBusy ? ", occupato" : ", libero"))
                .accessibilityIdentifier("equip-\(item.rawValue)")
            }
        }
    }
}

/// Camera rep counter (Vision body pose).
struct RepCounterView: UIViewControllerRepresentable {
    static func supports(_ pattern: String) -> Bool { RepCounterViewController.motion(for: pattern) != nil }
    var pattern: String
    var exercise: String
    var target: Int
    var done: ([String: Any]?) -> Void

    func makeUIViewController(context: Context) -> RepCounterViewController {
        let controller = RepCounterViewController(pattern: pattern, exercise: exercise, target: target)
        controller.completion = done
        return controller
    }
    func updateUIViewController(_ controller: RepCounterViewController, context: Context) {}
}

/// Correct a logged set: weight, reps, RIR, or delete it.
struct SetEditSheet: View {
    @Bindable var set: SetLog
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var kg = ""
    @State private var reps = ""

    var body: some View {
        NavigationStack {
            Form {
                Section(set.exercise) {
                    HStack {
                        Text("Peso")
                        Spacer()
                        TextField("kg", text: $kg).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 90)
                        Text("kg").foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("Ripetizioni")
                        Spacer()
                        TextField("rip.", text: $reps).keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(width: 90)
                    }
                    Stepper("RIR \(set.rir)", value: $set.rir, in: 0...5)
                    Stepper("Mezze ripetizioni: \(set.partials)", value: $set.partials, in: 0...20)
                }
                Section {
                    Button("Elimina questa serie", role: .destructive) {
                        AutoSets.shared.deleted(set)
                        context.delete(set)
                        WatchLink.shared.refresh()
                        dismiss()
                    }
                }
            }
            .steelList()
            .navigationTitle("Correggi serie \(set.index)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Salva") {
                        if let value = kg.italianDouble { set.kg = value }
                        if let value = Int(reps), value > 0 { set.reps = value }
                        AutoSets.shared.edited(set)
                        WatchLink.shared.refresh()
                        dismiss()
                    }
                }
            }
            .onAppear { kg = set.kg.it(1); reps = String(set.reps) }
        }
    }
}

/// Every logged set by day: tap to correct, swipe to delete, or delete a whole day.
struct SetHistoryView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \SetLog.createdAt, order: .reverse) private var logs: [SetLog]
    @State private var editing: SetLog?
    @State private var deletingDay: String?

    private var days: [String] {
        var seen = Set<String>()
        return logs.map(\.day).filter { seen.insert($0).inserted }
    }

    var body: some View {
        NavigationStack {
            List {
                if logs.isEmpty {
                    Text("Nessuna serie registrata.").foregroundStyle(.secondary)
                }
                ForEach(days, id: \.self) { day in
                    Section {
                        let sets = logs.filter { $0.day == day }.sorted { ($0.exercise, $0.index) < ($1.exercise, $1.index) }
                        ForEach(sets) { set in
                            Button { editing = set } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(set.exercise).font(.subheadline.weight(.semibold))
                                        Text("Serie \(set.index)").font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text("\(set.kg.it(1)) kg × \(set.reps) · RIR \(set.rir)").font(.subheadline.monospacedDigit())
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        .onDelete { offsets in offsets.map { sets[$0] }.forEach(context.delete) }
                    } header: {
                        HStack {
                            Text(DayId.label(day))
                            Spacer()
                            Button("Elimina giorno", role: .destructive) { deletingDay = day }.font(.caption)
                        }
                    }
                }
            }
            .steelList()
            .navigationTitle("Storico serie")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fine") { dismiss() } } }
            .sheet(item: $editing) { set in SetEditSheet(set: set).presentationDetents([.medium]) }
            .confirmationDialog("Eliminare tutte le serie di questo giorno?", isPresented: Binding(get: { deletingDay != nil }, set: { if !$0 { deletingDay = nil } }), titleVisibility: .visible) {
                Button("Elimina tutte", role: .destructive) {
                    logs.filter { $0.day == deletingDay }.forEach(context.delete)
                    deletingDay = nil
                }
            }
        }
    }
}

