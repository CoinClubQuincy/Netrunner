import Foundation

// MARK: - Pair by address: typed gateway endpoint (fallback to Bonjour discovery)
//
// Turns what the owner types ("100.64.182.25", "mac.tail1234.ts.net", "192.168.1.20:18080",
// "[fe80::1]:18080", "https://gw.example.com") into the gateway root http(s)://host:port.
// The address only says WHERE to connect; identity is proven by the sealed comparison-code
// handshake that follows (GatewayPairingCoordinator), never by the address itself.
//
// Fail-closed transport rule: the session token later travels as a Bearer header, so plain
// http is accepted only toward hosts that are loopback, private LAN, link-local, Tailscale
// (100.64.0.0/10, fd7a:115c:a1e0::/48, *.ts.net) or local names (.local, .lan, .home.arpa,
// .internal, single-label). Any other host must be typed with https://.

struct GatewayAddress: Equatable, Sendable {
    enum Scope: String, Sendable { case loopback, lan, tailnet, other }

    static let defaultPort = 18080

    let scheme: String
    let host: String          // bare host; IPv6 without brackets
    let port: Int
    let scope: Scope

    var root: URL {
        let h = host.contains(":") ? "[\(host)]" : host
        return URL(string: "\(scheme)://\(h):\(port)")!
    }

    /// Short human label for a Mac paired by address ("studio" from "studio.tail1234.ts.net").
    var displayName: String {
        if Self.ipv4(host) != nil || host.contains(":") { return host }
        return String(host.split(separator: ".").first ?? Substring(host))
    }

    enum ParseError: Error, Equatable, LocalizedError {
        case empty, malformed, badPort, unsupportedScheme, insecurePublicHost

        var errorDescription: String? {
            switch self {
            case .empty: return "Enter the Mac's address."
            case .malformed: return "That isn't a valid IP address or host name."
            case .badPort: return "The port must be between 1 and 65535."
            case .unsupportedScheme: return "Only http and https addresses are supported."
            case .insecurePublicHost:
                return "That address is outside your LAN and tailnet. Use https:// for it, or use the Mac's Tailscale address."
            }
        }
    }

    static func parse(_ raw: String) throws -> GatewayAddress {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ParseError.empty }
        guard text.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7f }) else { throw ParseError.malformed }

        var scheme = "http"
        var explicitScheme = false
        if let r = text.range(of: "://") {
            scheme = text[..<r.lowerBound].lowercased()
            guard scheme == "http" || scheme == "https" else { throw ParseError.unsupportedScheme }
            text = String(text[r.upperBound...])
            explicitScheme = true
        }
        if text.hasSuffix("/") { text.removeLast() }
        // No user info, paths, queries or fragments: an address is host[:port] only.
        guard !text.isEmpty, !text.contains("@"), !text.contains("/"), !text.contains("?"), !text.contains("#") else {
            throw ParseError.malformed
        }

        var host: String
        var portText: String?
        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]") else { throw ParseError.malformed }
            host = String(text[text.index(after: text.startIndex)..<close])
            let rest = text[text.index(after: close)...]
            if !rest.isEmpty {
                guard rest.hasPrefix(":") else { throw ParseError.malformed }
                portText = String(rest.dropFirst())
            }
            guard ipv6(host) != nil else { throw ParseError.malformed }
        } else if text.filter({ $0 == ":" }).count > 1 {
            host = text                       // bare IPv6, no port
            guard ipv6(host) != nil else { throw ParseError.malformed }
        } else if let colon = text.firstIndex(of: ":") {
            host = String(text[..<colon])
            portText = String(text[text.index(after: colon)...])
        } else {
            host = text
        }
        host = host.lowercased()
        if host.hasSuffix(".") { host.removeLast() }   // FQDN trailing dot

        let port: Int
        if let portText {
            guard !portText.isEmpty, portText.count <= 5, portText.allSatisfy(\.isNumber),
                  let p = Int(portText), (1...65535).contains(p) else { throw ParseError.badPort }
            port = p
        } else {
            port = scheme == "https" && explicitScheme ? 443 : defaultPort
        }

        guard ipv4(host) != nil || ipv6(host) != nil || isHostname(host) else { throw ParseError.malformed }
        let scope = classify(host)
        if scheme == "http", scope == .other { throw ParseError.insecurePublicHost }
        return GatewayAddress(scheme: scheme, host: host, port: port, scope: scope)
    }

    // MARK: Transport form
    //
    // App Transport Security (left at its defaults; never relaxed) refuses plain http to qualified
    // names such as *.ts.net, but not to IP literals, unqualified names or .local. So an http
    // address typed as a qualified name is resolved here and used by IP, and only when EVERY
    // resolved address is loopback, LAN or tailnet: a name that also maps to a public address is
    // refused (fail closed), which is stricter than trusting the name's suffix.

    enum ResolveError: Error, Equatable, LocalizedError {
        case unresolvable(String), resolvesOutsidePrivate(String)
        var errorDescription: String? {
            switch self {
            case .unresolvable(let h): return "\(h) could not be found. Check the name, or that Tailscale is connected."
            case .resolvesOutsidePrivate(let h): return "\(h) resolves outside your LAN and tailnet. Use https:// for it."
            }
        }
    }

    /// True when ATS would refuse plain http to this host as typed.
    var needsResolution: Bool {
        guard scheme == "http", Self.ipv4(host) == nil, Self.ipv6(host) == nil else { return false }
        return host.contains(".") && !host.hasSuffix(".local")
    }

    /// Picks the address to connect to from resolved literals (pure; unit-tested).
    func choosing(resolved: [String]) throws -> GatewayAddress {
        guard !resolved.isEmpty else { throw ResolveError.unresolvable(host) }
        guard resolved.allSatisfy({ Self.classify($0) != .other }) else { throw ResolveError.resolvesOutsidePrivate(host) }
        let pick = resolved.first(where: { Self.ipv4($0) != nil }) ?? resolved[0]
        return GatewayAddress(scheme: scheme, host: pick, port: port, scope: Self.classify(pick))
    }

    /// The address to connect to: unchanged, or (for http to a qualified name) its vetted IP.
    func forTransport() async throws -> GatewayAddress {
        guard needsResolution else { return self }
        let name = host
        let literals = await Task.detached { Self.resolve(name) }.value
        return try choosing(resolved: literals)
    }

    static func resolve(_ name: String) -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name, nil, &hints, &res) == 0, let first = res else { return [] }
        defer { freeaddrinfo(first) }
        var out: [String] = []
        var cur: UnsafeMutablePointer<addrinfo>? = first
        while let ai = cur {
            var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(ai.pointee.ai_addr, ai.pointee.ai_addrlen, &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 {
                let s = String(cString: buf)
                if !s.contains("%"), !out.contains(s) { out.append(s) }   // drop scoped link-local
            }
            cur = ai.pointee.ai_next
        }
        return out
    }

    // MARK: Classification

    static func classify(_ host: String) -> Scope {
        if let o = ipv4(host) {
            switch (o[0], o[1]) {
            case (127, _): return .loopback
            case (10, _), (192, 168), (169, 254): return .lan
            case (172, let b) where (16...31).contains(b): return .lan
            case (100, let b) where (64...127).contains(b): return .tailnet
            default: return .other
            }
        }
        if let w = ipv6(host) {
            if w == [0, 0, 0, 0, 0, 0, 0, 1] { return .loopback }
            if w[0] == 0xfd7a, w[1] == 0x115c, w[2] == 0xa1e0 { return .tailnet }
            if w[0] & 0xffc0 == 0xfe80 || w[0] & 0xfe00 == 0xfc00 { return .lan }
            return .other
        }
        if host == "localhost" { return .loopback }
        if host.hasSuffix(".ts.net") { return .tailnet }
        for suffix in [".local", ".lan", ".home.arpa", ".internal"] where host.hasSuffix(suffix) { return .lan }
        if !host.contains(".") { return .lan }       // single-label LAN name
        return .other
    }

    // MARK: Literal parsing

    static func ipv4(_ s: String) -> [Int]? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var out: [Int] = []
        for p in parts {
            guard !p.isEmpty, p.count <= 3, p.allSatisfy(\.isNumber), let v = Int(p), v <= 255 else { return nil }
            if p.count > 1, p.first == "0" { return nil }   // no octal-looking octets
            out.append(v)
        }
        return out
    }

    /// Eight 16-bit words, or nil. Zone ids (%en0) and embedded IPv4 are not accepted.
    static func ipv6(_ s: String) -> [Int]? {
        guard s.contains(":"), !s.contains("%"), !s.contains(":::") else { return nil }
        let halves = s.components(separatedBy: "::")
        guard halves.count <= 2 else { return nil }
        func words(_ part: String) -> [Int]? {
            if part.isEmpty { return [] }
            var out: [Int] = []
            for g in part.split(separator: ":", omittingEmptySubsequences: false) {
                guard (1...4).contains(g.count), let v = Int(g, radix: 16) else { return nil }
                out.append(v)
            }
            return out
        }
        guard let head = words(halves[0]) else { return nil }
        if halves.count == 1 { return head.count == 8 ? head : nil }
        guard let tail = words(halves[1]), head.count + tail.count < 8 else { return nil }
        return head + Array(repeating: 0, count: 8 - head.count - tail.count) + tail
    }

    static func isHostname(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 253 else { return false }
        let labels = s.split(separator: ".", omittingEmptySubsequences: false)
        // An all-numeric dotted name is a malformed IPv4 literal, not a host name.
        if labels.allSatisfy({ $0.allSatisfy(\.isNumber) }) { return false }
        return labels.allSatisfy { l in
            (1...63).contains(l.count) && l.first != "-" && l.last != "-"
                && l.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }
}
