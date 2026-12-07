import XCTest
import CryptoKit
@testable import PhoneClawGateway

/// Values in memory, never the login Keychain.
final class MemoryKeyBackend: NetRunnerKeyBackend {
    var items: [String: (Data, NetRunnerKeyAccess)] = [:]
    func read(service: String, account: String, reason: String?) throws -> Data? { items["\(service)/\(account)"]?.0 }
    func write(_ data: Data, service: String, account: String, access: NetRunnerKeyAccess) throws {
        items["\(service)/\(account)"] = (data, access)
    }
    func delete(service: String, account: String) throws { items.removeValue(forKey: "\(service)/\(account)") }
    func exists(service: String, account: String) -> Bool { items["\(service)/\(account)"] != nil }
}

/// Software stand-in for the Secure Enclave sealer: same construction, ordinary P-256 key.
final class SoftwareSealer: NetRunnerKeySealer {
    let protection = "software (test)"
    let key = P256.KeyAgreement.PrivateKey()
    func seal(_ value: Data, slot: String) throws -> Data {
        let eph = P256.KeyAgreement.PrivateKey()
        let shared = try eph.sharedSecretFromKeyAgreement(with: key.publicKey)
        let k = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: eph.publicKey.x963Representation,
                                               sharedInfo: Data(slot.utf8), outputByteCount: 32)
        return eph.publicKey.x963Representation + (try AES.GCM.seal(value, using: k, authenticating: Data(slot.utf8)).combined!)
    }
    func open(_ sealed: Data, slot: String) throws -> Data {
        let sealed = Data(sealed)
        let peer = try P256.KeyAgreement.PublicKey(x963Representation: sealed.prefix(65))
        let shared = try key.sharedSecretFromKeyAgreement(with: peer)
        let k = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(sealed.prefix(65)),
                                               sharedInfo: Data(slot.utf8), outputByteCount: 32)
        do { return try AES.GCM.open(AES.GCM.SealedBox(combined: sealed.dropFirst(65)), using: k, authenticating: Data(slot.utf8)) }
        catch { throw NetRunnerKeyServiceError.sealedForAnotherSlot }
    }
}

final class NetRunnerKeyServiceTests: XCTestCase {
    var dir: URL!
    var backend: MemoryKeyBackend!
    let slot = NetRunnerKeySlot(service: "NetRunner.Test", account: "gateway", access: .afterFirstUnlock)

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        backend = MemoryKeyBackend()
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func service(sealer: NetRunnerKeySealer? = SoftwareSealer()) -> NetRunnerKeyService {
        NetRunnerKeyService(backend: backend, sealer: sealer, directory: dir)
    }

    func directoryBytes() -> Data {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.reduce(Data()) { $0 + ((try? Data(contentsOf: $1)) ?? Data()) }
    }

    func testStoredValueIsSealedAndReadsBack() throws {
        let svc = service()
        try svc.store("token-abcdefghijklmnop", in: slot)
        let raw = try XCTUnwrap(backend.items[slot.id]?.0)
        XCTAssertTrue(raw.starts(with: NetRunnerKeyService.sealedPrefix))
        XCTAssertNil(raw.range(of: Data("token-abcdefghijklmnop".utf8)))
        XCTAssertEqual("token-abcdefghijklmnop", try svc.revealString(slot))
        XCTAssertEqual(.afterFirstUnlock, backend.items[slot.id]?.1)
    }

    func testSealedValueIsBoundToItsSlot() throws {
        let sealer = SoftwareSealer()
        let svc = service(sealer: sealer)
        try svc.store("a-value", in: slot)
        let other = NetRunnerKeySlot(service: "NetRunner.Test", account: "other", access: .afterFirstUnlock)
        backend.items[other.id] = backend.items[slot.id]
        XCTAssertThrowsError(try svc.reveal(other))
    }

    func testLegacyPlainValueIsReadThenResealed() throws {
        backend.items[slot.id] = (Data("legacy-token".utf8), .afterFirstUnlock)
        let svc = service()
        XCTAssertEqual("legacy-token", try svc.revealString(slot))
        XCTAssertTrue(try XCTUnwrap(backend.items[slot.id]?.0).starts(with: NetRunnerKeyService.sealedPrefix))
        XCTAssertEqual("legacy-token", try svc.revealString(slot))
        XCTAssertEqual("reseal", svc.auditEntries().last?["action"])
    }

    func testWithoutHardwareValuesStayInTheKeychainOnly() throws {
        let svc = service(sealer: nil)
        try svc.store("plain-keychain", in: slot)
        XCTAssertEqual(Data("plain-keychain".utf8), backend.items[slot.id]?.0)
        XCTAssertEqual("plain-keychain", try svc.revealString(slot))
        XCTAssertEqual("Keychain (this device only)", svc.protection)
    }

    func testRotationVersionsAndForget() throws {
        let svc = service()
        try svc.store("one", in: slot)
        try svc.store("two", in: slot)
        XCTAssertEqual(2, svc.metadata()[slot.id]?.version)
        XCTAssertNotNil(svc.metadata()[slot.id]?.rotated)
        XCTAssertTrue(svc.contains(slot))
        try svc.forget(slot)
        XCTAssertFalse(svc.contains(slot))
        XCTAssertNil(try svc.reveal(slot))
        XCTAssertNil(svc.metadata()[slot.id])
        XCTAssertEqual(["store", "rotate", "forget"], svc.auditEntries().map { $0["action"] })
    }

    func testAuditAndIndexNeverHoldValuesAndDetectTampering() throws {
        let svc = service(sealer: nil)
        try svc.store("super-secret-value-123", in: slot, actor: "pairing")
        _ = try svc.reveal(slot)
        try svc.store("super-secret-value-456", in: slot, actor: "rotation")
        XCTAssertNil(directoryBytes().range(of: Data("super-secret-value".utf8)))
        XCTAssertEqual(true, svc.verifyAudit().0)
        let url = dir.appendingPathComponent("audit.jsonl")
        let text = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "pairing", with: "someone")
        try text.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(false, svc.verifyAudit().0)
    }

    func testDeviceWithHardwareNeverStoresUnsealed() throws {
        var attempts = 0
        let svc = NetRunnerKeyService(backend: backend, directory: dir, hardwareExpected: true,
                                      sealerFactory: { attempts += 1; return attempts < 2 ? nil : SoftwareSealer() })
        XCTAssertThrowsError(try svc.store("must-not-be-plain", in: slot))
        XCTAssertNil(backend.items[slot.id])
        try svc.store("sealed-now", in: slot)
        XCTAssertTrue(try XCTUnwrap(backend.items[slot.id]?.0).starts(with: NetRunnerKeyService.sealedPrefix))
    }

    func testSlotAndSizeBounds() {
        let svc = service()
        XCTAssertThrowsError(try svc.store("v", in: NetRunnerKeySlot(service: "bad service", account: "a", access: .whenUnlocked)))
        XCTAssertThrowsError(try svc.store("v", in: NetRunnerKeySlot(service: "NetRunner.Test", account: "", access: .whenUnlocked)))
        XCTAssertThrowsError(try svc.store(Data(), in: slot))
        XCTAssertThrowsError(try svc.store(Data(count: NetRunnerKeyService.maxValue + 1), in: slot))
    }

    /// The real enclave, when this Mac has one and lets the test process use it. The enclave key
    /// handle goes to the memory backend, never the login Keychain.
    func testSecureEnclaveSealerRoundTrip() throws {
        guard let sealer = NetRunnerSecureEnclaveSealer.make(backend: backend) else {
            throw XCTSkip("No Secure Enclave available to this process")
        }
        let sealed = try sealer.seal(Data("enclave-value".utf8), slot: slot.id)
        XCTAssertEqual(Data("enclave-value".utf8), try sealer.open(sealed, slot: slot.id))
        XCTAssertThrowsError(try sealer.open(sealed, slot: "NetRunner.Test/other"))
        XCTAssertNotNil(NetRunnerSecureEnclaveSealer.make(backend: backend), "handle reloads")
    }
}
