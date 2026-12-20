import CoreBluetooth
import Foundation

/// Bluetooth protocol of the Colmi R02/R03 rings with their original firmware: no cloud, no account, no pairing.
/// Same as `tools/sensori/tempra_sensori/colmi.py`, from open projects (sources there), checked on recorded packets of
/// a real R02 but not yet on the user's ring. There is no command that writes firmware, on purpose.
enum RingProtocol {
    static let service = CBUUID(string: "6E40FFF0-B5A3-F393-E0A9-E50E24DCCA9E")
    static let write = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    static let notify = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")
    /// Sleep goes through a second service, with longer messages.
    static let longService = CBUUID(string: "DE5BF728-D711-4E47-AF26-65E3012A5DC7")
    static let longWrite = CBUUID(string: "DE5BF72A-D711-4E47-AF26-65E3012A5DC7")
    static let longNotify = CBUUID(string: "DE5BF729-D711-4E47-AF26-65E3012A5DC7")
    static let deviceInfo = CBUUID(string: "180A")
    static let hardware = CBUUID(string: "2A27")
    static let firmware = CBUUID(string: "2A26")

    static func isRing(_ name: String?) -> Bool {
        name?.range(of: #"^R0\d_[0-9A-Z]{4}$"#, options: .regularExpression) != nil
    }

    /// 16 bytes: command, 14 of content, checksum.
    static func packet(_ command: UInt8, _ content: [UInt8] = []) -> Data {
        var p = [command] + content.prefix(14)
        p += [UInt8](repeating: 0, count: 15 - p.count)
        p.append(checksum(p))
        return Data(p)
    }

    private static func checksum(_ p: [UInt8]) -> UInt8 { p.reduce(0) { $0 &+ $1 } }

    static let battery = packet(0x03)
    static let blink = packet(0x10)
    static let sleep = Data([0xBC, 0x27, 1, 0, 0xFF, 0, 0xFF])
    static func raw(_ on: Bool) -> Data { packet(0xA1, [on ? 0x04 : 0x02]) }
    static func measure(_ type: UInt8) -> Data { packet(0x69, [type, 1]) }
    static func stopMeasure(_ type: UInt8) -> Data { packet(0x6A, [type, 0, 0]) }
    static func steps(daysAgo: UInt8 = 0) -> Data { packet(0x43, [daysAgo, 0x0F, 0, 0x5F, 1]) }

    static func time(_ date: Date) -> Data {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func bcd(_ value: Int?) -> UInt8 {
            let n = value ?? 0
            return UInt8((n / 10) * 16 + n % 10)
        }
        return packet(0x01, [bcd((c.year ?? 2000) % 100), bcd(c.month), bcd(c.day), bcd(c.hour), bcd(c.minute), bcd(c.second), 1])
    }

    static let heartRate: UInt8 = 1
    static let spo2: UInt8 = 3

    enum Message: Equatable {
        case acceleration(x: Double, y: Double, z: Double)
        case battery(percent: Int, charging: Bool)
        case measure(type: UInt8, value: Int, error: Int)
        case steps(day: String, quarter: Int, steps: Int, metres: Int)
    }

    static func read(_ data: Data) -> Message? {
        let p = [UInt8](data)
        guard p.count == 16, checksum(Array(p[0..<15])) == p[15] else { return nil }
        if p[0] == 0xA1, p[1] == 0x03 {
            // 12 bits with sign, ±4 g, in the order Y, Z, X
            func axis(_ i: Int) -> Double {
                let v = (Int(p[i]) << 4) | Int(p[i + 1] & 0x0F)
                return Double(v >= 2048 ? v - 4096 : v) / 512
            }
            return .acceleration(x: axis(6), y: axis(2), z: axis(4))
        }
        if p[0] == 0x03 { return .battery(percent: min(100, Int(p[1])), charging: p[2] == 1) }
        if p[0] == 0x73, p[1] == 0x0C { return .battery(percent: min(100, Int(p[2])), charging: p[3] == 1) }
        if p[0] == 0x69 { return .measure(type: p[1], value: Int(p[3]), error: Int(p[2])) }
        if p[0] == 0x43, p[1] != 0xF0, p[1] != 0xFF {
            func bcd(_ b: UInt8) -> Int { Int(b >> 4) * 10 + Int(b & 15) }
            guard (1...12).contains(bcd(p[2])), (1...31).contains(bcd(p[3])) else { return nil }
            return .steps(day: String(format: "20%02d-%02d-%02d", bcd(p[1]), bcd(p[2]), bcd(p[3])), quarter: Int(p[4]),
                          steps: Int(p[9]) + Int(p[10]) * 256, metres: Int(p[11]) + Int(p[12]) * 256)
        }
        return nil
    }

    struct Night: Equatable {
        var daysAgo: Int
        /// Minutes after midnight; a start after the end is the evening before.
        var start: Int
        var end: Int
        var light = 0
        var deep = 0
        var rem = 0
        var awake = 0
        var asleep: Int { light + deep + rem }
    }

    /// The sleep message comes split over several notifications.
    struct SleepReader {
        private var buffer: [UInt8] = []

        mutating func add(_ data: Data) -> [Night]? {
            let p = [UInt8](data)
            buffer = p.starts(with: [0xBC, 0x27]) ? p : buffer + p
            guard buffer.count >= 6, buffer.starts(with: [0xBC, 0x27]) else { return nil }
            let length = Int(buffer[2]) + Int(buffer[3]) * 256
            guard buffer.count >= 6 + length else { return nil }
            let d = Array(buffer[6..<(6 + length)])
            buffer = []
            var nights: [Night] = []
            var i = 1
            for _ in 0..<Int(d.first ?? 0) {
                guard i + 6 <= d.count else { break }
                let size = Int(d[i + 1])
                var night = Night(daysAgo: Int(d[i]), start: Int(d[i + 2]) + Int(d[i + 3]) * 256, end: Int(d[i + 4]) + Int(d[i + 5]) * 256)
                var k = i + 6
                while k + 1 < min(d.count, i + 2 + size) {
                    let minutes = Int(d[k + 1])
                    switch d[k] {
                    case 2: night.light += minutes
                    case 3: night.deep += minutes
                    case 4: night.rem += minutes
                    case 5: night.awake += minutes
                    default: break
                    }
                    k += 2
                }
                nights.append(night)
                i += 2 + size
            }
            return nights
        }
    }

    /// What a sample rate is good for, from the same measurements as the engine.
    static func verdict(hz: Double) -> String {
        if hz >= 8 { return "Buona: il conteggio non perde rispetto a un orologio." }
        if hz >= 4.5 { return "Sufficiente: qualche serie persa in più." }
        if hz >= 3 { return "Al limite: controlla le serie, soprattutto quelle veloci." }
        if hz > 0 { return "Non basta per contare: usa l'iPhone o la fotocamera." }
        return "Nessun campione: questa variante non manda l'accelerometro."
    }
}

/// The ring over CoreBluetooth. Bluetooth notifications keep arriving with the screen locked (background mode
/// "bluetooth-central"), so the phone can stay in the bag during the workout.
final class ColmiRing: NSObject, ObservableObject, MotionSource, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let shared = ColmiRing()

    enum State: Equatable { case spento, cerco, collego, collegato, bluetoothNegato, bluetoothSpento }
    struct Found: Identifiable, Equatable {
        var id: UUID
        var name: String
        var rssi: Int
    }

    let kind = SourceKind.anello
    var name: String { UserDefaults.standard.string(forKey: Self.nameKey) ?? "Anello" }
    var onSamples: (([MotionSample]) -> Void)?
    var onProblem: ((String?) -> Void)?

    @Published private(set) var state = State.spento
    @Published private(set) var found: [Found] = []
    @Published private(set) var battery: Int?
    @Published private(set) var charging = false
    @Published private(set) var heartRate: Int?
    @Published private(set) var spo2: Int?
    @Published private(set) var steps: Int?
    @Published private(set) var lastNight: RingProtocol.Night?
    @Published private(set) var hardware = ""
    @Published private(set) var firmware = ""
    /// Samples per second really received in the last ten seconds.
    @Published private(set) var measuredHz = 0.0

    private static let idKey = "ring.id"
    private static let nameKey = "ring.name"
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writeTo: CBCharacteristic?
    private var writeLongTo: CBCharacteristic?
    private var scanning = false
    private var streaming = false
    private var arrivals: [Double] = []
    private var watchdog: Timer?
    private var sleepReader = RingProtocol.SleepReader()
    private var quarters: [Int: Int] = [:]

    var paired: UUID? { UserDefaults.standard.string(forKey: Self.idKey).flatMap { UUID(uuidString: $0) } }

    // MARK: What the app asks

    /// The Bluetooth permission is asked here, the first time the user looks for the ring.
    func scan() {
        found = []
        scanning = true
        powerUp()
    }

    func choose(_ ring: Found) {
        UserDefaults.standard.set(ring.id.uuidString, forKey: Self.idKey)
        UserDefaults.standard.set(ring.name, forKey: Self.nameKey)
        scanning = false
        central?.stopScan()
        connect()
    }

    func forget() {
        stop()
        UserDefaults.standard.removeObject(forKey: Self.idKey)
        UserDefaults.standard.removeObject(forKey: Self.nameKey)
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        state = .spento
    }

    func connect() {
        guard paired != nil else { return }
        powerUp()
    }

    /// Battery, steps and sleep arrive at once; heart rate and SpO2 take the ring up to half a minute each.
    func readHealth() {
        guard state == .collegato else { return connect() }
        send(RingProtocol.battery)
        send(RingProtocol.steps())
        send(RingProtocol.measure(RingProtocol.heartRate))
        if let writeLongTo { peripheral?.writeValue(RingProtocol.sleep, for: writeLongTo, type: .withoutResponse) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            self?.send(RingProtocol.stopMeasure(RingProtocol.heartRate))
            self?.send(RingProtocol.measure(RingProtocol.spo2))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
            self?.send(RingProtocol.stopMeasure(RingProtocol.spo2))
        }
    }

    func blink() { send(RingProtocol.blink) }

    func start() {
        streaming = true
        arrivals = []
        if state == .collegato { send(RingProtocol.raw(true)) } else { connect() }
        tellProblem()
        watchdog?.invalidate()
        // some rings stop sending by themselves: after four silent seconds the command is sent again
        watchdog = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            guard let self, self.streaming else { return }
            if let l = self.arrivals.last, Self.clock - l < 4 { return }
            self.arrivals = []
            self.measuredHz = 0
            self.send(RingProtocol.raw(true))
            self.tellProblem()
        }
    }

    func stop() {
        streaming = false
        watchdog?.invalidate()
        send(RingProtocol.raw(false))
        remember()
        measuredHz = 0
    }

    // MARK: Bluetooth

    private static var clock: Double { ProcessInfo.processInfo.systemUptime }

    private func powerUp() {
        if let central { centralManagerDidUpdateState(central) } else { central = CBCentralManager(delegate: self, queue: nil) }
    }

    private func send(_ data: Data) {
        guard let peripheral, let writeTo, peripheral.state == .connected else { return }
        peripheral.writeValue(data, for: writeTo, type: writeTo.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse)
    }

    private func tellProblem() {
        switch state {
        case .collegato: onProblem?(arrivals.isEmpty ? "Anello collegato, aspetto i dati di movimento…" : nil)
        case .bluetoothNegato: onProblem?("Bluetooth non consentito: Impostazioni → Tempra → Bluetooth")
        case .bluetoothSpento: onProblem?("Il Bluetooth dell'iPhone è spento")
        case .spento, .cerco, .collego: onProblem?("Cerco l'anello: avvicinalo e scollegalo da QRing")
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if scanning {
                state = .cerco
                central.scanForPeripherals(withServices: nil)
            } else if let id = paired, state != .collegato {
                state = .collego
                if let known = peripheral ?? central.retrievePeripherals(withIdentifiers: [id]).first {
                    peripheral = known
                    known.delegate = self
                    central.connect(known)          // stays pending until the ring is near
                } else {
                    central.scanForPeripherals(withServices: nil)
                }
            }
        case .unauthorized: state = .bluetoothNegato
        case .poweredOff: state = .bluetoothSpento
        default: break
        }
        tellProblem()
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
        guard RingProtocol.isRing(name) else { return }
        if scanning {
            found.removeAll { $0.id == peripheral.identifier }
            found.append(Found(id: peripheral.identifier, name: name ?? "", rssi: RSSI.intValue))
            found.sort { $0.rssi > $1.rssi }
        } else if peripheral.identifier == paired {
            central.stopScan()
            self.peripheral = peripheral
            peripheral.delegate = self
            central.connect(peripheral)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([RingProtocol.service, RingProtocol.longService, RingProtocol.deviceInfo])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        DebugLog.shared.add("error", "anello", "Collegamento non riuscito: \(error?.localizedDescription ?? "")")
        lost(central)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        DebugLog.shared.add("info", "anello", "Scollegato: \(error?.localizedDescription ?? "richiesto")")
        lost(central)
    }

    private func lost(_ central: CBCentralManager) {
        writeTo = nil
        writeLongTo = nil
        arrivals = []
        if paired != nil, let peripheral {
            state = .collego
            central.connect(peripheral)
        } else {
            state = .spento
        }
        tellProblem()
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        peripheral.services?.forEach { peripheral.discoverCharacteristics(nil, for: $0) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for c in service.characteristics ?? [] {
            switch c.uuid {
            case RingProtocol.notify, RingProtocol.longNotify: peripheral.setNotifyValue(true, for: c)
            case RingProtocol.write: writeTo = c
            case RingProtocol.longWrite: writeLongTo = c
            case RingProtocol.hardware, RingProtocol.firmware: peripheral.readValue(for: c)
            default: break
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == RingProtocol.notify, characteristic.isNotifying else { return }
        state = .collegato
        send(RingProtocol.time(.now))
        send(RingProtocol.battery)
        if streaming { send(RingProtocol.raw(true)) }
        tellProblem()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let data = characteristic.value else { return }
        switch characteristic.uuid {
        case RingProtocol.hardware:
            hardware = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .controlCharacters)
            remember()
        case RingProtocol.firmware:
            firmware = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .controlCharacters)
            remember()
        case RingProtocol.longNotify:
            guard let nights = sleepReader.add(data), let night = nights.min(by: { $0.daysAgo < $1.daysAgo }) else { return }
            lastNight = night
            keep(.sonno, Double(night.asleep), detail: "profondo \(night.deep) min · REM \(night.rem) min")
        default: receive(data)
        }
    }

    private func receive(_ data: Data) {
        guard let message = RingProtocol.read(data) else { return }
        switch message {
        case let .acceleration(x, y, z):
            guard streaming else { return }
            let now = Self.clock, first = arrivals.isEmpty
            arrivals.append(now)
            arrivals.removeAll { now - $0 > 10 }
            if arrivals.count > 3, let start = arrivals.first, now > start { measuredHz = Double(arrivals.count - 1) / (now - start) }
            if first { tellProblem() }
            onSamples?([MotionSample(t: now, x: x, y: y, z: z)])
        case let .battery(percent, isCharging):
            battery = percent
            charging = isCharging
            remember()
        case let .measure(type, value, error):
            guard error == 0, value > 0 else { return }
            if type == RingProtocol.heartRate, value != heartRate {
                heartRate = value
                keep(.battito, Double(value))
            }
            if type == RingProtocol.spo2, value != spo2 {
                spo2 = value
                keep(.spo2, Double(value))
            }
        case let .steps(day, quarter, count, _):
            guard day == DayId.today else { return }
            quarters[quarter] = count
            let total = quarters.values.reduce(0, +)
            steps = total
            keep(.passi, Double(total))
        }
    }

    private func remember() {
        guard let id = paired?.uuidString else { return }
        let name = self.name, hardware = self.hardware, firmware = self.firmware, battery = self.battery, hz = measuredHz
        Task { @MainActor in
            let device = SensorStore.shared.device(uid: id, kind: .anello, name: name)
            device.hardware = hardware
            device.firmware = firmware
            if let battery { device.battery = battery }
            if hz > 0 { device.measuredHz = hz }
            device.lastSeen = .now
            SensorStore.shared.save()
        }
    }

    /// Steps and sleep are totals of the day: one row a day. Heart rate and SpO2 keep every reading.
    private func keep(_ kind: HealthReading.Kind, _ value: Double, detail: String = "") {
        guard let id = paired?.uuidString else { return }
        Task { @MainActor in
            let store = SensorStore.shared, raw = kind.rawValue, today = Calendar.current.startOfDay(for: .now)
            let old = store.fetch(where: #Predicate<HealthReading> { $0.kindRaw == raw && $0.at >= today }).first
            if kind == .passi || kind == .sonno, let old {
                old.value = value
                old.detail = detail
                old.at = .now
            } else {
                store.context.insert(HealthReading(kind: kind, value: value, device: id, detail: detail))
            }
            store.save()
        }
    }
}
