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
    static let readVolume = packet(0x51, [1])

    /// Three volumes (music, calls, the glasses' own messages), each with min, max and current. The layout comes from others'
    /// notes on the same family, not measured on the G6 yet: only the current value of the messages is ever changed.
    struct Volume: Equatable {
        private var content: [UInt8]

        init?(_ frame: Frame) {
            guard frame.command == 0x51, frame.content.count == 14 else { return nil }
            content = frame.content
            guard messagesMin < messagesMax, (messagesMin...messagesMax).contains(messages) else { return nil }
        }

        var messagesMin: UInt8 { content[10] }
        var messagesMax: UInt8 { content[11] }
        var messages: UInt8 { content[12] }

        func settingMessages(to value: UInt8) -> Data {
            var out = content
            (out[0], out[1], out[5], out[9]) = (2, 1, 2, 3)
            out[12] = min(messagesMax, max(messagesMin, value))
            return packet(0x51, out)
        }
    }
    /// The last two bytes are the quality, 0 to 5: 2 is 384 × 288 on the G6; 4 is 640 × 480 on glasses of the same family.
    static func shoot(_ quality: UInt8) -> Data { packet(0x41, [2, 1, 6, quality, quality]) }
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
    @Published private(set) var volume: GlassesProtocol.Volume?

    private static let idKey = "glasses.link.id"
    private static let lostKey = "glasses.link.lost"
    static let muteKey = "glasses.link.mute"
    private static let loudKey = "glasses.link.loud"
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writeTo: CBCharacteristic?
    private var reader = GlassesProtocol.Reader()
    private var picture: GlassesProtocol.Picture?
    private var takenAt = Date.now
    private var tries = 0
    private var held: Int?
    private var byButton = false
    private var asked: UInt8 = 0
    private var ticks = 0
    private var alarm: Timer?
    private var search: Timer?
    private var background = UIBackgroundTaskIdentifier.invalid

    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "glasses.link") }
        set { UserDefaults.standard.set(newValue, forKey: "glasses.link") }
    }
    /// A press of the glasses' own button also sends the small picture here.
    static var withButton: Bool { UserDefaults.standard.object(forKey: "glasses.link.button") as? Bool ?? true }
    enum Quality: Int, CaseIterable {
        case veloce = 2, dettagliata = 4, massima = 5
        var title: String {
            switch self {
            case .veloce: "Veloce"
            case .dettagliata: "Dettagliata"
            case .massima: "Massima"
            }
        }
    }
    static let qualityKey = "glasses.link.quality"
    static var quality: Quality { Quality(rawValue: UserDefaults.standard.integer(forKey: qualityKey)) ?? .dettagliata }

    private override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.resume() }
        // in the background only the pending connection counts: iOS keeps it, a search would just use battery
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in self?.stopSearch() }
    }

    var busy: Bool {
        switch shot {
        case .scatto, .ricevo, .riconosco: true
        default: false
        }
    }

    // MARK: What the app asks

    /// At launch, also when iOS wakes the app for a message of the glasses. Asks no permission to who never turned it on.
    func resume() { if Self.enabled { powerUp() } }

    /// For the automation, in the background, where no timer looks for them.
    func retry() { if state != .collegato { look() } }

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

    /// The glasses speak with a voice of their own: this turns down only their messages, not music and calls, and puts the
    /// volume back as it was. Never touched unless the switch was used.
    func applyMute() {
        guard state == .collegato, let volume else { return }
        let saved = UserDefaults.standard.object(forKey: Self.loudKey) as? Int
        if UserDefaults.standard.bool(forKey: Self.muteKey) {
            guard volume.messages > volume.messagesMin else { return }
            UserDefaults.standard.set(Int(volume.messages), forKey: Self.loudKey)
            send(volume.settingMessages(to: volume.messagesMin))
        } else if let saved {
            UserDefaults.standard.removeObject(forKey: Self.loudKey)
            send(volume.settingMessages(to: UInt8(clamping: saved)))
        } else { return }
        // the glasses say what they really kept
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.send(GlassesProtocol.readVolume) }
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

    private func fire(_ quality: UInt8 = UInt8(GlassesLink.quality.rawValue)) {
        shot = .scatto
        asked = quality
        send(GlassesProtocol.shoot(quality))
        wait(10) { [weak self] in
            guard let self else { return }
            // a quality these glasses do not know: better the small picture than none
            if quality != 2 {
                DebugLog.shared.add("info", "occhiali", "Nessuna risposta alla qualità \(quality): chiedo la 2")
                self.fire(2)
            } else {
                self.failed("Gli occhiali non hanno risposto. Riprova.")
            }
        }
    }

    // MARK: Picture

    private func begin(pages: Int) {
        guard picture == nil else { return }
        beginBackground()
        takenAt = .now
        picture = GlassesProtocol.Picture(pages: pages)
        tries = 0
        shot = .ricevo(0)
        // asked at once, the first page can come back empty (measured by others on the same family)
        wait(0.25) { [weak self] in self?.ask() }
    }

    private func ask() {
        guard let picture else { return }
        shot = .ricevo(Double(picture.next) / Double(max(1, picture.pages)))
        reader.reset()
        send(GlassesProtocol.page(picture.next), quick: true)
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
        // the transfer used part of the time iOS gives in the background: ask for new time for the AI
        endBackground()
        beginBackground()
        DebugLog.shared.add("info", "occhiali", "Foto ricevuta: \(data.count) byte, \(Int(image.size.width)) × \(Int(image.size.height)), qualità \(asked), in \(String(format: "%.1f", Date.now.timeIntervalSince(takenAt))) s")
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

    @MainActor func tell(_ text: String, id: String = "glasses-photo", sound: Bool = false) async {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .authorized else { return }
        let content = UNMutableNotificationContent()
        content.title = "Occhiali"
        content.body = text
        if sound { content.sound = .default }
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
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

    /// Quick: without waiting for a receipt, for the pages. One that gets lost is asked again.
    private func send(_ data: Data, quick: Bool = false) {
        guard let peripheral, let writeTo, peripheral.state == .connected else { return }
        let can = writeTo.properties
        let plain = can.contains(.writeWithoutResponse) && (quick || !can.contains(.write))
        peripheral.writeValue(data, for: writeTo, type: plain ? .withoutResponse : .withResponse)
    }

    /// Waits for these glasses. The search goes on meanwhile: after a while off they can show up under another
    /// identifier, and the one kept from last time would be waited for forever.
    private func adopt(_ found: CBPeripheral) {
        let old = peripheral
        peripheral = found
        writeTo = nil
        ticks = 0
        if let old, old.identifier != found.identifier { central?.cancelPeripheralConnection(old) }
        found.delegate = self
        state = .collego
        if found.state == .connected { found.discoverServices([GlassesProtocol.service]) } else { central?.connect(found) }
    }

    private func startSearch() {
        guard let central, central.state == .poweredOn, Self.enabled, state != .collegato else { return }
        if peripheral == nil {
            state = .cerco
            if let known = UserDefaults.standard.string(forKey: Self.idKey).flatMap({ UUID(uuidString: $0) }),
               let found = central.retrievePeripherals(withIdentifiers: [known]).first { adopt(found) }
        }
        look()
        guard search == nil, state != .collegato, UIApplication.shared.applicationState != .background else { return }
        central.scanForPeripherals(withServices: nil)
        search = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.look() }
    }

    private func look() {
        guard let central, central.state == .poweredOn, Self.enabled, state != .collegato else { return stopSearch() }
        if let found = central.retrieveConnectedPeripherals(withServices: [GlassesProtocol.service]).first(where: { GlassesProtocol.isGlasses($0.name) }),
           found.identifier != peripheral?.identifier { return adopt(found) }
        ticks += 1
        // connected or almost, but silent for ten seconds: start over, as turning the switch off and on did
        guard ticks % 5 == 0, let peripheral else { return }
        if peripheral.state == .connected { central.cancelPeripheralConnection(peripheral) } else { central.connect(peripheral) }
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
            // iOS says when the glasses join the iPhone, also with Tempra in the background
            central.registerForConnectionEvents(options: [.serviceUUIDs: [GlassesProtocol.service]])
            if state == .collegato, peripheral?.state == .connected { return }
            if let peripheral { adopt(peripheral) }
            startSearch()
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
        guard state != .collegato, found.identifier != peripheral?.identifier, peripheral?.state != .connected,
              GlassesProtocol.isGlasses(found.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String) else { return }
        adopt(found)
    }

    func centralManager(_ central: CBCentralManager, connectionEventDidOccur event: CBConnectionEvent, for found: CBPeripheral) {
        guard Self.enabled, event == .peerConnected, state != .collegato, GlassesProtocol.isGlasses(found.name) else { return }
        adopt(found)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        ticks = 0
        peripheral.discoverServices([GlassesProtocol.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) { lost(peripheral, error) }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) { lost(peripheral, error) }

    private func lost(_ gone: CBPeripheral, _ error: Error?) {
        guard gone.identifier == peripheral?.identifier else { return }
        if state == .collegato { UserDefaults.standard.set(Date.now, forKey: Self.lostKey) }
        DebugLog.shared.add("info", "occhiali", "Scollegati: \(error?.localizedDescription ?? "richiesto")")
        writeTo = nil
        reader.reset()
        if case .riconosco = shot {} else if busy { failed("Gli occhiali si sono scollegati. Riprova.") }
        guard Self.enabled else { return state = .spento }
        adopt(gone)
        startSearch()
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
            if c.uuid == GlassesProtocol.notify { if c.isNotifying { ready(peripheral) } else { peripheral.setNotifyValue(true, for: c) } }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == GlassesProtocol.notify, characteristic.isNotifying else {
            if let error { DebugLog.shared.add("error", "occhiali", "Avvisi non attivi: \(error.localizedDescription)") }
            return
        }
        ready(peripheral)
    }

    /// A short drop of the signal is not news: only glasses that were away for a minute are announced.
    static func isNews(lostAt: Date?, now: Date = .now) -> Bool { lostAt.map { now.timeIntervalSince($0) >= 60 } ?? true }

    /// A tap in the hand with Tempra open (Oggi shows them), a notification otherwise: it reaches the Apple Watch too.
    private func announce() {
        guard UserDefaults.standard.object(forKey: "glasses.link.notice") as? Bool ?? true,
              Self.isNews(lostAt: UserDefaults.standard.object(forKey: Self.lostKey) as? Date) else { return }
        if UIApplication.shared.applicationState == .active {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        } else {
            Task { @MainActor in await tell("Collegati a Tempra: puoi scattare.", id: "glasses-link", sound: true) }
        }
    }

    private func ready(_ peripheral: CBPeripheral) {
        UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: Self.idKey)
        let new = state != .collegato
        state = .collegato
        stopSearch()
        if new { announce() }
        DebugLog.shared.add("info", "occhiali", "Collegati direttamente: \(peripheral.name ?? "")")
        send(GlassesProtocol.battery)
        volume = nil
        send(GlassesProtocol.readVolume)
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
                if let now = GlassesProtocol.Volume(frame) {
                    let first = volume == nil
                    volume = now
                    if first { applyMute() }
                }
                // what is not known yet ends up in the diagnostics
                DebugLog.shared.add("info", "occhiali", "Avviso \(String(format: "%02x", frame.command)): "
                    + frame.content.prefix(16).map { String(format: "%02x", $0) }.joined(separator: " "))
            }
        }
    }
}

/// For an automation in Comandi Rapidi ("when the glasses connect"): works also when Tempra was closed. Says nothing.
struct ConnectGlassesIntent: AppIntent {
    static var title: LocalizedStringResource = "Collega gli occhiali"
    static var description = IntentDescription("Collega Tempra agli occhiali senza aprirla: usalo nell'automazione Bluetooth, quando gli occhiali si accendono.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        let link = GlassesLink.shared
        guard GlassesLink.enabled else { return .result() }
        link.resume()
        for _ in 0..<40 where link.state != .collegato {
            try await Task.sleep(for: .milliseconds(500))
            link.retry()
        }
        return .result()
    }
}

/// In Oggi, when the glasses are connected: seen at a glance, and one tap for a dish.
struct GlassesChip: View {
    @ObservedObject private var link = GlassesLink.shared

    var body: some View {
        if link.state == .collegato {
            HStack(spacing: 10) {
                Label(link.battery.map { "Occhiali collegati, \($0)%" } ?? "Occhiali collegati", systemImage: "eyeglasses").font(.subheadline)
                Spacer(minLength: 4)
                Button { link.shoot() } label: {
                    if link.busy { ProgressView() } else { Text("Scatta") }
                }
                .glassButton().controlSize(.small).disabled(link.busy)
            }
            .padding(.horizontal, 6)
        }
    }
}

/// For Siri, Comandi Rapidi and the Action button: takes the picture. No dialog, which Siri would read aloud: what went
/// into the diary, or what went wrong, arrives as a silent notification.
struct ShootWithGlassesIntent: AppIntent {
    static var title: LocalizedStringResource = "Scatta il piatto con gli occhiali"
    static var description = IntentDescription("Scatta una foto con gli occhiali collegati, riconosce il piatto e lo aggiunge al diario.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        let link = GlassesLink.shared
        guard GlassesLink.enabled else {
            await link.tell("Prima collega gli occhiali in Tempra, Profilo, Occhiali smart.")
            return .result()
        }
        link.resume()
        for _ in 0..<16 where link.state != .collegato { try await Task.sleep(for: .milliseconds(250)) }
        link.shoot()
        for _ in 0..<80 where link.busy { try await Task.sleep(for: .milliseconds(250)) }
        if case .errore(let text) = link.shot { await link.tell(text) }
        return .result()
    }
}

/// Profilo → Occhiali smart: the direct link, on trial.
struct GlassesLinkSection: View {
    @ObservedObject private var link = GlassesLink.shared
    @AppStorage("glasses.link") private var enabled = false
    @AppStorage("glasses.link.button") private var button = true
    @AppStorage("glasses.link.notice") private var notice = true
    @AppStorage(GlassesLink.muteKey) private var mute = false
    @AppStorage(GlassesLink.qualityKey) private var quality = GlassesLink.Quality.dettagliata.rawValue

    var body: some View {
        Section {
            Toggle("Collegamento diretto", isOn: Binding(get: { enabled }, set: { $0 ? link.turnOn() : link.turnOff() }))
                .accessibilityIdentifier("glasses-link")
            if enabled {
                LabeledContent("Stato", value: status)
                Toggle("Anche con il pulsante degli occhiali", isOn: $button)
                Toggle("Avvisami quando si collegano", isOn: $notice)
                if link.volume != nil {
                    Toggle("Silenzia la voce degli occhiali", isOn: $mute)
                        .onChange(of: mute) { link.applyMute() }
                }
                Picker("Qualità della foto", selection: $quality) {
                    ForEach(GlassesLink.Quality.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                }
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
                    Text("\(Int(last.size.width)) × \(Int(last.size.height))").font(.footnote).foregroundStyle(.secondary)
                }
            }
        } header: { Text("Senza l'app DPVR (in prova)") } footer: {
            Text("La foto arriva via Bluetooth, più piccola di quella che resta negli occhiali: guarda il piatto da vicino e con buona luce. Più qualità vuol dire più secondi di attesa. Puoi scattare da qui, con il pulsante degli occhiali (resta fermo due secondi: dopo la loro ne arriva una per Tempra), con Siri o con il comando rapido \"Scatta il piatto con gli occhiali\".")
        }
        if enabled {
            Section {
                Text("1. Comandi Rapidi → Automazione → + → Bluetooth → scegli gli occhiali → \"È connesso\" → Esegui immediatamente.").font(.subheadline)
                Text("2. Aggiungi l'azione di Tempra \"Collega gli occhiali\".").font(.subheadline)
                Button("Apri Comandi Rapidi") { UIApplication.shared.open(URL(string: "shortcuts://")!) }
            } header: { Text("Collegati appena li accendi") } footer: {
                Text("Tempra si ricollega da sola quando la apri o se è rimasta in sottofondo. Con questa automazione, da fare una volta, succede anche se l'avevi chiusa.")
            }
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
