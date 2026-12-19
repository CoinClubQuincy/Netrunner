import Foundation

// AIP 0.1 client transport (JSON over HTTPS). Speaks the canonical interop/aip protocol to any
// conforming runtime (ARC, or the reference runtime): discover the manifest, submit a governed
// objective, follow its state and events, answer approvals with the exact request hash under R4
// governance, and read evidence. Reaching a live runtime is endpoint acceptance; the behaviour here
// is exercised in-process against the deterministic reference runtime (AIPReferenceRuntimeTests).
//
// Security: HTTPS is required except on a loopback host (the reference runtime runs on 127.0.0.1),
// matching the spec's rule that `auth: none` is allowed only on loopback. No redirects are followed.

public struct AIPManifest: Equatable, Sendable {
    public let profile: String
    public let authSchemes: [String]
    public let features: [String]
    public let capabilitiesPath: String
    public let objectivesPath: String
}

public enum AIPClientError: Error, Equatable {
    case insecureOrigin
    case badManifest
    case http(Int, String)
    case malformedResponse
    case approvalRefused               // governance refused to approve (above authority / bad hash)
    case timedOut
}

extension AIPClientError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .insecureOrigin: return "The ARC execution origin must use HTTPS."
        case .badManifest: return "That origin is not an AIP 0.1 runtime."
        case .http(401, _), .http(403, _): return "ARC rejected the execution credential."
        case .http(let status, let code): return "ARC execution returned HTTP \(status) (\(code))."
        case .malformedResponse: return "Unexpected response from ARC execution."
        case .approvalRefused: return "The approval was refused: it exceeds the objective's authorized effect."
        case .timedOut: return "ARC execution did not finish in time."
        }
    }
}

public struct NetRunnerAIPClient: Sendable {
    public let origin: URL
    public let token: String?
    private let session: URLSession

    // Fail-closed transport: ephemeral, no cookies/cache, and redirects refused so a 30x can never
    // bounce a credentialed request to a host that was never allowlisted.
    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }
    public static let hardenedSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false; cfg.urlCache = nil; cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg, delegate: NoRedirect(), delegateQueue: nil)
    }()

    public init(origin: URL, token: String? = nil, session: URLSession = NetRunnerAIPClient.hardenedSession) {
        self.origin = origin; self.token = token; self.session = session
    }

    static func isLoopback(_ host: String?) -> Bool {
        guard let h = host?.lowercased() else { return false }
        return h == "127.0.0.1" || h == "localhost" || h == "::1"
    }

    private func url(_ path: String) throws -> URL {
        guard let u = URL(string: path, relativeTo: origin)?.absoluteURL else { throw AIPClientError.malformedResponse }
        let scheme = u.scheme?.lowercased()
        guard scheme == "https" || (scheme == "http" && Self.isLoopback(u.host)) else { throw AIPClientError.insecureOrigin }
        return u
    }

    private func send(_ method: String, _ path: String, body: Data? = nil) async throws -> (Int, [String: Any]) {
        var req = URLRequest(url: try url(path), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.httpMethod = method
        if let body { req.httpBody = body; req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw AIPClientError.malformedResponse }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if !(200...299).contains(http.statusCode) {
            let code = (json["error"] as? [String: Any])?["code"] as? String ?? "http"
            throw AIPClientError.http(http.statusCode, code)
        }
        return (http.statusCode, json)
    }

    public func discover() async throws -> AIPManifest {
        let (_, m) = try await send("GET", "/.well-known/aip.json")
        guard m["protocol"] as? String == "aip", m["version"] as? String == "0.1",
              let runtime = m["runtime"] as? [String: Any], let profile = runtime["profile"] as? String,
              let auth = m["auth"] as? [String: Any], let schemes = auth["schemes"] as? [String],
              let endpoints = m["endpoints"] as? [String: Any],
              let caps = endpoints["capabilities"] as? String, let objs = endpoints["objectives"] as? String
        else { throw AIPClientError.badManifest }
        let features = (m["features"] as? [String]) ?? []
        return AIPManifest(profile: profile, authSchemes: schemes, features: features,
                           capabilitiesPath: caps, objectivesPath: objs)
    }

    public func submit(_ request: NetRunnerAIP.ObjectiveRequest, to manifest: AIPManifest) async throws -> (Int, [String: Any]) {
        try await send("POST", manifest.objectivesPath, body: try request.body())
    }

    public func objective(_ id: String, _ manifest: AIPManifest) async throws -> [String: Any] {
        try await send("GET", manifest.objectivesPath + "/" + id).1
    }

    public func decide(_ id: String, approval: String, _ decision: NetRunnerAIP.ApprovalDecision,
                       _ manifest: AIPManifest) async throws -> [String: Any] {
        try await send("POST", manifest.objectivesPath + "/" + id + "/approvals/" + approval, body: try decision.body()).1
    }

    public func evidence(_ id: String, _ manifest: AIPManifest) async throws -> [[String: Any]] {
        (try await send("GET", manifest.objectivesPath + "/" + id + "/evidence").1["evidence"] as? [[String: Any]]) ?? []
    }

    public func cancel(_ id: String, _ manifest: AIPManifest) async throws -> [String: Any] {
        try await send("POST", manifest.objectivesPath + "/" + id + "/cancel", body: Data("{}".utf8)).1
    }

    public func capabilities(_ manifest: AIPManifest) async throws -> [[String: Any]] {
        (try await send("GET", manifest.capabilitiesPath).1["capabilities"] as? [[String: Any]]) ?? []
    }

    public func artifacts(_ id: String, _ manifest: AIPManifest) async throws -> [[String: Any]] {
        (try await send("GET", manifest.objectivesPath + "/" + id + "/artifacts").1["artifacts"] as? [[String: Any]]) ?? []
    }

    /// The text of one artifact, at most `limit` bytes; nil for a non-text media type. The href must be a
    /// path on this same origin (an absolute URL elsewhere is refused, so the credential never leaves it).
    public func artifactText(_ artifact: [String: Any], limit: Int = 16_384) async throws -> String? {
        let textual = ["text/", "application/json", "application/yaml", "application/xml"]
        guard let media = artifact["media_type"] as? String, textual.contains(where: { media.hasPrefix($0) }),
              let href = artifact["href"] as? String, href.hasPrefix("/"), !href.hasPrefix("//") else { return nil }
        var req = URLRequest(url: try url(href), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        if let token { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw AIPClientError.malformedResponse }
        return String(decoding: data.prefix(limit), as: UTF8.self)
    }

    static let terminalStates: Set<String> = ["verified", "failed", "cancelled", "outcome_unknown"]

    /// Follow an objective already submitted until it is terminal or `maxWait` seconds pass, answering a
    /// pending approval exactly once through `authorize` under R4 (never above `maxEffect`). Returns the
    /// latest objective either way: work on a runtime that keeps going without a client (the native
    /// profile) is simply read again later. Polling backs off from 50 ms to 2 s.
    public func follow(_ id: String, maxEffect: NetRunnerAIP.Effect, authorize: @escaping OwnerApproval,
                       manifest: AIPManifest, maxWait: TimeInterval) async throws -> [String: Any] {
        let deadline = Date().addingTimeInterval(maxWait)
        var decided: Set<String> = []
        var delay: UInt64 = 50_000_000
        while true {
            let o = try await objective(id, manifest)
            guard let state = o["state"] as? String else { throw AIPClientError.malformedResponse }
            if Self.terminalStates.contains(state) { return o }
            if state == "awaiting_approval", let (approvalID, act) = Self.pendingApproval(o), !decided.contains(approvalID) {
                decided.insert(approvalID)
                let granted = await authorize(act)
                switch NetRunnerAIP.decideApproval(act, maxEffect: maxEffect, choice: granted ? .approve : .deny) {
                case .success(let decision): _ = try await decide(id, approval: approvalID, decision, manifest)
                case .failure: throw AIPClientError.approvalRefused
                }
                continue
            }
            if Date() >= deadline { return o }
            try await Task.sleep(nanoseconds: delay)
            delay = min(delay * 2, 2_000_000_000)
        }
    }

    static func pendingApproval(_ o: [String: Any]) -> (String, NetRunnerAIP.ApprovalAction)? {
        guard let blockers = o["blockers"] as? [[String: Any]],
              let blocker = blockers.first(where: { $0["kind"] as? String == "approval" }),
              let approvalID = blocker["approval_id"] as? String,
              let action = blocker["action"] as? [String: Any],
              let cap = action["capability"] as? String,
              let effectRaw = action["effect"] as? String, let effect = NetRunnerAIP.Effect(rawValue: effectRaw),
              let summary = action["summary"] as? String,
              let hash = action["request_hash"] as? String else { return nil }
        return (approvalID, NetRunnerAIP.ApprovalAction(capability: cap, effect: effect, summary: summary, requestHash: hash))
    }

    /// Drive an objective to a terminal state, answering any approval request with the exact request
    /// hash under R4 governance (an action above `maxEffect` is denied, never approved above authority).
    /// Returns the final objective. `pollLimit` bounds polling so a stuck runtime cannot hang forever.
    /// Owner authorization for a pending approval. Called ONLY when the runtime requests approval for a
    /// consequential/destructive action, and handed the EXACT action (capability, effect, summary and
    /// request hash). Returning true authorizes that specific action; R4 (decideApproval) still refuses
    /// anything above the objective's max effect regardless. This is the injection point for a genuine
    /// owner gesture — the client never decides an approval from a stored flag or an agent-supplied Boolean.
    public typealias OwnerApproval = @Sendable (NetRunnerAIP.ApprovalAction) async -> Bool

    public func runToTerminal(_ request: NetRunnerAIP.ObjectiveRequest, authorize: @escaping OwnerApproval,
                              to manifest: AIPManifest, pollLimit: Int = 400) async throws -> [String: Any] {
        let terminal: Set<String> = ["verified", "failed", "cancelled", "outcome_unknown"]
        let (_, submitted) = try await submit(request, to: manifest)
        guard let id = submitted["id"] as? String else { throw AIPClientError.malformedResponse }
        for _ in 0..<pollLimit {
            let o = try await objective(id, manifest)
            guard let state = o["state"] as? String else { throw AIPClientError.malformedResponse }
            if terminal.contains(state) { return o }
            if state == "awaiting_approval",
               let blockers = o["blockers"] as? [[String: Any]],
               let blocker = blockers.first(where: { $0["kind"] as? String == "approval" }),
               let approvalID = blocker["approval_id"] as? String,
               let action = blocker["action"] as? [String: Any],
               let cap = action["capability"] as? String,
               let effectRaw = action["effect"] as? String, let effect = NetRunnerAIP.Effect(rawValue: effectRaw),
               let summary = action["summary"] as? String,
               let hash = action["request_hash"] as? String {
                let act = NetRunnerAIP.ApprovalAction(capability: cap, effect: effect, summary: summary, requestHash: hash)
                // The decision is driven by the owner authorizer, handed this exact action — not a flag.
                let granted = await authorize(act)
                switch NetRunnerAIP.decideApproval(act, maxEffect: request.maxEffect, choice: granted ? .approve : .deny) {
                case .success(let decision): _ = try await decide(id, approval: approvalID, decision, manifest)
                case .failure: throw AIPClientError.approvalRefused
                }
                continue
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw AIPClientError.timedOut
    }

    /// Deterministic convenience for tests and for non-consequential flows (where the runtime never
    /// requests an approval). NOT an owner-authorization path: a consequential/destructive action in
    /// the app must use `authorize:` with a genuine owner gesture, never a constant Boolean.
    public func runToTerminal(_ request: NetRunnerAIP.ObjectiveRequest, approve: Bool,
                              to manifest: AIPManifest, pollLimit: Int = 400) async throws -> [String: Any] {
        try await runToTerminal(request, authorize: { _ in approve }, to: manifest, pollLimit: pollLimit)
    }
}
