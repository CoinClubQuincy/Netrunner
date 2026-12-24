import Foundation
import CryptoKit

// MARK: - Sealed gateway (pillar 5 · HPKE call-site migration, server side)
//
// Implements the Mac companion half of Docs/NETRUNNER_TRANSPORT_INTEGRATION.md:
//   * POST /pair/start  + POST /pair/finish — commitment pairing, mirroring GatewayPairing.
//   * POST /v1/sealed    — opens an HPKE envelope with GatewayChannel.open, routes the inner
//                          request, and seals the reply as GatewayChannel frames.
//
// Deliberately decoupled from NWConnection so the whole crypto + routing path is unit-testable
// in-process (MacGateway/Tests/.../SealedGatewayTests): a test seals a request with the client
// primitives, drives SealedChannelService, and opens the framed reply — no socket, no device.
//
// Fail-closed: a request that cannot be opened for a known, unexpired device never routes.
// There is no token or plaintext fallback here; the legacy Bearer path (step 8) is retired
// separately only once every device for a Mac is re-paired.
//
// Physical acceptance (device <-> Mac over /v1/sealed, comparison-code approval on the Mac,
// re-pair recovery, revocation) is hardware-interactive and remains outstanding per the spec;
// it must not be claimed verified from these in-process tests.

// MARK: Persisted device identity (public keys — not secret)

struct SealedDeviceRecord: Codable, Equatable, Sendable {
    let deviceID: String
    let name: String
    var publicKeyB64: String   // P-256 key-agreement public key, x963 base64
    let pairedAt: Date
    var expiresAt: Date

    func publicKey() throws -> P256.KeyAgreement.PublicKey {
        try GatewayChannel.publicKey(publicKeyB64)
    }
}

/// UserDefaults-backed store of paired device public keys, keyed per Mac. Public keys are not
/// secret, so this never touches the Keychain (no access prompt at login). Kept separate from the
/// legacy Bearer `PairedDevice` store so adding the sealed path cannot disturb the working path.
final class SealedDeviceStore: @unchecked Sendable {
    private let macID: String
    private let defaults: UserDefaults
    private let lock = NSLock()
    /// Developer mode: records live only in this process (nil = persisted in `defaults`).
    private var memory: [String: SealedDeviceRecord]?

    init(macID: String, defaults: UserDefaults = .standard, inMemory: Bool = false) {
        self.macID = macID
        self.defaults = defaults
        self.memory = inMemory ? [:] : nil
    }

    private var key: String { "PhoneClaw.gateway.sealedDevices.\(macID)" }

    private func loadLocked() -> [String: SealedDeviceRecord] {
        if let memory { return memory }
        guard let data = defaults.data(forKey: key),
              let map = try? JSONDecoder().decode([String: SealedDeviceRecord].self, from: data) else { return [:] }
        return map
    }

    private func saveLocked(_ map: [String: SealedDeviceRecord]) {
        if memory != nil { memory = map; return }
        if let data = try? JSONEncoder().encode(map) { defaults.set(data, forKey: key) }
    }

    func record(for deviceID: String) -> SealedDeviceRecord? {
        lock.lock(); defer { lock.unlock() }
        return loadLocked()[deviceID]
    }

    func upsert(_ record: SealedDeviceRecord) {
        lock.lock(); defer { lock.unlock() }
        var map = loadLocked(); map[record.deviceID] = record; saveLocked(map)
    }

    @discardableResult
    func remove(deviceID: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var map = loadLocked()
        guard map.removeValue(forKey: deviceID) != nil else { return false }
        saveLocked(map); return true
    }

    func all() -> [SealedDeviceRecord] {
        lock.lock(); defer { lock.unlock() }
        return Array(loadLocked().values)
    }
}

// MARK: Mac long-term identity key

enum MacIdentityKey {
    private static let service = "ai.phoneclaw.gateway.macIdentity"

    enum LoadError: Error, Equatable {
        /// An identity exists but could not be read (Keychain prompt declined or timed out, Keychain
        /// locked, sealing key unavailable) or decoded. Never replaced: a new key would silently
        /// break every pairing. The request fails and the next one tries again.
        case unavailable
        /// A first identity could not be stored, so it is not used.
        case notStored
    }

    /// Load the Mac's long-term P-256 key-agreement private key. A key is created and persisted only
    /// when none exists at all. Held by the NetRunner Key Service (Secure Enclave-sealed where available).
    static func load(macID: String, keys: NetRunnerKeyService = .shared) throws -> P256.KeyAgreement.PrivateKey {
        let slot = NetRunnerKeySlot(service: service, account: macID, access: .afterFirstUnlock)
        let stored: String?
        do { stored = try keys.revealString(slot, actor: "gateway.identity") } catch { throw LoadError.unavailable }
        if let stored {
            guard let raw = Data(base64Encoded: stored),
                  let key = try? P256.KeyAgreement.PrivateKey(rawRepresentation: raw) else { throw LoadError.unavailable }
            return key
        }
        guard !keys.contains(slot) else { throw LoadError.unavailable }
        let key = P256.KeyAgreement.PrivateKey()
        do {
            try keys.store(key.rawRepresentation.base64EncodedString(), in: slot, actor: "gateway.identity")
        } catch { throw LoadError.notStored }
        return key
    }
}

// MARK: Sealed channel service

final class SealedChannelService: @unchecked Sendable {
    enum ServiceError: Error, Equatable {
        case unknownDevice        // -> outer 401 (re-pair)
        case credentialsExpired   // -> outer 426 (re-pair)
        case notAuthenticated     // -> outer 401 (re-pair) — open failed / wrong key
        case replayed             // -> outer 400
        case malformed            // -> outer 400
        case unknownPairing       // -> /pair/finish 410
        case commitmentMismatch   // -> /pair/finish 400
        case declined             // -> /pair/finish 403
    }

    private struct PendingPairing {
        let name: String
        let commitment: String
        let macNonce: Data
        let createdAt: Date
    }

    let macID: String
    private let macKey: P256.KeyAgreement.PrivateKey
    let store: SealedDeviceStore
    private let providers: [GatewayProvider]
    private let defaultProviderID: String
    /// Owner approval during pairing: shown the device name and the 6-digit comparison code; the
    /// owner approves only when the code matches what the phone shows. nil = auto-approve (CLI/test).
    private let approve: (@Sendable (_ name: String, _ code: String) async -> Bool)?
    private let replay = GatewayChannel.ReplayGuard()
    private let pairingTTL: TimeInterval = 150
    /// Current time, injectable for tests. An approval decided after the pairing window is refused.
    private let clock: @Sendable () -> Date

    private let lock = NSLock()
    private var pending: [String: PendingPairing] = [:]
    // Biometric Mac-unlock (NetRunnerMacUnlock, server half). The blob store and actuator are
    // injectable so the route is unit-testable; the seen-nonce set (guarded by `lock`) enforces
    // single-use across requests for this service instance.
    private let unlockBlobStore: UnlockBlobStore
    private let unlockActuator: MacUnlockActuator
    private var seenUnlockNonces: Set<String> = []
    // Reach remote control. Grants (deviceIDs with an active owner-authorized control grant) and the
    // injected actuator/approver are all behind the gate; both are injectable for tests.
    private let controlActuator: ReachControlActuator
    private let controlApprove: (@Sendable (_ name: String) async -> Bool)?
    private var controlGrants: Set<String> = []
    // Reach screen stream: the Mac's display/thermal caps. A device's requested profile is clamped
    // to these; the Mac never upscales beyond them. Injectable for tests.
    private let screenCaps: ScreenStreamParameters.Caps
    // ACP: the local agent host (spawns the owner's agent CLI). nil = no agent configured (503).
    private let acpHost: ACPAgentHost?
    /// Issues the bearer session a paired device uses for the Mac's /v1 routes, delivered only inside
    /// the sealed channel (never plain JSON). The device already passed the owner-approved code
    /// comparison, so this replaces the second "Finish connecting" approval. nil = route unavailable.
    var issueSession: (@Sendable (_ deviceName: String) -> String?)?
    /// The MCP tool surface (GatewayToolSurface). nil = this gateway offers no tools (503); the
    /// surface itself ships off until the owner turns it on at the Mac.
    var toolSurface: GatewayToolSurface?

    init(macID: String,
         providers: [GatewayProvider],
         defaultProviderID: String,
         macKey: P256.KeyAgreement.PrivateKey,
         store: SealedDeviceStore? = nil,
         approve: (@Sendable (_ name: String, _ code: String) async -> Bool)? = nil,
         unlockBlobStore: UnlockBlobStore? = nil,
         unlockActuator: MacUnlockActuator? = nil,
         controlActuator: ReachControlActuator? = nil,
         controlApprove: (@Sendable (_ name: String) async -> Bool)? = nil,
         screenCaps: ScreenStreamParameters.Caps = .init(maxFps: 30, maxBitrateKbps: 8000, maxDimension: 1920),
         acpHost: ACPAgentHost? = nil,
         clock: @escaping @Sendable () -> Date = { Date() }) {
        self.clock = clock
        self.macID = macID
        self.providers = providers
        self.defaultProviderID = defaultProviderID
        self.macKey = macKey
        self.store = store ?? SealedDeviceStore(macID: macID)
        self.approve = approve
        self.unlockBlobStore = unlockBlobStore ?? KeychainUnlockBlobStore(macID: macID)
        self.unlockActuator = unlockActuator ?? UnavailableUnlockActuator()
        self.controlActuator = controlActuator ?? UnavailableReachActuator()
        self.controlApprove = controlApprove
        self.screenCaps = screenCaps
        self.acpHost = acpHost
    }

    var macPublicKeyEncoded: String { GatewayChannel.encode(macKey.publicKey) }

    // MARK: Pairing

    /// POST /pair/start — the phone commits to its key before it learns the Mac's.
    func startPairing(name: String, commitment: String, now: Date = Date()) -> (pairingID: String, macNonceB64: String) {
        let pairingID = UUID().uuidString
        let macNonce = GatewayChannel.randomBytes(16)
        lock.lock()
        pending = pending.filter { now.timeIntervalSince($0.value.createdAt) <= pairingTTL }
        pending[pairingID] = PendingPairing(name: name, commitment: commitment, macNonce: macNonce, createdAt: now)
        lock.unlock()
        return (pairingID, macNonce.base64EncodedString())
    }

    /// POST /pair/finish — the phone reveals its key+nonce; the Mac verifies the commitment, shows
    /// the comparison code for owner approval, then stores the device's public key.
    func finishPairing(pairingID: String, devicePublicKeyB64: String, deviceNonceB64: String,
                       now: Date = Date()) async throws -> (deviceID: String, expiresAt: Date) {
        lock.lock()
        let session = pending[pairingID]
        lock.unlock()
        guard let session, now.timeIntervalSince(session.createdAt) <= pairingTTL else {
            throw ServiceError.unknownPairing
        }
        guard let deviceNonce = Data(base64Encoded: deviceNonceB64),
              let deviceRaw = Data(base64Encoded: devicePublicKeyB64), deviceRaw.count == 65,
              let devicePublicKey = try? P256.KeyAgreement.PublicKey(x963Representation: deviceRaw) else {
            throw ServiceError.malformed
        }
        // The commitment binds the device's key+nonce to a value sent before it saw the Mac's nonce.
        let expected = GatewayChannel.commitment(devicePublicKey: deviceRaw, deviceNonce: deviceNonce)
        guard constantTimeEquals(expected, session.commitment) else { throw ServiceError.commitmentMismatch }

        let code = GatewayChannel.comparisonCode(macID: macID, macPublicKey: macKey.publicKey.x963Representation,
                                                 devicePublicKey: deviceRaw, deviceNonce: deviceNonce,
                                                 macNonce: session.macNonce)
        // No approver wired = no owner to ask = no pairing (fail closed; tests pass one explicitly).
        let approved = await (approve?(session.name, code) ?? false)
        lock.lock(); pending[pairingID] = nil; lock.unlock()
        guard approved else { throw ServiceError.declined }
        // The phone stops waiting when the window closes. A late "Allow" must not store a device key
        // nobody is waiting to receive credentials for (an orphan trusted key).
        guard clock().timeIntervalSince(session.createdAt) <= pairingTTL else { throw ServiceError.unknownPairing }

        let deviceID = "device-\(UUID().uuidString)"
        let expiresAt = now.addingTimeInterval(GatewayChannel.credentialLifetime)
        store.upsert(SealedDeviceRecord(deviceID: deviceID, name: session.name,
                                        publicKeyB64: GatewayChannel.encode(devicePublicKey),
                                        pairedAt: now, expiresAt: expiresAt))
        return (deviceID, expiresAt)
    }

    // MARK: Sealed requests

    /// Open a sealed request for a known, unexpired device. Throws a typed error the I/O layer
    /// maps to an unsealed outer status (so the phone knows to re-pair) — never routes on failure.
    func open(deviceID: String, wire: Data, now: Date = Date()) throws -> (opened: GatewayChannel.Opened, record: SealedDeviceRecord) {
        guard !deviceID.isEmpty, let record = store.record(for: deviceID) else { throw ServiceError.unknownDevice }
        guard now <= record.expiresAt.addingTimeInterval(GatewayChannel.rotationGrace) else {
            throw ServiceError.credentialsExpired
        }
        let devicePublicKey: P256.KeyAgreement.PublicKey
        do { devicePublicKey = try record.publicKey() } catch { throw ServiceError.malformed }
        let opened: GatewayChannel.Opened
        do {
            opened = try GatewayChannel.open(wire, macKey: macKey, deviceKey: devicePublicKey,
                                             macID: macID, deviceID: deviceID)
        } catch { throw ServiceError.notAuthenticated }
        do { try replay.admit(opened, now: now) } catch { throw ServiceError.replayed }
        return (opened, record)
    }

    /// Route an opened request and emit the reply as sealed GatewayChannel frames. `emit` receives
    /// each already-sealed frame in order (the I/O layer writes it to the socket; a test collects
    /// and opens it). The first frame is always the ResponseHead.
    func respond(to opened: GatewayChannel.Opened, record: SealedDeviceRecord,
                 emit: (Data) throws -> Void) async throws {
        var sealer = GatewayChannel.FrameSealer(key: opened.responseKey)
        let env = opened.envelope

        func head(_ status: Int, _ contentType: String) throws {
            let data = try JSONEncoder().encode(GatewayChannel.ResponseHead(status: status, contentType: contentType))
            try emit(try sealer.seal(data))
        }
        func jsonReply(_ status: Int, _ object: Any) throws {
            try head(status, "application/json")
            try emit(try sealer.seal(jsonData(object), final: true))
        }

        switch (env.method, env.path) {
        case ("GET", "/v1/hello"):
            try jsonReply(200, ["mac_id": macID, "device_id": record.deviceID,
                                "expires_at": record.expiresAt.timeIntervalSince1970])

        case ("GET", "/v1/models"):
            var items: [[String: Any]] = []
            for p in providers {
                for model in await p.listModelInfo() {
                    var item: [String: Any] = ["id": "\(p.id)/\(model.id)", "object": "model", "owned_by": p.id]
                    if let dn = model.displayName, !dn.isEmpty { item["display_name"] = dn }
                    if let agent = model.agent { item["netrunner_agent"] = agent.json }
                    items.append(item)
                }
            }
            try jsonReply(200, ["object": "list", "data": items])

        case ("POST", "/v1/model/prepare"):
            let requested = env.body.flatMap { GatewayBody.model($0) } ?? ""
            let (providerID, bare) = routeModel(requested)
            guard let provider = providers.first(where: { $0.id == providerID }) else {
                try jsonReply(404, ["error": "Unknown provider"]); return
            }
            guard !bare.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                try jsonReply(400, ["error": "Missing model"]); return
            }
            do {
                let r = try await provider.prepare(model: bare)
                try jsonReply(200, ["ok": true, "provider": providerID, "model": bare,
                                    "status": r.status, "loaded": r.loaded, "detail": r.detail ?? ""])
            } catch {
                try jsonReply(502, ["error": "Provider \(providerID) prepare error"])
            }

        case ("POST", "/v1/chat/completions"):
            let requested = env.body.flatMap { GatewayBody.model($0) } ?? ""
            let (providerID, bare) = routeModel(requested)
            guard let provider = providers.first(where: { $0.id == providerID }) else {
                try jsonReply(404, ["error": "Unknown provider"]); return
            }
            guard !bare.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                try jsonReply(400, ["error": "Missing model"]); return
            }
            let health = await provider.health()
            guard health.reachable else {
                try jsonReply(502, ["error": "Provider \(providerID) unavailable"]); return
            }
            if !health.models.isEmpty, !health.models.contains(bare) {
                try jsonReply(404, ["error": "Model \(bare) not found"]); return
            }
            try head(200, "text/event-stream")
            let body = env.body.map { GatewayBody.rewriteModel($0, to: bare) } ?? Data()
            // Bridge the provider's @Sendable yield to this non-escaping context via an AsyncStream
            // (its continuation is Sendable), so streaming is preserved without capturing `emit`.
            let (lines, continuation) = AsyncStream<String>.makeStream()
            let pid = providerID
            Task { [weak self] in
                do {
                    try await provider.chat(model: bare, body: body, yield: { line in continuation.yield(line) })
                } catch {
                    let payload: [String: Any] = ["choices": [["delta": ["content": "\nProvider \(pid) error"]]]]
                    let encoded = self?.jsonString(payload) ?? "{}"
                    continuation.yield("data: \(encoded)\n\n")
                }
                continuation.finish()
            }
            for await line in lines {
                try emit(try sealer.seal(Data(line.utf8)))
            }
            try emit(try sealer.seal(Data(), final: true))

        case ("POST", "/v1/device/rotate"):
            guard let body = env.body,
                  let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let newKeyB64 = obj["device_public_key"] as? String,
                  (try? GatewayChannel.publicKey(newKeyB64)) != nil else {
                try jsonReply(400, ["error": "Missing device_public_key"]); return
            }
            var updated = record
            updated.publicKeyB64 = newKeyB64
            updated.expiresAt = Date().addingTimeInterval(GatewayChannel.credentialLifetime)
            store.upsert(updated)
            try jsonReply(200, ["expires_at": updated.expiresAt.timeIntervalSince1970])

        case ("POST", "/v1/session/issue"):
            guard let issue = issueSession, let token = issue(record.name) else {
                try jsonReply(503, ["error": "Session issuance unavailable"]); return
            }
            try jsonReply(200, ["token": token])

        case ("POST", "/v1/mcp"):
            // MCP (JSON-RPC) on the sealed channel. A gated call answers "approval_required" and
            // changes nothing; approval is the separate route below, never a tool.
            guard let surface = toolSurface else { try jsonReply(503, ["error": "agent_tools_unavailable"]); return }
            if let reply = await surface.handle(env.body, device: record) {
                try jsonReply(200, reply)
            } else {
                try head(202, "application/json")
                try emit(try sealer.seal(Data(), final: true))
            }

        case ("POST", "/v1/mcp/approve"):
            guard let surface = toolSurface else { try jsonReply(503, ["error": "agent_tools_unavailable"]); return }
            let (status, body) = await surface.approve(env.body, device: record)
            try jsonReply(status, body)

        case ("POST", "/v1/mcp/decline"):
            guard let surface = toolSurface else { try jsonReply(503, ["error": "agent_tools_unavailable"]); return }
            let (status, body) = surface.decline(env.body, device: record)
            try jsonReply(status, body)

        case ("POST", "/v1/mcp/stop"):
            guard let surface = toolSurface else { try jsonReply(503, ["error": "agent_tools_unavailable"]); return }
            try jsonReply(200, surface.stop(device: record))

        case ("GET", "/v1/mcp/status"):
            guard let surface = toolSurface else { try jsonReply(503, ["error": "agent_tools_unavailable"]); return }
            try jsonReply(200, surface.status(device: record))

        case ("POST", "/v1/device/revoke"):
            // Revoking a device ends anything it started and everything waiting for it.
            _ = toolSurface?.stop(device: record)
            store.remove(deviceID: record.deviceID)
            unlockBlobStore.remove(deviceID: record.deviceID)
            lock.lock(); controlGrants.remove(record.deviceID); lock.unlock()
            try jsonReply(200, ["ok": true])

        case ("POST", "/v1/control/grant"):
            // Establish an owner-authorized control grant. Approval is a strong, owner-interactive
            // factor on the Mac (never voice, never screen content). No approver wired = denied:
            // control is never granted without an owner-interactive approval (fail closed).
            let approved = await (controlApprove?(record.name) ?? false)
            guard approved else { try jsonReply(403, ["error": "declined"]); return }
            lock.lock(); controlGrants.insert(record.deviceID); lock.unlock()
            try jsonReply(200, ["ok": true])

        case ("POST", "/v1/control/stop"):
            lock.lock(); controlGrants.remove(record.deviceID); lock.unlock()
            try jsonReply(200, ["ok": true])

        case ("POST", "/v1/screen/start"):
            // Screen observation is free (gate: observe is always allowed). Negotiate stream params:
            // clamp the device's request to the Mac's display/thermal caps — never upscale beyond them.
            let req = (env.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
            func intOf(_ key: String, _ fallback: Int) -> Int {
                if let i = req[key] as? Int { return i }
                if let d = req[key] as? Double { return Int(d) }
                return fallback
            }
            let requested = ScreenStreamParameters(fps: intOf("fps", screenCaps.maxFps),
                                                   bitrateKbps: intOf("bitrate_kbps", screenCaps.maxBitrateKbps),
                                                   maxDimension: intOf("max_dimension", screenCaps.maxDimension))
            let granted = requested.clamped(to: screenCaps)
            try jsonReply(200, ["fps": granted.fps, "bitrate_kbps": granted.bitrateKbps,
                                "max_dimension": granted.maxDimension])

        case ("POST", "/v1/screen/stop"):
            try jsonReply(200, ["ok": true])

        case ("POST", "/v1/acp/prompt"):
            // Run one ACP turn on the local agent. Fail closed if no agent host is configured.
            guard let host = acpHost else { try jsonReply(503, ["error": "no_agent_host"]); return }
            let body = (env.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
            guard let text = body["text"] as? String, !text.isEmpty else {
                try jsonReply(400, ["error": "missing text"]); return
            }
            let viaVoice = (body["via_voice"] as? Bool) ?? false
            do {
                // A single sealed request has no back-channel to authorize a consequential tool, so
                // the client denies them (fail closed); non-consequential tools are gate-allowed.
                let client = ACPClient(descriptor: host.descriptor, transport: try host.openChannel(),
                                       authorize: { _, _ in false })
                var acp = ACPSession(id: UUID().uuidString)
                try await client.initialize(&acp)
                let result = try await client.prompt(text, session: &acp, id: 1, viaVoice: viaVoice)
                try await client.end(&acp)
                try jsonReply(200, ["text": result.string("text") ?? "", "agent": host.descriptor.id])
            } catch let e as ACPClientError {
                switch e {
                case .agentError(let code, let message):
                    try jsonReply(502, ["error": "agent_error", "code": code, "detail": message])
                case .transportClosed:
                    try jsonReply(502, ["error": "agent_closed"])
                case .protocolViolation(let detail):
                    try jsonReply(502, ["error": "protocol", "detail": detail])
                }
            } catch {
                try jsonReply(503, ["error": "agent_unavailable"])
            }

        case ("POST", "/v1/control/input"):
            guard let body = env.body, let event = ReachControlWire.decode(body) else {
                try jsonReply(400, ["error": "malformed input"]); return
            }
            lock.lock(); let granted = controlGrants.contains(record.deviceID); lock.unlock()
            switch ComputerControlGate.decide(event.action, hasActingGrant: granted, manualTakeover: false) {
            case .allow:
                do { try await controlActuator.inject(event) }
                catch { try jsonReply(503, ["error": "actuation_unavailable"]); return }
                try jsonReply(200, ["ok": true])
            case .requireAuthorization(let reason):
                try jsonReply(403, ["error": "authorization_required", "detail": reason])
            case .refusedManualTakeover:
                try jsonReply(409, ["error": "manual_takeover"])
            }

        case ("POST", "/v1/unlock/enroll"):
            // The device enrolled locally and sends the encrypted-password blob for this Mac to
            // keep. The blob is sealed in transit by the channel and stored sealed at rest.
            guard let body = env.body, let blob = MacUnlockWire.decodeEnrollBlob(body), !blob.isEmpty else {
                try jsonReply(400, ["error": "Missing mac_blob"]); return
            }
            unlockBlobStore.store(blob: blob, deviceID: record.deviceID)
            try jsonReply(200, ["ok": true])

        case ("POST", "/v1/unlock"):
            // Resolve a biometric-authorized unlock and hand the password to the lock-screen
            // actuator. The authorization is keyed by this request's channel unlock key; the
            // recovered password is never logged or returned.
            guard let body = env.body, let auth = MacUnlockWire.decodeAuthorization(body) else {
                try jsonReply(400, ["error": "Malformed authorization"]); return
            }
            guard auth.deviceID == record.deviceID else {
                try jsonReply(403, ["error": "Device mismatch"]); return
            }
            guard let blob = unlockBlobStore.blob(deviceID: record.deviceID) else {
                try jsonReply(409, ["error": "Not enrolled"]); return
            }
            // Stable pairing-derived unlock key: the Mac computes it from its own key and the
            // device's stored public key — the same key the device built the authorization against.
            let unlockKey: SymmetricKey
            do {
                unlockKey = try GatewayChannel.unlockKey(selfPrivate: macKey, peerPublic: record.publicKey(),
                                                         macID: macID, deviceID: record.deviceID)
            } catch { try jsonReply(400, ["error": "key agreement failed"]); return }
            let password: Data
            do {
                lock.lock()
                var seen = seenUnlockNonces
                defer { seenUnlockNonces = seen; lock.unlock() }
                password = try NetRunnerMacUnlock.resolve(auth, macBlob: blob, sessionKey: unlockKey,
                                                          now: Date(), expectedMacID: macID,
                                                          revokedDevices: [], seenNonces: &seen)
            } catch let e as MacUnlockError {
                let status: Int
                switch e {
                case .expired: status = 426
                case .replayed: status = 409
                case .hostMismatch, .deviceRevoked, .biometricRequired: status = 403
                case .authentication: status = 401
                }
                try jsonReply(status, ["error": "unlock_refused"]); return
            }
            do {
                try await unlockActuator.enterPassword(password)
            } catch {
                // Resolution succeeded but the lock-screen actuation is unavailable/failed. Report
                // distinctly so the device knows the protocol worked but the hardware step did not.
                try jsonReply(503, ["error": "actuation_unavailable"]); return
            }
            try jsonReply(200, ["ok": true])

        default:
            try jsonReply(404, ["error": "Not Found"])
        }
    }

    // MARK: Helpers

    private func routeModel(_ requested: String) -> (providerID: String, bareModel: String) {
        if let slash = requested.firstIndex(of: "/") {
            return (String(requested[..<slash]), String(requested[requested.index(after: slash)...]))
        }
        return (defaultProviderID, requested)
    }

    private func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in x.indices { diff |= x[i] ^ y[i] }
        return diff == 0
    }

    private func jsonData(_ object: Any) -> Data {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object) else {
            return Data("{\"error\":\"JSON encoding failed\"}".utf8)
        }
        return data
    }

    private func jsonString(_ object: Any) -> String {
        String(data: jsonData(object), encoding: .utf8) ?? "{}"
    }
}
