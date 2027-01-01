import Foundation
import Network
import Security

// MARK: - LAN Binding (连接链路 · 第二层)
//
// 绑定 = 手机和某台 Mac 的持久关系。傻瓜化"选一次 → 以后静默自动重连"靠它。
//
// 关键设计:
//   - 绑定只认 Mac 的稳定 id (TXT 里的 macID), **不存 IP** —— 换网/换 IP 由发现层
//     重新 resolve 兜住, 绑定不失效。
//   - 传输无关:现在在同一局域网 → 发现层 resolve 直连;未来不在同网 → 云 relay
//     复用同一条 binding (secret 做鉴权)。所以 binding 里不绑死任何 transport。
//
// secret: the GatewayChannel v1 credential from pairing (this device's private key and the
// Mac's public key, `GatewayCredentials.encoded()`). It lives only in the NetRunner Key Service;
// UserDefaults keeps macID/name/endpoint, which are not secret. A pre-v1 bearer token is not a
// credential: such a binding verifies as rejected and is removed, and the owner pairs again.

struct MacBinding: Codable, Equatable, Sendable {
    let macID: String
    var name: String
    var secret: String        // GatewayCredentials.encoded(); empty in UserDefaults
    var boundAt: Date
    var endpoint: String? = nil   // 配对时 resolve 到的直连根 http://ip:port;之后不靠发现层也能连

    /// The channel-v1 credential, or nil for an empty or pre-v1 secret.
    var credentials: GatewayCredentials? {
        GatewayCredentials(encoded: secret.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// 绑定持久化。UserDefaults JSON 只保存非秘密元数据;secret/token 存 Keychain。
final class BindingStore {
    static let defaultsKey = "PhoneClaw.remote.bindings"
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func all() -> [MacBinding] {
        guard let data = defaults.data(forKey: Self.defaultsKey),
              let list = try? JSONDecoder().decode([MacBinding].self, from: data) else { return [] }

        var needsScrub = false
        let hydrated = list.map { stored -> MacBinding in
            var binding = stored
            if let secret = RemoteBindingCredentialStore.loadBindingSecret(macID: binding.macID), !secret.isEmpty {
                binding.secret = secret
            } else {
                let legacySecret = binding.secret.trimmingCharacters(in: .whitespacesAndNewlines)
                if !legacySecret.isEmpty && legacySecret != "(pending-handshake)" {
                    RemoteBindingCredentialStore.saveBindingSecret(legacySecret, macID: binding.macID)
                    binding.secret = legacySecret
                    needsScrub = true
                }
            }
            if !stored.secret.isEmpty {
                needsScrub = true
            }
            return binding
        }
        if needsScrub {
            persist(hydrated)
        }
        return hydrated
    }

    func binding(macID: String) -> MacBinding? { all().first { $0.macID == macID } }

    func save(_ binding: MacBinding) {
        let secret = binding.secret.trimmingCharacters(in: .whitespacesAndNewlines)
        if secret.isEmpty || secret == "(pending-handshake)" {
            RemoteBindingCredentialStore.deleteBindingSecret(macID: binding.macID)
        } else {
            RemoteBindingCredentialStore.saveBindingSecret(secret, macID: binding.macID)
        }
        var list = all().filter { $0.macID != binding.macID }
        list.append(binding)
        persist(list)
    }

    func remove(macID: String) {
        let remaining = all().filter { $0.macID != macID }
        RemoteBindingCredentialStore.deleteBindingSecret(macID: macID)
        persist(remaining)
    }

    private func persist(_ list: [MacBinding]) {
        let scrubbed = list.map { binding -> MacBinding in
            var copy = binding
            copy.secret = ""
            return copy
        }
        if let data = try? JSONEncoder().encode(scrubbed) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}

private enum RemoteBindingCredentialStore {
    private static let service = "ai.phoneclaw.remote.bindings"

    static func loadBindingSecret(macID: String) -> String? {
        load(account: macID)
    }

    @discardableResult
    static func saveBindingSecret(_ secret: String, macID: String) -> Bool {
        save(secret, account: macID)
    }

    @discardableResult
    static func deleteBindingSecret(macID: String) -> Bool {
        delete(account: macID)
    }

    // Held by the NetRunner Key Service (Secure Enclave-sealed where available).
    private static func slot(_ account: String) -> NetRunnerKeySlot {
        NetRunnerKeySlot(service: service, account: account, access: .afterFirstUnlock)
    }

    private static func load(account: String) -> String? {
        try? NetRunnerKeyService.shared.revealString(slot(account), actor: "phone.binding")
    }

    @discardableResult
    private static func save(_ value: String, account: String) -> Bool {
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return delete(account: account) }
        return (try? NetRunnerKeyService.shared.store(clean, in: slot(account), actor: "phone.binding")) != nil
    }

    @discardableResult
    private static func delete(account: String) -> Bool {
        (try? NetRunnerKeyService.shared.forget(slot(account), actor: "phone.binding")) != nil
    }
}

// MARK: - Connection Manager (发现 + 绑定 + 重连)

/// 把发现层和绑定层拼起来:手机侧"列出 Mac → 绑定 → 按 macID 自动重连出 endpoint"。
@Observable
final class LANConnectionManager {
    let discovery = LANDiscoveryService()
    @ObservationIgnored let bindings: BindingStore
    @ObservationIgnored var lastPairError: String?   // 诊断:配对失败卡在哪一步(UI 显示)

    init(bindings: BindingStore = BindingStore()) {
        self.bindings = bindings
    }

    func startDiscovery() { discovery.start() }
    func stopDiscovery() { discovery.stop() }

    /// 配对绑定一台发现到的 Mac (现阶段 secret 占位;真握手待 Mac 网关 /pair)。
    @discardableResult
    func bind(_ mac: DiscoveredMac) -> MacBinding? {
        guard let macID = mac.macID else { return nil }   // 没 TXT id 不能绑 (没稳定身份)
        let binding = MacBinding(
            macID: macID,
            name: mac.name,
            secret: "(pending-handshake)",
            boundAt: Date()
        )
        bindings.save(binding)
        return binding
    }

    /// 按绑定自动重连:当前发现结果里按 macID 找回那台 Mac → resolve → 出 RemoteInferenceService base URL。
    /// 发现结果里没有 (Mac 离线/不在同网) → nil (未来这里接 relay)。
    func resolveEndpoint(for binding: MacBinding) async -> URL? {
        // 1) 绑定里存了直连地址 (配对时 resolve 到的) → 直接用, 不需要发现层在跑 (聊天页 discovery 已停)。
        if let ep = binding.endpoint, let url = URL(string: ep) {
            return url.appendingPathComponent("v1")
        }
        // 2) 旧绑定没存 → 靠发现层重新 resolve, 并把结果回写绑定 (自愈, 下次直连)。
        guard let mac = discovery.discovered.first(where: { $0.macID == binding.macID || $0.id == binding.macID }),
              let root = await resolveRoot(mac.endpoint) else { return nil }
        var healed = binding
        healed.endpoint = root.absoluteString
        bindings.save(healed)
        return root.appendingPathComponent("v1")
    }

    /// Root (http://host:port) that answers for this binding now. The saved address is checked
    /// first; when it no longer answers (new network, new DHCP lease) the same Mac is found by
    /// macID over Bonjour, adopted only after it answers a sealed request only that paired Mac
    /// can open, and saved.
    @MainActor
    func liveRoot(for binding: MacBinding, browse: TimeInterval = 5) async -> URL? {
        guard let credentials = binding.credentials else { return nil }
        let out = await MacEndpointHealing.resolve(
            stored: binding.endpoint.flatMap { URL(string: $0) },
            check: { root in
                switch await Self.check(root: root, credentials: credentials) {
                case .verified: return .verified
                case .rejected: return .rejected
                // Unsealed refusal: not the Mac's word, so look for the Mac elsewhere.
                case .refusedUnverified, .unreachable: return .unreachable
                }
            },
            candidates: { await self.discoveredRoots(macID: binding.macID, within: browse) })
        if let healed = out.healed {
            var moved = binding
            moved.endpoint = healed.absoluteString
            bindings.save(moved)
        }
        // Agent sessions reach the Mac through here, so rotate when due here too (review M1:
        // rotating only from Settings let pairings lapse at 30 days).
        if let root = out.root, credentials.needsRotation, !credentials.expired {
            await rotate(bindings.binding(macID: binding.macID) ?? binding, root: root, credentials: credentials)
        }
        return out.root
    }

    @MainActor
    private func discoveredRoots(macID: String, within seconds: TimeInterval) async -> [URL] {
        discovery.start()
        defer { discovery.stop() }
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            let matches = discovery.discovered.filter { $0.macID == macID || $0.id == macID }
            var roots: [URL] = []
            for mac in matches { if let root = await resolveRoot(mac.endpoint) { roots.append(root) } }
            if !roots.isEmpty { return roots }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return []
    }

    // MARK: 远程模型 ↔ 绑定

    /// A channel-v1 client for a binding at its saved (or rediscovered) address.
    func client(for binding: MacBinding) async -> GatewayClient? {
        guard let credentials = binding.credentials, !credentials.expired,
              let base = await resolveEndpoint(for: binding) else { return nil }
        return GatewayClient(root: base.deletingLastPathComponent(), credentials: credentials)
    }

    /// modelID "remote::<macID>::<modelName>" → (endpoint /v1, gateway client, 模型名)。给 RemoteInferenceService 的 resolver。
    func resolveRemoteModel(_ modelID: String) async -> (url: URL, gateway: GatewayClient?, modelName: String)? {
        let parts = modelID.components(separatedBy: "::")
        guard parts.count == 3, parts[0] == "remote" else { return nil }
        guard let binding = bindings.binding(macID: parts[1]),
              let client = await client(for: binding) else { return nil }
        return (client.root.appendingPathComponent("v1"), client, parts[2])
    }

    /// 拉一台已绑定 Mac 的 /v1/models, 转成远程 ModelDescriptor (给 catalog 列进选择器)。
    func remoteModels(for binding: MacBinding) async -> [ModelDescriptor] {
        guard let client = await client(for: binding),
              let response = try? await client.send("GET", "/v1/models", timeout: 8),
              response.status == 200,
              let arr = response.json?["data"] as? [[String: Any]] else { return [] }
        return arr.compactMap { item -> ModelDescriptor? in
            guard let id = item["id"] as? String else { return nil }
            return Self.remoteModelDescriptor(
                macID: binding.macID,
                macName: binding.name,
                modelName: id,
                displayName: item["display_name"] as? String
            )
        }
    }

    /// 远程模型描述符:artifactKind=.remoteEndpoint → BackendDispatcher 路由到 RemoteInferenceService。
    static func remoteModelDescriptor(
        macID: String,
        macName: String,
        modelName: String,
        displayName: String? = nil
    ) -> ModelDescriptor {
        ModelDescriptor(
            id: "remote::\(macID)::\(modelName)",
            displayName: "\(macName) · \(remoteDisplayTitle(for: modelName, displayName: displayName))",
            family: .gemma4,                 // 走 <|turn> 模板, RemoteInferenceService 反解析成 messages
            artifactKind: .remoteEndpoint,
            downloadURLs: [],
            fileName: "",
            expectedFileSize: 0,
            capabilities: ModelCapabilities(
                supportsVision: false, supportsAudio: false, supportsLive: false,
                supportsStructuredPlanning: false, supportsThinking: false,
                supportsPersistentSession: false, supportsSessionSnapshot: false,
                safeContextBudgetTokens: 3500, defaultReservedOutputTokens: 700
            ),
            runtimeProfile: MLXModelProfiles.gemma4_e2b
        )
    }

    static func remoteDisplayTitle(for modelName: String, displayName: String? = nil) -> String {
        let parts = remoteDisplayParts(for: modelName, displayName: displayName)
        if let subtitle = parts.subtitle, !subtitle.isEmpty {
            return "\(subtitle) · \(parts.title)"
        }
        return parts.title
    }

    static func remoteDisplayParts(for model: ModelDescriptor) -> (title: String, subtitle: String?) {
        let displayParts = model.displayName
            .split(separator: "·")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if displayParts.count >= 3 {
            return (displayParts.dropFirst(2).joined(separator: " · "), displayParts[1])
        }
        let idParts = model.id.components(separatedBy: "::")
        guard idParts.count >= 3 else { return (model.displayName, nil) }
        return remoteDisplayParts(for: idParts[2])
    }

    static func remoteDisplayParts(for modelName: String, displayName: String? = nil) -> (title: String, subtitle: String?) {
        let parts = modelName.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return (displayName ?? modelName, nil) }
        let provider = parts[0]
        let model = parts[1]
        switch provider.lowercased() {
        case "codex":
            return (displayName ?? model, "Codex CLI")
        case "antigravity":
            return (displayName ?? model, "Antigravity CLI")
        case "ollama":
            return (displayName ?? model, "Ollama")
        default:
            return (displayName ?? model, provider)
        }
    }

    // MARK: Verified pairing

    /// `rejected`: the paired Mac said in a sealed answer that it revoked this device or that its
    /// key expired, or the key expired here: pair again. The only result that removes a pairing.
    /// `refusedUnverified`: an unsealed refusal at the Mac's address. The pairing is kept.
    enum PairCheck: Equatable { case verified, rejected, refusedUnverified, unreachable }

    /// Asks the gateway, with a sealed request only the paired Mac can open, whether it still
    /// accepts this device. A local binding alone never counts as paired: a reset gateway forgets
    /// its devices, and the phone must not show a stale "Paired". A different machine at the same
    /// address cannot answer at all; if it refuses, that refusal is unsealed and reads as
    /// `refusedUnverified`, never as the Mac rejecting this phone.
    static func check(root: URL, credentials: GatewayCredentials,
                      session: URLSession = GatewayClient.makeSession()) async -> PairCheck {
        guard !credentials.expired else { return .rejected }
        do {
            _ = try await GatewayClient(root: root, credentials: credentials, session: session).hello()
            return .verified
        } catch let error as GatewayClientError where error.endsPairing {
            return .rejected
        } catch GatewayClientError.rejected {
            // A sealed refusal other than revoked/expired (clock skew, a rate limit, an older
            // gateway) keeps the pairing. Only a hello that returned normally is `.verified`:
            // no error, whatever status it carries, ever reads as verified.
            return .unreachable
        } catch GatewayClientError.refusedUnverified {
            return .refusedUnverified
        } catch {
            return .unreachable
        }
    }

    /// Verifies a saved binding; a binding the gateway rejects (or a pre-v1 token) is removed so
    /// the Mac shows as unpaired and can be paired again in one tap. A verified binding whose key
    /// is in its last week is rotated and the new key saved.
    func verify(_ binding: MacBinding) async -> PairCheck {
        guard let credentials = binding.credentials else { bindings.remove(macID: binding.macID); return .rejected }
        var root: URL?
        if let ep = binding.endpoint { root = URL(string: ep) }
        if root == nil, let mac = discovery.discovered.first(where: { $0.macID == binding.macID || $0.id == binding.macID }) {
            root = await resolveRoot(mac.endpoint)
        }
        guard var root else { return .unreachable }
        var result = await Self.check(root: root, credentials: credentials)
        // The Mac's address may have changed (DHCP), or another device now answers there with an
        // unsealed refusal; re-resolve once through discovery.
        if result == .unreachable || result == .refusedUnverified, let mac = discovery.discovered.first(where: { $0.macID == binding.macID || $0.id == binding.macID }),
           let fresh = await resolveRoot(mac.endpoint), fresh != root {
            result = await Self.check(root: fresh, credentials: credentials)
            if result == .verified { var healed = binding; healed.endpoint = fresh.absoluteString; bindings.save(healed); root = fresh }
        }
        // Only the Mac's sealed revoked/expired answer or an expired key removes the pairing
        // (never an unsealed reply, never another sealed refusal).
        if result == .rejected { bindings.remove(macID: binding.macID) }
        if result == .verified, credentials.needsRotation { await rotate(binding, root: root, credentials: credentials) }
        return result
    }

    /// Replaces this device's key for one Mac and saves the new one. Failure leaves the old key,
    /// which keeps working until it expires.
    func rotate(_ binding: MacBinding, root: URL, credentials: GatewayCredentials) async {
        guard let rotated = try? await GatewayClient(root: root, credentials: credentials).rotate() else { return }
        var updated = bindings.binding(macID: binding.macID) ?? binding
        updated.secret = rotated.encoded()
        bindings.save(updated)
    }

    /// Unpairs: asks the Mac to forget this device (best effort, it may be off) and deletes the
    /// key from this device either way.
    func forget(macID: String) async {
        if let binding = bindings.binding(macID: macID), let credentials = binding.credentials,
           let root = binding.endpoint.flatMap({ URL(string: $0) }) {
            await GatewayClient(root: root, credentials: credentials).unpair()
        }
        bindings.remove(macID: macID)
    }

    /// 解析一台发现到的 Mac 的网关根地址 http://host:port (去掉 IPv4 的 %scope)。
    func resolveRoot(_ endpoint: NWEndpoint) async -> URL? {
        guard let hp = await discovery.resolve(endpoint) else { return nil }
        return URL(string: "http://\(Self.urlHost(hp.host)):\(hp.port)")
    }

    /// resolve 出来的 host 整成能塞进 URL 的形式:IPv6 加方括号(%scope→%25),IPv4 去掉 %scope。
    static func urlHost(_ raw: String) -> String {
        if raw.contains(":") {   // IPv6
            return "[\(raw.replacingOccurrences(of: "%", with: "%25"))]"
        }
        return raw.contains("%") ? String(raw.prefix { $0 != "%" }) : raw
    }

    /// Pairing (GatewayChannel v1): resolve → key exchange → `showCode` with the 6-digit code the
    /// Mac also shows → the owner allows on the Mac → a sealed request confirms it →
    /// `confirmMatch` asks the owner on the phone that their Mac showed this code and they allowed
    /// it there → save. Without that answer nothing is saved: the sealed `hello` only proves the
    /// responder holds the key it sent, so any machine answering for "the Mac" would pass it.
    static let defaultDeviceName = ProcessInfo.processInfo.hostName   // 跨平台 (iOS 无 Host/NSHost);UI 会传真实 UIDevice.current.name 覆盖

    @discardableResult
    func pair(_ mac: DiscoveredMac, deviceName: String = LANConnectionManager.defaultDeviceName,
              showCode: @escaping @MainActor (String) -> Void = { _ in },
              confirmMatch: @escaping @MainActor (String) async -> Bool) async -> MacBinding? {
        guard let root = await resolveRoot(mac.endpoint) else {
            lastPairError = "could not resolve the Mac's address"
            return nil
        }
        let pairing: GatewayPairing
        do {
            pairing = try await GatewayPairing.begin(root: root, deviceName: deviceName)
        } catch {
            lastPairError = (error as? LocalizedError)?.errorDescription ?? "the Mac did not answer"
            return nil
        }
        // The Mac reports its own id; it must be the one Bonjour advertised, if any.
        if let advertised = mac.macID, advertised != pairing.macID {
            lastPairError = "the Mac at \(root.absoluteString) is not the one selected"
            return nil
        }
        await showCode(pairing.code)
        let credentials: GatewayCredentials
        do {
            credentials = try await pairing.finish()   // waits for the owner, then verifies sealed
        } catch {
            lastPairError = (error as? LocalizedError)?.errorDescription ?? "pairing did not complete"
            return nil
        }
        guard await confirmMatch(pairing.code) else {
            lastPairError = "not confirmed on this phone, so nothing was saved"
            return nil
        }
        lastPairError = nil
        // Keyed as the UI and discovery key the Mac (TXT id, else the Bonjour name).
        let binding = MacBinding(macID: mac.macID ?? mac.id, name: mac.name, secret: credentials.encoded(),
                                 boundAt: Date(), endpoint: root.absoluteString)
        bindings.save(binding)
        return binding
    }

    /// Saves a pairing the phone already finished with a sealed comparison-code handshake.
    @discardableResult
    func pair(address root: URL, verifiedMacID macID: String, name: String,
              deviceName: String = LANConnectionManager.defaultDeviceName) async -> MacBinding? {
        _ = deviceName
        return await adopt(address: root, verifiedMacID: macID, name: name, token: "")
    }

    /// The later phone flow stores credentials in the vault, then asks the binding list to remember the Mac.
    /// `token` is ignored: a bearer token is not a channel-v1 credential.
    @discardableResult
    func adopt(address root: URL, verifiedMacID macID: String, name: String, token: String) async -> MacBinding? {
        _ = token
        guard !macID.isEmpty else { lastPairError = "the Mac's identity was not verified"; return nil }
        guard let credentials = GatewayCredentialVault.load(macID: macID), !credentials.expired else {
            lastPairError = "no sealed credential for this Mac"
            return nil
        }
        guard credentials.macID == macID else {
            lastPairError = "the Mac's identity was not verified"
            return nil
        }
        let confirmed = await Self.check(root: root, credentials: credentials)
        guard confirmed == .verified else {
            lastPairError = confirmed == .rejected
                ? "the Mac refused this phone; pair again"
                : "paired, but a sealed request to \(root.absoluteString) failed"
            return nil
        }
        lastPairError = nil
        let binding = MacBinding(macID: macID, name: name, secret: credentials.encoded(),
                                 boundAt: Date(), endpoint: root.absoluteString)
        bindings.save(binding)
        return binding
    }
}
