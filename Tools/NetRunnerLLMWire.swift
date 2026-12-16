import Foundation

// NetRunner Happy pillar — OpenAI-compatible chat wire (pure logic).
//
// The real request/stream codec for local-LLM endpoints (Ollama, llama.cpp, LM Studio, any
// OpenAI-compatible server) and for ACP agents that speak the chat-completions shape. This is
// the verifiable half of the adapter: building the request body and parsing the streamed
// Server-Sent-Events delta stream, including correct handling of chunk boundaries that split a
// line, role-only/empty deltas, and the terminal `[DONE]`. The thin URLSession/Process transport
// that carries these bytes is app-target and in the native-build register.
//
// Pure Foundation; compiled and unit-tested on its own by Scripts/netrunner_preflight.py.

public struct LLMChatMessage: Equatable, Sendable {
    public let role: String
    public let content: String
    public init(role: String, content: String) { self.role = role; self.content = content }
}

public struct LLMChatRequest: Equatable, Sendable {
    public let model: String
    public let messages: [LLMChatMessage]
    public let stream: Bool
    public init(model: String, messages: [LLMChatMessage], stream: Bool = true) {
        self.model = model; self.messages = messages; self.stream = stream
    }

    public func encodedBody() throws -> Data {
        let obj: [String: Any] = [
            "model": model,
            "stream": stream,
            "messages": messages.map { ["role": $0.role, "content": $0.content] }
        ]
        return try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
    }
}

public enum LLMStreamEvent: Equatable, Sendable {
    case delta(String)
    case done
}

/// Incremental SSE parser. Feed received bytes (possibly split anywhere); it returns the events
/// completed so far and keeps any partial line buffered for the next call.
public struct LLMStreamParser {
    private var buffer = Data()
    private var finished = false
    public init() {}

    public mutating func consume(_ data: Data) -> [LLMStreamEvent] {
        guard !finished else { return [] }
        buffer.append(data)
        var events: [LLMStreamEvent] = []
        let newline = UInt8(0x0a)
        while let idx = buffer.firstIndex(of: newline) {
            let lineData = buffer.subdata(in: buffer.startIndex..<idx)
            buffer = buffer.subdata(in: (idx + 1)..<buffer.endIndex)
            guard let event = Self.parseLine(lineData) else { continue }
            events.append(event)
            if event == .done { finished = true; break }
        }
        return events
    }

    private static func parseLine(_ lineData: Data) -> LLMStreamEvent? {
        guard var line = String(data: lineData, encoding: .utf8) else { return nil }
        line = line.trimmingCharacters(in: .whitespaces)
        guard line.hasPrefix("data:") else { return nil }               // ignore comments / blank lines
        let payload = line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return .done }
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let first = choices.first,
              let delta = first["delta"] as? [String: Any],
              let content = delta["content"] as? String,
              !content.isEmpty else {
            return nil   // role-only / empty / unrecognized deltas carry no text
        }
        return .delta(content)
    }
}
