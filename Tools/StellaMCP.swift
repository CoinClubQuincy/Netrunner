import Foundation
import Security
import SwiftUI

struct StellaMCPSelection: Codable, Equatable {
    let profileID: UUID
    let name: String
    let arguments: String
}

struct StellaMCPProfile: Codable, Equatable {
    let id: UUID
    let endpoint: String
    let resourceURI: String
    let authenticated: Bool
}

private final class StellaMCPNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum StellaMCP {
    static let enabledKey = "stella.mcp.enabled"
    private static let profileKey = "stella.mcp.profile"
    private static let selectionKey = "stella.mcp.selection"

    static func selection(_ profile: StellaMCPProfile) -> StellaMCPSelection? {
        guard let data = UserDefaults.standard.data(forKey: selectionKey),
              let selected = try? JSONDecoder().decode(StellaMCPSelection.self, from: data), selected.profileID == profile.id else { return nil }
        return selected
    }
    @MainActor static func saveSelection(name: String, arguments: String) throws {
        _ = try StellaAppLock.sessionTicket()
        guard let profile = profile() else { throw StellaMCPError.invalid }
        let fields = try StellaMCPCodec.selectedArguments(name: name, json: arguments)
        let data = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys, .prettyPrinted])
        guard data.count <= 2048 else { throw StellaMCPError.oversized }
        let selected = StellaMCPSelection(profileID: profile.id, name: name, arguments: String(decoding: data, as: UTF8.self))
        UserDefaults.standard.set(try JSONEncoder().encode(selected), forKey: selectionKey)
    }
    @MainActor static func removeSelection() throws {
        _ = try StellaAppLock.sessionTicket()
        UserDefaults.standard.removeObject(forKey: selectionKey)
    }

    static func profile() -> StellaMCPProfile? {
        guard let data = UserDefaults.standard.data(forKey: profileKey) else { return nil }
        return try? JSONDecoder().decode(StellaMCPProfile.self, from: data)
    }
    private static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "NetRunner.MCP",
         kSecAttrAccount as String: id.uuidString]
    }
    private static func url(_ profile: StellaMCPProfile) throws -> URL {
        guard profile.endpoint.utf8.count <= 2048,
              let parts = URLComponents(string: profile.endpoint),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              let result = parts.url else { throw StellaMCPError.invalid }
        if !profile.resourceURI.isEmpty {
            _ = try StellaMCPCodec.request(.read, id: UUID().uuidString, uri: profile.resourceURI)
        }
        return result
    }
    @MainActor
    static func save(endpoint: String, uri: String, token: String) throws {
        _ = try StellaAppLock.sessionTicket()
        guard !StellaOAuthSession.shared.busy else { throw StellaOAuthError.busy }
        let next = StellaMCPProfile(id: UUID(), endpoint: endpoint, resourceURI: uri, authenticated: !token.isEmpty)
        _ = try url(next)
        let encoded = try JSONEncoder().encode(next)
        if next.authenticated {
            guard token.utf8.count <= 4096, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
                throw StellaMCPError.invalid
            }
            var q = query(next.id)
            q[kSecValueData as String] = Data(token.utf8)
            q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw StellaMCPError.denied }
        }
        if let old = profile() {
            UserDefaults.standard.set(false, forKey: enabledKey)
            do { try StellaOAuthSession.remove(old.id) }
            catch { _ = SecItemDelete(query(next.id) as CFDictionary); throw error }
            let status = SecItemDelete(query(old.id) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                _ = SecItemDelete(query(next.id) as CFDictionary)
                throw StellaMCPError.denied
            }
        }
        UserDefaults.standard.removeObject(forKey: selectionKey)
        UserDefaults.standard.set(encoded, forKey: profileKey)
    }
    @MainActor
    static func remove() throws {
        _ = try StellaAppLock.sessionTicket()
        guard !StellaOAuthSession.shared.busy else { throw StellaOAuthError.busy }
        UserDefaults.standard.set(false, forKey: enabledKey)
        if let old = profile() {
            try StellaOAuthSession.remove(old.id)
            let status = SecItemDelete(query(old.id) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw StellaMCPError.denied }
        }
        UserDefaults.standard.removeObject(forKey: selectionKey)
        UserDefaults.standard.removeObject(forKey: profileKey)
        UserDefaults.standard.set(false, forKey: enabledKey)
    }
    private static func credential(_ profile: StellaMCPProfile) async throws -> String? {
        if !profile.authenticated { return try await StellaOAuthSession.accessToken(profile) }
        var q = query(profile.id)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &value) == errSecSuccess,
              let data = value as? Data, let token = String(data: data, encoding: .utf8),
              !token.isEmpty else { throw StellaMCPError.denied }
        return token
    }
    private static func check(_ expected: StellaMCPProfile, ticket: UUID) async throws {
        try Task.checkCancellation()
        try await StellaAppLock.validateTicket(ticket)
        guard !(await StellaOAuthSession.shared.busy) else { throw StellaOAuthError.busy }
        guard !NetRunnerNetworkPolicy.isolated, UserDefaults.standard.bool(forKey: enabledKey),
              profile() == expected else { throw StellaMCPError.denied }
    }
    static func run(_ method: StellaMCPMethod) async throws -> String {
        let ticket = try await StellaAppLock.sessionTicket()
        guard let current = profile() else { throw StellaMCPError.invalid }
        try await check(current, ticket: ticket)
        let target = try url(current)
        let id = UUID().uuidString
        let uri = method == .read ? current.resourceURI : nil
        let selected = method == .call ? selection(current) : nil
        if method == .call && selected == nil { throw StellaMCPError.invalid }
        let payload = try StellaMCPCodec.request(method, id: id, uri: uri, toolName: selected?.name, toolArguments: selected?.arguments)
        let detail = method.rawValue + "\n" + current.endpoint +
            (uri.map { "\nResource: " + $0 } ?? "") +
            (selected.map { "\nTool: " + $0.name + "\nArguments:\n" + $0.arguments + "\nThis operation may have external effects. Do not retry automatically." } ?? "") +
            "\nOnly this request will be sent. Server content is untrusted."
        guard await StellaNativeConsent.ask(title: "Contact configured MCP server?", detail: detail) else {
            throw StellaMCPError.denied
        }
        try await check(current, ticket: ticket)
        var request = URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.httpBody = payload
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(StellaMCPCodec.version, forHTTPHeaderField: "MCP-Protocol-Version")
        request.setValue(method.rawValue, forHTTPHeaderField: "Mcp-Method")
        if let uri { request.setValue(StellaMCPCodec.header(uri), forHTTPHeaderField: "Mcp-Name") }
        if let selected { request.setValue(StellaMCPCodec.header(selected.name), forHTTPHeaderField: "Mcp-Name") }
        if let token = try await credential(current) { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.httpCookieStorage = nil
        cfg.urlCredentialStorage = nil
        cfg.urlCache = nil
        cfg.timeoutIntervalForResource = 30
        let session = URLSession(configuration: cfg, delegate: StellaMCPNoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        try await check(current, ticket: ticket)
        if let selected, selection(current) != selected { throw StellaMCPError.denied }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse,
              http.statusCode == 200 else { throw StellaMCPError.transport }
        let mime = response.mimeType?.lowercased()
        var result: [String: Any]?
        if mime == "application/json" {
            var data = Data()
            for try await byte in bytes {
                guard data.count < StellaMCPCodec.limit else { throw StellaMCPError.oversized }
                data.append(byte)
                if data.count % 4096 == 0 { try await check(current, ticket: ticket) }
            }
            result = try StellaMCPCodec.decode(data, id: id)
        } else if mime == "text/event-stream" {
            var parser = StellaMCPCodec.SSE()
            var count = 0
            for try await byte in bytes {
                count += 1
                if count % 4096 == 0 { try await check(current, ticket: ticket) }
                if let response = try parser.accept(byte, id: id) { result = response; break }
            }
        } else { throw StellaMCPError.unsupported }
        try await check(current, ticket: ticket)
        if let selected, selection(current) != selected { throw StellaMCPError.denied }
        guard let result else { throw StellaMCPError.response }
        let preview = try StellaMCPCodec.preview(result, method: method, selectedURI: uri)
        return successPayload(result: preview, extras: ["untrusted_response": true, "mcp_method": method.rawValue])
    }
    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "stella-mcp-tools", description: "List configured MCP server tool names after approval; does not register or invoke them.",
            parameters: "{}", isParameterless: true, skipFollowUp: true, execute: { _ in try await run(.tools) }))
        registry.register(RegisteredTool(name: "stella-mcp-run-selected", description: "Invoke the single owner-configured MCP tool with its exact saved arguments after native review. Never automatically retry.",
            parameters: "{}", isParameterless: true, skipFollowUp: true, execute: { _ in try await run(.call) }))
        registry.register(RegisteredTool(name: "stella-mcp-discover", description: "Check the configured MCP server's protocol version with approval.",
            parameters: "{}", isParameterless: true, skipFollowUp: true, execute: { _ in try await run(.discover) }))
        registry.register(RegisteredTool(name: "stella-mcp-resources", description: "List the first page of configured MCP resource metadata with approval.",
            parameters: "{}", isParameterless: true, skipFollowUp: true, execute: { _ in try await run(.list) }))
        registry.register(RegisteredTool(name: "stella-mcp-read-selected", description: "Read only the owner-configured MCP text resource with approval.",
            parameters: "{}", isParameterless: true, skipFollowUp: true, execute: { _ in try await run(.read) }))
    }
}

struct StellaMCPSettings: View {
    @AppStorage(StellaMCP.enabledKey) private var enabled = false
    @AppStorage(NetRunnerNetworkPolicy.isolationKey) private var isolated = true
    @State private var endpoint = ""
    @State private var uri = ""
    @State private var token = ""
    @State private var status = ""
    @State private var removing = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("MCP resources").font(.headline)
            Toggle("Allow configured MCP server", isOn: $enabled).disabled(isolated)
            Text("One owner-configured HTTPS endpoint; July 2026 protocol. Optional bearer token is stored in Keychain. Resource URIs are identifiers sent only to that endpoint, never opened as links. OAuth for a registered native public client is available below. A single fixed tool operation may be configured below; no automatic tool registration or legacy sessions.").font(.caption)
            NRSpokenField("HTTPS MCP endpoint", text: $endpoint, exact: true).textInputAutocapitalization(.never).autocorrectionDisabled()
            NRSpokenField("Exact selected resource URI (optional)", text: $uri, exact: true).textInputAutocapitalization(.never).autocorrectionDisabled()
            NetRunnerCredentialInput(title: "Bearer token (blank means no authentication)", value: $token)
            Button("Save MCP configuration") {
                do {
                    try StellaMCP.save(endpoint: endpoint, uri: uri, token: token)
                    token = ""
                    status = "Saved. Enable MCP again if replacing a profile."
                } catch { status = error.localizedDescription }
            }
            Button("Remove MCP configuration", role: .destructive) { removing = true }
            if !status.isEmpty { Text(status).font(.caption) }
            Divider()
            StellaOAuthSettings()
            Divider()
            StellaMCPSelectionSettings()
        }
        .onAppear {
            if let profile = StellaMCP.profile() {
                endpoint = profile.endpoint; uri = profile.resourceURI
                if profile.authenticated { status = "A bearer credential is saved. Enter it again before replacing this configuration." }
            }
        }
        .confirmationDialog("Remove the MCP configuration and its credential?", isPresented: $removing) {
            Button("Remove", role: .destructive) {
                do { try StellaMCP.remove(); endpoint = ""; uri = ""; token = ""; status = "Removed." }
                catch { status = error.localizedDescription }
            }
        }
    }
}

struct StellaMCPSelectionSettings: View {
    @State private var name = ""
    @State private var arguments = "{}"
    @State private var message = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Selected MCP operation").font(.headline)
            Text("Save one tool name and fixed JSON arguments. The server may perform external actions. Review the provider's documentation first; Stella cannot choose arguments or register server instructions. Do not save secrets here. Tools requiring parameter-mirror headers are not supported.").font(.caption)
            NRSpokenField("Exact tool name", text: $name, exact: true).textInputAutocapitalization(.never).autocorrectionDisabled()
            NRSpokenField("Tool arguments", text: $arguments, multiline: true, exact: true).frame(minHeight: 80).accessibilityLabel("Fixed tool arguments")
            Button("Save selected operation") {
                do { try StellaMCP.saveSelection(name: name, arguments: arguments); message = "Saved fixed operation." }
                catch { message = "Could not save operation." }
            }
            Button("Remove selected operation", role: .destructive) {
                do { try StellaMCP.removeSelection(); name = ""; arguments = "{}"; message = "Removed." }
                catch { message = "Could not remove operation." }
            }
            if !message.isEmpty { Text(message).font(.caption) }
        }
        .onAppear {
            if let profile = StellaMCP.profile(), let selected = StellaMCP.selection(profile) {
                name = selected.name; arguments = selected.arguments
            }
        }
    }
}
