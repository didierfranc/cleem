import AirzoneKit
import SwiftUI

/// Controller time schedules: reading (`info_ws_sched`), creation, editing,
/// enabling and deletion (`mod_ws_sched` / `del_ws_sched`), each write after confirmation.
struct SchedulesPane: View {
    @EnvironmentObject var ble: BLEManager
    @State private var editing: ScheduleDraft?
    @State private var pending: PendingAction?
    @State private var error: String?

    enum PendingAction: Identifiable {
        case toggle(AirzoneSchedule), delete(AirzoneSchedule)
        var id: String {
            switch self {
            case .toggle(let s): "toggle-\(s.number)"
            case .delete(let s): "delete-\(s.number)"
            }
        }
        var schedule: AirzoneSchedule {
            switch self { case .toggle(let s), .delete(let s): s }
        }
    }

    var body: some View {
        let result = ble.results[AirzoneRequest.schedules.label]
        let list = ble.scheduleList
        Group {
            if result == nil {
                #if os(iOS)
                if ble.isReady {
                    ProgressView("Loading schedules…")
                } else {
                    ContentUnavailableView("Not connected", systemImage: "antenna.radiowaves.left.and.right.slash",
                                           description: Text("Schedules appear once the app is connected to the air conditioning."))
                }
                #else
                ContentUnavailableView {
                    Label("Schedules not read", systemImage: "calendar.badge.clock")
                } description: {
                    Text("Read the controller's schedules with info_ws_sched.")
                } actions: {
                    Button("Read schedules") { ble.run(.schedules) }.disabled(!ble.isReady)
                }
                #endif
            } else if let list, list.schedules.isEmpty {
                ContentUnavailableView {
                    Label("No schedules", systemImage: "calendar")
                } description: {
                    Text("Program the air conditioning to turn on or off at set times.")
                } actions: {
                    Button("New Schedule") { newSchedule() }.disabled(!canWrite)
                }
            } else if let list {
                List(list.schedules) { schedule in
                    ScheduleRow(schedule: schedule)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { edit(schedule) }
                        .contextMenu { menu(for: schedule) }
                        #if os(iOS)
                        .onTapGesture { edit(schedule) }
                        .swipeActions {
                            Button("Delete", role: .destructive) { pending = .delete(schedule) }
                        }
                        #endif
                }
                #if os(iOS)
                .refreshable { await reread() }
                #endif
            } else {
                #if os(iOS)
                ContentUnavailableView {
                    Label("Couldn't load schedules", systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("Try Again") { ble.run(.schedules) }.disabled(!ble.isReady)
                }
                #else
                ContentUnavailableView("Unrecognized response", systemImage: "exclamationmark.triangle",
                                       description: Text("See Tools › Responses › info_ws_sched."))
                #endif
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #if os(macOS)
        .safeAreaInset(edge: .bottom, spacing: 0) { footer(result: result, list: list) }
        #endif
        .navigationTitle("Schedules")
        .task(id: ble.isReady) {
            // Read-only: the list is read on open if it has never been read.
            if ble.isReady, ble.results[AirzoneRequest.schedules.label] == nil { ble.run(.schedules) }
        }
        .toolbar {
            ToolbarItem {
                Button { newSchedule() } label: { Label("New Schedule", systemImage: "plus") }
                    .disabled(!canWrite || list?.nextFreeNumber == nil)
                    .help("Create a schedule")
            }
            #if os(macOS)
            ToolbarItem {
                Button { ble.run(.schedules) } label: { Label("Re-read", systemImage: "arrow.clockwise") }
                    .disabled(!ble.isReady || ble.pendingCommand != nil)
                    .help("Read the schedules again (info_ws_sched)")
            }
            #else
            // iPhone: pull the list down to re-read; subtle indicator while sending.
            if ble.pendingCommand != nil, result != nil {
                ToolbarItem { ProgressView() }
            }
            #endif
        }
        .sheet(item: $editing) { draft in
            ScheduleEditor(draft: draft).environmentObject(ble)
        }
        .confirmationDialog(pendingTitle, isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible, presenting: pending) { action in
            switch action {
            case .toggle(let s):
                Button(s.enabled == false ? "Enable" : "Disable") { run { try await ble.commitSchedule(ScheduleWrite(s, enabled: s.enabled == false)) } }
            case .delete(let s):
                Button("Delete", role: .destructive) { run { try await ble.removeSchedule(s.number) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { action in
            Text("\(action.schedule.name ?? "Schedule \(action.schedule.number + 1)") — applied to the air conditioning now.")
        }
        .alert("Schedule not saved", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") {}
        } message: { Text(error ?? "") }
    }

    private var canWrite: Bool {
        ble.isReady && ble.pendingCommand == nil && ble.scheduleList != nil && !ble.zoneDevices.isEmpty
    }

    private var pendingTitle: String {
        switch pending {
        case .toggle(let s): s.enabled == false ? "Enable this schedule?" : "Disable this schedule?"
        case .delete: "Delete this schedule?"
        case nil: ""
        }
    }

    @ViewBuilder
    private func menu(for s: AirzoneSchedule) -> some View {
        Button("Edit…") { edit(s) }.disabled(!s.isEditable || !canWrite)
        Button(s.enabled == false ? "Enable" : "Disable") { pending = .toggle(s) }.disabled(!s.isEditable || !canWrite)
        Divider()
        Button("Delete…", role: .destructive) { pending = .delete(s) }.disabled(!canWrite)
    }

    private func newSchedule() {
        guard let number = ble.scheduleList?.nextFreeNumber else { return }
        editing = ScheduleDraft(number: number, zones: ble.zoneDevices)
    }

    private func edit(_ s: AirzoneSchedule) {
        guard s.isEditable, canWrite else { return }
        editing = ScheduleDraft(s)
    }

    /// Re-read triggered by the pull-to-refresh gesture, waits for the response (10 s at most).
    private func reread() async {
        guard ble.isReady, ble.pendingCommand == nil else { return }
        ble.run(.schedules)
        for _ in 0..<50 where ble.pendingCommand != nil { try? await Task.sleep(for: .milliseconds(200)) }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        Task {
            do { try await work() } catch { self.error = error.localizedDescription }
        }
    }

    @ViewBuilder
    private func footer(result: CommandResult?, list: AirzoneScheduleList?) -> some View {
        if let result {
            HStack {
                if ble.pendingCommand != nil { ProgressView().controlSize(.small) }
                Text("Read at \(result.date.formatted(date: .omitted, time: .standard))")
                if let list {
                    Text("·")
                    Text("\(list.schedules.count) of \(list.maxCount ?? ScheduleWrite.maxCount)")
                }
                Spacer()
                #if os(macOS)
                if list?.schedules.isEmpty == false {
                    Text("Double-click to edit · right-click for more").foregroundStyle(.tertiary)
                }
                #endif
            }
            .font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(.bar)
        }
    }
}

// MARK: - Row

struct ScheduleRow: View {
    @EnvironmentObject var ble: BLEManager
    let schedule: AirzoneSchedule

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Text(schedule.timeLabel ?? "—")
                .font(.title2.monospacedDigit().weight(.semibold))
                .frame(minWidth: 70, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(schedule.name ?? "Schedule \(schedule.number + 1)").font(.headline)
                    if schedule.type != "week" {
                        Text(schedule.type).font(.caption.monospaced())
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                    }
                }
                Text(whenLabel).font(.callout).foregroundStyle(.secondary)
                Text(zonesLabel).font(.callout).foregroundStyle(.secondary)
                if !actionLabel.isEmpty { Text(actionLabel).font(.callout) }
                #if os(macOS)
                let other = schedule.exec.keys.filter { !["zona_modooper_on", "zona_tempconsigna_tempconsigna", "zona_modooper_modo"].contains($0) }.sorted()
                if !other.isEmpty {
                    Text(other.map { "\($0)=\(schedule.exec[$0] ?? "")" }.joined(separator: " · "))
                        .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
                #endif
            }
            Spacer()
            if let enabled = schedule.enabled {
                Text(enabled ? "Enabled" : "Disabled")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(enabled ? .green : .secondary)
            }
        }
        .padding(.vertical, 6)
        .opacity(schedule.enabled == false ? 0.6 : 1)
    }

    private var whenLabel: String {
        var text = schedule.days.isEmpty ? "No day" : schedule.daysLabel
        if let sm = schedule.startMonth, let sd = schedule.startDay {
            text += " · from \(sd)/\(sm)"
            if let em = schedule.endMonth, let ed = schedule.endDay { text += " to \(ed)/\(em)" }
        }
        return text
    }

    private var zonesLabel: String {
        guard !schedule.zones.isEmpty else { return "No zone" }
        return schedule.zones.map { ble.zoneName($0) }.joined(separator: ", ")
    }

    private var actionLabel: String {
        var parts: [String] = []
        if let power = schedule.power { parts.append(power ? "Turn on" : "Turn off") }
        if let mode = schedule.mode { parts.append(mode.label) }
        if let sp = schedule.setpoint { parts.append(sp.formatted(.number.precision(.fractionLength(0...1))) + "°") }
        return parts.joined(separator: " · ")
    }
}

extension BLEManager {
    func zoneName(_ ref: AirzoneSchedule.ZoneRef) -> String {
        topology.first { $0.deviceType == "az_zone" && $0.systemID == ref.systemID && $0.zoneID == ref.zoneID }
            .map(name(of:)) ?? "Zone \(ref.zoneID)"
    }
}

// MARK: - Editor

struct ScheduleDraft: Identifiable {
    let number: Int
    let isNew: Bool
    var id: Int { number }
    var name: String
    var enabled = true
    var days: Set<Int> = [0, 1, 2, 3, 4]
    var hour = 7
    var minutes = 0
    var zones: Set<AirzoneSchedule.ZoneRef>
    var power = true
    var mode: AirzoneMode?
    var useSetpoint = false
    var setpoint = 21.0

    init(number: Int, zones: [TopologyDevice]) {
        self.number = number
        isNew = true
        name = "Schedule \(number + 1)"
        self.zones = Set(zones.map { .init(systemID: $0.systemID, zoneID: $0.zoneID) })
    }

    init(_ s: AirzoneSchedule) {
        number = s.number
        isNew = false
        name = s.name ?? "Schedule \(s.number + 1)"
        enabled = s.enabled ?? true
        days = Set(s.days)
        hour = s.hour ?? 7
        minutes = s.minutes ?? 0
        zones = Set(s.zones)
        power = s.power ?? true
        mode = s.mode
        useSetpoint = s.setpoint != nil
        setpoint = s.setpoint ?? 21
    }

    var time: Date {
        get { Calendar.current.date(from: DateComponents(hour: hour, minute: minutes)) ?? .now }
        set {
            let c = Calendar.current.dateComponents([.hour, .minute], from: newValue)
            hour = c.hour ?? 0; minutes = c.minute ?? 0
        }
    }

    func write() throws -> ScheduleWrite {
        try ScheduleWrite(number: number, name: name.trimmingCharacters(in: .whitespaces), enabled: enabled,
                          zones: zones.sorted { ($0.systemID, $0.zoneID) < ($1.systemID, $1.zoneID) },
                          days: Array(days), hour: hour, minutes: minutes, power: power,
                          setpoint: power && useSetpoint ? setpoint : nil, mode: power ? mode : nil)
    }

    /// Blocking problem to display, nil if the schedule can be sent.
    var problem: String? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return "Give the schedule a name." }
        if trimmed.count > 24 { return "Name: 24 characters at most." }
        if !trimmed.allSatisfy({ $0.isASCII && $0 != "\"" && $0 != "\\" }) { return "Name: plain letters and digits only (no accents or quotes)." }
        if days.isEmpty { return "Pick at least one day." }
        if zones.isEmpty { return "Pick at least one zone." }
        return nil
    }
}

struct ScheduleEditor: View {
    @EnvironmentObject var ble: BLEManager
    @Environment(\.dismiss) private var dismiss
    @State var draft: ScheduleDraft
    @State private var confirming = false
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $draft.name)
                    Toggle("Enabled", isOn: $draft.enabled)
                }
                Section("When") {
                    DatePicker("Time", selection: $draft.time, displayedComponents: .hourAndMinute)
                    LabeledContent("Days") { DayPicker(days: $draft.days) }
                }
                Section("Zones") {
                    ForEach(ble.zoneDevices) { zone in
                        let ref = AirzoneSchedule.ZoneRef(systemID: zone.systemID, zoneID: zone.zoneID)
                        Toggle(ble.name(of: zone), isOn: Binding(
                            get: { draft.zones.contains(ref) },
                            set: { if $0 { draft.zones.insert(ref) } else { draft.zones.remove(ref) } }))
                    }
                }
                Section {
                    Picker("Action", selection: $draft.power) {
                        Text("Turn on").tag(true)
                        Text("Turn off").tag(false)
                    }
                    .pickerStyle(.segmented)
                    if draft.power {
                        Picker("Mode", selection: $draft.mode) {
                            Text("Unchanged").tag(AirzoneMode?.none)
                            ForEach(modes, id: \.self) { Label($0.label, systemImage: $0.symbol).tag(AirzoneMode?.some($0)) }
                        }
                        Toggle("Set temperature", isOn: $draft.useSetpoint)
                        if draft.useSetpoint {
                            LabeledContent("Target") {
                                HStack(spacing: 6) {
                                    Text(draft.setpoint.formatted(.number.precision(.fractionLength(1))) + "°").monospacedDigit()
                                    Stepper("Target", value: $draft.setpoint, in: range, step: 0.5).labelsHidden()
                                }
                            }
                        }
                    }
                } header: {
                    Text("Action")
                } footer: {
                    if draft.power && draft.mode != nil {
                        Text("The mode applies to the whole system, not only the selected zones.").foregroundStyle(.secondary)
                    }
                }
                if let message = error ?? draft.problem {
                    Section { Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(error != nil ? .red : .secondary) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(draft.isNew ? "New Schedule" : "Edit Schedule")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView().controlSize(.small) } else {
                        Button("Save") { confirming = true }.disabled(draft.problem != nil || !ble.isReady)
                    }
                }
            }
            .confirmationDialog("Save this schedule?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Save") { save() }
                Button("Cancel", role: .cancel) {}
            } message: { Text(summary) }
        }
        #if os(macOS)
        .frame(minWidth: 440, idealWidth: 480, minHeight: 560, idealHeight: 640)
        #endif
        .interactiveDismissDisabled(saving)
    }

    private var modes: [AirzoneMode] {
        let available = ble.modeZone.flatMap { ble.zoneState($0)?.availableModes } ?? []
        let list = AirzoneMode.selectable.filter { available.isEmpty || available.contains($0.rawValue) }
        return list
    }

    private var range: ClosedRange<Double> { ble.setpointRange ?? 15...30 }

    private var summary: String {
        let days = (try? draft.write())?.days ?? Array(draft.days).sorted()
        let dayText = days.map { AirzoneSchedule.dayLabels[$0] }.joined(separator: " ")
        let zones = draft.zones.sorted { $0.zoneID < $1.zoneID }.map { ble.zoneName($0) }.joined(separator: ", ")
        var action = draft.power ? "turn on" : "turn off"
        if draft.power, let mode = draft.mode { action += ", \(mode.label)" }
        if draft.power, draft.useSetpoint { action += ", \(draft.setpoint.formatted(.number.precision(.fractionLength(1))))°" }
        let time = String(format: "%02d:%02d", draft.hour, draft.minutes)
        #if os(iOS)
        return "\(draft.name)\(draft.enabled ? "" : " (disabled)"): \(dayText) at \(time), \(zones) — \(action)."
        #else
        return "\(draft.name) (#\(draft.number), \(draft.enabled ? "enabled" : "disabled")): \(dayText) at \(time), \(zones) — \(action)."
        #endif
    }

    private func save() {
        error = nil
        let write: ScheduleWrite
        do { write = try draft.write() } catch { self.error = "Invalid schedule: \(error.localizedDescription)"; return }
        saving = true
        Task {
            do {
                try await ble.commitSchedule(write)
                let stored = ble.scheduleList?.schedules.first { $0.number == write.number }
                if stored == nil {
                    error = "The schedule wasn't saved. Try again."
                } else {
                    dismiss()
                }
            } catch {
                self.error = error.localizedDescription
            }
            saving = false
        }
    }
}

struct DayPicker: View {
    @Binding var days: Set<Int>

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<7, id: \.self) { day in
                let on = days.contains(day)
                Button {
                    if on { days.remove(day) } else { days.insert(day) }
                } label: {
                    Text(String(AirzoneSchedule.dayLabels[day].prefix(2)))
                        .font(.caption.weight(.semibold))
                        .frame(width: 30, height: 26)
                        .background(on ? Color.accentColor : Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
                        .foregroundStyle(on ? .white : .primary)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityLabel(AirzoneSchedule.dayLabels[day])
            }
        }
    }
}
