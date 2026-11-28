import Foundation
import AuthenticationServices
import CryptoKit
import Security
import SwiftUI
import UIKit

private struct StellaOAuthRecord: Codable {
    let config: StellaOAuthConfig
    let token: StellaOAuthToken?
}

private final class StellaOAuthNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

// The only OAuth client is a native public client. No client secret, password
// capture, automatic authorization-server discovery or model-generated URLs.
@MainActor
final class StellaOAuthSession: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = StellaOAuthSession()
    @Published private(set) var busy = false
    private var operation: UUID?
    private var browser: ASWebAuthenticationSession?
    private var pending: CheckedContinuation<URL, Error>?
    private var anchor: ASPresentationAnchor?
    private var exchangeSession: URLSession?

    private static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "NetRunner.MCP.OAuth",
         kSecAttrAccount as String: id.uuidString]
    }

    private static func load(_ id: UUID) throws -> StellaOAuthRecord? {
        var query = Self.query(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data, data.count <= 64 * 1024,
              let record = try? JSONDecoder().decode(StellaOAuthRecord.self, from: data),
              record.config.profileID == id else { throw StellaOAuthError.credential }
        return record
    }

    private static func store(_ record: StellaOAuthRecord) throws {
        let data = try JSONEncoder().encode(record)
        guard data.count <= 64 * 1024 else { throw StellaOAuthError.credential }
        let query = Self.query(record.config.profileID)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw StellaOAuthError.credential }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw StellaOAuthError.credential }
    }

    static func remove(_ id: UUID) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StellaOAuthError.credential }
    }

    static func configuration(_ profile: StellaMCPProfile) throws -> StellaOAuthConfig? {
        guard let record = try load(profile.id) else { return nil }
        guard record.config.resource == profile.endpoint, !profile.authenticated else { throw StellaOAuthError.credential }
        return record.config
    }

    static func accessToken(_ profile: StellaMCPProfile) throws -> String? {
        guard let record = try load(profile.id) else { return nil }
        guard record.config.resource == profile.endpoint, !profile.authenticated,
              let token = record.token, token.expires.timeIntervalSinceNow > 30 else {
            throw StellaOAuthError.expired
        }
        return token.access
    }

    static func status(_ profile: StellaMCPProfile) throws -> String {
        guard let record = try load(profile.id) else { return "No OAuth configuration." }
        guard record.config.resource == profile.endpoint, !profile.authenticated else { throw StellaOAuthError.credential }
        guard let token = record.token else { return "Authorization required." }
        return (token.expires.timeIntervalSinceNow > 30 ? "Access token available." : "Access token expired.") +
            (token.refresh != nil ? " Explicit refresh available." : " Reauthorization required when expired.")
    }

    private func randomURLSafe() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = bytes.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
        }
        guard status == errSecSuccess else { throw StellaOAuthError.credential }
        return Self.base64URL(Data(bytes))
    }
    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private func check(_ profile: StellaMCPProfile, ticket: UUID, id: UUID) throws {
        try Task.checkCancellation()
        try StellaAppLock.validateTicket(ticket)
        guard operation == id, !NetRunnerNetworkPolicy.isolated,
              UserDefaults.standard.bool(forKey: StellaMCP.enabledKey),
              StellaMCP.profile() == profile, !profile.authenticated else { throw StellaOAuthError.denied }
    }

    private func begin(_ profile: StellaMCPProfile) throws -> (UUID, UUID) {
        let ticket = try StellaAppLock.sessionTicket()
        guard !busy else { throw StellaOAuthError.busy }
        guard !NetRunnerNetworkPolicy.isolated, UserDefaults.standard.bool(forKey: StellaMCP.enabledKey),
              StellaMCP.profile() == profile, !profile.authenticated else { throw StellaOAuthError.denied }
        let id = UUID()
        operation = id
        busy = true
        return (id, ticket)
    }
    private func end(_ id: UUID) {
        guard operation == id else { return }
        operation = nil
        busy = false
        exchangeSession?.invalidateAndCancel()
        exchangeSession = nil
        browser = nil
        anchor = nil
    }

    func cancel() {
        let continuation = pending
        pending = nil
        operation = nil
        busy = false
        browser?.cancel()
        browser = nil
        anchor = nil
        exchangeSession?.invalidateAndCancel()
        exchangeSession = nil
        continuation?.resume(throwing: StellaOAuthError.denied)
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        // beginBrowser captures the actual foreground anchor before starting.
        return anchor ?? ASPresentationAnchor()
    }

    private func finishBrowser(_ id: UUID, result: Result<URL, Error>) {
        guard operation == id, let continuation = pending else { return }
        pending = nil
        let old = browser
        browser = nil
        anchor = nil
        old?.cancel()
        continuation.resume(with: result)
    }

    private func beginBrowser(_ url: URL, id: UUID) async throws -> URL {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }),
              let window = scene.windows.first(where: { $0.isKeyWindow }) else { throw StellaOAuthError.denied }
        anchor = window
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: StellaOAuthCodec.callbackScheme) { [weak self] callback, _ in
                Task { @MainActor in
                    if let callback { self?.finishBrowser(id, result: .success(callback)) }
                    else { self?.finishBrowser(id, result: .failure(StellaOAuthError.denied)) }
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = true
            browser = session
            if !session.start() { finishBrowser(id, result: .failure(StellaOAuthError.denied)); return }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 180_000_000_000)
                finishBrowser(id, result: .failure(StellaOAuthError.denied))
            }
        }
    }

    private func exchange(_ config: StellaOAuthConfig, fields: [(String, String)],
                          previousRefresh: String?, profile: StellaMCPProfile, ticket: UUID,
                          id: UUID) async throws -> StellaOAuthToken {
        try check(profile, ticket: ticket, id: id)
        var request = URLRequest(url: try StellaOAuthCodec.https(config.token), cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 20)
        request.httpMethod = "POST"
        request.httpBody = StellaOAuthCodec.form(fields + [("client_id", config.clientID), ("resource", config.resource)])
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.httpCookieStorage = nil
        cfg.urlCredentialStorage = nil
        cfg.urlCache = nil
        cfg.timeoutIntervalForResource = 30
        let session = URLSession(configuration: cfg, delegate: StellaOAuthNoRedirect(), delegateQueue: nil)
        exchangeSession = session
        defer {
            session.invalidateAndCancel()
            if exchangeSession === session { exchangeSession = nil }
        }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              response.mimeType?.lowercased() == "application/json" else { throw StellaOAuthError.transport }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 64 * 1024 else { throw StellaOAuthError.transport }
            data.append(byte)
            if data.count % 4096 == 0 { try check(profile, ticket: ticket, id: id) }
        }
        try check(profile, ticket: ticket, id: id)
        return try StellaOAuthCodec.token(data, previousRefresh: previousRefresh)
    }

    func authorize(_ config: StellaOAuthConfig, profile: StellaMCPProfile) async throws {
        try StellaOAuthCodec.validate(config)
        guard config.profileID == profile.id, config.resource == profile.endpoint else { throw StellaOAuthError.invalid }
        let (id, ticket) = try begin(profile)
        defer { end(id) }
        // Persist the selected mode before launch: a failed authorization must not
        // silently become an unauthenticated resource request. Existing token
        // is invalidated only after the owner explicitly initiates a new grant.
        try Self.store(StellaOAuthRecord(config: config, token: nil))
        let state = try randomURLSafe()
        let verifier = try randomURLSafe()
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let url = try StellaOAuthCodec.authorizationURL(config, state: state, challenge: challenge)
        let callback = try await beginBrowser(url, id: id)
        try check(profile, ticket: ticket, id: id)
        let code = try StellaOAuthCodec.callbackCode(callback, state: state, issuer: config.issuer)
        let token = try await exchange(config, fields: [("grant_type", "authorization_code"), ("code", code),
            ("redirect_uri", StellaOAuthCodec.redirect), ("code_verifier", verifier)], previousRefresh: nil,
            profile: profile, ticket: ticket, id: id)
        try check(profile, ticket: ticket, id: id)
        try Self.store(StellaOAuthRecord(config: config, token: token))
    }

    func refresh(_ profile: StellaMCPProfile) async throws {
        let (id, ticket) = try begin(profile)
        defer { end(id) }
        guard let record = try Self.load(profile.id), let refresh = record.token?.refresh,
              record.config.resource == profile.endpoint else { throw StellaOAuthError.expired }
        try StellaOAuthCodec.validate(record.config)
        // Do not replay a possibly consumed rotating refresh token after an
        // ambiguous response. Keep the mode/configuration, discard the old grant.
        try Self.store(StellaOAuthRecord(config: record.config, token: nil))
        let token = try await exchange(record.config, fields: [("grant_type", "refresh_token"), ("refresh_token", refresh)],
                                       previousRefresh: refresh, profile: profile, ticket: ticket, id: id)
        try check(profile, ticket: ticket, id: id)
        try Self.store(StellaOAuthRecord(config: record.config, token: token))
    }
}

struct StellaOAuthSettings: View {
    @ObservedObject private var oauth = StellaOAuthSession.shared
    @AppStorage(StellaMCP.enabledKey) private var enabled = false
    @AppStorage(NetRunnerNetworkPolicy.isolationKey) private var isolated = true
    @State private var issuer = ""
    @State private var authorization = ""
    @State private var tokenEndpoint = ""
    @State private var clientID = ""
    @State private var scope = ""
    @State private var status = ""
    @State private var disconnecting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("MCP OAuth (native public client)").font(.headline)
            Text("Save an MCP endpoint without a static bearer first. Register a public native client with your trusted provider and this exact redirect: " + StellaOAuthCodec.redirect +
                 ". The provider must support S256 PKCE, resource indicators, same-origin authorization/token endpoints and expiring bearer tokens. No passwords or client secrets are collected.").font(.caption).textSelection(.enabled)
            NRSpokenField("Trusted issuer HTTPS URL", text: $issuer, exact: true)
            NRSpokenField("Authorization HTTPS URL", text: $authorization, exact: true)
            NRSpokenField("Token HTTPS URL", text: $tokenEndpoint, exact: true)
            NRSpokenField("Registered public client ID", text: $clientID, exact: true)
            NRSpokenField("Optional scopes", text: $scope, exact: true)
            Button("Load saved OAuth configuration") { load() }
            Button("Authorize in browser") {
                guard let profile = StellaMCP.profile(), !profile.authenticated else { status = "Save a non-bearer MCP profile first."; return }
                let config = StellaOAuthConfig(profileID: profile.id, resource: profile.endpoint, issuer: issuer,
                    authorization: authorization, token: tokenEndpoint, clientID: clientID, scope: scope)
                Task {
                    do { try await oauth.authorize(config, profile: profile); load() }
                    catch { status = "Authorization did not complete. Reauthorize if needed." }
                }
            }.disabled(!enabled || isolated || oauth.busy)
            Button("Refresh OAuth token") {
                guard let profile = StellaMCP.profile() else { return }
                Task {
                    do { try await oauth.refresh(profile); load() }
                    catch { status = "Refresh did not complete. Reauthorize; no automatic retry." }
                }
            }.disabled(!enabled || isolated || oauth.busy)
            if oauth.busy { Button("Cancel OAuth", role: .cancel) { oauth.cancel() } }
            Button("Disconnect OAuth locally", role: .destructive) { disconnecting = true }.disabled(oauth.busy)
            Text("Disconnect removes this device's stored token and disables MCP; it does not revoke access at the provider.").font(.caption)
            if !status.isEmpty { Text(status).font(.caption) }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .onAppear { load() }
        .onChange(of: isolated) { _, value in if value { oauth.cancel() } }
        .onChange(of: enabled) { _, value in if !value { oauth.cancel() } }
        .confirmationDialog("Remove the local OAuth grant and disable MCP?", isPresented: $disconnecting) {
            Button("Disconnect", role: .destructive) {
                do {
                    _ = try StellaAppLock.sessionTicket()
                    guard let profile = StellaMCP.profile() else { return }
                    enabled = false
                    try StellaOAuthSession.remove(profile.id)
                    status = "Disconnected locally; revoke the grant with the provider if needed."
                } catch { status = "Could not disconnect." }
            }
        }
    }
    private func load() {
        do {
            _ = try StellaAppLock.sessionTicket()
            guard let profile = StellaMCP.profile() else { status = "No saved MCP profile."; return }
            if let config = try StellaOAuthSession.configuration(profile) {
                issuer = config.issuer; authorization = config.authorization
                tokenEndpoint = config.token; clientID = config.clientID; scope = config.scope
            }
            status = try StellaOAuthSession.status(profile)
        } catch { status = "OAuth configuration unavailable." }
    }
}
