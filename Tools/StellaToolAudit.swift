import Foundation
import SwiftUI

enum StellaReceiptOutcome: String, Codable {
    case started, handlerReportedSuccess, handlerReportedFailure, unknown
}
struct StellaToolReceipt: Codable, Identifiable {
    let id: UUID
    let tool: String
    let started: Date
    var ended: Date?
    var outcome: StellaReceiptOutcome
}
actor StellaToolAudit {
    static let shared = StellaToolAudit()
    private let limit = 400
    private var active = Set<UUID>()
    private func path() throws -> URL {
        var dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
            .appendingPathComponent("StellaAudit", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                               attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try dir.setResourceValues(values)
        return dir.appendingPathComponent("receipts.json")
    }
    private func read() throws -> [StellaToolReceipt] {
        let url = try path()
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let bytes = try handle.read(upToCount: 512 * 1024 + 1) ?? Data()
        guard bytes.count <= 512 * 1024,
              var rows = try? JSONDecoder().decode([StellaToolReceipt].self, from: bytes),
              rows.count <= limit, Set(rows.map(\.id)).count == rows.count else {
            throw NSError(domain: "StellaAudit", code: 1, userInfo: [NSLocalizedDescriptionKey: "Local tool receipts could not be read. Review the audit store before executing additional tools."])
        }
        // A previous process might have performed an action before it crashed.
        for i in rows.indices where rows[i].outcome == .started && !active.contains(rows[i].id) {
            rows[i].outcome = .unknown
        }
        return rows
    }
    private func write(_ rows: [StellaToolReceipt]) throws {
        let bytes = try JSONEncoder().encode(rows)
        guard bytes.count <= 512 * 1024 else {
            throw NSError(domain: "StellaAudit", code: 2, userInfo: [NSLocalizedDescriptionKey: "Local receipt capacity reached."])
        }
        try bytes.write(to: path(), options: [.atomic, .completeFileProtection])
    }
    func begin(_ name: String) throws -> UUID {
        var rows = try read()
        while rows.count >= limit {
            guard let i = rows.firstIndex(where: { !active.contains($0.id) }) else {
                throw StellaDeviceError.busy
            }
            rows.remove(at: i)
        }
        let id = UUID()
        rows.append(StellaToolReceipt(id: id, tool: String(name.prefix(96)), started: Date(), ended: nil, outcome: .started))
        try write(rows)
        active.insert(id)
        return id
    }
    func finish(_ id: UUID, outcome: StellaReceiptOutcome) throws {
        defer { active.remove(id) }
        var rows = try read()
        guard active.contains(id), outcome != .started, let index = rows.firstIndex(where: { $0.id == id }) else {
            throw StellaDeviceError.invalid
        }
        rows[index].outcome = outcome
        rows[index].ended = Date()
        try write(rows)
    }
    func recent() throws -> [StellaToolReceipt] { try read() }
    func export() async throws -> String {
        let rows = try read()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let text = String(decoding: try encoder.encode(rows), as: UTF8.self)
        let name = "stella-receipts-" + UUID().uuidString.lowercased() + ".json"
        return try await NetRunnerWorkspace.shared.create(name, text: text)
    }
    func clear() throws {
        guard active.isEmpty else { throw StellaDeviceError.busy }
        try write([])
    }
    nonisolated static func outcome(_ raw: String) -> StellaReceiptOutcome {
        guard let value = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any],
              let success = value["success"] as? Bool else { return .unknown }
        return success ? .handlerReportedSuccess : .handlerReportedFailure
    }
    nonisolated static func recordFailure() -> Error {
        NSError(domain: "StellaAudit", code: 3,
                userInfo: [NSLocalizedDescriptionKey: "The tool was invoked, but its final receipt could not be persisted. Its effects may already have occurred; check them before retrying."])
    }
}

struct StellaAuditSettings: View {
    @State private var rows: [StellaToolReceipt] = []
    @State private var message = ""
    @State private var clearing = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Local tool execution receipts").font(.headline)
            Text("Records tool names, timestamps and handler-reported outcomes only. No arguments, credentials, response bodies or private content. A successful handler does not prove an external effect occurred. The journal is bounded and not tamper-proof.").font(.caption)
            Button("Refresh receipts") { Task { await refresh() } }
            Button("Export receipts to workspace") {
                Task {
                    do { try await StellaAppLock.requireUnlocked(); message = "Saved " + (try await StellaToolAudit.shared.export()) }
                    catch { message = error.localizedDescription }
                }
            }
            Button("Clear local receipt history", role: .destructive) { clearing = true }
            ForEach(rows.suffix(20).reversed()) { row in
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.tool).font(.caption.bold())
                    Text(row.outcome.rawValue + " · " + row.started.formatted()).font(.caption2)
                    Text(row.id.uuidString).font(.caption2).textSelection(.enabled)
                }
            }
            if !message.isEmpty { Text(message).font(.caption) }
        }
        .task { await refresh() }
        .confirmationDialog("Clear local tool receipt history? Exported copies remain in the workspace.", isPresented: $clearing) {
            Button("Clear receipts", role: .destructive) {
                Task {
                    do { try await StellaAppLock.requireUnlocked(); try await StellaToolAudit.shared.clear(); await refresh() }
                    catch { message = error.localizedDescription }
                }
            }
        }
    }
    private func refresh() async {
        do { try await StellaAppLock.requireUnlocked(); rows = try await StellaToolAudit.shared.recent() }
        catch { message = error.localizedDescription }
    }
}
