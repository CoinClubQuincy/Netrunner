import Foundation
import SwiftUI

// Connected systems: the user's MCP endpoints (ARC, Claude, ChatGPT, the NetRunner Gateway,
// other services) side by side. Each profile is independent; Stella coordinates them through
// StellaMCPCoordinator and every result lands in "What Stella knows" attributed to its system.
// NetRunner hosts nothing: endpoints are the user's own, credentials stay in the Keychain.

/// Keychain-backed credentials, one slot per profile, readable only while the device is unlocked.
struct StellaMCPKeychainVault: StellaMCPCredentialVault {
    static func slot(_ id: String) -> NetRunnerKeySlot {
        NetRunnerKeySlot(service: "NetRunner.MCP.profile", account: id, access: .whenUnlocked)
    }
    func store(_ token: String, profile: String) throws {
        try NetRunnerKeyService.shared.store(token, in: Self.slot(profile), actor: "mcp-profiles")
    }
    func forget(profile: String) throws {
        try NetRunnerKeyService.shared.forget(Self.slot(profile), actor: "mcp-profiles")
    }
    func has(profile: String) -> Bool { NetRunnerKeyService.shared.contains(Self.slot(profile)) }
}

enum StellaConnectedSystemsError: LocalizedError {
    case unavailable(String), isolated, locked, disabled
    var errorDescription: String? {
        switch self {
        case .unavailable(let why): return why
        case .isolated: return "Network tools are isolated. Turn off isolation in Settings to reach connected systems."
        case .locked: return "Unlock NetRunner first."
        case .disabled: return "This system is disabled."
        }
    }
}

@MainActor
final class StellaConnectedSystems: ObservableObject {
    static let shared = StellaConnectedSystems()
    static let fileName = "mcp-profiles-v1.json"

    @Published private(set) var profiles: [StellaMCPEndpointProfile] = []
    @Published private(set) var loadError: String?
    @Published private(set) var busy: Set<String> = []
    @Published private(set) var lastRun: [String] = []

    private var registry: StellaMCPProfileRegistry?
    let directory = StellaCapabilityDirectory()

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Stella")
        do {
            registry = try StellaMCPProfileRegistry(storage: StellaMCPProfileFile(url: base.appendingPathComponent(Self.fileName)),
                                                    vault: Self.vault)
        } catch {
            // Fail closed: an unreadable profile file is reported and never overwritten.
            loadError = "Connected systems could not be read (\(error)); the file was left untouched."
        }
        #if DEBUG && targetEnvironment(simulator)
        if Self.fixtureMode { seedFixtureProfiles() }
        #endif
        refresh()
    }

    private static var vault: any StellaMCPCredentialVault {
        #if DEBUG && targetEnvironment(simulator)
        if fixtureMode { return StellaFixtureVault() }
        #endif
        return StellaMCPKeychainVault()
    }

    private func refresh() { profiles = registry?.profiles ?? [] }
    #if DEBUG && targetEnvironment(simulator)
    func show(_ lines: [String]) { lastRun = lines }
    #endif

    private func requireRegistry() throws -> StellaMCPProfileRegistry {
        guard let registry else { throw StellaConnectedSystemsError.unavailable(loadError ?? "Connected systems are unavailable.") }
        return registry
    }

    func add(id: String, name: String, endpoint: String, token: String) throws {
        _ = try StellaAppLock.sessionTicket()
        let reg = try requireRegistry()
        try reg.add(id: id, name: name, endpoint: endpoint, project: StellaTruthRuntime.defaultScope.project,
                    account: StellaTruthRuntime.defaultScope.account, token: token.isEmpty ? nil : token)
        refresh()
    }

    func remove(_ id: String) throws {
        _ = try StellaAppLock.sessionTicket()
        try requireRegistry().remove(id)
        refresh()
    }

    func setEnabled(_ id: String, _ enabled: Bool) throws {
        _ = try StellaAppLock.sessionTicket()
        try requireRegistry().setEnabled(id, enabled)
        refresh()
    }

    /// Discovery for one system only; the others are not touched.
    func reconnect(_ id: String) async {
        guard let reg = registry, let p = reg.profile(id) else { return }
        guard (try? StellaAppLock.sessionTicket()) != nil else { lastRun = ["Unlock NetRunner first."]; return }
        if !Self.fixtureMode && NetRunnerNetworkPolicy.isolated { lastRun = [StellaConnectedSystemsError.isolated.errorDescription!]; return }
        busy.insert(id); defer { busy.remove(id); refresh() }
        let updated = try? await reg.reconnect(id, directory: directory, source: adapter(p))
        if let u = updated {
            StellaTruthRuntime.shared.observe(subject: "mcp.\(id)", value: u.health == .healthy ? "connected" : u.health.rawValue,
                                              source: "stella.mcp", authority: .system, evidence: Self.evidence,
                                              validFor: 900, note: "\(u.capabilities.count) tool(s)")
        }
    }

    func reconnectAll() async {
        for p in profiles where p.enabled { await reconnect(p.id) }
    }

    /// Runs a coordinated plan across the enabled systems. Consequential calls ask for the
    /// owner's biometric approval first; results are recorded as claims from each system.
    func run(_ calls: [StellaMCPCall],
             approve: (@Sendable (StellaMCPCall) async -> Bool)? = nil) async -> [StellaMCPCallResult] {
        guard let reg = registry, (try? StellaAppLock.sessionTicket()) != nil else { lastRun = ["Unlock NetRunner first."]; return [] }
        let active = reg.active()
        let coordinator = StellaMCPCoordinator(
            directory: directory, endpoints: StellaMCPEndpoints(active.map { adapter($0) }),
            store: StellaTruthRuntime.shared.store, scope: StellaTruthRuntime.defaultScope,
            approve: approve ?? { call in
                await StellaAppLock.confirmWithBiometrics("Allow Stella to run \(call.tool) on \(call.endpoint)?")
            })
        let results = await coordinator.run(calls, now: Date())
        StellaTruthRuntime.shared.saveAfterExternalRecording()
        lastRun = results.map(\.statement.rendered)
        return results
    }

    // MARK: Transport

    private static var evidence: StellaEvidenceClass { fixtureMode ? .fixture : .live }

    private func adapter(_ p: StellaMCPEndpointProfile) -> StellaMCPDirectoryAdapter {
        #if DEBUG && targetEnvironment(simulator)
        if Self.fixtureMode { return StellaMCPDirectoryAdapter(exchange: StellaFixtureExchange(connection: p.stellaConnection)) }
        #endif
        let id = p.id
        let binding = StellaHTTPSBinding(
            connection: p.stellaConnection,
            authorize: {
                try await MainActor.run {
                    guard !NetRunnerNetworkPolicy.isolated else { throw StellaConnectedSystemsError.isolated }
                    guard (try? StellaAppLock.sessionTicket()) != nil else { throw StellaConnectedSystemsError.locked }
                    guard StellaConnectedSystems.shared.registry?.profile(id)?.enabled == true else { throw StellaConnectedSystemsError.disabled }
                }
            },
            credential: {
                let slot = StellaMCPKeychainVault.slot(id)
                guard NetRunnerKeyService.shared.contains(slot) else { return nil }
                return try NetRunnerKeyService.shared.revealString(slot, actor: "mcp-profiles")
            })
        return StellaMCPDirectoryAdapter(exchange: StellaHTTPSMCPExchange(binding: binding))
    }

    static var fixtureMode: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return UserDefaults.standard.bool(forKey: "NRMCPFixture")
        #else
        return false
        #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    /// Developer Validation Mode: three in-process endpoints standing in for ARC, Claude and
    /// ChatGPT (no network). Profiles live in a separate fixture file.
    private func seedFixtureProfiles() {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("stella-mcp-fixture-\(ProcessInfo.processInfo.processIdentifier).json")
        registry = try? StellaMCPProfileRegistry(storage: StellaMCPProfileFile(url: base), vault: StellaFixtureVault())
        loadError = nil
        let scope = StellaTruthRuntime.defaultScope
        for (id, name) in [("arc", "ARC"), ("claude", "Claude"), ("chatgpt", "ChatGPT")] {
            _ = try? registry?.add(id: id, name: name, endpoint: "https://\(id).fixture.invalid/mcp",
                                   project: scope.project, account: scope.account)
        }
    }
    #endif
}

#if DEBUG && targetEnvironment(simulator)
struct StellaFixtureVault: StellaMCPCredentialVault {
    func store(_ token: String, profile: String) throws {}
    func forget(profile: String) throws {}
    func has(profile: String) -> Bool { false }
}

/// In-process JSON-RPC endpoint for simulator journeys. "-NRMCPFixtureOffline <id>" takes one offline.
struct StellaFixtureExchange: StellaMCPExchange {
    let connection: StellaConnection
    static let tools: [String: [String: String]] = [
        "arc": ["objective_status": "objective ob-1 verified by the evaluator", "deploy": "deploy requested"],
        "claude": ["review_code": "2 findings in StellaMCPCoordination.swift"],
        "chatgpt": ["summarize": "summary ready"],
    ]
    func request(method: String, paramsJSON: String, requestID: UUID) async throws -> Data {
        if UserDefaults.standard.string(forKey: "NRMCPFixtureOffline") == connection.id { throw StellaContinuityError.transport }
        let tools = Self.tools[connection.id] ?? [:]
        let result: [String: Any]
        if method == "tools/list" {
            result = ["tools": tools.keys.sorted().map { ["name": $0, "description": "fixture \($0)", "inputSchema": ["type": "object"]] }]
        } else {
            let params = (try? JSONSerialization.jsonObject(with: Data(paramsJSON.utf8))) as? [String: Any] ?? [:]
            let name = params["name"] as? String ?? ""
            var text = tools[name] ?? "unknown tool"
            if let args = params["arguments"] as? [String: Any], !args.isEmpty {
                text += " (given: " + args.keys.sorted().map { "\($0)=\(args[$0] ?? "")" }.joined(separator: "; ") + ")"
            }
            result = ["content": [["type": "text", "text": text]]]
        }
        return try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": requestID.uuidString, "result": result])
    }
}
#endif

// MARK: - Settings

struct StellaConnectedSystemsSettings: View {
    @ObservedObject private var systems = StellaConnectedSystems.shared
    @State private var name = ""
    @State private var id = ""
    @State private var endpoint = ""
    @State private var token = ""
    @State private var status = ""
    @State private var removing: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Connected systems").font(.headline).accessibilityIdentifier("systems.title")
            Text("Your own MCP endpoints: ARC, Claude, ChatGPT, your Mac's NetRunner Gateway or other services. Each one is separate: disabling, reconnecting or removing one never affects the others. Credentials stay in this device's Keychain. Anything with external effects asks for your approval first.")
                .font(.caption).foregroundStyle(Theme.textSecondary)
            if let e = systems.loadError { Text(e).font(.caption).foregroundStyle(Theme.danger) }
            if systems.profiles.isEmpty {
                Text("No systems connected yet.").font(.caption).foregroundStyle(Theme.textTertiary)
            }
            ForEach(systems.profiles) { p in row(p) }
            if !systems.profiles.isEmpty {
                Button("Reconnect all") { Task { await systems.reconnectAll() } }
                    .accessibilityIdentifier("systems.reconnectAll")
            }
            #if DEBUG && targetEnvironment(simulator)
            if StellaConnectedSystems.fixtureMode {
                Button("Run coordination check") { Task { await runFixtureCheck() } }
                    .accessibilityIdentifier("systems.fixtureRun")
                // The same registered tools the model calls (app lock, audit, review sheet, biometrics).
                Button("Stella: list systems") { Task { await viaRegistry("stella-systems-status", [:]) } }
                    .accessibilityIdentifier("systems.toolStatus")
                Button("Stella: ask ARC") {
                    Task { await viaRegistry("stella-systems-call", ["system": "arc", "tool": "objective_status", "arguments": "{\"objective\":\"ob-1\"}"]) }
                }.accessibilityIdentifier("systems.toolCall")
                Button("Stella: ask ChatGPT to deploy") {
                    Task { await viaRegistry("stella-systems-call", ["system": "chatgpt", "tool": "deploy"]) }
                }.accessibilityIdentifier("systems.toolMisroute")
            }
            #endif
            ForEach(systems.lastRun.indices, id: \.self) { i in
                Text(systems.lastRun[i]).font(.caption.monospaced()).accessibilityIdentifier("systems.result.\(i)")
            }
            Divider()
            Text("Add a system").font(.subheadline)
            NRSpokenField("Name (for example ARC)", text: $name, exact: true).autocorrectionDisabled()
            NRSpokenField("Short id (for example arc)", text: $id, exact: true).textInputAutocapitalization(.never).autocorrectionDisabled()
            NRSpokenField("HTTPS MCP endpoint", text: $endpoint, exact: true).textInputAutocapitalization(.never).autocorrectionDisabled()
            NetRunnerCredentialInput(title: "Access token (optional)", value: $token)
            Button("Add system") {
                do {
                    try systems.add(id: id.lowercased(), name: name, endpoint: endpoint, token: token)
                    token = ""; status = "Added \(name). Reconnect to discover its tools."
                    name = ""; id = ""; endpoint = ""
                } catch { status = Self.describe(error) }
            }
            if !status.isEmpty { Text(status).font(.caption).accessibilityIdentifier("systems.status") }
        }
        .confirmationDialog("Remove this system and its saved credential?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) {
                if let r = removing {
                    do { try systems.remove(r); status = "Removed." } catch { status = Self.describe(error) }
                }
                removing = nil
            }
        }
    }

    private func row(_ p: StellaMCPEndpointProfile) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(p.name).font(.subheadline.bold())
                Spacer()
                // Glyph + word + colour: a connection's state never rests on colour alone.
                if let symbol = Self.state(p.health)?.symbol {
                    Image(systemName: symbol).font(.caption.bold()).foregroundStyle(Self.color(p.health))
                        .accessibilityHidden(true)
                }
                Text(Self.label(p.health)).font(.caption.bold()).foregroundStyle(Self.color(p.health))
                    .accessibilityIdentifier("systems.\(p.id).health")
            }
            Text(URL(string: p.endpoint)?.host ?? p.endpoint).font(.caption).foregroundStyle(Theme.textTertiary)
            if !p.capabilities.isEmpty {
                Text("\(p.capabilities.count) tool(s): " + p.capabilities.prefix(6).joined(separator: ", "))
                    .font(.caption).foregroundStyle(Theme.textSecondary).accessibilityIdentifier("systems.\(p.id).tools")
            }
            if let e = p.lastError { Text(e).font(.caption).foregroundStyle(Theme.warning) }
            HStack(spacing: 16) {
                Toggle("Enabled", isOn: Binding(get: { p.enabled }, set: { v in
                    do { try systems.setEnabled(p.id, v) } catch { status = Self.describe(error) }
                })).labelsHidden().accessibilityIdentifier("systems.\(p.id).enabled")
                Button(systems.busy.contains(p.id) ? "Connecting…" : "Reconnect") { Task { await systems.reconnect(p.id) } }
                    .disabled(!p.enabled || systems.busy.contains(p.id)).accessibilityIdentifier("systems.\(p.id).reconnect")
                Button("Remove", role: .destructive) { removing = p.id }.accessibilityIdentifier("systems.\(p.id).remove")
            }
        }
        .padding(.vertical, 6)
    }

    #if DEBUG && targetEnvironment(simulator)
    private func viaRegistry(_ name: String, _ args: [String: Any]) async {
        do { systems.show([try await ToolRegistry.shared.execute(name: name, args: args)]) }
        catch { systems.show(["error: \(error.localizedDescription)"]) }
    }

    private func runFixtureCheck() async {
        let calls = [
            StellaMCPCall(id: "status", endpoint: "arc", tool: "objective_status"),
            StellaMCPCall(id: "review", endpoint: "claude", tool: "review_code"),
            StellaMCPCall(id: "summary", endpoint: "chatgpt", tool: "summarize", after: ["status", "review"],
                          arguments: { inputs in
                              let o = ["arc": inputs["status"] ?? "", "claude": inputs["review"] ?? ""]
                              return String(decoding: (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data("{}".utf8), as: UTF8.self)
                          }),
            StellaMCPCall(id: "misroute", endpoint: "chatgpt", tool: "deploy"),
        ]
        _ = await systems.run(calls)
    }
    #endif

    static func label(_ h: StellaMCPHealth) -> String {
        switch h {
        case .healthy: return "CONNECTED"
        case .degraded: return "DEGRADED"
        case .offline: return "OFFLINE"
        case .unauthorized: return "NEEDS SIGN-IN"
        case .disabled: return "DISABLED"
        case .unchecked: return "NOT CHECKED"
        }
    }
    /// A connection's health in the app's state language. Needing a sign-in is the owner's move,
    /// not a failure; a connection nobody has checked is "not verified", not a warning.
    static func state(_ h: StellaMCPHealth) -> NRState? {
        switch h {
        case .healthy: return .live
        case .degraded: return .warning
        case .offline: return .failed
        case .unauthorized: return .approval
        case .unchecked: return .notVerified
        case .disabled: return nil
        }
    }
    static func color(_ h: StellaMCPHealth) -> Color {
        state(h)?.color ?? Theme.textTertiary
    }
    static func describe(_ error: Error) -> String {
        switch error as? StellaMCPProfileError {
        case .invalidID: return "Use a short lowercase id: letters, digits and dashes."
        case .duplicate: return "A system with that id already exists."
        case .invalidName: return "Enter a name."
        case .invalidEndpoint: return "Use an https:// address without a username, query or fragment."
        case .capacity: return "Too many systems connected."
        case .notFound: return "That system no longer exists."
        case .credentialRefused: return "That token can't be stored."
        case .storage: return "Connected systems could not be saved."
        case nil: return error.localizedDescription
        }
    }
}

// MARK: - Conversation tools

extension StellaConnectedSystems {
    /// Read-only, no network: what is connected, its health and the tools last discovered.
    func statusText() -> String {
        if let e = loadError { return e }
        guard !profiles.isEmpty else { return "No systems are connected. The owner adds them in Settings › Memory & Knowledge › Connected systems." }
        return profiles.map { p in
            "\(p.id) (\(p.name)): \(StellaConnectedSystemsSettings.label(p.health))"
                + (p.capabilities.isEmpty ? "" : " · tools: " + p.capabilities.prefix(20).joined(separator: ", "))
        }.joined(separator: "\n")
    }

    /// One call requested from conversation. The model chose the system, tool and arguments, so
    /// all three are untrusted: the owner reviews the exact request in a native sheet, then
    /// confirms with biometrics. Never retried automatically. The result is the system's own
    /// report, recorded as its claim, not independent evidence.
    func requestedCall(system: String, tool: String, argumentsJSON: String) async -> String {
        guard let reg = registry, let p = reg.profile(system) else {
            return failurePayload(error: "No connected system has the id \(system). Connected: \(profiles.map(\.id).joined(separator: ", ")).")
        }
        guard p.enabled else { return failurePayload(error: "\(p.name) is disabled by the owner.") }
        guard !tool.isEmpty, tool.utf8.count <= 256 else { return failurePayload(error: "Invalid tool name.") }
        let args = argumentsJSON.isEmpty ? "{}" : argumentsJSON
        guard args.utf8.count <= 8192,
              let object = try? JSONSerialization.jsonObject(with: Data(args.utf8)) as? [String: Any] else {
            return failurePayload(error: "arguments must be one JSON object of at most 8 KB.")
        }
        guard !StellaTruthPersistence.looksLikeCredential(args) else {
            return failurePayload(error: "The arguments look like they contain a credential; NetRunner will not send them.")
        }
        if !(await directory.isFresh(p.stellaConnection)) { await reconnect(system) }
        let pretty = String(decoding: (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])) ?? Data(args.utf8), as: UTF8.self)
        let call = StellaMCPCall(id: "request", endpoint: system, tool: tool, effect: .consequential, timeout: 60,
                                 arguments: { _ in args })
        let results = await run([call], approve: { _ in
            let detail = "System: \(p.name) (\(URL(string: p.endpoint)?.host ?? p.endpoint))\nTool: \(tool)\nArguments:\n\(pretty)\n\nThis may have external effects. It will not be retried automatically. The answer is that system's own report."
            guard await StellaNativeConsent.ask(title: "Let Stella use \(p.name)?", detail: detail) else { return false }
            return await StellaAppLock.confirmWithBiometrics("Confirm \(tool) on \(p.name)")
        })
        guard let r = results.first else { return failurePayload(error: lastRun.first ?? "Not run.") }
        if case .completed = r.outcome {
            return successPayload(result: r.statement.rendered, extras: ["untrusted_response": true, "system": system, "tool": tool])
        }
        return failurePayload(error: r.statement.rendered, extras: ["system": system, "tool": tool])
    }
}

enum StellaConnectedSystemsTools {
    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "stella-systems-status",
            description: "List the owner's connected systems (MCP endpoints such as ARC, Claude, ChatGPT, the Mac gateway), each one's health and the tools it was last found to offer. No network request.",
            parameters: "{}", isParameterless: true, skipFollowUp: false, execute: { _ in
                successPayload(result: await StellaConnectedSystems.shared.statusText())
            }))
        registry.register(RegisteredTool(name: "stella-systems-call",
            description: "Ask one connected system to run one of its tools. The owner reviews the exact request and confirms with biometrics every time; never retried automatically. The answer is that system's own report.",
            parameters: "system: connected system id from stella-systems-status, tool: exact tool name that system offers, arguments: JSON object of tool arguments (optional, never credentials)",
            requiredParameters: ["system", "tool"], skipFollowUp: false, execute: { args in
                guard let system = args["system"] as? String, let tool = args["tool"] as? String else {
                    return failurePayload(error: "system and tool are required.")
                }
                let raw: String
                if let s = args["arguments"] as? String { raw = s }
                else if let o = args["arguments"] as? [String: Any],
                        let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) { raw = String(decoding: d, as: UTF8.self) }
                else { raw = "{}" }
                return await StellaConnectedSystems.shared.requestedCall(system: system, tool: tool, argumentsJSON: raw)
            }))
    }
}
