import Foundation
import CryptoKit

/// Process entry point. In DEBUG builds `--developer-mode` runs the headless developer gateway
/// instead of the app; release builds do not contain that path at all (`#if DEBUG`), and
/// build-app.sh / install-login-agent.sh build release.
@main
enum GatewayEntry {
    static func main() {
        #if DEBUG
        if CommandLine.arguments.contains("--developer-mode") {
            DeveloperGateway.run(CommandLine.arguments)
            return
        }
        #endif
        PhoneClawGatewayApp.main()
    }
}

#if DEBUG
/// Developer Validation Mode gateway: unattended simulator testing without the owner at the Mac.
///
/// Isolation (each enforced here, not by convention):
/// - DEBUG builds only (this type does not exist in release builds).
/// - Loopback only: the listener is bound to the loopback interface and does not advertise on
///   Bonjour, so no phone, physical Duo or tailnet peer can reach it.
/// - Ephemeral identity: a fresh in-memory Mac key and macID per run; never the real Mac
///   identity key, never the keychain, never the real paired-device list.
/// - Ephemeral sessions: issued sessions and sealed device records live only in this process.
/// - Fixtures only: the single provider is the local echo provider; no Claude/Codex/ARC login,
///   no real credentials or accounts.
/// - Auto-approval only for the one simulator UDID registered at launch (verified to be an
///   existing simulator with `simctl`), and only for requests that name it. Everything else is
///   refused. Every automatic decision is logged.
enum DeveloperGateway {
    struct OptionError: Error, Equatable { let message: String }

    struct Options: Equatable {
        var simulatorUDID: String
        var port: UInt16 = 18081
        var ephemeral = true

        /// Parses `--developer-mode --auto-pair-simulator <UDID> [--port N] [--ephemeral-session]`.
        static func parse(_ args: [String]) -> Result<Options, OptionError> {
            func fail(_ m: String) -> Result<Options, OptionError> { .failure(OptionError(message: m)) }
            guard args.contains("--developer-mode") else { return fail("--developer-mode is required") }
            func value(_ flag: String) -> String? {
                guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
                return args[i + 1]
            }
            guard let udid = value("--auto-pair-simulator"), isSimulatorUDIDShape(udid) else {
                return fail("--auto-pair-simulator <simulator UDID> is required (8-4-4-4-12 hex)")
            }
            var o = Options(simulatorUDID: udid.uppercased())
            if let p = value("--port") {
                guard let n = UInt16(p), n >= 1024 else { return fail("--port must be 1024–65535") }
                guard n != 18080 else { return fail("--port 18080 is the real gateway's port") }
                o.port = n
            }
            return .success(o)
        }

        /// Simulator UDIDs are UUIDs. Physical iPhone UDIDs (e.g. 00008160-001234…) are not, so a
        /// physical device cannot be registered even by mistake.
        static func isSimulatorUDIDShape(_ s: String) -> Bool {
            UUID(uuidString: s) != nil
        }
    }

    /// The marker the simulator app appends to its pairing name in developer mode.
    static func simulatorMarker(_ udid: String) -> String { "[simulator \(udid.uppercased())]" }

    /// Auto-approve only a request that names the registered simulator. `request` is either
    /// "<name>" or "<name> — pairing code <code>".
    static func approves(_ request: String, registeredUDID: String) -> Bool {
        let name = request.components(separatedBy: " — pairing code ").first ?? request
        return name.hasSuffix(simulatorMarker(registeredUDID))
    }

    static func log(_ line: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        print("[developer-mode] \(stamp) \(line)")
        fflush(stdout)
    }

    static func run(_ args: [String]) {
        let options: Options
        switch Options.parse(args) {
        case .success(let o): options = o
        case .failure(let why): log("refused: \(why.message)"); exit(64)
        }
        guard simulatorExists(options.simulatorUDID) else {
            log("refused: \(options.simulatorUDID) is not a simulator on this Mac (physical devices are never allowed)")
            exit(65)
        }
        let macID = "dev-\(UUID().uuidString)"
        let udid = options.simulatorUDID
        let gateway = MacGateway(
            port: options.port, macID: macID, name: "NetRunner Dev Mac",
            providers: [EchoProvider(id: "echo")], defaultProviderID: "echo",
            identity: P256.KeyAgreement.PrivateKey(),
            onPairRequest: { request in
                let label = "\(request.name) — pairing code \(request.code)"
                let ok = approves(label, registeredUDID: udid)
                log("\(ok ? "AUTO-APPROVED" : "REFUSED") pairing request: \(label)")
                return ok
            },
            onPairedChanged: { log("paired devices changed (ephemeral)") },
            onRuntimeEvent: { log("runtime: \($0)") },
            allowPeer: { host in
                guard let host else { return false }
                switch host {
                case .ipv4(let address): return address.isLoopback
                case .ipv6(let address): return address.isLoopback
                case .name(let name, _): return name == "localhost"
                @unknown default: return false
                }
            })
        do { try gateway.start() } catch { log("refused: could not start: \(error.localizedDescription)"); exit(70) }
        log("ready on 127.0.0.1:\(options.port) (loopback only, no Bonjour) macID=\(macID) simulator=\(udid) providers=[echo] sessions=ephemeral")
        signal(SIGTERM) { _ in DeveloperGateway.log("stopping (SIGTERM)"); exit(0) }
        signal(SIGINT) { _ in DeveloperGateway.log("stopping (SIGINT)"); exit(0) }
        dispatchMain()
    }

    private static func simulatorExists(_ udid: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        p.arguments = ["simctl", "list", "devices", "-j"]
        let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
        guard (try? p.run()) != nil else { return false }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).uppercased().contains("\"\(udid.uppercased())\"")
    }
}
#endif
