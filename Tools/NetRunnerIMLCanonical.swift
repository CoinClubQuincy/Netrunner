import Foundation

// RFC 8785 (JSON Canonicalization Scheme) for IML integrity digests.
//
// The CIML digest is `sha256:` + lowercase-hex SHA-256 of the document's RFC 8785 canonical form,
// leaving out the top-level `integrity` key (spec/model.md "Integrity"). To verify a digest we must
// reproduce the exact canonical bytes: object keys sorted by UTF-16 code unit, no insignificant
// whitespace, JCS string escaping, and ECMAScript Number::toString number formatting. Verified
// against the spec's own conformance/vectors/canonical.json cases.
enum NetRunnerIMLCanonical {

    /// Canonical JCS text for a parsed JSON value (as produced by JSONSerialization).
    static func canonical(_ value: Any) -> String {
        if let dict = value as? [String: Any] {
            let keys = dict.keys.sorted(by: utf16Less)
            return "{" + keys.map { escape($0) + ":" + canonical(dict[$0]!) }.joined(separator: ",") + "}"
        }
        if let arr = value as? [Any] {
            return "[" + arr.map(canonical).joined(separator: ",") + "]"
        }
        if let s = value as? String { return escape(s) }
        if value is NSNull { return "null" }
        if let n = value as? NSNumber {
            // CFBoolean is an NSNumber; distinguish it first.
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            if CFNumberIsFloatType(n) { return esNumber(n.doubleValue) }
            return String(n.int64Value)
        }
        return "null"
    }

    /// Canonical bytes of a document for digesting: the top-level `integrity` key is removed.
    static func canonicalForDigest(_ document: [String: Any]) -> String {
        var copy = document
        copy.removeValue(forKey: "integrity")
        return canonical(copy)
    }

    /// Lexicographic comparison by UTF-16 code units (RFC 8785 §3.2.3), not Unicode scalar order,
    /// so a surrogate-pair character sorts by its leading surrogate.
    private static func utf16Less(_ a: String, _ b: String) -> Bool {
        var i = a.utf16.makeIterator(), j = b.utf16.makeIterator()
        while true {
            let x = i.next(), y = j.next()
            switch (x, y) {
            case (nil, nil): return false
            case (nil, _): return true
            case (_, nil): return false
            case let (xv?, yv?): if xv != yv { return xv < yv }
            }
        }
    }

    /// JCS string escaping: ", \\ and the short escapes, control chars as lowercase \\u00xx, and
    /// every other character (including non-ASCII) verbatim as UTF-8.
    private static func escape(_ s: String) -> String {
        var out = "\""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\u{08}": out += "\\b"
            case "\u{09}": out += "\\t"
            case "\u{0A}": out += "\\n"
            case "\u{0C}": out += "\\f"
            case "\u{0D}": out += "\\r"
            default:
                if scalar.value < 0x20 { out += String(format: "\\u%04x", scalar.value) }
                else { out.unicodeScalars.append(scalar) }
            }
        }
        return out + "\""
    }

    /// ECMAScript Number::toString applied to a finite Double, reusing the platform's shortest
    /// round-tripping digits and re-laying them out per the ES/JCS rules.
    static func esNumber(_ x: Double) -> String {
        if x == 0 { return "0" }                 // also normalises -0
        if x.isNaN || x.isInfinite { return "null" }  // not valid JSON; defensive
        let neg = x < 0
        // Shortest round-tripping decimal from the platform, then parse out digits + exponent.
        let raw = String(abs(x))
        var mantissa = raw
        var exp10 = 0
        if let eIdx = raw.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            mantissa = String(raw[raw.startIndex..<eIdx])
            exp10 = Int(raw[raw.index(after: eIdx)...]) ?? 0
        }
        var intPart = mantissa
        var fracPart = ""
        if let dot = mantissa.firstIndex(of: ".") {
            intPart = String(mantissa[mantissa.startIndex..<dot])
            fracPart = String(mantissa[mantissa.index(after: dot)...])
        }
        var digits = Array(intPart + fracPart)           // value = int(digits) * 10^pointExp
        var pointExp = exp10 - fracPart.count
        // Strip leading zeros (value unchanged).
        while digits.count > 1, digits.first == "0" { digits.removeFirst() }
        // Strip trailing zeros (value unchanged; raise the exponent).
        while digits.count > 1, digits.last == "0" { digits.removeLast(); pointExp += 1 }
        if digits == ["0"] { return "0" }
        let k = digits.count
        let n = pointExp + k                              // value = s * 10^(n-k)
        let d = String(digits)
        var body: String
        if k <= n && n <= 21 {
            body = d + String(repeating: "0", count: n - k)
        } else if 0 < n && n <= 21 {
            let idx = d.index(d.startIndex, offsetBy: n)
            body = String(d[d.startIndex..<idx]) + "." + String(d[idx...])
        } else if -6 < n && n <= 0 {
            body = "0." + String(repeating: "0", count: -n) + d
        } else if k == 1 {
            body = d + "e" + expSuffix(n - 1)
        } else {
            let first = String(d.first!)
            body = first + "." + String(d.dropFirst()) + "e" + expSuffix(n - 1)
        }
        return neg ? "-" + body : body
    }

    private static func expSuffix(_ e: Int) -> String { e >= 0 ? "+\(e)" : "-\(-e)" }
}
