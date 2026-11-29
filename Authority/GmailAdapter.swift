import Foundation

// Account-bound governed email adapter (roadmap §4 reference regression, M3.03).
// Verifies the token's real principal before every send, sets From to that
// principal only, and returns the provider message ID as the receipt.
// The native Mail composer is a manual handoff and is never treated as governed.

protocol AuthorityHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

struct AuthorityURLSessionTransport: AuthorityHTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

struct GmailGovernedMessage: Codable, Equatable, Sendable {
    var to: String
    var subject: String
    var body: String

    var payload: Data { (try? JSONEncoder.sorted.encode(self)) ?? Data() }
    static func decode(_ data: Data) throws -> GmailGovernedMessage { try JSONDecoder().decode(Self.self, from: data) }
}

extension JSONEncoder {
    static var sorted: JSONEncoder { let e = JSONEncoder(); e.outputFormatting = .sortedKeys; return e }
}

enum GmailAdapterError: Error, Equatable, CustomStringConvertible {
    case invalidMessage(String)
    case principalMismatch(expected: String, actual: String)
    case unauthorized
    case provider(Int)

    var description: String {
        switch self {
        case .invalidMessage(let m): return "Invalid message: " + m
        case .principalMismatch(let e, let a): return "Signed-in Gmail account is \(a), not \(e). Nothing was sent."
        case .unauthorized: return "Gmail credential missing or expired. Re-import the token for this identity."
        case .provider(let code): return "Gmail returned HTTP \(code)."
        }
    }
}

struct GmailAdapter: Sendable {
    var transport: AuthorityHTTPTransport
    var base = URL(string: "https://gmail.googleapis.com/gmail/v1/users/me")!

    static func validate(_ m: GmailGovernedMessage) throws {
        // Check scalars, not Characters: "\r\n" is one Character and would slip past contains("\n").
        func hasControl(_ s: String) -> Bool { s.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || $0 == "\u{2028}" || $0 == "\u{2029}" } }
        let to = m.to
        guard to.count <= 254, to.split(separator: "@").count == 2, !hasControl(to),
              !to.unicodeScalars.contains(where: { $0 == "," || $0 == ";" || $0 == "<" || $0 == ">" || CharacterSet.whitespaces.contains($0) })
        else { throw GmailAdapterError.invalidMessage("recipient must be one exact address") }
        guard !hasControl(m.subject), m.subject.count <= 200 else {
            throw GmailAdapterError.invalidMessage("subject must be one line")
        }
        guard !m.body.isEmpty, m.body.count <= 20_000 else { throw GmailAdapterError.invalidMessage("body length") }
    }

    static func rfc2822(from: String, _ m: GmailGovernedMessage, messageID: String) -> String {
        let subject = m.subject.unicodeScalars.allSatisfy(\.isASCII) ? m.subject :
            "=?UTF-8?B?" + Data(m.subject.utf8).base64EncodedString() + "?="
        return ["From: " + from, "To: " + m.to, "Subject: " + subject, "Message-ID: <" + messageID + "@netrunner.local>",
                "MIME-Version: 1.0", "Content-Type: text/plain; charset=UTF-8", "Content-Transfer-Encoding: 8bit", "", m.body]
            .joined(separator: "\r\n")
    }

    static func base64URL(_ s: String) -> String {
        Data(s.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// The account the token actually belongs to, from the provider.
    func verifiedPrincipal(token: String) async throws -> String {
        var req = URLRequest(url: base.appendingPathComponent("profile"))
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let (data, code) = try await transport.send(req)
        if code == 401 || code == 403 { throw GmailAdapterError.unauthorized }
        guard code == 200, let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let email = obj["emailAddress"] as? String else { throw GmailAdapterError.provider(code) }
        return email
    }

    /// Sends exactly the approved action. Throws AuthorityKnownFailure only when the
    /// provider definitively rejected the request (no message created).
    func send(_ action: AuthorityProposedAction, token: String) async throws -> String {
        let message = try GmailGovernedMessage.decode(action.payload)
        try Self.validate(message)
        guard message.to.lowercased() == action.target.lowercased() else {
            throw AuthorityKnownFailure(reason: "payload recipient differs from approved target")
        }
        let actual: String
        do { actual = try await verifiedPrincipal(token: token) }
        catch { throw AuthorityKnownFailure(reason: String(describing: error)) }
        guard actual.lowercased() == action.principal.lowercased() else {
            throw AuthorityKnownFailure(reason: GmailAdapterError.principalMismatch(expected: action.principal, actual: actual).description)
        }
        var req = URLRequest(url: base.appendingPathComponent("messages/send"))
        req.httpMethod = "POST"
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let raw = Self.base64URL(Self.rfc2822(from: action.principal, message, messageID: action.id))
        req.httpBody = try JSONSerialization.data(withJSONObject: ["raw": raw])
        let (data, code) = try await transport.send(req)
        if (400..<500).contains(code) { throw AuthorityKnownFailure(reason: GmailAdapterError.provider(code).description) }
        guard code == 200, let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = obj["id"] as? String else {
            // 5xx or unreadable: the message may exist. Gateway records unknown; reconcile via sent mail.
            throw GmailAdapterError.provider(code)
        }
        return "gmail:" + id
    }

    /// Reconcile an unknown outcome: search Sent for our deterministic Message-ID.
    func findSent(actionID: String, token: String) async throws -> String? {
        var comps = URLComponents(url: base.appendingPathComponent("messages"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "q", value: "in:sent rfc822msgid:" + actionID + "@netrunner.local")]
        var req = URLRequest(url: comps.url!)
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let (data, code) = try await transport.send(req)
        guard code == 200, let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw GmailAdapterError.provider(code) }
        return ((obj["messages"] as? [[String: Any]])?.first?["id"] as? String).map { "gmail:" + $0 }
    }
}
