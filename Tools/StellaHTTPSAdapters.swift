import Foundation

#if os(iOS)
// Owner-configured connection, credentials retrieved from Keychain by the host.
// The host must revalidate the authenticated principal, unlock session, isolation
// setting and connection revision in authorize() before and during every request.
struct StellaHTTPSBinding: Sendable {
    let connection: StellaConnection
    let authorize: @Sendable () async throws -> Void
    let credential: @Sendable () async throws -> String?
    func request(body: Data, accept: String) async throws -> URLRequest {
        try await authorize()
        guard let url = URL(string: connection.endpoint), url.scheme == "https", url.host != nil,
              url.user == nil, url.password == nil, url.fragment == nil, url.query == nil else { throw StellaContinuityError.scope }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 90)
        request.httpMethod = "POST"; request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let token = try await credential() {
            guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw StellaContinuityError.scope }
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        try await authorize(); return request
    }
}
private final class StellaHTTPSNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
}
private func stellaEphemeralSession() -> URLSession {
    let c = URLSessionConfiguration.ephemeral
    c.httpShouldSetCookies = false; c.httpCookieStorage = nil; c.urlCredentialStorage = nil; c.urlCache = nil
    c.timeoutIntervalForResource = 900
    return URLSession(configuration: c, delegate: StellaHTTPSNoRedirect(), delegateQueue: nil)
}
// Stateless July-2026 MCP transport matching the existing app's protocol profile.
// Legacy/sessionful servers require a separate ARC gateway adapter. No fallback retry.
struct StellaHTTPSMCPExchange: StellaMCPExchange {
    let binding: StellaHTTPSBinding
    var connection: StellaConnection { binding.connection }
    func request(method: String, paramsJSON: String, requestID: UUID) async throws -> Data {
        guard ["tools/list", "tools/call"].contains(method),
              var params = try JSONSerialization.jsonObject(with: Data(paramsJSON.utf8)) as? [String: Any] else { throw StellaContinuityError.invalid }
        params["_meta"] = ["io.modelcontextprotocol/protocolVersion": StellaMCPCodec.version,
                           "io.modelcontextprotocol/clientInfo": ["name": "NetRunner", "version": "1.0"],
                           "io.modelcontextprotocol/clientCapabilities": [String: Any]()]
        let body = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": requestID.uuidString, "method": method, "params": params])
        var req = try await binding.request(body: body, accept: "application/json, text/event-stream")
        req.setValue(StellaMCPCodec.version, forHTTPHeaderField: "MCP-Protocol-Version")
        req.setValue(method, forHTTPHeaderField: "Mcp-Method")
        if let name = params["name"] as? String { req.setValue(StellaMCPCodec.header(name), forHTTPHeaderField: "Mcp-Name") }
        let session = stellaEphemeralSession(); defer { session.invalidateAndCancel() }
        try await binding.authorize()
        let (bytes, response) = try await session.bytes(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw StellaContinuityError.transport }
        var data = Data(); var parser = StellaMCPCodec.SSE(); var count = 0
        for try await byte in bytes {
            count += 1
            guard count <= StellaMCPCodec.limit else { throw StellaContinuityError.capacity }
            if count % 4096 == 0 { try Task.checkCancellation(); try await binding.authorize() }
            if response.mimeType == "application/json" { data.append(byte) }
            else if response.mimeType == "text/event-stream" {
                if let result = try parser.accept(byte, id: requestID.uuidString) {
                    try await binding.authorize()
                    return try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": requestID.uuidString, "result": result])
                }
            } else { throw StellaContinuityError.transport }
        }
        try Task.checkCancellation(); try await binding.authorize()
        guard response.mimeType == "application/json" else { throw StellaContinuityError.incomplete }
        return data
    }
}
// OpenAI-compatible streaming gateway (e.g. the paired Mac's Claude Code endpoint).
// Exact model, prompt, workdir, session and mode live inside the approved task.
// The gateway is responsible for remote workspace/command policy; EOF is not success.
struct StellaHTTPSCodeStream: StellaTaskTransport {
    let binding: StellaHTTPSBinding
    var connection: StellaConnection { binding.connection }
    func execute(_ task: StellaDelegatedTask, attemptID: UUID,
                 receive: @escaping @Sendable (StellaStreamEvent) async throws -> Void) async throws -> StellaDelegatedReceipt {
        guard task.connection == connection, task.capability == "code.stream",
              let body = try JSONSerialization.jsonObject(with: Data(task.argumentsJSON.utf8)) as? [String: Any],
              body["stream"] as? Bool == true, body["model"] is String,
              body["messages"] is [[String: Any]] else { throw StellaContinuityError.invalid }
        guard body["tools"] == nil, body["tool_choice"] == nil else { throw StellaContinuityError.scope }
        // Correlation only; no assumption that the server implements idempotency.
        let data = try JSONSerialization.data(withJSONObject: body)
        var req = try await binding.request(body: data, accept: "text/event-stream")
        req.setValue(attemptID.uuidString, forHTTPHeaderField: "X-Stella-Attempt")
        let session = stellaEphemeralSession(); defer { session.invalidateAndCancel() }
        try await binding.authorize()
        let (bytes, response) = try await session.bytes(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.mimeType == "text/event-stream" else { throw StellaContinuityError.transport }
        var line = Data(); var total = 0; var done = false; var remoteID: String?
        for try await byte in bytes {
            total += 1; guard total <= 32 * 1024 * 1024 else { throw StellaContinuityError.capacity }
            if total % 4096 == 0 { try Task.checkCancellation(); try await binding.authorize() }
            if byte != 10 { guard line.count < 256 * 1024 else { throw StellaContinuityError.capacity }; line.append(byte); continue }
            let text = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .newlines); line.removeAll(keepingCapacity: true)
            guard text.hasPrefix("data:") else { continue }
            let payload = text.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { done = true; break }
            guard let object = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any], object["error"] == nil else { throw StellaContinuityError.transport }
            if let id = object["id"] as? String { if let remoteID, remoteID != id { throw StellaContinuityError.transport }; remoteID = id }
            if let choice = (object["choices"] as? [[String: Any]])?.first,
               let delta = choice["delta"] as? [String: Any], let content = delta["content"] as? String {
                try Task.checkCancellation(); try await receive(.init(text: content))
            }
        }
        try Task.checkCancellation(); try await binding.authorize()
        guard done else { throw StellaContinuityError.incomplete }
        return .init(remoteID: remoteID, summary: "Remote stream ended; code and external effects require independent verification.")
    }
}
#endif
