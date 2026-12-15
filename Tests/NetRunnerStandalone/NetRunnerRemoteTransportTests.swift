import Foundation
import CryptoKit

// Standalone regression suite for pillar 5's verifiable transport core: the fail-closed sealed
// selector and the nr-screen/1 media channel. Compiled with GatewayChannel.swift and
// NetRunnerRemoteTransport.swift.

@main
enum NetRunnerRemoteTransportTests {
    static var passed = 0
    static func require(_ c: Bool, _ name: String) {
        if !c { FileHandle.standardError.write(Data(("FAILED: " + name + "\n").utf8)); exit(1) }
        passed += 1; print("PASS: " + name)
    }

    static func main() {
        selectorFailsClosed()
        mediaRoundTrip()
        mediaWrongSessionRefused()
        mediaKeyIsDomainSeparated()
        print("\nAll \(passed) NetRunner transport checks passed.")
    }

    static func selectorFailsClosed() {
        require(NetRunnerRemoteTransport.decide(sealedChannelReady: true, credentialsExpired: false) == .useSealed,
                "transport: sealed channel ready -> useSealed")
        if case .unavailable = NetRunnerRemoteTransport.decide(sealedChannelReady: false, credentialsExpired: false) {
            require(true, "transport: no sealed channel -> unavailable (no fallback)")
        } else { require(false, "transport: missing channel must be unavailable") }
        if case .unavailable(let reason) = NetRunnerRemoteTransport.decide(sealedChannelReady: true, credentialsExpired: true) {
            require(reason.contains("expired"), "transport: expired credentials -> unavailable")
        } else { require(false, "transport: expired credentials must be unavailable") }
    }

    static func mediaRoundTrip() {
        let session = SymmetricKey(size: .bits256)
        var sealer = NetRunnerMediaChannel.makeSealer(sessionKey: session)
        var opener = NetRunnerMediaChannel.makeOpener(sessionKey: session)
        let frames = [Data("frame-a".utf8), Data("frame-b".utf8), Data("frame-c".utf8)]
        var wire = Data()
        for (i, f) in frames.enumerated() { wire.append(try! sealer.seal(f, final: i == frames.count - 1)) }
        let opened = try! opener.feed(wire)
        require(opened == frames, "media: frames reassemble byte-for-byte over the media key")
    }

    static func mediaWrongSessionRefused() {
        let session = SymmetricKey(size: .bits256)
        var sealer = NetRunnerMediaChannel.makeSealer(sessionKey: session)
        let wire = try! sealer.seal(Data("secret-pixels".utf8), final: true)
        var otherOpener = NetRunnerMediaChannel.makeOpener(sessionKey: SymmetricKey(size: .bits256))
        var refused = false
        do { _ = try otherOpener.feed(wire) } catch { refused = true }
        require(refused, "media: a different session's media key cannot open the frames (fail-closed)")
    }

    static func mediaKeyIsDomainSeparated() {
        // The media key must differ from using the session key directly as a frame key.
        let session = SymmetricKey(size: .bits256)
        var mediaSealer = NetRunnerMediaChannel.makeSealer(sessionKey: session)
        let wire = try! mediaSealer.seal(Data("pixels".utf8), final: true)
        var rawKeyOpener = GatewayChannel.FrameOpener(key: session)   // raw session key, not the derived media key
        var refused = false
        do { _ = try rawKeyOpener.feed(wire) } catch { refused = true }
        require(refused, "media: media key is domain-separated from the raw session key")
    }
}
