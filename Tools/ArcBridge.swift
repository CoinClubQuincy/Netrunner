import CryptoKit
import Foundation
import Security
import SwiftUI

// NetRunner owns this transport adapter. Arc owns the command implementation and policy.
enum ArcBridgeError: LocalizedError {
    case disabled, invalidEndpoint, invalidCredential, storage, unavailable, invalidResponse
    var errorDescription: String? {
        switch self {
        case .disabled: return "Arc is disabled or Stella network isolation is enabled. Local operation is unchanged."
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

// Separate switches for agent web access and legacy remote inference. Both default off.
// Model acquisition and OS-managed file providers are not covered by these switches.
enum NetRunnerNetworkPolicy {
    static let isolationKey = "netrunner.network.isolated"
    static var isolated: Bool { UserDefaults.standard.object(forKey: isolationKey) as? Bool ?? true }
    static let webKey = "netrunner.network.web"
    static let remoteInferenceKey = "netrunner.network.remoteInference"
    static var webAllowed: Bool { !isolated && UserDefaults.standard.bool(forKey: webKey) }
    // Stella inference is strictly on-device; Arc remains an execution-only backend.
    static var remoteInferenceAllowed: Bool { false }
    static var configuredInferenceAllowed: Bool { !isolated && UserDefaults.standard.bool(forKey: remoteInferenceKey) }
    /// Paired-Mac models may be LISTED (an authenticated GET of /v1/models) for a Mac that holds
    /// sealed HPKE credentials. Using one still needs configuredInferenceAllowed (the owner's consent),
    /// and RemoteInferenceService runs such a model only over the sealed channel (no plaintext path).
    /// The legacy plaintext executor stays gated by remoteInferenceAllowed above, which remains false.
    static func gatewayModelsListable(macID: String) -> Bool {
        !isolated && GatewayCredentialVault.load(macID: macID) != nil
    }
    /// A paired-Mac model ("remote::<macID>::<model>") may RUN only with the owner's consent
    /// (configuredInferenceAllowed) and sealed credentials for that Mac. Provider (setup-*) ids never match.
    static func gatewayModelRunnable(_ modelID: String) -> Bool {
        guard configuredInferenceAllowed, let macID = RemoteInferenceService.sealedMacID(for: modelID) else { return false }
        return GatewayCredentialVault.load(macID: macID) != nil
    }
}

enum ArcBridge {
    static let enabledKey = "netrunner.arc.enabled"
    static let endpointKey = "netrunner.arc.endpoint"
    static let tailnetKey = "netrunner.arc.tailnetEndpoint"
    static let routeKey = "netrunner.arc.route"
    /// Optional separate HTTPS origin of ARC's AIP runtime (governed execution). When set, objectives go
    /// there with the execution credential; when empty, they go to the gateway origin as before.
    static let aipEndpointKey = "netrunner.arc.aipEndpoint"
    /// Recent objectives (id -> authorized max effect), so a later status check can answer an approval
    /// under the same R4 ceiling. Ids and effects only; never a credential.
    static let objectivesKey = "netrunner.arc.objectives"
    /// Objective id -> the Intelligence Object that was active when this device submitted it; the
    /// terminal result is recorded there (not wherever the owner happens to be when it finishes).
    static let objectiveObjectsKey = "netrunner.arc.objectiveObjects"
    // IDs here are protocol capabilities, not Arc implementations.
    static let observations = [
        ("system.status", "Arc system status"),
        ("system.inventory", "Arc hardware inventory"),
        ("storage.status", "Arc storage status"),
        ("service.list", "Arc service inventory"),
        ("vm.list", "Arc virtual machine inventory"),
        ("container.list", "Arc container inventory"),
        ("toolchain.status", "Arc toolchain availability"),
        ("security.status", "Arc security service posture"),
        ("backup.status", "Arc backup repository status"),
        ("storage.mounts", "Arc mounted filesystem inventory"),
        ("storage.devices", "Arc storage device inventory"),
        ("package.list", "Arc installed package inventory")
    ]
    /// The ARC gateway token, held by the NetRunner Key Service.
    private static let keySlot = NetRunnerKeySlot(service: "NetRunner.ArcGateway", account: "gateway", access: .whenUnlocked)
    /// The AIP runtime's operator credential, a separate slot: it is sent only to the AIP origin.
    private static let aipKeySlot = NetRunnerKeySlot(service: "NetRunner.ArcAIP", account: "operator", access: .whenUnlocked)

    static func statusURL(_ input: String, path: String = "/v1/status") throws -> URL {
        guard var parts = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/" else { throw ArcBridgeError.invalidEndpoint }
        parts.path = path
        guard let url = parts.url else { throw ArcBridgeError.invalidEndpoint }
        return url
    }

    static func storeCredential(_ token: String) throws {
        guard token.utf8.count >= 32, token.utf8.count <= 4096,
              token.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 }) else {
            throw ArcBridgeError.invalidCredential
        }
        do { try NetRunnerKeyService.shared.store(token, in: keySlot, actor: "arc.bridge") } catch { throw ArcBridgeError.storage }
    }

    static func forgetCredential() throws {
        do { try NetRunnerKeyService.shared.forget(keySlot, actor: "arc.bridge") } catch { throw ArcBridgeError.storage }
    }

    static func storeAIPCredential(_ token: String) throws {
        guard token.utf8.count >= 32, token.utf8.count <= 4096,
              token.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 }) else {
            throw ArcBridgeError.invalidCredential
        }
        do { try NetRunnerKeyService.shared.store(token, in: aipKeySlot, actor: "arc.aip") } catch { throw ArcBridgeError.storage }
    }

    static func forgetAIPCredential() throws {
        do { try NetRunnerKeyService.shared.forget(aipKeySlot, actor: "arc.aip") } catch { throw ArcBridgeError.storage }
    }

    private static func credential() throws -> String {
        guard let token = try? NetRunnerKeyService.shared.revealString(keySlot, actor: "arc.bridge") else {
            throw ArcBridgeError.invalidCredential
        }
        return token
    }

    private static func fetch(_ path: String, endpoint: String, token: String, body: [String: String]? = nil) async throws -> [String: Any] {
        try await StellaAppLock.requireUnlocked()
        guard !NetRunnerNetworkPolicy.isolated, UserDefaults.standard.bool(forKey: enabledKey) else { throw ArcBridgeError.disabled }
        let url = try statusURL(endpoint, path: path)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.httpMethod = body == nil ? "GET" : "POST"
        if let body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 30
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration, delegate: NoArcRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw ArcBridgeError.unavailable }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 256 * 1024 else { throw ArcBridgeError.invalidResponse }
            data.append(byte)
        }
        guard let body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              body["schema"] as? String == "netrunner.arc/v1", body["ok"] as? Bool == true else {
            throw ArcBridgeError.invalidResponse
        }
        return body
    }

    private static func request(_ path: String) async throws -> ([String: Any], String) {
        let defaults = UserDefaults.standard
        guard !NetRunnerNetworkPolicy.isolated, defaults.bool(forKey: enabledKey) else { throw ArcBridgeError.disabled }
        let lan = defaults.string(forKey: endpointKey) ?? ""
        let tail = defaults.string(forKey: tailnetKey) ?? ""
        let mode = defaults.string(forKey: routeKey) ?? "lan"
        let token = try credential()
        switch mode {
        case "lan": return (try await fetch(path, endpoint: lan, token: token), "configured LAN endpoint")
        case "tailnet": return (try await fetch(path, endpoint: tail, token: token), "configured tailnet endpoint")
        case "auto":
            if lan.isEmpty { return (try await fetch(path, endpoint: tail, token: token), "configured tailnet endpoint") }
            do { return (try await fetch(path, endpoint: lan, token: token), "configured LAN endpoint") }
            catch let error as URLError where [.notConnectedToInternet, .cannotConnectToHost, .cannotFindHost,
                                                .dnsLookupFailed, .timedOut, .networkConnectionLost].contains(error.code) {
                // No fallback for TLS, authorization, invalid response or policy failures.
                guard !NetRunnerNetworkPolicy.isolated, defaults.bool(forKey: enabledKey), !tail.isEmpty else { throw error }
                return (try await fetch(path, endpoint: tail, token: token), "configured tailnet endpoint")
            }
        default: throw ArcBridgeError.disabled
        }
    }

    static func observe(_ id: String) async throws -> String {
        guard observations.contains(where: { $0.0 == id }) else { throw ArcBridgeError.invalidResponse }
        try await NetRunnerJournal.shared.record("arc:" + id, outcome: "requested")
        let (body, route) = try await request("/v1/observe/" + id)
        guard body["capability"] as? String == id,
              let result = body["result"] as? [String: Any],
              result["schema"] as? String == "arc.result/v1", result["ok"] as? Bool == true,
              result["command_id"] as? String == id,
              let receipt = result["request_id"] as? String, !receipt.isEmpty else {
            throw ArcBridgeError.invalidResponse
        }
        try await NetRunnerJournal.shared.record("arc:" + id, outcome: "receipt_returned", receipt: receipt)
        let data = try JSONSerialization.data(withJSONObject: body, options: [.prettyPrinted, .sortedKeys])
        let text = String(decoding: data, as: UTF8.self)
        let preview = String(text.prefix(12000))
        return successPayload(result: "Arc observation (\(route)); receipt \(receipt)\n\(preview)" +
            (text.count > preview.count ? "\n[Display truncated]" : ""))
    }

    static func capabilities() async throws -> String {
        let (body, route) = try await request("/v1/capabilities")
        guard let rows = body["capabilities"] as? [[String: Any]] else { throw ArcBridgeError.invalidResponse }
        let ids = rows.compactMap { row -> String? in
            guard row["effect"] as? String == "observe", let id = row["id"] as? String,
                  observations.contains(where: { $0.0 == id }) else { return nil }
            return id
        }
        return successPayload(result: "Advertised observations (\(route)); Arc checks permission on each request: " + ids.joined(separator: ", "))
    }

    /// Governed objective delegation (AIP 0.1) — the Stella->ARC execution path. Builds the spec into
    /// a conformant objective and hands it to ARC's AIP runtime via NetRunnerAIPClient, which answers
    /// approvals with the exact action hash and never approves above spec.maxEffect (R4). Same
    /// fail-closed gating as every other ARC call: unlocked session, network not isolated, ARC
    /// enabled, HTTPS origin, redirects refused, token never leaving this type. When the runtime
    /// requests approval for a consequential/destructive action, it is authorized ONLY by a genuine
    /// owner biometric gesture (Face ID / Touch ID), handed the exact action — never by an agent-supplied
    /// flag. Fail-closed: if biometrics are unavailable or the owner declines, the action is denied and
    /// the objective ends without it. R4 still refuses any action above the objective's max effect.
    static func delegateObjective(_ spec: NetRunnerAIP.ObjectiveSpec) async throws -> String {
        let (client, manifest) = try await aipConnection()
        guard case .success(let request) = NetRunnerAIP.build(spec) else { throw ArcBridgeError.invalidResponse }
        let object = try? await NRIntelligenceObjectCatalogStore.shared.load().activeID
        try await NetRunnerJournal.shared.record("arc:objective", outcome: "requested", receipt: request.clientRequestID)
        let (_, submitted) = try await client.submit(request, to: manifest)
        guard let id = submitted["id"] as? String, validObjectiveID(id) else { throw ArcBridgeError.invalidResponse }
        remember(id, maxEffect: request.maxEffect, object: object)
        try await NetRunnerJournal.shared.record("arc:objective", outcome: "submitted", receipt: id)
        await StellaAgentActivity.shared.submitted(id: id, title: spec.title)
        let latest = try await client.follow(id, maxEffect: request.maxEffect, authorize: ownerApproval,
                                             manifest: manifest, maxWait: 90)
        return try await report(latest, client: client, manifest: manifest)
    }

    /// Read an objective again (the most recent one when `id` is nil), answering a pending approval with
    /// the owner's biometric under the ceiling it was submitted with. An objective this device did not
    /// submit is only read: its approvals are never answered.
    static func objectiveStatus(_ id: String?) async throws -> String {
        let known = rememberedObjectives()
        guard let target = id ?? UserDefaults.standard.string(forKey: objectivesKey + ".last"),
              validObjectiveID(target) else { throw ArcBridgeError.invalidResponse }
        let (client, manifest) = try await aipConnection()
        let latest: [String: Any]
        if let raw = known[target], let ceiling = NetRunnerAIP.Effect(rawValue: raw) {
            latest = try await client.follow(target, maxEffect: ceiling, authorize: ownerApproval,
                                             manifest: manifest, maxWait: 20)
        } else {
            latest = try await client.objective(target, manifest)
        }
        return try await report(latest, client: client, manifest: manifest)
    }

    /// Same fail-closed gating as every ARC call: unlocked session, network not isolated, ARC enabled,
    /// an HTTPS host-only origin, redirects refused. A configured AIP origin uses only its own credential;
    /// the gateway credential is never sent to it.
    private static func aipConnection() async throws -> (NetRunnerAIPClient, AIPManifest) {
        try await StellaAppLock.requireUnlocked()
        let defaults = UserDefaults.standard
        guard !NetRunnerNetworkPolicy.isolated, defaults.bool(forKey: enabledKey) else { throw ArcBridgeError.disabled }
        let client: NetRunnerAIPClient
        let aip = defaults.string(forKey: aipEndpointKey) ?? ""
        if !aip.isEmpty {
            guard let token = try? NetRunnerKeyService.shared.revealString(aipKeySlot, actor: "arc.aip") else {
                throw ArcBridgeError.invalidCredential
            }
            client = NetRunnerAIPClient(origin: try statusURL(aip, path: ""), token: token)
        } else {
            let lan = defaults.string(forKey: endpointKey) ?? ""
            let tail = defaults.string(forKey: tailnetKey) ?? ""
            let endpoint: String
            switch defaults.string(forKey: routeKey) ?? "lan" {
            case "lan": endpoint = lan
            case "tailnet": endpoint = tail
            case "auto": endpoint = lan.isEmpty ? tail : lan
            default: throw ArcBridgeError.disabled
            }
            client = NetRunnerAIPClient(origin: try statusURL(endpoint, path: ""), token: try credential())
        }
        return (client, try await client.discover())
    }

    // Every approval ARC requests is authorized only by a genuine owner biometric gesture, handed the exact
    // action (effect, capability, summary) and bound to its request hash (R4). Fail-closed: no biometrics
    // or the owner declines -> the action is denied.
    private static let ownerApproval: NetRunnerAIPClient.OwnerApproval = { action in
        await StellaAppLock.confirmWithBiometrics(
            "Authorize \(action.effect.rawValue) action on Arc — \(action.capability): \(action.summary)")
    }

    /// "Check ARC connection" for the execution runtime: an authenticated read of its capabilities.
    static func checkExecution() async throws -> String {
        let (client, manifest) = try await aipConnection()
        let caps = try await client.capabilities(manifest)
        let ids = caps.compactMap { $0["id"] as? String }
        guard !ids.isEmpty else { throw ArcBridgeError.invalidResponse }
        return "ARC execution verified (\(manifest.profile) runtime): " + ids.joined(separator: ", ")
    }

    static var executionConfigured: Bool { !(UserDefaults.standard.string(forKey: aipEndpointKey) ?? "").isEmpty }

    static func validObjectiveID(_ id: String) -> Bool {
        (1...80).contains(id.count) && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    private static func rememberedObjectives() -> [String: String] {
        UserDefaults.standard.dictionary(forKey: objectivesKey) as? [String: String] ?? [:]
    }

    private static func remember(_ id: String, maxEffect: NetRunnerAIP.Effect, object: UUID?) {
        var known = rememberedObjectives()
        var objects = UserDefaults.standard.dictionary(forKey: objectiveObjectsKey) as? [String: String] ?? [:]
        if known.count >= 50, let drop = known.keys.sorted().first {
            known.removeValue(forKey: drop)
            objects.removeValue(forKey: drop)
        }
        known[id] = maxEffect.rawValue
        if let object { objects[id] = object.uuidString } else { objects.removeValue(forKey: id) }
        UserDefaults.standard.set(known, forKey: objectivesKey)
        UserDefaults.standard.set(objects, forKey: objectiveObjectsKey)
        UserDefaults.standard.set(id, forKey: objectivesKey + ".last")
    }

    /// Stable Intelligence Object record id for an Arc objective, so a re-read updates one record.
    static func operationRecordID(_ objectiveID: String) -> UUID {
        var b = Array(SHA256.hash(data: Data(("netrunner.arc.objective:" + objectiveID).utf8)).prefix(16))
        b[6] = (b[6] & 0x0F) | 0x50   // version 5-style (name-based)
        b[8] = (b[8] & 0x3F) | 0x80   // RFC 4122 variant
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    /// Records a terminal objective this device submitted in the Intelligence Object that was active at
    /// submission. Objectives from elsewhere, or whose object is gone or archived, are not recorded
    /// anywhere else; the report says so. Returns the line for Stella's report.
    private static func recordInObject(_ id: String, state: String, title: String?, lines: [String]) async -> String {
        let objects = UserDefaults.standard.dictionary(forKey: objectiveObjectsKey) as? [String: String] ?? [:]
        guard let raw = objects[id], let objectID = UUID(uuidString: raw) else {
            return "Not recorded in an Intelligence Object: this device did not submit objective \(id)."
        }
        do {
            guard let ref = try await NRIntelligenceObjectCatalogStore.shared.load().object(objectID), !ref.archived else {
                return "Not recorded: the Intelligence Object active when \(id) was submitted is no longer available."
            }
            try await NRIntelligenceObjectStores.recordOperation(
                in: ref, id: operationRecordID(id), kind: .objective,
                title: "Arc objective \(title ?? id): \(state)", content: lines.joined(separator: "\n"),
                provenance: "arc-aip objective \(id); terminal state, evidence and artifacts read back by this device",
                root: try NRIntelligenceObjectStores.defaultRoot())
            return "Recorded in Intelligence Object \(ref.name)."
        } catch {
            return "Not recorded in an Intelligence Object (the local write failed)."
        }
    }

    private static func report(_ o: [String: Any], client: NetRunnerAIPClient, manifest: AIPManifest) async throws -> String {
        let state = o["state"] as? String ?? "unknown"
        let id = o["id"] as? String ?? ""
        await StellaAgentActivity.shared.observed(id: id, state: state,
                                                  terminal: NetRunnerAIPClient.terminalStates.contains(state))
        var lines = ["Arc objective \(id): \(state) (AIP 0.1, \(manifest.profile) runtime)"]
        if let title = o["title"] as? String { lines.append("Title: " + title) }
        for blocker in (o["blockers"] as? [[String: Any]]) ?? [] {
            lines.append("Blocked (\(blocker["kind"] as? String ?? "?")): " + String((blocker["detail"] as? String ?? "").prefix(1500)))
        }
        let blockers = ((o["blockers"] as? [[String: Any]]) ?? []).map { "\($0["kind"] as? String ?? "?"): \(String(($0["detail"] as? String ?? "").prefix(200)))" }
        if NetRunnerAIPClient.terminalStates.contains(state) {
            try await NetRunnerJournal.shared.record("arc:objective", outcome: state, receipt: id)
            var checks: [(String, String)] = []
            for e in (try? await client.evidence(id, manifest)) ?? [] {
                lines.append("Evidence \(e["acceptance_id"] as? String ?? "?"): \(e["result"] as? String ?? "?") (\(e["method"] as? String ?? "?"))")
                checks.append((e["acceptance_id"] as? String ?? "?", e["result"] as? String ?? "?"))
            }
            await StellaTruthRuntime.shared.arcObjective(id: id, title: o["title"] as? String, state: state, blocked: blockers, evidence: checks)
            var budget = 6000
            for a in ((try? await client.artifacts(id, manifest)) ?? []).prefix(10) {
                lines.append("Artifact \(a["name"] as? String ?? "?") (\(a["media_type"] as? String ?? "?"), \(a["bytes"] as? Int ?? 0) bytes, \(a["sha256"] as? String ?? ""))")
                if budget > 0, let text = try? await client.artifactText(a, limit: budget) {
                    lines.append(text)
                    budget -= text.utf8.count
                }
            }
            lines.append(await recordInObject(id, state: state, title: o["title"] as? String, lines: lines))
        } else {
            await StellaTruthRuntime.shared.arcObjective(id: id, title: o["title"] as? String, state: state, blocked: blockers, evidence: [])
            lines.append("Still in progress on Arc; it continues while this device is away. Ask to check Arc objective \(id) for the result.")
        }
        return successPayload(result: lines.joined(separator: "\n"))
    }

    // A submission is never automatically retried or sent to a second origin.
    // Its durable client ID is recorded before the request.
    private static func jobWrite(_ path: String, body: [String: String]) async throws -> [String: Any] {
        let defaults = UserDefaults.standard
        guard !NetRunnerNetworkPolicy.isolated, defaults.bool(forKey: enabledKey) else { throw ArcBridgeError.disabled }
        let mode = defaults.string(forKey: routeKey) ?? "lan"
        let lan = defaults.string(forKey: endpointKey) ?? ""
        let tail = defaults.string(forKey: tailnetKey) ?? ""
        let endpoint: String
        switch mode {
        case "lan": endpoint = lan
        case "tailnet": endpoint = tail
        case "auto": endpoint = lan.isEmpty ? tail : lan
        default: throw ArcBridgeError.disabled
        }
        return try await fetch(path, endpoint: endpoint, token: credential(), body: body)
    }

    private static func jobResult(_ body: [String: Any], id: String) throws -> String {
        guard let job = body["job"] as? [String: Any],
              let returned = job["id"] as? String, returned.lowercased() == id.lowercased(),
              let capability = job["capability"] as? String, observations.contains(where: { $0.0 == capability }),
              let state = job["state"] as? String,
              ["queued", "running", "succeeded", "failed", "cancelled", "interrupted"].contains(state) else {
            throw ArcBridgeError.invalidResponse
        }
        if state == "succeeded" {
            guard let result = job["result"] as? [String: Any],
                  result["schema"] as? String == "arc.result/v1", result["ok"] as? Bool == true,
                  result["command_id"] as? String == capability,
                  let receipt = result["request_id"] as? String, !receipt.isEmpty else { throw ArcBridgeError.invalidResponse }
        }
        let data = try JSONSerialization.data(withJSONObject: job, options: [.prettyPrinted, .sortedKeys])
        let text = String(decoding: data, as: UTF8.self)
        return successPayload(result: "Arc job \(id): \(state). A queued/running response is not completion.\n" +
                              String(text.prefix(12000)), extras: ["job_id": id, "job_state": state])
    }

    static func submitJob(_ capability: String) async throws -> String {
        guard observations.contains(where: { $0.0 == capability }) else { throw ArcBridgeError.invalidResponse }
        let id = UUID().uuidString.lowercased()
        try await NetRunnerJournal.shared.record("arc-job:" + capability, outcome: "submission_attempt", receipt: id)
        do {
            let body = try await jobWrite("/v1/jobs", body: ["capability": capability, "request_id": id])
            return try jobResult(body, id: id)
        } catch {
            return failurePayload(error: "Submission result unknown or rejected. Check job ID \(id); do not automatically resubmit.")
        }
    }

    static func inspectJob(_ id: String) async throws -> String {
        guard let uuid = UUID(uuidString: id) else { throw ArcBridgeError.invalidResponse }
        let canonical = uuid.uuidString.lowercased()
        let (body, _) = try await request("/v1/jobs/" + canonical)
        return try jobResult(body, id: canonical)
    }

    static func cancelJob(_ id: String) async throws -> String {
        guard let uuid = UUID(uuidString: id) else { throw ArcBridgeError.invalidResponse }
        let canonical = uuid.uuidString.lowercased()
        let body = try await jobWrite("/v1/jobs/cancel", body: ["id": canonical])
        return try jobResult(body, id: canonical)
    }

    struct JobSummary: Decodable, Identifiable {
        let id: String
        let capability: String
        let state: String
        let created: Double
        let updated: Double
    }

    static func recentJobs() async throws -> [JobSummary] {
        let (body, _) = try await request("/v1/jobs")
        guard let rows = body["jobs"] as? [[String: Any]], rows.count <= 50 else { throw ArcBridgeError.invalidResponse }
        let data = try JSONSerialization.data(withJSONObject: rows)
        let results = try JSONDecoder().decode([JobSummary].self, from: data)
        guard results.allSatisfy({ UUID(uuidString: $0.id) != nil &&
            ["queued", "running", "succeeded", "failed", "cancelled", "interrupted"].contains($0.state) &&
            $0.created.isFinite && $0.updated.isFinite }) else { throw ArcBridgeError.invalidResponse }
        return results
    }

    struct JobEvent: Decodable, Identifiable {
        var id: Int64 { seq }
        let seq: Int64
        let job_id: String
        let capability: String
        let state: String
        let recorded: Double
    }
    struct EventBatch: Decodable {
        let feed_id: String
        let reset: Bool
        let more: Bool
        let next_cursor: Int64
        let events: [JobEvent]
    }
    static func jobEvents(after cursor: Int64) async throws -> EventBatch {
        guard cursor >= 0 else { throw ArcBridgeError.invalidResponse }
        let (body, _) = try await request("/v1/events/" + String(cursor))
        let data = try JSONSerialization.data(withJSONObject: body)
        let batch = try JSONDecoder().decode(EventBatch.self, from: data)
        guard UUID(uuidString: batch.feed_id) != nil, batch.events.count <= 64,
              batch.next_cursor >= 0,
              batch.events.allSatisfy({ event in
                  event.seq > 0 && UUID(uuidString: event.job_id) != nil &&
                  observations.contains(where: { $0.0 == event.capability }) &&
                  ["queued", "running", "succeeded", "failed", "cancelled", "interrupted"].contains(event.state) &&
                  event.recorded.isFinite
              }),
              zip(batch.events, batch.events.dropFirst()).allSatisfy({ $0.0.seq < $0.1.seq }),
              batch.events.last.map({ $0.seq == batch.next_cursor }) ?? true,
              !batch.more || !batch.events.isEmpty,
              batch.reset || (batch.next_cursor >= cursor && batch.events.allSatisfy { $0.seq > cursor })
              else { throw ArcBridgeError.invalidResponse }
        return batch
    }

    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "arc-job-list", description: "List recent Arc observation job IDs and lifecycle states.",
            parameters: "{}", isParameterless: true, skipFollowUp: true, execute: { _ in
                let rows = try await recentJobs()
                return successPayload(result: rows.map { $0.id + " " + $0.capability + " " + $0.state }.joined(separator: "\n"))
            }))
        registry.register(RegisteredTool(name: "arc-job-submit", description: "Queue one advertised read-only Arc observation.",
            parameters: "capability: exact observation ID", requiredParameters: ["capability"], skipFollowUp: true, execute: { args in
                guard let id = args["capability"] as? String, args.count == 1 else { throw ArcBridgeError.invalidResponse }
                return try await submitJob(id)
            }))
        registry.register(RegisteredTool(name: "arc-job-status", description: "Read an existing Arc observation job and its result.",
            parameters: "id: job UUID", requiredParameters: ["id"], skipFollowUp: true, execute: { args in
                guard let id = args["id"] as? String, args.count == 1 else { throw ArcBridgeError.invalidResponse }
                return try await inspectJob(id)
            }))
        registry.register(RegisteredTool(name: "arc-job-cancel", description: "Request cancellation of a queued observation job; running jobs are not interrupted.",
            parameters: "id: job UUID", requiredParameters: ["id"], skipFollowUp: true, execute: { args in
                guard let id = args["id"] as? String, args.count == 1 else { throw ArcBridgeError.invalidResponse }
                return try await cancelJob(id)
            }))
        for (id, label) in observations {
            registry.register(RegisteredTool(
                name: "arc-" + id.replacingOccurrences(of: ".", with: "-"),
                description: "Read " + label + " from the explicitly enabled Arc gateway.",
                parameters: "{}", isParameterless: true, skipFollowUp: true,
                execute: { args in
                    guard args.isEmpty else { throw ArcBridgeError.invalidResponse }
                    return try await observe(id)
                }
            ))
        }
        registry.register(RegisteredTool(name: "arc-capabilities", description: "List advertised read-only Arc capabilities.",
            parameters: "{}", isParameterless: true, skipFollowUp: true, execute: { args in
                guard args.isEmpty else { throw ArcBridgeError.invalidResponse }
                return try await capabilities()
            }))
    }
}

struct ArcBridgeSettings: View {
    var showConnectionCheck = false
    @AppStorage(ArcBridge.enabledKey) private var enabled = false
    @AppStorage(ArcBridge.endpointKey) private var savedEndpoint = ""
    @AppStorage(ArcBridge.tailnetKey) private var savedTailnet = ""
    @AppStorage(ArcBridge.routeKey) private var route = "lan"
    @AppStorage(ArcBridge.aipEndpointKey) private var savedAIP = ""
    @State private var endpoint = ""
    @State private var tailnet = ""
    @State private var token = ""
    @State private var aip = ""
    @State private var aipToken = ""
    @State private var message = ""
    @State private var connectionCheck: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("NetRunner / Arc").font(.headline)
            Text("Remote execution is separate from Mac model inference. Disabled by default.")
                .font(.caption)
            Toggle("Allow read-only Arc requests", isOn: $enabled)
            Picker("Route", selection: $route) {
                Text("LAN").tag("lan")
                Text("Tailnet").tag("tailnet")
                Text("Auto (LAN first)").tag("auto")
            }
            NRSpokenField("LAN HTTPS origin", text: $endpoint, exact: true)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            NRSpokenField("Tailnet HTTPS origin", text: $tailnet, exact: true)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Text("Configure only trusted endpoints for the same Arc gateway. Auto may use either origin.").font(.caption)
            NetRunnerCredentialInput(title: "Gateway credential", value: $token)
            NRSpokenField("Execution (AIP) HTTPS origin, optional", text: $aip, exact: true)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            NetRunnerCredentialInput(title: "Execution credential", value: $aipToken)
            Text("Governed objectives go to the execution origin with its own credential; the gateway credential is never sent there.")
                .font(.caption)
            Button("Save Arc connection") {
                enabled = false
                do {
                    if !endpoint.isEmpty { _ = try ArcBridge.statusURL(endpoint) }
                    if !tailnet.isEmpty { _ = try ArcBridge.statusURL(tailnet) }
                    if !aip.isEmpty { _ = try ArcBridge.statusURL(aip) }
                    guard !endpoint.isEmpty || !tailnet.isEmpty || !aip.isEmpty else { throw ArcBridgeError.invalidEndpoint }
                    if (endpoint != savedEndpoint || tailnet != savedTailnet) && token.isEmpty {
                        throw ArcBridgeError.invalidCredential
                    }
                    if !aip.isEmpty && aip != savedAIP && aipToken.isEmpty { throw ArcBridgeError.invalidCredential }
                    if !token.isEmpty { try ArcBridge.storeCredential(token) }
                    if !aipToken.isEmpty { try ArcBridge.storeAIPCredential(aipToken) }
                    if aip.isEmpty && !savedAIP.isEmpty { try ArcBridge.forgetAIPCredential() }
                    savedEndpoint = endpoint
                    savedTailnet = tailnet
                    savedAIP = aip
                    token = ""
                    aipToken = ""
                    message = "Saved. Enable Arc to allow read-only requests."
                } catch {
                    message = error.localizedDescription
                }
            }
            Button("Forget Arc connection", role: .destructive) {
                enabled = false
                do {
                    try ArcBridge.forgetCredential()
                    try ArcBridge.forgetAIPCredential()
                    savedEndpoint = ""
                    savedTailnet = ""
                    savedAIP = ""
                    endpoint = ""
                    tailnet = ""
                    aip = ""
                    token = ""
                    aipToken = ""
                    message = "Connection forgotten."
                } catch { message = error.localizedDescription }
            }
            if showConnectionCheck {
                Button(connectionCheck == nil ? "Check ARC connection" : "Checking ARC…") {
                    connectionCheck = Task { @MainActor in
                        defer { connectionCheck = nil }
                        do {
                            let ticket = try StellaAppLock.sessionTicket()
                            var verified: [String] = []
                            if !savedEndpoint.isEmpty || !savedTailnet.isEmpty {
                                _ = try await ArcBridge.capabilities()
                                verified.append("ARC verified. The gateway answered a read-only request.")
                            }
                            if ArcBridge.executionConfigured {
                                verified.append(try await ArcBridge.checkExecution())
                            }
                            try Task.checkCancellation()
                            try StellaAppLock.validateTicket(ticket)
                            message = verified.joined(separator: "\n")
                        } catch is CancellationError {
                            return
                        } catch {
                            message = error.localizedDescription
                        }
                    }
                }
                .disabled(connectionCheck != nil || !enabled)
            }
            if !message.isEmpty { Text(message).font(.caption) }
        }
        .onAppear { endpoint = savedEndpoint; tailnet = savedTailnet; aip = savedAIP }
        .onDisappear {
            connectionCheck?.cancel()
            token = ""
            aipToken = ""
        }
    }
}


// Foreground-only polling of job metadata. No new jobs are started automatically.
struct NetRunnerArcJobsView: View {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(ArcBridge.enabledKey) private var enabled = false
    @AppStorage(NetRunnerNetworkPolicy.isolationKey) private var isolated = true
    @State private var polling = false
    @State private var manualRequest: Task<Void, Never>?
    @State private var rows: [ArcBridge.JobSummary] = []
    @State private var detail = ""
    @State private var message = ""

    private var available: Bool { enabled && !isolated }
    private var active: Bool { available && scenePhase == .active }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ARC observation jobs").font(.headline)
            if !available {
                Text("Enable ARC and network connections in Model & ARC Setup.").font(.caption)
            }
            Toggle("Refresh job status every 5 seconds", isOn: $polling).disabled(!active)
            Button("Refresh once") { request(.list) }.disabled(!active || polling || manualRequest != nil)
            ForEach(rows.prefix(20)) { row in
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.capability + " · " + row.state).font(.caption)
                    Text(row.id).font(.caption2).textSelection(.enabled)
                    Button("Read result") { request(.result(row.id)) }
                        .disabled(!active || manualRequest != nil)
                }
            }
            if !message.isEmpty { Text(message).font(.caption) }
            if !detail.isEmpty { Text(detail).font(.caption).textSelection(.enabled) }
        }
        .task(id: polling && active) {
            guard polling && active else { return }
            while !Task.isCancelled && polling && active {
                if manualRequest == nil { await fetch(.list) }
                do { try await Task.sleep(nanoseconds: 5_000_000_000) }
                catch { return }
            }
        }
        .onDisappear {
            polling = false
            manualRequest?.cancel()
        }
        .onChange(of: active) { _, isActive in
            if !isActive { manualRequest?.cancel() }
        }
        .onChange(of: available) { _, allowed in
            if !allowed { polling = false; rows = []; detail = ""; message = "" }
        }
    }

    private enum Read {
        case list
        case result(String)
    }

    private func request(_ read: Read) {
        guard active, manualRequest == nil else { return }
        manualRequest = Task { @MainActor in
            defer { manualRequest = nil }
            await fetch(read)
        }
    }

    private func fetch(_ read: Read) async {
        guard active else { return }
        do {
            let ticket = try StellaAppLock.sessionTicket()
            switch read {
            case .list:
                let recent = try await ArcBridge.recentJobs()
                try Task.checkCancellation()
                try StellaAppLock.validateTicket(ticket)
                if active {
                    rows = recent
                    message = recent.isEmpty ? "ARC returned no observation jobs." : ""
                }
            case .result(let id):
                let result = try await ArcBridge.inspectJob(id)
                try Task.checkCancellation()
                try StellaAppLock.validateTicket(ticket)
                if active {
                    detail = result
                    message = ""
                }
            }
        } catch {
            if !Task.isCancelled && active { message = error.localizedDescription }
        }
    }
}


// Cursor-based foreground lifecycle feed. This is metadata, not raw command logs.
struct NetRunnerArcEventView: View {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(ArcBridge.enabledKey) private var enabled = false
    @AppStorage(NetRunnerNetworkPolicy.isolationKey) private var isolated = true
    @State private var watching = false
    @State private var cursor: Int64 = 0
    @State private var feedID: String?
    @State private var rows: [ArcBridge.JobEvent] = []
    @State private var message = ""

    private var available: Bool { enabled && !isolated }
    private var active: Bool { available && scenePhase == .active }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Arc lifecycle evidence").font(.headline)
            Text("Foreground-only incremental status events; not terminal output.").font(.caption)
            Toggle("Watch job transitions", isOn: $watching).disabled(!active)
            Button("Reset event view") {
                watching = false
                rows = []
                cursor = 0
                feedID = nil
                message = "View reset. Server history remains unchanged."
            }
            ForEach(rows.suffix(30).reversed()) { row in
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.capability + " · " + row.state).font(.caption)
                    Text(row.job_id).font(.caption2).textSelection(.enabled)
                    Text(Date(timeIntervalSince1970: row.recorded).formatted()).font(.caption2)
                }
            }
            if !message.isEmpty { Text(message).font(.caption) }
        }
        .task(id: watching && active) {
            guard watching && active else { return }
            while !Task.isCancelled && watching && active {
                do {
                    let ticket = try StellaAppLock.sessionTicket()
                    let batch = try await ArcBridge.jobEvents(after: cursor)
                    try Task.checkCancellation()
                    try StellaAppLock.validateTicket(ticket)
                    guard active && watching else { return }
                    if let old = feedID, old != batch.feed_id {
                        rows = []
                        cursor = 0
                        feedID = batch.feed_id
                        message = "Gateway event identity changed. Reloading retained history."
                        try await Task.sleep(nanoseconds: 1_000_000_000)
                        continue
                    }
                    if batch.reset {
                        rows = []
                        message = "Previous cursor expired or reset; earlier history may be unavailable."
                    } else if !batch.events.isEmpty { message = "" }
                    feedID = batch.feed_id
                    rows = Array((rows + batch.events).suffix(100))
                    cursor = batch.next_cursor
                    try await Task.sleep(nanoseconds: batch.more ? 1_000_000_000 : 4_000_000_000)
                } catch is CancellationError { return }
                  catch {
                    if !Task.isCancelled {
                        message = "Event feed unavailable: " + error.localizedDescription
                        watching = false
                    }
                    return
                }
            }
        }
        .onDisappear { watching = false }
        .onChange(of: available) { _, allowed in
            if !allowed { watching = false; rows = []; cursor = 0; feedID = nil; message = "" }
        }
    }
}
