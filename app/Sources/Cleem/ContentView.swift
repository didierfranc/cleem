import AirzoneKit
import CoreBluetooth
import SwiftUI

// MARK: - Window

enum ExpertPane: Hashable {
    case overview, bluetooth, schedules, device(String), responses, journal
}

struct ExpertView: View {
    @EnvironmentObject var ble: BLEManager
    #if os(macOS)
    @State private var pane: ExpertPane? = .overview
    #else
    /// On iPhone, an empty selection opens the section list first.
    @State private var pane: ExpertPane?
    #endif

    var body: some View {
        NavigationSplitView {
            ExpertSidebar(pane: $pane)
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 320)
        } detail: {
            switch pane ?? .overview {
            case .overview: OverviewPane()
            case .bluetooth: BluetoothPane()
            case .schedules: SchedulesPane()
            case .device(let id):
                if let device = ble.topology.first(where: { $0.id == id }) {
                    DevicePane(device: device).id(id)
                } else {
                    ContentUnavailableView("Device missing", systemImage: "questionmark.square.dashed",
                                           description: Text("It no longer appears in the topology."))
                }
            case .responses: ResponsesPane()
            case .journal: JournalPane()
            }
        }
        #if os(macOS)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        #endif
    }
}

// MARK: - Sidebar

struct ExpertSidebar: View {
    @EnvironmentObject var ble: BLEManager
    @Binding var pane: ExpertPane?
    #if os(iOS)
    @Environment(\.dismiss) private var dismiss
    #endif

    var body: some View {
        List(selection: $pane) {
            Section("Controller") {
                Label("Overview", systemImage: "gauge.with.dots.needle.33percent").tag(ExpertPane.overview)
                Label("Bluetooth", systemImage: "antenna.radiowaves.left.and.right").tag(ExpertPane.bluetooth)
                Label("Schedules", systemImage: "calendar.badge.clock")
                    .badge(ble.scheduleList?.schedules.count ?? 0)
                    .tag(ExpertPane.schedules)
            }
            Section("Devices") {
                if ble.topology.isEmpty {
                    Text("Topology not read").foregroundStyle(.tertiary)
                }
                ForEach(ble.topology) { device in
                    HStack {
                        Label(ble.name(of: device), systemImage: device.symbol)
                        Spacer()
                        if ble.deviceProgress[device.id] != nil {
                            ProgressView().controlSize(.mini)
                        } else if let n = ble.deviceParams[device.id]?.count, n > 0 {
                            Text("\(n)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    .tag(ExpertPane.device(device.id))
                }
            }
            Section("Tools") {
                Label("Responses", systemImage: "curlybraces")
                    .badge(ble.results.count)
                    .tag(ExpertPane.responses)
                Label("Log", systemImage: "text.alignleft").tag(ExpertPane.journal)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { ConnectionCard() }
        #if os(iOS)
        .navigationTitle("Expert Mode")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
        #endif
    }
}

struct ConnectionCard: View {
    @EnvironmentObject var ble: BLEManager

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(dotColor).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(ble.connectedDevice?.name ?? "No controller").font(.callout.weight(.semibold)).lineLimit(1)
                Text(ble.isReady && ble.pendingCommand != nil ? "Syncing…"
                     : ble.idleDisconnected ? "Idle — reconnects on activity" : ble.connectionState.label)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if let rssi = ble.connectedDevice?.rssi { SignalBars(rssi: rssi) }
            if ble.connectedID != nil {
                Button { ble.disconnect() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                    .help("Disconnect")
            } else if let d = ble.sortedDevices.first(where: \.isAirzone) {
                Button("Connect") { ble.connect(d.id) }.controlSize(.small)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
        .padding(10)
    }

    private var dotColor: Color {
        switch ble.connectionState {
        case .ready: .green
        case .connecting, .discovering: .orange
        case .failed: .red
        case .disconnected: .secondary
        }
    }
}

// MARK: - Overview

struct OverviewPane: View {
    @EnvironmentObject var ble: BLEManager
    private let requests: [AirzoneRequest] = [.info, .extraInfo, .topology, .services, .schedules]

    var body: some View {
        Form {
            Section("Connection") {
                LabeledContent("Controller", value: ble.connectedDevice?.name ?? "—")
                LabeledContent("State", value: ble.connectionState.label)
                LabeledContent("Signal") {
                    if let rssi = ble.connectedDevice?.rssi {
                        HStack(spacing: 6) { Text("\(rssi) dBm"); SignalBars(rssi: rssi) }
                    } else { Text("—") }
                }
                LabeledContent("Max write", value: ble.maxWrite > 0 ? "\(ble.maxWrite) bytes" : "—")
                LabeledContent("Transport", value: ble.bleVersion > 0
                               ? "ble_version \(ble.bleVersion) · \(ble.bleVersion >= 3 ? "multipart base64" : "raw")" : "—")
                LabeledContent("macOS identifier") {
                    Text(ble.connectedID?.uuidString ?? "—").font(.caption.monospaced()).textSelection(.enabled)
                }
            }

            // "general" fields of the info response, as read.
            if let general = ble.results[AirzoneRequest.info.label]?.tree?.children?.first(where: { $0.key == "general" })?.children {
                Section("Controller info") {
                    ForEach(general) { node in
                        LabeledContent(node.key) {
                            Text(node.value?.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) ?? "")
                                .font(.body.monospaced()).textSelection(.enabled)
                        }
                    }
                }
            }

            ClockSection()

            Section {
                ForEach(requests, id: \.label) { request in
                    RequestRow(request: request)
                }
            } header: {
                Text("Read requests")
            } footer: {
                Text("info sets the transport format; get_topology_info fills the device list. Full responses in Tools › Responses.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Overview")
    }
}

/// Sets the controller clock: the time can't be read back, so this device's time is sent.
struct ClockSection: View {
    @EnvironmentObject var ble: BLEManager
    @State private var confirming = false
    @State private var error: String?

    var body: some View {
        Section {
            LabeledContent("This device") {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("\(context.date.formatted(date: .abbreviated, time: .standard)) · \(TimeZone.current.identifier)")
                        .font(.body.monospaced())
                }
            }
            LabeledContent("Last set") {
                Text(ble.lastTimeSet.map { $0.formatted(date: .omitted, time: .standard) } ?? "Not this session")
                    .foregroundStyle(.secondary)
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                if ble.pendingCommand == "set_local_time" {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Set Controller Time…") { confirming = true }
                        .disabled(!ble.isReady || ble.pendingCommand != nil)
                }
            }
        } header: {
            Text("Controller clock")
        } footer: {
            Text("Schedules run on the controller's own clock, which can't be read back. This sends set_local_time with this device's date, time and UTC offset, as the Airzone app does on each connection.")
                .foregroundStyle(.secondary)
        }
        .confirmationDialog("Set the controller's clock?", isPresented: $confirming) {
            Button("Set Time") {
                Task {
                    do { error = nil; try await ble.setControllerTime() }
                    catch { self.error = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Sends set_local_time with \(Date().formatted(date: .abbreviated, time: .shortened)) (\(TimeZone.current.identifier)).")
        }
    }
}

struct RequestRow: View {
    @EnvironmentObject var ble: BLEManager
    let request: AirzoneRequest

    var body: some View {
        let result = ble.results[request.label]
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(request.label).font(.body.monospaced())
                Group {
                    if ble.pendingCommand == request.label {
                        Text("Running…")
                    } else if let result {
                        Text("Read at \(result.date.formatted(date: .omitted, time: .standard)) · \(result.raw.utf8.count) bytes")
                    } else {
                        Text("Never read")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if ble.pendingCommand == request.label {
                ProgressView().controlSize(.small)
            } else {
                Button(result == nil ? "Read" : "Re-read") { ble.run(request) }
                    .disabled(!ble.isReady || ble.pendingCommand != nil)
            }
        }
    }
}

// MARK: - Bluetooth

struct BluetoothPane: View {
    @EnvironmentObject var ble: BLEManager

    var body: some View {
        Form {
            Section("Adapter") {
                LabeledContent("Bluetooth", value: bluetoothLabel)
                Toggle("Show all devices", isOn: $ble.showAllDevices)
                Toggle("Auto-connect and read", isOn: $ble.autoConnect)
            }

            Section {
                if ble.sortedDevices.isEmpty {
                    Text(ble.isScanning ? "Searching…" : "No devices. Start a scan.").foregroundStyle(.secondary)
                }
                ForEach(ble.sortedDevices) { device in
                    DeviceRow(device: device, connected: device.id == ble.connectedID)
                }
            } header: {
                HStack {
                    Text("Nearby")
                    Spacer()
                    if ble.isScanning { ProgressView().controlSize(.small) }
                    Button(ble.isScanning ? "Stop" : "Scan") { ble.toggleScan() }
                        .controlSize(.small)
                        .disabled(ble.bluetoothState != .poweredOn)
                }
            }

            ForEach(ble.services) { service in
                Section("Service \(service.uuid)") {
                    ForEach(service.characteristics) { CharacteristicRow(info: $0) }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Bluetooth")
    }

    private var bluetoothLabel: String {
        switch ble.bluetoothState {
        case .poweredOn: ble.isScanning ? "Scanning" : "On"
        case .poweredOff: "Off"
        case .unauthorized: "Not authorized"
        case .unsupported: "Unsupported"
        default: "Initializing…"
        }
    }
}

struct DeviceRow: View {
    @EnvironmentObject var ble: BLEManager
    let device: DiscoveredDevice
    let connected: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: device.isAirzone ? "air.conditioner.horizontal" : "dot.radiowaves.left.and.right")
                .foregroundStyle(device.isAirzone ? Color.accentColor : .secondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name).fontWeight(device.isAirzone ? .semibold : .regular)
                Text(([("\(device.rssi) dBm")] + device.advertisedServices).joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            SignalBars(rssi: device.rssi)
            if connected {
                Text("Connected").font(.caption.weight(.medium)).foregroundStyle(.green)
            } else {
                Button("Connect") { ble.connect(device.id) }
                    .controlSize(.small)
                    .disabled(ble.connectedID != nil)
            }
        }
    }
}

struct SignalBars: View {
    let rssi: Int
    var body: some View {
        let level = rssi >= -60 ? 4 : rssi >= -70 ? 3 : rssi >= -80 ? 2 : rssi >= -90 ? 1 : 0
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<4) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i < level ? Color.accentColor : Color.secondary.opacity(0.3))
                    .frame(width: 3, height: CGFloat(4 + i * 3))
            }
        }
        .help("\(rssi) dBm")
    }
}

struct CharacteristicRow: View {
    @EnvironmentObject var ble: BLEManager
    let info: CharacteristicInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(info.uuid).font(.body.monospaced())
                ForEach(info.properties, id: \.self) { p in
                    Text(p).font(.caption2.weight(.medium))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }
                Spacer()
                if info.properties.contains("read") {
                    Button("Read") { ble.read(info.characteristic) }
                        .controlSize(.small)
                        .disabled(!ble.isReady || ble.pendingCommand != nil)
                }
            }
            if let value = info.value {
                Text(String(decoding: value, as: UTF8.self))
                    .font(.caption.monospaced()).textSelection(.enabled)
                Text(AirzoneProtocol.hex(value))
                    .font(.caption2.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Device

extension TopologyDevice {
    var symbol: String {
        switch deviceType {
        case "az_zone": "thermometer.medium"
        case "az_system": "cpu"
        case "az_outputs": "point.3.connected.trianglepath.dotted"
        default: "shippingbox"
        }
    }
}

struct DevicePane: View {
    @EnvironmentObject var ble: BLEManager
    let device: TopologyDevice

    @State private var filter = ""
    @State private var custom = ""
    @State private var selection = Set<String>()

    private struct Row: Identifiable { var id: String { source + ":" + key }; let key: String; let value: String; let source: String }

    private func makeRows(_ params: [String: String]) -> [Row] {
        let topo: [Row] = device.raw.map { Row(key: $0.key, value: $0.value, source: "topology") }
        let read: [Row] = params.map { Row(key: $0.key, value: $0.value, source: "read") }
        let all: [Row] = (topo + read).filter { (r: Row) -> Bool in
            filter.isEmpty || r.key.localizedCaseInsensitiveContains(filter) || r.value.localizedCaseInsensitiveContains(filter)
        }
        return all.sorted { (a: Row, b: Row) -> Bool in a.source != b.source ? a.source > b.source : a.key < b.key }
    }

    var body: some View {
        let params = ble.deviceParams[device.id] ?? [:]
        let rows = makeRows(params)

        VStack(spacing: 0) {
            header(paramCount: params.count)
            Divider()
            if rows.isEmpty {
                ContentUnavailableView(filter.isEmpty ? "No parameters read" : "No results",
                                       systemImage: filter.isEmpty ? "list.bullet.rectangle" : "magnifyingglass",
                                       description: Text(filter.isEmpty ? "Use “Read all” to query the controller." : "Nothing matches “\(filter)”."))
            } else {
                Table(rows, selection: $selection) {
                    TableColumn("Parameter") { Text($0.key).font(.body.monospaced()) }
                        .width(min: 180, ideal: 300)
                    TableColumn("Value") { Text($0.value).font(.body.monospaced()).textSelection(.enabled) }
                        .width(min: 80, ideal: 160)
                    TableColumn("Source") { Text($0.source).foregroundStyle(.secondary) }
                        .width(70)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    let picked = rows.filter { ids.contains($0.id) }
                    let readable = picked.filter { $0.source == "read" }.map(\.key)
                    Button("Copy") { copy(picked) }
                    Button("Re-read") { ble.readParams(readable, of: device) }
                        .disabled(!canRead || readable.isEmpty)
                }
            }
            Divider()
            customRead
        }
        .navigationTitle(ble.name(of: device))
        .searchable(text: $filter, placement: .toolbar, prompt: "Filter")
        .toolbar {
            ToolbarItemGroup {
                Button { ble.readAllParams(of: device) } label: { Label("Read all", systemImage: "arrow.down.circle") }
                    .help("List parameters (getparams advanced), then read their values")
                    .disabled(!canRead)
                if !stateParams.isEmpty {
                    Button { ble.readParams(stateParams, of: device) } label: { Label("Read state", systemImage: "arrow.clockwise") }
                        .help("Re-read the state parameters used by the UI")
                        .disabled(!canRead)
                }
                if device.deviceType == "az_zone" {
                    Menu {
                        Button("Power off/on, then restore") { ble.powerRoundTrip(device) }
                        Button("Nearby setpoint, then restore") { ble.setpointRoundTrip(device) }
                        if !(ble.zoneState(device)?.availableModes.isEmpty ?? true) {
                            Button("Mode to Fan, then restore") { ble.modeRoundTrip(device) }
                        }
                    } label: { Label("Write tests", systemImage: "testtube.2") }
                        .help("Writes, re-reads, then restores the original value")
                        .disabled(!canRead)
                }
                Button { copy(rows) } label: { Label("Copy", systemImage: "doc.on.doc") }
                    .help("Copy the displayed table")
                    .disabled(rows.isEmpty)
            }
        }
    }

    private var canRead: Bool { ble.isReady && ble.pendingCommand == nil }

    private var stateParams: [String] {
        switch device.deviceType {
        case "az_zone": BLEManager.zoneStateParams
        case "az_system": BLEManager.systemStateParams
        default: []
        }
    }

    private func header(paramCount: Int) -> some View {
        HStack(spacing: 12) {
            Image(systemName: device.symbol)
                .font(.title2).foregroundStyle(Color.accentColor)
                .frame(width: 40, height: 40)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text(ble.name(of: device)).font(.title3.weight(.semibold))
                Text("\(device.deviceType) · system \(device.systemID) · zone \(device.zoneID)")
                    .font(.callout.monospaced()).foregroundStyle(.secondary)
            }
            Spacer()
            if let p = ble.deviceProgress[device.id] {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text(p) }
                    .font(.callout).foregroundStyle(.orange)
            } else {
                Text("\(paramCount) parameter\(paramCount > 1 ? "s" : "") read")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private var customRead: some View {
        HStack(spacing: 8) {
            Image(systemName: "text.magnifyingglass").foregroundStyle(.secondary)
            TextField("Read parameters by name (comma-separated)", text: $custom)
                .textFieldStyle(.plain)
                .font(.body.monospaced())
                .onSubmit(readCustom)
            Button("Read", action: readCustom)
                .disabled(!canRead || names.isEmpty)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private var names: [String] {
        custom.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init).filter { !$0.isEmpty }
    }

    private func readCustom() {
        guard canRead, !names.isEmpty else { return }
        ble.readParams(names, of: device)
    }

    private func copy(_ rows: [Row]) {
        Clipboard.copy(rows.map { "\($0.key)\t\($0.value)" }.joined(separator: "\n"))
    }
}

// MARK: - Responses

struct ResponsesPane: View {
    @EnvironmentObject var ble: BLEManager
    @State private var selected: String?

    var body: some View {
        let results = ble.results.values.sorted { $0.date > $1.date }
        Group {
            if results.isEmpty {
                ContentUnavailableView("No responses", systemImage: "curlybraces",
                                       description: Text("Run a request from the Overview."))
            } else {
                #if os(macOS)
                HSplitView {
                    List(results, selection: $selected) { r in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.command).font(.callout.monospaced()).lineLimit(1)
                            Text("\(r.date.formatted(date: .omitted, time: .standard)) · \(r.raw.utf8.count) bytes")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(r.command)
                    }
                    .frame(minWidth: 200, idealWidth: 240, maxWidth: 320)

                    if let r = results.first(where: { $0.command == (selected ?? results.first?.command) }) {
                        ResponseDetail(result: r)
                    }
                }
                #else
                List(results) { r in
                    NavigationLink {
                        ResponseDetail(result: r).navigationTitle(r.command)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.command).font(.callout.monospaced()).lineLimit(1)
                            Text("\(r.date.formatted(date: .omitted, time: .standard)) · \(r.raw.utf8.count) bytes")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                #endif
            }
        }
        .navigationTitle("Responses")
    }
}

struct ResponseDetail: View {
    let result: CommandResult

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(result.command).font(.headline.monospaced())
                Spacer()
                Button("Copy JSON") {
                    Clipboard.copy(result.raw)
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
            if let tree = result.tree {
                List {
                    OutlineGroup(tree.children ?? [], children: \.children) { node in
                        HStack {
                            Text(node.key).font(.body.monospaced())
                            Spacer()
                            Text(node.value ?? "").font(.body.monospaced()).foregroundStyle(.secondary)
                                .lineLimit(1).textSelection(.enabled)
                            Text(node.kind).font(.caption2).foregroundStyle(.tertiary).frame(width: 52, alignment: .trailing)
                        }
                    }
                }
            } else {
                ScrollView {
                    Text(result.raw).font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding()
                }
            }
        }
        .frame(minWidth: 360)
    }
}

// MARK: - Journal

struct JournalPane: View {
    @EnvironmentObject var ble: BLEManager
    @State private var showHex = false
    @State private var filter = ""
    @State private var kinds: KindFilter = .all

    enum KindFilter: String, CaseIterable, Identifiable {
        case all = "All", tx = "Sent", rx = "Received", errors = "Errors"
        var id: Self { self }
        func matches(_ k: LogEntry.Kind) -> Bool {
            switch self {
            case .all: true
            case .tx: k == .tx
            case .rx: k == .rx
            case .errors: k == .error
            }
        }
    }

    var body: some View {
        let entries = ble.log.filter { kinds.matches($0.kind) && (filter.isEmpty || $0.text.localizedCaseInsensitiveContains(filter)) }
        ScrollViewReader { proxy in
            List(entries) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(entry.date.formatted(date: .omitted, time: .standard)).foregroundStyle(.tertiary)
                    Image(systemName: symbol(entry.kind)).foregroundStyle(color(entry.kind)).frame(width: 14)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.text).textSelection(.enabled)
                            .foregroundStyle(entry.kind == .info ? .secondary : .primary)
                        if showHex, let hex = entry.hex {
                            Text(hex).foregroundStyle(.tertiary).textSelection(.enabled)
                        }
                    }
                }
                .font(.callout.monospaced())
                .listRowSeparator(.hidden)
                .id(entry.id)
            }
            .overlay {
                if entries.isEmpty { ContentUnavailableView("Log is empty", systemImage: "text.alignleft") }
            }
            .onChange(of: ble.log.last?.id) { _, id in
                if let id, filter.isEmpty, kinds == .all { proxy.scrollTo(id, anchor: .bottom) }
            }
        }
        .navigationTitle("Log")
        .searchable(text: $filter, placement: .toolbar, prompt: "Search")
        .toolbar {
            ToolbarItemGroup {
                Picker("Type", selection: $kinds) {
                    ForEach(KindFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle(isOn: $showHex) { Label("Hex", systemImage: "number") }
                    .help("Show bytes as hex")
                Button {
                    let text = entries.map { "\($0.date.formatted(date: .omitted, time: .standard)) \($0.kind.rawValue) \($0.text)" }
                        .joined(separator: "\n")
                    Clipboard.copy(text)
                } label: { Label("Copy", systemImage: "doc.on.doc") }
                Button { ble.clearLog() } label: { Label("Clear", systemImage: "trash") }
            }
        }
    }

    private func symbol(_ kind: LogEntry.Kind) -> String {
        switch kind {
        case .tx: "arrow.up.right"
        case .rx: "arrow.down.left"
        case .info: "info.circle"
        case .error: "exclamationmark.triangle.fill"
        }
    }

    private func color(_ kind: LogEntry.Kind) -> Color {
        switch kind {
        case .tx: .blue
        case .rx: .green
        case .info: .secondary
        case .error: .orange
        }
    }
}
