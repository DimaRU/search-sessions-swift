// A JSON value that parses and prints the way serde_json does, so the jsonl
// rows and `tool_result` text match the Rust build byte for byte: keys print
// sorted (serde_json's Value is a BTreeMap), `/` and non-ASCII stay raw, and
// floats use ryu's shortest form ("3.0", "1e16").

enum JSONNumber {
    case uint(UInt64)
    case int(Int64)
    case float(Double)
}

indirect enum JSON {
    case null
    case bool(Bool)
    case number(JSONNumber)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    subscript(key: String) -> JSON? {
        if case .object(let fields) = self { return fields[key] }
        return nil
    }

    var string: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var array: [JSON]? {
        if case .array(let a) = self { return a }
        return nil
    }

    /// `record.get(key).and_then(as_str)`
    func str(_ key: String) -> String? { self[key]?.string }

    // ─── Parsing ────────────────────────────────────────────────────

    static func parse(_ bytes: some Collection<UInt8>) -> JSON? {
        if let result = bytes.withContiguousStorageIfAvailable({ buffer in
            var parser = JSONParser(bytes: buffer)
            return parser.document()
        }) {
            return result
        }
        let copy = Array(bytes)
        return copy.withUnsafeBufferPointer { buffer in
            var parser = JSONParser(bytes: buffer)
            return parser.document()
        }
    }

    static func parse(_ text: String) -> JSON? {
        var text = text
        return text.withUTF8 { buffer in
            var parser = JSONParser(bytes: buffer)
            return parser.document()
        }
    }

    // ─── Printing ───────────────────────────────────────────────────

    /// Compact form, as serde_json's `Value::to_string`
    var serialized: String {
        var out: [UInt8] = []
        write(to: &out)
        return String(decoding: out, as: UTF8.self)
    }

    func write(to out: inout [UInt8]) {
        switch self {
        case .null: out.append(contentsOf: "null".utf8)
        case .bool(let b): out.append(contentsOf: (b ? "true" : "false").utf8)
        case .number(let n): out.append(contentsOf: n.serialized.utf8)
        case .string(let s): writeJSONString(s, to: &out)
        case .array(let items):
            out.append(UInt8(ascii: "["))
            for (i, item) in items.enumerated() {
                if i > 0 { out.append(UInt8(ascii: ",")) }
                item.write(to: &out)
            }
            out.append(UInt8(ascii: "]"))
        case .object(let fields):
            out.append(UInt8(ascii: "{"))
            let keys = fields.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
            for (i, key) in keys.enumerated() {
                if i > 0 { out.append(UInt8(ascii: ",")) }
                writeJSONString(key, to: &out)
                out.append(UInt8(ascii: ":"))
                fields[key]!.write(to: &out)
            }
            out.append(UInt8(ascii: "}"))
        }
    }
}

extension JSONNumber {
    var serialized: String {
        switch self {
        case .uint(let v): return String(v)
        case .int(let v): return String(v)
        case .float(let d): return formatDouble(d)
        }
    }
}

/// serde_json's string escaping: only `"`, `\` and control characters
func writeJSONString(_ s: String, to out: inout [UInt8]) {
    let hex = Array("0123456789abcdef".utf8)
    out.append(UInt8(ascii: "\""))
    for byte in s.utf8 {
        switch byte {
        case UInt8(ascii: "\""): out.append(contentsOf: [92, 34])
        case UInt8(ascii: "\\"): out.append(contentsOf: [92, 92])
        case 0x08: out.append(contentsOf: [92, UInt8(ascii: "b")])
        case 0x0C: out.append(contentsOf: [92, UInt8(ascii: "f")])
        case 0x0A: out.append(contentsOf: [92, UInt8(ascii: "n")])
        case 0x0D: out.append(contentsOf: [92, UInt8(ascii: "r")])
        case 0x09: out.append(contentsOf: [92, UInt8(ascii: "t")])
        case 0..<0x20:
            out.append(contentsOf: Array("\\u00".utf8))
            out.append(hex[Int(byte >> 4)])
            out.append(hex[Int(byte & 0xF)])
        default: out.append(byte)
        }
    }
    out.append(UInt8(ascii: "\""))
}

func jsonString(_ s: String) -> String {
    var out: [UInt8] = []
    writeJSONString(s, to: &out)
    return String(decoding: out, as: UTF8.self)
}

/// A finite double the way ryu (serde_json's float printer) spells it
func formatDouble(_ d: Double) -> String {
    guard d.isFinite else { return "null" }
    if d == 0 { return d.sign == .minus ? "-0.0" : "0.0" }
    // Swift's description already holds the shortest round-trip digits;
    // only the layout differs from ryu's.
    var text = d.magnitude.description
    var exponent = 0
    if let e = text.firstIndex(where: { $0 == "e" || $0 == "E" }) {
        exponent = Int(text[text.index(after: e)...]) ?? 0
        text = String(text[..<e])
    }
    var intPart = text
    var fracPart = ""
    if let dot = text.firstIndex(of: ".") {
        intPart = String(text[..<dot])
        fracPart = String(text[text.index(after: dot)...])
    }
    var digits = Array(intPart + fracPart)
    var k = exponent - fracPart.count
    while digits.count > 1 && digits.first == "0" { digits.removeFirst() }
    while digits.count > 1 && digits.last == "0" { digits.removeLast(); k += 1 }
    let length = digits.count
    let kk = length + k
    let sign = d.sign == .minus ? "-" : ""
    let all = String(digits)

    if k >= 0 && kk <= 16 {
        return sign + all + String(repeating: "0", count: k) + ".0"
    } else if kk > 0 && kk <= 16 {
        return sign + String(digits[..<kk]) + "." + String(digits[kk...])
    } else if kk > -5 && kk <= 0 {
        return sign + "0." + String(repeating: "0", count: -kk) + all
    } else if length == 1 {
        return sign + all + "e" + String(kk - 1)
    } else {
        return sign + String(digits[0]) + "." + String(digits[1...]) + "e" + String(kk - 1)
    }
}

/// Strict RFC 8259 parser with serde_json's rules: no trailing commas, no
/// raw control characters or lone surrogates in strings, depth limit 128.
private struct JSONParser {
    let bytes: UnsafeBufferPointer<UInt8>
    var i = 0
    var depth = 0

    init(bytes: UnsafeBufferPointer<UInt8>) { self.bytes = bytes }

    mutating func document() -> JSON? {
        skipWhitespace()
        guard let value = value() else { return nil }
        skipWhitespace()
        return i == bytes.count ? value : nil
    }

    mutating func skipWhitespace() {
        while i < bytes.count {
            switch bytes[i] {
            case 0x20, 0x09, 0x0A, 0x0D: i += 1
            default: return
            }
        }
    }

    mutating func value() -> JSON? {
        guard i < bytes.count else { return nil }
        switch bytes[i] {
        case UInt8(ascii: "{"): return object()
        case UInt8(ascii: "["): return array()
        case UInt8(ascii: "\""): return string().map(JSON.string)
        case UInt8(ascii: "t"): return literal("true", .bool(true))
        case UInt8(ascii: "f"): return literal("false", .bool(false))
        case UInt8(ascii: "n"): return literal("null", .null)
        case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): return number()
        default: return nil
        }
    }

    mutating func literal(_ word: String, _ result: JSON) -> JSON? {
        let w = Array(word.utf8)
        guard i + w.count <= bytes.count else { return nil }
        for j in 0..<w.count where bytes[i + j] != w[j] { return nil }
        i += w.count
        return result
    }

    mutating func enter() -> Bool {
        depth += 1
        return depth <= 128
    }

    mutating func object() -> JSON? {
        guard enter() else { return nil }
        defer { depth -= 1 }
        i += 1
        var fields: [String: JSON] = [:]
        skipWhitespace()
        if i < bytes.count && bytes[i] == UInt8(ascii: "}") {
            i += 1
            return .object(fields)
        }
        while true {
            skipWhitespace()
            guard i < bytes.count, bytes[i] == UInt8(ascii: "\""), let key = string() else { return nil }
            skipWhitespace()
            guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { return nil }
            i += 1
            skipWhitespace()
            guard let v = value() else { return nil }
            fields[key] = v
            skipWhitespace()
            guard i < bytes.count else { return nil }
            if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
            if bytes[i] == UInt8(ascii: "}") { i += 1; return .object(fields) }
            return nil
        }
    }

    mutating func array() -> JSON? {
        guard enter() else { return nil }
        defer { depth -= 1 }
        i += 1
        var items: [JSON] = []
        skipWhitespace()
        if i < bytes.count && bytes[i] == UInt8(ascii: "]") {
            i += 1
            return .array(items)
        }
        while true {
            skipWhitespace()
            guard let v = value() else { return nil }
            items.append(v)
            skipWhitespace()
            guard i < bytes.count else { return nil }
            if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
            if bytes[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
            return nil
        }
    }

    mutating func hex4() -> UInt32? {
        guard i + 4 <= bytes.count else { return nil }
        var v: UInt32 = 0
        for j in 0..<4 {
            let c = bytes[i + j]
            let d: UInt32
            switch c {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): d = UInt32(c - UInt8(ascii: "0"))
            case UInt8(ascii: "a")...UInt8(ascii: "f"): d = UInt32(c - UInt8(ascii: "a") + 10)
            case UInt8(ascii: "A")...UInt8(ascii: "F"): d = UInt32(c - UInt8(ascii: "A") + 10)
            default: return nil
            }
            v = v << 4 | d
        }
        i += 4
        return v
    }

    mutating func string() -> String? {
        i += 1
        let start = i
        // Fast path: no escapes
        while i < bytes.count {
            let c = bytes[i]
            if c == UInt8(ascii: "\"") {
                let s = String(validating: UnsafeBufferPointer(rebasing: bytes[start..<i]), as: UTF8.self)
                i += 1
                return s
            }
            if c == UInt8(ascii: "\\") || c < 0x20 { break }
            i += 1
        }
        var buf = Array(bytes[start..<i])
        while true {
            guard i < bytes.count else { return nil }
            let c = bytes[i]
            if c == UInt8(ascii: "\"") {
                i += 1
                return String(validating: buf, as: UTF8.self)
            }
            if c < 0x20 { return nil }
            if c != UInt8(ascii: "\\") {
                buf.append(c)
                i += 1
                continue
            }
            i += 1
            guard i < bytes.count else { return nil }
            let e = bytes[i]
            i += 1
            switch e {
            case UInt8(ascii: "\""): buf.append(0x22)
            case UInt8(ascii: "\\"): buf.append(0x5C)
            case UInt8(ascii: "/"): buf.append(0x2F)
            case UInt8(ascii: "b"): buf.append(0x08)
            case UInt8(ascii: "f"): buf.append(0x0C)
            case UInt8(ascii: "n"): buf.append(0x0A)
            case UInt8(ascii: "r"): buf.append(0x0D)
            case UInt8(ascii: "t"): buf.append(0x09)
            case UInt8(ascii: "u"):
                guard var code = hex4() else { return nil }
                if (0xD800...0xDBFF).contains(code) {
                    guard i + 2 <= bytes.count, bytes[i] == UInt8(ascii: "\\"), bytes[i + 1] == UInt8(ascii: "u") else { return nil }
                    i += 2
                    guard let low = hex4(), (0xDC00...0xDFFF).contains(low) else { return nil }
                    code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                } else if (0xDC00...0xDFFF).contains(code) {
                    return nil
                }
                guard let scalar = Unicode.Scalar(code) else { return nil }
                buf.append(contentsOf: String(Character(scalar)).utf8)
            default:
                return nil
            }
        }
    }

    mutating func number() -> JSON? {
        let start = i
        let negative = bytes[i] == UInt8(ascii: "-")
        if negative { i += 1 }
        func isDigit(_ j: Int) -> Bool {
            j < bytes.count && bytes[j] >= UInt8(ascii: "0") && bytes[j] <= UInt8(ascii: "9")
        }
        guard i < bytes.count else { return nil }
        if bytes[i] == UInt8(ascii: "0") {
            i += 1
        } else if isDigit(i) {
            while isDigit(i) { i += 1 }
        } else {
            return nil
        }
        var isFloat = false
        if i < bytes.count && bytes[i] == UInt8(ascii: ".") {
            isFloat = true
            i += 1
            guard isDigit(i) else { return nil }
            while isDigit(i) { i += 1 }
        }
        if i < bytes.count && (bytes[i] == UInt8(ascii: "e") || bytes[i] == UInt8(ascii: "E")) {
            isFloat = true
            i += 1
            if i < bytes.count && (bytes[i] == UInt8(ascii: "+") || bytes[i] == UInt8(ascii: "-")) { i += 1 }
            guard isDigit(i) else { return nil }
            while isDigit(i) { i += 1 }
        }
        let text = String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<i]), as: UTF8.self)
        if !isFloat {
            if negative {
                if let v = Int64(text) {
                    // serde_json reads -0 as the float -0.0
                    return .number(v == 0 ? .float(-0.0) : .int(v))
                }
            } else if let v = UInt64(text) {
                return .number(.uint(v))
            }
        }
        guard let d = Double(text), d.isFinite else { return nil }
        return .number(.float(d))
    }
}
