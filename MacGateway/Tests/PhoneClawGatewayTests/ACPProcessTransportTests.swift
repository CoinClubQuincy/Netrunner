import XCTest
@testable import PhoneClawGateway

// Exercises the REAL stdio transport (ProcessACPTransport): it spawns an actual subprocess that
// speaks newline-delimited JSON-RPC, and ACPClient drives a full turn over it — proving the framing,
// the process pipes, and the client compose against a real OS process, not just an in-memory stub.
// The subprocess is a scripted stand-in for the owner's agent CLI; a real agent install is the only
// remaining ACP acceptance item.

private final class Flag: @unchecked Sendable {
    private let lock = NSLock(); private var v = false
    func set() { lock.lock(); v = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return v }
}

final class ACPProcessTransportTests: XCTestCase {

    func testEmptyLaunchThrows() {
        XCTAssertThrowsError(try ProcessACPTransport(launch: []))
    }

    func testDrivesACPClientOverRealSubprocess() async throws {
        func line(_ env: ACPEnvelope) throws -> String { String(decoding: try ACPCodec.encode(env), as: UTF8.self) }
        // The fake agent emits: initialize response, a consequential tool request, then the reply.
        let l0 = try line(.response(id: 0, result: .object(["protocolVersion": .string("1")])))
        let l1 = try line(.request(id: 100, method: "session/request_permission",
                                   params: .object(["tool": .string("deleteFile"), "consequential": .bool(true)])))
        let l2 = try line(.response(id: 1, result: .object(["text": .string("from subprocess")])))
        // JSON from ACPCodec is compact, double-quoted only — safe to wrap in single quotes in sh.
        let script = """
        #!/bin/sh
        printf '%s\\n' '\(l0)'
        printf '%s\\n' '\(l1)'
        printf '%s\\n' '\(l2)'
        sleep 2
        """
        let path = NSTemporaryDirectory() + "acp-fake-\(UUID().uuidString).sh"
        try script.write(toFile: path, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: path) }

        let descriptor = ACPAgentDescriptor(id: "fake", displayName: "Fake", launch: ["sh", path], transport: .stdio)
        let host = ProcessACPAgentHost(descriptor: descriptor)
        let transport = try host.openChannel()
        let gated = Flag()
        let client = ACPClient(descriptor: descriptor, transport: transport, authorize: { _, _ in gated.set(); return false })

        var session = ACPSession(id: "s")
        try await client.initialize(&session)
        let result = try await client.prompt("hello", session: &session, id: 1, viaVoice: false)
        XCTAssertEqual(result.string("text"), "from subprocess", "the real subprocess reply is received over stdio")
        XCTAssertTrue(gated.isSet, "the consequential tool was surfaced to Authority and denied")

        (transport as? ProcessACPTransport)?.terminate()
    }
}
