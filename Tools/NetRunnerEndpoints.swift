import Foundation
import Security
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct NetRunnerEndpoint: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var url: String
    var method: String
    var body: String
    var authenticated: Bool
    var editableFields: [String]? = nil
}

enum NetRunnerEndpointError: LocalizedError {
    case disabled, invalid, missing, denied, http, tooLarge, credential
    var errorDescription: String? {
        switch self {
        case .disabled: return "Configured API access is disabled."
        case .invalid: return "Invalid configured endpoint."
        case .missing: return "No approved endpoint matches that name."
        case .denied: return "Execution was not approved."
        case .http: return "The endpoint did not return a successful HTTP response."
        case .tooLarge: return "The response exceeded the allowed size."
        case .credential: return "The configured credential is unavailable."
        }
    }
}

private final class EndpointNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct NetRunnerJournalEntry: Codable, Identifiable, Equatable, Sendable {
    static let retentionLimit = 300
    var id = UUID()
    var date = Date()
    let capability: String
    let outcome: String
    let receipt: String?
}

actor NetRunnerJournal {
    static let shared = NetRunnerJournal()
    private let limit = NetRunnerJournalEntry.retentionLimit

    private enum RecoveryError: LocalizedError {
        case sourcesUnavailable
        var errorDescription: String? { "Some recovery receipts couldn’t be read. Refresh the Operations Journal to retry." }
    }

    private func file() throws -> URL {
        var root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
            .appendingPathComponent("NetRunnerJournal", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        return root.appendingPathComponent("events.json")
    }

    func entries() throws -> [NetRunnerJournalEntry] {
        let url = try file()
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([NetRunnerJournalEntry].self, from: Data(contentsOf: url))
    }

    func record(_ capability: String, outcome: String, receipt: String? = nil) throws {
        var rows = try entries()
        rows.append(NetRunnerJournalEntry(capability: String(capability.prefix(120)),
                                          outcome: String(outcome.prefix(80)),
                                          receipt: receipt.map { String($0.prefix(120)) }))
        try write(Array(rows.suffix(limit)))
    }

    private func write(_ rows: [NetRunnerJournalEntry]) throws {
        try JSONEncoder().encode(rows).write(to: file(), options: [.atomic, .completeFileProtection])
    }

    func reconcileRecovery(session: UUID) async throws {
        try await StellaAppLock.validateTicket(session)
        var receipts: [NetRunnerJournalEntry] = []
        var sourceUnavailable = false
        do { receipts += try await StellaPlanStore.shared.quickhackRecoveryReceipts() }
        catch { sourceUnavailable = true }
        do { receipts += try await StellaKnowledgeStore.shared.recoveryReceipts() }
        catch { sourceUnavailable = true }
        try Task.checkCancellation()
        try await StellaAppLock.validateTicket(session)

        let existing = try entries()
        var ids = Set(existing.map(\.id))
        let missing = receipts.filter { ids.insert($0.id).inserted }
        if !missing.isEmpty {
            let merged = (existing + missing).sorted {
                if $0.date != $1.date { return $0.date < $1.date }
                return $0.id.uuidString < $1.id.uuidString
            }
            let retained = Array(merged.suffix(limit))
            if retained != existing { try write(retained) }
        }
        if sourceUnavailable { throw RecoveryError.sourcesUnavailable }
    }

    func entriesIncludingRecovery(session: UUID) async throws -> (rows: [NetRunnerJournalEntry], incomplete: Bool) {
        var incomplete = false
        do { try await reconcileRecovery(session: session) }
        catch RecoveryError.sourcesUnavailable { incomplete = true }
        try Task.checkCancellation()
        try await StellaAppLock.validateTicket(session)
        return (try entries(), incomplete)
    }
}

enum NetRunnerEndpoints {
    static let enabledKey = "netrunner.endpoints.enabled"
    static let listKey = "netrunner.endpoints.list"

    static func list() -> [NetRunnerEndpoint] {
        guard let data = UserDefaults.standard.data(forKey: listKey) else { return [] }
        return (try? JSONDecoder().decode([NetRunnerEndpoint].self, from: data)) ?? []
    }

    private static func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "NetRunner.ConfiguredEndpoint",
         kSecAttrAccount as String: id]
    }

    static func validate(_ item: NetRunnerEndpoint) throws -> URL {
        guard UUID(uuidString: item.id) != nil, !item.name.isEmpty, item.name.count <= 80,
              !item.name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              ["GET", "POST"].contains(item.method), item.body.utf8.count <= 2048,
              item.method != "GET" || item.body.isEmpty,
              let parts = URLComponents(string: item.url),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.fragment == nil, parts.query == nil,
              let url = parts.url else { throw NetRunnerEndpointError.invalid }
        if item.method == "POST" {
            guard let data = item.body.data(using: .utf8),
                  (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else {
                throw NetRunnerEndpointError.invalid
            }
        }
        _ = try StellaAPIFields.validate(item.editableFields ?? [], template: item.body, method: item.method)
        return url
    }

    static func add(_ item: NetRunnerEndpoint, token: String) throws {
        _ = try validate(item)
        var rows = list()
        guard rows.count < 30, !rows.contains(where: { $0.name == item.name || $0.id == item.id }) else {
            throw NetRunnerEndpointError.invalid
        }
        if item.authenticated {
            guard !token.isEmpty, token.utf8.count <= 4096,
                  token.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 }) else {
                throw NetRunnerEndpointError.credential
            }
            var q = query(item.id)
            q[kSecValueData as String] = Data(token.utf8)
            q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw NetRunnerEndpointError.credential }
        }
        rows.append(item)
        do { UserDefaults.standard.set(try JSONEncoder().encode(rows), forKey: listKey) }
        catch { _ = SecItemDelete(query(item.id) as CFDictionary); throw error }
    }

    static func remove(_ id: String) throws {
        let rows = list().filter { $0.id != id }
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw NetRunnerEndpointError.credential }
        UserDefaults.standard.set(try JSONEncoder().encode(rows), forKey: listKey)
    }

    private static func credential(_ id: String) throws -> String {
        var q = query(id)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &value) == errSecSuccess,
              let data = value as? Data, let text = String(data: data, encoding: .utf8) else {
            throw NetRunnerEndpointError.credential
        }
        return text
    }

    #if canImport(UIKit)
    @MainActor
    private static func confirm(_ item: NetRunnerEndpoint, rendered: String) async -> Bool {
        guard StellaAppLock.shared.unlocked, UIApplication.shared.applicationState == .active,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                  .first(where: { $0.activationState == .foregroundActive }),
              var presenter = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else { return false }
        while let next = presenter.presentedViewController { presenter = next }
        guard !(presenter is UIAlertController), presenter.viewIfLoaded?.window != nil else { return false }
        return await withCheckedContinuation { continuation in
            let alert = UIAlertController(title: "Execute configured API operation?",
                message: item.method + " " + item.name + "\n" + item.url + (item.method == "POST" ? "\n\n" + rendered : "") + "\n\nReview the request before sending.",
                preferredStyle: .alert)
            var resolved = false
            func finish(_ approved: Bool) {
                guard !resolved else { return }
                resolved = true
                continuation.resume(returning: approved)
            }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in finish(false) })
            alert.addAction(UIAlertAction(title: "Execute", style: .default) { _ in finish(true) })
            presenter.present(alert, animated: true)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                if !resolved { alert.dismiss(animated: true); finish(false) }
            }
        }
    }
    #endif

    static func run(_ name: String, arguments: String? = nil) async throws -> String {
        let ticket = try await StellaAppLock.sessionTicket()
        guard !NetRunnerNetworkPolicy.isolated, UserDefaults.standard.bool(forKey: enabledKey) else { throw NetRunnerEndpointError.disabled }
        guard let item = list().first(where: { $0.name == name }) else { throw NetRunnerEndpointError.missing }
        let url = try validate(item)
        let rendered = try StellaAPIFields.render(template: item.body, method: item.method, allowed: item.editableFields ?? [], arguments: arguments)
        // Do not send a body that cannot be fully displayed for review.
        guard rendered.utf8.count <= 2048 else { throw NetRunnerEndpointError.tooLarge }
        #if canImport(UIKit)
        guard await confirm(item, rendered: rendered) else { throw NetRunnerEndpointError.denied }
        #else
        throw NetRunnerEndpointError.denied
        #endif
        guard !Task.isCancelled, !NetRunnerNetworkPolicy.isolated, UserDefaults.standard.bool(forKey: enabledKey),
              list().contains(item) else { throw NetRunnerEndpointError.denied }
        // Record intent before any network side effect. No body, token, URL or response is logged.
        try await NetRunnerJournal.shared.record("api:" + item.id, outcome: "approved")
        do {
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            request.httpMethod = item.method
            request.setValue("application/json, text/plain", forHTTPHeaderField: "Accept")
            if item.authenticated { request.setValue("Bearer " + (try credential(item.id)), forHTTPHeaderField: "Authorization") }
            if item.method == "POST" {
                request.httpBody = Data(rendered.utf8)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpShouldSetCookies = false
            cfg.urlCache = nil
            cfg.timeoutIntervalForResource = 30
            let session = URLSession(configuration: cfg, delegate: EndpointNoRedirect(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            guard !NetRunnerNetworkPolicy.isolated, UserDefaults.standard.bool(forKey: enabledKey), !Task.isCancelled else { throw NetRunnerEndpointError.disabled }
            try await StellaAppLock.validateTicket(ticket)
            guard list().contains(item) else { throw NetRunnerEndpointError.denied }
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw NetRunnerEndpointError.http
            }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 65536 else { throw NetRunnerEndpointError.tooLarge }
                data.append(byte)
            }
            try await StellaAppLock.validateTicket(ticket)
            try await NetRunnerJournal.shared.record("api:" + item.id, outcome: "HTTP " + String(http.statusCode))
            let preview = String(String(decoding: data, as: UTF8.self).prefix(12000))
            return successPayload(result: "HTTP \(http.statusCode) received. Downstream effects are not independently verified.\n" + preview,
                                  extras: ["untrusted_response": true])
        } catch {
            try? await NetRunnerJournal.shared.record("api:" + item.id, outcome: "failed_or_unknown")
            throw error
        }
    }

    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "api-list-configured", description: "List owner-configured API operation names and methods.",
            parameters: "{}", isParameterless: true, skipFollowUp: true, execute: { _ in
                successPayload(result: list().map { item in
                    let fields = (try? StellaAPIFields.validate(item.editableFields ?? [], template: item.body, method: item.method)) ?? [:]
                    return item.name + " [" + item.method + "] " + fields.keys.sorted().map { $0 + ":" + (fields[$0] ?? "") }.joined(separator: ", ")
                }.joined(separator: "\n"))
            }))
        registry.register(RegisteredTool(name: "api-run-configured", description: "Execute exactly one owner-configured HTTPS operation after confirmation.",
            parameters: "name: exact configured operation name", requiredParameters: ["name"], skipFollowUp: true, execute: { args in
                guard let name = args["name"] as? String, args.count == 1 else { throw NetRunnerEndpointError.invalid }
                return try await run(name)
            }))
        registry.register(RegisteredTool(name: "api-run-parameterized", description: "Run a configured POST with exactly its owner-enabled scalar fields and confirmation.",
            parameters: "name: configured operation; arguments: JSON object string containing all enabled fields", requiredParameters: ["name", "arguments"], skipFollowUp: true, execute: { args in
                guard args.count == 2, let name = args["name"] as? String, let arguments = args["arguments"] as? String else { throw NetRunnerEndpointError.invalid }
                return try await run(name, arguments: arguments)
            }))
        registry.register(RegisteredTool(name: "netrunner-journal", description: "Read recent local API and Arc execution metadata.",
            parameters: "{}", isParameterless: true, skipFollowUp: true, execute: { _ in
                let ticket = try await StellaAppLock.sessionTicket()
                let journal = try await NetRunnerJournal.shared.entriesIncludingRecovery(session: ticket)
                let data = try JSONEncoder().encode(Array(journal.rows.suffix(20)))
                return successPayload(result: String(decoding: data, as: UTF8.self), extras: [
                    "recovery_receipts_incomplete": journal.incomplete
                ])
            }))
    }
}

struct NetRunnerEndpointSettings: View {
    @AppStorage(NetRunnerEndpoints.enabledKey) private var enabled = false
    @State private var rows: [NetRunnerEndpoint] = []
    @State private var name = ""
    @State private var url = ""
    @State private var method = "GET"
    @State private var bodyText = "{}"
    @State private var editableFields = ""
    @State private var token = ""
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Configured API operations").font(.headline)
            Toggle("Allow configured APIs", isOn: $enabled)
            Text("Only owner-configured HTTPS requests. POST may expose selected existing scalar JSON fields; every call requires full request review. Do not put credentials in URLs or request bodies.").font(.caption)
            ForEach(rows) { item in
                HStack {
                    Text(item.name + " [" + item.method + "]")
                    Spacer()
                    Button("Remove", role: .destructive) {
                        do { try NetRunnerEndpoints.remove(item.id); rows = NetRunnerEndpoints.list() }
                        catch { message = error.localizedDescription }
                    }
                }
            }
            NRSpokenField("Operation name", text: $name)
            NRSpokenField("HTTPS URL", text: $url, exact: true).textInputAutocapitalization(.never).autocorrectionDisabled()
            Picker("Method", selection: $method) { Text("GET").tag("GET"); Text("POST").tag("POST") }
            if method == "POST" {
                NRSpokenField("Request body", text: $bodyText, multiline: true, exact: true).frame(minHeight: 80)
                NRSpokenField("Optional editable JSON keys, comma separated", text: $editableFields, exact: true)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            NetRunnerCredentialInput(title: "Optional bearer credential", value: $token)
            Button("Add operation") {
                do {
                    try NetRunnerEndpoints.add(NetRunnerEndpoint(id: UUID().uuidString, name: name, url: url,
                        method: method, body: method == "POST" ? bodyText : "", authenticated: !token.isEmpty,
                        editableFields: method == "POST" ? editableFields.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } : []), token: token)
                    rows = NetRunnerEndpoints.list()
                    name = ""; url = ""; token = ""; bodyText = "{}"; editableFields = ""; message = "Saved."
                } catch { message = error.localizedDescription }
            }
            if !message.isEmpty { Text(message).font(.caption) }
        }.onAppear { rows = NetRunnerEndpoints.list() }
    }
}
