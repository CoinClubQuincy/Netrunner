import Foundation

// Account-bound mail send with a local account key (M3.03). The owner pastes a
// provider app password once; it lives in the device Keychain behind Face ID.
// No OAuth sign-in screen. SMTP AUTH proves the key belongs to the principal, and
// Gmail stamps the authenticated account as the sender, so the wrong account
// cannot be used silently.

protocol SMTPLineTransport: AnyObject, Sendable {
    func open() async throws
    func write(_ text: String) async throws
    /// One complete (possibly multi-line) reply: final code and joined text.
    func readReply() async throws -> (code: Int, text: String)
    func close()
}

enum SMTPAdapterError: Error, Equatable, CustomStringConvertible {
    case unauthorized
    case rejected(stage: String, code: Int, text: String)
    case connection(String)

    var description: String {
        switch self {
        case .unauthorized: return "The mail server refused the account key for this address. Nothing was sent."
        case .rejected(let stage, let code, let text): return "Mail server refused \(stage) (\(code) \(text)). Nothing was sent."
        case .connection(let m): return "Mail connection failed: " + m
        }
    }
}

struct SMTPAdapter: Sendable {
    var makeTransport: @Sendable () -> SMTPLineTransport
    var heloName = "netrunner.local"

    static func authPlain(user: String, password: String) -> String {
        Data(("\u{0}" + user + "\u{0}" + password).utf8).base64EncodedString()
    }

    /// RFC 5321 transparency: a line starting with "." gets an extra ".". Bare LF becomes CRLF.
    static func dotStuffed(_ message: String) -> String {
        message.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.hasPrefix(".") ? "." + $0 : String($0) }
            .joined(separator: "\r\n")
    }

    private func expect(_ t: SMTPLineTransport, _ stage: String, _ codes: Set<Int>) async throws -> String {
        let reply = try await t.readReply()
        guard codes.contains(reply.code) else {
            if stage == "AUTH" && (reply.code == 535 || reply.code == 534 || reply.code == 530) { throw SMTPAdapterError.unauthorized }
            throw SMTPAdapterError.rejected(stage: stage, code: reply.code, text: reply.text)
        }
        return reply.text
    }

    private func login(_ t: SMTPLineTransport, user: String, password: String) async throws {
        try await t.open()
        _ = try await expect(t, "greeting", [220])
        try await t.write("EHLO \(heloName)\r\n")
        _ = try await expect(t, "EHLO", [250])
        try await t.write("AUTH PLAIN \(Self.authPlain(user: user, password: password))\r\n")
        _ = try await expect(t, "AUTH", [235])
    }

    /// Verifies that the key authenticates as exactly this address. Sends nothing.
    func verify(principal: String, password: String) async throws {
        let t = makeTransport()
        defer { t.close() }
        try await login(t, user: principal, password: password)
        try? await t.write("QUIT\r\n")
    }

    /// Sends the governed message once. Failures before the message body is committed
    /// are known (nothing sent); a break after the final "." is an unknown outcome.
    func send(_ action: AuthorityProposedAction, password: String) async throws -> String {
        let message = try GmailGovernedMessage.decode(action.payload)
        try GmailAdapter.validate(message)
        let t = makeTransport()
        defer { t.close() }
        do {
            try await login(t, user: action.principal, password: password)
            try await t.write("MAIL FROM:<\(action.principal)>\r\n")
            _ = try await expect(t, "sender", [250])
            try await t.write("RCPT TO:<\(message.to)>\r\n")
            _ = try await expect(t, "recipient", [250, 251])
            try await t.write("DATA\r\n")
            _ = try await expect(t, "DATA", [354])
        } catch let e as SMTPAdapterError {
            throw AuthorityKnownFailure(reason: e.description)
        } catch {
            throw AuthorityKnownFailure(reason: "Mail connection failed before sending: \(error). Nothing was sent.")
        }
        let raw = GmailAdapter.rfc2822(from: action.principal, message, messageID: action.id)
        // From here the server may accept the message even if the reply is lost.
        try await t.write(Self.dotStuffed(raw) + "\r\n.\r\n")
        let reply = try await t.readReply()
        guard reply.code == 250 else {
            // An explicit 4xx/5xx reply to the final "." means the server did not take the message.
            throw AuthorityKnownFailure(reason: "Mail server rejected the message (\(reply.code) \(reply.text)). Nothing was sent.")
        }
        try? await t.write("QUIT\r\n")
        return "smtp:" + reply.text.prefix(120)
    }
}
