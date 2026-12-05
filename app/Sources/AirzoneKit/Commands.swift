import Foundation

/// Read-only BLE requests, built byte for byte as in the Airzone 4.28.2 APK
/// (see docs/protocol.md). No write command is exposed here.
public enum AirzoneRequest: Equatable, Sendable {
    case info
    case extraInfo
    case topology
    case services
    case wsState
    case schedules
    /// Parameter list of a device. `type`: "advanced" or "sched".
    case paramList(systemID: Int, zoneID: Int, deviceType: String, type: String)
    /// Parameter values (at most 10 per request, like ITEMS_FOR_FRAGMENT).
    case paramValues(systemID: Int, zoneID: Int, deviceType: String, params: [String])

    public static let maxParamsPerRequest = 10

    public var label: String {
        switch self {
        case .info: "info"
        case .extraInfo: "get_extrainfo"
        case .topology: "get_topology_info"
        case .services: "getservices"
        case .wsState: "get_ws_state"
        case .schedules: "info_ws_sched"
        case .paramList(let s, let z, let t, let type): "getparams \(t) s\(s) z\(z) \(type)"
        case .paramValues(let s, let z, let t, let p): "get \(t) s\(s) z\(z) (\(p.count))"
        }
    }

    /// Response timeout: 100 s for the topology (MAX_TIME_GET_DATA_EXTENDED_CMD), 20 s otherwise.
    public var timeout: Duration { self == .topology ? .seconds(100) : .seconds(20) }

    public func payload() throws -> String {
        switch self {
        case .info: return #"{"cmd":"info"}"#
        case .extraInfo: return #"{"cmd":"get_extrainfo"}"#
        case .topology: return #"{"cmd": "get_topology_info"}"#
        case .services: return #"{"cmd":"getservices"}"#
        case .wsState: return #"{"cmd":"get_ws_state"}"#
        case .schedules: return #"{"info_ws_sched": {}}"#
        case .paramList(let s, let z, let t, let type):
            guard ["advanced", "sched"].contains(type) else { throw ProtocolError.notValidated("getparams \(type)") }
            return #"{"getparams": { "systemid":"# + "\(s)" + #", "device_type":""# + Self.clean(t)
                + #"", "zoneid":"# + "\(z)" + #", "type": ""# + type + #""} }"#
        case .paramValues(let s, let z, let t, let params):
            guard !params.isEmpty, params.count <= Self.maxParamsPerRequest else {
                throw ProtocolError.notValidated("get (\(params.count) parameters)")
            }
            let list = try String(decoding: JSONSerialization.data(withJSONObject: params.map(Self.clean)), as: UTF8.self)
            return #"{"get": {"systemid": "# + "\(s)" + #", "zoneid": "# + "\(z)" + #", "device_type": ""#
                + Self.clean(t) + #"", "params": "# + list + "} }"
        }
    }

    /// Does the response JSON contain the expected key? (like getDeviceData in the APK)
    public func isExpectedResponse(_ obj: [String: Any]) -> Bool {
        switch self {
        case .paramList: obj["infoparams"] != nil
        case .paramValues: obj["info"] != nil
        default: true
        }
    }

    private static func clean(_ s: String) -> String {
        s.filter { $0.isLetter || $0.isNumber || $0 == "_" }
    }
}

public enum BLEFraming {
    /// Written after each incomplete response packet (sendNextCommand).
    public static let next = #"{"next": {} }"#
    /// BLE_MULTIPART_DATA_SIZE_DEFAULT
    public static let multipartChunk = 0x1DF

    /// writeMultipart (ble_version ≥ 3): the command in base64, split and wrapped as
    /// `{"rx":1,"s":<n>,"f":<0|1>,"d":"<base64>"}`.
    public static func multipart(_ command: String, chunk: Int = multipartChunk) -> [String] {
        let b64 = Data(command.utf8).base64EncodedString()
        var frames: [String] = []
        var index = b64.startIndex
        var part = 0
        while index < b64.endIndex {
            let end = b64.index(index, offsetBy: chunk, limitedBy: b64.endIndex) ?? b64.endIndex
            let last = end == b64.endIndex
            frames.append(#"{"rx":1,"s":"# + "\(part)" + #","f":"# + (last ? "1" : "0") + #","d":""# + b64[index..<end] + #""}"#)
            index = end
            part += 1
        }
        return frames
    }

    public static func frames(for command: String, bleVersion: Int) -> [String] {
        bleVersion >= 3 ? multipart(command) : [command]
    }
}

/// Zone setpoint write (the APK's setParams, value sent as text like String(celsius)).
public struct ZoneSetpointWrite: Equatable, Sendable {
    public let systemID: Int
    public let zoneID: Int
    public let celsius: Double

    /// `allowed`: bounds read from the controller; `restoring`: original value, accepted even out of bounds.
    public init(systemID: Int, zoneID: Int, celsius: Double, allowed: ClosedRange<Double>, restoring: Double? = nil) throws {
        let isRestore = restoring.map { abs($0 - celsius) < 0.001 } ?? false
        guard zoneID >= 1, celsius.isFinite, (celsius * 2).rounded() == celsius * 2,
              isRestore || allowed.contains(celsius) else {
            throw ProtocolError.notValidated("setpoint \(celsius)")
        }
        self.systemID = systemID
        self.zoneID = zoneID
        self.celsius = celsius
    }

    /// Equivalent of JS String(number): 18 → "18", 18.5 → "18.5".
    public var valueText: String {
        celsius == celsius.rounded() ? String(Int(celsius)) : String(celsius)
    }

    public func payload() -> String {
        #"{"set": { "systemid":"# + "\(systemID)" + #", "zoneid":"# + "\(zoneID)"
            + #", "device_type":"az_zone", "params": {"zona_tempconsigna_tempconsigna":""# + valueText + #""}} }"#
    }
}

/// Zone on/off: {"zona_modooper_on": 0|1} (a number, like power.web2ble in the APK).
public struct ZonePowerWrite: Equatable, Sendable {
    public let systemID: Int
    public let zoneID: Int
    public let on: Bool

    public init(systemID: Int, zoneID: Int, on: Bool) throws {
        guard zoneID >= 1 else { throw ProtocolError.notValidated("zone \(zoneID)") }
        self.systemID = systemID
        self.zoneID = zoneID
        self.on = on
    }

    public func payload() -> String {
        #"{"set": { "systemid":"# + "\(systemID)" + #", "zoneid":"# + "\(zoneID)"
            + #", "device_type":"az_zone", "params": {"zona_modooper_on":"# + (on ? "1" : "0") + "}} }"
    }
}

/// `zona_modooper_modo` codes (DEVICE_MODES table of APK 4.28.2, module 0x1cbb).
/// The list actually offered comes from `zona_modos`, read on the master zone.
public enum AirzoneMode: Int, CaseIterable, Sendable {
    case stop = 0, fan = 3, heat = 5, dry = 6, emergencyHeat = 7, cool = 9

    /// Modes selectable from the UI (stop and emergency heat excluded).
    public static let selectable: [AirzoneMode] = [.heat, .cool, .dry, .fan]

    public var label: String {
        switch self {
        case .stop: "Stop"
        case .fan: "Fan"
        case .heat: "Heat"
        case .dry: "Dry"
        case .emergencyHeat: "Emergency heat"
        case .cool: "Cool"
        }
    }

    public var symbol: String {
        switch self {
        case .stop: "stop.circle"
        case .fan: "fan"
        case .heat: "flame"
        case .dry: "humidity"
        case .emergencyHeat: "flame.fill"
        case .cool: "snowflake"
        }
    }
}

/// Mode write: `{"zona_modooper_modo": n}` (numeric, like `parseInt` in the APK).
/// Refused if the code is not in the `zona_modos` list read from the controller.
public struct ZoneModeWrite: Equatable, Sendable {
    public let systemID: Int
    public let zoneID: Int
    public let mode: AirzoneMode

    public init(systemID: Int, zoneID: Int, mode: AirzoneMode, available: [Int]) throws {
        guard zoneID >= 1 else { throw ProtocolError.notValidated("zone \(zoneID)") }
        guard AirzoneMode.selectable.contains(mode), available.contains(mode.rawValue) else {
            throw ProtocolError.notValidated("mode \(mode.rawValue) not in zona_modos \(available)")
        }
        self.systemID = systemID
        self.zoneID = zoneID
        self.mode = mode
    }

    public func payload() -> String {
        #"{"set": { "systemid":"# + "\(systemID)" + #", "zoneid":"# + "\(zoneID)"
            + #", "device_type":"az_zone", "params": {"zona_modooper_modo":"# + "\(mode.rawValue)" + "}} }"
    }
}

/// Sets the controller clock, as the official app does on every BLE connection (APK 4.28.2):
/// `{"set_local_time":{"utc_time":…,"utc_offset":<minutes>,"local_time":…}}`.
/// `utc_time` = moment().utc().toISOString(), `local_time` = moment().toISOString(true).
public struct LocalTimeWrite: Equatable, Sendable {
    public let date: Date
    public let timeZone: TimeZone

    public init(date: Date = Date(), timeZone: TimeZone = .current) {
        self.date = date
        self.timeZone = timeZone
    }

    /// UTC offset in minutes at this date (daylight saving included), like moment().utcOffset().
    public var utcOffset: Int { timeZone.secondsFromGMT(for: date) / 60 }

    public var utcTime: String { Self.iso(date, offsetMinutes: 0) }
    public var localTime: String { Self.iso(date, offsetMinutes: utcOffset) }

    public func payload() -> String {
        #"{"set_local_time":{"utc_time":""# + utcTime + #"","utc_offset":"# + "\(utcOffset)"
            + #","local_time":""# + localTime + #""}}"#
    }

    /// ISO 8601 with milliseconds; `Z` in UTC, otherwise `±HH:MM` (moment.js format).
    private static func iso(_ date: Date, offsetMinutes: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: offsetMinutes * 60)!
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: date)
        let ms = (c.nanosecond ?? 0) / 1_000_000
        let base = String(format: "%04d-%02d-%02dT%02d:%02d:%02d.%03d",
                          c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!, ms)
        guard offsetMinutes != 0 else { return base + "Z" }
        let sign = offsetMinutes < 0 ? "-" : "+"
        let a = abs(offsetMinutes)
        return base + String(format: "%@%02d:%02d", sign, a / 60, a % 60)
    }
}
