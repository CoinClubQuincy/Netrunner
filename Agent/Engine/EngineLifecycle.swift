import Foundation

// MARK: - Engine Lifecycle
//
// 从 AgentEngine 主文件提取的生命周期管理方法:
// - setup / loadSystemPrompt / config 应用
// - model reload
// - skill 查找与管理
// - session 生命周期 (new / load / delete)
// - cancel / retry / permissions

extension AgentEngine {

    // MARK: - Skill Loading

    func loadSkillEntries() {
        let definitions = skillRegistry.discoverSkills()
        self.skillEntries = definitions.map { SkillEntry(from: $0, registry: toolRegistry) }
    }

    func reloadSkills() {
        let enabledState = Dictionary(uniqueKeysWithValues: skillEntries.map { ($0.id, $0.isEnabled) })
        loadSkillEntries()
        for i in skillEntries.indices {
            if let wasEnabled = enabledState[skillEntries[i].id] {
                skillEntries[i].isEnabled = wasEnabled
                skillRegistry.setEnabled(skillEntries[i].id, enabled: wasEnabled)
            }
        }
    }

    // MARK: - Skill 查找（文件驱动）

    func findSkillId(for name: String) -> String? {
        let resolvedName = skillRegistry.canonicalSkillId(for: name)
        if skillRegistry.getDefinition(resolvedName) != nil { return resolvedName }
        return skillRegistry.findSkillId(forTool: name)
    }

    func findDisplayName(for name: String) -> String {
        if let skillId = findSkillId(for: name),
           let def = skillRegistry.getDefinition(skillId) {
            return def.metadata.displayName
        }
        return name
    }

    func requiresTimeAnchor(forSkillId skillId: String) -> Bool {
        skillRegistry.getDefinition(skillId)?.metadata.requiresTimeAnchor == true
    }

    func requiresTimeAnchor(forSkillIds skillIds: [String]) -> Bool {
        skillIds.contains { requiresTimeAnchor(forSkillId: $0) }
    }

    func historyPolicy(forSkillOrToolName name: String) -> SkillHistoryPolicy? {
        let canonical = skillRegistry.canonicalSkillId(for: name)
        if let definition = skillRegistry.getDefinition(canonical) {
            return definition.metadata.history
        }
        if let skillId = skillRegistry.findSkillId(forTool: name),
           let definition = skillRegistry.getDefinition(skillId) {
            return definition.metadata.history
        }
        return nil
    }

    func handleLoadSkill(skillName: String) -> String? {
        let resolvedSkillName = skillRegistry.canonicalSkillId(for: skillName)
        guard let entry = skillEntries.first(where: { $0.id == resolvedSkillName }),
              entry.isEnabled else {
            return nil
        }
        return skillRegistry.loadBody(skillId: resolvedSkillName)
    }

    /// Backstop so a stuck tool can never freeze the conversation. Long enough for tools that
    /// wait on the owner (consent sheets, Face ID).
    static let toolTimeoutSeconds: Double = 120

    static func timeoutMessage(_ toolName: String) -> String {
        "\(toolName) did not finish within \(Int(toolTimeoutSeconds)) seconds. Its result is unknown; check before trying again."
    }

    /// Arguments as they will be validated and run: schema-guided repair, then missing inputs
    /// filled from the owner's latest message where the tool knows how.
    func preparedArguments(toolName: String, args: [String: Any]) async -> [String: Any] {
        guard let tool = toolRegistry.find(name: toolName) else { return args }
        var out = tool.normalized(args)
        if let resolve = tool.contextResolver, !tool.missingInputs(out).isEmpty,
           let said = messages.last(where: { $0.role == .user })?.content {
            out = await resolve(out, said)
        }
        let changed = Set(out.keys).subtracting(args.keys)
        if !changed.isEmpty { NRPerf.mark("tool.args_repaired", "name=\(toolName) added=\(changed.sorted().joined(separator: ","))") }
        return out
    }

    /// Failure payload when a call is missing required inputs; nil when it may run.
    func invalidCallRefusal(toolName: String, args: [String: Any]) -> String? {
        guard let tool = toolRegistry.find(name: toolName) else { return nil }
        let missing = tool.missingInputs(args)
        guard !missing.isEmpty else { return nil }
        NRPerf.mark("tool.invalid", "name=\(toolName) missing=\(missing.joined(separator: ","))")
        return failurePayload(error: "Not run: \(toolName) needs \(missing.joined(separator: ", ")).")
    }

    func handleToolExecution(toolName: String, args rawArgs: [String: Any]) async throws -> String {
        let args = await preparedArguments(toolName: toolName, args: rawArgs)
        if GoldenProbe.active {
            return GoldenProbe.dryRun(toolRegistry.canonicalName(for: toolName) ?? toolName,
                                      valid: toolRegistry.find(name: toolName)?.validates(arguments: args) ?? false,
                                      arguments: args)
        }
        let registry = toolRegistry
        // Validation before execution, for every tool: a call missing required inputs is
        // refused with a plain reason instead of running with defaults (J4 run 19).
        if let refusal = invalidCallRefusal(toolName: toolName, args: args) { return refusal }
        let box = ToolArgsBox(args)
        NRPerf.mark("tool.start", "name=\(toolName)")
        let result = try await ToolTimeout.run(seconds: Self.toolTimeoutSeconds) {
            try await registry.execute(name: toolName, args: box.args)
        }
        NRPerf.mark("tool.done", "name=\(toolName) timeout=\(result == nil)", since: "tool.start")
        return result ?? failurePayload(error: Self.timeoutMessage(toolName))
    }

    func handleToolExecutionCanonical(
        toolName: String,
        args rawArgs: [String: Any]
    ) async throws -> CanonicalToolResult {
        let args = await preparedArguments(toolName: toolName, args: rawArgs)
        if GoldenProbe.active {
            let payload = GoldenProbe.dryRun(toolRegistry.canonicalName(for: toolName) ?? toolName,
                                             valid: toolRegistry.find(name: toolName)?.validates(arguments: args) ?? false,
                                      arguments: args)
            return canonicalToolResult(toolName: toolName, toolResult: payload)
        }
        let registry = toolRegistry
        if let refusal = invalidCallRefusal(toolName: toolName, args: args) {
            return canonicalToolResult(toolName: toolName, toolResult: refusal)
        }
        let box = ToolArgsBox(args)
        NRPerf.mark("tool.start", "name=\(toolName)")
        let result = try await ToolTimeout.run(seconds: Self.toolTimeoutSeconds) {
            try await registry.executeCanonical(name: toolName, args: box.args)
        }
        NRPerf.mark("tool.done", "name=\(toolName) timeout=\(result == nil) ok=\(result?.success ?? false)", since: "tool.start")
        return result ?? canonicalToolResult(toolName: toolName, toolResult: failurePayload(error: Self.timeoutMessage(toolName)))
    }

    // MARK: - 初始化

    /// ConfigurationsView 的"Restore default"按钮使用。
    var defaultSystemPrompt: String { kDefaultSystemPrompt }

    func setup() {
        guard !didSetup else { return }
        didSetup = true

        // Step timings on the main actor (startup stalls, debug hang watch).
        var t = CFAbsoluteTimeGetCurrent()
        func lap(_ name: String) {
            let now = CFAbsoluteTimeGetCurrent()
            let ms = Int((now - t) * 1000)
            if ms >= 50 { NRPerf.mark("setup.step", "\(name) ms=\(ms)") }
            t = now
        }
        refreshConfiguredModels(); lap("configuredModels")
        installer.refreshInstallStates(); lap("installStates")
        reconcileSelectedModelIfUnavailable()
        applyModelSelection(); lap("modelSelection")
        loadSystemPrompt(); lap("systemPrompt")       // 从 SYSPROMPT.md 注入 system prompt
        appendStellaCapabilities(); lap("capabilities")
        resetPromptPipelineState()
        messages = sessionStore.loadPersistedSessions(); lap("sessions")
        applySamplingConfig()
        // MTP 偏好需要在 coordinator.load() 之前同步 — coordinator 内部不管 MTP,
        // 但 inference.load() 读取这个设置来构造 engine.
        inference.setEnableSpeculativeDecoding(config.enableSpeculativeDecoding)
        if selectedModelCanLoad() {
            let selectedModelID = config.selectedModelID
            let backend = startupAutoloadBackend(
                modelID: selectedModelID,
                preferredBackend: config.preferredBackend
            )
            Task {
                // Coordinator handles: setPreferredBackend → inference.load
                // 同时维护 RuntimeSessionState: idle → loading → ready | failed
                let started = CFAbsoluteTimeGetCurrent()
                NRPerf.mark("model.load.start", "backend=\(backend)")
                do {
                    try await coordinator.load(modelID: selectedModelID, backend: backend)
                    NRPerf.mark("model.ready", "backend=\(backend)", since: "model.load.start")
                    log("[Model] startup load \(selectedModelID) on \(backend) ready in \(Int((CFAbsoluteTimeGetCurrent() - started) * 1000)) ms")
                } catch where backend == "gpu" {
                    // Stella must come up: fall back to CPU for this launch, keep the GPU preference.
                    log("[Model] GPU load failed (\(error.localizedDescription)); falling back to CPU for this launch")
                    NRPerf.mark("model.gpu.failed", error.localizedDescription)
                    try? await coordinator.load(modelID: selectedModelID, backend: "cpu")
                    NRPerf.mark("model.ready", "backend=cpu-fallback", since: "model.load.start")
                } catch {
                    log("[Model] startup load failed: \(error.localizedDescription)")
                }
            }
        } else {
            log("[Model] selected model \(config.selectedModelID) is not installed; waiting for user selection/download")
        }
    }

    private func startupAutoloadBackend(modelID: String, preferredBackend: String) -> String {
        guard preferredBackend == "gpu",
              modelID == ModelDescriptor.gemma4E4B.id else {
            return preferredBackend
        }

        let fallbackBackend = "cpu"
        log("[Model] startup autoload uses CPU for \(modelID) to avoid E4B cold-start memory pressure (headroom=\(MemoryStats.headroomMB) MB)")
        return fallbackBackend
    }

    // MARK: - SYSPROMPT 注入

    /// 从 ApplicationSupport/PhoneClaw/SYSPROMPT.md 读取 system prompt。
    /// 文件不存在时自动写入 kDefaultSystemPrompt（供用户后续编辑）。
    /// 两种自动迁移:
    /// 1. 缺新占位符且仍有旧 `___SKILLS___` → 备份后覆盖
    /// 2. **Locale 不匹配**: 文件内容**字节相同于** zh/en 的 PromptLocale 默认,
    ///    但跟当前 locale 的默认不一致 → 备份后覆盖成当前 locale 默认. 这样
    ///    zh 设备装过 app 再切到 en, 或反过来, 会自动把未编辑的默认 prompt
    ///    换成当前语言; 用户手动编辑过的内容 (跟两种 default 都不一致)
    ///    不会被碰.
    func loadSystemPrompt() {
        let fm = FileManager.default
        guard let supportDir = fm.urls(for: .applicationSupportDirectory,
                                        in: .userDomainMask).first else { return }
        let dir  = supportDir.appendingPathComponent("PhoneClaw", isDirectory: true)
        let file = dir.appendingPathComponent("STELLA_SYSPROMPT.md")

        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        if fm.fileExists(atPath: file.path),
           let content = try? String(contentsOf: file, encoding: .utf8),
           !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {

            // 旧版模板检测: 缺新占位符且仍然包含旧扁平占位符 → 备份后覆盖
            let hasDeviceOrContentPlaceholders = content.contains("___DEVICE_SKILLS___")
                || content.contains("___CONTENT_SKILLS___")
            let hasNetworkPlaceholder = content.contains("___NETWORK_SKILLS___")
            let hasNewPlaceholders = hasDeviceOrContentPlaceholders || hasNetworkPlaceholder
            let hasOldPlaceholder = content.contains("___SKILLS___")
            let looksLikeLegacyOfflineDefault = content.contains("你完全离线运行，不联网")
                || content.contains("You run entirely offline")

            // Locale-mismatch 检测: 内容恰好是 zh 或 en 的默认 prompt
            // (用户从未编辑过), 且跟当前 locale default 不一致 → 自动迁移。
            let current = kDefaultSystemPrompt
            let zhDefault = PromptLocale.zhHans.defaultSystemPromptAgent
            let enDefault = PromptLocale.en.defaultSystemPromptAgent
            let jaDefault = PromptLocale.ja.defaultSystemPromptAgent
            let isUnmodifiedDefault = (content == zhDefault) || (content == enDefault) || (content == jaDefault)
            let localeMismatch = isUnmodifiedDefault && (content != current)

            if !hasNetworkPlaceholder && hasDeviceOrContentPlaceholders && looksLikeLegacyOfflineDefault {
                let backup = dir.appendingPathComponent("SYSPROMPT.md.bak")
                try? fm.removeItem(at: backup)
                try? fm.moveItem(at: file, to: backup)
                try? current.write(to: file, atomically: true, encoding: .utf8)
                config.systemPrompt = current
                log("[Agent] SYSPROMPT migrated: 默认离线模板已备份到 SYSPROMPT.md.bak, 新联网搜索默认已写入")
            } else if !hasNewPlaceholders && hasOldPlaceholder {
                let backup = dir.appendingPathComponent("SYSPROMPT.md.bak")
                try? fm.removeItem(at: backup)
                try? fm.moveItem(at: file, to: backup)
                try? current.write(to: file, atomically: true, encoding: .utf8)
                config.systemPrompt = current
                log("[Agent] SYSPROMPT migrated: 旧模板已备份到 SYSPROMPT.md.bak, 新默认已写入")
            } else if localeMismatch {
                let backup = dir.appendingPathComponent("SYSPROMPT.md.bak")
                try? fm.removeItem(at: backup)
                try? fm.moveItem(at: file, to: backup)
                try? current.write(to: file, atomically: true, encoding: .utf8)
                config.systemPrompt = current
                log("[Agent] SYSPROMPT locale migrated to \(LanguageService.shared.current.resolved.rawValue), 旧文件备份到 SYSPROMPT.md.bak")
            } else {
                config.systemPrompt = content
                log("[Agent] SYSPROMPT loaded (\(content.count) chars)")
            }
        } else {
            try? kDefaultSystemPrompt.write(to: file, atomically: true, encoding: .utf8)
            config.systemPrompt = kDefaultSystemPrompt
            log("[Agent] SYSPROMPT not found — default written to \(file.path)")
        }
    }

    // Persist the same Stella prompt file that startup reads. No remote sync.
    func saveStellaSystemPrompt(_ content: String) throws {
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              content.utf8.count <= 32768 else {
            throw NSError(domain: "StellaPrompt", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "The Stella system prompt must be nonempty and at most 32 KB."])
        }
        let fm = FileManager.default
        let dir = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                             appropriateFor: nil, create: true)
            .appendingPathComponent("PhoneClaw", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        // Keep the shared upstream directory unchanged; only the new prompt file is excluded.
        var file = dir.appendingPathComponent("STELLA_SYSPROMPT.md")
        #if os(iOS)
        try Data(content.utf8).write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try Data(content.utf8).write(to: file, options: [.atomic])
        #endif
        try file.setResourceValues(values)
        config.systemPrompt = content
        appendStellaCapabilities()
    }

    /// NetRunner capabilities live in the system prompt (read once per KV session); each
    /// turn only adds a one-line "Right now" status. Not written to the owner's prompt file.
    func appendStellaCapabilities() {
        guard !config.systemPrompt.contains(StellaSituation.capabilitiesMarker) else { return }
        config.systemPrompt += "\n\n" + StellaSituation.capabilities
    }

    func applySamplingConfig() {
        inference.samplingTopK = config.topK
        inference.samplingTopP = Float(config.topP)
        inference.samplingTemperature = Float(config.temperature)
        inference.maxOutputTokens = config.maxTokens
        UserDefaults.standard.set(
            config.enableThinking,
            forKey: ModelConfig.enableThinkingDefaultsKey
        )
    }

    @discardableResult
    func applyModelSelection() -> Bool {
        if config.selectedModelID.hasPrefix("remote::"), NetRunnerModelConnections.resolve(config.selectedModelID) == nil,
           !NetRunnerNetworkPolicy.gatewayModelRunnable(config.selectedModelID) {
            config.selectedModelID = installedModelID(preferredIDs: []) ?? ModelDescriptor.gemma4E2B.id
        }
        UserDefaults.standard.set(
            config.selectedModelID,
            forKey: ModelConfig.selectedModelDefaultsKey
        )
        return catalog.select(modelID: config.selectedModelID)
    }

    func selectedModelCanLoad() -> Bool {
        modelCanLoad(config.selectedModelID)
    }

    func modelCanLoad(_ modelID: String) -> Bool {
        guard let model = availableModels.first(where: { $0.id == modelID }) else {
            return false
        }
        return modelHasRunnableArtifact(model)
    }

    func installedModelID(preferredIDs: [String?]) -> String? {
        for modelID in preferredIDs.compactMap({ $0 }) {
            guard let model = availableModels.first(where: { $0.id == modelID }) else {
                continue
            }
            guard !model.id.hasPrefix("remote::") else { continue }
            guard modelHasRunnableArtifact(model) else {
                continue
            }
            return model.id
        }

        for id in [ModelDescriptor.gemma4E2B.id, ModelDescriptor.gemma4E4B.id] {
            if let model = availableModels.first(where: { $0.id == id }), modelCanBeAutoSelected(model) { return model.id }
        }
        return availableModels.first { model in
            modelCanBeAutoSelected(model)
        }?.id
    }

    private func modelHasRunnableArtifact(_ model: ModelDescriptor) -> Bool {
        if model.id.hasPrefix("remote::") {
            return NetRunnerModelConnections.resolve(model.id) != nil || NetRunnerNetworkPolicy.gatewayModelRunnable(model.id)
        }
        if !model.requiresLocalArtifact {
            return true
        }
        return installer.artifactPath(for: model) != nil
    }

    private func modelCanBeAutoSelected(_ model: ModelDescriptor) -> Bool {
        guard !model.id.hasPrefix("remote::"), model.artifactKind != .foundationModels else {
            return false
        }
        return modelHasRunnableArtifact(model)
    }

    @discardableResult
    func reconcileSelectedModelIfUnavailable(refreshInstallStates: Bool = false) -> Bool {
        if refreshInstallStates {
            installer.refreshInstallStates()
        }

        if let currentModel = availableModels.first(where: { $0.id == config.selectedModelID }),
           modelHasRunnableArtifact(currentModel) {
            _ = catalog.select(modelID: currentModel.id)
            return false
        }

        guard let resolvedModelID = installedModelID(preferredIDs: [catalog.loadedModel?.id, config.selectedModelID]) else {
            if config.selectedModelID.hasPrefix("remote::") {
                config.selectedModelID = ModelDescriptor.gemma4E2B.id
                _ = applyModelSelection()
                return true
            }
            _ = catalog.select(modelID: config.selectedModelID)
            return false
        }

        guard resolvedModelID != config.selectedModelID else {
            _ = catalog.select(modelID: resolvedModelID)
            return false
        }

        config.selectedModelID = resolvedModelID
        UserDefaults.standard.set(
            resolvedModelID,
            forKey: ModelConfig.selectedModelDefaultsKey
        )
        _ = catalog.select(modelID: resolvedModelID)
        return true
    }

    func reloadModel() {
        reconcileSelectedModelIfUnavailable(refreshInstallStates: true)
        let selectedModelID = config.selectedModelID
        let backend = config.preferredBackend
        let speculative = config.enableSpeculativeDecoding
        guard modelCanLoad(selectedModelID) else {
            log("[Model] reload skipped: \(selectedModelID) is not installed")
            return
        }
        // 持久化用户选择 — 单一入口, 任何 caller (ConfigurationsView.applySettings,
        // 未来其它切模型路径) 调 reloadModel 后, UserDefaults 自动同步,
        // 下次 app 启动 ModelConfig.selectedModelID 能恢复正确值.
        UserDefaults.standard.set(
            selectedModelID,
            forKey: ModelConfig.selectedModelDefaultsKey
        )
        UserDefaults.standard.set(
            backend,
            forKey: ModelConfig.preferredBackendDefaultsKey
        )
        UserDefaults.standard.set(
            speculative,
            forKey: ModelConfig.enableSpeculativeDecodingDefaultsKey
        )
        Task { [weak self] in
            guard let self else { return }
            self.isProcessing = false
            _ = self.catalog.select(modelID: selectedModelID)
            // MTP 偏好需要在 coordinator.load() 之前同步 — coordinator 内部不管 MTP,
            // 但 inference.load() 读取这个设置来构造 engine.
            self.inference.setEnableSpeculativeDecoding(speculative)
            // Coordinator handles: unload (if needed) → setPreferredBackend → load
            // 同时维护 RuntimeSessionState 状态机转移.
            try? await self.coordinator.load(
                modelID: selectedModelID,
                backend: backend
            )
        }
    }

    func loadSelectedModelIfInstalled(refreshInstallStates: Bool = true) {
        if refreshInstallStates {
            installer.refreshInstallStates()
        }

        let selectedModelID = config.selectedModelID
        guard !selectedModelID.hasPrefix("remote::"),
              let selectedModel = availableModels.first(where: { $0.id == selectedModelID }),
              installer.artifactPath(for: selectedModel) != nil,
              shouldLoadRuntimeModel(selectedModelID) else {
            return
        }

        reloadModel()
    }

    private func shouldLoadRuntimeModel(_ modelID: String) -> Bool {
        switch coordinator.sessionState {
        case .idle, .failed:
            return true
        case .ready(let activeModelID, _), .generating(let activeModelID, _):
            return activeModelID != modelID
        case .loading, .switching, .unloading:
            return false
        }
    }

    func removeModel(_ model: ModelDescriptor) async {
        let wasRuntimeModel = coordinator.sessionState.activeModelID == model.id
            || catalog.loadedModel?.id == model.id

        if wasRuntimeModel {
            isProcessing = false
            await coordinator.unload()
            catalog.markUnloaded()
        }

        do {
            try installer.remove(model: model)
        } catch {
            log("[Model] remove \(model.id) failed: \(error.localizedDescription)")
        }

        installer.refreshInstallStates()

        if config.selectedModelID == model.id || catalog.selectedModel.id == model.id {
            _ = reconcileSelectedModelIfUnavailable()
        }
    }

    // MARK: - Permissions

    func permissionStatuses() -> [AppPermissionKind: AppPermissionStatus] {
        toolRegistry.allPermissionStatuses()
    }

    func requestPermission(_ kind: AppPermissionKind) async -> AppPermissionStatus {
        do {
            _ = try await toolRegistry.requestAccess(for: kind)
        } catch {
            log("[Permission] \(kind.rawValue) request failed: \(error.localizedDescription)")
        }
        return toolRegistry.authorizationStatus(for: kind)
    }

    // MARK: - Session Lifecycle

    func clearMessages() {
        startNewSession()
    }

    func cancelActiveGeneration() {
        guard isProcessing || isModelGenerating || inference.isGenerating || coordinator.currentTransaction != nil else { return }

        activeTurnTask?.cancel()
        activeTurnTask = nil
        stopRequested = true
        NRPerf.mark("turn.stop")

        // 1. Mark transaction as cancelling BEFORE inference.cancel(),
        //    so onComplete → finishTurn() sees .cancelling (not .streaming).
        coordinator.currentTransaction?.cancel()

        // 2. Signal inference to stop producing tokens.
        inference.cancel()

        // 3. Immediate UI cleanup — isProcessing = false is NOT via finishTurn()
        //    because the coordinator's async cancel manages the state transition.
        isProcessing = false

        if let lastAssistant = messages.lastIndex(where: { $0.role == .assistant }) {
            let content = messages[lastAssistant].content.replacingOccurrences(of: "▍", with: "")
            let blank = content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && messages[lastAssistant].skillName == nil
            messages[lastAssistant].update(content: blank ? ChatMessage.interruptedReplyNote : content)
        }

        // 4. Async: wait for stream termination → reset KV safely.
        //    coordinator.cancelCurrentGeneration() handles the full cancel lifecycle:
        //    await txn.termination → resetKVSession() → transition to .ready.
        Task { [weak self] in
            await self?.coordinator.cancelCurrentGeneration()
            await MainActor.run {
                self?.stopRequested = false
                NRPerf.mark("turn.stopped", since: "turn.stop")
                self?.activeTurnContext = nil
            }
        }

        log("[Agent] Generation cancelled")
    }

    func startNewSession() {
        sessionStore.flushPendingSave(messages: messagesForPersistence())
        if isProcessing || inference.isGenerating {
            cancelActiveGeneration()
        }
        resetPromptPipelineState()
        clearRecentImageFollowUpContexts()
        _ = sessionStore.newSession()
        messages = []
        PendingConfirmation.call = nil
        // Reset KV cache for new conversation.
        // 若 engine 带了多模态 encoder (上一个会话发过图/音频导致 sticky
        // 到 multimodal), 新对话默认回到 text-only — 释放 ~800 MB.
        // 下次发图再走 lazy reload 回来.
        Task { [inference] in
            await inference.revertToTextOnly()
            await inference.resetKVSession()
        }
    }

    func loadSession(id: UUID) {
        guard id != sessionStore.currentSessionID || messages.isEmpty else { return }
        sessionStore.flushPendingSave(messages: messagesForPersistence())
        if isProcessing || inference.isGenerating {
            cancelActiveGeneration()
        }
        guard let restoredMessages = sessionStore.switchToSession(id: id) else { return }
        resetPromptPipelineState()
        clearRecentImageFollowUpContexts()
        messages = restoredMessages
        // Reset KV cache — loaded session has no cached context.
        // 切到其他会话时也顺便回 text-only — 被切出来的会话之前可能 sticky
        // 在 multimodal, 现在进的会话有没有图待定, 先释放 800 MB, 进来若发图再升级.
        Task { [inference] in
            await inference.revertToTextOnly()
            await inference.resetKVSession()
        }
    }

    func deleteSession(id: UUID) {
        let deletingCurrentSession = id == sessionStore.currentSessionID
        if deletingCurrentSession {
            sessionStore.flushPendingSave(messages: messagesForPersistence())
            if isProcessing || inference.isGenerating || coordinator.currentTransaction != nil {
                cancelActiveGeneration()
            }
        }
        if let switchResult = sessionStore.deleteSession(id: id) {
            // Deleted the current session — need to switch
            resetPromptPipelineState()
            clearRecentImageFollowUpContexts()
            messages = switchResult
        }
    }

    func flushPendingSessionSave() {
        sessionStore.flushPendingSave(messages: messagesForPersistence())
    }

    func setAllSkills(enabled: Bool) {
        let ids = skillEntries.map(\.id)
        ids.forEach { setSkill(id: $0, enabled: enabled) }
    }

    func setSkill(id: String, enabled: Bool) {
        if let index = skillEntries.firstIndex(where: { $0.id == id }) {
            skillEntries[index].isEnabled = enabled
        }
        skillRegistry.setEnabled(id, enabled: enabled)
    }

    // MARK: - 解析

    func extractSkillName(from text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "\"name\"\\s*:\\s*\"([^\"]+)\""),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let nameRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[nameRange])
    }

    // MARK: - 重试

    /// 重试最后一轮用户输入。直接复用已持久化的附件数据，不重新编码。
    func retryLastResponse() async {
        guard !isProcessing, inference.isLoaded else { return }
        guard let lastUserIndex = messages.lastIndex(where: { $0.role == .user }) else { return }
        let userMsg = messages[lastUserIndex]
        // 含音频的轮次不支持重试（AudioCaptureSnapshot 是一次性数据，无法从 WAV 反向构造）
        guard userMsg.audios.isEmpty else { return }

        let text = userMsg.content
        let imageAttachments = userMsg.images
        // 截断：移除该用户消息及之后所有消息
        messages.removeSubrange(lastUserIndex...)
        resetPromptPipelineState()
        // 重试时: 如果要 replay 的消息没有图 (纯文本重试), 先释放多模态 encoder
        // 回 text-only. 有图则保持当前 engine 状态 — 反正下面 processInput 会通过
        // generateMultimodal 走 ensureEngineMode(.multimodal) 升级.
        if imageAttachments.isEmpty {
            await inference.revertToTextOnly()
        }
        await inference.resetKVSession()
        // 重新走 processInput，复用已持久化的 ChatImageAttachment，避免二次 JPEG 编码
        await processInput(text, replayImageAttachments: imageAttachments)
    }
}
