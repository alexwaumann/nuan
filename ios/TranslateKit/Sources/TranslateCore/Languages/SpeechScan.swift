import Foundation

/// Hand-written equivalents of the JavaScript regular expressions used for speech text, operating
/// on UTF-16 code units exactly as V8 does (ASCII-only `\b`, `\d` and case folding without the `u` flag).
enum SpeechScan {
    typealias Units = [UInt16]

    static let laughTag: Units = Array(" <laugh> ".utf16)

    // MARK: character classes

    /// JavaScript `\w` without the `u` flag.
    static func isWord(_ c: UInt16) -> Bool {
        (0x30...0x39).contains(c) || (0x41...0x5A).contains(c) || (0x61...0x7A).contains(c) || c == 0x5F
    }

    static func isASCIILetter(_ c: UInt16) -> Bool {
        (0x41...0x5A).contains(c) || (0x61...0x7A).contains(c)
    }

    /// ASCII lowercase; other units unchanged (non-`u` `/i` never folds non-ASCII onto ASCII).
    static func lower(_ c: UInt16) -> UInt16 {
        (0x41...0x5A).contains(c) ? c + 0x20 : c
    }

    static func at(_ u: Units, _ i: Int) -> UInt16? { i >= 0 && i < u.count ? u[i] : nil }

    /// `\b` at position i.
    static func isBoundary(_ u: Units, _ i: Int) -> Bool {
        let before = at(u, i - 1).map(isWord) ?? false
        let after = at(u, i).map(isWord) ?? false
        return before != after
    }

    static func matches(_ u: Units, _ i: Int, lowercaseASCII word: String) -> Bool {
        var j = i
        for c in word.utf16 {
            guard let x = at(u, j), lower(x) == c else { return false }
            j += 1
        }
        return true
    }

    // MARK: English

    /// `/\b(?:ha){2,}h?\b|\blo+l\b|\blmao\b/gi` replaced by " <laugh> ".
    static func replaceEnglishLaughs(_ u: Units) -> Units {
        var out: Units = []
        out.reserveCapacity(u.count)
        var i = 0
        while i < u.count {
            if let end = englishLaughEnd(u, i) {
                out += laughTag
                i = end
            } else {
                out.append(u[i])
                i += 1
            }
        }
        return out
    }

    private static func englishLaughEnd(_ u: Units, _ i: Int) -> Int? {
        guard isBoundary(u, i) else { return nil }
        // \b(?:ha){2,}h?\b — backtracking can never help: dropping the "h?" or a repetition leaves
        // a word character on both sides of the end, so only the greedy match can end on a boundary.
        do {
            var j = i
            var reps = 0
            while matches(u, j, lowercaseASCII: "ha") {
                j += 2
                reps += 1
            }
            if reps >= 2 {
                if let c = at(u, j), lower(c) == 0x68 { j += 1 }  // h?
                if isBoundary(u, j) { return j }
            }
        }
        // \blo+l\b
        if let c = at(u, i), lower(c) == 0x6C {
            var j = i + 1
            var os = 0
            while let x = at(u, j), lower(x) == 0x6F {
                j += 1
                os += 1
            }
            if os >= 1, let x = at(u, j), lower(x) == 0x6C, isBoundary(u, j + 1) { return j + 1 }
        }
        // \blmao\b
        if matches(u, i, lowercaseASCII: "lmao"), isBoundary(u, i + 4) { return i + 4 }
        return nil
    }

    /// `/([a-z])\1{2,}/gi` replaced by "$1": a run of 3+ of the same ASCII letter (any case) becomes its first letter.
    static func collapseRepeatedASCIILetters(_ u: Units) -> Units {
        var out: Units = []
        out.reserveCapacity(u.count)
        var i = 0
        while i < u.count {
            let c = u[i]
            if isASCIILetter(c) {
                var j = i + 1
                while j < u.count, lower(u[j]) == lower(c) { j += 1 }
                if j - i >= 3 {
                    out.append(c)
                    i = j
                    continue
                }
            }
            out.append(c)
            i += 1
        }
        return out
    }

    // MARK: Thai

    static func isDigitDotComma(_ c: UInt16?) -> Bool {
        guard let c else { return false }
        return (0x30...0x39).contains(c) || c == 0x2E || c == 0x2C
    }

    /// `/(?<![\d.,])5{3,}\+*(?![\d.,])/g` replaced by " <laugh> ".
    static func replaceThaiFives(_ u: Units) -> Units {
        var out: Units = []
        out.reserveCapacity(u.count)
        var i = 0
        while i < u.count {
            if u[i] == 0x35, !isDigitDotComma(at(u, i - 1)) {
                var j = i
                while at(u, j) == 0x35 { j += 1 }
                let fives = j - i
                var k = j
                while at(u, k) == 0x2B { k += 1 }
                let pluses = k - j
                if fives >= 3 {
                    var end: Int?
                    if !isDigitDotComma(at(u, k)) {
                        end = k
                    } else if pluses > 0 {
                        end = k - 1  // backtrack one "+": the lookahead then sees "+"
                    }
                    if let end {
                        out += laughTag
                        i = end
                        continue
                    }
                }
            }
            out.append(u[i])
            i += 1
        }
        return out
    }

    /// `/(?:อิ){2,}/g` replaced by " <laugh> ".
    static func replaceThaiHihi(_ u: Units) -> Units {
        var out: Units = []
        out.reserveCapacity(u.count)
        var i = 0
        while i < u.count {
            var j = i
            while at(u, j) == 0x0E2D, at(u, j + 1) == 0x0E34 { j += 2 }
            if j - i >= 4 {
                out += laughTag
                i = j
            } else {
                out.append(u[i])
                i += 1
            }
        }
        return out
    }

    /// `/([ก-๎])\1{2,}/gu` replaced by "$1".
    static func collapseRepeatedThai(_ u: Units) -> Units {
        var out: Units = []
        out.reserveCapacity(u.count)
        var i = 0
        while i < u.count {
            let c = u[i]
            if (0x0E01...0x0E4E).contains(c) {
                var j = i + 1
                while j < u.count, u[j] == c { j += 1 }
                if j - i >= 3 {
                    out.append(c)
                    i = j
                    continue
                }
            }
            out.append(c)
            i += 1
        }
        return out
    }

    // MARK: prepareSpeechText

    /// `/<[^>]*>/g`: allowed tags (compared lowercased) become lowercase, everything else a space.
    static func replaceTags(_ s: String, allowed: [String]) -> String {
        let u = Array(s.utf16)
        var out: Units = []
        out.reserveCapacity(u.count)
        var i = 0
        while i < u.count {
            if u[i] == 0x3C, let close = u[(i + 1)...].firstIndex(of: 0x3E) {
                let tag = String(decoding: u[i...close], as: UTF16.self).lowercased()
                out += allowed.contains(tag) ? Array(tag.utf16) : [0x20]
                i = close + 1
            } else {
                out.append(u[i])
                i += 1
            }
        }
        return String(decoding: out, as: UTF16.self)
    }

    private static let emojiPattern = try! NSRegularExpression(pattern: "[\\p{Extended_Pictographic}\\x{FE0F}\\x{200D}]")

    /// `/[\p{Extended_Pictographic}\u{FE0F}\u{200D}]/gu` removed (per code point, via ICU).
    static func removeEmoji(_ s: String) -> String {
        let ns = s as NSString
        return emojiPattern.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: ns.length), withTemplate: "")
    }

    /// `/[ \t]{2,}/g` replaced by " ".
    static func collapseSpacesAndTabs(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        var run = 0
        var pending = String.UnicodeScalarView()
        func flush() {
            if run >= 2 { out.append(" ") } else { out.append(contentsOf: pending) }
            run = 0
            pending = String.UnicodeScalarView()
        }
        for c in s.unicodeScalars {
            if c == " " || c == "\t" {
                run += 1
                pending.append(c)
            } else {
                if run > 0 { flush() }
                out.append(c)
            }
        }
        if run > 0 { flush() }
        return String(out)
    }
}
