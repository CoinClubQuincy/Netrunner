import XCTest
import Foundation
@testable import PhoneClawGateway

// Actual AIP 0.1 objective submission through the deterministic reference runtime (interop/aip),
// driven by NetRunnerAIPClient — not just the governance state machine. The Python reference runtime
// runs on loopback with no auth; the client discovers its manifest, submits a governed objective,
// follows it to a terminal state, answers approvals with the exact request hash, and reads evidence.
// This proves canonical-digest parity (R1) against a real runtime and the exact-approval rule (R4).
final class AIPReferenceRuntimeTests: XCTestCase {

    /// Spawns `aip_reference_runtime.py --port 0 --no-auth`, returns its loopback origin.
    private final class Runtime {
        let process = Process()
        let origin: URL
        init() throws {
            // <root>/MacGateway/Tests/PhoneClawGatewayTests/<thisfile> -> up 4 to repo root.
            var root = URL(fileURLWithPath: #filePath)
            for _ in 0..<4 { root.deleteLastPathComponent() }
            let script = root.appendingPathComponent("interop/aip/tools/aip_reference_runtime.py")
            guard FileManager.default.fileExists(atPath: script.path) else {
                throw XCTSkip("AIP reference runtime not found at \(script.path)")
            }
            let out = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["python3", script.path, "--port", "0", "--no-auth"]
            process.standardOutput = out
            process.standardError = Pipe()
            try process.run()
            // Read the startup line to learn the chosen port.
            let deadline = Date().addingTimeInterval(15)
            var buffer = ""
            var port: Int?
            while Date() < deadline {
                let data = out.fileHandleForReading.availableData
                if data.isEmpty { Thread.sleep(forTimeInterval: 0.05); continue }
                buffer += String(decoding: data, as: UTF8.self)
                if let range = buffer.range(of: "127.0.0.1:") {
                    let tail = buffer[range.upperBound...]
                    let digits = tail.prefix { $0.isNumber }
                    if let p = Int(digits) { port = p; break }
                }
            }
            guard let port else { process.terminate(); throw XCTSkip("reference runtime did not report a port") }
            origin = URL(string: "http://127.0.0.1:\(port)")!
        }
        func stop() { if process.isRunning { process.terminate() } }
    }

    private func report(_ contains: String = "Agency") -> NetRunnerAIP.AcceptanceCriterion {
        .init(id: "report", detail: "A Markdown report exists and names at least one agency.",
              kind: .artifact, mediaType: "text/markdown", contains: contains)
    }
    private func publish() -> NetRunnerAIP.AcceptanceCriterion {
        .init(id: "published", detail: "The report is published.", kind: .capability, capability: "files.publish")
    }
    private func rid() -> String { "req-" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "") }

    func testArtifactObjectiveReachesVerifiedWithDigestParity() async throws {
        let rt = try Runtime(); defer { rt.stop() }
        let client = NetRunnerAIPClient(origin: rt.origin, token: nil)
        let manifest = try await client.discover()
        XCTAssertEqual(manifest.profile, "reference")

        let req = NetRunnerAIP.ObjectiveRequest(clientRequestID: rid(), title: "Weekly report",
            intent: "Produce a weekly report.", acceptance: [report()], maxEffect: .record)
        let (status, submitted) = try await client.submit(req, to: manifest)
        XCTAssertEqual(status, 201)
        // R1: the runtime's acceptance_digest equals the client's canonical digest.
        XCTAssertEqual(submitted["acceptance_digest"] as? String, req.acceptanceDigest,
                       "acceptance digest must match the runtime's canonical digest")

        let final = try await client.runToTerminal(req, approve: true, to: manifest)
        XCTAssertEqual(final["state"] as? String, "verified")
        guard let id = final["id"] as? String else { return XCTFail("no id") }
        let evidence = try await client.evidence(id, manifest)
        XCTAssertTrue(evidence.contains { $0["acceptance_id"] as? String == "report" && $0["result"] as? String == "pass" },
                      "verified objective must carry pass evidence for each criterion")
    }

    func testStellaBuiltObjectiveReachesVerified() async throws {
        // The shared authoring path: a surface (Stella/Cyberdeck/agent/CLI) describes work as an
        // ObjectiveSpec, NetRunnerAIP.build validates it, and it drives to verified through the runtime.
        let rt = try Runtime(); defer { rt.stop() }
        let client = NetRunnerAIPClient(origin: rt.origin, token: nil)
        let manifest = try await client.discover()
        let spec = NetRunnerAIP.ObjectiveSpec(title: "Weekly report", intent: "Produce a weekly report.",
                                              acceptance: [report()], maxEffect: .record)
        guard case .success(let req) = NetRunnerAIP.build(spec) else { return XCTFail("spec did not build") }
        let final = try await client.runToTerminal(req, approve: true, to: manifest)
        XCTAssertEqual(final["state"] as? String, "verified", "a Stella-built objective reaches verified")
    }

    func testApprovalPathReachesVerifiedWithExactHash() async throws {
        let rt = try Runtime(); defer { rt.stop() }
        let client = NetRunnerAIPClient(origin: rt.origin, token: nil)
        let manifest = try await client.discover()
        let req = NetRunnerAIP.ObjectiveRequest(clientRequestID: rid(), title: "Publish report",
            intent: "Produce and publish.", acceptance: [report(), publish()], maxEffect: .consequential)
        let final = try await client.runToTerminal(req, approve: true, to: manifest)
        XCTAssertEqual(final["state"] as? String, "verified", "approved consequential publish reaches verified")
        guard let id = final["id"] as? String else { return XCTFail("no id") }
        let evidence = try await client.evidence(id, manifest)
        XCTAssertTrue(evidence.contains { $0["acceptance_id"] as? String == "published" && $0["result"] as? String == "pass" })
    }

    func testDeniedApprovalFails() async throws {
        let rt = try Runtime(); defer { rt.stop() }
        let client = NetRunnerAIPClient(origin: rt.origin, token: nil)
        let manifest = try await client.discover()
        let req = NetRunnerAIP.ObjectiveRequest(clientRequestID: rid(), title: "Publish report",
            intent: "Produce and publish.", acceptance: [report(), publish()], maxEffect: .consequential)
        let final = try await client.runToTerminal(req, approve: false, to: manifest)
        XCTAssertEqual(final["state"] as? String, "failed", "a denied approval ends the objective as failed")
    }

    func testAuthorityBelowConsequentialBlocksAndIsNeverOffered() async throws {
        let rt = try Runtime(); defer { rt.stop() }
        let client = NetRunnerAIPClient(origin: rt.origin, token: nil)
        let manifest = try await client.discover()
        // A publish objective whose authority is only `record`: R4 server-side refuses it (blocked,
        // kind authority) rather than offering an approval above authority.
        let req = NetRunnerAIP.ObjectiveRequest(clientRequestID: rid(), title: "Publish report",
            intent: "Produce and publish.", acceptance: [report(), publish()], maxEffect: .record)
        let (_, submitted) = try await client.submit(req, to: manifest)
        guard let id = submitted["id"] as? String else { return XCTFail("no id") }
        var blocked: [String: Any]?
        for _ in 0..<200 {
            let o = try await client.objective(id, manifest)
            if o["state"] as? String == "blocked" { blocked = o; break }
            if ["verified", "failed", "cancelled", "outcome_unknown", "awaiting_approval"].contains(o["state"] as? String ?? "") {
                return XCTFail("expected blocked, got \(o["state"] as? String ?? "?")")
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let blockers = (blocked?["blockers"] as? [[String: Any]]) ?? []
        XCTAssertTrue(blockers.contains { $0["kind"] as? String == "authority" },
                      "publishing above max_effect must be refused as a blocker, never offered for approval")
    }
}
