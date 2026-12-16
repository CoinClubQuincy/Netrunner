import Foundation

// Standalone suite for the OpenAI-compatible chat wire: request body shape and the streaming
// SSE delta parser, including chunk-split boundaries, role-only/empty deltas, and [DONE].
// Compiled by Scripts/netrunner_preflight.py with Tools/NetRunnerLLMWire.swift.

@main
enum NetRunnerLLMWireTests {
    static var passed = 0
    static func require(_ c: Bool, _ name: String) {
        if !c { FileHandle.standardError.write(Data(("FAILED: " + name + "\n").utf8)); exit(1) }
        passed += 1; print("PASS: " + name)
    }

    static func main() {
        requestBody()
        streamSimple()
        streamSplitAcrossChunks()
        streamIgnoresNoise()
        streamStopsAtDone()
        print("\nAll \(passed) NetRunner LLM-wire checks passed.")
    }

    static func requestBody() {
        let req = LLMChatRequest(model: "llama3.3",
                                 messages: [LLMChatMessage(role: "user", content: "hi")], stream: true)
        let data = try! req.encodedBody()
        let obj = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        require(obj["model"] as? String == "llama3.3", "wire: request carries the model")
        require(obj["stream"] as? Bool == true, "wire: request is a stream")
        let msgs = obj["messages"] as! [[String: Any]]
        require(msgs.first?["role"] as? String == "user" && msgs.first?["content"] as? String == "hi",
                "wire: request carries messages")
    }

    static func streamSimple() {
        var p = LLMStreamParser()
        let sse = """
        data: {"choices":[{"delta":{"content":"Hel"}}]}

        data: {"choices":[{"delta":{"content":"lo"}}]}

        data: [DONE]

        """
        let events = p.consume(Data(sse.utf8))
        require(events == [.delta("Hel"), .delta("lo"), .done], "wire: simple stream parses deltas then done")
    }

    static func streamSplitAcrossChunks() {
        var p = LLMStreamParser()
        // Split the byte stream at awkward points (mid-line, mid-JSON).
        let full = "data: {\"choices\":[{\"delta\":{\"content\":\"AB\"}}]}\ndata: {\"choices\":[{\"delta\":{\"content\":\"CD\"}}]}\n"
        let bytes = Array(full.utf8)
        var collected: [LLMStreamEvent] = []
        var i = 0
        while i < bytes.count {
            let end = min(i + 7, bytes.count)   // 7-byte chunks, boundaries fall mid-line
            collected += p.consume(Data(bytes[i..<end]))
            i = end
        }
        require(collected == [.delta("AB"), .delta("CD")], "wire: deltas reassemble across chunk boundaries")
    }

    static func streamIgnoresNoise() {
        var p = LLMStreamParser()
        let sse = """
        : this is an SSE comment
        data: {"choices":[{"delta":{"role":"assistant"}}]}
        data: {"choices":[{"delta":{"content":"X"}}]}

        """
        let events = p.consume(Data(sse.utf8))
        require(events == [.delta("X")], "wire: comments and role-only deltas are ignored")
    }

    static func streamStopsAtDone() {
        var p = LLMStreamParser()
        _ = p.consume(Data("data: [DONE]\n".utf8))
        let after = p.consume(Data("data: {\"choices\":[{\"delta\":{\"content\":\"late\"}}]}\n".utf8))
        require(after.isEmpty, "wire: nothing is parsed after [DONE]")
    }
}
