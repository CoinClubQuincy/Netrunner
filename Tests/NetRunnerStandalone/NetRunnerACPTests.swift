import Foundation

// Standalone regression suite for the Happy/ACP pillar core: JSON value model, JSON-RPC 2.0
// envelope codec, session state machine, agent descriptor, and the tool-permission gate.
// Compiled by Scripts/netrunner_preflight.py with Tools/NetRunnerACP.swift.

@main
enum NetRunnerACPTests {
    static var passed = 0

    static func require(_ condition: Bool, _ name: String) {
        if !condition {
            FileHandle.standardError.write(Data(("FAILED: " + name + "\n").utf8))
            exit(1)
        }
        passed += 1
        print("PASS: " + name)
    }

    static func main() {
        jsonValueRoundTrip()
        codecRequest()
        codecResponseNotificationError()
        codecRejectsBadInput()
        sessionHappyPath()
        sessionRejectsInvalidTransitions()
        agentDescriptorHasNoCredentialSurface()
        permissionGate()
        print("\nAll \(passed) NetRunner ACP checks passed.")
    }

    static func jsonValueRoundTrip() {
        let original: [String: Any] = ["s": "hi", "n": 3, "b": true, "nul": NSNull(),
                                       "arr": [1, 2, 3], "obj": ["x": false]]
        let v = JSONValue.from(original)
        // from(toAny(v)) must be stable regardless of key order.
        require(JSONValue.from(v.toAny()) == v, "json: round trip stable")
        require(v == .object(["s": .string("hi"), "n": .number(3), "b": .bool(true),
                              "nul": .null, "arr": .array([.number(1), .number(2), .number(3)]),
                              "obj": .object(["x": .bool(false)])]), "json: structural equality")
    }

    static func codecRequest() {
        let env = ACPEnvelope.request(id: 7, method: "session/prompt",
                                      params: .object(["text": .string("ls")]))
        let data = try! ACPCodec.encode(env)
        let back = try! ACPCodec.decode(data)
        require(back == env, "codec: request round trip")
    }

    static func codecResponseNotificationError() {
        let resp = ACPEnvelope.response(id: 7, result: .object(["ok": .bool(true)]))
        require(try! ACPCodec.decode(try! ACPCodec.encode(resp)) == resp, "codec: response round trip")

        let note = ACPEnvelope.notification(method: "session/update", params: .array([.string("tok")]))
        require(try! ACPCodec.decode(try! ACPCodec.encode(note)) == note, "codec: notification round trip")

        let err = ACPEnvelope.failure(id: 7, code: -32601, message: "method not found")
        require(try! ACPCodec.decode(try! ACPCodec.encode(err)) == err, "codec: error round trip")
    }

    static func codecRejectsBadInput() {
        // Missing jsonrpc version.
        let badVersion = try! JSONSerialization.data(withJSONObject: ["id": 1, "method": "x"])
        var threwVersion = false
        do { _ = try ACPCodec.decode(badVersion) } catch ACPCodecError.wrongVersion { threwVersion = true } catch {}
        require(threwVersion, "codec: missing jsonrpc version rejected")

        var threwMalformed = false
        do { _ = try ACPCodec.decode(Data("not json".utf8)) } catch ACPCodecError.malformedJSON { threwMalformed = true } catch {}
        require(threwMalformed, "codec: malformed JSON rejected")

        let notObject = try! JSONSerialization.data(withJSONObject: [1, 2, 3])
        var threwShape = false
        do { _ = try ACPCodec.decode(notObject) } catch ACPCodecError.notAnObject { threwShape = true } catch {}
        require(threwShape, "codec: non-object rejected")
    }

    static func sessionHappyPath() {
        var s = ACPSession(id: "a")
        require(s.state == .created, "session: starts created")
        try! s.apply(.initialize); require(s.state == .initialized, "session: initialized")
        try! s.apply(.startPrompt); require(s.state == .active, "session: active")
        try! s.apply(.completeTurn); require(s.state == .initialized, "session: back to initialized")
        try! s.apply(.startPrompt); try! s.apply(.cancel); require(s.state == .cancelled, "session: cancelled")
        try! s.apply(.resume); require(s.state == .initialized, "session: resumed")
        try! s.apply(.end); require(s.state == .ended, "session: ended")
    }

    static func sessionRejectsInvalidTransitions() {
        var s = ACPSession(id: "b")
        var threw = false
        do { try s.apply(.startPrompt) } catch { threw = true }   // can't prompt before initialize
        require(threw, "session: prompt before initialize rejected")
        require(s.state == .created, "session: state unchanged after rejected transition")

        try! s.apply(.initialize)
        var threw2 = false
        do { try s.apply(.completeTurn) } catch { threw2 = true }  // can't complete a turn that never started
        require(threw2, "session: completeTurn while idle rejected")
    }

    static func agentDescriptorHasNoCredentialSurface() {
        let d = ACPAgentDescriptor(id: "claude", displayName: "Claude Code",
                                   launch: ["claude", "--acp"], transport: .stdio)
        require(d.launch == ["claude", "--acp"], "agent: launches the owner's own authenticated CLI")
        require(d.transport == .stdio, "agent: stdio transport")
        let ollama = ACPAgentDescriptor(id: "ollama", displayName: "Ollama",
                                        launch: [], transport: .openAICompatible(baseURL: "http://127.0.0.1:11434"))
        require(ollama.transport == .openAICompatible(baseURL: "http://127.0.0.1:11434"), "agent: local OpenAI-compatible endpoint")
    }

    static func permissionGate() {
        let readOnly = ACPToolRequest(agentID: "claude", tool: "read_file", consequential: false, viaVoice: true)
        require(ACPPermissionGate.decide(readOnly) == .allow, "perm: non-consequential allowed")

        let danger = ACPToolRequest(agentID: "claude", tool: "run_shell", consequential: true, viaVoice: false)
        if case .requireAuthorization = ACPPermissionGate.decide(danger) {
            require(true, "perm: consequential needs authorization")
        } else { require(false, "perm: consequential must require authorization") }

        let voiceDanger = ACPToolRequest(agentID: "claude", tool: "deploy", consequential: true, viaVoice: true)
        if case .requireAuthorization(let reason) = ACPPermissionGate.decide(voiceDanger) {
            require(reason.contains("voice"), "perm: voice never authorizes a consequential tool")
        } else { require(false, "perm: voice+consequential must require authorization") }
    }
}
