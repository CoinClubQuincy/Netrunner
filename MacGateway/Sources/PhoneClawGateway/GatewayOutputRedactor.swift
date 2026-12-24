import Foundation

// Secret scan for everything a tool returns. Founder decision D3 (2026-12-24): output goes only to
// Stella on the phone, and it is scanned and redacted before it leaves the Gateway. A match is
// replaced by a marker that names the kind of secret, never part of its value.

enum GatewayOutputRedactor {
    private struct Rule {
        let kind: String
        let regex: NSRegularExpression
        /// Capture group to keep in front of the marker (0 = replace the whole match).
        let keepGroup: Int
    }

    private static func rule(_ kind: String, _ pattern: String, keep: Int = 0,
                             options: NSRegularExpression.Options = []) -> Rule {
        // The patterns are constants; a pattern that does not compile is a programming error.
        Rule(kind: kind, regex: try! NSRegularExpression(pattern: pattern, options: options), keepGroup: keep)
    }

    private static let rules: [Rule] = [
        rule("private key", "-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\\s\\S]*?(?:-----END [A-Z0-9 ]*PRIVATE KEY-----|\\z)"),
        rule("AWS access key", "\\b(?:AKIA|ASIA)[0-9A-Z]{16}\\b"),
        rule("GitHub token", "\\b(?:gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{40,})\\b"),
        rule("API key", "\\bsk-[A-Za-z0-9_\\-]{20,}"),
        rule("Slack token", "\\bxox[abeprs]-[A-Za-z0-9\\-]{10,}"),
        rule("Google API key", "\\bAIza[0-9A-Za-z_\\-]{35}\\b"),
        rule("Tailscale key", "\\btskey-[A-Za-z0-9\\-]{10,}"),
        rule("signed token", "\\beyJ[A-Za-z0-9_\\-]{8,}\\.[A-Za-z0-9_\\-]{8,}\\.[A-Za-z0-9_\\-]{8,}"),
        rule("bearer token", "(\\bbearer\\s+)[A-Za-z0-9._~+/\\-]{16,}=*", keep: 1, options: [.caseInsensitive]),
        rule("address credentials", "(://)[^/\\s:@]+:[^/\\s@]+(?=@)", keep: 1),
        rule("secret value",
             "(\\b[A-Za-z0-9_\\-]*(?:password|passwd|secret|api[_\\-]?key|access[_\\-]?key|token|private[_\\-]?key)[A-Za-z0-9_\\-]*\\b[\"']?\\s*[=:]\\s*[\"']?)[^\\s\"',;]{8,}",
             keep: 1, options: [.caseInsensitive]),
    ]

    /// The text with every match replaced, and how many replacements were made.
    static func redact(_ text: String) -> (text: String, count: Int) {
        var current = text
        var total = 0
        for rule in rules {
            let ns = current as NSString
            let matches = rule.regex.matches(in: current, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            var out = ""
            var cursor = 0
            for m in matches {
                out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
                if rule.keepGroup > 0, m.numberOfRanges > rule.keepGroup, m.range(at: rule.keepGroup).location != NSNotFound {
                    out += ns.substring(with: m.range(at: rule.keepGroup))
                }
                out += "[redacted: \(rule.kind)]"
                cursor = m.range.location + m.range.length
            }
            out += ns.substring(from: cursor)
            current = out
            total += matches.count
        }
        return (current, total)
    }
}
