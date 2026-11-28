import Foundation

enum StellaMCPError: LocalizedError {
    case invalid, denied, transport, oversized, unsupported, response, remoteError
    var errorDescription: String? {
        switch self {
        case .invalid: return "Invalid MCP configuration or request."
        case .denied: return "MCP operation is disabled or was not approved."
        case .transport: return "MCP transport failed."
        case .oversized: return "MCP response exceeded the local limit."
        case .unsupported: return "This MCP server or response requires an unsupported protocol feature."
        case .response: return "MCP response did not match the request."
        case .remoteError: return "The MCP server returned a JSON-RPC error."
        }
    }
}

enum StellaMCPMethod: String, CaseIterable {
    case discover = "server/discover"
    case list = "resources/list"
    case read = "resources/read"
    case tools = "tools/list"
    case call = "tools/call"
}

enum StellaMCPCodec {
    static let version = "2026-07-28"
    static let limit = 128 * 1024

    static func selectedArguments(name: String, json: String) throws -> [String: Any] {
        guard (1...128).contains(name.utf8.count),
              name.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0) }),
              json.utf8.count <= 2048,
              let args = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
            throw StellaMCPError.invalid
        }
        return args
    }
    static func request(_ method: StellaMCPMethod, id: String, uri: String? = nil,
                        toolName: String? = nil, toolArguments: String? = nil) throws -> Data {
        guard UUID(uuidString: id) != nil else { throw StellaMCPError.invalid }
        var params: [String: Any] = ["_meta": [
            "io.modelcontextprotocol/protocolVersion": version,
            "io.modelcontextprotocol/clientInfo": ["name": "NetRunner", "version": "1.0"],
            "io.modelcontextprotocol/clientCapabilities": [String: Any]()
        ]]
        if method == .read {
            guard let uri, !uri.isEmpty, uri.utf8.count <= 1024,
                  !uri.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                  let parsed = URLComponents(string: uri), parsed.scheme != nil,
                  parsed.user == nil, parsed.password == nil else { throw StellaMCPError.invalid }
            params["uri"] = uri
        } else if uri != nil { throw StellaMCPError.invalid }
        if method == .call {
            guard let toolName, let toolArguments else { throw StellaMCPError.invalid }
            params["name"] = toolName
            params["arguments"] = try selectedArguments(name: toolName, json: toolArguments)
        } else if toolName != nil || toolArguments != nil { throw StellaMCPError.invalid }
        return try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id,
            "method": method.rawValue, "params": params], options: [.sortedKeys])
    }
    static func header(_ value: String) -> String {
        let safe = value.utf8.allSatisfy { (32...126).contains($0) }
            && value == value.trimmingCharacters(in: .whitespacesAndNewlines)
            && !(value.hasPrefix("=?base64?") && value.hasSuffix("?="))
        return safe ? value : "=?base64?" + Data(value.utf8).base64EncodedString() + "?="
    }

    // Server notifications are ignored, never executed. A foreign response or
    // server-initiated request is not accepted as the final result.
    static func decode(_ data: Data, id: String, allowNotification: Bool = false) throws -> [String: Any]? {
        guard data.count <= limit,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["jsonrpc"] as? String == "2.0" else { throw StellaMCPError.response }
        if allowNotification, object["id"] == nil, object["result"] == nil, object["error"] == nil,
           let method = object["method"] as? String, method.hasPrefix("notifications/") { return nil }
        guard object["id"] as? String == id, object["method"] == nil else { throw StellaMCPError.response }
        if object["error"] != nil { throw StellaMCPError.remoteError }
        guard let result = object["result"] as? [String: Any] else { throw StellaMCPError.response }
        if result["inputRequests"] != nil || (result["resultType"] != nil && result["resultType"] as? String != "complete") {
            throw StellaMCPError.unsupported
        }
        return result
    }

    // Incremental SSE parser with a total byte cap. Stops at the matching RPC response.
    struct SSE {
        private var line = Data()
        private var parts: [Data] = []
        private var bytes = 0
        private var previousCR = false
        mutating func accept(_ byte: UInt8, id: String) throws -> [String: Any]? {
            bytes += 1
            guard bytes <= StellaMCPCodec.limit else { throw StellaMCPError.oversized }
            if byte == 10 && previousCR { previousCR = false; return nil }
            previousCR = byte == 13
            if byte != 10 && byte != 13 { line.append(byte); return nil }
            let old = line
            line.removeAll(keepingCapacity: true)
            if old.isEmpty {
                guard !parts.isEmpty else { return nil }
                var event = Data()
                for (i, part) in parts.enumerated() {
                    if i > 0 { event.append(10) }
                    event.append(part)
                }
                parts = []
                return try StellaMCPCodec.decode(event, id: id, allowNotification: true)
            }
            if old.starts(with: Data("data:".utf8)) {
                var payload = old.dropFirst(5)
                if payload.first == 32 { payload = payload.dropFirst() }
                parts.append(Data(payload))
            } else if old == Data("data".utf8) { parts.append(Data()) }
            // Other SSE fields (including comments) have no executable meaning.
            return nil
        }
    }

    static func preview(_ result: [String: Any], method: StellaMCPMethod, selectedURI: String?) throws -> String {
        switch method {
        case .discover:
            guard let versions = result["supportedVersions"] as? [String],
                  versions.contains(version) else { throw StellaMCPError.unsupported }
            let capabilities = result["capabilities"] as? [String: Any] ?? [:]
            return "Server advertises support for MCP " + version + "; resources: " + (capabilities["resources"] != nil ? "advertised" : "not advertised") + ". Server metadata is self-reported, not independent identity evidence."
        case .list:
            guard let resources = result["resources"] as? [[String: Any]] else { throw StellaMCPError.response }
            let visible = resources.prefix(30).compactMap { item -> [String: String]? in
                guard let uri = item["uri"] as? String, uri.utf8.count <= 1024,
                      let name = item["name"] as? String else { return nil }
                return ["uri": uri, "name": String(name.prefix(160))]
            }
            let text = String(decoding: try JSONSerialization.data(withJSONObject: Array(visible), options: [.sortedKeys]), as: UTF8.self)
            return String(text.prefix(12000)) + "\nFirst page only; additional resources may exist. Configure a URI in settings before reading."
        case .tools:
            guard let tools = result["tools"] as? [[String: Any]] else { throw StellaMCPError.response }
            let names = tools.prefix(30).compactMap { item -> String? in
                guard let name = item["name"] as? String,
                      (try? selectedArguments(name: name, json: "{}")) != nil else { return nil }
                return name
            }
            return String(decoding: try JSONEncoder().encode(names), as: UTF8.self) + "\nFirst page only. Configure and review an operation yourself in settings; listing does not register tools."
        case .call:
            if result["isError"] != nil {
                guard let error = result["isError"] as? Bool else { throw StellaMCPError.response }
                if error { throw StellaMCPError.remoteError }
            }
            guard let contents = result["content"] as? [[String: Any]], contents.count <= 30 else { throw StellaMCPError.response }
            let text = contents.compactMap { item -> String? in
                guard item["type"] as? String == "text" else { return nil }
                return item["text"] as? String
            }.joined(separator: "\n\n")
            var preview = text
            if let structured = result["structuredContent"] {
                let data = try JSONSerialization.data(withJSONObject: structured, options: [.fragmentsAllowed, .sortedKeys])
                preview += "\n" + String(decoding: data, as: UTF8.self)
            }
            return "MCP server reported completion. External effects are not independently verified.\n" + String(preview.prefix(10000)) + "\nNon-text content was not opened or decoded."
        case .read:
            guard let selectedURI, let contents = result["contents"] as? [[String: Any]],
                  !contents.isEmpty, contents.count <= 12 else { throw StellaMCPError.response }
            var sections: [String] = []
            for content in contents {
                // Never accept a different resource or decode an arbitrary binary blob.
                guard content["uri"] as? String == selectedURI, let text = content["text"] as? String,
                      content["blob"] == nil else { throw StellaMCPError.unsupported }
                sections.append(text)
            }
            return String(sections.joined(separator: "\n\n").prefix(12000))
        }
    }
}
