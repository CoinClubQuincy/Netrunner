import Foundation
import Security
import SwiftUI

enum NetRunnerSetupProvider: String, CaseIterable, Identifiable, Codable {
    case openAI, claude, compatible, computer

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openAI: "ChatGPT / OpenAI"
        case .claude: "Claude / Anthropic"
        case .compatible: "Other AI provider"
        case .computer: "Model on your computer"
        }
    }

    var fixedEndpoint: String? {
        switch self {
        case .openAI: "https://api.openai.com/v1"
        case .claude: "https://api.anthropic.com/v1"
        case .compatible, .computer: nil
        }
    }
}

enum NetRunnerSetupError: LocalizedError {
    case invalidEndpoint, invalidModel, invalidKey, storage, isolated, invalidResponse, incompleteResponse, rejected(Int)

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint: "Enter the HTTPS base URL of the model server, such as https://your-host/v1."
        case .invalidModel: "Enter the exact model ID supplied by the provider."
        case .invalidKey: "Paste a valid API credential for this provider."
        case .storage: "NetRunner couldn’t access the device Keychain."
        case .isolated: "Allow network connections in Setup to check this provider."
        case .invalidResponse: "The server did not return a text reply for this model."
        case .incompleteResponse: "The connection ended before Stella received a complete reply."
        case .rejected(let status): "The server rejected the model check (HTTP \(status)). Check the key and model ID."
        }
    }
}

struct NetRunnerStreamUpdate: Equatable {
    var text: String?
    var finished = false

    static func parse(_ line: String, provider: NetRunnerSetupProvider) throws -> Self {
        guard line.utf8.count <= 256 * 1024 else { throw NetRunnerSetupError.invalidResponse }
        guard line.hasPrefix("data:") else { return Self() }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return Self(finished: provider != .claude) }
        guard let data = payload.data(using: .utf8),
              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return Self() }
        if event["error"] != nil || event["type"] as? String == "error" {
            throw NetRunnerSetupError.invalidResponse
        }
        if provider == .claude {
            if event["type"] as? String == "message_stop" { return Self(finished: true) }
            guard event["type"] as? String == "content_block_delta",
                  let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta" else { return Self() }
            return Self(text: delta["text"] as? String)
        }
        let first = (event["choices"] as? [[String: Any]])?.first
        let delta = first?["delta"] as? [String: Any]
        let compatibleEnd = (provider == .compatible || provider == .computer) &&
            (first?["finish_reason"] as? String)?.isEmpty == false
        return Self(text: delta?["content"] as? String, finished: compatibleEnd)
    }

    static func validateCompletion(finished: Bool, chunkCount: Int) throws {
        guard finished else { throw NetRunnerSetupError.incompleteResponse }
        guard chunkCount > 0 else { throw NetRunnerSetupError.invalidResponse }
    }
}

struct NetRunnerModelConnection: Codable {
    let id: UUID
    let provider: NetRunnerSetupProvider
    let baseURL: URL
    let model: String
    let key: String

    init(provider: NetRunnerSetupProvider, endpoint: String, model: String, key: String, id: UUID = UUID()) throws {
        let endpoint = provider.fixedEndpoint ?? endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: endpoint),
              components.scheme?.lowercased() == "https", let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.query == nil,
              components.fragment == nil, let url = components.url else {
            throw NetRunnerSetupError.invalidEndpoint
        }
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...200).contains(model.utf8.count), !model.contains("::"),
              model.utf8.allSatisfy({ (33...126).contains($0) }) else { throw NetRunnerSetupError.invalidModel }
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.utf8.count <= 16384, key.isEmpty || key.utf8.allSatisfy({ (33...126).contains($0) }),
              !key.isEmpty || provider == .computer || provider == .compatible else {
            throw NetRunnerSetupError.invalidKey
        }
        self.id = id
        self.provider = provider
        self.baseURL = url
        self.model = model
        self.key = key
    }

    var descriptor: ModelDescriptor {
        LANConnectionManager.remoteModelDescriptor(
            macID: "setup-\(id.uuidString)", macName: provider.title, modelName: model
        )
    }

    func generationRequest(messages: [[String: String]], streaming: Bool, maxTokens: Int) throws -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent(provider == .claude ? "messages" : "chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(streaming ? "text/event-stream" : "application/json", forHTTPHeaderField: "Accept")
        if !key.isEmpty { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }

        var body: [String: Any] = ["model": model, "stream": streaming]
        if provider == .claude {
            request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            body["messages"] = messages.filter { $0["role"] == "user" || $0["role"] == "assistant" }
            let instructions = messages.filter { $0["role"] == "system" || $0["role"] == "developer" }
                .compactMap { $0["content"] }.joined(separator: "\n\n")
            if !instructions.isEmpty { body["system"] = instructions }
        } else {
            body["messages"] = messages
        }
        body[provider == .openAI ? "max_completion_tokens" : "max_tokens"] = maxTokens
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    @MainActor func verify() async throws {
        let ticket = try StellaAppLock.sessionTicket()
        guard !NetRunnerNetworkPolicy.isolated else { throw NetRunnerSetupError.isolated }
        let request = try generationRequest(
            messages: [["role": "user", "content": "Reply with the single word OK."]],
            streaming: false, maxTokens: 64
        )
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 45
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config, delegate: NetRunnerRejectRedirects(), delegateQueue: nil)
        let revocation = NetRunnerRemoteRevocation()
        let policyObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: nil
        ) { _ in
            if NetRunnerNetworkPolicy.isolated { revocation.revoke(); session.invalidateAndCancel() }
        }
        let lockObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name("NetRunnerInferenceSessionRevoked"), object: nil, queue: nil
        ) { _ in revocation.revoke(); session.invalidateAndCancel() }
        defer {
            NotificationCenter.default.removeObserver(policyObserver)
            NotificationCenter.default.removeObserver(lockObserver)
            session.invalidateAndCancel()
        }
        func validateBoundary() throws {
            try Task.checkCancellation()
            try StellaAppLock.validateTicket(ticket)
            guard !NetRunnerNetworkPolicy.isolated, !revocation.isRevoked else { throw NetRunnerSetupError.isolated }
        }
        try validateBoundary()
        let (bytes, response) = try await session.bytes(for: request)
        try validateBoundary()
        guard let http = response as? HTTPURLResponse else { throw NetRunnerSetupError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw NetRunnerSetupError.rejected(http.statusCode) }
        var data = Data()
        for try await byte in bytes {
            try validateBoundary()
            guard data.count < 256 * 1024 else { throw NetRunnerSetupError.invalidResponse }
            data.append(byte)
        }
        guard let body = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NetRunnerSetupError.invalidResponse
        }
        let text: String?
        if provider == .claude {
            text = (body["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined()
        } else {
            let first = (body["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]
            text = first?["content"] as? String
        }
        guard text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            throw NetRunnerSetupError.invalidResponse
        }
        try validateBoundary()
    }
}

final class NetRunnerRejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum NetRunnerModelConnections {
    /// Model connections (endpoint, model, key), held by the NetRunner Key Service.
    private static func slot(_ provider: NetRunnerSetupProvider) -> NetRunnerKeySlot {
        NetRunnerKeySlot(service: "NetRunner.ModelConnection", account: provider.rawValue, access: .whenUnlocked)
    }

    static func save(_ connection: NetRunnerModelConnection) throws {
        let data = try JSONEncoder().encode(connection)
        do { try NetRunnerKeyService.shared.store(data, in: slot(connection.provider), actor: "setup") }
        catch { throw NetRunnerSetupError.storage }
        NotificationCenter.default.post(name: Notification.Name("NetRunnerModelConnectionsChanged"), object: nil)
    }

    static func read(_ provider: NetRunnerSetupProvider) -> NetRunnerModelConnection? {
        guard let data = try? NetRunnerKeyService.shared.reveal(slot(provider), actor: "setup"),
              let stored = try? JSONDecoder().decode(NetRunnerModelConnection.self, from: data),
              stored.provider == provider else { return nil }
        return try? NetRunnerModelConnection(provider: provider, endpoint: stored.baseURL.absoluteString,
                                             model: stored.model, key: stored.key, id: stored.id)
    }

    static func erase(_ provider: NetRunnerSetupProvider) throws {
        do { try NetRunnerKeyService.shared.forget(slot(provider), actor: "setup") }
        catch { throw NetRunnerSetupError.storage }
        NotificationCenter.default.post(name: Notification.Name("NetRunnerModelConnectionsChanged"), object: nil)
    }

    static func resolve(_ id: String) -> NetRunnerModelConnection? {
        guard NetRunnerNetworkPolicy.configuredInferenceAllowed else { return nil }
        return verifiedConnection(id)
    }

    static func verifiedConnection(_ id: String) -> NetRunnerModelConnection? {
        return NetRunnerSetupProvider.allCases.compactMap(read).first { $0.descriptor.id == id }
    }

    static var models: [ModelDescriptor] {
        guard NetRunnerNetworkPolicy.configuredInferenceAllowed else { return [] }
        return verifiedModels
    }

    static var verifiedModels: [ModelDescriptor] {
        NetRunnerSetupProvider.allCases.compactMap { read($0)?.descriptor }
    }
}

struct NetRunnerSetupView: View {
    let engine: AgentEngine
    var finish: ((String) -> Void)?
    @AppStorage(NetRunnerNetworkPolicy.isolationKey) private var isolated = true
    @AppStorage(NetRunnerNetworkPolicy.remoteInferenceKey) private var allowProviderInference = false
    @State private var showDownloads = false
    @State private var installedModel: String?
    @State private var connectedModels: [ModelDescriptor] = []
    @State private var requestedRemoteModel: ModelDescriptor?
    @State private var confirmRemoteModel = false

    var body: some View {
        List {
            Section {
                Button("Download a model for this iPhone") { showDownloads = true }
                if let installedModel {
                    Button(finish == nil ? "Use the iPhone model" : "Continue with the iPhone model") {
                        select(installedModel)
                    }
                }
            } header: { Text("On this iPhone") }

            Section {
                Toggle("Allow network connections", isOn: Binding(get: { !isolated }, set: { isolated = !$0 }))
                ForEach(NetRunnerSetupProvider.allCases) { provider in
                    NavigationLink(provider.title) {
                        NetRunnerProviderSetupView(provider: provider, onChange: refresh)
                    }
                }
            } header: { Text("Model connections") } footer: {
                Text("Choose a model on the iPhone, your computer, or a provider. Using a connected model sends the conversation context needed for its response to that server.")
            }

            Section {
                NavigationLink("Connect ARC") {
                    ScrollView {
                        ArcBridgeSettings(showConnectionCheck: true)
                            .padding()
                    }
                    .navigationTitle("ARC")
                }
            } footer: {
                Text("ARC setup checks the gateway. Stella also needs a model to answer.")
            }

            if !isolated && !connectedModels.isEmpty {
                Section("Connected models") {
                    ForEach(connectedModels, id: \.id) { model in
                        Button((finish == nil ? "Use " : "Continue with ") + model.displayName) {
                            requestedRemoteModel = model
                            confirmRemoteModel = true
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle(finish == nil ? "Model & ARC Setup" : "Set up Stella")
        .onAppear(perform: refresh)
        .onChange(of: isolated) { _, _ in refresh() }
        .confirmationDialog("Use a connected model?", isPresented: $confirmRemoteModel,
                            titleVisibility: .visible, presenting: requestedRemoteModel) { model in
            Button("Use this model") {
                guard !isolated else { return }
                allowProviderInference = true
                refresh()
                select(model.id)
            }
        } message: { model in
            let host = NetRunnerModelConnections.verifiedConnection(model.id)?.baseURL.host ?? model.displayName
            Text("Stella will send text from the conversation and relevant tool results to \(host) when you use this model.")
        }
        .fullScreenCover(isPresented: $showDownloads, onDismiss: refresh) {
            ConfigurationsView(engine: engine, modelDownloadsOnly: true)
        }
    }

    private func refresh() {
        engine.refreshConfiguredModels()
        engine.installer.refreshInstallStates()
        installedModel = engine.installedModelID(preferredIDs: [engine.config.selectedModelID])
        connectedModels = isolated ? [] : NetRunnerModelConnections.verifiedModels
    }

    private func select(_ modelID: String) {
        guard engine.modelCanLoad(modelID) else { refresh(); return }
        if let finish {
            finish(modelID)
        } else {
            engine.config.selectedModelID = modelID
            engine.reloadModel()
        }
    }
}

/// Owns the session's engine. `@State var engine = AgentEngine()` evaluated its initializer on
/// every parent body pass (SwiftUI keeps only the first value), and the discarded engines'
/// set-up invalidated the parent again: the whole tree re-rendered ~36 times a second while
/// idle, stalling the main thread and dropping taps (runs 24-45, measured without XCUITest).
/// The engine is now created once per unlock.
struct NetRunnerUnlockedRoot: View {
    @State private var engine: AgentEngine?

    var body: some View {
        Group {
            if let engine {
                NetRunnerUnlockedContent(engine: engine)
            } else {
                Theme.bg.ignoresSafeArea()
            }
        }
        .task {
            guard engine == nil else { return }
            NRPerf.mark("engine.init.start")
            engine = AgentEngine()
            NRPerf.mark("engine.init", since: "engine.init.start")
        }
    }
}

struct NetRunnerUnlockedContent: View {
    let engine: AgentEngine
    @AppStorage("netrunner.setup.completed") private var completed = false
    @State private var finished = false

    var body: some View {
        Group {
            if finished {
                NetRunnerRoot(engine: engine)
            } else {
                NavigationStack {
                    NetRunnerSetupView(engine: engine, finish: complete)
                }
            }
        }
        .task {
            guard completed else { return }
            #if DEBUG && targetEnvironment(simulator)
            NRHangWatch.start()
            // Live-model simulator journeys (launch argument -NRNewConversation YES) start from a
            // clean conversation so earlier runs' turns can't steer the model. Old conversations
            // stay saved in the drawer.
            if UserDefaults.standard.bool(forKey: "NRNewConversation") { engine.startNewSession() }
            // Pairing journey (-NROpenModels YES): open model settings, where Mac pairing lives.
            if UserDefaults.standard.bool(forKey: "NROpenModels") {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    NotificationCenter.default.post(name: .nrOpenModels, object: nil)
                }
            }
            #endif
            engine.refreshConfiguredModels()
            _ = engine.reconcileSelectedModelIfUnavailable(refreshInstallStates: true)
            finished = engine.selectedModelCanLoad()
        }
        .onDisappear {
            // Locking removes this view and its engine; end the turn cleanly so the
            // saved conversation never keeps a silent, empty reply.
            engine.cancelActiveGeneration()
        }
    }

    private func complete(_ modelID: String) {
        guard engine.modelCanLoad(modelID) else { return }
        engine.config.selectedModelID = modelID
        guard engine.applyModelSelection() else { return }
        completed = true
        finished = true
    }
}

private struct NetRunnerProviderSetupView: View {
    let provider: NetRunnerSetupProvider
    let onChange: () -> Void
    @AppStorage(NetRunnerNetworkPolicy.isolationKey) private var isolated = true
    @State private var endpoint = ""
    @State private var model = ""
    @State private var key = ""
    @State private var saved = false
    @State private var message = ""
    @State private var check: Task<Void, Never>?

    var body: some View {
        Form {
            Section {
                if let endpoint = provider.fixedEndpoint {
                    LabeledContent("Server", value: URL(string: endpoint)?.host ?? endpoint)
                } else {
                    NRSpokenField("HTTPS model server URL", text: $endpoint, exact: true)
                }
                NRSpokenField("Model ID", text: $model, exact: true)
                NetRunnerCredentialInput(title: "API key", value: $key)
            }
            Section {
                Button(check == nil ? "Verify and save" : "Checking model…") { connect() }
                    .disabled(check != nil || isolated)
                if saved {
                    Button("Forget connection", role: .destructive) {
                        do {
                            try NetRunnerModelConnections.erase(provider)
                            saved = false
                            message = "Connection forgotten."
                            onChange()
                        } catch { message = error.localizedDescription }
                    }
                }
                if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
            } footer: {
                Text(isolated ? "Allow network connections in Setup to run this check." :
                     "Verification sends a short test message to this server. The key is stored in the device Keychain.")
            }
        }
        .navigationTitle(provider.title)
        .onAppear {
            if let connection = NetRunnerModelConnections.read(provider) {
                model = connection.model
                endpoint = connection.baseURL.absoluteString
                saved = true
            }
        }
        .onDisappear {
            check?.cancel()
            key = ""
        }
    }

    private func connect() {
        check = Task { @MainActor in
            defer { check = nil }
            do {
                let ticket = try StellaAppLock.sessionTicket()
                let previous = NetRunnerModelConnections.read(provider)
                let address = provider.fixedEndpoint ?? endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
                let canReuseKey = previous?.baseURL == URL(string: address)
                let connection = try NetRunnerModelConnection(
                    provider: provider, endpoint: endpoint, model: model,
                    key: key.isEmpty && canReuseKey ? previous?.key ?? "" : key
                )
                try await connection.verify()
                try StellaAppLock.validateTicket(ticket)
                try NetRunnerModelConnections.save(connection)
                key = ""
                saved = true
                message = "Verified. Stella received a text reply."
                onChange()
            } catch is CancellationError {
                return
            } catch let error as NetRunnerSetupError {
                message = error.localizedDescription
            } catch {
                message = "NetRunner couldn’t complete the connection check."
            }
        }
    }
}
