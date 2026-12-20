import PhotosUI
import SwiftData
import SwiftUI

/// Profilo → Anello e occhiali: pair the ring, choose who counts, test sets, precision, history, meal photos.
struct SensorsView: View {
    @ObservedObject private var ring = ColmiRing.shared
    @ObservedObject private var store = SensorStore.shared
    @ObservedObject private var inbox = MealInbox.shared
    @State private var sources = AutoSets.chosen
    @AppStorage("sensors.speak") private var speak = false
    @AppStorage("glasses.automatic") private var automatic = false
    @State private var album = MealInbox.album ?? ""
    @State private var albums: [AlbumPhotoSource.Album] = []
    @State private var photosDenied = false
    @State private var picked: [PhotosPickerItem] = []

    var body: some View {
        List {
            Section {
                toggle(.anello, "Conta con l'anello").disabled(ring.paired == nil)
                toggle(.iphone, "Conta con l'iPhone (tasca, fascia o pacco pesi)")
                Toggle("Dimmi le ripetizioni a voce", isOn: $speak)
            } header: { Text("Conteggio automatico") } footer: {
                Text("Apri la seduta e inizia: le serie finiscono da sole nella scheda, quelle incerte con un \"?\" da confermare. Con l'iPhone lo schermo resta acceso, perché iOS ferma il sensore quando si blocca.")
            }
            ringSection
            Section {
                NavigationLink { SetTrialView() } label: { Label("Prova una serie", systemImage: "stopwatch") }
                NavigationLink { AccuracyView() } label: { Label("Quanto è preciso", systemImage: "target") }
                NavigationLink { PlannedVsDoneView() } label: { Label("Previsto e fatto", systemImage: "list.bullet.rectangle") }
                NavigationLink { SensorDemoView() } label: { Label("Prova senza dispositivi", systemImage: "play.rectangle") }
                if !MotionRecorder.files.isEmpty {
                    ShareLink(items: MotionRecorder.files) { Label("Esporta le registrazioni", systemImage: "square.and.arrow.up") }
                }
            } header: { Text("Prove e dati") } footer: {
                Text("Le registrazioni sono file CSV e restano su questo iPhone finché non le esporti tu.")
            }
            glassesSection
        }
        .navigationTitle("Anello e occhiali")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if ring.paired != nil { ring.connect() } }
    }

    private func toggle(_ kind: SourceKind, _ title: String) -> some View {
        Toggle(title, isOn: Binding(get: { sources.contains(kind) }, set: { on in
            sources.removeAll { $0 == kind }
            if on { sources.append(kind) }
            AutoSets.chosen = sources
        }))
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
                Button("Dimentica l'anello", role: .destructive) {
                    ring.forget()
                    sources.removeAll { $0 == .anello }
                    AutoSets.chosen = sources
                }
            }
        } header: { Text("Anello Colmi") } footer: {
            Text("Collegamento diretto, senza app né account del produttore. Prima scollegalo da QRing. Battito, SpO₂ e sonno sono indicativi: non sono misure mediche e le calorie continuano a usare Apple Salute. Con bilanciere e manubri pesanti toglilo: può ferire il dito e rompersi.")
        }
    }

    private var glassesSection: some View {
        Section {
            if albums.isEmpty {
                Button { Task { await loadAlbums() } } label: { Label("Scegli l'album delle foto", systemImage: "photo.on.rectangle") }
            } else {
                Picker("Album", selection: $album) {
                    Text("Nessuno").tag("")
                    ForEach(albums) { Text("\($0.title) (\($0.count))").tag($0.id) }
                }
                .onChange(of: album) { _, id in
                    MealInbox.album = id.isEmpty ? nil : id
                    Task { await inbox.refresh() }
                }
            }
            if photosDenied { Text("Foto non consentite: Impostazioni → Tempra → Foto.").foregroundStyle(.orange) }
            PhotosPicker(selection: $picked, maxSelectionCount: 10, matching: .images) { Label("Aggiungi foto a mano", systemImage: "plus") }
                .onChange(of: picked) { _, items in Task { await add(items) } }
            Toggle("Aggiungi da solo al diario", isOn: $automatic)
            NavigationLink { MealInboxView(inbox: inbox) } label: { LabeledContent("Foto in attesa", value: "\(inbox.pending.count)") }
        } header: { Text("Occhiali DPVR") } footer: {
            Text("L'app degli occhiali salva le foto in un album dell'iPhone: Tempra prende quelle nuove, scarta da sola quelle senza cibo e riconosce le altre con l'AI scelta in Profilo. Senza rete aspettano qui.")
        }
    }

    private func loadAlbums() async {
        guard await AlbumPhotoSource.allowed() else {
            photosDenied = true
            return
        }
        albums = AlbumPhotoSource.albums()
        if album.isEmpty, let likely = albums.first(where: \.likely) { album = likely.id }
    }

    private func add(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        var photos: [IncomingPhoto] = []
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self) {
                photos.append(IncomingPhoto(key: MealInbox.key(of: data), takenAt: .now, data: data))
            }
        }
        picked = []
        inbox.add(photos, from: "Libreria")
        await inbox.process()
    }
}

/// Records one set whose reps the user declares: the only way to know how precise the count is on this body, with this
/// device. docs/SENSORI-CALIBRAZIONE.md has the whole procedure.
@MainActor
final class SetTrial: ObservableObject {
    enum Phase: Equatable { case ready, recording, done(found: Int, delimited: Int) }
    @Published private(set) var phase = Phase.ready
    @Published private(set) var problem: String?
    @Published private(set) var seconds = 0
    private var samples: [MotionSample] = []
    private var source: MotionSource?
    private var startedAt = Date.now
    private var recorder: MotionRecorder?

    func start(_ source: MotionSource, exercise: String) {
        samples = []
        seconds = 0
        startedAt = .now
        self.source = source
        let slug = FoodDatabase.normalize(exercise).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: "-")
        recorder = MotionRecorder(name: "prova-\(startedAt.formatted(.iso8601.timeSeparator(.omitted)))-\(slug)")
        source.onProblem = { [weak self] text in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.problem = text
            }
        }
        source.onSamples = { [weak self] new in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.samples += new
                self.recorder?.add(new)
                self.seconds = Int((self.samples.last?.t ?? 0) - (self.samples.first?.t ?? 0))
            }
        }
        phase = .recording
        source.start()
    }

    func stop(exercise: String, declared: Int, mode: String) {
        guard let source else { return }
        let store = SensorStore.shared
        source.stop()
        source.onSamples = nil
        source.onProblem = nil
        var engine = RepEngine()
        let sets = engine.add(samples) + engine.finish()
        let best = sets.max { $0.reps < $1.reps }
        let delimited = RepEngine.count(samples)?.reps ?? 0
        let session = SensorSession(day: DayId.today, source: source.kind, startedAt: startedAt)
        session.endedAt = .now
        session.exercise = exercise
        session.mode = mode
        session.declaredReps = declared
        session.countedReps = best?.reps ?? 0
        session.samples = samples.count
        session.hz = recorder?.hz ?? 0
        session.file = recorder?.url.lastPathComponent ?? ""
        store.context.insert(session)
        recorder?.close(source: source.name, exercise: exercise, startedAt: startedAt,
                        labels: [["esercizio": exercise, "ripetizioni": declared, "modo": mode, "contate": best?.reps ?? 0, "contate_delimitata": delimited]])
        store.save()
        if let best { store.learn(origin: session.uid, exercise: exercise, source: source.kind, counted: best.reps, actual: declared) }
        self.source = nil
        phase = .done(found: best?.reps ?? 0, delimited: delimited)
    }

    func again() { phase = .ready }
}

struct SetTrialView: View {
    @StateObject private var trial = SetTrial()
    @State private var exercise = ""
    @State private var reps = 10
    @State private var mode = "normale"
    @State private var kind = SourceKind.iphone
    @ObservedObject private var auto = AutoSets.shared

    private var names: [String] {
        var seen = Set<String>()
        return WorkoutPlan.days.flatMap { $0.blocks.flatMap { $0.exercises.map { ExerciseSwaps.resolved($0).name } } }.filter { seen.insert($0).inserted }
    }

    var body: some View {
        Form {
            if auto.running {
                Text("C'è una seduta in corso: finiscila prima di fare le prove.").foregroundStyle(.orange)
            }
            Section("Cosa stai per fare") {
                Picker("Esercizio", selection: $exercise) { ForEach(names, id: \.self) { Text($0).tag($0) } }
                Picker("Ripetizioni", selection: $reps) { ForEach([5, 8, 10, 12, 15], id: \.self) { Text("\($0)").tag($0) } }.pickerStyle(.segmented)
                Picker("Ritmo", selection: $mode) { ForEach(["normale", "lento", "con pause"], id: \.self) { Text($0).tag($0) } }.pickerStyle(.segmented)
                Picker("Dispositivo", selection: $kind) {
                    Text("iPhone").tag(SourceKind.iphone)
                    if ColmiRing.shared.paired != nil { Text("Anello").tag(SourceKind.anello) }
                }
            }
            Section {
                switch trial.phase {
                case .ready:
                    Button { trial.start(kind == .anello ? ColmiRing.shared : PhoneMotionSource(), exercise: exercise) } label: {
                        Label("Inizia a registrare", systemImage: "record.circle").frame(maxWidth: .infinity)
                    }
                    .disabled(exercise.isEmpty || auto.running)
                case .recording:
                    if let problem = trial.problem { Text(problem).foregroundStyle(.orange) }
                    LabeledContent("Registro", value: "\(trial.seconds) s")
                    Button { trial.stop(exercise: exercise, declared: reps, mode: mode) } label: {
                        Label("Fine", systemImage: "stop.circle").frame(maxWidth: .infinity)
                    }
                case let .done(found, delimited):
                    LabeledContent("Fatte", value: "\(reps)")
                    LabeledContent("Contate da solo", value: found == 0 ? "serie non vista" : "\(found)")
                    LabeledContent("Contate sapendo inizio e fine", value: "\(delimited)")
                    Button("Un'altra serie") { trial.again() }
                }
            } footer: {
                Text("Premi Inizia, resta fermo 5 secondi, fai la serie contando a voce, resta fermo altri 5 secondi e premi Fine. Se le ripetizioni vere sono state altre, cambiale sopra prima di premere Fine.")
            }
        }
        .navigationTitle("Prova una serie")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if exercise.isEmpty { exercise = names.first ?? "" }
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear { if !auto.running { UIApplication.shared.isIdleTimerDisabled = false } }
    }
}

/// Numbers measured on this phone, not promises: only sets the user declared or checked.
struct AccuracyView: View {
    @ObservedObject private var store = SensorStore.shared

    var body: some View {
        List {
            ForEach([SourceKind.anello, .iphone, .fotocamera]) { kind in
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
