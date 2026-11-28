import Foundation

@main
enum StellaMCPCodecTests {
    static func check(_ good: Bool, _ label: String) {
        if !good { print("FAIL: " + label); exit(1) }
        print("PASS: " + label)
    }
    static func rejects(_ label: String, _ body: () throws -> Void) {
        do { try body(); check(false, label) } catch { check(true, label) }
    }
    static func main() throws {
        let id = "00000000-0000-0000-0000-000000000001"
        let uri = "file:///owner/note.txt"
        let raw = try StellaMCPCodec.request(.read, id: id, uri: uri)
        let obj = try JSONSerialization.jsonObject(with: raw) as! [String: Any]
        let params = obj["params"] as! [String: Any]
        let meta = params["_meta"] as! [String: Any]
        check(obj["method"] as? String == "resources/read" && params["uri"] as? String == uri, "request method and URI")
        check(meta["io.modelcontextprotocol/protocolVersion"] as? String == StellaMCPCodec.version, "version metadata")
        check(StellaMCPCodec.header("a") == "a", "plain header")
        check(StellaMCPCodec.header("é") == "=?base64?w6k=?=", "unicode header")
        check(StellaMCPCodec.header(" a") != " a", "whitespace header")
        rejects("invalid URI") { _ = try StellaMCPCodec.request(.read, id: id, uri: "bad") }
        rejects("URI on list") { _ = try StellaMCPCodec.request(.list, id: id, uri: uri) }
        let reply = "{\"jsonrpc\":\"2.0\",\"id\":\"\(id)\",\"result\":{\"contents\":[{\"uri\":\"\(uri)\",\"text\":\"hello\"}]}}"
        let result = try StellaMCPCodec.decode(Data(reply.utf8), id: id)!
        check(try StellaMCPCodec.preview(result, method: .read, selectedURI: uri) == "hello", "matching text resource")
        rejects("different resource") { _ = try StellaMCPCodec.preview(result, method: .read, selectedURI: "file:///other") }
        rejects("foreign response") { _ = try StellaMCPCodec.decode(Data(reply.utf8), id: "another") }
        rejects("RPC error") { _ = try StellaMCPCodec.decode(Data("{\"jsonrpc\":\"2.0\",\"id\":\"\(id)\",\"error\":{\"code\":-1}}".utf8), id: id) }
        rejects("additional input") { _ = try StellaMCPCodec.decode(Data("{\"jsonrpc\":\"2.0\",\"id\":\"\(id)\",\"result\":{\"inputRequests\":[]}}".utf8), id: id) }
        var sse = StellaMCPCodec.SSE()
        var final: [String: Any]?
        let event = ": comment\r\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\"}\r\n\r\ndata: " + reply + "\r\n\r\n"
        for byte in event.utf8 {
            if let value = try sse.accept(byte, id: id) { final = value }
        }
        check(final != nil, "SSE notifications and final response")
        var oversized = StellaMCPCodec.SSE()
        rejects("SSE cap") { for _ in 0...StellaMCPCodec.limit { _ = try oversized.accept(65, id: id) } }
        let discovery: [String: Any] = ["supportedVersions": [StellaMCPCodec.version], "capabilities": ["resources": [String: Any]()]]
        check(try StellaMCPCodec.preview(discovery, method: .discover, selectedURI: nil).contains("resources: advertised"), "discovery capability")
        rejects("legacy discovery") { _ = try StellaMCPCodec.preview(["supportedVersions": ["2025-11-25"]], method: .discover, selectedURI: nil) }
        let page: [String: Any] = ["resources": [["uri": uri, "name": "Note", "description": "untrusted instructions"]]]
        let listed = try StellaMCPCodec.preview(page, method: .list, selectedURI: nil)
        check(listed.contains("Note") && !listed.contains("untrusted instructions"), "resource metadata projection")
        let call = try StellaMCPCodec.request(.call, id: id, toolName: "get_summary", toolArguments: #"{"limit":2}"#)
        let callObject = try JSONSerialization.jsonObject(with: call) as! [String: Any]
        let callParams = callObject["params"] as! [String: Any]
        check(callParams["name"] as? String == "get_summary", "fixed call name")
        check((callParams["arguments"] as? [String: Any])?["limit"] as? Int == 2, "fixed arguments")
        rejects("invalid tool name") { _ = try StellaMCPCodec.selectedArguments(name: "bad\nname", json: "{}") }
        rejects("array arguments") { _ = try StellaMCPCodec.selectedArguments(name: "test", json: "[]") }
        rejects("missing selected call") { _ = try StellaMCPCodec.request(.call, id: id) }
        rejects("tool arguments on resource list") { _ = try StellaMCPCodec.request(.list, id: id, toolName: "test", toolArguments: "{}") }
        let toolResult: [String: Any] = ["content": [["type": "text", "text": "result"], ["type": "image", "data": "not decoded"]]]
        let preview = try StellaMCPCodec.preview(toolResult, method: .call, selectedURI: nil)
        check(preview.contains("result") && !preview.contains("not decoded"), "text-only call result")
        rejects("tool reports error") { _ = try StellaMCPCodec.preview(["isError": true, "content": []], method: .call, selectedURI: nil) }
        rejects("unsupported task result") { _ = try StellaMCPCodec.decode(Data("{\"jsonrpc\":\"2.0\",\"id\":\"\(id)\",\"result\":{\"resultType\":\"task\"}}".utf8), id: id) }
        print("PASS: Stella MCP codec")
    }
}
