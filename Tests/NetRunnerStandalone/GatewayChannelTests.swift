import Foundation
import CryptoKit

// GatewayChannel v1 (LLM/Backends/Remote/GatewayChannel.swift): sealing, framing, replay and the
// fixed test vectors from Docs/GATEWAY_CHANNEL.md, which other implementations check against.
// The vector keys are 0x11 and 0x22 repeated: test values, never used outside these vectors.
@main
enum GatewayChannelTests {
    static func check(_ condition: Bool, _ label: String) {
        guard condition else { print("FAIL: " + label); exit(1) }
        print("PASS: " + label)
    }
    static func rejects(_ label: String, _ work: () throws -> Void) {
        do { try work(); check(false, label) } catch { check(true, label) }
    }

    static func main() throws {
        try vectors()
        try properties()
        print("Gateway channel tests passed.")
    }

    static func vectors() throws {
        let macKey = try P256.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 0x11, count: 32))
        let deviceKey = try P256.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 0x22, count: 32))
        let deviceNonce = Data(repeating: 0x33, count: 16), macNonce = Data(repeating: 0x44, count: 16)
        check(GatewayChannel.encode(macKey.publicKey)
              == "BAIX5hfwtkQ5KCePlpmeaaI6TywVK99tbN9m5bgCgtTtGUp968uXcS0t2jyoWqh2Wlb0X8dYWZZS8ol8ZTBuV5Q=", "vector: Mac public key")
        check(GatewayChannel.commitment(devicePublicKey: deviceKey.publicKey.x963Representation, deviceNonce: deviceNonce)
              == "b12704ced1a024978bc90ba3c76119a7d914621e883a661f4d51a3a87ea70c5a", "vector: commitment")
        check(GatewayChannel.comparisonCode(macID: "mac-vector", macPublicKey: macKey.publicKey.x963Representation,
                                            devicePublicKey: deviceKey.publicKey.x963Representation,
                                            deviceNonce: deviceNonce, macNonce: macNonce) == "929299", "vector: comparison code")
        // HPKE uses a fresh ephemeral key per request, so the vector is one recorded request
        // that every implementation must open to the same envelope and response key.
        let wire = Data(base64Encoded: "AEEE1+wgemPPMUTa5IQ96/KEW2FfowkaUUNbORiGI5DMjKB4n5uIzdZUEtAok5y3eNKWEvIQVfvtQc2Xl+0sUpqhH3F13R3xCndF10B3dxThH/mJkiAUqSlBavFMaJ+cY6ZeYejithrYkkkYLP/torm9CaU5TzjF07mmpvqzFvabVesg8FZQX8eEGcwS0Mt/2kmlGbhBDkkx2dd4+MKwkbLp3E2HW1adDIzeYaA=")!
        let opened = try GatewayChannel.open(wire, macKey: macKey, deviceKey: deviceKey.publicKey,
                                             macID: "mac-vector", deviceID: "device-vector")
        check(opened.envelope == GatewayChannel.Envelope(method: "GET", path: "/v1/hello", time: 1_800_000_000,
                                                          nonce: "AAAAAAAAAAAAAAAAAAAAAA==", body: nil), "vector: request opens")
        check(opened.responseKey.withUnsafeBytes { Data($0) }.base64EncodedString()
              == "qnTnYhjOhusMyaBrB6y+JCnqLDtJO6Sa7UaSQU5Pfo4=", "vector: response key")
        var sealer = GatewayChannel.FrameSealer(key: SymmetricKey(data: Data(repeating: 0x55, count: 32)))
        check(try sealer.seal(Data("head".utf8)).base64EncodedString() == "AAAAFQABGNlXB4l1fzHkCtHkziQ1rwmhEQ==", "vector: frame 0")
        check(try sealer.seal(Data(), final: true).base64EncodedString() == "AAAAEQEfOuicPlTXiB5j5faeDBQ8", "vector: final frame")
    }

    static func properties() throws {
        let mac = P256.KeyAgreement.PrivateKey(), device = P256.KeyAgreement.PrivateKey(), other = P256.KeyAgreement.PrivateKey()
        let envelope = GatewayChannel.makeEnvelope(method: "POST", path: "/v1/chat/completions", body: Data("{\"x\":1}".utf8))
        let sealed = try GatewayChannel.seal(envelope, macKey: mac.publicKey, deviceKey: device, macID: "M1", deviceID: "D1")
        let opened = try GatewayChannel.open(sealed.wire, macKey: mac, deviceKey: device.publicKey, macID: "M1", deviceID: "D1")
        check(opened.envelope == envelope && opened.responseKey == sealed.responseKey, "round trip, shared response key")
        check(opened.screenKey == sealed.screenKey, "round trip, shared screen key (pillar 6)")
        check(opened.screenKey != opened.responseKey, "screen key domain-separated from response key")
        rejects("another Mac cannot open") { _ = try GatewayChannel.open(sealed.wire, macKey: other, deviceKey: device.publicKey, macID: "M1", deviceID: "D1") }
        rejects("another device key refused") { _ = try GatewayChannel.open(sealed.wire, macKey: mac, deviceKey: other.publicKey, macID: "M1", deviceID: "D1") }
        rejects("device id bound") { _ = try GatewayChannel.open(sealed.wire, macKey: mac, deviceKey: device.publicKey, macID: "M1", deviceID: "D2") }
        rejects("Mac id bound") { _ = try GatewayChannel.open(sealed.wire, macKey: mac, deviceKey: device.publicKey, macID: "M2", deviceID: "D1") }
        var tampered = sealed.wire
        tampered[tampered.count - 1] ^= 1
        rejects("tampering detected") { _ = try GatewayChannel.open(tampered, macKey: mac, deviceKey: device.publicKey, macID: "M1", deviceID: "D1") }

        let replay = GatewayChannel.ReplayGuard()
        try replay.admit(opened)
        rejects("replay refused") { try replay.admit(opened) }
        let old = GatewayChannel.makeEnvelope(method: "GET", path: "/v1/models", body: nil, now: Date().addingTimeInterval(-600))
        let staleOpened = try GatewayChannel.open(
            GatewayChannel.seal(old, macKey: mac.publicKey, deviceKey: device, macID: "M1", deviceID: "D1").wire,
            macKey: mac, deviceKey: device.publicKey, macID: "M1", deviceID: "D1")
        rejects("stale clock refused") { try replay.admit(staleOpened) }

        var sealer = GatewayChannel.FrameSealer(key: sealed.responseKey)
        let stream = try sealer.seal(Data("head".utf8)) + sealer.seal(Data("chunk".utf8)) + sealer.seal(Data(), final: true)
        var opener = GatewayChannel.FrameOpener(key: opened.responseKey)
        var frames: [Data] = []
        for byte in stream { frames += try opener.feed(Data([byte])) }
        check(frames == [Data("head".utf8), Data("chunk".utf8), Data()], "frames reassemble byte by byte")
        try opener.finish()
        var cut = GatewayChannel.FrameOpener(key: opened.responseKey)
        _ = try cut.feed(stream.prefix(stream.count - 10))
        rejects("truncated stream detected") { try cut.finish() }
        var second = GatewayChannel.FrameSealer(key: sealed.responseKey)
        let f0 = try second.seal(Data("a".utf8)), f1 = try second.seal(Data("b".utf8))
        var reordered = GatewayChannel.FrameOpener(key: opened.responseKey)
        rejects("reordered frames refused") { _ = try reordered.feed(f1 + f0) }
        var forged = GatewayChannel.FrameOpener(key: SymmetricKey(size: .bits256))
        rejects("frames under another key refused") { _ = try forged.feed(stream) }

        let credentials = GatewayCredentials(macID: "M1", deviceID: "D1", macPublicKey: mac.publicKey, deviceKey: device,
                                             expiresAt: Date().addingTimeInterval(GatewayChannel.credentialLifetime))
        let decoded = GatewayCredentials(encoded: credentials.encoded())
        check(decoded?.deviceKey.rawRepresentation == device.rawRepresentation && decoded?.deviceID == "D1", "credential round trip")
        check(GatewayCredentials(encoded: "a-pre-v1-bearer-token") == nil, "a pre-v1 token is not a credential")
        check(!credentials.needsRotation && !credentials.expired, "fresh credential")
        let late = GatewayCredentials(macID: "M1", deviceID: "D1", macPublicKey: mac.publicKey, deviceKey: device,
                                      expiresAt: Date().addingTimeInterval(3 * 24 * 3600))
        check(late.needsRotation && !late.expired, "rotation due in the last week")
    }
}
