import Foundation
import Network
import Security
import CryptoKit

// MARK: - Mac Gateway (② 连接链路服务端 · CLI 可跑版)
//
// 局域网 Mac 网关:广播自己 + OpenAI 兼容反向代理转发本机 Ollama。
//   - NWListener 收手机的 HTTP (原生, 无依赖, 跟发现层同一套 Network 框架)
//   - /v1/* 转发给 upstream (默认 localhost:11434 Ollama), 流式 SSE 原样透传回手机
//   - LANAdvertiser 广播 _phoneclaw-llm._tcp + macID (复用发现层)
//
// 现放 CLI 测全链路;以后移进菜单栏 app。/pair 握手 + 鉴权下一步加。
// 简化前提 (受控客户端 RemoteInferenceService): 请求带 Content-Length (非 chunked);
// 响应一律 Connection: close (每请求一连接), 流式 body 靠关连接收尾。

// MARK: - 极简 HTTP 请求解析

struct GatewayHTTPRequest {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data

    /// 从累积 buffer 解析;不完整 (header 没收全 / body 没收全) 返回 nil 让调用方继续收。
    static func parse(_ buffer: Data) -> GatewayHTTPRequest? {
        let sep = Data("\r\n\r\n".utf8)
        guard let headerEnd = buffer.range(of: sep) else { return nil }
        let headerData = buffer.subdata(in: buffer.startIndex..<headerEnd.lowerBound)
        guard let headerText = String(data: headerData, encoding: .utf8) else { return nil }

        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[k] = v
        }

        let bodyStart = headerEnd.upperBound
        let contentLength = headers["content-length"].flatMap { Int($0) } ?? 0
        let available = buffer.distance(from: bodyStart, to: buffer.endIndex)
        guard available >= contentLength else { return nil }   // body 还没收全
        let body = contentLength > 0
            ? buffer.subdata(in: bodyStart..<buffer.index(bodyStart, offsetBy: contentLength))
            : Data()
        return GatewayHTTPRequest(
            method: String(parts[0]), path: String(parts[1]),
            headers: headers, body: body
        )
    }
}

// MARK: - 已配对设备

/// 已配对的手机设备 (给 UI 列表)。
struct PairedDevice: Identifiable, Sendable, Hashable, Codable {
    let id: String        // stable device id
    let name: String
    let pairedAt: Date
    var lastSeenAt: Date? = nil
    /// SHA-256 of the device's bearer token. The gateway stores only this, never the token,
    /// so verifying a phone needs no Keychain read (no access prompt blocking a login item).
    var tokenHash: String? = nil

    init(id: String, name: String, pairedAt: Date, lastSeenAt: Date? = nil, tokenHash: String? = nil) {
        self.id = id
        self.name = name
        self.pairedAt = pairedAt
        self.lastSeenAt = lastSeenAt
        self.tokenHash = tokenHash
    }

    static func hash(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func accepts(_ token: String) -> Bool {
        guard let stored = tokenHash, !token.isEmpty else { return false }
        let a = Array(Self.hash(token).utf8), b = Array(stored.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in a.indices { diff |= a[i] ^ b[i] }
        return diff == 0
    }
}

enum GatewayCredentialStore {
    private static let pairedDeviceService = "ai.phoneclaw.gateway.pairedDevices"

    static func loadPairedDeviceToken(macID: String, deviceID: String) -> String? {
        load(service: pairedDeviceService, account: "\(macID)::\(deviceID)")
    }

    @discardableResult
    static func savePairedDeviceToken(_ token: String, macID: String, deviceID: String) -> Bool {
        save(token, service: pairedDeviceService, account: "\(macID)::\(deviceID)")
    }

    @discardableResult
    static func deletePairedDeviceToken(macID: String, deviceID: String) -> Bool {
        delete(service: pairedDeviceService, account: "\(macID)::\(deviceID)")
    }

    static func randomToken(byteCount: Int = 32) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status == errSecSuccess {
            return Data(bytes).base64EncodedString()
        }
        return UUID().uuidString + "." + UUID().uuidString
    }

    // Held by the NetRunner Key Service (Secure Enclave-sealed where available).
    private static func slot(_ service: String, _ account: String) -> NetRunnerKeySlot {
        NetRunnerKeySlot(service: service, account: account, access: .afterFirstUnlock)
    }

    private static func load(service: String, account: String) -> String? {
        try? NetRunnerKeyService.shared.revealString(slot(service, account), actor: "gateway.pairing")
    }

    @discardableResult
    private static func save(_ value: String, service: String, account: String) -> Bool {
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return delete(service: service, account: account) }
        return (try? NetRunnerKeyService.shared.store(clean, in: slot(service, account), actor: "gateway.pairing")) != nil
    }

    @discardableResult
    private static func delete(service: String, account: String) -> Bool {
        (try? NetRunnerKeyService.shared.forget(slot(service, account), actor: "gateway.pairing")) != nil
    }
}

enum PairOriginPolicy {
    static func allows(origin: String?, referer: String?) -> Bool {
        isAllowedLoopbackOrigin(origin) && isAllowedLoopbackOrigin(referer)
    }

    static func isAllowedLoopbackOrigin(_ value: String?) -> Bool {
        guard let value, !value.isEmpty else { return true }
        guard let url = URL(string: value),
              let host = url.host?.lowercased() else {
            return false
        }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }
}

// MARK: - 网关

/// How isolated a gateway instance is. `.standard` is the installed app. `.developer` (DEBUG
/// developer mode only) listens on loopback without Bonjour, uses an in-memory Mac identity and
/// in-memory device/session stores, and persists nothing.
enum GatewayIsolation {
    case standard
    case developer(identityKey: P256.KeyAgreement.PrivateKey)

    var isDeveloper: Bool { if case .developer = self { return true } else { return false } }
}

final class MacGateway {
    let port: UInt16
    private let macID: String
    private let name: String
    private let providers: [GatewayProvider]
    private let defaultProviderID: String
    /// 配对审批: 手机请求配对时调用 (传设备名, 返回是否允许)。nil = 自动允许 (CLI / 无 UI)。
    private let onPairRequest: (@Sendable (String) async -> Bool)?
    /// 配对设备列表变化时通知 (给 UI 刷新)。
    private let onPairedChanged: (@Sendable () -> Void)?
    /// listener 状态变化时通知 (给 UI 展示 ready / failed / stopped)。
    private let onRuntimeEvent: (@Sendable (String) -> Void)?
    private var listener: NWListener?
    private let lock = NSLock()
    private var paired: [PairedDevice]
    /// Lazily-created on first sealed/pair request so the legacy token path (and its tests) never
    /// touch the Mac identity key. Pillar-5 sealed transport; see SealedGateway.swift.
    private var _sealed: SealedChannelService?
    private let isolation: GatewayIsolation

    init(
        port: UInt16, macID: String, name: String,
        providers: [GatewayProvider], defaultProviderID: String,
        onPairRequest: (@Sendable (String) async -> Bool)? = nil,
        onPairedChanged: (@Sendable () -> Void)? = nil,
        onRuntimeEvent: (@Sendable (String) -> Void)? = nil,
        isolation: GatewayIsolation = .standard
    ) {
        self.isolation = isolation
        self.port = port; self.macID = macID; self.name = name
        self.providers = providers; self.defaultProviderID = defaultProviderID
        self.onPairRequest = onPairRequest
        self.onPairedChanged = onPairedChanged
        self.onRuntimeEvent = onRuntimeEvent
        self.paired = isolation.isDeveloper ? [] : Self.loadPaired(macID: macID)
    }

    private var stopped = false

    /// Starts listening. Binding can fail transiently (the previous instance's socket still
    /// closing after a restart, or the network not ready at login); the listener then retries
    /// with backoff instead of staying down until someone relaunches the app.
    func start() throws {
        guard NWEndpoint.Port(rawValue: port) != nil else {
            throw NSError(domain: "MacGateway", code: 1, userInfo: [NSLocalizedDescriptionKey: "bad port"])
        }
        stopped = false
        try listen(attempt: 0)
        let advert = isolation.isDeveloper ? "loopback only, not advertised" : "advertising \(LANService.type)"
        print("[gateway] serving :\(port) · providers=[\(providers.map { $0.id }.joined(separator: ","))] · \(advert) id=\(macID)")
    }

    private func listen(attempt: Int) throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        if isolation.isDeveloper { params.requiredInterfaceType = .loopback }
        let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
        // 同一个 listener 既 serve HTTP 又广播 Bonjour —— 不能再开第二个 listener 抢同端口。
        // Developer mode never advertises: only this Mac's simulator can reach it.
        if !isolation.isDeveloper {
            listener.service = NWListener.Service(
                name: name, type: LANService.type, domain: nil,
                txtRecord: LANService.txtData(macID: macID)
            )
        }
        listener.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
        let runtimeEvent = onRuntimeEvent
        let port = port
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            switch state {
            case .ready:
                runtimeEvent?("Running · port \(port)")
            case .failed(let e):
                print("[gateway] listener failed (attempt \(attempt + 1)): \(e)")
                listener?.cancel()
                guard let self, !self.stopped else { return }
                let delay = min(30.0, 0.5 * pow(2.0, Double(min(attempt, 6))))
                runtimeEvent?("Port \(port) busy; retrying in \(Int(delay.rounded(.up))) s")
                DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, !self.stopped else { return }
                    try? self.listen(attempt: attempt + 1)
                }
            default:
                break
            }
        }
        listener.start(queue: .global())
        self.listener = listener
    }

    func stop() {
        stopped = true
        listener?.cancel(); listener = nil
    }

    // MARK: - 每连接: 收完整请求 → 代理 → 流式回 → 关

    private func accept(_ conn: NWConnection) {
        // Defense in depth: a developer-mode gateway refuses anything that is not loopback.
        if isolation.isDeveloper, !Self.isLoopback(conn.endpoint) { conn.cancel(); return }
        conn.start(queue: .global())
        receive(conn, buffer: Data())
    }

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            var buf = buffer
            if let data, !data.isEmpty { buf.append(data) }
            if let req = GatewayHTTPRequest.parse(buf) {
                Task { await self.proxy(req, to: conn) }
            } else if isComplete || error != nil || buf.count > 8_000_000 {
                conn.cancel()
            } else {
                self.receive(conn, buffer: buf)   // 还要更多
            }
        }
    }

    private func proxy(_ req: GatewayHTTPRequest, to conn: NWConnection) async {
        // 配对端点: 经审批 (onPairRequest; nil 则自动允许) → 记录设备 + 签发 token。
        if req.method == "POST", req.path == "/pair" {
            guard isAllowedPairOrigin(req) else {
                sendStatus(conn, 403, "Pairing origin denied")
                return
            }
            let deviceName = GatewayBody.deviceName(req.body) ?? "Unknown device"
            let approved = await (onPairRequest?(deviceName) ?? true)
            guard approved else { sendStatus(conn, 403, "Pairing denied"); return }
            let token = GatewayCredentialStore.randomToken()
            guard recordPairedDevice(name: deviceName, token: token) else {
                sendStatus(conn, 500, "Failed to persist pairing token")
                return
            }
            onPairedChanged?()
            sendJSON(conn, 200, "{\"token\":\"\(token)\"}")
            return
        }
        // Sealed (HPKE) pillar-5 endpoints: these authenticate via the sealed envelope itself
        // (pairing commitment / per-device key), not a Bearer token, so they precede the gate.
        if req.method == "POST", req.path == "/pair/start" { await handlePairStart(req, conn); return }
        if req.method == "POST", req.path == "/pair/finish" { await handlePairFinish(req, conn); return }
        if req.method == "POST", req.path == "/v1/sealed" { await handleSealed(req, conn); return }
        // /v1/* 要 Bearer 鉴权
        guard isAuthorized(req) else { sendStatus(conn, 401, "Unauthorized"); return }
        switch (req.method, req.path) {
        case ("GET", "/v1/models"):
            await handleModels(conn)
        case ("POST", "/v1/model/prepare"):
            await handlePrepare(req, conn)
        case ("POST", "/v1/chat/completions"):
            await handleChat(req, conn)
        default:
            sendStatus(conn, 404, "Not Found")
        }
    }

    /// 聚合各 provider 的模型, id 加 "provider/" 前缀去歧义。
    private func handleModels(_ conn: NWConnection) async {
        var data: [[String: Any]] = []
        for p in providers {
            for model in await p.listModelInfo() {
                var item: [String: Any] = [
                    "id": "\(p.id)/\(model.id)",
                    "object": "model",
                    "owned_by": p.id,
                ]
                if let displayName = model.displayName, !displayName.isEmpty {
                    item["display_name"] = displayName
                }
                if let agent = model.agent { item["netrunner_agent"] = agent.json }
                data.append(item)
            }
        }
        let body = (try? JSONSerialization.data(withJSONObject: ["object": "list", "data": data]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{\"object\":\"list\",\"data\":[]}"
        sendJSON(conn, 200, body)
    }

    /// 选择模型时由 iOS 调用。Ollama 本地模型会在 provider 层触发真实加载;其它 provider no-op。
    private func handlePrepare(_ req: GatewayHTTPRequest, _ conn: NWConnection) async {
        let requested = GatewayBody.model(req.body) ?? ""
        let (providerID, bareModel) = routeModel(requested)
        guard let provider = providers.first(where: { $0.id == providerID }) else {
            sendStatus(conn, 404, "Unknown provider"); return
        }
        guard !bareModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            sendStatus(conn, 400, "Missing model")
            return
        }
        do {
            let result = try await provider.prepare(model: bareModel)
            let payload: [String: Any] = [
                "ok": true,
                "provider": providerID,
                "model": bareModel,
                "status": result.status,
                "loaded": result.loaded,
                "detail": result.detail ?? "",
            ]
            sendJSON(conn, 200, gatewayJSONString(payload))
        } catch {
            print("[gateway] provider \(providerID) prepare error: \(error.localizedDescription)")
            sendStatus(conn, 502, "Provider \(providerID) prepare error: \(error.localizedDescription)")
        }
    }

    /// 按 model 前缀路由到对应 provider;无前缀走默认 provider。
    private func handleChat(_ req: GatewayHTTPRequest, _ conn: NWConnection) async {
        let requested = GatewayBody.model(req.body) ?? ""
        let (providerID, bareModel) = routeModel(requested)
        guard let provider = providers.first(where: { $0.id == providerID }) else {
            sendStatus(conn, 404, "Unknown provider"); return
        }
        guard !bareModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            sendStatus(conn, 400, "Missing model")
            return
        }
        let health = await provider.health()
        guard health.reachable else {
            sendStatus(conn, 502, "Provider \(providerID) unavailable: \(health.detail ?? "unknown error")")
            return
        }
        if !health.models.isEmpty, !health.models.contains(bareModel) {
            sendStatus(conn, 404, "Model \(bareModel) not found on provider \(providerID)")
            return
        }
        let body = GatewayBody.rewriteModel(req.body, to: bareModel)
        sendChunk(conn, "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n")
        do {
            try await provider.chat(model: bareModel, body: body, yield: { [weak self] line in self?.sendChunk(conn, line) })
            finish(conn)
        } catch {
            print("[gateway] provider \(providerID) error: \(error.localizedDescription)")
            sendSSEContent(conn, "Provider \(providerID) error: \(error.localizedDescription)")
            finish(conn)
        }
    }

    private func routeModel(_ requested: String) -> (providerID: String, bareModel: String) {
        if let slash = requested.firstIndex(of: "/") {
            return (
                String(requested[..<slash]),
                String(requested[requested.index(after: slash)...])
            )
        }
        return (defaultProviderID, requested)
    }

    // MARK: - Sealed (HPKE) transport — pillar 5

    /// Serializes the identity load. Kept apart from `lock`: reading the key can wait on a macOS
    /// Keychain prompt, and nothing else in the gateway may stall behind it.
    private let identityLock = NSLock()

    /// Throws while the Mac identity key cannot be read; nothing is cached, so the next request tries again.
    private func sealedService() throws -> SealedChannelService {
        lock.lock()
        if let s = _sealed { lock.unlock(); return s }
        lock.unlock()
        identityLock.lock(); defer { identityLock.unlock() }
        lock.lock()
        if let s = _sealed { lock.unlock(); return s }
        lock.unlock()
        let macKey: P256.KeyAgreement.PrivateKey
        let store: SealedDeviceStore?
        switch isolation {
        case .standard: macKey = try MacIdentityKey.load(macID: macID); store = nil
        case .developer(let key): macKey = key; store = SealedDeviceStore(macID: macID, inMemory: true)
        }
        lock.lock(); defer { lock.unlock() }
        let cap = onPairRequest
        let approve: (@Sendable (String, String) async -> Bool)? = cap.map { cb in
            { @Sendable name, code in await cb("\(name) — pairing code \(code)") }
        }
        let s = SealedChannelService(macID: macID, providers: providers,
                                     defaultProviderID: defaultProviderID, macKey: macKey, store: store,
                                     approve: approve)
        // One owner approval: the code-comparison approval also authorizes this device's session.
        s.issueSession = { [weak self] name in
            guard let self else { return nil }
            let token = GatewayCredentialStore.randomToken()
            guard self.recordPairedDevice(name: name, token: token) else { return nil }
            self.onPairedChanged?()
            return token
        }
        _sealed = s
        return s
    }

    private func identityUnavailable(_ conn: NWConnection) {
        sendStatus(conn, 503, "Mac identity key unavailable")
    }

    private func handlePairStart(_ req: GatewayHTTPRequest, _ conn: NWConnection) async {
        guard isAllowedPairOrigin(req) else { sendStatus(conn, 403, "Pairing origin denied"); return }
        guard let obj = jsonObject(req.body),
              let name = obj["name"] as? String,
              let commitment = obj["commitment"] as? String, !commitment.isEmpty else {
            sendStatus(conn, 400, "Missing name or commitment"); return
        }
        guard let svc = try? sealedService() else { identityUnavailable(conn); return }
        let (pairingID, macNonce) = svc.startPairing(name: name, commitment: commitment)
        sendJSON(conn, 200, gatewayJSONString([
            "pairing_id": pairingID, "mac_id": macID,
            "mac_public_key": svc.macPublicKeyEncoded, "mac_nonce": macNonce,
        ]))
    }

    private func handlePairFinish(_ req: GatewayHTTPRequest, _ conn: NWConnection) async {
        guard isAllowedPairOrigin(req) else { sendStatus(conn, 403, "Pairing origin denied"); return }
        guard let obj = jsonObject(req.body),
              let pairingID = obj["pairing_id"] as? String,
              let deviceKey = obj["device_public_key"] as? String,
              let deviceNonce = obj["device_nonce"] as? String else {
            sendStatus(conn, 400, "Missing pairing fields"); return
        }
        guard let svc = try? sealedService() else { identityUnavailable(conn); return }
        do {
            let (deviceID, expiresAt) = try await svc.finishPairing(
                pairingID: pairingID, devicePublicKeyB64: deviceKey, deviceNonceB64: deviceNonce)
            onPairedChanged?()
            sendJSON(conn, 200, gatewayJSONString(["device_id": deviceID, "expires_at": expiresAt.timeIntervalSince1970]))
        } catch let e as SealedChannelService.ServiceError {
            switch e {
            case .declined: sendStatus(conn, 403, "Pairing denied")
            case .unknownPairing: sendStatus(conn, 410, "Pairing expired")
            default: sendStatus(conn, 400, "Pairing verification failed")
            }
        } catch {
            sendStatus(conn, 400, "Pairing verification failed")
        }
    }

    private func handleSealed(_ req: GatewayHTTPRequest, _ conn: NWConnection) async {
        guard let deviceID = req.headers["x-netrunner-device"], !deviceID.isEmpty else {
            sendStatus(conn, 401, "Unknown device"); return
        }
        guard let svc = try? sealedService() else { identityUnavailable(conn); return }
        let opened: GatewayChannel.Opened
        let record: SealedDeviceRecord
        do {
            (opened, record) = try svc.open(deviceID: deviceID, wire: req.body)
        } catch let e as SealedChannelService.ServiceError {
            switch e {
            case .credentialsExpired: sendStatus(conn, 426, "Re-pair required")
            case .unknownDevice, .notAuthenticated: sendStatus(conn, 401, "Unauthorized")
            default: sendStatus(conn, 400, "Bad sealed request")
            }
            return
        } catch {
            sendStatus(conn, 400, "Bad sealed request"); return
        }
        // Frames are the HTTP body: open head, stream sealed frames in order, close.
        sendChunk(conn, "HTTP/1.1 200 OK\r\nContent-Type: \(GatewayChannel.framedContentType)\r\nConnection: close\r\n\r\n")
        do {
            try await svc.respond(to: opened, record: record) { [weak self] frame in self?.sendData(conn, frame) }
        } catch {
            print("[gateway] sealed respond error: \(error)")
        }
        finish(conn)
    }

    private func jsonObject(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    // MARK: - 发送 helpers

    private func sendData(_ conn: NWConnection, _ data: Data) {
        conn.send(content: data, isComplete: false, completion: .contentProcessed { _ in })
    }


    private func sendChunk(_ conn: NWConnection, _ s: String) {
        conn.send(content: Data(s.utf8), isComplete: false, completion: .contentProcessed { _ in })
    }

    private func finish(_ conn: NWConnection) {
        conn.send(content: nil, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
    }

    private func sendStatus(_ conn: NWConnection, _ code: Int, _ text: String) {
        let body = gatewayJSONString(["error": text])
        sendJSON(conn, code, body, reason: HTTPReason.phrase(for: code))
    }

    private func sendJSON(_ conn: NWConnection, _ code: Int, _ body: String, reason: String = "OK") {
        let head = "HTTP/1.1 \(code) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
        conn.send(content: Data((head + body).utf8), isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
    }

    private func sendSSEContent(_ conn: NWConnection, _ text: String) {
        let payload: [String: Any] = ["choices": [["delta": ["content": "\n\(text)"]]]]
        sendChunk(conn, "data: \(gatewayJSONString(payload))\n\n")
    }

    private func isAuthorized(_ req: GatewayHTTPRequest) -> Bool {
        guard let auth = req.headers["authorization"], auth.hasPrefix("Bearer ") else { return false }
        let token = String(auth.dropFirst(7))
        return markDeviceSeenIfAuthorized(token: token)
    }

    private func isAllowedPairOrigin(_ req: GatewayHTTPRequest) -> Bool {
        PairOriginPolicy.allows(
            origin: req.headers["origin"],
            referer: req.headers["referer"]
        )
    }

    private func markDeviceSeenIfAuthorized(token: String) -> Bool {
        let now = Date()
        var changed = false
        lock.lock()
        guard let idx = paired.firstIndex(where: { $0.accepts(token) }) else {
            lock.unlock()
            return false
        }
        if paired[idx].lastSeenAt.map({ now.timeIntervalSince($0) > 30 }) ?? true {
            paired[idx].lastSeenAt = now
            persistPairedLocked()
            changed = true
        }
        lock.unlock()
        if changed { onPairedChanged?() }
        return true
    }

    /// 当前已配对设备 (给 UI)。
    func pairedDevicesSnapshot() -> [PairedDevice] {
        lock.lock(); defer { lock.unlock() }
        return paired.sorted { ($0.lastSeenAt ?? $0.pairedAt) > ($1.lastSeenAt ?? $1.pairedAt) }
    }

    /// 撤销一台设备的配对 (其 token 立即失效)。
    func revoke(token: String) {
        lock.lock()
        paired.removeAll { $0.accepts(token) }
        persistPairedLocked()
        lock.unlock()
        onPairedChanged?()
    }

    func revoke(deviceID: String) {
        lock.lock()
        paired.removeAll { $0.id == deviceID }
        persistPairedLocked()
        lock.unlock()
        onPairedChanged?()
    }

    @discardableResult
    private func recordPairedDevice(name: String, token: String) -> Bool {
        let now = Date()
        let deviceID = "device-\(UUID().uuidString)"
        let device = PairedDevice(id: deviceID, name: name, pairedAt: now, lastSeenAt: now, tokenHash: PairedDevice.hash(token))
        lock.lock()
        paired.removeAll { $0.name == name }
        paired.append(device)
        persistPairedLocked()
        lock.unlock()
        return true
    }

    static func isLoopback(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let a): return a.isLoopback
        case .ipv6(let a): return a.isLoopback || "\(a)".hasPrefix("::ffff:127.")
        case .name(let n, _): return n == "localhost"
        @unknown default: return false
        }
    }

    private func persistPairedLocked() {
        guard !isolation.isDeveloper else { return }   // developer sessions are in-memory only
        Self.savePaired(paired, macID: macID)
    }

    private static func pairedDefaultsKey(macID: String) -> String {
        "PhoneClaw.gateway.pairedDevices.\(macID)"
    }

    /// Loads pairings without touching the Keychain. Rows from before token hashing (token in
    /// Keychain) are dropped: reading them could block launch on an access prompt, and the
    /// phone detects the refusal and re-pairs in one tap.
    private static func loadPaired(macID: String) -> [PairedDevice] {
        guard let data = UserDefaults.standard.data(forKey: pairedDefaultsKey(macID: macID)),
              let list = try? JSONDecoder().decode([PairedDevice].self, from: data) else {
            return []
        }
        let usable = list.filter { ($0.tokenHash?.count ?? 0) == 64 }
        if usable.count != list.count { savePaired(usable, macID: macID) }
        return usable
    }

    private static func savePaired(_ list: [PairedDevice], macID: String) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: pairedDefaultsKey(macID: macID))
        }
    }
}

private enum HTTPReason {
    static func phrase(for code: Int) -> String {
        switch code {
        case 200: return "OK"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 502: return "Bad Gateway"
        default: return "Error"
        }
    }
}

private func gatewayJSONString(_ object: Any) -> String {
    guard JSONSerialization.isValidJSONObject(object),
          let data = try? JSONSerialization.data(withJSONObject: object),
          let string = String(data: data, encoding: .utf8) else {
        return "{\"error\":\"JSON encoding failed\"}"
    }
    return string
}
