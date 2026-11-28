import Foundation
import Security
import SwiftUI

// NetRunner owns this transport adapter. Arc owns the command implementation and policy.
enum ArcBridgeError: LocalizedError {
    case disabled, invalidEndpoint, invalidCredential, storage, unavailable, invalidResponse
    var errorDescription: String? {
        switch self {
        case .disabled: return "Arc connection is disabled. Local operation is unchanged."
        case .invalidEndpoint: return "Configure a trusted HTTPS Arc endpoint in settings."
        case .invalidCredential: return "Configure an Arc gateway credential."
        case .storage: return "Could not access secure credential storage."
        case .unavailable: return "Arc did not return a successful observation."
        case .invalidResponse: return "Unexpected Arc gateway response."
        }
    }
}

private final class NoArcRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum ArcBridge {
    static let enabledKey = "netrunner.arc.enabled"
    static let endpointKey = "netrunner.arc.endpoint"
    private static var keyQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "NetRunner.ArcGateway",
         kSecAttrAccount as String: "gateway"]
    }

    static func statusURL(_ input: String) throws -> URL {
        guard var parts = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/" else { throw ArcBridgeError.invalidEndpoint }
        parts.path = "/v1/status"
        guard let url = parts.url else { throw ArcBridgeError.invalidEndpoint }
        return url
    }

    static func storeCredential(_ token: String) throws {
        guard token.utf8.count >= 32, token.utf8.count <= 4096,
              token.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 }) else {
            throw ArcBridgeError.invalidCredential
        }
        let data = Data(token.utf8)
        let update = SecItemUpdate(keyQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw ArcBridgeError.storage }
        var item = keyQuery
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw ArcBridgeError.storage }
    }

    static func forgetCredential() throws {
        let result = SecItemDelete(keyQuery as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw ArcBridgeError.storage }
    }

    private static func credential() throws -> String {
        var query = keyQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess,
              let data = value as? Data, let token = String(data: data, encoding: .utf8) else {
            throw ArcBridgeError.invalidCredential
        }
        return token
    }

    static func status() async throws -> String {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: enabledKey) else { throw ArcBridgeError.disabled }
        let url = try statusURL(defaults.string(forKey: endpointKey) ?? "")
        let token = try credential()
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.httpMethod = "GET"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 30
        let session = URLSession(configuration: configuration, delegate: NoArcRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw ArcBridgeError.unavailable
        }
        guard data.count <= 256 * 1024,
              let body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              body["schema"] as? String == "netrunner.arc/v1",
              body["ok"] as? Bool == true,
              body["capability"] as? String == "system.status",
              let result = body["result"] as? [String: Any],
              result["ok"] as? Bool == true,
              let text = String(data: data, encoding: .utf8) else {
            throw ArcBridgeError.invalidResponse
        }
        return text
    }

    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(
            name: "arc-system-status",
            description: "Read the paired Arc host's system status. Requires explicitly enabled Arc connection.",
            parameters: "{}",
            isParameterless: true,
            skipFollowUp: true,
            execute: { args in
                guard args.isEmpty else { throw ArcBridgeError.invalidResponse }
                return try await status()
            }
        ))
    }
}

struct ArcBridgeSettings: View {
    @AppStorage(ArcBridge.enabledKey) private var enabled = false
    @AppStorage(ArcBridge.endpointKey) private var savedEndpoint = ""
    @State private var endpoint = ""
    @State private var token = ""
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("NetRunner / Arc").font(.headline)
            Text("Remote execution is separate from Mac model inference. Disabled by default.")
                .font(.caption)
            Toggle("Allow Arc status requests", isOn: $enabled)
            TextField("https://trusted-arc-host", text: $endpoint)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            SecureField("Gateway credential", text: $token)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Save Arc connection") {
                enabled = false
                do {
                    _ = try ArcBridge.statusURL(endpoint)
                    if endpoint != savedEndpoint && token.isEmpty {
                        throw ArcBridgeError.invalidCredential
                    }
                    if !token.isEmpty { try ArcBridge.storeCredential(token) }
                    savedEndpoint = endpoint
                    token = ""
                    message = "Saved. Enable Arc to allow read-only requests."
                } catch {
                    message = error.localizedDescription
                }
            }
            Button("Forget Arc connection", role: .destructive) {
                enabled = false
                do {
                    try ArcBridge.forgetCredential()
                    savedEndpoint = ""
                    endpoint = ""
                    token = ""
                    message = "Connection forgotten."
                } catch { message = error.localizedDescription }
            }
            if !message.isEmpty { Text(message).font(.caption) }
        }
        .onAppear { endpoint = savedEndpoint }
    }
}
