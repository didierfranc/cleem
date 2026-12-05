@preconcurrency import CoreBluetooth
import AirzoneKit
import Foundation
#if os(iOS)
import UIKit
#endif

struct DiscoveredDevice: Identifiable {
    let id: UUID
    var name: String
    var rssi: Int
    var advertisedServices: [String]
    var lastSeen: Date
    let peripheral: CBPeripheral
    var isAirzone: Bool { AirzoneUUID.namePrefixes.contains { name.hasPrefix($0) } }
}

struct LogEntry: Identifiable {
    enum Kind: String { case tx = "→", rx = "←", info = "•", error = "⚠︎" }
    let id = UUID()
    let date = Date()
    let kind: Kind
    let text: String
    let hex: String?
}

struct CharacteristicInfo: Identifiable {
    let id: String
    let uuid: String
    let properties: [String]
    var value: Data?
    var isNotifying: Bool
    let characteristic: CBCharacteristic
}

struct ServiceInfo: Identifiable {
    let id: String
    let uuid: String
    var characteristics: [CharacteristicInfo]
}

struct CommandResult: Identifiable {
    var id: String { command }
    let command: String
    let date: Date
    let raw: String
    let tree: JSONNode?
}

/// A topology device (system, zone, outputs…).
struct TopologyDevice: Identifiable, Hashable {
    var id: String { "\(deviceType)-\(systemID)-\(zoneID)" }
    let deviceType: String
    let systemID: Int
    let zoneID: Int
    let raw: [String: String]
}

enum ConnectionState: Equatable {
    case disconnected, connecting, discovering, ready
    case failed(String)

    var label: String {
        switch self {
        case .disconnected: "Disconnected"
        case .connecting: "Connecting…"
        case .discovering: "Discovering GATT…"
        case .ready: "Connected"
        case .failed(let m): "Failed: \(m)"
        }
    }
}

enum BLEError: LocalizedError {
    case notConnected, busy, timeout(String), notSupported, write(String), read(String), disconnected
    var errorDescription: String? {
        switch self {
        case .notConnected: "Not connected"
        case .busy: "A request is already running"
        case .timeout(let c): "No complete response to \(c)"
        case .notSupported: "Command not supported (null buffer)"
        case .write(let m): "Write rejected: \(m)"
        case .read(let m): "Read rejected: \(m)"
        case .disconnected: "Disconnected during request"
        }
    }
}

@MainActor
final class BLEManager: NSObject, ObservableObject {
    @Published var bluetoothState: CBManagerState = .unknown
    @Published var isScanning = false
    @Published var showAllDevices = false
    @Published private(set) var devices: [UUID: DiscoveredDevice] = [:]
    @Published var selectedID: UUID?
    @Published private(set) var connectionState: ConnectionState = .disconnected
    @Published private(set) var connectedID: UUID?
    @Published private(set) var services: [ServiceInfo] = []
    @Published private(set) var maxWrite = 0
    @Published private(set) var log: [LogEntry] = []
    @Published private(set) var results: [String: CommandResult] = [:]
    @Published private(set) var pendingCommand: String?
    @Published private(set) var bleVersion = 0
    @Published private(set) var topology: [TopologyDevice] = []
    /// Parameters read per device (keyed by TopologyDevice.id).
    @Published private(set) var deviceParams: [String: [String: String]] = [:]
    @Published private(set) var deviceProgress: [String: String] = [:]
    @Published private(set) var zonesUpdated: Date?
    /// Reconnects to the last controller and reads info + topology on connection.
    @Published var autoConnect = UserDefaults.standard.object(forKey: "autoConnect") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoConnect, forKey: "autoConnect") }
    }
    private var lastDeviceID: UUID? {
        get { UserDefaults.standard.string(forKey: "lastDevice").flatMap(UUID.init) }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: "lastDevice") }
    }

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var comm: CBCharacteristic?
    private var readContinuation: CheckedContinuation<Data, Error>?
    private var writeContinuation: CheckedContinuation<Void, Error>?

    static let pollInterval: Duration = .milliseconds(90)    // SLEEP_TIME_BETWEEN_REQUEST
    static let afterWrite: Duration = .milliseconds(150)     // sendBlePackage

    /// Demo mode (`-demo` or `CLEEM_DEMO=1`): a simulated controller, no Bluetooth, to try the app and take screenshots.
    static let isDemo = ProcessInfo.processInfo.arguments.contains("-demo")
        || ProcessInfo.processInfo.environment["CLEEM_DEMO"] == "1"
    private let demo: DemoController? = BLEManager.isDemo ? DemoController() : nil

    override init() {
        super.init()
        if demo != nil {
            bluetoothState = .poweredOn
            connectionState = .ready
            info("Demo mode: simulated controller, nothing is sent over Bluetooth")
            Task {
                do {
                    try await perform(.info)
                    try await perform(.topology)
                    refreshZones()
                } catch { fail("Demo: \(error.localizedDescription)") }
            }
            return
        }
        central = CBCentralManager(delegate: self, queue: .main)
    }

    var sortedDevices: [DiscoveredDevice] {
        devices.values
            .filter { showAllDevices || $0.isAirzone }
            .sorted { ($0.isAirzone ? 1 : 0, $0.rssi) > ($1.isAirzone ? 1 : 0, $1.rssi) }
    }

    var connectedDevice: DiscoveredDevice? { connectedID.flatMap { devices[$0] } }
    var isReady: Bool { connectionState == .ready && (comm != nil || demo != nil) }

    // MARK: Scan

    func toggleScan() { isScanning ? stopScan() : startScan() }

    func startScan() {
        guard demo == nil, bluetoothState == .poweredOn else { return }
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        isScanning = true
        info("Scan started")
    }

    func stopScan() {
        central?.stopScan()
        isScanning = false
    }

    // MARK: Connection

    func connect(_ id: UUID) {
        guard let device = devices[id] else { return }
        dropConnection()
        manualDisconnect = false
        idleDisconnected = false
        stopScan()
        peripheral = device.peripheral
        peripheral?.delegate = self
        connectedID = id
        connectionState = .connecting
        lastDeviceID = id
        info("Connecting to \(device.name)…")
        central.connect(device.peripheral)
    }

    /// Disconnection requested by the user: no automatic reconnection afterwards.
    func disconnect() {
        manualDisconnect = true
        idleDisconnected = false
        dropConnection()
    }

    private func dropConnection() {
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        resetConnection(state: .disconnected)
    }

    // MARK: Inactivity
    // The controller accepts only one BLE client at a time: with no activity in the app, the connection
    // is released (for the iPhone, Airzone Cloud…) and re-established as soon as the user comes back.

    static let idleTimeout: Duration = .seconds(180)
    /// Disconnected for inactivity (reconnection happens on the next activity).
    @Published private(set) var idleDisconnected = false
    private var manualDisconnect = false
    private var idleTask: Task<Void, Never>?
    private var lastActivity = Date.distantPast

    /// Call on every user interaction (click, key, return to the foreground).
    func noteActivity() {
        let now = Date()
        guard now.timeIntervalSince(lastActivity) > 5 || idleTask == nil || needsReconnect else { return }
        lastActivity = now
        if needsReconnect { reconnect() }
        scheduleIdleDisconnect()
    }

    /// The app goes to the background.
    /// macOS: the inactivity timer starts now.
    /// iOS: the app is suspended a few seconds later (no background Bluetooth mode), the timer would stop
    /// and iOS would keep the link open: the controller is released right away, once any ongoing
    /// exchange finishes, within the time iOS grants a background task.
    func noteBackground() {
        lastActivity = .distantPast
        guard demo == nil else { return }
        #if os(iOS)
        idleTask?.cancel()
        let app = UIApplication.shared
        let task = BackgroundTask()
        task.id = app.beginBackgroundTask(withName: "Release controller") { [weak self] in
            // Granted time elapsed: disconnect no matter what (called on the main thread).
            MainActor.assumeIsolated {
                self?.releaseForBackground()
                task.end()
            }
        }
        idleTask = Task { [weak self] in
            // At most ~20 s to let an exchange finish (iOS grants ~30 s).
            for _ in 0..<40 {
                guard let self, !Task.isCancelled, self.isBusy else { break }
                try? await Task.sleep(for: .milliseconds(500))
            }
            if !Task.isCancelled { self?.releaseForBackground() }
            task.end()
        }
        #else
        scheduleIdleDisconnect()
        #endif
    }

    private var isBusy: Bool {
        pendingCommand != nil || deviceProgress.values.contains(where: { $0.hasSuffix("…") })
    }

    #if os(iOS)
    @MainActor private final class BackgroundTask {
        var id = UIBackgroundTaskIdentifier.invalid
        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id); id = .invalid
        }
    }

    private func releaseForBackground() {
        idleTask = nil
        guard connectionState != .disconnected, connectedID != nil else { return }
        info("App in background: disconnecting")
        idleDisconnected = true
        dropConnection()
    }
    #endif

    private var needsReconnect: Bool {
        guard autoConnect, !manualDisconnect, lastDeviceID != nil, bluetoothState == .poweredOn else { return false }
        switch connectionState {
        case .disconnected, .failed: return true
        case .connecting, .discovering, .ready: return false
        }
    }

    private func reconnect() {
        guard let id = lastDeviceID else { return }
        info(idleDisconnected ? "Activity: reconnecting" : "Activity: connection lost, reconnecting")
        if devices[id] != nil { connect(id) } else { startScan() }
    }

    private func scheduleIdleDisconnect(after delay: Duration = idleTimeout) {
        idleTask?.cancel()
        guard demo == nil else { return }
        idleTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.idleTimeoutReached()
        }
    }

    private func idleTimeoutReached() {
        idleTask = nil
        guard connectionState != .disconnected, connectedID != nil else { return }
        // Never in the middle of an exchange or a write test: retry a bit later.
        if isBusy {
            scheduleIdleDisconnect(after: .seconds(10)); return
        }
        info("No activity for \(Int(Self.idleTimeout.components.seconds / 60)) min: disconnecting")
        idleDisconnected = true
        dropConnection()
    }

    private func resetConnection(state: ConnectionState) {
        readContinuation?.resume(throwing: BLEError.disconnected); readContinuation = nil
        writeContinuation?.resume(throwing: BLEError.disconnected); writeContinuation = nil
        peripheral = nil
        comm = nil
        services = []
        connectionState = state
        pendingCommand = nil
        bleVersion = 0
    }

    // MARK: Requests (APK transport: multipart, re-read, next)

    /// Runs a request from the UI; the result is stored in `results`.
    /// Schedules read by `info_ws_sched` (read-only).
    var scheduleList: AirzoneScheduleList? {
        results[AirzoneRequest.schedules.label].flatMap { AirzoneScheduleList.parse($0.raw) }
    }

    func run(_ request: AirzoneRequest) {
        Task {
            do { _ = try await perform(request) } catch { fail("\(request.label): \(error.localizedDescription)") }
        }
    }

    @discardableResult
    func perform(_ request: AirzoneRequest) async throws -> [String: Any] {
        guard isReady else { throw BLEError.notConnected }
        try await waitIdle()
        pendingCommand = request.label
        defer { pendingCommand = nil }

        let payload = try request.payload()
        let (obj, raw) = try await exchange(payload, label: request.label, timeout: request.timeout)
        results[request.label] = CommandResult(command: request.label, date: Date(), raw: raw,
                                               tree: JSONNode.build(key: request.label, obj))
        if !request.isExpectedResponse(obj) { fail("\(request.label): unexpected response") }

        switch request {
        case .info:
            if let v = (obj["general"] as? [String: Any])?["ble_version"] as? Int {
                bleVersion = v
                info("ble_version \(v): sending \(v >= 3 ? "multipart base64" : "raw")")
            }
        case .topology:
            topology = (obj["devices"] as? [[String: Any]] ?? []).map(Self.topologyDevice)
            info("Topology: \(topology.count) device(s)")
        default: break
        }
        return obj
    }

    /// Reads all "advanced" parameters of a device (getparams, then get in batches of 10).
    func readAllParams(of device: TopologyDevice) {
        Task {
            do {
                deviceProgress[device.id] = "listing…"
                let list = try await perform(.paramList(systemID: device.systemID, zoneID: device.zoneID,
                                                        deviceType: device.deviceType, type: "advanced"))
                let names = ((list["infoparams"] as? [String: Any])?["params"] as? [String]) ?? []
                info("\(device.deviceType): \(names.count) parameters")
                var values: [String: String] = [:]
                let size = AirzoneRequest.maxParamsPerRequest
                let batches = stride(from: 0, to: names.count, by: size).map { Array(names[$0..<min($0 + size, names.count)]) }
                for (i, batch) in batches.enumerated() {
                    deviceProgress[device.id] = "values \(i + 1)/\(batches.count)…"
                    let r = try await perform(.paramValues(systemID: device.systemID, zoneID: device.zoneID,
                                                           deviceType: device.deviceType, params: batch))
                    let params = ((r["info"] as? [String: Any])?["params"] as? [String: Any]) ?? [:]
                    for (k, v) in params { values[k] = Self.describe(v) }
                    deviceParams[device.id] = values
                }
                deviceProgress[device.id] = nil
            } catch {
                deviceProgress[device.id] = "error"
                fail("\(device.deviceType): \(error.localizedDescription)")
            }
        }
    }

    static let zoneStateParams = [
        "zona_modooper_on", "zona_modooper_modo", "zona_tempconsigna_tempconsigna", "zona_templocal_templocal",
        "zona_real_setpoint", "zona_real_heatsetpoint", "zona_real_coolsetpoint",
        "zona_consignacalorconfort_consigna", "zona_consignafrioconfort_consigna", "zona_modos",
    ]
    static let systemStateParams = [
        "sys_modooper_modo", "sys_modos", "sys_modo_basico_modo", "sys_consigna_maq", "sys_workingtemp",
        "sys_range_sp_cool", "sys_range_sp_hot", "sys_modooper_modoauto",
    ]

    /// Reads a list of named parameters (get request, read-only).
    func readParams(_ names: [String], of device: TopologyDevice) {
        Task {
            do {
                var values = deviceParams[device.id] ?? [:]
                let size = AirzoneRequest.maxParamsPerRequest
                for start in stride(from: 0, to: names.count, by: size) {
                    deviceProgress[device.id] = "reading…"
                    let batch = Array(names[start..<min(start + size, names.count)])
                    let r = try await perform(.paramValues(systemID: device.systemID, zoneID: device.zoneID,
                                                           deviceType: device.deviceType, params: batch))
                    let params = ((r["info"] as? [String: Any])?["params"] as? [String: Any]) ?? [:]
                    for (k, v) in params { values[k] = Self.describe(v) }
                    let missing = batch.filter { params[$0] == nil }
                    if !missing.isEmpty { info("Not returned: \(missing.joined(separator: ", "))") }
                    deviceParams[device.id] = values
                }
                deviceProgress[device.id] = nil
            } catch {
                deviceProgress[device.id] = "error"
                fail("\(device.deviceType): \(error.localizedDescription)")
            }
        }
    }

    /// Restricted zone setpoint write; returns the value confirmed by the controller.
    @discardableResult
    func write(_ w: ZoneSetpointWrite) async throws -> String? {
        let params = try await writeRaw(w.payload(), label: "set setpoint z\(w.zoneID) = \(w.valueText)")
        return params?["zona_tempconsigna_tempconsigna"].map(Self.describe)
    }

    func write(_ w: ZonePowerWrite) async throws {
        _ = try await writeRaw(w.payload(), label: "set power z\(w.zoneID) = \(w.on ? 1 : 0)")
    }

    func write(_ w: ZoneModeWrite) async throws {
        _ = try await writeRaw(w.payload(), label: "set mode z\(w.zoneID) = \(w.mode.rawValue) (\(w.mode.label))")
    }

    /// Zone exposing the mode list (non-empty zona_modos): the master thermostat.
    var modeZone: TopologyDevice? {
        zoneDevices.first { !(zoneState($0)?.availableModes.isEmpty ?? true) }
    }

    func setMode(_ d: TopologyDevice, to mode: AirzoneMode) {
        Task {
            do {
                guard let available = zoneState(d)?.availableModes, !available.isEmpty else {
                    fail("Zone \(d.zoneID): zona_modos not read"); return
                }
                deviceProgress[d.id] = "writing…"
                try await write(ZoneModeWrite(systemID: d.systemID, zoneID: d.zoneID, mode: mode, available: available))
                try await Task.sleep(for: .seconds(1.5))
                let after = try await readSetpoint(d)
                let ok = after["zona_modooper_modo"] == String(mode.rawValue)
                (ok ? info : fail)("Zone \(d.zoneID): mode=\(after["zona_modooper_modo"] ?? "?") \(ok ? "confirmed" : "NOT confirmed")")
                deviceProgress[d.id] = nil
                refreshZones()
            } catch {
                deviceProgress[d.id] = "error"
                fail("Zone \(d.zoneID) mode: \(error.localizedDescription)")
            }
        }
    }

    /// Round-trip mode test: switches to fan, re-reads, restores the original mode, re-reads.
    func modeRoundTrip(_ d: TopologyDevice) {
        Task {
            info("=== WRITE TEST mode zone \(d.zoneID) ===")
            var original: AirzoneMode?
            do {
                let before = try await readSetpoint(d)
                let available = ZoneState(params: before).availableModes
                guard let code = before["zona_modooper_modo"].flatMap(Int.init), let orig = AirzoneMode(rawValue: code),
                      AirzoneMode.selectable.contains(orig) else {
                    fail("TEST: mode unreadable or not selectable, aborting"); return
                }
                original = orig
                let target: AirzoneMode = orig == .fan ? .heat : .fan
                info("TEST: before mode=\(orig.rawValue) → \(target.rawValue)")
                try await write(ZoneModeWrite(systemID: d.systemID, zoneID: d.zoneID, mode: target, available: available))
                try await Task.sleep(for: .seconds(2))
                let mid = try await readSetpoint(d)
                info("TEST: re-read mode=\(mid["zona_modooper_modo"] ?? "?") power=\(mid["zona_modooper_on"] ?? "?") setpoint=\(mid["zona_tempconsigna_tempconsigna"] ?? "?")")
                try await write(ZoneModeWrite(systemID: d.systemID, zoneID: d.zoneID, mode: orig, available: available))
                try await Task.sleep(for: .seconds(2))
                let after = try await readSetpoint(d)
                let restored = after["zona_modooper_modo"] == String(orig.rawValue)
                (restored ? info : fail)("TEST: final mode=\(after["zona_modooper_modo"] ?? "?") — \(restored ? "initial state restored" : "INITIAL STATE NOT RESTORED")")
                refreshZones()
            } catch {
                fail("TEST interrupted: \(error.localizedDescription)\(original.map { " — check original mode \($0.rawValue)" } ?? "")")
            }
        }
    }

    // MARK: Schedules (mod_ws_sched / del_ws_sched, tested on a real controller)

    @discardableResult
    private func scheduleCommand(_ payload: String, label: String) async throws -> [String: Any] {
        guard isReady else { throw BLEError.notConnected }
        try await waitIdle()
        pendingCommand = label
        defer { pendingCommand = nil }
        let (obj, raw) = try await exchange(payload, label: label, timeout: .seconds(30))
        results[label] = CommandResult(command: label, date: Date(), raw: raw, tree: JSONNode.build(key: label, obj))
        return obj
    }

    /// Sets the controller clock (set_local_time, official app format). Sent on demand only.
    @Published private(set) var lastTimeSet: Date?

    func setControllerTime() async throws {
        let w = LocalTimeWrite()
        info("Controller clock: sending local_time \(w.localTime) (utc_offset \(w.utcOffset))")
        try await scheduleCommand(w.payload(), label: "set_local_time")
        lastTimeSet = w.date
        info("Controller clock: set_local_time acknowledged")
    }

    func saveSchedule(_ w: ScheduleWrite) async throws {
        let obj = try await scheduleCommand(try w.payload(), label: "mod_ws_sched #\(w.number)")
        guard obj["sched"] != nil else { throw BLEError.read("mod_ws_sched: no sched in response") }
    }

    func deleteSchedule(_ number: Int) async throws {
        try await scheduleCommand(try ScheduleDelete(number: number).payload(), label: "del_ws_sched #\(number)")
    }

    /// Sends a schedule, then re-reads the list.
    func commitSchedule(_ w: ScheduleWrite) async throws {
        info("Schedule #\(w.number) \"\(w.name)\": saving")
        try await saveSchedule(w)
        try await perform(.schedules)
    }

    /// Deletes a schedule, then re-reads the list.
    func removeSchedule(_ number: Int) async throws {
        info("Schedule #\(number): deleting")
        try await deleteSchedule(number)
        try await perform(.schedules)
    }

    /// Setpoint bounds read from the controller (first zone that provides them).
    var setpointRange: ClosedRange<Double>? { zoneDevices.lazy.compactMap { self.zoneState($0)?.range }.first }

    /// Round-trip test: creates a disabled schedule (zone 4, Saturday 03:00, off), re-reads,
    /// deletes it, re-reads. A single deletion attempt on failure.
    func scheduleRoundTrip() {
        Task {
            info("=== WRITE TEST schedules ===")
            var created: Int?
            do {
                try await perform(.schedules)
                guard let before = scheduleList else { fail("TEST: schedules unreadable, aborting"); return }
                let used = Set(before.schedules.map(\.number))
                guard let number = (0..<ScheduleWrite.maxCount).first(where: { !used.contains($0) }) else {
                    fail("TEST: no free schedule slot, aborting"); return
                }
                guard let zone = zoneDevices.first(where: { $0.zoneID == 4 }) ?? zoneDevices.last else {
                    fail("TEST: no zone in topology, aborting"); return
                }
                let w = try ScheduleWrite(number: number, name: "Cleem Test", enabled: false,
                                          zones: [.init(systemID: zone.systemID, zoneID: zone.zoneID)],
                                          days: [5], hour: 3, minutes: 0, power: false)
                info("TEST: before \(before.schedules.count) schedule(s); creating #\(number) (disabled)")
                try await saveSchedule(w)
                created = number
                try await Task.sleep(for: .seconds(1.5))
                try await perform(.schedules)
                let mid = scheduleList?.schedules.first { $0.number == number }
                if let mid {
                    info("TEST: read back #\(number) name=\(mid.name ?? "-") type=\(mid.type) enabled=\(mid.enabled.map(String.init) ?? "?") days=\(mid.days) time=\(mid.timeLabel ?? "?") zones=\(mid.zones.map(\.zoneID)) exec=\(mid.exec)")
                } else {
                    fail("TEST: #\(number) not found on re-read")
                }
                try await deleteSchedule(number)
                created = nil
                try await Task.sleep(for: .seconds(1.5))
                try await perform(.schedules)
                let after = scheduleList?.schedules ?? []
                let restored = Set(after.map(\.number)) == used
                (restored ? info : fail)("TEST: after delete \(after.count) schedule(s) — \(restored ? "initial state restored" : "INITIAL STATE NOT RESTORED")")
            } catch {
                fail("TEST interrupted: \(error.localizedDescription)")
                if let created {
                    do {
                        try await deleteSchedule(created)
                        try await perform(.schedules)
                        info("TEST: cleanup — deleted #\(created)")
                    } catch {
                        fail("TEST: cleanup failed — delete schedule #\(created) manually")
                    }
                }
            }
        }
    }

    private func writeRaw(_ payload: String, label: String) async throws -> [String: Any]? {
        guard isReady else { throw BLEError.notConnected }
        try await waitIdle()
        pendingCommand = label
        defer { pendingCommand = nil }
        let (obj, raw) = try await exchange(payload, label: label, timeout: .seconds(20))
        results[label] = CommandResult(command: label, date: Date(), raw: raw, tree: JSONNode.build(key: label, obj))
        guard let params = (obj["info"] as? [String: Any])?["params"] as? [String: Any] else {
            fail("\(label): response without info.params")
            return nil
        }
        return params
    }

    // MARK: Zone names (local)
    // Renaming a zone changes nothing on the controller: the name is kept on this device only.

    /// Separate key in demo mode, so as not to mix with the real installation's names.
    private static let namesKey = isDemo ? "demoZoneNames" : "zoneNames"
    @Published private(set) var customNames: [String: String] =
        UserDefaults.standard.dictionary(forKey: BLEManager.namesKey) as? [String: String] ?? [:]

    /// Displayed name: the local name if any, otherwise the controller's.
    func name(of d: TopologyDevice) -> String {
        if let custom = customNames[d.id] { return custom }
        if let n = d.raw["name"], !n.isEmpty { return n.localizedCapitalized }
        return d.deviceType == "az_zone" ? "Zone \(d.zoneID)" : d.deviceType
    }

    /// Original name, the controller's.
    func controllerName(of d: TopologyDevice) -> String {
        if let n = d.raw["name"], !n.isEmpty { return n.localizedCapitalized }
        return d.deviceType == "az_zone" ? "Zone \(d.zoneID)" : d.deviceType
    }

    func hasCustomName(_ d: TopologyDevice) -> Bool { customNames[d.id] != nil }

    /// Local name; empty or equal to the controller's name: reverts to the controller's name.
    func rename(_ d: TopologyDevice, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        customNames[d.id] = trimmed.isEmpty || trimmed == controllerName(of: d) ? nil : String(trimmed.prefix(40))
        UserDefaults.standard.set(customNames, forKey: Self.namesKey)
    }

    // MARK: Zone control

    var zoneDevices: [TopologyDevice] { topology.filter { $0.deviceType == "az_zone" }.sorted { $0.zoneID < $1.zoneID } }

    func zoneState(_ d: TopologyDevice) -> ZoneState? {
        guard let p = deviceParams[d.id], p["zona_modooper_on"] != nil else { return nil }
        return ZoneState(params: p)
    }

    func refreshZones() {
        Task {
            for d in zoneDevices {
                do { _ = try await readSetpoint(d) } catch { fail("Zone \(d.zoneID): \(error.localizedDescription)") }
            }
            zonesUpdated = Date()
        }
    }

    func setSetpoint(_ d: TopologyDevice, to value: Double) {
        Task {
            guard let range = zoneState(d)?.range else { fail("Zone \(d.zoneID): setpoint bounds not read"); return }
            do {
                deviceProgress[d.id] = "writing…"
                try await write(ZoneSetpointWrite(systemID: d.systemID, zoneID: d.zoneID, celsius: value, allowed: range))
                try await Task.sleep(for: .seconds(1.5))
                let after = try await readSetpoint(d)
                let ok = after["zona_tempconsigna_tempconsigna"].flatMap(Double.init) == value
                (ok ? info : fail)("Zone \(d.zoneID): setpoint \(after["zona_tempconsigna_tempconsigna"] ?? "?") \(ok ? "confirmed" : "NOT confirmed (requested \(value))")")
                deviceProgress[d.id] = nil
            } catch {
                deviceProgress[d.id] = "error"
                fail("Zone \(d.zoneID) setpoint: \(error.localizedDescription)")
            }
        }
    }

    func setPower(_ d: TopologyDevice, on: Bool) {
        Task {
            do {
                deviceProgress[d.id] = "writing…"
                try await write(ZonePowerWrite(systemID: d.systemID, zoneID: d.zoneID, on: on))
                try await Task.sleep(for: .seconds(1.5))
                let after = try await readSetpoint(d)
                let ok = after["zona_modooper_on"] == (on ? "1" : "0")
                (ok ? info : fail)("Zone \(d.zoneID): power=\(after["zona_modooper_on"] ?? "?") \(ok ? "confirmed" : "NOT confirmed")")
                deviceProgress[d.id] = nil
            } catch {
                deviceProgress[d.id] = "error"
                fail("Zone \(d.zoneID) power: \(error.localizedDescription)")
            }
        }
    }

    /// Round-trip power test: toggles the state, re-reads, restores, re-reads.
    func powerRoundTrip(_ d: TopologyDevice) {
        Task {
            info("=== WRITE TEST power zone \(d.zoneID) ===")
            var original: Bool?
            do {
                let before = try await readSetpoint(d)
                guard let v = before["zona_modooper_on"], v == "0" || v == "1" else {
                    fail("TEST: power state unreadable, aborting"); return
                }
                let orig = v == "1"
                original = orig
                info("TEST: before power=\(v) → \(orig ? 0 : 1)")
                try await write(ZonePowerWrite(systemID: d.systemID, zoneID: d.zoneID, on: !orig))
                try await Task.sleep(for: .seconds(2))
                let mid = try await readSetpoint(d)
                info("TEST: re-read power=\(mid["zona_modooper_on"] ?? "?") mode=\(mid["zona_modooper_modo"] ?? "?") setpoint=\(mid["zona_tempconsigna_tempconsigna"] ?? "?")")
                try await write(ZonePowerWrite(systemID: d.systemID, zoneID: d.zoneID, on: orig))
                try await Task.sleep(for: .seconds(2))
                let after = try await readSetpoint(d)
                let restored = after["zona_modooper_on"] == (orig ? "1" : "0")
                (restored ? info : fail)("TEST: final power=\(after["zona_modooper_on"] ?? "?") — \(restored ? "initial state restored" : "INITIAL STATE NOT RESTORED")")
            } catch {
                fail("TEST interrupted: \(error.localizedDescription)\(original.map { " — check original power \($0 ? 1 : 0)" } ?? "")")
            }
        }
    }

    private func readSetpoint(_ d: TopologyDevice) async throws -> [String: String] {
        let r = try await perform(.paramValues(systemID: d.systemID, zoneID: d.zoneID, deviceType: d.deviceType, params: [
            "zona_tempconsigna_tempconsigna", "zona_real_setpoint", "zona_templocal_templocal", "zona_modooper_on",
            "zona_modooper_modo", "sys_tempminconsigna_tempminconsigna", "sys_tempmaxconsigna_tempmaxconsigna",
            "zona_batcob_bateria", "zona_batcob_cobertura", "zona_modos",
        ]))
        let p = ((r["info"] as? [String: Any])?["params"] as? [String: Any]) ?? [:]
        var out: [String: String] = [:]
        for (k, v) in p { out[k] = Self.describe(v) }
        var all = deviceParams[d.id] ?? [:]
        all.merge(out) { $1 }
        deviceParams[d.id] = all
        return out
    }

    /// Round-trip write test: reads, writes a nearby setpoint within bounds, re-reads, restores, re-reads.
    func setpointRoundTrip(_ d: TopologyDevice) {
        guard d.deviceType == "az_zone" else { return }
        Task {
            info("=== WRITE TEST setpoint zone \(d.zoneID) ===")
            var original: Double?
            do {
                deviceProgress[d.id] = "test: reading…"
                let before = try await readSetpoint(d)
                guard let orig = before["zona_tempconsigna_tempconsigna"].flatMap(Double.init),
                      let lo = before["sys_tempminconsigna_tempminconsigna"].flatMap(Double.init),
                      let hi = before["sys_tempmaxconsigna_tempmaxconsigna"].flatMap(Double.init) else {
                    fail("TEST: setpoint or bounds unreadable, aborting"); deviceProgress[d.id] = nil; return
                }
                original = orig
                let target = orig < lo ? lo : (orig + 0.5 <= hi ? orig + 0.5 : orig - 0.5)
                info("TEST: before setpoint=\(orig) effective=\(before["zona_real_setpoint"] ?? "?") bounds=\(lo)…\(hi) → target \(target)")

                deviceProgress[d.id] = "test: writing \(target)…"
                let ack = try await write(ZoneSetpointWrite(systemID: d.systemID, zoneID: d.zoneID, celsius: target, allowed: lo...hi))
                info("TEST: controller ack setpoint=\(ack ?? "none")")
                try await Task.sleep(for: .seconds(2))
                let mid = try await readSetpoint(d)
                info("TEST: re-read setpoint=\(mid["zona_tempconsigna_tempconsigna"] ?? "?") effective=\(mid["zona_real_setpoint"] ?? "?")")

                deviceProgress[d.id] = "test: restoring \(orig)…"
                let ack2 = try await write(ZoneSetpointWrite(systemID: d.systemID, zoneID: d.zoneID, celsius: orig,
                                                              allowed: lo...hi, restoring: orig))
                info("TEST: restore ack setpoint=\(ack2 ?? "none")")
                try await Task.sleep(for: .seconds(2))
                let after = try await readSetpoint(d)
                let restored = after["zona_tempconsigna_tempconsigna"].flatMap(Double.init) == orig
                (restored ? info : fail)("TEST: final setpoint=\(after["zona_tempconsigna_tempconsigna"] ?? "?") — \(restored ? "initial state restored" : "INITIAL STATE NOT RESTORED")")
                deviceProgress[d.id] = nil
            } catch {
                fail("TEST interrupted: \(error.localizedDescription)\(original.map { " — check original setpoint \($0)" } ?? "")")
                deviceProgress[d.id] = "error"
            }
        }
    }

    /// Simple queue: one BLE request at a time, the next ones wait their turn.
    private func waitIdle() async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(60)
        while pendingCommand != nil {
            guard clock.now < deadline else { throw BLEError.busy }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func exchange(_ payload: String, label: String, timeout: Duration) async throws -> ([String: Any], String) {
        if let demo {
            logEntry(.tx, payload, hex: nil)
            try await Task.sleep(for: .milliseconds(150))
            let raw = demo.respond(to: payload)
            logEntry(.rx, raw, hex: nil)
            return (try AirzoneProtocol.parse(raw), raw)
        }
        let frames = BLEFraming.frames(for: payload, bleVersion: bleVersion)
        logEntry(.tx, payload, hex: nil)
        if frames[0] != payload { info("\(label): \(frames.count) multipart frame(s)") }
        for frame in frames {
            try await write(frame)
            try await Task.sleep(for: Self.afterWrite)
        }

        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        var lastWritten = frames.last!
        var previousChunk: String?
        var accumulated = ""
        var nextCount = 0

        while clock.now < deadline {
            let data = try await read()
            if data.count <= 1 && data.first == 0 { throw BLEError.notSupported }
            guard let chunk = AirzoneProtocol.decodeBuffer(data), !chunk.isEmpty,
                  chunk != lastWritten, chunk != previousChunk else {   // empty, echo or already received packet
                try await Task.sleep(for: Self.pollInterval); continue
            }
            previousChunk = chunk
            accumulated += chunk
            logEntry(.rx, chunk, hex: AirzoneProtocol.hex(data))
            if let obj = try? AirzoneProtocol.parse(accumulated) {
                if nextCount > 0 { info("\(label): complete in \(nextCount + 1) packets, \(accumulated.utf8.count) bytes") }
                return (obj, accumulated)
            }
            guard bleVersion > 0 else { accumulated = ""; continue }
            nextCount += 1
            try await write(BLEFraming.next)
            lastWritten = BLEFraming.next
            try await Task.sleep(for: Self.afterWrite)
        }
        throw BLEError.timeout(label)
    }

    private func write(_ text: String) async throws {
        guard let peripheral, let comm else { throw BLEError.notConnected }
        let data = Data(text.utf8)
        guard maxWrite == 0 || data.count <= maxWrite else { throw BLEError.write("\(data.count) > \(maxWrite) bytes") }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            writeContinuation = c
            peripheral.writeValue(data, for: comm, type: .withResponse)
        }
    }

    private func read() async throws -> Data {
        guard let peripheral, let comm else { throw BLEError.notConnected }
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data, Error>) in
            readContinuation = c
            peripheral.readValue(for: comm)
        }
    }

    func read(_ characteristic: CBCharacteristic) {
        guard pendingCommand == nil else { return }
        peripheral?.readValue(for: characteristic)
    }

    func setNotify(_ on: Bool, for characteristic: CBCharacteristic) {
        peripheral?.setNotifyValue(on, for: characteristic)
    }

    func clearLog() { log.removeAll() }

    // MARK: Utilities

    private static func topologyDevice(_ d: [String: Any]) -> TopologyDevice {
        func int(_ k: String) -> Int? { (d[k] as? Int) ?? Int(d[k] as? String ?? "") }
        return TopologyDevice(
            deviceType: d["device_type"] as? String ?? "?",
            systemID: int("systemid") ?? 1,
            zoneID: int("zoneid") ?? int("zone_number") ?? 0,
            raw: d.mapValues(describe))
    }

    static func describe(_ v: Any) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        if let data = try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys, .fragmentsAllowed]) {
            return String(decoding: data, as: UTF8.self)
        }
        return String(describing: v)
    }

    private func updateValue(_ data: Data?, for characteristic: CBCharacteristic) {
        for s in services.indices {
            for c in services[s].characteristics.indices where services[s].characteristics[c].characteristic === characteristic {
                services[s].characteristics[c].value = data
                services[s].characteristics[c].isNotifying = characteristic.isNotifying
            }
        }
    }

    private func info(_ text: String) { logEntry(.info, text, hex: nil) }
    private func fail(_ text: String) { logEntry(.error, text, hex: nil) }
    private func logEntry(_ kind: LogEntry.Kind, _ text: String, hex: String?) {
        let entry = LogEntry(kind: kind, text: text, hex: hex)
        log.append(entry)
        if log.count > 3000 { log.removeFirst(log.count - 3000) }
        JournalFile.shared.write(entry)
    }

    fileprivate static func propertyNames(_ p: CBCharacteristicProperties) -> [String] {
        var names: [String] = []
        if p.contains(.read) { names.append("read") }
        if p.contains(.write) { names.append("write") }
        if p.contains(.writeWithoutResponse) { names.append("writeNoResp") }
        if p.contains(.notify) { names.append("notify") }
        if p.contains(.indicate) { names.append("indicate") }
        if p.contains(.authenticatedSignedWrites) { names.append("signedWrite") }
        return names
    }
}

// MARK: - CBCentralManagerDelegate

extension BLEManager: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            bluetoothState = central.state
            if central.state == .poweredOn { startScan() } else { isScanning = false }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        MainActor.assumeIsolated {
            let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
            guard !name.isEmpty || showAllDevices else { return }
            let uuids = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?.map(\.uuidString) ?? []
            let rssi = RSSI.intValue == 127 ? (devices[peripheral.identifier]?.rssi ?? -127) : RSSI.intValue
            if devices[peripheral.identifier] == nil, AirzoneUUID.namePrefixes.contains(where: { name.hasPrefix($0) }) {
                info("Found \(name) (\(rssi) dBm, \(peripheral.identifier.uuidString)) services=\(uuids)")
            }
            let isNew = devices[peripheral.identifier] == nil
            defer {
                if isNew, autoConnect, peripheral.identifier == lastDeviceID, connectedID == nil {
                    selectedID = peripheral.identifier
                    connect(peripheral.identifier)
                }
            }
            devices[peripheral.identifier] = DiscoveredDevice(
                id: peripheral.identifier, name: name.isEmpty ? "(unnamed)" : name, rssi: rssi,
                advertisedServices: uuids.isEmpty ? (devices[peripheral.identifier]?.advertisedServices ?? []) : uuids,
                lastSeen: Date(), peripheral: peripheral)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            connectionState = .discovering
            maxWrite = peripheral.maximumWriteValueLength(for: .withResponse)
            info("Connected, max write \(maxWrite) bytes")
            peripheral.discoverServices(nil)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            fail("Connection failed: \(error?.localizedDescription ?? "?")")
            resetConnection(state: .failed(error?.localizedDescription ?? "connection failed"))
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral.identifier == connectedID else { return }
            if let error {
                fail("Disconnected: \(error.localizedDescription)")
                resetConnection(state: .failed(error.localizedDescription))
            } else {
                info("Disconnected")
                resetConnection(state: .disconnected)
            }
        }
    }
}

// MARK: - CBPeripheralDelegate

extension BLEManager: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            if let error { fail("Services: \(error.localizedDescription)"); return }
            let list = peripheral.services ?? []
            info("\(list.count) service(s): \(list.map(\.uuid.uuidString).joined(separator: ", "))")
            for service in list { peripheral.discoverCharacteristics(nil, for: service) }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            if let error { fail("Characteristics: \(error.localizedDescription)"); return }
            let chars = (service.characteristics ?? []).map { c in
                CharacteristicInfo(id: "\(service.uuid.uuidString)/\(c.uuid.uuidString)", uuid: c.uuid.uuidString,
                                   properties: Self.propertyNames(c.properties), value: c.value,
                                   isNotifying: c.isNotifying, characteristic: c)
            }
            services.removeAll { $0.id == service.uuid.uuidString }
            services.append(ServiceInfo(id: service.uuid.uuidString, uuid: service.uuid.uuidString, characteristics: chars))
            info("Service \(service.uuid.uuidString): \(chars.map { "\($0.uuid) [\($0.properties.joined(separator: ","))]" }.joined(separator: ", "))")

            if let c = service.characteristics?.first(where: { $0.uuid == CBUUID(string: AirzoneUUID.comm) }) {
                comm = c
                connectionState = .ready
                info("Ready: C300 found (responses by polling)")
                if autoConnect {
                    Task {
                        do {
                            try await perform(.info)
                            if topology.isEmpty { try await perform(.topology) }
                            refreshZones()
                        }
                        catch { fail("Initial read: \(error.localizedDescription)") }
                    }
                }
            } else if comm == nil {
                fail("C300 characteristic not found")
                connectionState = .failed("C300 not found")
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            if let error {
                if let c = readContinuation { readContinuation = nil; c.resume(throwing: BLEError.read(error.localizedDescription)) }
                else { fail("Read \(characteristic.uuid.uuidString): \(error.localizedDescription)") }
                return
            }
            let data = characteristic.value ?? Data()
            updateValue(data, for: characteristic)
            if characteristic === comm, let c = readContinuation {
                readContinuation = nil
                c.resume(returning: data)
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard let c = writeContinuation else { return }
            writeContinuation = nil
            if let error { c.resume(throwing: BLEError.write(error.localizedDescription)) } else { c.resume() }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            if let error { fail("Notifications \(characteristic.uuid.uuidString): \(error.localizedDescription)") }
            updateValue(characteristic.value, for: characteristic)
        }
    }
}

/// Readable zone state, from the raw parameters.
struct ZoneState {
    let params: [String: String]
    var on: Bool { params["zona_modooper_on"] == "1" }
    var setpoint: Double? { params["zona_tempconsigna_tempconsigna"].flatMap(Double.init) }
    var effective: Double? { params["zona_real_setpoint"].flatMap(Double.init) }
    var ambient: Double? { params["zona_templocal_templocal"].flatMap(Double.init) }
    var modeCode: String? { params["zona_modooper_modo"] }
    /// Bounds read from the controller; nil until read (no adjustment possible).
    var range: ClosedRange<Double>? {
        guard let lo = params["sys_tempminconsigna_tempminconsigna"].flatMap(Double.init),
              let hi = params["sys_tempmaxconsigna_tempmaxconsigna"].flatMap(Double.init), hi >= lo else { return nil }
        return lo...hi
    }
    var battery: String? { params["zona_batcob_bateria"] }
    var coverage: String? { params["zona_batcob_cobertura"] }
    var name: String? { params["zona_name"] }

    var mode: AirzoneMode? { modeCode.flatMap(Int.init).flatMap(AirzoneMode.init(rawValue:)) }
    /// `zona_modos` codes (only the master zone returns them).
    var availableModes: [Int] {
        guard let raw = params["zona_modos"], let data = raw.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [Int] else { return [] }
        return list
    }
}
