import AirzoneKit
import Combine
import CoreBluetooth
import SwiftUI

extension Color {
    /// System window background, on macOS and iOS alike.
    static var appBackground: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }
}

/// User interface: zones only, built from what is read on the controller.
struct HomeView: View {
    @EnvironmentObject var ble: BLEManager
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #else
    @State private var showExpert = false
    @State private var showSchedules = false
    #endif

    private let refresh = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color.appBackground, Color.accentColor.opacity(0.06)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            if !loaded {
                // Centered on the whole window, ignoring the margins reserved for the top bar.
                placeholder.ignoresSafeArea()
            }
            content
        }
        #if os(macOS)
        .overlay(alignment: .top) { titleBarControls.ignoresSafeArea() }
        #else
        .fullScreenCover(isPresented: $showExpert) { ExpertView().environmentObject(ble) }
        .sheet(isPresented: $showSchedules) {
            NavigationStack {
                SchedulesPane()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Done") { showSchedules = false } }
                    }
            }
            .environmentObject(ble)
        }
        #endif
        .onReceive(refresh) { _ in
            if ble.isReady, ble.pendingCommand == nil, !ble.zoneDevices.isEmpty { ble.refreshZones() }
        }
    }

    /// Mode and zones shown only once every zone has been read.
    private var loaded: Bool {
        !ble.zoneDevices.isEmpty && ble.zoneDevices.allSatisfy { ble.zoneState($0) != nil }
    }

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 16)], spacing: 16) {
            ForEach(ble.zoneDevices) { ZoneTile(device: $0) }
        }
    }

    #if os(macOS)
    private var content: some View {
        VStack(alignment: .leading, spacing: 18) {
            if loaded {
                ScrollView {
                    grid.padding(.bottom, 8)
                }
                .scrollIndicators(.never)
            }
        }
        .animation(.easeOut(duration: 0.3), value: loaded)
        .padding(.horizontal, 24)
        .padding(.top, 68)
        .padding(.bottom, 20)
    }

    /// Status and actions, aligned with the window buttons.
    private var titleBarControls: some View {
        ZStack {
            if loaded, let zone = ble.modeZone { ModePicker(zone: zone) }
            HStack(spacing: 14) {
                Spacer()
                moreMenu
                ConnectionDot()
            }
        }
        .frame(height: 34)
        .padding(.top, 14)
        .padding(.trailing, 14)
        .animation(.easeOut(duration: 0.3), value: loaded)
    }
    #else
    /// iOS / iPadOS: top bar in the safe area, then the zones in a scroll view.
    private var content: some View {
        VStack(spacing: 0) {
            Group {
                if UIDevice.current.userInterfaceIdiom == .phone {
                    // iPhone: the mode across the full width, schedules on the right.
                    if loaded, let zone = ble.modeZone {
                        HStack(spacing: 10) {
                            ModePicker(zone: zone, fill: true)
                            scheduleButton
                        }
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 14) {
                            if loaded, let zone = ble.modeZone { ModePicker(zone: zone) }
                            Spacer(minLength: 8)
                            if loaded { scheduleButton }
                            moreMenu
                            ConnectionDot()
                        }
                        VStack(spacing: 12) {
                            HStack(spacing: 14) { Spacer(); if loaded { scheduleButton }; moreMenu; ConnectionDot() }
                            if loaded, let zone = ble.modeZone { ModePicker(zone: zone) }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 20)

            if loaded {
                ScrollView {
                    grid.padding(.horizontal, 16).padding(.bottom, 16)
                }
                .scrollIndicators(.never)
                .refreshable { ble.refreshZones() }
            } else {
                Spacer()
            }
        }
        .animation(.easeOut(duration: 0.3), value: loaded)
    }

    /// Opens the time schedules (same screen as in Expert Mode).
    private var scheduleButton: some View {
        Button { showSchedules = true } label: {
            Image(systemName: "calendar.badge.clock")
                .font(.body.weight(.medium))
                .frame(width: 44, height: 44)
                .background(.regularMaterial, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Schedules")
    }
    #endif

    private var moreMenu: some View {
        Menu {
            Button("Expert Mode…") {
                #if os(macOS)
                openWindow(id: "expert")
                #else
                showExpert = true
                #endif
            }
            Button("Refresh") { ble.refreshZones() }
                .disabled(!ble.isReady || ble.pendingCommand != nil || ble.zoneDevices.isEmpty)
            Divider()
            Toggle("Auto-connect", isOn: $ble.autoConnect)
            if ble.isReady { Button("Disconnect") { ble.disconnect() } }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold))
                #if os(iOS)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
                #endif
        }
        #if os(macOS)
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        #endif
        .help("More")
    }

    @ViewBuilder private var placeholder: some View {
        VStack(spacing: 14) {
            Spacer()
            switch ble.bluetoothState {
            case .poweredOff:
                Image(systemName: "bolt.horizontal.circle").font(.system(size: 44)).foregroundStyle(.secondary)
                Text("Bluetooth is off").font(.title3.weight(.semibold))
            case .unauthorized:
                Image(systemName: "hand.raised").font(.system(size: 44)).foregroundStyle(.secondary)
                Text("Allow Bluetooth in System Settings").font(.title3.weight(.semibold))
            default:
                ProgressView().controlSize(.large)
                Text(ble.isReady ? "Reading zones…" : ble.connectedID != nil ? "Connecting to controller…" : "Searching for controller…")
                    .font(.title3.weight(.semibold))
                if !ble.isReady, ble.connectedID == nil, let d = ble.sortedDevices.first {
                    Button("Connect to \(d.name)") { ble.connect(d.id) }.buttonStyle(.borderedProminent)
                }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

/// Status dot: green when connected, orange in progress, gray otherwise; details in the tooltip.
struct ConnectionDot: View {
    @EnvironmentObject var ble: BLEManager

    var body: some View {
        let syncing = ble.isReady && ble.pendingCommand != nil
        Circle()
            .fill(ble.isReady ? Color.green : isConnecting ? .orange : .secondary)
            .frame(width: 9, height: 9)
            .opacity(syncing ? 0.55 : 1)
            .animation(.easeInOut(duration: 0.3), value: syncing)
            .padding(4)
            .contentShape(Rectangle())
            .help(ble.isReady ? "Connected to \(ble.connectedDevice?.name ?? "controller")"
                  : ble.idleDisconnected ? "Disconnected after inactivity — reconnects when you use the app"
                  : ble.connectionState.label)
    }

    private var isConnecting: Bool {
        switch ble.connectionState {
        case .connecting, .discovering: true
        default: false
        }
    }
}

struct StatusPill: View {
    @EnvironmentObject var ble: BLEManager

    var body: some View {
        let ready = ble.isReady
        HStack(spacing: 6) {
            Circle().fill(ready ? Color.green : Color.orange).frame(width: 8, height: 8)
            Text(ready ? (ble.pendingCommand != nil ? "Syncing…" : "Connected") : ble.connectionState.label)
            if let rssi = ble.connectedDevice?.rssi, ready { SignalBars(rssi: rssi) }
        }
        .font(.callout.weight(.medium))
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
    }
}

/// Zone card: everything shown comes from the re-read parameters.
struct ZoneTile: View {
    @EnvironmentObject var ble: BLEManager
    let device: TopologyDevice

    @State private var target: Double?
    @State private var sendTask: Task<Void, Never>?
    @State private var renaming = false
    @State private var newName = ""

    var body: some View {
        let state = ble.zoneState(device)
        let progress = ble.deviceProgress[device.id]
        let on = state?.on ?? false

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Button {
                        newName = ble.name(of: device)
                        renaming = true
                    } label: {
                        Text(ble.name(of: device)).font(.headline).lineLimit(1)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Rename")
                    .accessibilityHint("Rename this zone")
                    Text(statusText(state)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if let state { PowerButton(on: state.on, disabled: busy) { ble.setPower(device, on: !state.on) } }
            }

            HStack(alignment: .center, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text(state?.ambient.map { $0.formatted(.number.precision(.fractionLength(1))) } ?? "—")
                        .font(.system(size: 44, weight: .semibold, design: .rounded))
                        .contentTransition(.numericText())
                        .lineLimit(1).minimumScaleFactor(0.7)
                    Text("°C").font(.title3.weight(.medium)).foregroundStyle(.secondary)
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
                if let state, let range = state.range, let current = state.setpoint {
                    let shown = target ?? current
                    VStack(spacing: 4) {
                        Text("Target").font(.caption2.weight(.medium)).foregroundStyle(.secondary).textCase(.uppercase)
                        HStack(spacing: 8) {
                            RoundButton(symbol: "minus", disabled: busy || !on || shown - 0.5 < range.lowerBound) { change(by: -0.5, from: shown, range: range) }
                            Text(shown.formatted(.number.precision(.fractionLength(1))) + "°")
                                .font(.system(size: 20, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .foregroundStyle(target != nil ? Color.accentColor : .primary)
                                .frame(minWidth: 50)
                            RoundButton(symbol: "plus", disabled: busy || !on || shown + 0.5 > range.upperBound) { change(by: 0.5, from: shown, range: range) }
                        }
                    }
                    .padding(.vertical, 8).padding(.horizontal, 10)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
                    .opacity(on ? 1 : 0.45)
                }
            }

            HStack(spacing: 12) {
                if let b = state?.battery { Label("\(b) %", systemImage: batteryIcon(b)) }
                if let c = state?.coverage { Label("\(c) %", systemImage: "wave.3.right") }
                Spacer()
                if let progress { Text(progress == "writing…" ? "Sending…" : progress).foregroundStyle(.orange) }
            }
            .font(.caption2).foregroundStyle(.secondary)
            .labelStyle(.titleAndIcon)
        }
        .padding(16)
        .background {
            RoundedRectangle(cornerRadius: 22)
                .fill(.background)
                .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
            RoundedRectangle(cornerRadius: 22)
                .fill(LinearGradient(colors: [tint(state).opacity(0.18), .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.separator.opacity(0.5)))
        .saturation(on ? 1 : 0)
        .animation(.easeInOut(duration: 0.25), value: state?.ambient)
        .animation(.easeInOut(duration: 0.25), value: target)
        .alert("Rename Zone", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Save") { ble.rename(device, to: newName) }
                .keyboardShortcut(.defaultAction)
            if ble.hasCustomName(device) {
                Button("Use “\(ble.controllerName(of: device))”") { ble.rename(device, to: "") }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saved on this device only. The controller keeps its own name.")
        }
    }

    private var busy: Bool { !ble.isReady || ble.deviceProgress[device.id] == "writing…" }

    /// Sent automatically 1.2 s after the last press.
    private func change(by step: Double, from value: Double, range: ClosedRange<Double>) {
        let next = min(max(value + step, range.lowerBound), range.upperBound)
        target = next
        sendTask?.cancel()
        sendTask = Task {
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            while ble.pendingCommand != nil { try? await Task.sleep(for: .milliseconds(200)) }
            ble.setSetpoint(device, to: next)
            try? await Task.sleep(for: .seconds(4))
            if target == next { target = nil }
        }
    }

    private func statusText(_ s: ZoneState?) -> String {
        guard let s else { return "Reading…" }
        guard s.on else { return "Off" }
        guard let a = s.ambient, let sp = s.effective ?? s.setpoint else { return "On" }
        if abs(a - sp) < 0.3 { return "At target" }
        return a < sp ? "Below target" : "Above target"
    }

    private func tint(_ s: ZoneState?) -> Color {
        guard let s, s.on, let a = s.ambient, let sp = s.effective ?? s.setpoint else { return .gray }
        if a < sp - 0.3 { return .orange }
        if a > sp + 0.3 { return .blue }
        return .green
    }

    private func batteryIcon(_ v: String) -> String {
        let n = Int(v) ?? 0
        return n > 75 ? "battery.100" : n > 50 ? "battery.75" : n > 25 ? "battery.50" : "battery.25"
    }
}

/// Controller mode: the choices come from `zona_modos` read on the master zone.
struct ModePicker: View {
    @EnvironmentObject var ble: BLEManager
    let zone: TopologyDevice
    /// Buttons spread across the full available width (iPhone).
    var fill = false

    var body: some View {
        let state = ble.zoneState(zone)
        let available = state?.availableModes ?? []
        let modes = AirzoneMode.selectable.filter { available.contains($0.rawValue) }
        let current = state?.mode
        let busy = !ble.isReady || ble.deviceProgress[zone.id] != nil

        HStack(spacing: 2) {
            ForEach(modes, id: \.rawValue) { mode in
                let selected = mode == current
                Button {
                    if !selected { ble.setMode(zone, to: mode) }
                } label: {
                    Label(mode.label, systemImage: mode.symbol)
                        .font(.callout.weight(selected ? .semibold : .regular))
                        .padding(.horizontal, fill ? 4 : 12).padding(.vertical, fill ? 9 : 6)
                        .frame(maxWidth: fill ? .infinity : nil)
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundStyle(selected ? .white : .primary)
                        .background {
                            if selected { Capsule().fill(color(mode)) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(busy)
                .help(selected ? "Current mode" : "Switch the system to \(mode.label)")
            }
            if ble.deviceProgress[zone.id] == "writing…" { ProgressView().controlSize(.small).padding(.horizontal, 6) }
        }
        .padding(3)
        .background(.regularMaterial, in: Capsule())
        .animation(.easeInOut(duration: 0.2), value: current)
    }

    private func color(_ mode: AirzoneMode) -> Color {
        switch mode {
        case .heat, .emergencyHeat: .orange
        case .cool: .blue
        case .dry: .teal
        case .fan: .gray
        case .stop: .secondary
        }
    }
}

struct PowerButton: View {
    let on: Bool
    let disabled: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "power")
                .font(.system(size: 15, weight: .bold))
                .frame(width: 30, height: 30)
                .foregroundStyle(on ? .white : .secondary)
                .background(on ? Color.accentColor : Color.secondary.opacity(0.15), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(on ? "Turn zone off" : "Turn zone on")
    }
}

struct RoundButton: View {
    let symbol: String
    let disabled: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .frame(width: 28, height: 28)
                .background(.background, in: Circle())
                .overlay(Circle().strokeBorder(.separator))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
    }
}
