import AppIntents
import CoreBluetooth
import SwiftUI
import UserNotifications

/// Bluetooth protocol of the DPVR G6 (the "HeyCyan" family), measured on the real glasses on 28/12/2026: one picture
/// asked, announced after 2 s and read in 24 pages (24 KB, JPEG 384 × 288). Only battery, shot and picture: the commands
/// that reset or update the glasses are left out on purpose.
///
///     BC | command | length (2, little endian) | CRC-16/MODBUS of the content (2) | content
enum GlassesProtocol {
    static let service = CBUUID(string: "DE5BF728-D711-4E47-AF26-65E3012A5DC7")
    static let write = CBUUID(string: "DE5BF72A-D711-4E47-AF26-65E3012A5DC7")
    static let notify = CBUUID(string: "DE5BF729-D711-4E47-AF26-65E3012A5DC7")

    /// The Colmi rings have the same service: the name tells them apart.
    static func isGlasses(_ name: String?) -> Bool {
        guard let name = name?.lowercased() else { return false }
        return name.hasPrefix("dpvr") || name.contains("heycyan")
    }

    static func crc(_ content: [UInt8]) -> UInt16 {
        content.reduce(0xFFFF) { sum, byte in
            (0..<8).reduce(sum ^ UInt16(byte)) { c, _ in c & 1 == 1 ? (c >> 1) ^ 0xA001 : c >> 1 }
        }
    }

    static func packet(_ command: UInt8, _ content: [UInt8]) -> Data {
        let sum = crc(content)
        return Data([0xBC, command, UInt8(content.count & 0xFF), UInt8(content.count >> 8), UInt8(sum & 0xFF), UInt8(sum >> 8)] + content)
    }

    static let battery = packet(0x42, [1])
    static let shoot = packet(0x41, [2, 1, 6, 2, 2])
    static func page(_ n: Int) -> Data {
        let low = UInt8(n & 0xFF), high = UInt8((n >> 8) & 0xFF)
        return packet(0xFD, [1, low, high, low, high])
    }

    struct Frame: Equatable {
        var command: UInt8
        var content: [UInt8]

        /// "Picture ready", with the number of its pages (02 00 18 01 00 on the real one: 24). The first page confirms it.
        var readyPages: Int? {
            guard command == 0x73, content.count == 5, content[0] == 2, content[2] > 0 else { return nil }
            return Int(content[2])
        }
        /// Their own button was pressed: how many photos they hold (01 | 01 00 … after the first, 01 | 02 00 … after the
        /// second, on the real ones). The picture stays in the glasses: only its number arrives.
        var photosHeld: Int? {
            guard command == 0x73, content.count == 8, content[0] == 1 else { return nil }
            return Int(content[1]) + Int(content[2]) * 256
        }
        var batteryPercent: Int? { command == 0x42 && content.count >= 2 ? min(100, Int(content[0])) : nil }
        var picturePage: (total: Int, index: Int, bytes: ArraySlice<UInt8>)? {
            guard command == 0xFD, content.count > 5 else { return nil }
            return (Int(content[1]) + Int(content[2]) * 256, Int(content[3]) + Int(content[4]) * 256, content[5...])
        }
    }

    /// A message comes split over several notifications, and some get lost: what does not add up is dropped.
    struct Reader {
        private var buffer: [UInt8] = []

        mutating func reset() { buffer = [] }

        mutating func add(_ data: Data) -> [Frame] {
            buffer += [UInt8](data)
            var out: [Frame] = []
            while !buffer.isEmpty {
                guard let start = buffer.firstIndex(of: 0xBC) else { buffer = []; break }
                if start > 0 { buffer.removeFirst(start) }
                guard buffer.count >= 6 else { break }
                let length = Int(buffer[2]) + Int(buffer[3]) * 256
                guard length <= 4096 else { buffer.removeFirst(); continue }
                guard buffer.count >= 6 + length else { break }
                let content = Array(buffer[6..<(6 + length)])
                if crc(content) == UInt16(buffer[4]) | UInt16(buffer[5]) << 8 {
                    out.append(Frame(command: buffer[1], content: content))
                    buffer.removeFirst(6 + length)
                } else {
                    buffer.removeFirst()
                }
            }
            return out
        }
    }

    /// The pages, one after the other, up to a whole JPEG.
    struct Picture {
        private(set) var pages: Int
        private(set) var next = 0
        private var bytes: [UInt8] = []

        init(pages: Int) { self.pages = pages }

        var complete: Bool { next >= pages }

        /// True when it is the page that was asked for.
        mutating func add(_ page: (total: Int, index: Int, bytes: ArraySlice<UInt8>)) -> Bool {
            guard page.index == next, !complete else { return false }
            if (1...400).contains(page.total) { pages = page.total }
            bytes += page.bytes
            next += 1
            return true
        }

        /// Nil when it is not a whole picture: better none than a broken one.
        var jpeg: Data? {
            guard complete, bytes.starts(with: [0xFF, 0xD8]), let end = bytes.lastIndex(of: 0xD9), end > 2, bytes[end - 1] == 0xFF else { return nil }
            return Data(bytes[...end])
        }
    }
}

/// The glasses over Bluetooth, without their app: the picture goes straight to `MealInbox`.
/// They do not advertise when they are paired, so they are looked for among the devices already connected to the iPhone.
final class GlassesLink: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let shared = GlassesLink()
    static let source = "Occhiali diretti"

    enum State: Equatable { case spento, cerco, collego, collegato, bluetoothNegato, bluetoothSpento }
    enum Shot: Equatable { case nessuno, scatto, ricevo(Double), riconosco, fatto(String), errore(String) }

    @Published private(set) var state = State.spento
    @Published private(set) var shot = Shot.nessuno
    @Published private(set) var battery: Int?
    @Published private(set) var last: UIImage?

    private static let idKey = "glasses.link.id"
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writeTo: CBCharacteristic?
    private var reader = GlassesProtocol.Reader()
    private var picture: GlassesProtocol.Picture?
    private var takenAt = Date.now
    private var tries = 0
    private var held: Int?
    private var byButton = false
    private var alarm: Timer?
    private var search: Timer?
    private var background = UIBackgroundTaskIdentifier.invalid

    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "glasses.link") }
        set { UserDefaults.standard.set(newValue, forKey: "glasses.link") }
    }
    /// A press of the glasses' own button also sends the small picture here.
    static var withButton: Bool { UserDefaults.standard.object(forKey: "glasses.link.button") as? Bool ?? true }
    var busy: Bool {
        switch shot {
        case .scatto, .ricevo, .riconosco: true
        default: false
        }
    }

    // MARK: What the app asks

    /// At launch, also when iOS wakes the app for a message of the glasses. Asks no permission to who never turned it on.
    func resume() { if Self.enabled { powerUp() } }

    func turnOn() {
        Self.enabled = true
        powerUp()
    }

    func turnOff() {
        Self.enabled = false
        UserDefaults.standard.removeObject(forKey: Self.idKey)
        stopSearch()
        alarm?.invalidate()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        writeTo = nil
        picture = nil
        battery = nil
        shot = .nessuno
        state = .spento
        endBackground()
    }

    func shoot() {
        guard !busy else { return }
        guard state == .collegato else {
            shot = .errore("Occhiali non collegati: accendili e tienili vicini.")
            return resume()
        }
        byButton = false
        fire()
    }

    /// The glasses keep the photo of their button for their own app: a small one is asked right after it.
    private func pressed(held now: Int) {
        defer { held = now }
        guard Self.withButton, now > (held ?? 0), !busy else { return }
        beginBackground()
        shot = .scatto
        byButton = true
        // a moment to finish writing theirs
        wait(1) { [weak self] in self?.fire() }
    }

    private func fire() {
        shot = .scatto
        send(GlassesProtocol.shoot)
        wait(12) { [weak self] in self?.failed("Gli occhiali non hanno risposto. Riprova.") }
    }

    // MARK: Picture

    private func begin(pages: Int) {
        guard picture == nil else { return }
        beginBackground()
        takenAt = .now
        picture = GlassesProtocol.Picture(pages: pages)
        tries = 0
        ask()
    }

    private func ask() {
        guard let picture else { return }
        shot = .ricevo(Double(picture.next) / Double(max(1, picture.pages)))
        reader.reset()
        send(GlassesProtocol.page(picture.next))
        // pieces get lost now and then: the page is asked again
        wait(1.5) { [weak self] in
            guard let self else { return }
            self.tries += 1
            if self.tries > 8 { self.failed("La foto non è arrivata intera. Avvicina gli occhiali e riprova.") } else { self.ask() }
        }
    }

    private func received(_ page: (total: Int, index: Int, bytes: ArraySlice<UInt8>)) {
        guard picture?.add(page) == true, let picture else { return }
        tries = 0
        guard picture.complete else { return ask() }
        alarm?.invalidate()
        self.picture = nil
        guard let data = picture.jpeg, let image = UIImage(data: data) else { return failed("La foto è arrivata rovinata. Riprova.") }
        last = image
        shot = .riconosco
        DebugLog.shared.add("info", "occhiali", "Foto ricevuta: \(data.count) byte, \(Int(image.size.width)) × \(Int(image.size.height))")
        let at = takenAt
        Task { @MainActor in await self.deliver(IncomingPhoto(key: MealInbox.key(of: data), takenAt: at, data: data)) }
    }

    @MainActor private func deliver(_ photo: IncomingPhoto) async {
        defer { endBackground() }
        let inbox = MealInbox.shared, key = photo.key
        inbox.add([photo], from: Self.source)
        await inbox.process()
        let added = inbox.saveReady(context: AppData.container.mainContext)
        let row = inbox.store.fetch(where: #Predicate<MealPhoto> { $0.key == key }).first
        let text: String
        if let dish = added.first(where: { $0.key == key }) {
            text = "Aggiunto al diario: \(dish.dish), \(dish.kcal.it()) kcal"
        } else if row?.status == .scartata {
            text = "Nessun cibo nella foto"
        } else if row?.status == .pronta {
            text = "Da confermare: \(row?.dish ?? "")"
        } else {
            text = "Foto ricevuta, in attesa del riconoscimento"
        }
        shot = .fatto(text)
        // the button is for every photo, not only for dishes: a view of the city makes no noise
        let quiet = byButton && row?.status == .scartata
        if UIApplication.shared.applicationState != .active, !quiet { await tell(text) }
    }

    @MainActor private func tell(_ text: String) async {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .authorized else { return }
        let content = UNMutableNotificationContent()
        content.title = "Occhiali"
        content.body = text
        try? await center.add(UNNotificationRequest(identifier: "glasses-photo", content: content, trigger: nil))
    }

    private func failed(_ text: String) {
        alarm?.invalidate()
        picture = nil
        shot = .errore(text)
        DebugLog.shared.add("error", "occhiali", text)
        endBackground()
    }

    private func wait(_ seconds: Double, then action: @escaping () -> Void) {
        alarm?.invalidate()
        alarm = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in action() }
    }

    private func beginBackground() {
        guard background == .invalid else { return }
        background = UIApplication.shared.beginBackgroundTask(withName: "foto occhiali") { [weak self] in self?.endBackground() }
    }

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    // MARK: Bluetooth

    private func powerUp() {
        if let central { return centralManagerDidUpdateState(central) }
        central = CBCentralManager(delegate: self, queue: nil, options: [CBCentralManagerOptionRestoreIdentifierKey: "tempra.occhiali"])
    }

    private func send(_ data: Data) {
        guard let peripheral, let writeTo, peripheral.state == .connected else { return }
        peripheral.writeValue(data, for: writeTo, type: writeTo.properties.contains(.write) ? .withResponse : .withoutResponse)
    }

    private func connect(_ found: CBPeripheral) {
        stopSearch()
        peripheral = found
        found.delegate = self
        state = .collego
        central?.connect(found)          // stays pending until the glasses are near
    }

    private func look() {
        guard let central, central.state == .poweredOn, peripheral == nil else { return stopSearch() }
        if let known = UserDefaults.standard.string(forKey: Self.idKey).flatMap({ UUID(uuidString: $0) }),
           let found = central.retrievePeripherals(withIdentifiers: [known]).first { return connect(found) }
        if let found = central.retrieveConnectedPeripherals(withServices: [GlassesProtocol.service]).first(where: { GlassesProtocol.isGlasses($0.name) }) {
            connect(found)
        }
    }

    private func stopSearch() {
        search?.invalidate()
        search = nil
        if central?.state == .poweredOn { central?.stopScan() }
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard Self.enabled, let found = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first else { return }
        peripheral = found
        found.delegate = self
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            guard Self.enabled else { return }
            if let peripheral {
                if peripheral.state == .connected {
                    if writeTo == nil { state = .collego; peripheral.discoverServices([GlassesProtocol.service]) }
                } else { connect(peripheral) }
                return
            }
            state = .cerco
            look()
            guard peripheral == nil, search == nil else { return }
            central.scanForPeripherals(withServices: nil)
            search = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.look() }
        case .unauthorized: state = .bluetoothNegato
        case .poweredOff:
            stopSearch()
            writeTo = nil
            state = .bluetoothSpento
            if busy { failed("Il Bluetooth si è spento.") }
        default: break
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover found: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard peripheral == nil, GlassesProtocol.isGlasses(found.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String) else { return }
        connect(found)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([GlassesProtocol.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) { lost(error) }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) { lost(error) }

    private func lost(_ error: Error?) {
        DebugLog.shared.add("info", "occhiali", "Scollegati: \(error?.localizedDescription ?? "richiesto")")
        writeTo = nil
        reader.reset()
        if case .riconosco = shot {} else if busy { failed("Gli occhiali si sono scollegati. Riprova.") }
        guard Self.enabled, let peripheral else { return state = .spento }
        connect(peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == GlassesProtocol.service }) else {
            DebugLog.shared.add("error", "occhiali", "Servizio foto non trovato: \(error?.localizedDescription ?? "")")
            return
        }
        peripheral.discoverCharacteristics([GlassesProtocol.write, GlassesProtocol.notify], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for c in service.characteristics ?? [] {
            if c.uuid == GlassesProtocol.write { writeTo = c }
            if c.uuid == GlassesProtocol.notify { peripheral.setNotifyValue(true, for: c) }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == GlassesProtocol.notify, characteristic.isNotifying else {
            if let error { DebugLog.shared.add("error", "occhiali", "Avvisi non attivi: \(error.localizedDescription)") }
            return
        }
        UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: Self.idKey)
        state = .collegato
        DebugLog.shared.add("info", "occhiali", "Collegati direttamente: \(peripheral.name ?? "")")
        send(GlassesProtocol.battery)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == GlassesProtocol.notify, let data = characteristic.value else { return }
        for frame in reader.add(data) {
            if let page = frame.picturePage {
                received(page)
            } else if let pages = frame.readyPages {
                begin(pages: pages)
            } else if let now = frame.photosHeld {
                pressed(held: now)
            } else if let percent = frame.batteryPercent {
                battery = percent
            } else {
                // what is not known yet ends up in the diagnostics
                DebugLog.shared.add("info", "occhiali", "Avviso \(String(format: "%02x", frame.command)): "
                    + frame.content.prefix(16).map { String(format: "%02x", $0) }.joined(separator: " "))
            }
        }
    }
}

/// For Siri, Comandi Rapidi and the Action button: takes the picture and says what went into the diary.
struct ShootWithGlassesIntent: AppIntent {
    static var title: LocalizedStringResource = "Scatta il piatto con gli occhiali"
    static var description = IntentDescription("Scatta una foto con gli occhiali collegati, riconosce il piatto e lo aggiunge al diario.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let link = GlassesLink.shared
        guard GlassesLink.enabled else { return .result(dialog: "Prima collega gli occhiali in Tempra, Profilo, Occhiali smart.") }
        link.resume()
        for _ in 0..<16 where link.state != .collegato { try await Task.sleep(for: .milliseconds(250)) }
        link.shoot()
        for _ in 0..<80 where link.busy { try await Task.sleep(for: .milliseconds(250)) }
        switch link.shot {
        case .fatto(let text), .errore(let text): return .result(dialog: "\(text)")
        default: return .result(dialog: "La foto è in arrivo: la trovi in Tempra.")
        }
    }
}

/// Profilo → Occhiali smart: the direct link, on trial.
struct GlassesLinkSection: View {
    @ObservedObject private var link = GlassesLink.shared
    @AppStorage("glasses.link") private var enabled = false
    @AppStorage("glasses.link.button") private var button = true

    var body: some View {
        Section {
            Toggle("Collegamento diretto", isOn: Binding(get: { enabled }, set: { $0 ? link.turnOn() : link.turnOff() }))
                .accessibilityIdentifier("glasses-link")
            if enabled {
                LabeledContent("Stato", value: status)
                Toggle("Anche con il pulsante degli occhiali", isOn: $button)
                if let battery = link.battery { LabeledContent("Batteria", value: "\(battery)%") }
                Button { link.shoot() } label: {
                    if link.busy { HStack { ProgressView(); Text(progress) } } else { Label("Scatta un piatto adesso", systemImage: "camera.fill") }
                }
                .disabled(link.state != .collegato || link.busy)
                switch link.shot {
                case .fatto(let text): Text(text).font(.footnote).foregroundStyle(.secondary)
                case .errore(let text): Text(text).font(.footnote).foregroundStyle(Theme.bronze)
                default: EmptyView()
                }
                if let last = link.last {
                    Image(uiImage: last).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 14))
                        .accessibilityLabel("Ultima foto ricevuta")
                }
            }
        } header: { Text("Senza l'app DPVR (in prova)") } footer: {
            Text("La foto arriva via Bluetooth, più piccola (384 × 288): guarda il piatto da vicino e con buona luce. Puoi scattare da qui, con il pulsante degli occhiali (resta fermo due secondi: dopo la loro ne arriva una per Tempra), con Siri o con il comando rapido \"Scatta il piatto con gli occhiali\".")
        }
    }

    private var status: String {
        switch link.state {
        case .spento: "Spento"
        case .cerco: "Cerco: accendili, devono essere già abbinati all'iPhone"
        case .collego: "In attesa degli occhiali"
        case .collegato: "Collegati"
        case .bluetoothNegato: "Bluetooth non consentito: Impostazioni → Tempra"
        case .bluetoothSpento: "Il Bluetooth dell'iPhone è spento"
        }
    }

    private var progress: String {
        switch link.shot {
        case .ricevo(let part): "Ricevo la foto… \(Int(part * 100))%"
        case .riconosco: "Riconosco il piatto…"
        default: "Scatto…"
        }
    }
}
