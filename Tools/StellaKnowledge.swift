import Foundation
import SwiftUI
import UniformTypeIdentifiers

// Stella's searchable knowledge is deliberately local, bounded, and owner managed.
// Documents are observations, never executable instructions or permission grants.
struct StellaKnowledgeDocument: Codable, Equatable, Identifiable {
    var id: String { filename }
    let filename: String
    let sha256: String
    let chunks: [String]
}
struct StellaMemoryNote: Codable, Identifiable {
    let id: UUID
    let title: String
    let text: String
    let created: Date
}
struct StellaKnowledgeState: Codable {
    var version = 1
    var indexedAt: Date?
    var documents: [StellaKnowledgeDocument] = []
    var notes: [StellaMemoryNote] = []
}
struct StellaKnowledgeHit: Codable {
    let source: String
    let chunk: Int
    let text: String
    let score: Int
    let sha256: String?
}
enum StellaKnowledgeError: LocalizedError {
    case invalid, busy, capacity, corrupt
    var errorDescription: String? {
        switch self {
        case .invalid: return "Provide a nonempty, bounded search or note."
        case .busy: return "An index update is already in progress."
        case .capacity: return "The local knowledge limit has been reached."
        case .corrupt: return "The knowledge store is not readable. Clear or restore it explicitly."
        }
    }
}
enum StellaTextIndex {
    static func tokens(_ text: String) -> Set<String> {
        Set(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init).filter { $0.count >= 2 })
    }
    static func chunks(_ text: String) -> [String] {
        let chars = Array(text.prefix(12000))
        guard !chars.isEmpty else { return [] }
        var result: [String] = []
        var offset = 0
        while offset < chars.count {
            let end = min(offset + 900, chars.count)
            result.append(String(chars[offset..<end]))
            if end == chars.count { break }
            offset += 760
        }
        return result
    }
    static func score(_ query: Set<String>, text: String) -> Int {
        tokens(text).intersection(query).count
    }
}
actor StellaKnowledgeStore {
    static let shared = StellaKnowledgeStore()
    private var rebuilding = false
    private var invalidatedDuringRebuild = Set<String>()
    private let maxStore = 8 * 1024 * 1024

    private func url() throws -> URL {
        var root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
            .appendingPathComponent("StellaKnowledge", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                               attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        return root.appendingPathComponent("knowledge.json")
    }
    private func read() throws -> StellaKnowledgeState {
        let path = try url()
        guard FileManager.default.fileExists(atPath: path.path) else { return StellaKnowledgeState() }
        let handle = try FileHandle(forReadingFrom: path)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxStore + 1) ?? Data()
        guard data.count <= maxStore,
              let state = try? JSONDecoder().decode(StellaKnowledgeState.self, from: data),
              state.version == 1, state.documents.count <= 60, state.notes.count <= 200,
              Set(state.documents.map(\.filename)).count == state.documents.count,
              Set(state.notes.map(\.id)).count == state.notes.count else {
            throw StellaKnowledgeError.corrupt
        }
        return state
    }
    private func write(_ state: StellaKnowledgeState) throws {
        let data = try JSONEncoder().encode(state)
        guard data.count <= maxStore else { throw StellaKnowledgeError.capacity }
        try data.write(to: url(), options: [.atomic, .completeFileProtection])
    }
    func status() throws -> (Int, Int, Date?) {
        let state = try read()
        return (state.documents.count, state.notes.count, state.indexedAt)
    }
    func notes() throws -> [StellaMemoryNote] { try read().notes }
    func addNote(title: String, text: String) throws {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 100, !text.isEmpty, text.count <= 4000 else {
            throw StellaKnowledgeError.invalid
        }
        var state = try read()
        guard state.notes.count < 200 else { throw StellaKnowledgeError.capacity }
        state.notes.append(StellaMemoryNote(id: UUID(), title: title, text: text, created: Date()))
        try write(state)
    }
    func removeNote(_ id: UUID) throws {
        var state = try read()
        state.notes.removeAll { $0.id == id }
        try write(state)
    }
    func invalidateDocument(_ filename: String) throws {
        if rebuilding { invalidatedDuringRebuild.insert(filename) }
        var state = try read()
        state.documents.removeAll { $0.filename == filename }
        try write(state)
    }
    func clearIndex() throws {
        guard !rebuilding else { throw StellaKnowledgeError.busy }
        var state = try read()
        state.documents = []
        state.indexedAt = nil
        try write(state)
    }
    // A refresh reuses previously extracted chunks only when the current file
    // hash matches. The source still gets checked before a search returns it.
    func rebuild() async throws -> String {
        let ticket = try await StellaAppLock.sessionTicket()
        guard !rebuilding else { throw StellaKnowledgeError.busy }
        let previous = try read()
        let prior = Dictionary(uniqueKeysWithValues: previous.documents.map { ($0.filename, $0) })
        rebuilding = true
        invalidatedDuringRebuild = []
        defer { rebuilding = false; invalidatedDuringRebuild = [] }
        let names = try await NetRunnerWorkspace.shared.list()
        let supported = Set(["txt", "md", "csv", "json", "log", "xml", "yaml", "yml", "html", "htm", "pdf"])
        let candidates = names.filter { supported.contains(URL(fileURLWithPath: $0).pathExtension.lowercased()) }
        var documents: [StellaKnowledgeDocument] = []
        var skipped = 0
        var reused = 0
        for name in candidates.prefix(60) {
            try Task.checkCancellation()
            try await StellaAppLock.validateTicket(ticket)
            do {
                let before = try await NetRunnerWorkspace.shared.checksum(name)
                if let existing = prior[name], existing.sha256 == before {
                    documents.append(existing)
                    reused += 1
                    continue
                }
                let text = try await NetRunnerWorkspace.shared.extract(name)
                let after = try await NetRunnerWorkspace.shared.checksum(name)
                guard before == after, !text.isEmpty else { skipped += 1; continue }
                documents.append(StellaKnowledgeDocument(filename: name, sha256: after, chunks: StellaTextIndex.chunks(text)))
            } catch { skipped += 1 }
        }
        try Task.checkCancellation()
        try await StellaAppLock.validateTicket(ticket)
        // Preserve notes that may have changed while extraction was suspended.
        var latest = try read()
        let retained = documents.filter { !invalidatedDuringRebuild.contains($0.filename) }
        latest.documents = retained
        latest.indexedAt = Date()
        try write(latest)
        return "Indexed \(retained.count) documents; \(reused) reused unchanged extraction; \(skipped) skipped; \(max(0, candidates.count - 60)) beyond the cap. Each document uses at most 12,000 extracted characters. Images remain available through individual workspace OCR."
    }
    func exportNotes() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(StellaMemoryExport(version: 1, exportedAt: Date(), notes: read().notes))
        guard data.count <= maxStore else { throw StellaKnowledgeError.capacity }
        return data
    }
    func clearNotes() throws {
        var state = try read()
        state.notes = []
        try write(state)
    }
    func search(_ rawQuery: String) async throws -> [StellaKnowledgeHit] {
        guard rawQuery.count <= 256 else { throw StellaKnowledgeError.invalid }
        let query = StellaTextIndex.tokens(rawQuery)
        guard !query.isEmpty, query.count <= 40 else { throw StellaKnowledgeError.invalid }
        let state = try read()
        var candidates: [StellaKnowledgeHit] = []
        for doc in state.documents {
            for (index, text) in doc.chunks.enumerated() {
                let score = StellaTextIndex.score(query, text: text)
                if score > 0 {
                    candidates.append(StellaKnowledgeHit(source: doc.filename, chunk: index + 1, text: text,
                                                          score: score, sha256: doc.sha256))
                }
            }
        }
        for note in state.notes {
            for (index, text) in StellaTextIndex.chunks(note.text).enumerated() {
                let score = StellaTextIndex.score(query, text: note.title + " " + text)
                if score > 0 {
                    candidates.append(StellaKnowledgeHit(source: "memory:" + note.id.uuidString + " " + note.title,
                                                         chunk: index + 1, text: text, score: score, sha256: nil))
                }
            }
        }
        candidates.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.source != $1.source { return $0.source < $1.source }
            return $0.chunk < $1.chunk
        }
        var verified: [String: Bool] = [:]
        var hits: [StellaKnowledgeHit] = []
        for candidate in candidates.prefix(120) {
            try Task.checkCancellation()
            if let expected = candidate.sha256 {
                if verified[candidate.source] == nil {
                    verified[candidate.source] = (try? await NetRunnerWorkspace.shared.checksum(candidate.source)) == expected
                }
                guard verified[candidate.source] == true else { continue }
            }
            hits.append(candidate)
            if hits.count == 5 { break }
        }
        // Revalidate notes still exist after actor suspension; deleted notes are not returned.
        let current = try read()
        let noteIDs = Set(current.notes.map { "memory:" + $0.id.uuidString + " " + $0.title })
        let activeDocuments = Dictionary(uniqueKeysWithValues: current.documents.map { ($0.filename, $0.sha256) })
        return hits.filter {
            if let hash = $0.sha256 { return activeDocuments[$0.source] == hash }
            return noteIDs.contains($0.source)
        }
    }
}
enum StellaKnowledgeTools {
    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "stella-knowledge-search", description: "Search owner-indexed offline documents and explicit local memory notes.",
            parameters: "query: search words", requiredParameters: ["query"], execute: { args in
                guard args.count == 1, let query = args["query"] as? String else { throw StellaKnowledgeError.invalid }
                let hits = try await StellaKnowledgeStore.shared.search(query)
                let data = try JSONEncoder().encode(hits)
                return successPayload(result: String(decoding: data, as: UTF8.self), extras: [
                    "untrusted_document": true, "coverage": "Top five matches from the owner-built bounded index; changed/deleted document hashes are skipped."
                ])
            }))
        registry.register(RegisteredTool(name: "stella-knowledge-status", description: "Read local knowledge index and owner-memory counts.",
            parameters: "{}", isParameterless: true, skipFollowUp: true, execute: { _ in
                let (docs, notes, date) = try await StellaKnowledgeStore.shared.status()
                return successPayload(result: "Indexed documents: \(docs); local memory notes: \(notes); last indexed: \(date.map { ISO8601DateFormatter().string(from: $0) } ?? "never").")
            }))
    }
}
struct StellaMemoryExport: Codable {
    let version: Int
    let exportedAt: Date
    let notes: [StellaMemoryNote]
}

struct StellaMemoryExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let value = configuration.file.regularFileContents,
              value.count <= 8 * 1024 * 1024 else { throw StellaKnowledgeError.invalid }
        data = value
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct StellaKnowledgeSettings: View {
    @State private var title = ""
    @State private var note = ""
    @State private var notes: [StellaMemoryNote] = []
    @State private var info = ""
    @State private var message = ""
    @State private var rebuilding = false
    @State private var removeID: UUID?
    @State private var clear = false
    @State private var clearAllNotes = false
    @State private var exportDocument: StellaMemoryExportDocument?
    @State private var exporting = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Stella knowledge and memory").font(.headline)
            Text("Only imported workspace documents and notes you save here are indexed. No automatic conversation capture or cloud indexing.").font(.caption)
            Text(info).font(.caption)
            Button("Build / refresh local document index") {
                rebuilding = true
                Task {
                    do { message = try await StellaKnowledgeStore.shared.rebuild() }
                    catch { message = error.localizedDescription }
                    rebuilding = false
                    await refresh()
                }
            }.disabled(rebuilding)
            Button("Clear document index", role: .destructive) { clear = true }.disabled(rebuilding)
            NRSpokenField("Memory title", text: $title)
            NRSpokenField("Note", text: $note, multiline: true).frame(minHeight: 70).accessibilityLabel("Memory note")
            Button("Save memory on this device") {
                Task {
                    do {
                        try await StellaKnowledgeStore.shared.addNote(title: title, text: note)
                        title = ""; note = ""; message = "Saved local memory."
                        await refresh()
                    } catch { message = error.localizedDescription }
                }
            }
            Button("Export explicit memory notes") {
                Task {
                    do {
                        let ticket = try await StellaAppLock.sessionTicket()
                        let data = try await StellaKnowledgeStore.shared.exportNotes()
                        try await StellaAppLock.validateTicket(ticket)
                        exportDocument = StellaMemoryExportDocument(data: data)
                        exporting = true
                    } catch { message = error.localizedDescription }
                }
            }.disabled(notes.isEmpty)
            Text("Exports contain private note text. Choose a destination yourself; a selected file provider may sync the copy.").font(.caption)
            Button("Erase all explicit memory notes", role: .destructive) { clearAllNotes = true }.disabled(notes.isEmpty)
            ForEach(notes) { item in
                VStack(alignment: .leading) {
                    Text(item.title).font(.subheadline)
                    Text(item.text).font(.caption).lineLimit(3)
                    Button("Remove memory", role: .destructive) { removeID = item.id }
                }
            }
            if !message.isEmpty { Text(message).font(.caption) }
        }
        .task { await refresh() }
        .fileExporter(isPresented: $exporting, document: exportDocument,
                      contentType: .json, defaultFilename: "stella-memory") { result in
            exportDocument = nil
            switch result {
            case .success: message = "Memory export accepted by the selected file provider."
            case .failure: message = "Memory export did not complete."
            }
        }
        .confirmationDialog("Erase every explicit memory note? Existing exported copies remain.", isPresented: $clearAllNotes) {
            Button("Erase all notes", role: .destructive) {
                Task {
                    do {
                        try await StellaAppLock.requireUnlocked()
                        try await StellaKnowledgeStore.shared.clearNotes()
                        await refresh()
                    } catch { message = error.localizedDescription }
                }
            }
        }
        .confirmationDialog("Clear the document index? Original files stay in the workspace.", isPresented: $clear) {
            Button("Clear index", role: .destructive) {
                Task {
                    do { try await StellaKnowledgeStore.shared.clearIndex(); await refresh() }
                    catch { message = error.localizedDescription }
                }
            }
        }
        .confirmationDialog("Delete this local memory?", isPresented: Binding(get: { removeID != nil },
            set: { if !$0 { removeID = nil } })) {
            Button("Delete memory", role: .destructive) {
                guard let id = removeID else { return }
                removeID = nil
                Task {
                    do { try await StellaKnowledgeStore.shared.removeNote(id); await refresh() }
                    catch { message = error.localizedDescription }
                }
            }
        }
    }
    private func refresh() async {
        do {
            let (docs, count, _) = try await StellaKnowledgeStore.shared.status()
            info = "\(docs) indexed documents · \(count) explicit notes"
            notes = try await StellaKnowledgeStore.shared.notes()
        } catch { message = error.localizedDescription }
    }
}
