import Foundation
import CoreImage

#if canImport(FoundationModels) && NETRUNNER_IOS27_SDK
import FoundationModels

@available(iOS 27.0, macOS 27.0, *)
@Observable
final class FoundationModelsInferenceService: InferenceService {
    private(set) var isLoaded = false
    private(set) var isLoading = false
    private(set) var isGenerating = false
    var statusMessage = ""
    private(set) var stats = InferenceStats()

    var samplingTopK: Int = 64
    var samplingTopP: Float = 0.95
    var samplingTemperature: Float = 0.7
    var maxOutputTokens: Int = 1024

    var activeCapabilities: ModelCapabilities? {
        ModelCapabilities(
            supportsVision: false,
            supportsAudio: false,
            supportsLive: true,
            supportsStructuredPlanning: true,
            supportsThinking: false,
            supportsPersistentSession: true,
            supportsSessionSnapshot: false,
            safeContextBudgetTokens: 4096,
            defaultReservedOutputTokens: 700
        )
    }

    @ObservationIgnored private var session: LanguageModelSession?
    @ObservationIgnored private var liveSession: LanguageModelSession?
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var loadedModelID: String?
    @ObservationIgnored private var liveSystemPrompt: String?
    /// Sessions that are prepared (instructions loaded, prewarmed) and not yet used, by their instructions.
    ///
    /// A request takes one and it is never used again. Every request built here already carries its whole
    /// conversation in the prompt, and a session keeps everything it has been sent, so a session used twice
    /// held each earlier request as well: about three replies into a conversation the retained context
    /// passed the model's window and the reply failed. Live mode keeps its own session, which is meant
    /// to remember.
    @ObservationIgnored private var profileSessionCache: [String: LanguageModelSession] = [:]

    init() {
        stats.backend = "foundation-models"
        statusMessage = tr("等待 Apple Foundation Models", "Waiting for Apple Foundation Models", "Apple Foundation Models 待機中")
    }

    func load(modelID: String) async throws {
        guard modelID == FoundationModelsCatalog.systemModelID else {
            throw FoundationModelsInferenceError.unsupportedModel(modelID)
        }

        isLoading = true
        defer { isLoading = false }

        let model = SystemLanguageModel.default
        guard case .available = model.availability else {
            throw FoundationModelsInferenceError.unavailable(Self.availabilityDescription(model.availability))
        }

        statusMessage = tr("正在准备 Apple Foundation Models", "Preparing Apple Foundation Models", "Apple Foundation Models 準備中")
        let start = CFAbsoluteTimeGetCurrent()
        let prepared = makeSession(instructions: Self.defaultInstructions)
        prepared.prewarm()

        session = prepared
        // `session` stays as the sign that the model is loaded (and keeps it loaded); requests take
        // their own session, starting with one prepared here.
        prepareSession(instructions: Self.defaultInstructions)
        loadedModelID = modelID
        isLoaded = true
        stats.loadTimeMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
        statusMessage = tr("Apple Foundation Models 已就绪", "Apple Foundation Models ready", "Apple Foundation Models 準備完了")
    }

    func unload() {
        streamTask?.cancel()
        streamTask = nil
        session = nil
        liveSession = nil
        profileSessionCache.removeAll(keepingCapacity: false)
        loadedModelID = nil
        isLoaded = false
        isGenerating = false
        statusMessage = ""
    }

    func cancel() {
        streamTask?.cancel()
        streamTask = nil
        isGenerating = false
    }

    func enterLiveMode(systemPrompt: String?) async throws {
        guard isLoaded else {
            throw ModelBackendError.modelNotLoaded
        }
        let model = SystemLanguageModel.default
        guard case .available = model.availability else {
            throw FoundationModelsInferenceError.unavailable(Self.availabilityDescription(model.availability))
        }
        liveSystemPrompt = systemPrompt
        liveSession = makeSession(instructions: Self.liveInstructions(systemPrompt))
        liveSession?.prewarm()
    }

    func exitLiveMode() async {
        liveSession = nil
        liveSystemPrompt = nil
    }

    func generate(prompt: String) -> AsyncThrowingStream<String, Error> {
        generate(prompt: prompt, runtimeToolScope: RuntimeToolScope())
    }

    func generate(prompt: String, runtimeToolScope: RuntimeToolScope) -> AsyncThrowingStream<String, Error> {
        streamProfile(
            Self.runtimeProfile(fromGemmaPrompt: prompt),
            using: session,
            runtimeToolScope: runtimeToolScope
        )
    }

    func generateRaw(text: String, images: [CIImage]) -> AsyncThrowingStream<String, Error> {
        if !images.isEmpty {
            PCLog.debug("[FoundationModels] generateRaw ignores \(images.count) image(s); text-only adapter")
        }
        return streamProfile(Self.runtimeProfile(fromGemmaPrompt: text), using: session)
    }

    func generateMultimodal(
        images: [CIImage],
        audios: [AudioInput],
        prompt: String,
        systemPrompt: String
    ) -> AsyncThrowingStream<String, Error> {
        if !images.isEmpty || !audios.isEmpty {
            PCLog.debug("[FoundationModels] generateMultimodal ignores \(images.count) image(s) / \(audios.count) audio input(s); text-only adapter")
        }
        return streamProfile(
            PromptRuntimeProfile(
                instructions: Self.instructions(adding: systemPrompt),
                prompt: "User:\n\(prompt)"
            ),
            using: session
        )
    }

    func generateLive(
        prompt: String,
        images: [CIImage],
        audios: [AudioInput]
    ) -> AsyncThrowingStream<String, Error> {
        if !images.isEmpty || !audios.isEmpty {
            PCLog.debug("[FoundationModels] generateLive ignores \(images.count) image(s) / \(audios.count) audio input(s); text-only adapter")
        }
        if liveSession == nil {
            liveSession = makeSession(instructions: Self.liveInstructions(liveSystemPrompt))
            liveSession?.prewarm()
        }
        return streamText(prompt: prompt, using: liveSession)
    }

    private func streamProfile(
        _ profile: PromptRuntimeProfile,
        using sourceSession: LanguageModelSession?,
        runtimeToolScope: RuntimeToolScope = RuntimeToolScope()
    ) -> AsyncThrowingStream<String, Error> {
        guard isLoaded, sourceSession != nil else {
            return AsyncThrowingStream { $0.finish(throwing: ModelBackendError.modelNotLoaded) }
        }

        let boundedProfile = profile.applyingTokenBudget(
            maxInputTokens: Self.maxInputTokens(
                safeContextTokens: activeCapabilities?.safeContextBudgetTokens,
                reservedOutputTokens: maxOutputTokens
            )
        )
        let requestSession = requestSession(
            for: boundedProfile,
            fallback: sourceSession,
            runtimeToolScope: runtimeToolScope
        )
        return streamText(
            prompt: boundedProfile.prompt,
            using: requestSession.session,
            toolCallingMode: requestSession.toolCallingMode,
            nativeToolBridge: requestSession.nativeToolBridge,
            prepareNextFor: requestSession.preparedInstructions
        )
    }

    private func streamText(
        prompt: String,
        using sourceSession: LanguageModelSession?,
        toolCallingMode: GenerationOptions.ToolCallingMode = .disallowed,
        nativeToolBridge: FoundationModelsNativeToolBridge? = nil,
        prepareNextFor preparedInstructions: String? = nil
    ) -> AsyncThrowingStream<String, Error> {
        guard isLoaded, let sourceSession else {
            return AsyncThrowingStream { $0.finish(throwing: ModelBackendError.modelNotLoaded) }
        }

        return AsyncThrowingStream { continuation in
            let task = Task { [weak self] in
                guard let self else {
                    continuation.finish()
                    return
                }

                let start = CFAbsoluteTimeGetCurrent()
                var firstChunkTime: Double?
                var chunkCount = 0
                var emitted = ""

                self.isGenerating = true
                nativeToolBridge?.attach(continuation)
                do {
                    let stream = sourceSession.streamResponse(
                        to: prompt,
                        options: GenerationOptions(
                            samplingMode: samplingMode,
                            temperature: Double(self.samplingTemperature),
                            maximumResponseTokens: self.maxOutputTokens,
                            toolCallingMode: toolCallingMode
                        ),
                        contextOptions: ContextOptions(includeSchemaInPrompt: false),
                        metadata: [
                            "phoneclaw_component": "inference_service",
                            "phoneclaw_backend": "foundation_models"
                        ]
                    )

                    for try await snapshot in stream {
                        if Task.isCancelled { break }
                        let next = snapshot.content
                        guard next.hasPrefix(emitted) else {
                            // Consumers expect append-only deltas, so do not replay a revised snapshot.
                            emitted = next
                            continue
                        }
                        let suffix = String(next.dropFirst(emitted.count))
                        emitted = next
                        guard !suffix.isEmpty else { continue }
                        if firstChunkTime == nil {
                            firstChunkTime = (CFAbsoluteTimeGetCurrent() - start) * 1000
                        }
                        chunkCount += 1
                        continuation.yield(suffix)
                    }
                    continuation.finish()
                } catch {
                    // The framework's own text for these is "The operation couldn't be completed.
                    // (FoundationModels.LanguageModelError error -1.)", which tells the owner nothing.
                    NRPerf.mark("llm.error", "backend=foundation_models \(String(reflecting: error).prefix(160))")
                    continuation.finish(throwing: Self.readable(error))
                }

                let elapsed = CFAbsoluteTimeGetCurrent() - start
                nativeToolBridge?.detach()
                self.isGenerating = false
                if let preparedInstructions, !Task.isCancelled {
                    // Ready the next reply's session now, while nothing is generating.
                    self.prepareSession(instructions: preparedInstructions)
                }
                self.stats.ttftMs = firstChunkTime ?? 0
                self.stats.totalChunks = chunkCount
                self.stats.chunksPerSec = (elapsed > 0 && chunkCount > 0) ? Double(chunkCount) / elapsed : 0
            }
            streamTask = task
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private var samplingMode: GenerationOptions.SamplingMode {
        if samplingTemperature <= 0 {
            return .greedy
        }
        if samplingTopP < 1.0 {
            return .random(probabilityThreshold: Double(samplingTopP))
        }
        return .random(top: samplingTopK)
    }

    private static let defaultInstructions = """
    You are PhoneClaw's on-device assistant runtime.
    Follow the prompt's role labels and emit plain assistant text.
    If the prompt asks for a PhoneClaw tool call, emit the exact textual tool-call protocol requested by the prompt.
    """

    private static func liveInstructions(_ systemPrompt: String?) -> String {
        let trimmed = systemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else {
            return defaultInstructions
        }
        return "\(defaultInstructions)\n\nUser system prompt:\n\(trimmed)"
    }

    private static func runtimeProfile(fromGemmaPrompt prompt: String) -> PromptRuntimeProfile {
        PromptRuntimeProfile.fromGemmaPrompt(
            prompt,
            baseInstructions: defaultInstructions,
            includeSystemTurnsInPrompt: false
        )
    }

    private static func instructions(adding systemPrompt: String?) -> String {
        let trimmed = systemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return defaultInstructions }
        return "\(defaultInstructions)\n\n\(trimmed)"
    }

    private func profileSession(
        for profile: PromptRuntimeProfile,
        fallback: LanguageModelSession?
    ) -> LanguageModelSession? {
        let instructions = Self.effectiveInstructions(profile.instructions)
        if let prepared = profileSessionCache.removeValue(forKey: instructions) {
            return prepared
        }
        guard case .available = SystemLanguageModel.default.availability else {
            return fallback
        }
        return makeSession(instructions: instructions)
    }

    /// Keeps one unused, prewarmed session ready for these instructions.
    private func prepareSession(instructions: String) {
        guard isLoaded, profileSessionCache[instructions] == nil else { return }
        guard case .available = SystemLanguageModel.default.availability else { return }
        if profileSessionCache.count >= 4 {
            profileSessionCache.removeAll(keepingCapacity: true)
        }
        let next = makeSession(instructions: instructions)
        next.prewarm()
        profileSessionCache[instructions] = next
    }

    private struct RequestSession {
        let session: LanguageModelSession?
        let toolCallingMode: GenerationOptions.ToolCallingMode
        let nativeToolBridge: FoundationModelsNativeToolBridge?
        /// Instructions to prepare a fresh session for after this request; nil when the request built its own.
        let preparedInstructions: String?
    }

    private func requestSession(
        for profile: PromptRuntimeProfile,
        fallback: LanguageModelSession?,
        runtimeToolScope: RuntimeToolScope
    ) -> RequestSession {
        if let nativeRequest = nativeToolSession(for: profile, runtimeToolScope: runtimeToolScope) {
            return RequestSession(
                session: nativeRequest.session,
                toolCallingMode: .allowed,
                nativeToolBridge: nativeRequest.bridge,
                preparedInstructions: nil
            )
        }
        return RequestSession(
            session: profileSession(for: profile, fallback: fallback),
            toolCallingMode: .disallowed,
            nativeToolBridge: nil,
            preparedInstructions: Self.effectiveInstructions(profile.instructions)
        )
    }

    private struct NativeToolRequest {
        let session: LanguageModelSession
        let bridge: FoundationModelsNativeToolBridge
    }

    private func nativeToolSession(
        for profile: PromptRuntimeProfile,
        runtimeToolScope: RuntimeToolScope
    ) -> NativeToolRequest? {
        guard HotfixFeatureFlags.enableFoundationModelsNativeTools,
              !runtimeToolScope.isEmpty else {
            return nil
        }

        let registeredTools = ToolRegistry.shared.toolsFor(names: runtimeToolScope.toolNames)
        guard !registeredTools.isEmpty else {
            return nil
        }

        let model = SystemLanguageModel.default
        guard case .available = model.availability else {
            return nil
        }

        let bridge = FoundationModelsNativeToolBridge()
        let nativeTools: [any Tool] = registeredTools.map {
            PhoneClawFoundationModelsTool(registeredTool: $0, bridge: bridge)
        }
        let nativeProfile = LanguageModelSession.Profile {
            Instructions(Self.effectiveInstructions(profile.instructions))
            nativeTools
        }
        .model(model)
        .toolCallingMode(.allowed)
        .historyTransform { entries in
            Self.trimTranscriptHistory(entries)
        }
        .transcriptErrorHandlingPolicy(.preserveTranscript)
        .onToolCall { call in
            bridge.record(call)
        }
        .onToolOutput { call, _ in
            PCLog.debug("[FoundationModels] native tool output observed for \(call.toolName); PhoneClaw executes the mirrored runtime call in ToolChain")
        }

        let dynamicSession = LanguageModelSession(profile: nativeProfile)
        dynamicSession.prewarm()
        PCLog.debug("[FoundationModels] native tool scope enabled tools=\(registeredTools.map(\.name).joined(separator: ","))")
        return NativeToolRequest(session: dynamicSession, bridge: bridge)
    }

    private func makeSession(instructions: String) -> LanguageModelSession {
        let effectiveInstructions = Self.effectiveInstructions(instructions)
        let profile = LanguageModelSession.Profile {
            Instructions(effectiveInstructions)
        }
        .model(SystemLanguageModel.default)
        .toolCallingMode(.disallowed)
        .historyTransform { entries in
            Self.trimTranscriptHistory(entries)
        }
        .transcriptErrorHandlingPolicy(.preserveTranscript)
        .onToolCall { call in
            PCLog.debug("[FoundationModels] native tool call observed but execution remains in PhoneClaw tool chain: \(call.toolName)")
        }
        return LanguageModelSession(profile: profile)
    }

    /// What to tell the owner when the model could not answer. Anything that is not a model error
    /// (a cancellation, for one) passes through unchanged.
    /// Says only what this layer knows: it cannot tell whether a tool ran earlier in the same reply.
    private static func readable(_ error: Error) -> Error {
        guard let modelError = error as? LanguageModelError else { return error }
        let text: String
        switch modelError {
        case .contextSizeExceeded:
            text = tr(
                "这段对话对设备端模型来说太长了。请开始新对话后再问一次。",
                "This conversation is too long for the on-device model. Start a new conversation and ask again."
            )
        case .rateLimited:
            text = tr(
                "设备端模型正忙。请稍等片刻再问一次。",
                "The on-device model is busy. Wait a moment and ask again."
            )
        case .guardrailViolation, .refusal:
            text = tr(
                "设备端模型拒绝了这个请求。",
                "The on-device model declined this request."
            )
        case .unsupportedLanguageOrLocale:
            text = tr(
                "设备端模型不支持这种语言。",
                "The on-device model does not support this language."
            )
        case .timeout:
            text = tr(
                "设备端模型用时过长。请再问一次。",
                "The on-device model took too long. Ask again."
            )
        default:
            text = tr(
                "设备端模型无法回答。请再问一次，或开始新对话。",
                "The on-device model could not answer. Ask again, or start a new conversation."
            )
        }
        return FoundationModelsInferenceError.generationFailed(text)
    }

    private static func effectiveInstructions(_ instructions: String?) -> String {
        let normalizedInstructions = instructions?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return normalizedInstructions.isEmpty ? Self.defaultInstructions : normalizedInstructions
    }

    private static let maxTranscriptHistoryEntries = 24

    private static func maxInputTokens(
        safeContextTokens: Int?,
        reservedOutputTokens: Int
    ) -> Int {
        let context = max(safeContextTokens ?? 4096, 1024)
        let reserved = max(256, reservedOutputTokens)
        return max(512, context - reserved)
    }

    private static func trimTranscriptHistory(_ entries: [Transcript.Entry]) -> [Transcript.Entry] {
        guard entries.count > maxTranscriptHistoryEntries else { return entries }
        return Array(entries.suffix(maxTranscriptHistoryEntries))
    }

    private static func availabilityDescription(_ availability: SystemLanguageModel.Availability) -> String {
        switch availability {
        case .available:
            return "available"
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return "unavailable_device_not_eligible"
            case .appleIntelligenceNotEnabled:
                return "unavailable_apple_intelligence_not_enabled"
            case .modelNotReady:
                return "unavailable_model_not_ready"
            @unknown default:
                return "unavailable_unknown"
            }
        @unknown default:
            return "unknown"
        }
    }
}

@available(iOS 27.0, macOS 27.0, *)
private final class FoundationModelsNativeToolBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<String, Error>.Continuation?
    private var pendingEnvelopes: [String] = []
    private var emittedEnvelopes = Set<String>()

    func attach(_ continuation: AsyncThrowingStream<String, Error>.Continuation) {
        lock.lock()
        self.continuation = continuation
        let pending = pendingEnvelopes
        pendingEnvelopes.removeAll(keepingCapacity: true)
        lock.unlock()

        for envelope in pending {
            continuation.yield(envelope)
        }
    }

    func detach() {
        lock.lock()
        continuation = nil
        lock.unlock()
    }

    func record(_ call: Transcript.ToolCall) {
        record(
            name: call.toolName,
            arguments: FoundationModelsGeneratedContentConverter.dictionary(from: call.arguments),
            rawPayload: call.arguments.jsonString
        )
    }

    func record(name: String, arguments: [String: Any], rawPayload: String?) {
        let call = RuntimeToolCall(
            name: name,
            arguments: arguments,
            source: .nativeToolCall,
            rawPayload: rawPayload
        )
        let envelope = call.textProtocolEnvelope
        lock.lock()
        guard emittedEnvelopes.insert(envelope).inserted else {
            lock.unlock()
            return
        }
        let activeContinuation = continuation
        if activeContinuation == nil {
            pendingEnvelopes.append(envelope)
        }
        lock.unlock()

        PCLog.debug("[FoundationModels] mirrored native tool call into PhoneClaw ToolChain: \(name)")
        if let activeContinuation {
            activeContinuation.yield(envelope)
        }
    }
}

@available(iOS 27.0, macOS 27.0, *)
private enum FoundationModelsGeneratedContentConverter {
    static func dictionary(from content: GeneratedContent) -> [String: Any] {
        if let value = anyValue(from: content) as? [String: Any] {
            return value
        }
        guard let data = content.jsonString.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return object
    }

    private static func anyValue(from content: GeneratedContent) -> Any? {
        switch content.kind {
        case .null:
            return nil
        case .bool(let value):
            return value
        case .number(let value):
            return value
        case .string(let value):
            return value
        case .array(let values):
            return values.compactMap { anyValue(from: $0) }
        case .structure(let properties, let orderedKeys):
            var result: [String: Any] = [:]
            let keys = orderedKeys.isEmpty ? Array(properties.keys).sorted() : orderedKeys
            for key in keys {
                guard let value = properties[key],
                      let converted = anyValue(from: value) else {
                    continue
                }
                result[key] = converted
            }
            return result
        @unknown default:
            return nil
        }
    }
}

@available(iOS 27.0, macOS 27.0, *)
private struct PhoneClawFoundationModelsTool: Tool, @unchecked Sendable {
    typealias Arguments = GeneratedContent
    typealias Output = String

    let registeredTool: RegisteredTool
    let bridge: FoundationModelsNativeToolBridge

    var name: String { registeredTool.name }

    var description: String {
        let parameters = registeredTool.parameters.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !parameters.isEmpty else { return registeredTool.description }
        return "\(registeredTool.description)\nParameters: \(parameters)"
    }

    var parameters: GenerationSchema {
        let root = DynamicGenerationSchema(
            name: Self.schemaName(for: registeredTool.name),
            description: Self.schemaDescription(for: registeredTool),
            properties: Self.schemaProperties(for: registeredTool)
        )
        return (try? GenerationSchema(root: root, dependencies: [])) ?? GeneratedContent.generationSchema
    }

    func call(arguments: GeneratedContent) async throws -> String {
        let args = FoundationModelsGeneratedContentConverter.dictionary(from: arguments)
        bridge.record(name: registeredTool.name, arguments: args, rawPayload: arguments.jsonString)
        return Self.externalExecutionAcknowledgement(toolName: registeredTool.name)
    }

    private static let schemaNamePrefix = "PhoneClawToolArguments_"

    private static func schemaName(for rawName: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_"))
        let cleaned = rawName.unicodeScalars.map { scalar in
            allowed.contains(scalar) ? Character(scalar) : "_"
        }
        return schemaNamePrefix + String(cleaned)
    }

    private static func schemaDescription(for tool: RegisteredTool) -> String {
        var parts = ["Arguments for \(tool.name). \(tool.parameters)"]
        if !tool.requiredAnyOfParameters.isEmpty {
            parts.append("At least one of these parameters should be present: \(tool.requiredAnyOfParameters.joined(separator: ", ")).")
        }
        return parts.joined(separator: " ")
    }

    private static func schemaProperties(for tool: RegisteredTool) -> [DynamicGenerationSchema.Property] {
        if tool.isParameterless {
            return []
        }
        if let jsonProperties = jsonParameterProperties(for: tool) {
            return jsonProperties
        }
        return colonParameterProperties(for: tool)
    }

    private static func jsonParameterProperties(for tool: RegisteredTool) -> [DynamicGenerationSchema.Property]? {
        guard let data = tool.parameters.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let properties = object.keys.sorted().compactMap { name -> DynamicGenerationSchema.Property? in
            guard let spec = object[name] as? [String: Any] else { return nil }
            let description = spec["description"] as? String
            let typeName = (spec["type"] as? String) ?? "string"
            let required = (spec["required"] as? Bool) ?? tool.requiredParameters.contains(name)
            return DynamicGenerationSchema.Property(
                name: name,
                description: description,
                schema: dynamicSchema(for: typeName, propertyName: name),
                isOptional: !required
            )
        }
        return properties.isEmpty ? nil : properties
    }

    private static func colonParameterProperties(for tool: RegisteredTool) -> [DynamicGenerationSchema.Property] {
        let separators = CharacterSet(charactersIn: ",，;；\n")
        return tool.parameters
            .components(separatedBy: separators)
            .compactMap { segment -> DynamicGenerationSchema.Property? in
                let parts = segment.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2 else { return nil }
                let name = parts[0]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: " ", with: "_")
                guard !name.isEmpty,
                      name.range(of: #"^[A-Za-z_][A-Za-z0-9_-]*$"#, options: .regularExpression) != nil else {
                    return nil
                }
                let description = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                return DynamicGenerationSchema.Property(
                    name: name,
                    description: description.isEmpty ? nil : description,
                    schema: DynamicGenerationSchema(type: String.self),
                    isOptional: !tool.requiredParameters.contains(name)
                )
            }
    }

    private static func dynamicSchema(for typeName: String, propertyName: String) -> DynamicGenerationSchema {
        switch typeName.lowercased() {
        case "boolean", "bool":
            return DynamicGenerationSchema(type: Bool.self)
        case "integer", "int":
            return DynamicGenerationSchema(type: Int.self)
        case "number", "double", "float":
            return DynamicGenerationSchema(type: Double.self)
        case "array":
            return DynamicGenerationSchema(arrayOf: DynamicGenerationSchema(type: String.self))
        case "object":
            return DynamicGenerationSchema(name: schemaName(for: propertyName), properties: [])
        default:
            return DynamicGenerationSchema(type: String.self)
        }
    }

    private static func externalExecutionAcknowledgement(toolName: String) -> String {
        let payload: [String: Any] = [
            "success": true,
            "tool": toolName,
            "phoneclaw_external_execution": true,
            "summary": "Tool request captured. NetRunner will execute it through the app ToolChain."
        ]
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else {
            return "Tool request captured. NetRunner will execute it through the app ToolChain."
        }
        return json
    }
}

@available(iOS 27.0, macOS 27.0, *)
private enum FoundationModelsInferenceError: LocalizedError {
    case unsupportedModel(String)
    case unavailable(String)
    /// The model was reached and could not answer; the text is ready to show.
    case generationFailed(String)

    var errorDescription: String? {
        switch self {
        case .generationFailed(let text):
            return text
        case .unsupportedModel(let modelID):
            return tr(
                "Apple Foundation Models 不支持模型 \(modelID)",
                "Apple Foundation Models does not support model \(modelID)"
            )
        case .unavailable(let reason):
            return tr(
                "Apple Foundation Models 当前不可用: \(reason)",
                "Apple Foundation Models unavailable: \(reason)"
            )
        }
    }
}
#endif
