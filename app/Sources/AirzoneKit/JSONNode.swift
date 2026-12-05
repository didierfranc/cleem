import Foundation

/// Displayable JSON tree (OutlineGroup), keys sorted for a stable display.
public struct JSONNode: Identifiable, Hashable {
    public let id: String
    public let key: String
    public let value: String?
    public let kind: String
    public let children: [JSONNode]?

    public static func build(key: String = "root", _ any: Any, path: String = "$") -> JSONNode {
        switch any {
        case let dict as [String: Any]:
            let kids = dict.keys.sorted().map { build(key: $0, dict[$0]!, path: "\(path).\($0)") }
            return JSONNode(id: path, key: key, value: "{\(dict.count)}", kind: "object", children: kids)
        case let array as [Any]:
            let kids = array.enumerated().map { build(key: "[\($0.offset)]", $0.element, path: "\(path)[\($0.offset)]") }
            return JSONNode(id: path, key: key, value: "[\(array.count)]", kind: "list", children: kids)
        case let n as NSNumber:
            let isBool = CFGetTypeID(n) == CFBooleanGetTypeID()
            return JSONNode(id: path, key: key, value: isBool ? (n.boolValue ? "true" : "false") : n.stringValue,
                            kind: isBool ? "bool" : "number", children: nil)
        case let s as String:
            return JSONNode(id: path, key: key, value: "\"\(s)\"", kind: "string", children: nil)
        case is NSNull:
            return JSONNode(id: path, key: key, value: "null", kind: "null", children: nil)
        default:
            return JSONNode(id: path, key: key, value: String(describing: any), kind: "?", children: nil)
        }
    }
}
