import Combine
import CoreBluetooth
import Foundation
import Network

#if HOTSPOT && os(iOS)
    import NetworkExtension
#endif

enum Method: String, CaseIterable {
    case auto = "Automatic"
    case ble = "Bluetooth only"
    case wifi = "Wi-Fi with manual retry"
}

@MainActor
final class Radio: NSObject, ObservableObject, @preconcurrency CBCentralManagerDelegate,
    @preconcurrency CBPeripheralDelegate
{
    let service = CBUUID(string: "001120A0-2233-4455-6677-889912345678")
    let meta = CBUUID(string: "001120A3-2233-4455-6677-889912345678")
    let audio = CBUUID(string: "001120A1-2233-4455-6677-889912345678")
    private var central: CBCentralManager?
    private var peer: CBPeripheral?
    private var channel: CBCharacteristic?
    private var audioChannel: CBCharacteristic?
    private var discoveredPeer: CBPeripheral?
    private var candidate: (id: UUID, key: String)?
    private(set) var listening = false
    var onRecordingStopped: (() -> Void)?
    private var ready = Set<CBUUID>()
    private var inbox = [[String]]()
    private var buffer: BLEBuffer?
    private var interrupted = false
    private var scanning = false
    @Published private(set) var findingPocket = false
    private var discoveryTimeout: Task<Void, Never>?
    private(set) var localNames = [UUID: String]()
    private var socket: NWConnection?
    private var restored: CBPeripheral?
    var onRestore: (() -> Void)?
    var onPresence: (() -> Void)?
    private var watching = false
    func watch() {
        guard peer == nil, selected != nil else { return }
        scan()
        watching = true
    }
    func stopWatch() {
        if watching { stopScan() }
        if listening { release(idle: true) }
    }

    // Keep only the control subscription while idle. The device sends MCU&STO
    // when a recording ends. A timer alone cannot wake a suspended iPhone.
    func listenForStop() -> Bool {
        guard connected, authenticated == true, peer?.identifier == selected,
            ready.contains(meta), !interrupted || recording else { return false }
        listening = true
        interrupted = false
        if let audioChannel, audioChannel.isNotifying {
            ready.remove(audio)
            peer?.setNotifyValue(false, for: audioChannel)
        }
        return true
    }
    @Published var power: CBManagerState = .unknown
    @Published var nearby = [UUID: CBPeripheral]()
    @Published var signals = [UUID: Int]()
    @Published var connected = false
    @Published private(set) var releasedWhileIdle = false
    var connectionLabel: String {
        if connected { return recording ? "Recording" : "Connected" }
        if selected == nil { return "Not paired" }
        if power == .poweredOff { return "Bluetooth off" }
        return releasedWhileIdle ? "Paired · Idle" : "Disconnected"
    }
    @Published var recording = false
    @Published var authenticated: Bool?
    @Published var enumerated: Bool?
    // Keep battery/storage read time distinct from later activity on an
    // authenticated link. Never retain packet contents or recording names.
    @Published var seen: Date?
    @Published private(set) var lastStop: Date?
    @Published private(set) var lastList: Date?
    var lastContact: Date? { [seen, lastStop, lastList].compactMap { $0 }.max() }

    func noteControl(_ kind: String, at time: Date = Date()) {
        guard connected, authenticated == true, kind == "STO" else { return }
        lastStop = time
    }
    @Published var battery: Int?
    @Published var firmware: String?
    @Published var storage: String?
    /// Numeric form of `storage`, reported to the server only when Pocket answered.
    @Published var usedMB: Int?
    @Published var totalMB: Int?
    @Published var state: String?
    @Published var wifiFirmware: String?
    @Published var progress: Double?
    @Published var speed = [String: Double]()
    @Published var transport: String?
    @Published var joinName: String?
    @Published var wifiPassed: Bool?
    @Published var discovered: Bool?
    var selected: UUID? { UserDefaults.standard.string(forKey: "peer").flatMap(UUID.init(uuidString:)) }
    var keyName: String { "device-" + (selected?.uuidString ?? "") }
    var name: String { UserDefaults.standard.string(forKey: "deviceName") ?? "Choose a Pocket" }
    var rssi: Int? { selected.flatMap { signals[$0] } }
    func choose(_ id: UUID, _ key: String) throws {
        guard let p = nearby[id] else { throw Problem.disconnected }
        let slot = "device-" + id.uuidString
        let value = key.isEmpty ? Vault.get(slot) : key
        guard Wire.validKey(value) else {
            throw Problem("Enter the existing 16-character Pocket key from the Mac.")
        }
        // Leave the saved pairing intact until this Pocket accepts the key.
        candidate = (id, value)
        discoveredPeer = p
        authenticated = nil
        enumerated = nil
    }
    private func savePairing(_ p: CBPeripheral, key: String) throws {
        let id = p.identifier
        try Vault.set("device-" + id.uuidString, key)
        if selected != id {
            battery = nil
            storage = nil
            usedMB = nil
            totalMB = nil
            firmware = nil
            seen = nil
            lastStop = nil
            lastList = nil
            wifiFirmware = nil
            wifiPassed = nil
            speed = [:]
            transport = nil
        }
        UserDefaults.standard.set(id.uuidString, forKey: "peer")
        UserDefaults.standard.set(localNames[id] ?? p.name ?? "Pocket", forKey: "deviceName")
        candidate = nil
    }
    func activate() {
        if central == nil {
            central = CBCentralManager(
                delegate: self, queue: .main,
                options: [CBCentralManagerOptionRestoreIdentifierKey: "com.tinzia.pocket.central"])
        }
    }
    func scan(forSetup: Bool = false) {
        if scanning { stopScan() }
        activate()
        findingPocket = forSetup
        scanning = true
        nearby.removeAll()
        localNames.removeAll()
        discovered = nil
        if power == .poweredOn { beginScan() }
    }
    private func beginScan() {
        guard scanning, power == .poweredOn else { return }
        // A foreground setup scan can find a PKT01 even when the advertisement
        // omits the service UUIDs. Keep background discovery service-filtered.
        let services = [CBUUID(string: "5536"), CBUUID(string: "2222"), service]
        central?.scanForPeripherals(withServices: findingPocket ? nil : services)
        if findingPocket {
            discoveryTimeout?.cancel()
            discoveryTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                guard let self, findingPocket else { return }
                discovered = !nearby.isEmpty
                stopScan()
            }
        }
    }
    func stopScan() {
        discoveryTimeout?.cancel()
        discoveryTimeout = nil
        findingPocket = false
        watching = false
        scanning = false
        if power == .poweredOn { central?.stopScan() }
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        power = central.state
        if power == .poweredOn {
            if scanning { beginScan() }
            if restored != nil { onRestore?() }
        } else {
            discoveryTimeout?.cancel()
            releasedWhileIdle = false
            interrupted = true
            connected = false
            discoveredPeer = nil
            socket?.cancel()
            if listening {
                release()
                watch()
            }
        }
    }
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let peers = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        for device in peers {
            if device.identifier == selected && UserDefaults.standard.bool(forKey: "background") {
                restored = device
                device.delegate = self
            } else {
                central.cancelPeripheralConnection(device)
            }
        }
        if restored == nil {
            central.stopScan()
            if UserDefaults.standard.bool(forKey: "background") && selected != nil {
                watching = true
                scanning = true
            }
        }
        if power == .poweredOn {
            if restored != nil { onRestore?() }
            else if scanning { beginScan() }
        }
    }
    func centralManager(
        _ central: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        guard scanning else { return }
        let name = Wire.pocketName(
            advertised: advertisementData[CBAdvertisementDataLocalNameKey] as? String, cached: p.name)
        guard name != nil || p.identifier == selected else { return }
        if let name { localNames[p.identifier] = name }
        nearby[p.identifier] = p
        if RSSI.intValue != 127 { signals[p.identifier] = RSSI.intValue }
        if p.identifier == selected {
            discovered = true
            if watching {
                discoveredPeer = p
                stopScan()
                onPresence?()
            }
        }
    }
    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        guard p === peer else {
            if p !== restored { central.cancelPeripheralConnection(p) }
            return
        }
        connected = true
        p.delegate = self
        p.readRSSI()
        p.discoverServices([service])
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        lost(p)
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        lost(p)
    }
    private func lost(_ p: CBPeripheral) {
        guard p === peer else { return }
        connected = false
        interrupted = true
        socket?.cancel()
        if listening {
            release()
            watch()
        }
    }
    func peripheral(_ p: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        if error == nil && RSSI.intValue != 127 { signals[p.identifier] = RSSI.intValue }
    }
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard p === peer, let s = p.services?.first(where: { $0.uuid == service }) else {
            lost(p)
            return
        }
        p.discoverCharacteristics([meta, audio], for: s)
    }
    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        guard p === peer, error == nil else { lost(p); return }
        for c in s.characteristics ?? [] {
            if c.uuid == meta {
                channel = c
                if c.isNotifying { ready.insert(meta) } else { p.setNotifyValue(true, for: c) }
            } else if c.uuid == audio {
                audioChannel = c
                if c.isNotifying { ready.insert(audio) }
            }
        }
        if channel == nil || audioChannel == nil { lost(p) }
    }
    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard p === peer, error == nil else {
            lost(p)
            return
        }
        if c.isNotifying { ready.insert(c.uuid) }
        else if c.uuid == audio { ready.remove(audio) }
        else { lost(p) }
    }
    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard p === peer, let value = c.value, error == nil else {
            lost(p)
            return
        }
        if c.uuid == audio {
            buffer?.add(value)
            return
        }
        for message in Wire.messages(value) {
            if let kind = message.first { noteControl(kind) }
            if listening {
                if message.first == "STA" { recording = true }
                if message.first == "STO" {
                    recording = false
                    onRecordingStopped?()
                }
                continue
            }
            if message.first == "STA" {
                recording = true
                interrupted = true
                socket?.cancel()
            }
            if message.first == "STO" { recording = false }
            if inbox.count > 20000 {
                interrupted = true
                return
            }
            inbox.append(message)
        }
    }
    private func wait(_ seconds: Double, until: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while !until() {
            if interrupted { throw Problem.disconnected }
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                throw Problem("Pocket timed out. Check signal and retry.")
            }
            try await Task.sleep(for: .milliseconds(45))
        }
    }
    func release(idle: Bool = false) {
        releasedWhileIdle = idle && connected && authenticated == true && !interrupted
        listening = false
        candidate = nil
        discoveredPeer = nil
        stopScan()
        if let peer { central?.cancelPeripheralConnection(peer) }
        if let restored { central?.cancelPeripheralConnection(restored) }
        peer = nil
        restored = nil
        connected = false
        channel = nil
        audioChannel = nil
        ready.removeAll()
        buffer = nil
        inbox = []
        progress = nil
        recording = false
        joinName = nil
        socket?.cancel()
    }
    func open() async throws {
        releasedWhileIdle = false
        if candidate == nil && listening && connected && peer?.identifier == selected {
            listening = false
            enumerated = nil
            state = try await ask("STE", "STE")
            guard state == "0", !recording else { throw Problem("Pocket is busy. Retry when idle.") }
            return
        }
        let key = candidate?.key ?? Vault.get(keyName)
        guard let id = candidate?.id ?? selected, Wire.validKey(key) else {
            throw Problem("Run Pocket setup first.")
        }
        activate()
        authenticated = nil
        enumerated = nil
        interrupted = false
        discovered = nil
        state = nil
        try await wait(10) { power == .poweredOn }
        stopWatch()
        if let restored, restored.identifier == id {
            peer = restored
            self.restored = nil
            discovered = true
        } else if let found = discoveredPeer, found.identifier == id {
            // iOS can coalesce duplicate advertisements while backgrounded.
            // The discovery that woke this process is sufficient to connect.
            peer = found
            discoveredPeer = nil
            discovered = true
        } else {
            scan()
            do { try await wait(15) { nearby[id] != nil } } catch {
                discovered = false
                throw error
            }
            stopScan()
            peer = nearby[id]
        }
        guard let p = peer else { throw Problem.disconnected }
        if p.state == .connected {
            centralManager(central!, didConnect: p)
        } else if p.state != .connecting {
            central?.connect(p)
        }
        try await wait(15) { ready.contains(meta) && audioChannel != nil }
        guard try await ask("SK&" + key, "SK") == "OK" else {
            authenticated = false
            throw Problem("Pocket rejected this key. Use the Mac’s existing key. Do not reset Pocket.")
        }
        if candidate != nil { try savePairing(p, key: key) }
        authenticated = true
        seen = Date()
        battery = nil
        firmware = nil
        storage = nil
        usedMB = nil
        totalMB = nil
        state = nil
        wifiFirmware = nil
        if let b = try? await ask("BAT", "BAT"), let value = Int(b), (0...100).contains(value) {
            battery = value
        }
        firmware = try? await ask("FW", "FW")
        wifiFirmware = try? await ask("WF", "WF")
        if let info = try? await ask("SPACE", "SPA") {
            let fields = info.components(separatedBy: "&")
            if fields.count == 2, let free = Int(fields[0]), let total = Int(fields[1]), free >= 0,
                total >= free
            {
                storage = "\(total-free) MB used · \(free) MB free"
                usedMB = total - free
                totalMB = total
            }
        }
        state = try await ask("STE", "STE")
        guard state == "0", !recording else { throw Problem("Pocket is busy. Retry when idle.") }
    }
    private func send(_ cmd: String) throws {
        guard !interrupted, connected, let p = peer, let channel, p.canSendWriteWithoutResponse else {
            throw Problem.disconnected
        }
        let data = Data(("APP&" + cmd).utf8)
        guard data.count <= p.maximumWriteValueLength(for: .withoutResponse) else { throw Problem.invalid }
        p.writeValue(data, for: channel, type: .withoutResponse)
    }
    private func ask(_ cmd: String, _ response: String, timeout: Double = 5) async throws -> String {
        inbox = []
        try send(cmd)
        try await wait(timeout) { inbox.contains { $0.first == response } }
        guard let match = inbox.first(where: { $0.first == response }) else { throw Problem.invalid }
        return match.dropFirst().joined(separator: "&")
    }
    func list() async throws -> [Clip] {
        enumerated = false
        _ = try await ask("LIST_DIRS", "DIRS_SUM", timeout: 12)
        let days = try Wire.listing(inbox)
        var clips = Set<Clip>()
        for day in Set(days).sorted() {
            try await Task.sleep(for: .milliseconds(200))
            _ = try await ask("LIST&" + day, "LIST", timeout: 12)
            clips.formUnion(try Wire.files(inbox, day: day))
        }
        enumerated = true
        lastList = Date()
        return clips.sorted { $0.order < $1.order }
    }
    private func select(_ file: Clip) async throws -> Int {
        let size = try await ask(file.request, "U", timeout: 10)
        guard let n = Int(size), (12...Wire.limit).contains(n) else { throw Problem.invalid }
        return n
    }
    func download(_ file: Clip, wifi: Bool) async throws -> Data {
        guard let peer, let audioChannel, !recording else { throw Problem.disconnected }
        if !ready.contains(audio) {
            peer.setNotifyValue(true, for: audioChannel)
            try await wait(8) { ready.contains(audio) }
        }
        transport = wifi ? "Wi-Fi" : "Bluetooth"
        progress = 0
        defer {
            buffer = nil
            progress = nil
        }
        if wifi {
            if wifiPassed == true { try await Task.sleep(for: .seconds(2)) }
            return try await wireless(file)
        }
        buffer = BLEBuffer()
        let started = Date()
        let size = try await select(file)
        while let count = buffer?.raw, count < size {
            if interrupted { throw Problem.disconnected }
            progress = Double(count) / Double(size)
            try await wait(25) { buffer?.raw != count }
        }
        guard !interrupted, let audio = buffer else { throw Problem.disconnected }
        let data = try Wire.verify(
            audio.data, expected: size, raw: audio.raw, seconds: file.seconds, wifi: false)
        speed["Bluetooth"] = Double(data.count) / max(0.001, -started.timeIntervalSinceNow)
        return data
    }
    private func wireless(_ file: Clip) async throws -> Data {
        wifiPassed = false
        defer {
            joinName = nil
            socket?.cancel()
            socket = nil
            try? send("WIFIC")
        }
        _ = try await ask("WIFIO", "WIFIO", timeout: 10)
        let creds = try await ask("WIFI", "WIFI").components(separatedBy: "&")
        guard creds.count == 2, creds[0].hasPrefix("PKT01"), creds[0] == peer?.name,
            creds[1] == String(Vault.get(keyName).prefix(8))
        else { throw Problem.wifi }
        joinName = creds[0]
        let heartbeat = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { try? send("WPING") }
            }
        }
        defer { heartbeat.cancel() }
        #if HOTSPOT && os(iOS)
            let config = NEHotspotConfiguration(ssid: creds[0], passphrase: creds[1], isWEP: false)
            config.joinOnce = true
            try? await NEHotspotConfigurationManager.shared.apply(config)
        #endif
        let until = Date().addingTimeInterval(50)
        while try await ask("WIFIS", "WIFIS") != "1" {
            guard Date() < until else { throw Problem.wifi }
            try await Task.sleep(for: .seconds(1))
        }
        joinName = nil
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .wifi
        let connection = NWConnection(host: "192.168.200.1", port: 8475, using: parameters)
        socket = connection
        connection.start(queue: .global(qos: .userInitiated))
        try await wait(10) {
            if case .ready = connection.state { return true }
            return false
        }
        let started = Date()
        let size = try await select(file)
        try await Task.sleep(for: .milliseconds(300))
        guard case .ready = connection.state else { throw Problem.wifi }
        try send("U&WIFI")
        var bytes = Data()
        let target = size + Wire.marker.count
        while bytes.count < target {
            guard !interrupted else { throw Problem.disconnected }
            let deadline = DispatchWorkItem { connection.cancel() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: deadline)
            defer { deadline.cancel() }
            let chunk: Data = try await withCheckedThrowingContinuation { continuation in
                connection.receive(
                    minimumIncompleteLength: 1, maximumLength: min(65536, target - bytes.count)
                ) { data, _, _, error in
                    guard error == nil, let data, !data.isEmpty else {
                        continuation.resume(throwing: Problem.wifi)
                        return
                    }
                    continuation.resume(returning: data)
                }
            }
            bytes.append(chunk)
            progress = Double(bytes.count) / Double(target)
        }
        let data = try Wire.verify(
            bytes, expected: size, raw: bytes.count - Wire.marker.count, seconds: file.seconds, wifi: true)
        speed["Wi-Fi"] = Double(size) / max(0.001, -started.timeIntervalSinceNow)
        wifiPassed = true
        try? await wait(3) { inbox.contains { $0.first == "OFF" } }
        return data
    }
}
