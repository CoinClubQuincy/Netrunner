import XCTest
import CryptoKit
@testable import PhoneClawGateway

/// The Mac identity key is created only when none exists. One that exists but cannot be read
/// (declined or timed-out Keychain prompt, locked Keychain) is never replaced: that would silently
/// break every pairing.
final class MacIdentityKeyTests: XCTestCase {
    final class GatedBackend: NetRunnerKeyBackend {
        let inner = MemoryKeyBackend()
        var readFails = false
        var writeFails = false
        var writes = 0
        func read(service: String, account: String, reason: String?) throws -> Data? {
            if readFails { throw NetRunnerKeyServiceError.storage(errSecInteractionNotAllowed) }
            return try inner.read(service: service, account: account, reason: reason)
        }
        func write(_ data: Data, service: String, account: String, access: NetRunnerKeyAccess) throws {
            if writeFails { throw NetRunnerKeyServiceError.storage(errSecNotAvailable) }
            writes += 1
            try inner.write(data, service: service, account: account, access: access)
        }
        func delete(service: String, account: String) throws { try inner.delete(service: service, account: account) }
        func exists(service: String, account: String) -> Bool { inner.exists(service: service, account: account) }
    }

    var backend: GatedBackend!
    var keys: NetRunnerKeyService!

    override func setUp() {
        backend = GatedBackend()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mac-id-\(UUID().uuidString)")
        keys = NetRunnerKeyService(backend: backend, sealer: nil, directory: dir)
    }

    func testFirstUseCreatesOnceThenReloadsTheSameKey() throws {
        let first = try MacIdentityKey.load(macID: "mac-1", keys: keys)
        let again = try MacIdentityKey.load(macID: "mac-1", keys: keys)
        XCTAssertEqual(first.rawRepresentation, again.rawRepresentation)
        XCTAssertEqual(backend.writes, 1)
    }

    func testUnreadableKeyIsRefusedAndNeverReplaced() throws {
        let original = try MacIdentityKey.load(macID: "mac-1", keys: keys)
        let writes = backend.writes
        backend.readFails = true
        XCTAssertThrowsError(try MacIdentityKey.load(macID: "mac-1", keys: keys)) {
            XCTAssertEqual($0 as? MacIdentityKey.LoadError, .unavailable)
        }
        XCTAssertEqual(backend.writes, writes, "no new key written over the existing one")
        backend.readFails = false
        XCTAssertEqual(try MacIdentityKey.load(macID: "mac-1", keys: keys).rawRepresentation,
                       original.rawRepresentation, "the original identity survives the failed read")
    }

    func testUndecodableKeyIsRefusedAndNeverReplaced() throws {
        try backend.inner.write(Data("not-a-key".utf8), service: "ai.phoneclaw.gateway.macIdentity",
                                account: "mac-1", access: .afterFirstUnlock)
        XCTAssertThrowsError(try MacIdentityKey.load(macID: "mac-1", keys: keys))
        XCTAssertEqual(backend.writes, 0)
    }

    func testKeyThatCannotBeStoredIsNotUsed() {
        backend.writeFails = true
        XCTAssertThrowsError(try MacIdentityKey.load(macID: "mac-1", keys: keys)) {
            XCTAssertEqual($0 as? MacIdentityKey.LoadError, .notStored)
        }
    }
}
