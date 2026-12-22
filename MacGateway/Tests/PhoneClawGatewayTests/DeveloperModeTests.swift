import XCTest
import Network
import CryptoKit
@testable import PhoneClawGateway

/// Developer Validation Mode isolation rules (DEBUG builds only; release builds lack the type).
final class DeveloperModeTests: XCTestCase {
    private let sim = "8462378D-3671-4886-8E34-66923D516855"

    func testRequiresDeveloperFlagAndSimulatorUDID() {
        XCTAssertNotNil(try? DeveloperGateway.Options.parse(["gw", "--developer-mode", "--auto-pair-simulator", sim]).get())
        XCTAssertNil(try? DeveloperGateway.Options.parse(["gw", "--auto-pair-simulator", sim]).get(), "flag required")
        XCTAssertNil(try? DeveloperGateway.Options.parse(["gw", "--developer-mode"]).get(), "UDID required")
    }

    func testPhysicalDeviceUDIDRefused() {
        // Physical iPhone UDIDs are not UUIDs; the physical Duo can never be registered.
        XCTAssertNil(try? DeveloperGateway.Options.parse(["gw", "--developer-mode", "--auto-pair-simulator",
                                                          "00008160-00123D102250000A"]).get())
    }

    func testRealGatewayPortAndPrivilegedPortsRefused() {
        let base = ["gw", "--developer-mode", "--auto-pair-simulator", sim, "--port"]
        XCTAssertNil(try? DeveloperGateway.Options.parse(base + ["18080"]).get(), "never the real gateway's port")
        XCTAssertNil(try? DeveloperGateway.Options.parse(base + ["80"]).get())
        XCTAssertEqual(try? DeveloperGateway.Options.parse(base + ["18081"]).get().port, 18081)
    }

    func testAutoApprovesOnlyTheRegisteredSimulator() {
        let marker = DeveloperGateway.simulatorMarker(sim)
        XCTAssertTrue(DeveloperGateway.approves("iPhone 17 \(marker) — pairing code 123456", registeredUDID: sim))
        XCTAssertTrue(DeveloperGateway.approves("iPhone 17 \(marker)", registeredUDID: sim.lowercased()))
        XCTAssertFalse(DeveloperGateway.approves("Quincy's Duo — pairing code 123456", registeredUDID: sim))
        XCTAssertFalse(DeveloperGateway.approves("iPhone 17 [simulator 5366C45D-1C8C-4744-84A4-6708AA8085C0]",
                                                 registeredUDID: sim), "another simulator is refused")
        XCTAssertFalse(DeveloperGateway.approves("\(marker) evil — pairing code 1", registeredUDID: sim),
                       "the marker must end the name")
    }

    func testLoopbackOnly() {
        XCTAssertTrue(MacGateway.isLoopback(.hostPort(host: "127.0.0.1", port: 1)))
        XCTAssertTrue(MacGateway.isLoopback(.hostPort(host: "::1", port: 1)))
        XCTAssertFalse(MacGateway.isLoopback(.hostPort(host: "192.168.1.9", port: 1)))  // secret-scan: allow private-address: synthetic LAN address for the loopback filter
        XCTAssertFalse(MacGateway.isLoopback(.hostPort(host: "100.64.1.2", port: 1)))  // secret-scan: allow private-address: synthetic CGNAT address for the loopback filter
    }

    func testDeveloperStoreIsInMemory() {
        let suite = UserDefaults(suiteName: "devstore-\(UUID().uuidString)")!
        let store = SealedDeviceStore(macID: "dev-x", defaults: suite, inMemory: true)
        store.upsert(SealedDeviceRecord(deviceID: "d1", name: "sim", publicKeyB64: "k", pairedAt: Date(), expiresAt: Date()))
        XCTAssertEqual(store.all().count, 1)
        XCTAssertNil(suite.data(forKey: "PhoneClaw.gateway.sealedDevices.dev-x"), "nothing written to disk")
    }
}
