import Foundation

/// JavaScript string semantics the prompts and speech-text code depend on.
public enum JSString {
    /// `String.prototype.slice(start, end)` on UTF-16 code units. A surrogate pair cut in half
    /// becomes U+FFFD (what the lone surrogate turns into once the text is UTF-8 encoded).
    public static func slice(_ s: String, _ start: Int, _ end: Int? = nil) -> String {
        let units = Array(s.utf16)
        let n = units.count
        func clamp(_ x: Int) -> Int { x < 0 ? max(n + x, 0) : min(x, n) }
        let from = clamp(start)
        let to = clamp(end ?? n)
        guard from < to else { return "" }
        return String(decoding: units[from..<to], as: UTF16.self)
    }

    /// `\s` / the characters `String.prototype.trim()` removes: ECMAScript WhiteSpace and
    /// LineTerminator (TAB, VT, FF, SP, NBSP, ZWNBSP/BOM, Zs, LF, CR, LS, PS). Not U+0085.
    public static func isWhitespace(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F,
            0x3000, 0xFEFF:
            return true
        default:
            return false
        }
    }

    /// `String.prototype.trim()`.
    public static func trim(_ s: String) -> String {
        let scalars = s.unicodeScalars
        guard let first = scalars.firstIndex(where: { !isWhitespace($0) }) else { return "" }
        let last = scalars.lastIndex(where: { !isWhitespace($0) })!
        return String(scalars[first...last])
    }

    /// `s.replace(/\s+/g, " ")`.
    public static func collapseWhitespace(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        var inRun = false
        for u in s.unicodeScalars {
            if isWhitespace(u) {
                if !inRun { out.append(" ") }
                inRun = true
            } else {
                out.append(u)
                inRun = false
            }
        }
        return String(out)
    }

    /// `JSON.stringify(s)`.
    public static func stringify(_ s: String) -> String { JSONText.quote(s) }
}
