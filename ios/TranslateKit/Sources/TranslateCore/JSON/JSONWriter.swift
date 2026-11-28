import Foundation

// A writer that matches JavaScript's `JSON.stringify(value, null, indent)` exactly: key order,
// separators (",", ":" compact; ": " and newlines when indented), empty containers as "[]" / "{}",
// string escaping and number formatting.

extension JSONValue {
    /// `JSON.stringify(value)` (indent 0) or `JSON.stringify(value, null, indent)`.
    public func stringify(indent: Int = 0) -> String {
        var out = ""
        write(into: &out, indentUnit: String(repeating: " ", count: max(0, min(indent, 10))), current: "")
        return out
    }

    /// UTF-8 bytes of `stringify(indent:)`.
    public func data(indent: Int = 0) -> Data {
        Data(stringify(indent: indent).utf8)
    }

    private func write(into out: inout String, indentUnit: String, current: String) {
        switch self {
        case .null: out += "null"
        case .bool(let b): out += b ? "true" : "false"
        case .number(let n): out += JSONText.number(n)
        case .string(let s): out += JSONText.quote(s)
        case .array(let a):
            if a.isEmpty {
                out += "[]"
                return
            }
            let inner = current + indentUnit
            out += "["
            for (i, v) in a.enumerated() {
                if i > 0 { out += "," }
                if !indentUnit.isEmpty { out += "\n" + inner }
                v.write(into: &out, indentUnit: indentUnit, current: inner)
            }
            if !indentUnit.isEmpty { out += "\n" + current }
            out += "]"
        case .object(let o):
            if o.isEmpty {
                out += "{}"
                return
            }
            let inner = current + indentUnit
            out += "{"
            var first = true
            for (k, v) in o {
                if !first { out += "," }
                first = false
                if !indentUnit.isEmpty { out += "\n" + inner }
                out += JSONText.quote(k)
                out += indentUnit.isEmpty ? ":" : ": "
                v.write(into: &out, indentUnit: indentUnit, current: inner)
            }
            if !indentUnit.isEmpty { out += "\n" + current }
            out += "}"
        }
    }
}

/// JavaScript-compatible JSON text helpers.
public enum JSONText {
    /// `JSON.stringify(string)`: quotes, escapes `"` `\` and controls below U+0020 (short escapes
    /// for \b \f \n \r \t, otherwise lowercase `\u00xx`); everything else, including "/", U+007F,
    /// U+2028/2029 and all non-ASCII, stays literal.
    public static func quote(_ s: String) -> String {
        var out = "\""
        out.reserveCapacity(s.utf8.count + 2)
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x08: out += "\\b"
            case 0x0C: out += "\\f"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0..<0x20:
                let hex = String(scalar.value, radix: 16)
                out += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
        return out
    }

    /// JavaScript `Number.prototype.toString()` for a finite double; non-finite values give "null"
    /// (what `JSON.stringify` writes for them).
    public static func number(_ value: Double) -> String {
        guard value.isFinite else { return "null" }
        if value == 0 { return "0" }  // also -0
        if value == value.rounded(), abs(value) < 1e21, abs(value) <= 9_007_199_254_740_992 {
            return String(Int64(value))
        }
        // Shortest round-trip digits from Swift, re-laid out with the ECMAScript rules.
        let negative = value < 0
        let (digits, pointPos) = decimalDigits(abs(value))
        let k = digits.count
        let n = pointPos
        var s: String
        if k <= n && n <= 21 {
            s = digits + String(repeating: "0", count: n - k)
        } else if 0 < n && n <= 21 {
            let i = digits.index(digits.startIndex, offsetBy: n)
            s = digits[..<i] + "." + digits[i...]
        } else if -6 < n && n <= 0 {
            s = "0." + String(repeating: "0", count: -n) + digits
        } else {
            let e = n - 1
            let exp = (e >= 0 ? "+" : "-") + String(abs(e))
            s = k == 1 ? digits + "e" + exp : String(digits.first!) + "." + digits.dropFirst() + "e" + exp
        }
        return negative ? "-" + s : s
    }

    /// Digits `d1...dk` (no leading/trailing zeros) and `n` such that value = 0.d1...dk × 10^n.
    private static func decimalDigits(_ value: Double) -> (String, Int) {
        let text = value.description  // shortest round-trip, e.g. "0.82", "1e-07", "1.5e+300"
        var mantissa = Substring(text)
        var exponent = 0
        if let e = text.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            mantissa = text[..<e]
            exponent = Int(text[text.index(after: e)...]) ?? 0
        }
        var intPart = Substring(mantissa)
        var fracPart = Substring("")
        if let dot = mantissa.firstIndex(of: ".") {
            intPart = mantissa[..<dot]
            fracPart = mantissa[mantissa.index(after: dot)...]
        }
        var all = String(intPart) + String(fracPart)
        var n = intPart.count + exponent
        while all.hasPrefix("0") {
            all.removeFirst()
            n -= 1
        }
        while all.hasSuffix("0") { all.removeLast() }
        if all.isEmpty { return ("0", 1) }
        return (all, n)
    }
}
