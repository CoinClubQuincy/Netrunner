import Foundation
import CoreFoundation

enum StellaOAuthError: LocalizedError {
    case invalid, denied, busy, callback, expired, transport, credential
    var errorDescription: String? {
        switch self {
        case .invalid: return "Invalid OAuth configuration. Use a registered native public client and trusted HTTPS endpoints."
        case .denied: return "OAuth authorization was cancelled or the unlocked session ended."
        case .busy: return "An OAuth operation is already running."
        case .callback: return "OAuth callback did not match the pending authorization."
        case .expired: return "No current OAuth access token. Authorize or refresh in MCP settings."
        case .transport: return "OAuth token exchange failed. Reauthorize if the grant's outcome is unknown."
        case .credential: return "The device-only OAuth credential could not be read or saved."
        }
    }
}

struct StellaOAuthConfig: Codable, Equatable {
    let profileID: UUID
    let resource: String
    let issuer: String
    let authorization: String
    let token: String
    let clientID: String
    let scope: String
}
struct StellaOAuthToken: Codable {
    let access: String
    let refresh: String?
    let expires: Date
}

enum StellaOAuthCodec {
    static let callbackScheme = "com.coinclubquincy.netrunner.oauth"
    static let redirect = callbackScheme + ":/callback"

    static func https(_ raw: String) throws -> URL {
        guard raw.utf8.count <= 2048, let p = URLComponents(string: raw),
              p.scheme == "https", let host = p.host, !host.isEmpty,
              p.user == nil, p.password == nil, p.query == nil, p.fragment == nil,
              let url = p.url else { throw StellaOAuthError.invalid }
        return url
    }
    static func origin(_ url: URL) -> String? {
        guard let host = url.host?.lowercased(), url.scheme == "https" else { return nil }
        return host + ":" + String(url.port ?? 443)
    }
    static func validate(_ config: StellaOAuthConfig) throws {
        _ = try https(config.resource)
        let issuer = try https(config.issuer)
        let authorization = try https(config.authorization)
        let token = try https(config.token)
        // This deliberately supports a single trusted issuer origin, not
        // automatic discovery or cross-origin authorization-server metadata.
        guard origin(issuer) == origin(authorization), origin(issuer) == origin(token),
              (1...256).contains(config.clientID.utf8.count),
              config.clientID.utf8.allSatisfy({ (33...126).contains($0) }),
              config.scope.utf8.count <= 512,
              config.scope.utf8.allSatisfy({ (32...126).contains($0) }) else {
            throw StellaOAuthError.invalid
        }
    }
    static func authorizationURL(_ config: StellaOAuthConfig, state: String, challenge: String) throws -> URL {
        try validate(config)
        guard !state.isEmpty, !challenge.isEmpty,
              var p = URLComponents(string: config.authorization) else { throw StellaOAuthError.invalid }
        p.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: config.clientID),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "resource", value: config.resource)
        ]
        if !config.scope.isEmpty { p.queryItems?.append(URLQueryItem(name: "scope", value: config.scope)) }
        if let items = p.queryItems {
            p.percentEncodedQuery = String(decoding: form(items.map { ($0.name, $0.value ?? "") }), as: UTF8.self)
                .replacingOccurrences(of: "+", with: "%20")
        }
        guard let url = p.url else { throw StellaOAuthError.invalid }
        return url
    }

    static func callbackCode(_ url: URL, state: String, issuer: String) throws -> String {
        guard url.absoluteString.utf8.count <= 8192,
              let p = URLComponents(url: url, resolvingAgainstBaseURL: false),
              p.scheme == callbackScheme, p.host == nil, p.path == "/callback",
              p.user == nil, p.password == nil, p.port == nil, p.fragment == nil,
              let items = p.queryItems, items.count <= 12 else { throw StellaOAuthError.callback }
        let groups = Dictionary(grouping: items, by: \.name)
        guard groups.values.allSatisfy({ $0.count == 1 }),
              groups["error"] == nil, groups["state"]?.first?.value == state,
              let code = groups["code"]?.first?.value, (1...4096).contains(code.utf8.count),
              !code.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw StellaOAuthError.callback }
        // When supplied, issuer identification must exactly match the configured issuer.
        if let claim = groups["iss"]?.first, claim.value != issuer { throw StellaOAuthError.callback }
        return code
    }
    static func form(_ pairs: [(String, String)]) -> Data {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~".utf8)
        func encode(_ value: String) -> String {
            value.utf8.map { byte in
                if allowed.contains(byte) { return String(UnicodeScalar(byte)) }
                if byte == 32 { return "+" }
                return String(format: "%%%02X", Int(byte))
            }.joined()
        }
        return Data(pairs.map { encode($0.0) + "=" + encode($0.1) }.joined(separator: "&").utf8)
    }
    static func token(_ data: Data, previousRefresh: String? = nil, now: Date = Date()) throws -> StellaOAuthToken {
        guard data.count <= 64 * 1024,
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["error"] == nil,
              let type = obj["token_type"] as? String, type.lowercased() == "bearer",
              let access = obj["access_token"] as? String, validBearer(access),
              let duration = obj["expires_in"] as? NSNumber,
              CFGetTypeID(duration) != CFBooleanGetTypeID(),
              duration.doubleValue.isFinite, (1.0...2592000.0).contains(duration.doubleValue)
        else { throw StellaOAuthError.transport }
        var refresh = previousRefresh
        if let raw = obj["refresh_token"] {
            guard let token = raw as? String, validBearer(token) else { throw StellaOAuthError.transport }
            refresh = token
        }
        return StellaOAuthToken(access: access, refresh: refresh, expires: now.addingTimeInterval(duration.doubleValue))
    }
    private static func validBearer(_ token: String) -> Bool {
        (1...16384).contains(token.utf8.count) && token.utf8.allSatisfy({ (33...126).contains($0) })
    }
}
