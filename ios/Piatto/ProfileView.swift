import SwiftData
import SwiftUI

struct ProfileTab: View {
    @EnvironmentObject private var store: ProfileStore
    @EnvironmentObject private var app: AppState
    @Environment(\.modelContext) private var context
    @ObservedObject private var ai = AIGuard.shared
    @ObservedObject private var updates = UpdateChecker.shared
    /// Not `[Page]`: the pages open others of their own (Prova una serie, Foto da controllare…), and SwiftUI stops the
    /// app when it finds them in a path made of one type.
    @State private var path = NavigationPath()

    enum Page: String, Hashable { case me, diet, ai, glasses, health, sensors, gym, app }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(spacing: 16) {
                    summary
                    group([
                        (.me, "I miei dati", "Età, altezza, peso e obiettivo", "person.fill", ""),
                        (.diet, "Dieta e calorie", store.profile.diet.title, "fork.knife", ""),
                    ])
                    group([
                        (.ai, "AI e crediti", FoodAI.hasKey ? "Spesa del mese \(ai.monthCost.it(2)) $" : "Da collegare", "sparkles", ""),
                        (.glasses, "Occhiali smart", GlassesSignature.saved == nil ? "Collega i DPVR in un minuto" : "Collegati", "eyeglasses", ""),
                        (.health, "Salute e Apple Watch", "Passi, battito, sonno e peso", "applewatch", ""),
                        (.sensors, "Conta le ripetizioni", "Con l'anello o con l'iPhone", "waveform.path", "in prova"),
                    ])
                    group([
                        (.gym, "Palestra", GymMonitor.shared.gym?.name ?? "Non impostata", "mappin.and.ellipse", ""),
                        (.app, "App e aggiornamenti", "Versione \(UpdateChecker.currentVersion)", "gearshape.fill", updates.available == nil ? "" : "nuova"),
                    ])
                    Text("I dati restano su questo iPhone. I valori nutrizionali sono stime: non sostituiscono un medico o un nutrizionista.")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 24)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 32)
            }
            .background(AppBackground(heat: 0.5))
            .pageTitle(store.profile.name.isEmpty ? "Profilo" : store.profile.name)
            .navigationDestination(for: Page.self) { page in
                Group {
                    switch page {
                    case .me: Form { ProfileFields(profile: $store.profile) }.navigationTitle("I miei dati")
                    case .diet: DietView()
                    case .ai: AISettingsView()
                    case .glasses: GlassesView()
                    case .health: HealthSettingsView()
                    case .sensors: SensorsView()
                    case .gym: GymSettingsView()
                    case .app: AppSettingsView()
                    }
                }
                .scrollContentBackground(.hidden)
                .background(AppBackground(heat: 0.5))
                .navigationBarTitleDisplayMode(.inline)
            }
            .onChange(of: store.profile) { _, _ in Sync.afterFoodChange(context: context, day: DayId.today) }
            #if DEBUG
            .onAppear { if let page = UITestSupport.value("-page").flatMap(Page.init) { path = NavigationPath([page]) } }
            #endif
        }
    }

    private var summary: some View {
        let p = store.profile
        return HStack(alignment: .top, spacing: 12) {
            figure(p.weightKg.it(1), "kg adesso")
            figure(p.targetKg.it(1), "kg obiettivo")
            figure(Nutrition.dailyTarget(p).it(), "kcal al giorno")
        }
        .padding(18)
        .glassCard(22, hero: true)
    }

    private func figure(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.display(23)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func group(_ rows: [(Page, String, String, String, String)]) -> some View {
        VStack(spacing: 0) {
            ForEach(rows, id: \.0) { page, title, subtitle, icon, badge in
                Button { path = NavigationPath([page]) } label: { MenuRow(title: title, subtitle: subtitle, icon: icon, badge: badge) }
                    .buttonStyle(PressStyle())
                    .accessibilityIdentifier("profile-\(page.rawValue)")
                if page != rows.last?.0 { Divider().padding(.leading, 60) }
            }
        }
        .padding(.vertical, 4)
        .glassCard(18)
    }
}

struct DietView: View {
    @EnvironmentObject private var store: ProfileStore
    @State private var manualText = ""

    var body: some View {
        Form {
            Section {
                Picker("Tipo di dieta", selection: $store.profile.diet) {
                    ForEach(Profile.Diet.allCases) { Text($0.title).tag($0) }
                }
                Text(store.profile.diet.summary).font(.footnote).foregroundStyle(.secondary)
                WeekdayPicker(selection: $store.profile.trainingWeekdaySet)
            } header: { Text("Dieta e giorni di allenamento") } footer: {
                Text("Se ti alleni in un altro giorno, l'app lo capisce quando registri una serie.")
            }
            Section {
                let train = Nutrition.goals(store.profile, kind: .training)
                let rest = Nutrition.goals(store.profile, kind: .rest)
                LabeledContent("Mantenimento", value: "\(Nutrition.maintenance(store.profile).it()) kcal")
                LabeledContent("Obiettivo medio", value: "\(Nutrition.dailyTarget(store.profile).it()) kcal")
                LabeledContent("Giorno di allenamento", value: "\(train.kcal.it()) kcal, \(train.carbs.it()) g di carboidrati")
                LabeledContent("Giorno di riposo", value: "\(rest.kcal.it()) kcal, \(rest.carbs.it()) g di carboidrati")
                LabeledContent("Ogni giorno", value: "\(train.protein.it()) g di proteine, \(train.fat.it()) g di grassi")
                HStack {
                    TextField("Calorie fisse (facoltativo)", text: $manualText).keyboardType(.numberPad)
                    if store.profile.manualKcal != nil {
                        Button("Usa il calcolo") { store.profile.manualKcal = nil; manualText = "" }.font(.caption)
                    }
                }
                .onChange(of: manualText) { _, t in store.profile.manualKcal = t.isEmpty ? nil : t.italianDouble }
            } header: { Text("Obiettivi") } footer: {
                Text("Più carboidrati quando ti alleni, meno quando riposi, con la stessa media settimanale. Dopo 2 settimane di dati il mantenimento si adatta da solo.")
            }
        }
        .navigationTitle("Dieta e calorie")
        .onAppear { manualText = store.profile.manualKcal.map { String(Int($0)) } ?? "" }
    }
}

/// The Claude key, how much it is costing, and the quickest way to add credit.
struct AISettingsView: View {
    @ObservedObject private var ai = AIGuard.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var apiKey = ""
    @State private var hasKey = FoodAI.hasKey
    @State private var status: String?
    /// Waiting to come back from the Anthropic console with a key copied: it is picked up and checked by itself.
    @State private var waiting = false

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(ai.monthCost.it(2)) $").font(.display(32)).monospacedDigit()
                        Text("di \(ai.settings.monthlyBudgetUSD.it(0)) $ questo mese").font(.subheadline).foregroundStyle(.secondary)
                    }
                    HeatBar(value: ai.monthCost / max(ai.settings.monthlyBudgetUSD, 0.01))
                    Link(destination: CreditLink.anthropic) { Label("Ricarica i crediti", systemImage: "creditcard").frame(maxWidth: .infinity) }
                        .glassProminentButton()
                        .accessibilityIdentifier("ai-credits")
                }
                .padding(.vertical, 6)
            } footer: {
                Text("Si apre la pagina Billing del tuo account Anthropic: tocca \"Buy credits\". Con un uso normale 5 $ durano mesi.")
            }
            Section {
                if hasKey {
                    Label("Claude è collegato", systemImage: "checkmark.seal.fill").foregroundStyle(Theme.accent)
                    Button("Prova la chiave") { check(Keychain.read() ?? "", save: false) }
                    Button("Rimuovi la chiave", role: .destructive) { Keychain.delete(); hasKey = false; status = nil }
                } else {
                    Button {
                        waiting = true
                        UIApplication.shared.open(URL(string: "https://platform.claude.com/settings/keys")!)
                    } label: { Label("Crea la chiave su Anthropic", systemImage: "person.badge.key.fill") }
                    Text("Entra, crea una chiave e copiala: tornando qui si collega da sola.").font(.footnote).foregroundStyle(.secondary)
                    SecureField("Oppure incollala qui (sk-ant-…)", text: $apiKey).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Salva la chiave") { check(apiKey, save: true) }.disabled(!apiKey.hasPrefix("sk-ant-"))
                }
                if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
            } header: { Text("Claude") } footer: {
                Text("Capisce quello che scrivi e detti, legge le foto dei pasti e fa da coach. La chiave resta nel portachiavi dell'iPhone.")
            }
            Section {
                Toggle("Analisi AI attiva", isOn: $ai.settings.enabled)
                Stepper("Limite al mese: \(ai.settings.monthlyBudgetUSD.it(0)) $", value: $ai.settings.monthlyBudgetUSD, in: 1...AIGuard.maxMonthlyBudgetCeiling, step: 1)
                Stepper("Al massimo \(ai.settings.dailyMaxCalls) analisi al giorno", value: $ai.settings.dailyMaxCalls, in: 1...AIGuard.maxDailyCallsCeiling)
                LabeledContent("Analisi di oggi", value: "\(ai.callsToday)")
                if !ai.calls.isEmpty {
                    DisclosureGroup("Ultime analisi") {
                        ForEach(ai.calls.suffix(10).reversed()) { call in
                            LabeledContent(call.date.formatted(date: .abbreviated, time: .shortened), value: "\(call.outcome), \(call.costUSD.it(3)) $").font(.caption)
                        }
                    }
                }
            } header: { Text("Limiti di spesa") } footer: {
                Text("Oltre il limite l'app si ferma e te lo dice. All'80% ricevi una notifica.")
            }
            JevSection()
        }
        .navigationTitle("AI e crediti")
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, waiting, UIPasteboard.general.hasStrings,
                  let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), text.hasPrefix("sk-ant-") else { return }
            waiting = false
            check(text, save: true)
        }
    }

    private func check(_ key: String, save: Bool) {
        status = "Controllo…"
        Task {
            let result = await FoodAI.test(key: key)
            status = result
            if save, result.hasSuffix("✓") { Keychain.save(key); hasKey = true; apiKey = "" }
        }
    }
}

struct HealthSettingsView: View {
    @ObservedObject private var watch = WatchLink.shared
    @EnvironmentObject private var store: ProfileStore
    @Environment(\.modelContext) private var context

    var body: some View {
        Form {
            Section {
                Toggle("Usa Apple Salute", isOn: $store.profile.useHealth)
                    .onChange(of: store.profile.useHealth) { _, on in if on { Sync.importHealth(context: context) } }
                if store.profile.useHealth { HealthStatusRow { Sync.syncHealth(context: context) } }
            } footer: {
                Text("L'Apple Watch non va configurato: quello che misura (passi, battito, sonno, calorie, allenamenti) arriva in Salute e da lì a Tempra. Il timer del recupero compare da solo sull'orologio.")
            }
            if watch.installed {
                Section { Label("Tempra è sull'orologio", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.accent) } footer: {
                    Text("La scheda arriva lì da sola. In palestra, per ogni esercizio, premi Inizia e poi Fine sull'orologio: conta solo in mezzo, fa partire il recupero e scrive le serie qui.")
                }
            }
        }
        .navigationTitle("Salute e Apple Watch")
    }
}

struct AppSettingsView: View {
    @EnvironmentObject private var store: ProfileStore
    @EnvironmentObject private var app: AppState
    @ObservedObject private var updates = UpdateChecker.shared
    @AppStorage("voice.on") private var voice = false
    @State private var checking = false
    @State private var dbUpdated = FoodStore.shared.updatedCount
    @State private var dbUpdating = false

    var body: some View {
        Form {
            Section {
                if let release = updates.available {
                    LabeledContent("Nuova versione", value: release.version)
                    if !release.notes.isEmpty { Text(release.notes).font(.footnote).foregroundStyle(.secondary) }
                    Button("Aggiorna") { updates.openSideStore() }
                } else {
                    LabeledContent("Versione", value: "\(UpdateChecker.currentVersion) (\(UpdateChecker.currentBuild))")
                }
                Button(checking ? "Controllo…" : "Controlla aggiornamenti") {
                    checking = true
                    Task { await updates.checkIfNeeded(force: true); checking = false }
                }
                .disabled(checking)
            } header: { Text("Aggiornamenti") } footer: {
                Text("Con Impactor scarica il nuovo file sul PC e installalo sopra questa versione: i dati restano.")
            }
            Section("Aspetto e suoni") {
                Toggle("Numeri più grandi", isOn: $store.profile.simpleMode)
                Toggle("Voce dell'app", isOn: $voice)
            }
            Section {
                if FoodStore.shared.isAvailable {
                    LabeledContent("Alimenti", value: FoodStore.shared.count.formatted())
                    LabeledContent("Aggiornati via internet", value: dbUpdated.formatted())
                    Button(dbUpdating ? "Aggiornamento in corso…" : "Aggiorna adesso") {
                        dbUpdating = true
                        Task {
                            await FoodUpdater.run()
                            dbUpdated = FoodStore.shared.updatedCount
                            dbUpdating = false
                        }
                    }
                    .disabled(dbUpdating)
                } else {
                    Text("Questa versione usa la tabella di base e la ricerca online.").font(.footnote).foregroundStyle(.secondary)
                }
            } header: { Text("Database degli alimenti") } footer: {
                Text("Prodotti da Open Food Facts (licenza ODbL) e alimenti generici da USDA FoodData Central. Si aggiorna da solo ogni 7 giorni.")
            }
            Section {
                Button { app.sheet = .debug } label: { Label("Pannello di debug", systemImage: "ladybug") }
            }
        }
        .navigationTitle("App e aggiornamenti")
    }
}

struct ProfileFields: View {
    @Binding var profile: Profile

    var body: some View {
        Section("Tu") {
            TextField("Nome", text: $profile.name)
            Picker("Sesso", selection: $profile.sex) {
                Text("Uomo").tag(Profile.Sex.uomo)
                Text("Donna").tag(Profile.Sex.donna)
            }
            Stepper("Età: \(profile.age) anni", value: $profile.age, in: 14...99)
            Stepper("Altezza: \(profile.heightCm.it()) cm", value: $profile.heightCm, in: 120...220)
            Stepper("Peso: \(profile.weightKg.it(1)) kg", value: $profile.weightKg, in: 35...250, step: 0.5)
            Stepper("Peso obiettivo: \(profile.targetKg.it(1)) kg", value: $profile.targetKg, in: 35...250, step: 0.5)
        }
        Section("Stile di vita") {
            Picker("Obiettivo", selection: $profile.goal) {
                ForEach(Profile.Goal.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            if profile.goal == .dimagrire {
                let plan = Nutrition.plan(profile)
                NavigationLink { WeightPlanView() } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Piano per arrivare a \(profile.targetKg.it(1)) kg").font(.subheadline.weight(.semibold))
                        Text(plan.date.map { "\(plan.daily.it()) kcal al giorno · traguardo \($0.formatted(.dateTime.day().month(.abbreviated).year().locale(Locale(identifier: "it_IT"))))" }
                             ?? "\(plan.daily.it()) kcal al giorno")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Picker("Attività", selection: $profile.activity) {
                ForEach(Profile.Activity.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Stepper("Allenamenti: \(profile.trainingDays) a settimana", value: $profile.trainingDays, in: 0...7)
            Toggle("Vegetariano", isOn: $profile.vegetarian)
        }
    }
}

/// First launch: a few questions, then straight into the app.
struct OnboardingView: View {
    @EnvironmentObject private var store: ProfileStore
    @Environment(\.modelContext) private var context

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Benvenuto in Tempra").font(.display(30))
                        Text("Rispondi a qualche domanda: calcolo calorie e macro per i giorni di allenamento e di riposo. Puoi cambiare tutto dopo in Profilo.")
                            .foregroundStyle(.secondary)
                    }
                    .listRowBackground(Color.clear)
                }
                Section {
                    HStack(spacing: 12) {
                        ForEach([Profile.Sex.uomo, .donna], id: \.self) { sex in
                            Button {
                                store.profile.sex = sex
                                PlanStore.shared.source = sex == .donna ? .nomorediet : PlanStore.shared.source
                            } label: {
                                VStack(spacing: 8) {
                                    MovementFigure(pattern: sex == .uomo ? "push_v" : "hip_thrust", size: 80, animated: store.profile.sex == sex)
                                    Text(sex == .uomo ? "Uomo" : "Donna").font(.headline)
                                }
                                .frame(maxWidth: .infinity).padding(.vertical, 10)
                                .background(store.profile.sex == sex ? Theme.accent.opacity(0.2) : Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
                                .overlay(RoundedRectangle(cornerRadius: 16).stroke(store.profile.sex == sex ? Theme.accent : .clear, lineWidth: 2))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .id(store.profile.sex)
                } header: { Text("Sei un uomo o una donna?") } footer: {
                    Text("Calorie, proteine, scheda di allenamento e animazioni si adattano. Puoi cambiarlo dopo in Profilo.")
                }
                ProfileFields(profile: $store.profile)
                Section {
                    Picker("Tipo di dieta", selection: $store.profile.diet) {
                        ForEach(Profile.Diet.allCases) { Text($0.title).tag($0) }
                    }
                    Text(store.profile.diet.summary).font(.footnote).foregroundStyle(.secondary)
                    WeekdayPicker(selection: $store.profile.trainingWeekdaySet)
                } header: { Text("Dieta e giorni di allenamento") } footer: {
                    Text("I giorni scelti sono giorni di allenamento per calorie, carboidrati e promemoria della creatina. Se ti alleni in un altro giorno, l'app lo capisce quando registri una serie.")
                }
                Section {
                    Button {
                        store.profile.onboarded = true
                        Sync.saveWeight(store.profile.weightKg, source: "profilo", context: context)
                        Reminders.configure(times: store.profile.reminderTimes, enabled: store.profile.reminders)
                        Sync.importHealth(context: context)
                    } label: {
                        Text("Inizia").font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .glassProminentButton()
                    .listRowBackground(Color.clear)
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppBackground(heat: 0.2))
        }
    }
}

/// Seven toggles, Monday first.
struct WeekdayPicker: View {
    @Binding var selection: Set<Int>
    private let days = [(2, "L"), (3, "M"), (4, "M"), (5, "G"), (6, "V"), (7, "S"), (1, "D")]
    private static let names = ["domenica", "lunedì", "martedì", "mercoledì", "giovedì", "venerdì", "sabato"]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(days, id: \.0) { day, letter in
                let on = selection.contains(day)
                Button {
                    if on { selection.remove(day) } else { selection.insert(day) }
                } label: {
                    Text(letter).font(.subheadline.bold())
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(on ? AnyShapeStyle(Theme.action) : AnyShapeStyle(Theme.background), in: Circle())
                        .foregroundStyle(on ? .white : .primary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Self.names[day - 1])
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}


/// Whether Apple Health is really connected, with the reason when it is not.
private struct HealthStatusRow: View {
    @ObservedObject private var cache = HealthCache.shared
    var connect: () -> Void

    private var connected: Bool { cache.status?.hasPrefix("Collegata") == true }

    /// Separate rows: buttons and links sharing one Form row all fire together on a tap.
    var body: some View {
        Group {
            VStack(alignment: .leading, spacing: 6) {
                Text(cache.status ?? "Non ancora letta")
                    .font(.footnote)
                    .foregroundStyle(connected ? Theme.accent : .orange)
                if let steps = cache.steps, connected {
                    Text("Oggi \(Int(steps).formatted()) passi").font(.footnote).foregroundStyle(.secondary)
                }
                if cache.status?.contains("entitlement") == true || cache.status?.contains("Comandi rapidi") == true {
                    Text("Per collegare Salute direttamente (passi e peso in automatico), installa Tempra con Impactor dal PC invece che con SideStore: mantiene il permesso di Salute anche con l'Apple ID gratuito. Poi qui premi \"Collega Apple Salute\" e scegli cosa condividere.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Button(connected ? "Sincronizza adesso" : "Collega Apple Salute") { connect() }
                .font(.footnote.weight(.semibold))
                .accessibilityIdentifier("health-connect")
            NavigationLink { HealthExportImportView() } label: {
                Text("Importa tutto da Salute (anche lo storico)").font(.footnote.weight(.semibold))
            }
            NavigationLink { HealthShortcutGuide() } label: {
                Text(connected ? "Collegamento con Comandi rapidi" : "Installata con SideStore? Collegala con Comandi rapidi")
                    .font(.footnote.weight(.semibold))
            }
        }
    }
}

/// How to bring Apple Health in through a Shortcuts automation (no HealthKit entitlement needed).
struct HealthShortcutGuide: View {
    private let fields: [(String, String)] = [
        ("Passi", "Tipo Passi, data Oggi"),
        ("Calorie attive / a riposo", "Energia attiva / Energia a riposo, data Oggi"),
        ("Distanza (km)", "Distanza camminata + corsa, data Oggi"),
        ("Minuti di esercizio", "Minuti di esercizio, data Oggi"),
        ("Piani saliti", "Piani saliti, data Oggi"),
        ("Peso / Grasso corporeo", "Peso / Percentuale di grasso corporeo, più recente prima, limite 1"),
        ("Battito medio", "Frequenza cardiaca, data Oggi (l'app fa la media)"),
        ("Battito a riposo", "Frequenza cardiaca a riposo, più recente prima, limite 1"),
        ("HRV (ms)", "Variabilità della frequenza cardiaca, data Oggi (l'app fa la media)"),
        ("VO2 max", "VO2 max, più recente prima, limite 1"),
        ("Ore di sonno", "Analisi del sonno, data Oggi → Ottieni dettagli: Durata (secondi, minuti o ore: l'app li converte)"),
    ]
    private let steps: [(String, String)] = [
        ("1", "Apri Comandi rapidi → Automazione → + → \"Ora del giorno\": scegli 22:00, Ogni giorno, e \"Esegui immediatamente\"."),
        ("2", "Aggiungi \"Trova campioni di Salute\": Tipo = Passi, Data di inizio = Oggi (non \"negli ultimi 7 giorni\")."),
        ("3", "Ripeti per Energia attiva ed Energia a riposo (data: oggi). Per il Peso: Tipo = Peso, ordina per data più recente, limite 1."),
        ("4", "Aggiungi l'azione di Tempra \"Invia dati Salute a Tempra\", tocca \"Mostra altro\", poi ogni campo (Passi, Calorie attive…) → Seleziona variabile → il suo \"Campioni di Salute\". Non serve \"Calcola statistiche\": l'app somma da sola."),
        ("5", "Chiama il comando \"Tempra Salute\" (va bene anche \"Invia dati Salute a Tempra\"): così i tasti Sincronizza dell'app lo avviano da soli. Tocca ▶︎ per provarlo: compare \"Ricevuto: … passi\"."),
        ("+", "Consiglio: crea una seconda automazione \"App → Tempra → Viene aperta\" con lo stesso comando, così i dati sono aggiornati ogni volta che apri l'app."),
    ]

    var body: some View {
        List {
            Section {
                Text("Le app installate con SideStore e un Apple ID gratuito non ricevono da Apple il permesso di leggere Salute. Comandi rapidi invece può leggerla: un'automazione passa a Tempra passi, calorie e peso di ogni giorno. I dati restano sull'iPhone.")
                    .font(.subheadline)
            }
            Section("Come si fa (5 minuti, una volta sola)") {
                ForEach(steps, id: \.0) { number, text in
                    HStack(alignment: .top, spacing: 12) {
                        Text(number).font(.headline).foregroundStyle(Theme.accent).frame(width: 22)
                        Text(text).font(.subheadline)
                    }
                }
            }
            Section {
                ForEach(fields, id: \.0) { field, how in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(field).font(.subheadline.weight(.semibold))
                        Text(how).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } header: { Text("Tutti i campi: cosa cercare con Trova campioni di Salute") }
            Section {
                Button("Apri Comandi rapidi") {
                    if let url = URL(string: "shortcuts://") { UIApplication.shared.open(url) }
                }
            } footer: {
                Text("Le calorie a riposo arrivano dall'Apple Watch: con 7 giorni di passi e calorie l'obiettivo calorico usa il tuo consumo reale.")
            }
        }
        .navigationTitle("Salute con Comandi rapidi")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Jev (TypeSafe): chooses the right database entry for each food and the meal it belongs to.
struct JevSection: View {
    @State private var ready = JevAI.isReady
    @State private var key = ""
    @State private var status: String?
    @State private var checking = false

    var body: some View {
        Section {
            if ready {
                Label("Jev collegato", systemImage: "checkmark.seal.fill").foregroundStyle(Theme.accent)
                Button("Scollega Jev", role: .destructive) { Keychain.delete(JevAI.keyService); ready = false; status = nil }
            } else {
                SecureField("Chiave TypeSafe", text: $key)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("jev-key")
                Button {
                    checking = true
                    status = "Controllo…"
                    Task {
                        let result = await JevAI.connect(key: key)
                        status = result.message
                        ready = result.ok
                        if result.ok { key = "" }
                        checking = false
                    }
                } label: { if checking { ProgressView() } else { Text("Collega Jev") } }
                .disabled(key.trimmingCharacters(in: .whitespaces).count < 10 || checking)
                Link("Crea la chiave su typesafe.ai", destination: JevAI.keyPage).font(.footnote)
            }
            if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
        } header: { Text("Jev · scelte precise sul cibo") } footer: {
            Text("Dopo che l'AI ha riconosciuto i cibi, Jev sceglie per ognuno la voce giusta tra la tabella di Tempra, il database Open Food Facts + USDA e, se serve, Open Food Facts online (crudo o cotto, marca, valori plausibili). Decide anche in quale pasto va un cibo quando non lo dici. Risponde in meno di un secondo; senza Jev l'app funziona come prima. Si paga a consumo su typesafe.ai; ai server di TypeSafe vanno solo i nomi dei cibi e dei candidati, mai le foto.")
        }
    }
}
