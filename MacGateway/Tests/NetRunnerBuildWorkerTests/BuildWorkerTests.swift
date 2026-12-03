import XCTest
import CryptoKit
@testable import NetRunnerBuildWorker

/// No isolation: used only to test authorization, process-group timeout and receipts.
struct DirectBackend: IsolationBackend {
    let name = "direct-test"
    func wrap(argv: [String], workspace: String, tmp: String, home: String) throws -> [String] { argv }
}

final class BuildWorkerTests: XCTestCase {
    var root: URL!
    var workspace: String { root.appendingPathComponent("ws").path }
    var receipts: String { root.appendingPathComponent("receipts").path }

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("nrbw-" + UUID().uuidString)
        try FileManager.default.createDirectory(atPath: root.appendingPathComponent("ws").path, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func worker(_ granted: [String], timeout: TimeInterval = 60, backend: IsolationBackend = SeatbeltBackend()) -> BuildWorker {
        BuildWorker(config: BuildWorkerConfig(workspace: workspace, granted: granted, receiptsDir: receipts, timeout: timeout),
                    backend: backend)
    }

    func receipt(_ r: BuildReceipt) throws -> BuildReceipt {
        let d = try Data(contentsOf: URL(fileURLWithPath: receipts + "/" + r.id + ".json"))
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try dec.decode(BuildReceipt.self, from: d)
    }

    // MARK: Authorization

    func testOnlyExactGrantedCommandsRun() throws {
        let w = worker(["swift test"])
        XCTAssertEqual(try w.authorize("swift test"), ["swift", "test"])
        XCTAssertThrowsError(try w.authorize("swift build")) { XCTAssertEqual($0 as? BuildWorkerError, .notGranted("swift build")) }
        XCTAssertThrowsError(try w.authorize("swift test --filter X"))
        for bad in ["swift test; rm -rf ~", "swift test && curl x", "swift test | tee y", "swift test > /etc/x",
                    "$(swift test)", "swift test `id`"] {
            XCTAssertThrowsError(try w.authorize(bad)) { XCTAssertEqual($0 as? BuildWorkerError, .unsafe(bad.trimmingCharacters(in: .whitespaces))) }
        }
    }

    func testUnapprovedCommandIsRefusedAndRecorded() throws {
        let (r, out) = worker(["swift test"]).run("rm -rf ws")
        XCTAssertNotNil(r.refused)
        XCTAssertNil(r.exitCode)
        XCTAssertEqual(out, "")
        let saved = try receipt(r)
        XCTAssertEqual(saved.id, r.id, "refusals leave a durable receipt too")
        XCTAssertEqual(saved.refused, r.refused)
        XCTAssertTrue(FileManager.default.fileExists(atPath: workspace), "nothing ran")
    }

    // MARK: Process control and receipts

    func testTimeoutKillsTheWholeProcessGroup() throws {
        // `sleep 30` stands in for a hung build; the group is killed at the deadline.
        let t0 = Date()
        let (r, _) = worker(["sleep 30"], timeout: 1, backend: DirectBackend()).run("sleep 30")
        XCTAssertTrue(r.timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(t0), 10)
        XCTAssertNotEqual(r.exitCode, 0)
    }

    func testReceiptDigestMatchesRecordedOutput() throws {
        let (r, out) = worker(["echo hello"], backend: DirectBackend()).run("echo hello")
        XCTAssertEqual(r.exitCode, 0)
        XCTAssertEqual(out, "hello\n")
        let saved = try Data(contentsOf: URL(fileURLWithPath: r.outputPath))
        XCTAssertEqual(SHA256.hash(data: saved).map { String(format: "%02x", $0) }.joined(), r.outputSHA256)
        XCTAssertEqual(try receipt(r).command, "echo hello")
    }

    func testEnvironmentIsSanitized() throws {
        setenv("NR_TEST_SECRET", "should-not-leak", 1)
        let (r, out) = worker(["env"], backend: DirectBackend()).run("env")
        XCTAssertEqual(r.exitCode, 0)
        XCTAssertFalse(out.contains("NR_TEST_SECRET"))
        XCTAssertFalse(out.contains("SSH_AUTH_SOCK"))
        XCTAssertTrue(out.contains("NETRUNNER_BUILD_WORKER=1"))
    }

    // MARK: Seatbelt isolation (real backend)

    func testSeatbeltAllowsWorkspaceWrites() throws {
        let (r, _) = worker(["touch inside.txt"]).run("touch inside.txt")
        XCTAssertEqual(r.exitCode, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: workspace + "/inside.txt"))
    }

    func testSeatbeltBlocksWritesOutsideTheWorkspace() throws {
        let outside = root.appendingPathComponent("outside.txt").path   // parent of the workspace
        let home = NSHomeDirectory() + "/nr-build-worker-escape-test"
        for target in [outside, home] {
            let (r, _) = worker(["touch " + target]).run("touch " + target)
            XCTAssertNotEqual(r.exitCode, 0, target)
            XCTAssertFalse(FileManager.default.fileExists(atPath: target), target)
        }
    }

    func testSeatbeltBlocksCredentialReads() throws {
        for dir in [".ssh", ".claude", ".aws", "Library/Keychains"] {
            let path = NSHomeDirectory() + "/" + dir
            guard FileManager.default.fileExists(atPath: path) else { continue }
            let (r, _) = worker(["ls " + path]).run("ls " + path)
            XCTAssertNotEqual(r.exitCode, 0, "read of ~/\(dir) must be refused")
        }
    }

    func testSeatbeltBlocksNetwork() throws {
        let (r, _) = worker(["curl -s -m 5 -o /dev/null https://example.com"]).run("curl -s -m 5 -o /dev/null https://example.com")
        XCTAssertNotEqual(r.exitCode, 0)
        XCTAssertEqual(r.backend, "seatbelt")
    }
}
