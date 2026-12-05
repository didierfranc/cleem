import Foundation

/// Service and characteristic UUIDs, confirmed by a GATT inventory (docs/protocol.md).
public enum AirzoneUUID {
    public static let service = "AABB"
    public static let comm = "C300"
    /// Absent on the CE8 controller tested; kept for other models.
    public static let auth = "B7D12232-F990-4C13-9A99-7CE6194B26EB"
    public static let namePrefixes = ["AZWS", "AIT", "AZCLOUD", "AZP", "AZW5G", "AZ8CB"]
}

public enum AirzoneCommand {
    /// The only `cmd` commands the app agrees to send.
    public static let readOnly: [String] = [
        "info", "get_topology_info", "get_extrainfo", "get_ws_state", "getservices",
    ]
    /// Never sent, whatever the UI. `unlock` (PIN) opens installer functions: not needed here.
    public static let forbidden: Set<String> = [
        "reset", "reset_network", "connect", "disconnect", "scan", "detect_system", "unlock",
    ]
}

public enum ProtocolError: Error, LocalizedError, Equatable {
    case forbidden(String)
    case notValidated(String)
    case invalidJSON(Int)
    case notObject

    public var errorDescription: String? {
        switch self {
        case .forbidden(let c): "Forbidden command: \(c)"
        case .notValidated(let c): "Command not validated: \(c)"
        case .invalidJSON(let n): "Invalid or incomplete JSON response (\(n) chars)"
        case .notObject: "Unexpected JSON response (not an object)"
        }
    }
}

public enum AirzoneProtocol {
    public static let bufferSize = 512

    /// Builds `{"cmd":"…",…}` with `cmd` first, like JSON.stringify in the official app.
    public static func encode(_ cmd: String, params: [(String, Any)] = []) throws -> Data {
        if AirzoneCommand.forbidden.contains(cmd) { throw ProtocolError.forbidden(cmd) }
        guard AirzoneCommand.readOnly.contains(cmd) else { throw ProtocolError.notValidated(cmd) }
        var parts = ["\"cmd\":\(try fragment(cmd))"]
        for (key, value) in params {
            parts.append("\(try fragment(key)):\(try fragment(value))")
        }
        return Data("{\(parts.joined(separator: ","))}".utf8)
    }

    /// Equivalent of readDeviceBuffer: caps at 512 bytes, rejects an empty or null buffer, trims.
    public static func decodeBuffer(_ data: Data) -> String? {
        let raw = data.prefix(bufferSize)
        if raw.isEmpty || raw == Data([0]) { return nil }
        guard let text = String(data: raw, encoding: .utf8) else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func parse(_ text: String) throws -> [String: Any] {
        // Also strips control characters: the controller can return stray bytes
        // (e.g. "Night off\u{1}\u{2}\u{3}" in a schedule name), which makes the JSON invalid.
        let clean = String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.value >= 0x20 }))
        guard let obj = try? JSONSerialization.jsonObject(with: Data(clean.utf8), options: [.fragmentsAllowed])
        else { throw ProtocolError.invalidJSON(clean.count) }
        guard let dict = obj as? [String: Any] else { throw ProtocolError.notObject }
        return dict
    }

    public static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined(separator: " ")
    }

    private static func fragment(_ value: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
        return String(decoding: data, as: UTF8.self)
    }
}

/// Reassembles fragments (notifications or successive reads) until a complete JSON object is obtained.
/// The actual pagination (`next` object) is not known yet: this only concatenates.
public struct ResponseAssembler {
    public private(set) var buffer = Data()
    public let maxSize: Int

    public init(maxSize: Int = 64 * 1024) { self.maxSize = maxSize }

    public mutating func reset() { buffer.removeAll() }

    /// Appends a fragment; returns the complete JSON text once the braces are balanced.
    public mutating func append(_ chunk: Data) -> String? {
        let trimmed = chunk.filter { $0 != 0 }
        buffer.append(trimmed)
        if buffer.count > maxSize { buffer.removeAll(); return nil }
        guard let text = String(data: buffer, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            text.hasPrefix("{"), Self.isBalanced(text) else { return nil }
        buffer.removeAll()
        return text
    }

    static func isBalanced(_ text: String) -> Bool {
        var depth = 0, inString = false, escaped = false
        for ch in text {
            if inString {
                if escaped { escaped = false } else if ch == "\\" { escaped = true } else if ch == "\"" { inString = false }
                continue
            }
            switch ch {
            case "\"": inString = true
            case "{", "[": depth += 1
            case "}", "]": depth -= 1
            default: break
            }
        }
        return depth == 0 && !inString
    }
}
