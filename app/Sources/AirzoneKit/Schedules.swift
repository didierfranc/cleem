import Foundation

/// Controller time schedule, as returned by `info_ws_sched` (read-only).
///
/// Format decoded from the Airzone Cloud 4.28.2 APK (`saveBleSchedule`, `getSchedules`):
/// `{"schedule_number":0,"name":"…","type":"week","prog_enabled":true,
///   "zones":[{"systemid":1,"zone_numbers":[1,2]}],
///   "conf":{"days":[0,1,2,3,4],"hour":7,"minutes":30,
///           "exec":{"zona_modooper_on":1,"zona_tempconsigna_tempconsigna":"21","zona_modooper_modo":5}}}`
/// Days: 0 = Monday … 6 = Sunday. Calendar: adds `start_month`/`start_day`/`end_month`/`end_day`.
public struct AirzoneSchedule: Identifiable, Equatable, Sendable {
    public struct ZoneRef: Hashable, Sendable {
        public let systemID: Int
        public let zoneID: Int
        public init(systemID: Int, zoneID: Int) { self.systemID = systemID; self.zoneID = zoneID }
    }

    public let number: Int
    public var id: Int { number }
    public let name: String?
    /// `week`, `calendar`, `acs`, `vmc` or `relay`.
    public let type: String
    public let enabled: Bool?
    public let zones: [ZoneRef]
    public let days: [Int]
    public let hour: Int?
    public let minutes: Int?
    public let startMonth: Int?
    public let startDay: Int?
    public let endMonth: Int?
    public let endDay: Int?
    /// Parameters applied at the scheduled time, raw values.
    public let exec: [String: String]

    public var power: Bool? { exec["zona_modooper_on"].flatMap(Int.init).map { $0 == 1 } }
    public var setpoint: Double? { exec["zona_tempconsigna_tempconsigna"].flatMap(Double.init) }
    public var mode: AirzoneMode? { exec["zona_modooper_modo"].flatMap(Int.init).flatMap(AirzoneMode.init(rawValue:)) }

    public var timeLabel: String? {
        guard let hour else { return nil }
        return String(format: "%02d:%02d", hour, minutes ?? 0)
    }

    public static let dayLabels = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

    public var daysLabel: String {
        let sorted = Set(days).sorted()
        if sorted == Array(0...6) { return "Every day" }
        if sorted == Array(0...4) { return "Weekdays" }
        if sorted == [5, 6] { return "Weekend" }
        return sorted.compactMap { (0..<7).contains($0) ? Self.dayLabels[$0] : "?\($0)" }.joined(separator: " ")
    }
}

public struct AirzoneScheduleList: Equatable, Sendable {
    public let schedules: [AirzoneSchedule]
    /// `max_sched_num` when the controller provides it (24 in the APK).
    public let maxCount: Int?

    /// Parses an `info_ws_sched` response. Returns `nil` if the `sched` key is missing.
    public static func parse(_ raw: String) -> AirzoneScheduleList? {
        guard let root = try? AirzoneProtocol.parse(raw) else { return nil }
        // The list may be at the root or inside an envelope (`info_ws_sched`, `data`…).
        let container: [String: Any]? = root["sched"] != nil ? root
            : root.values.lazy.compactMap { $0 as? [String: Any] }.first { $0["sched"] != nil }
        guard let container, let list = container["sched"] as? [Any] else { return nil }
        let schedules = list.compactMap { ($0 as? [String: Any]).flatMap(AirzoneSchedule.init(json:)) }
            .sorted { $0.number < $1.number }
        return AirzoneScheduleList(schedules: schedules, maxCount: int(container["max_sched_num"]))
    }
}

extension AirzoneSchedule {
    init?(json: [String: Any]) {
        guard let number = int(json["schedule_number"]) else { return nil }
        self.number = number
        name = (json["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        type = json["type"] as? String ?? "?"
        enabled = bool(json["prog_enabled"])
        zones = (json["zones"] as? [[String: Any]] ?? []).flatMap { entry -> [ZoneRef] in
            let system = int(entry["systemid"]) ?? 0
            return (entry["zone_numbers"] as? [Any] ?? []).compactMap(int).map { ZoneRef(systemID: system, zoneID: $0) }
        }
        let conf = json["conf"] as? [String: Any] ?? [:]
        days = (conf["days"] as? [Any] ?? []).compactMap(int)
        hour = int(conf["hour"])
        minutes = int(conf["minutes"])
        startMonth = int(conf["start_month"])
        startDay = int(conf["start_day"])
        endMonth = int(conf["end_month"])
        endDay = int(conf["end_day"])
        exec = (conf["exec"] as? [String: Any] ?? [:]).mapValues(stringValue)
    }
}

private func int(_ value: Any?) -> Int? {
    switch value {
    case let n as NSNumber: n.intValue
    case let s as String: Int(s)
    default: nil
    }
}

private func bool(_ value: Any?) -> Bool? {
    switch value {
    case let n as NSNumber: n.boolValue
    case let s as String: ["1", "true"].contains(s.lowercased())
    default: nil
    }
}

private func stringValue(_ value: Any) -> String {
    switch value {
    case let s as String: s
    case let n as NSNumber: n.stringValue
    default:
        (try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "\(value)"
    }
}

// MARK: - Writes (official app format, tested on a real controller)

/// Creates or modifies a weekly zone schedule: `{"mod_ws_sched": {"sched": …}}`.
public struct ScheduleWrite: Equatable, Sendable {
    public let number: Int
    public let name: String
    public let enabled: Bool
    public let zones: [AirzoneSchedule.ZoneRef]
    public let days: [Int]
    public let hour: Int
    public let minutes: Int
    public let power: Bool
    public let setpoint: Double?
    public let mode: AirzoneMode?

    public static let maxCount = 24

    public init(number: Int, name: String, enabled: Bool, zones: [AirzoneSchedule.ZoneRef], days: [Int],
                hour: Int, minutes: Int, power: Bool, setpoint: Double? = nil, mode: AirzoneMode? = nil) throws {
        guard (0..<Self.maxCount).contains(number) else { throw ProtocolError.notValidated("schedule_number \(number)") }
        guard !zones.isEmpty, zones.allSatisfy({ $0.zoneID >= 1 }) else { throw ProtocolError.notValidated("zones") }
        let days = Set(days).sorted()
        guard !days.isEmpty, days.allSatisfy((0...6).contains) else { throw ProtocolError.notValidated("days \(days)") }
        guard (0...23).contains(hour), (0...59).contains(minutes) else { throw ProtocolError.notValidated("time \(hour):\(minutes)") }
        guard !name.isEmpty, name.count <= 24, name.allSatisfy({ $0.isASCII && !$0.isNewline && $0 != "\"" && $0 != "\\" }) else {
            throw ProtocolError.notValidated("name")
        }
        if let setpoint { guard (10...35).contains(setpoint) else { throw ProtocolError.notValidated("setpoint \(setpoint)") } }
        if let mode { guard AirzoneMode.selectable.contains(mode) else { throw ProtocolError.notValidated("mode \(mode.rawValue)") } }
        self.number = number; self.name = name; self.enabled = enabled; self.zones = zones; self.days = days
        self.hour = hour; self.minutes = minutes; self.power = power; self.setpoint = setpoint; self.mode = mode
    }

    public var sched: [String: Any] {
        var exec: [String: Any] = ["zona_modooper_on": power ? 1 : 0]
        if let setpoint { exec["zona_tempconsigna_tempconsigna"] = setpoint.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US_POSIX")).grouping(.never)) }
        if let mode { exec["zona_modooper_modo"] = mode.rawValue }
        let grouped = Dictionary(grouping: zones, by: \.systemID).sorted { $0.key < $1.key }
            .map { ["systemid": $0.key, "zone_numbers": $0.value.map(\.zoneID).sorted()] as [String: Any] }
        return ["schedule_number": number, "name": name, "type": "week", "prog_enabled": enabled, "zones": grouped,
                "conf": ["days": days, "hour": hour, "minutes": minutes, "exec": exec] as [String: Any]]
    }

    public func payload() throws -> String {
        let data = try JSONSerialization.data(withJSONObject: ["mod_ws_sched": ["sched": sched]], options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }
}

/// Deletion: `{"del_ws_sched":{"sched":{"schedule_number":N}}}`.
public struct ScheduleDelete: Equatable, Sendable {
    public let number: Int
    public init(number: Int) throws {
        guard (0..<ScheduleWrite.maxCount).contains(number) else { throw ProtocolError.notValidated("schedule_number \(number)") }
        self.number = number
    }
    public func payload() -> String { #"{"del_ws_sched":{"sched":{"schedule_number":"# + "\(number)}}}" }
}

extension AirzoneSchedule {
    static let editableExecKeys: Set = ["zona_modooper_on", "zona_tempconsigna_tempconsigna", "zona_modooper_modo"]

    /// Weekly zone schedule whose fields are all handled by `ScheduleWrite`.
    public var isEditable: Bool {
        type == "week" && hour != nil && !zones.isEmpty && !days.isEmpty
            && Set(exec.keys).isSubset(of: Self.editableExecKeys) && power != nil
    }
}

extension ScheduleWrite {
    /// Same schedule, only `prog_enabled` changes.
    public init(_ s: AirzoneSchedule, enabled: Bool) throws {
        guard s.isEditable, let hour = s.hour, let power = s.power else { throw ProtocolError.notValidated("schedule \(s.number)") }
        try self.init(number: s.number, name: s.name ?? "Schedule \(s.number + 1)", enabled: enabled, zones: s.zones,
                      days: s.days, hour: hour, minutes: s.minutes ?? 0, power: power,
                      setpoint: s.setpoint, mode: s.mode)
    }
}

extension AirzoneScheduleList {
    /// First free number (like the Airzone app), `nil` if all 24 are taken.
    public var nextFreeNumber: Int? {
        let used = Set(schedules.map(\.number))
        return (0..<ScheduleWrite.maxCount).first { !used.contains($0) }
    }
}
