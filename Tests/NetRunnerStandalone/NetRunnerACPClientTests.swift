import Foundation

// Standalone suite for the ACP client session driver (ACPClient over a scripted in-memory
// transport). Proves a full session lifecycle drives the ACPSession state machine and the ACPCodec
// correctly, and that agent-initiated tool requests are routed through ACPPermissionGate: a
// consequential tool arriving during a voice-originated turn is NEVER auto-allowed — it is surfaced
// to Authority (the injected authorize closure) and answered with its verdict; a non-consequential
// tool is auto-allowed without ever consulting Authority. Pure Foundation; compiled by
// Scripts/netrunner_preflight.py with NetRunnerACP.swift + ACPClient.swift.

private final class ScriptedTransport: ACPByteTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var inbound: [Data]
    private var _sent: [ACPEnvelope] = []
    init(inbound: [ACPEnvelope]) { self.inbound = (try? inbound.map(ACPCodec.encode)) ?? [] }
    func send(_ message: Data) async throws {
        let env = try ACPCodec.decode(message)
        lock.lock(); _sent.append(env); lock.unlock()
    }
    func receive() async throws -> Data? {
        lock.lock(); defer { lock.unlock() }
        return inbound.isEmpty ? nil : inbound.removeFirst()
    }
    func sentResponses() -> [(id: Int, result: JSONValue)] {
        lock.lock(); defer { lock.unlock() }
        return _sent.compactMap { if case .response(let id, let r) = $0 { return (id, r) }; return nil }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var value = 0
    private(set) var lastReason = ""
    func hit(_ reason: String = "") { lock.lock(); value += 1; if !reason.isEmpty { lastReason = reason }; lock.unlock() }
}

@main
enum NetRunnerACPClientTests {
    static var passed = 0
    static func require(_ c: Bool, _ name: String) {
        if !c { FileHandle.standardError.write(Data(("FAILED: " + name + "\n").utf8)); exit(1) }
        passed += 1; print("PASS: " + name)
    }

    static let descriptor = ACPAgentDescriptor(id: "claude", displayName: "Claude",
                                               launch: ["claude", "--acp"], transport: .stdio)

    static func main() async {
        // --- Initialize ---
        let initT = ScriptedTransport(inbound: [.response(id: 0, result: .object(["protocolVersion": .string("1")]))])
        let client0 = ACPClient(descriptor: descriptor, transport: initT, authorize: { _, _ in true })
        var session = ACPSession(id: "s1")
        do {
            let r = try await client0.initialize(&session)
            require(r.string("protocolVersion") == "1", "initialize returns the agent result")
            require(session.state == .initialized, "session advances to .initialized")
        } catch { require(false, "initialize threw \(error)") }

        // --- Voice prompt with a consequential tool request → gated, denied by Authority ---
        let voiceT = ScriptedTransport(inbound: [
            .request(id: 100, method: "session/request_permission",
                     params: .object(["tool": .string("deleteFile"), "consequential": .bool(true)])),
            .response(id: 1, result: .object(["text": .string("done")])),
        ])
        let voiceAuth = Counter()
        let client1 = ACPClient(descriptor: descriptor, transport: voiceT, authorize: { _, reason in
            voiceAuth.hit(reason); return false   // owner denies
        })
        do {
            _ = try await client1.prompt("delete my files", session: &session, id: 1, viaVoice: true)
            require(voiceAuth.value == 1, "a consequential tool over voice is surfaced to Authority")
            require(voiceAuth.lastReason.contains("voice"), "the gate's reason names voice as never-authorization")
            require(voiceT.sentResponses().first { $0.id == 100 }?.result.bool("allow") == false,
                    "the denied tool is answered allow:false")
            require(session.state == .initialized, "the turn completes back to .initialized")
        } catch { require(false, "voice prompt threw \(error)") }

        // --- Typed prompt with a NON-consequential tool → auto-allowed, Authority never consulted ---
        let readT = ScriptedTransport(inbound: [
            .request(id: 200, method: "session/request_permission",
                     params: .object(["tool": .string("readFile"), "consequential": .bool(false)])),
            .response(id: 2, result: .object(["text": .string("ok")])),
        ])
        let readAuth = Counter()
        let client2 = ACPClient(descriptor: descriptor, transport: readT, authorize: { _, _ in readAuth.hit(); return true })
        do {
            _ = try await client2.prompt("read config", session: &session, id: 2, viaVoice: false)
            require(readAuth.value == 0, "a non-consequential tool is auto-allowed without Authority")
            require(readT.sentResponses().first { $0.id == 200 }?.result.bool("allow") == true,
                    "the read tool is answered allow:true")
        } catch { require(false, "typed prompt threw \(error)") }

        // --- Agent error on the turn id propagates ---
        let errT = ScriptedTransport(inbound: [.failure(id: 3, code: -32000, message: "boom")])
        let client3 = ACPClient(descriptor: descriptor, transport: errT, authorize: { _, _ in true })
        do {
            _ = try await client3.prompt("x", session: &session, id: 3, viaVoice: false)
            require(false, "an agent error should throw")
        } catch let e as ACPClientError {
            require(e == .agentError(code: -32000, message: "boom"), "agent error propagates as ACPClientError")
        } catch { require(false, "wrong error type \(error)") }

        // --- A closed transport mid-turn throws, not hangs ---
        let closedT = ScriptedTransport(inbound: [])
        let client4 = ACPClient(descriptor: descriptor, transport: closedT, authorize: { _, _ in true })
        var freshSession = ACPSession(id: "s2")
        try? freshSession.apply(.initialize)
        do {
            _ = try await client4.prompt("x", session: &freshSession, id: 9, viaVoice: false)
            require(false, "a closed transport should throw")
        } catch let e as ACPClientError {
            require(e == .transportClosed, "closed transport reports .transportClosed")
        } catch { require(false, "wrong error \(error)") }

        print("\nAll \(passed) NetRunner ACP client checks passed.")
    }
}
