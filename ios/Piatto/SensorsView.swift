import SwiftData
import SwiftUI

/// Profilo → Conta le ripetizioni: the watch counts; here its precision, the history and the ring's own readings.
struct SensorsView: View {
    @ObservedObject private var ring = ColmiRing.shared
    @ObservedObject private var store = SensorStore.shared
    @ObservedObject private var watch = WatchLink.shared

    var body: some View {
        List {
            Section {
                Label(watch.installed ? "Apple Watch pronto" : "Tempra non è sull'Apple Watch", systemImage: "applewatch.radiowaves.left.and.right")
            } header: { Text("Conta l'Apple Watch") } footer: {
                Text("Sull'orologio premi Inizia, fai la serie, premi Fine: arriva qui da sola. L'iPhone puoi lasciarlo nello zaino.")
            }
            ringSection
            Section {
                NavigationLink { AccuracyView() } label: { Label("Quanto è preciso", systemImage: "target") }
                NavigationLink { PlannedVsDoneView() } label: { Label("Previsto e fatto", systemImage: "list.bullet.rectangle") }
                NavigationLink { SensorDemoView() } label: { Label("Prova senza dispositivi", systemImage: "play.rectangle") }
                if !MotionRecorder.files.isEmpty {
                    ShareLink(items: MotionRecorder.files) { Label("Esporta le registrazioni", systemImage: "square.and.arrow.up") }
                }
            } header: { Text("Prove e dati") } footer: {
                Text("Le registrazioni sono file CSV e restano su questo iPhone finché non le esporti tu.")
            }
        }
        .navigationTitle("Conta le ripetizioni")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if ring.paired != nil { ring.connect() } }
    }

    @ViewBuilder private var ringSection: some View {
        Section {
            if ring.paired == nil {
                Button { ring.scan() } label: { Label(ring.state == .cerco ? "Cerco…" : "Cerca l'anello", systemImage: "dot.radiowaves.left.and.right") }
                ForEach(ring.found) { f in
                    Button { ring.choose(f) } label: { LabeledContent(f.name, value: "\(f.rssi) dBm") }
                }
                if ring.state == .bluetoothNegato { Text("Bluetooth non consentito: Impostazioni → Tempra → Bluetooth.").foregroundStyle(.orange) }
                if ring.state == .bluetoothSpento { Text("Il Bluetooth dell'iPhone è spento.").foregroundStyle(.orange) }
            } else {
                LabeledContent(ring.name, value: ring.state == .collegato ? "collegato" : "lo cerco…")
                if let battery = ring.battery { LabeledContent("Batteria", value: "\(battery)%\(ring.charging ? " in carica" : "")") }
                if !ring.hardware.isEmpty { LabeledContent("Versione", value: "\(ring.hardware) · \(ring.firmware)") }
                if let device = store.fetch(where: #Predicate<SensorDevice> { $0.measuredHz > 0 }).first {
                    LabeledContent("Accelerometro", value: "\(device.measuredHz.it(1)) al secondo")
                    Text(RingProtocol.verdict(hz: device.measuredHz)).font(.caption).foregroundStyle(.secondary)
                }
                if let v = ring.heartRate { LabeledContent("Battito", value: "\(v) bpm") }
                if let v = ring.spo2 { LabeledContent("SpO₂", value: "\(v)%") }
                if let v = ring.steps { LabeledContent("Passi di oggi", value: "\(v)") }
                if let n = ring.lastNight { LabeledContent("Sonno", value: "\(n.asleep / 60) h \(n.asleep % 60) min") }
                Button("Leggi adesso battito, SpO₂, passi e sonno") { ring.readHealth() }.disabled(ring.state != .collegato)
                Button("Fai lampeggiare l'anello") { ring.blink() }.disabled(ring.state != .collegato)
                Button("Dimentica l'anello", role: .destructive) { ring.forget() }
            }
        } header: { Text("Anello Colmi") } footer: {
            Text("Collegamento diretto, senza app né account del produttore. Prima scollegalo da QRing. Battito, SpO₂ e sonno sono indicativi: non sono misure mediche e le calorie continuano a usare Apple Salute. Non conta le ripetizioni.")
        }
    }
}

/// Numbers measured on this phone, not promises: only sets the user declared or checked.
struct AccuracyView: View {
    @ObservedObject private var store = SensorStore.shared

    var body: some View {
        List {
            ForEach([SourceKind.orologio, .anello, .iphone, .fotocamera]) { kind in
                let rows = store.accuracy(source: kind), missed = lost(kind)
                if !rows.isEmpty || missed > 0 {
                    Section {
                        ForEach(rows, id: \.exercise) { r in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(r.exercise).font(.subheadline.weight(.semibold))
                                    Spacer()
                                    Text(r.reliable ? "affidabile" : r.sets < 20 ? "\(r.sets) serie su 20" : "da controllare")
                                        .font(.caption2).foregroundStyle(r.reliable ? Theme.accent : .orange)
                                }
                                Text("esatte \(percent(r.exact, r.sets)) · entro 1 \(percent(r.withinOne, r.sets)) · errore medio \(r.meanError.it(2)) · massimo \(r.maxError)")
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                        if missed > 0 { Text("Serie di prova non viste: \(missed)").font(.caption).foregroundStyle(.orange) }
                    } header: { Text(kind.title) }
                }
            }
            Section {} footer: {
                Text("Un esercizio diventa \"affidabile\" con almeno 20 serie controllate, il 95% entro una ripetizione e nessun errore oltre 2. Fino ad allora ogni serie resta da confermare.")
            }
        }
        .navigationTitle("Quanto è preciso")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func percent(_ n: Int, _ of: Int) -> String { "\((Double(n) / Double(max(1, of)) * 100).it())%" }

    private func lost(_ kind: SourceKind) -> Int {
        let raw = kind.rawValue
        return store.fetch(where: #Predicate<SensorSession> { $0.sourceRaw == raw && $0.declaredReps > 0 && $0.countedReps == 0 }).count
    }
}

/// What the plan asked for and what was done, day by day.
struct PlannedVsDoneView: View {
    @ObservedObject private var store = SensorStore.shared
    @Query(sort: \SetLog.createdAt) private var logs: [SetLog]

    var body: some View {
        let plans = Dictionary(grouping: store.fetch(SetPlan.self), by: \.day)
        List {
            if plans.isEmpty { Text("Qui trovi le prossime sedute fatte con il conteggio automatico.").foregroundStyle(.secondary) }
            ForEach(plans.keys.sorted(by: >), id: \.self) { day in
                Section(DayId.label(day)) {
                    ForEach(plans[day] ?? [], id: \.exercise) { plan in row(plan) }
                }
            }
        }
        .navigationTitle("Previsto e fatto")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ plan: SetPlan) -> some View {
        let sets = logs.filter { $0.day == plan.day && $0.exercise == plan.exercise }
        let rests = store.detected(on: plan.day).filter { $0.exercise == plan.exercise && $0.restBefore > 0 }.map(\.restBefore)
        let done = sets.map { "\($0.reps)×\($0.kg.it(1))" }.joined(separator: "  ")
        return VStack(alignment: .leading, spacing: 3) {
            Text(plan.exercise).font(.subheadline.weight(.semibold))
            Text("Previsto: \(plan.sets) × \(plan.minReps)–\(plan.maxReps) a \(plan.kg.it(1)) kg, recupero \(plan.rest) s").font(.caption).foregroundStyle(.secondary)
            Text(sets.isEmpty ? "Non fatto" : "Fatto: \(done)").font(.caption.monospacedDigit()).foregroundStyle(sets.count >= plan.sets ? Theme.accent : .orange)
            if !rests.isEmpty { Text("Recupero reale medio: \((rests.reduce(0, +) / Double(rests.count)).it()) s").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

/// The whole path with a simulated wrist and simulated glasses, ten times faster. It writes in memory only: the real
/// plan and the real diary are not touched.
struct SensorDemoView: View {
    @StateObject private var demo = SensorDemo()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Un polso simulato fa le prime serie della tua scheda, dieci volte più veloce. Non scrive niente nella scheda vera e non dice quanto è preciso l'anello vero.")
                    .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                DemoSets(auto: demo.auto, store: demo.auto.store) { demo.start() }
                MealInboxViewDemo(inbox: demo.inbox, store: demo.inbox.store)
            }
            .padding(16)
        }
        .background(AppBackground())
        .navigationTitle("Prova senza dispositivi")
        .navigationBarTitleDisplayMode(.inline)
        .modelContainer(demo.container)
        .onDisappear { demo.auto.end() }
    }
}

private struct DemoSets: View {
    @ObservedObject var auto: AutoSets
    @ObservedObject var store: SensorStore
    var start: () -> Void

    var body: some View {
        let sets = store.fetch(sort: [SortDescriptor(\DetectedSet.startedAt)]).filter { $0.status != .eliminata }
        if !auto.running {
            Button(action: start) { Label("Avvia la prova", systemImage: "play.fill").frame(maxWidth: .infinity) }
                .glassProminentButton().accessibilityIdentifier("sensor-demo-start")
        }
        AutoSetsCard(auto: auto)
        if !sets.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Scritte nella scheda di prova").font(.headline)
                ForEach(sets, id: \.uid) { set in
                    HStack {
                        Text("\(set.exercise) · \(set.index)ª").font(.subheadline)
                        Spacer()
                        Text("\(set.reps) × \(set.kg.it(1)) kg").font(.subheadline.monospacedDigit())
                        ConfidenceBadge(set: set)
                    }
                }
            }
            .padding(14)
            .glassCard(18)
        }
    }
}

private struct MealInboxViewDemo: View {
    @ObservedObject var inbox: MealInbox
    @ObservedObject var store: SensorStore
    @State private var showing = false

    var body: some View {
        Button {
            Task {
                let photos = try? await MockGlasses(shots: [.now]).photos(after: .distantPast)
                inbox.add(photos ?? [], from: "Occhiali simulati")
                await inbox.process()
                showing = true
            }
        } label: { Label("Scatta con gli occhiali simulati", systemImage: "eyeglasses").frame(maxWidth: .infinity) }
            .glassButton()
            .sheet(isPresented: $showing) { MealInboxView(inbox: inbox) }
    }
}

@MainActor
private final class SensorDemo: ObservableObject {
    let container: ModelContainer
    let auto: AutoSets
    let inbox: MealInbox

    init() {
        // an empty in-memory store of a valid schema always opens
        container = try! ModelContainer(for: FoodEntry.self, WeightEntry.self, SavedMeal.self, CustomFood.self, SetLog.self, DayInfo.self,
                                        configurations: ModelConfiguration("prova", isStoredInMemoryOnly: true))
        auto = AutoSets(store: SensorStore(inMemory: true))
        inbox = MealInbox(store: SensorStore(inMemory: true), real: false, recognise: { image in try await MockGlasses.recognise(image) })
    }

    func start() {
        guard let day = WorkoutPlan.days.first ?? WorkoutPlan.nomoredietDays.first else { return }
        let start = Date.now, speed = 10.0
        auto.clock = { start.addingTimeInterval(Date.now.timeIntervalSince(start) * speed) }
        let sets = [SimulatedMotionSource.PlannedSet(reps: 10), .init(reps: 8, seconds: 3.5, tilt: 1.2), .init(reps: 9), .init(reps: 12, seconds: 2.5, tilt: 1.2)]
        auto.begin(day, phase: Progression.phase(), context: container.mainContext, sources: [SimulatedMotionSource(sets: sets, speed: speed)], rewards: false)
    }
}
