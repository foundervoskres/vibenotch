import Foundation

/// JSON that keeps the order of its keys and the original text of every value it does not change.
/// settings.json is the user's file (often kept in git): adding or removing VibeNotch's hooks must not
/// reorder or reformat the rest of it. Written the way Claude writes it (two spaces, `"key": value`).
indirect enum OrderedJSON {
    /// Members with their key as written (quotes and escapes) and as a string.
    case object([(raw: String, key: String, value: OrderedJSON)])
    case array([OrderedJSON])
    /// A string, number, true, false or null, exactly as written.
    case scalar(String)

    // MARK: Reading

    static func parse(_ data: Data) -> OrderedJSON? {
        var p = Parser(bytes: Array(data))
        guard let v = p.value() else { return nil }
        p.skipSpace()
        return p.i == p.bytes.count ? v : nil
    }

    private struct Parser {
        let bytes: [UInt8]
        var i = 0

        mutating func skipSpace() {
            while i < bytes.count, [0x20, 0x0A, 0x0D, 0x09].contains(bytes[i]) { i += 1 }
        }

        mutating func value() -> OrderedJSON? {
            skipSpace()
            guard i < bytes.count else { return nil }
            switch bytes[i] {
            case UInt8(ascii: "{"):
                i += 1
                var members: [(raw: String, key: String, value: OrderedJSON)] = []
                skipSpace()
                if i < bytes.count, bytes[i] == UInt8(ascii: "}") { i += 1; return .object(members) }
                while true {
                    skipSpace()
                    guard let raw = string(), let key = OrderedJSON.decode(raw) as? String else { return nil }
                    skipSpace()
                    guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { return nil }
                    i += 1
                    guard let v = value() else { return nil }
                    members.append((raw, key, v))
                    skipSpace()
                    guard i < bytes.count else { return nil }
                    if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                    if bytes[i] == UInt8(ascii: "}") { i += 1; return .object(members) }
                    return nil
                }
            case UInt8(ascii: "["):
                i += 1
                var items: [OrderedJSON] = []
                skipSpace()
                if i < bytes.count, bytes[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
                while true {
                    guard let v = value() else { return nil }
                    items.append(v)
                    skipSpace()
                    guard i < bytes.count else { return nil }
                    if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                    if bytes[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
                    return nil
                }
            case UInt8(ascii: "\""):
                return string().map { .scalar($0) }
            default:
                let start = i
                while i < bytes.count, !",]} \n\r\t".utf8.contains(bytes[i]) { i += 1 }
                let raw = String(decoding: bytes[start..<i], as: UTF8.self)
                return OrderedJSON.decode(raw) == nil ? nil : .scalar(raw)
            }
        }

        /// A string token, quotes and escapes included.
        mutating func string() -> String? {
            guard i < bytes.count, bytes[i] == UInt8(ascii: "\"") else { return nil }
            let start = i
            i += 1
            while i < bytes.count {
                if bytes[i] == UInt8(ascii: "\\") { i += 2; continue }
                if bytes[i] == UInt8(ascii: "\"") { i += 1; return String(decoding: bytes[start..<i], as: UTF8.self) }
                i += 1
            }
            return nil
        }
    }

    static func decode(_ raw: String) -> Any? {
        try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: .fragmentsAllowed)
    }

    // MARK: Changing

    /// `value` (as JSONSerialization reads it) laid out like `old`: keys keep their old order (new ones
    /// follow, sorted), and every unchanged value keeps its old text.
    static func make(_ value: Any, like old: OrderedJSON?) -> OrderedJSON {
        if let d = value as? [String: Any] {
            var members: [(raw: String, key: String, value: OrderedJSON)] = []
            var oldMembers: [(raw: String, key: String, value: OrderedJSON)] = []
            if case .object(let m)? = old { oldMembers = m }
            for m in oldMembers { if let v = d[m.key] { members.append((m.raw, m.key, make(v, like: m.value))) } }
            for k in d.keys.sorted() where !oldMembers.contains(where: { $0.key == k }) {
                members.append((scalarText(k), k, make(d[k]!, like: nil)))
            }
            return .object(members)
        }
        if let a = value as? [Any] {
            var olds: [OrderedJSON] = []
            if case .array(let o)? = old { olds = o }
            return .array(a.enumerated().map { make($1, like: $0 < olds.count ? olds[$0] : nil) })
        }
        if case .scalar(let raw)? = old, let was = decode(raw) as? NSObject, was.isEqual(value) { return .scalar(raw) }
        return .scalar(scalarText(value))
    }

    private static func scalarText(_ v: Any) -> String {
        if v is NSNull { return "null" }
        if let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
        if let n = v as? NSNumber { return n.stringValue }
        let data = (try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data("null".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Writing

    func text(indent: String = "") -> String {
        let inner = indent + "  "
        switch self {
        case .scalar(let raw): return raw
        case .object(let m):
            if m.isEmpty { return "{}" }
            return "{\n" + m.map { inner + $0.raw + ": " + $0.value.text(indent: inner) }.joined(separator: ",\n") + "\n" + indent + "}"
        case .array(let a):
            if a.isEmpty { return "[]" }
            return "[\n" + a.map { inner + $0.text(indent: inner) }.joined(separator: ",\n") + "\n" + indent + "]"
        }
    }
}
