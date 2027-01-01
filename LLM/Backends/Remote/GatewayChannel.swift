import Foundation
import CryptoKit

// MARK: - NetRunner gateway channel, version 1
//
// How a phone (or desktop) and a NetRunner Gateway Mac pair and then talk. Docs/GATEWAY_CHANNEL.md
// is the specification; this file is its reference implementation, shared by the gateway (server)
// and the app (client) so both ends are the same code.
//
// Pairing exchanges long-term P-256 key-agreement public keys. The phone commits to its key
// before it sees the Mac's, the Mac sends a fresh nonce, and both screens show the same 6-digit
// code derived from both keys and both nonces; the owner approves on the Mac only when the codes
// match. A machine in the middle would have to fix its keys before seeing the values that decide
// the code, so it gets one guess in a million.
//
// Every request after pairing is sealed with HPKE (RFC 9180) in auth mode,
// DHKEM(P-256, HKDF-SHA256) with AES-256-GCM: only the paired Mac can open it, and opening it
// proves which paired device sent it. There is no bearer token to steal or replay. Each request
// carries a time and nonce inside the sealed envelope and the gateway refuses repeats. The
// response is a sequence of AES-256-GCM frames under a key exported from that request's HPKE
// context, so only the Mac that opened the request can answer it, and a cut-short stream is
// detected because the last frame is marked final.

enum GatewayChannel {
    static let version = "nr-gateway/1"
    static let suite = HPKE.Ciphersuite.P256_SHA256_AES_GCM_256
    static let maxClockSkew: TimeInterval = 120
    /// A device credential is valid this long after pairing or its last rotation.
    static let credentialLifetime: TimeInterval = 30 * 24 * 3600
    /// Clients rotate their key once less than this much lifetime is left.
    static let rotateWithin: TimeInterval = 7 * 24 * 3600
    /// After a rotation the previous key keeps working this long, in case the reply was lost.
    static let rotationGrace: TimeInterval = 24 * 3600
    static let maxFrame = 1 << 20
    static let sealedContentType = "application/vnd.netrunner.sealed"
    static let framedContentType = "application/vnd.netrunner.frames"
    /// Codes of the sealed 401 answers that end a pairing on the device: the Mac revoked it, or
    /// its credential expired. Only these, sealed, may delete a pairing (never an unsealed reply).
    static let revokedCode = "device.revoked"
    static let expiredCode = "credentials.expired"

    enum Failure: Error, Equatable {
        case malformed
        case authentication
        case replayed
        case staleClock
        case tooLarge
        case truncated
    }

    static func info(macID: String, deviceID: String) -> Data {
        Data("\(version)|\(macID)|\(deviceID)".utf8)
    }

    // MARK: Keys

    static func encode(_ key: P256.KeyAgreement.PublicKey) -> String {
        key.x963Representation.base64EncodedString()
    }

    static func publicKey(_ text: String) throws -> P256.KeyAgreement.PublicKey {
        guard let raw = Data(base64Encoded: text), raw.count == 65 else { throw Failure.malformed }
        do { return try P256.KeyAgreement.PublicKey(x963Representation: raw) } catch { throw Failure.malformed }
    }

    static func randomBytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) })
    }

    // MARK: Pairing

    /// What the phone sends before it learns anything about the Mac.
    static func commitment(devicePublicKey: Data, deviceNonce: Data) -> String {
        hex(SHA256.hash(data: Data("nr-pair-commit/1".utf8) + lengthPrefixed(devicePublicKey) + lengthPrefixed(deviceNonce)))
    }

    /// The 6-digit code both screens show.
    static func comparisonCode(macID: String, macPublicKey: Data, devicePublicKey: Data,
                               deviceNonce: Data, macNonce: Data) -> String {
        let digest = SHA256.hash(data: Data("nr-pair-code/1".utf8) + lengthPrefixed(Data(macID.utf8))
                                 + lengthPrefixed(macPublicKey) + lengthPrefixed(devicePublicKey)
                                 + lengthPrefixed(deviceNonce) + lengthPrefixed(macNonce))
        let bytes = Array(digest)
        let value = (UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])) % 1_000_000
        return String(format: "%06u", value)
    }

    // MARK: Requests

    struct Envelope: Codable, Equatable {
        var method: String
        var path: String
        var time: Int64
        var nonce: String
        var body: Data?
    }

    struct Sealed {
        let wire: Data
        let responseKey: SymmetricKey
        /// Screen/media key (pillar 6), domain-separated from responseKey. Feeds NetRunnerMediaChannel.
        let screenKey: SymmetricKey
    }

    static func makeEnvelope(method: String, path: String, body: Data?, now: Date = Date()) -> Envelope {
        Envelope(method: method, path: path, time: Int64(now.timeIntervalSince1970),
                 nonce: randomBytes(16).base64EncodedString(), body: body)
    }

    /// Client side: seal one request for the paired Mac.
    static func seal(_ envelope: Envelope, macKey: P256.KeyAgreement.PublicKey,
                     deviceKey: P256.KeyAgreement.PrivateKey, macID: String, deviceID: String) throws -> Sealed {
        var sender = try HPKE.Sender(recipientKey: macKey, ciphersuite: suite,
                                     info: info(macID: macID, deviceID: deviceID), authenticatedBy: deviceKey)
        let plaintext = try JSONEncoder().encode(envelope)
        let ciphertext = try sender.seal(plaintext, authenticating: Data(deviceID.utf8))
        let responseKey = try sender.exportSecret(context: Data("nr-response/1".utf8), outputByteCount: 32)
        let screenKey = try sender.exportSecret(context: Data("nr-screen/1".utf8), outputByteCount: 32)
        let enc = sender.encapsulatedKey
        var wire = Data([UInt8(enc.count >> 8), UInt8(enc.count & 0xff)])
        wire.append(enc)
        wire.append(ciphertext)
        return Sealed(wire: wire, responseKey: responseKey, screenKey: screenKey)
    }

    /// Stable Mac-unlock session key, derived from the long-term pairing (static ECDH of the device
    /// and Mac key-agreement keys), domain-separated by HKDF. Both sides compute the SAME key
    /// independently — the device with (deviceKey, macPublic), the Mac with (macKey, devicePublic) —
    /// so a `NetRunnerMacUnlock` authorization can be built against it BEFORE a request is sealed and
    /// carried inside that request's body. Unlike the per-request response/screen keys, this is
    /// pairing-bound, not request-bound; the authorization's own nonce/expiry enforce single use.
    static func unlockKey(selfPrivate: P256.KeyAgreement.PrivateKey, peerPublic: P256.KeyAgreement.PublicKey,
                          macID: String, deviceID: String) throws -> SymmetricKey {
        let shared = try selfPrivate.sharedSecretFromKeyAgreement(with: peerPublic)
        return shared.hkdfDerivedSymmetricKey(using: SHA256.self,
                                              salt: info(macID: macID, deviceID: deviceID),
                                              sharedInfo: Data("nr-unlock/1".utf8), outputByteCount: 32)
    }

    struct Opened {
        let envelope: Envelope
        let responseKey: SymmetricKey
        /// Screen/media key (pillar 6), domain-separated from responseKey. Feeds NetRunnerMediaChannel.
        let screenKey: SymmetricKey
        /// Identifies this exact request for the replay guard.
        let fingerprint: Data
    }

    /// Gateway side: open a request from a paired device. Throws `.authentication` when it was
    /// not sealed for this Mac by that device's key.
    static func open(_ wire: Data, macKey: P256.KeyAgreement.PrivateKey,
                     deviceKey: P256.KeyAgreement.PublicKey, macID: String, deviceID: String) throws -> Opened {
        let bytes = [UInt8](wire)
        guard bytes.count > 2 else { throw Failure.malformed }
        let encLength = Int(bytes[0]) << 8 | Int(bytes[1])
        guard encLength > 0, bytes.count > 2 + encLength + 16 else { throw Failure.malformed }
        let enc = Data(bytes[2..<(2 + encLength)])
        let ciphertext = Data(bytes[(2 + encLength)...])
        let plaintext: Data
        let responseKey: SymmetricKey
        let screenKey: SymmetricKey
        do {
            var recipient = try HPKE.Recipient(privateKey: macKey, ciphersuite: suite,
                                               info: info(macID: macID, deviceID: deviceID),
                                               encapsulatedKey: enc, authenticatedBy: deviceKey)
            plaintext = try recipient.open(ciphertext, authenticating: Data(deviceID.utf8))
            responseKey = try recipient.exportSecret(context: Data("nr-response/1".utf8), outputByteCount: 32)
            screenKey = try recipient.exportSecret(context: Data("nr-screen/1".utf8), outputByteCount: 32)
        } catch {
            throw Failure.authentication
        }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: plaintext) else { throw Failure.malformed }
        return Opened(envelope: envelope, responseKey: responseKey, screenKey: screenKey,
                      fingerprint: Data(SHA256.hash(data: enc)))
    }

    // MARK: Response frames

    /// First frame of every response: the real status and content type, authenticated.
    struct ResponseHead: Codable, Equatable {
        var status: Int
        var contentType: String
    }

    struct FrameSealer {
        let key: SymmetricKey
        private(set) var sequence: UInt64 = 0
        private(set) var finished = false

        init(key: SymmetricKey) { self.key = key }

        mutating func seal(_ chunk: Data, final: Bool = false) throws -> Data {
            guard !finished, chunk.count <= GatewayChannel.maxFrame else { throw Failure.tooLarge }
            let box = try AES.GCM.seal(chunk, using: key, nonce: GatewayChannel.nonce(sequence),
                                       authenticating: GatewayChannel.frameAAD(sequence, final: final))
            sequence += 1
            finished = final
            let body = Data([final ? 1 : 0]) + box.ciphertext + box.tag
            return GatewayChannel.uint32(UInt32(body.count)) + body
        }
    }

    struct FrameOpener {
        let key: SymmetricKey
        private(set) var sequence: UInt64 = 0
        private(set) var finished = false
        private var buffer = Data()

        init(key: SymmetricKey) { self.key = key }

        /// Bytes still needed before the next frame can be opened (at least 1).
        var wanted: Int {
            guard buffer.count >= 4 else { return 4 - buffer.count }
            let length = Int(GatewayChannel.readUInt32(buffer, at: buffer.startIndex))
            return max(1, 4 + length - buffer.count)
        }

        /// Feed received bytes; returns the plaintext of every frame completed by them.
        mutating func feed(_ data: Data) throws -> [Data] {
            if finished && !data.isEmpty { throw Failure.malformed }
            buffer.append(data)
            var out: [Data] = []
            while buffer.count >= 4 {
                let start = buffer.startIndex
                let length = Int(GatewayChannel.readUInt32(buffer, at: start))
                guard length >= 17, length <= GatewayChannel.maxFrame + 17 else { throw Failure.malformed }
                guard buffer.count >= 4 + length else { break }
                let frame = buffer.subdata(in: (start + 4)..<(start + 4 + length))
                buffer = buffer.subdata(in: (start + 4 + length)..<buffer.endIndex)
                let final = frame[frame.startIndex] == 1
                let sealed = frame.subdata(in: (frame.startIndex + 1)..<frame.endIndex)
                let ciphertext = sealed.prefix(sealed.count - 16)
                let tag = sealed.suffix(16)
                do {
                    let box = try AES.GCM.SealedBox(nonce: GatewayChannel.nonce(sequence), ciphertext: ciphertext, tag: tag)
                    out.append(try AES.GCM.open(box, using: key,
                                                authenticating: GatewayChannel.frameAAD(sequence, final: final)))
                } catch {
                    throw Failure.authentication
                }
                sequence += 1
                if final {
                    finished = true
                    if !buffer.isEmpty { throw Failure.malformed }
                    break
                }
            }
            return out
        }

        /// Call when the connection ends: a response that never sent its final frame was cut short.
        func finish() throws {
            if !finished { throw Failure.truncated }
        }
    }

    // MARK: Replay protection

    /// Refuses a request outside the clock window or one already seen inside it.
    final class ReplayGuard: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [Data: Date] = [:]
        private let limit: Int

        init(limit: Int = 100_000) { self.limit = limit }

        func admit(_ opened: Opened, now: Date = Date()) throws {
            let sent = Date(timeIntervalSince1970: TimeInterval(opened.envelope.time))
            guard abs(now.timeIntervalSince(sent)) <= GatewayChannel.maxClockSkew else { throw Failure.staleClock }
            lock.lock(); defer { lock.unlock() }
            let horizon = now.addingTimeInterval(-2 * GatewayChannel.maxClockSkew)
            if seen.count > limit / 2 { seen = seen.filter { $0.value > horizon } }
            let key = opened.fingerprint + Data(opened.envelope.nonce.utf8)
            guard seen[key] == nil, seen.count < limit else { throw Failure.replayed }
            seen[key] = now
        }
    }

    // MARK: Helpers

    static func hex<D: Sequence>(_ bytes: D) -> String where D.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func lengthPrefixed(_ data: Data) -> Data { uint32(UInt32(data.count)) + data }

    static func uint32(_ value: UInt32) -> Data {
        Data([UInt8(value >> 24 & 0xff), UInt8(value >> 16 & 0xff), UInt8(value >> 8 & 0xff), UInt8(value & 0xff)])
    }

    static func readUInt32(_ data: Data, at index: Data.Index) -> UInt32 {
        UInt32(data[index]) << 24 | UInt32(data[index + 1]) << 16 | UInt32(data[index + 2]) << 8 | UInt32(data[index + 3])
    }

    static func nonce(_ sequence: UInt64) -> AES.GCM.Nonce {
        var bytes = [UInt8](repeating: 0, count: 12)
        for i in 0..<8 { bytes[11 - i] = UInt8(sequence >> (8 * UInt64(i)) & 0xff) }
        return try! AES.GCM.Nonce(data: bytes)
    }

    static func frameAAD(_ sequence: UInt64, final: Bool) -> Data {
        var data = Data("nr-frame/1".utf8)
        for i in (0..<8).reversed() { data.append(UInt8(sequence >> (8 * UInt64(i)) & 0xff)) }
        data.append(final ? 1 : 0)
        return data
    }
}
