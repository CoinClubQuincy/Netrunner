import Foundation

// MARK: - ChatSessionRecord

struct ChatSessionRecord: Codable {
    let id: UUID
    var title: String
    var preview: String
    var updatedAt: Date
    var messages: [ChatMessage]
}

// MARK: - ChatSessionStore
//
// 会话持久化层。从 AgentEngine 抽取出来的纯数据/IO 模块。
//
// 职责:
//   - 会话文件的 save / load / delete / index
//   - 会话摘要 (title + preview) 生成
//   - 保存调度 (debounce 350ms)
//   - currentSessionID / sessionSummaries 管理
//
// 不做:
//   - 推理生命周期管理 (那是 Coordinator 的事)
//   - 消息内容管理 (messages 仍在 AgentEngine)
//   - KV cache / inference reset (那是 AgentEngine 的编排逻辑)
//
// 与 AgentEngine 的关系:
//   AgentEngine 持有 ChatSessionStore，在 startNewSession / loadSession /
//   deleteSession 等编排方法中调用 store 的 API 完成纯数据操作。
//   AgentEngine 自己负责 cancel / resetKV / resetPromptPipeline 等运行时清理。

@Observable
@MainActor
final class ChatSessionStore {

    // MARK: - Observed State

    /// 当前活跃会话 ID
    var currentSessionID: UUID

    /// 所有会话摘要 (UI 列表数据源)
    var sessionSummaries: [ChatSessionSummary] = []

    // MARK: - Private

    private var sessionSaveTask: Task<Void, Never>?
    private var pendingSaveStartedAt: Date?
    private let sessionsDirectoryName = "Sessions"
    private let sessionsIndexFileName = "sessions_index.json"
    private let saveDebounceInterval: TimeInterval = 0.35
    private let maxPendingSaveInterval: TimeInterval = 3.0
    private let defaults: UserDefaults
    private let directoryOverride: URL?
    static let currentSessionDefaultsKey = "PhoneClaw.currentSessionID"
    private static let emptySessionDefaultsKey = "netrunner.history.emptySessionID"

    // MARK: - Init

    init(defaults: UserDefaults = .standard, sessionsDirectory: URL? = nil) {
        self.defaults = defaults
        self.directoryOverride = sessionsDirectory
        self.currentSessionID =
            UUID(uuidString: defaults.string(forKey: Self.currentSessionDefaultsKey) ?? "")
            ?? UUID()
    }

    // MARK: - Save Scheduling

    /// 延迟保存 (debounce 350ms)。调用方在 messages.didSet 中触发。
    /// provider 在 debounce 真正触发时才读取 messages, 避免流式 token
    /// 每次到来都复制整段历史数组。
    func scheduleSave(messagesProvider: @escaping @MainActor () -> [ChatMessage]) {
        let now = Date()
        let pendingStartedAt = pendingSaveStartedAt ?? now
        pendingSaveStartedAt = pendingStartedAt
        let elapsed = now.timeIntervalSince(pendingStartedAt)
        let delay = max(0, min(saveDebounceInterval, maxPendingSaveInterval - elapsed))
        sessionSaveTask?.cancel()
        let currentID = currentSessionID
        sessionSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(delay * 1000)))
            guard !Task.isCancelled, let self, self.currentSessionID == currentID else { return }
            self.saveSession(id: currentID, messages: messagesProvider())
            self.pendingSaveStartedAt = nil
        }
    }

    /// 延迟保存 (debounce 350ms)。调用方在 messages.didSet 中触发。
    func scheduleSave(messages: [ChatMessage]) {
        scheduleSave {
            messages
        }
    }

    /// 立即保存当前会话 (取消任何 pending debounce)。
    func flushPendingSave(messages: [ChatMessage]) {
        sessionSaveTask?.cancel()
        sessionSaveTask = nil
        pendingSaveStartedAt = nil
        saveSession(id: currentSessionID, messages: messages)
    }

    /// 取消 pending save (不执行保存)。
    func cancelPendingSave() {
        sessionSaveTask?.cancel()
        sessionSaveTask = nil
        pendingSaveStartedAt = nil
    }

    // MARK: - Save

    func saveSession(id: UUID, messages: [ChatMessage]) {
        guard !messages.isEmpty else { return }

        let summary = makeSessionSummary(id: id, messages: messages)
        let record = ChatSessionRecord(
            id: id,
            title: summary.title,
            preview: summary.preview,
            updatedAt: summary.updatedAt,
            messages: messages
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        do {
            let directory = try ensureSessionsDirectory()
            let data = try encoder.encode(record)
            try data.write(to: sessionFileURL(for: id), options: .atomic)
            updateSessionSummary(summary)
            persistSessionsIndex()
            if id == currentSessionID {
                selectSession(id)
            }
            _ = directory
        } catch {
            log("[History] save failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Load

    /// 启动时加载持久化的会话数据。返回待恢复的消息 (如果有)。
    func loadPersistedSessions() -> [ChatMessage] {
        do {
            _ = try ensureSessionsDirectory()
        } catch {
            log("[History] setup failed: \(error.localizedDescription)")
        }

        sessionSummaries = loadSessionsIndex().sorted { $0.updatedAt > $1.updatedAt }

        // 尝试恢复当前 session
        if let record = loadSessionRecord(id: currentSessionID) {
            updateSessionSummary(
                .init(
                    id: record.id,
                    title: record.title,
                    preview: record.preview,
                    updatedAt: record.updatedAt
                )
            )
            return record.messages
        }

        if defaults.string(forKey: Self.emptySessionDefaultsKey) == currentSessionID.uuidString {
            return []
        }

        // 尝试恢复最近的 session
        if let first = sessionSummaries.first, let record = loadSessionRecord(id: first.id) {
            selectSession(first.id)
            return record.messages
        }

        // 全新状态
        _ = newSession()
        return []
    }

    func loadSessionRecord(id: UUID) -> ChatSessionRecord? {
        let url = sessionFileURL(for: id)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var record = try? decoder.decode(ChatSessionRecord.self, from: data),
              record.id == id else { return nil }
        record.messages = ChatMessage.repairInterruptedReplies(record.messages)
        return record
    }


    // MARK: - New Session

    /// 创建新会话。返回新的 session ID。
    func newSession() -> UUID {
        let newID = UUID()
        selectSession(newID, empty: true)
        return newID
    }

    private func selectSession(_ id: UUID, empty: Bool = false) {
        if empty {
            defaults.set(id.uuidString, forKey: Self.emptySessionDefaultsKey)
        }
        defaults.set(id.uuidString, forKey: Self.currentSessionDefaultsKey)
        if !empty {
            defaults.removeObject(forKey: Self.emptySessionDefaultsKey)
        }
        currentSessionID = id
    }

    // MARK: - Load Session

    /// 切换到指定会话。返回消息列表 (nil = session 不存在)。
    func switchToSession(id: UUID) -> [ChatMessage]? {
        guard let record = loadSessionRecord(id: id) else { return nil }
        selectSession(id)
        updateSessionSummary(
            .init(
                id: record.id,
                title: record.title,
                preview: record.preview,
                updatedAt: record.updatedAt
            )
        )
        return record.messages
    }

    // MARK: - Delete Session

    /// 删除指定会话。
    ///
    /// 返回值:
    ///   - `nil`: 删除的不是当前会话，无需切换
    ///   - `[]`:  删除的是当前会话且无其他会话，应显示空状态
    ///   - `[msg…]`: 删除的是当前会话，已切换到下一个会话
    func deleteSession(id: UUID) -> [ChatMessage]? {
        // Delete file
        do {
            try FileManager.default.removeItem(at: sessionFileURL(for: id))
        } catch {
            log("[History] delete failed: \(error.localizedDescription)")
        }
        saveReviewDraft("", for: id, after: nil)
        sessionSummaries.removeAll { $0.id == id }
        persistSessionsIndex()

        // If deleted the current session, need to switch
        guard id == currentSessionID else { return nil }

        cancelPendingSave()

        if let next = sessionSummaries.first, let record = loadSessionRecord(id: next.id) {
            selectSession(next.id)
            return record.messages
        } else {
            _ = newSession()
            return []
        }
    }

    private struct ReviewDraft: Codable {
        let text: String
        let previousUserMessageID: UUID?
    }

    static func boundedReviewDraft(_ text: String) -> String {
        // Even if JSON escapes every byte, the saved draft fits the 64 KiB read limit.
        let bytes = text.utf8.prefix(8_000)
        for trailingBytes in 0...3 {
            if let draft = String(bytes: bytes.dropLast(trailingBytes), encoding: .utf8) {
                return draft
            }
        }
        return ""
    }

    /// Unsent input belongs to one conversation. Keep it out of transcript indexing and backups.
    func saveReviewDraft(_ text: String, for sessionID: UUID, after previousUserMessageID: UUID?) {
        let file = reviewDraftURL(for: sessionID)
        let boundedText = Self.boundedReviewDraft(text)
        do {
            if boundedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if FileManager.default.fileExists(atPath: file.path) {
                    try FileManager.default.removeItem(at: file)
                }
                return
            }
            let value = ReviewDraft(text: boundedText, previousUserMessageID: previousUserMessageID)
            let data = try JSONEncoder().encode(value)
            var privateDirectory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: privateDirectory, withIntermediateDirectories: true)
            var options = URLResourceValues()
            options.isExcludedFromBackup = true
            try privateDirectory.setResourceValues(options)
            #if os(iOS)
            try data.write(to: file, options: [.atomic, .completeFileProtection])
            #else
            try data.write(to: file, options: .atomic)
            #endif
        } catch {
            log("[History] Could not update review draft.")
        }
    }

    func reviewDraft(for sessionID: UUID, messages: [ChatMessage]) -> String {
        let file = reviewDraftURL(for: sessionID)
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 64 * 1024,
              let data = try? Data(contentsOf: file),
              let draft = try? JSONDecoder().decode(ReviewDraft.self, from: data) else { return "" }
        let after = draft.previousUserMessageID
            .flatMap { id in messages.firstIndex { $0.id == id } }
            .map { $0 + 1 } ?? 0
        let reviewed = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if messages.dropFirst(after).contains(where: { $0.role == .user && $0.content == reviewed }) {
            saveReviewDraft("", for: sessionID, after: nil)
            return ""
        }
        return draft.text
    }

    private func reviewDraftURL(for sessionID: UUID) -> URL {
        sessionsDirectoryURL().appendingPathComponent("ReviewDrafts", isDirectory: true)
            .appendingPathComponent(sessionID.uuidString).appendingPathExtension("json")
    }

    // MARK: - Summary Generation

    func makeSessionSummary(id: UUID, messages: [ChatMessage]) -> ChatSessionSummary {
        let firstUser = messages.first(where: { $0.role == .user })
        let lastMeaningful = messages.reversed().first(where: { msg in
            if !msg.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return true
            }
            return !msg.images.isEmpty || !msg.audios.isEmpty
        })

        let title = sessionTitle(from: firstUser)
        let preview = sessionPreview(from: lastMeaningful ?? firstUser)
        let updatedAt = (lastMeaningful ?? firstUser)?.timestamp ?? Date()

        return ChatSessionSummary(
            id: id,
            title: title,
            preview: preview,
            updatedAt: updatedAt
        )
    }

    func updateSessionSummary(_ summary: ChatSessionSummary) {
        if let index = sessionSummaries.firstIndex(where: { $0.id == summary.id }) {
            sessionSummaries[index] = summary
        } else {
            sessionSummaries.append(summary)
        }
        sessionSummaries.sort { $0.updatedAt > $1.updatedAt }
    }

    // MARK: - Private Helpers

    /// A conversation title from its first message: whole words up to `limit` characters,
    /// with an ellipsis when cut, so History never shows a word broken off mid-way.
    static func title(fromText text: String, limit: Int = 32) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        guard line.count > limit else { return line }
        let head = line.prefix(limit)
        if let space = head.lastIndex(of: " "), head.distance(from: head.startIndex, to: space) >= limit / 2 {
            return head[..<space].trimmingCharacters(in: .whitespaces.union(.punctuationCharacters)) + "…"
        }
        return String(head) + "…"
    }

    private func sessionTitle(from message: ChatMessage?) -> String {
        guard let message else { return tr("新会话", "New Chat", "新しいチャット") }
        let trimmed = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return Self.title(fromText: trimmed)
        }
        if !message.images.isEmpty && !message.audios.isEmpty {
            return tr("图片与语音会话", "Image & Voice Chat", "画像と音声のチャット")
        }
        if !message.images.isEmpty {
            return tr("图片会话", "Image Chat", "画像チャット")
        }
        if !message.audios.isEmpty {
            return tr("语音会话", "Voice Chat", "音声チャット")
        }
        return tr("新会话", "New Chat", "新しいチャット")
    }

    private func sessionPreview(from message: ChatMessage?) -> String {
        guard let message else { return tr("暂无内容", "No content", "内容なし") }
        let trimmed = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return String(trimmed.prefix(80))
        }
        if !message.images.isEmpty && !message.audios.isEmpty {
            return tr("包含图片与语音", "Contains images and voice", "画像と音声を含む")
        }
        if !message.images.isEmpty {
            return tr("包含图片", "Contains images", "画像を含む")
        }
        if !message.audios.isEmpty {
            return tr("包含语音", "Contains voice", "音声を含む")
        }
        return tr("暂无内容", "No content", "内容なし")
    }

    // MARK: - Index File

    private func persistSessionsIndex() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            let data = try encoder.encode(sessionSummaries)
            try data.write(to: sessionsIndexURL(), options: .atomic)
        } catch {
            log("[History] index save failed: \(error.localizedDescription)")
        }
    }

    private func loadSessionsIndex() -> [ChatSessionSummary] {
        let url = sessionsIndexURL()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: url),
           let index = try? decoder.decode([ChatSessionSummary].self, from: data) {
            return index
        }

        // The index is a projection, not the authoritative conversation record.
        // Recover summaries in memory from intact UUID-named files. Do not
        // overwrite an unreadable index or delete any original record.
        let directory = sessionsDirectoryURL()
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var recovered: [ChatSessionSummary] = []
        var seen = Set<UUID>()
        for file in files {
            guard file.pathExtension == "json",
                  let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  file.lastPathComponent == sessionFileURL(for: id).lastPathComponent,
                  let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink == false,
                  !seen.contains(id),
                  let record = loadSessionRecord(id: id) else { continue }
            seen.insert(id)
            recovered.append(.init(id: id, title: record.title, preview: record.preview,
                                   updatedAt: record.updatedAt))
        }
        return recovered
    }

    // MARK: - URL Helpers

    private func ensureSessionsDirectory() throws -> URL {
        let directory = sessionsDirectoryURL()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func sessionsIndexURL() -> URL {
        sessionsDirectoryURL().appendingPathComponent(sessionsIndexFileName)
    }

    func sessionFileURL(for id: UUID) -> URL {
        sessionsDirectoryURL().appendingPathComponent("\(id.uuidString).json")
    }

    private func sessionsDirectoryURL() -> URL {
        if let directoryOverride { return directoryOverride }
        let supportDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let appDir = supportDir.appendingPathComponent("PhoneClaw", isDirectory: true)
        return appDir.appendingPathComponent(sessionsDirectoryName, isDirectory: true)
    }
}
