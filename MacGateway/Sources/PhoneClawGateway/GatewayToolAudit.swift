import Foundation
import CryptoKit

// Append-only record of everything asked of the tool surface: what was asked, what the owner was
// shown, who approved, when it started and ended, how it exited and a digest of what it printed.
// Each line carries the hash of the line before it, so a removed or edited line is detectable. The
// file lives in the gateway's own state folder, which no tool can write.

struct GatewayAuditRecord: Codable, Equatable, Sendable {
    enum Event: String, Codable, Sendable {
        case ran, refused, approvalRequired = "approval_required", approved, declined, expired
        case stopped, sessionStarted = "session_started", sessionEnded = "session_ended", switchedOff = "refused_off"
    }
    var time: Date
    var event: Event
    var device: String
    var deviceName: String
    var session: String?
    var tool: String?
    var toolClass: String?
    var digest: String?
    var pending: String?
    var detail: String?
    var exitCode: Int32?
    var timedOut: Bool?
    var outputSHA256: String?
    var redactions: Int?
    var seconds: Double?
    var receipt: String?
    /// Hash of the previous line ("" for the first line of a file).
    var previous: String = ""
}

final class GatewayToolAudit: @unchecked Sendable {
    private let directory: String?
    private let lock = NSLock()
    private var memory: [String] = []
    private var lastHash: [String: String] = [:]

    /// `directory` nil keeps the trail in memory only (tests).
    init(directory: String?) { self.directory = directory }

    private static func fileName(for date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyy-MM"
        return "tool-audit-\(f.string(from: date)).jsonl"
    }

    static func hash(_ line: String) -> String {
        SHA256.hash(data: Data(line.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func encoder() -> JSONEncoder {
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; enc.dateEncodingStrategy = .iso8601
        return enc
    }

    func append(_ record: GatewayAuditRecord) {
        lock.lock(); defer { lock.unlock() }
        var record = record
        guard let directory else {
            record.previous = memory.last.map(Self.hash) ?? ""
            if let d = try? Self.encoder().encode(record) { memory.append(String(decoding: d, as: UTF8.self)) }
            return
        }
        let path = directory + "/" + Self.fileName(for: record.time)
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        if lastHash[path] == nil {
            let existing = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
            lastHash[path] = existing.split(separator: "\n").last.map { Self.hash(String($0)) } ?? ""
        }
        record.previous = lastHash[path] ?? ""
        guard let d = try? Self.encoder().encode(record) else { return }
        let line = String(decoding: d, as: UTF8.self)
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        guard let handle = FileHandle(forWritingAtPath: path) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data((line + "\n").utf8))
        lastHash[path] = Self.hash(line)
    }

    /// Every record, oldest first (the in-memory trail, or all files in the folder).
    func lines() -> [String] {
        lock.lock(); defer { lock.unlock() }
        guard let directory else { return memory }
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [])
            .filter { $0.hasPrefix("tool-audit-") && $0.hasSuffix(".jsonl") }.sorted()
        return files.flatMap { ((try? String(contentsOfFile: directory + "/" + $0, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    }

    func records() -> [GatewayAuditRecord] {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return lines().compactMap { try? dec.decode(GatewayAuditRecord.self, from: Data($0.utf8)) }
    }

    /// True when every line of one file names the hash of the line before it.
    static func chainIntact(_ lines: [String]) -> Bool {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        var previous = ""
        for line in lines {
            guard let r = try? dec.decode(GatewayAuditRecord.self, from: Data(line.utf8)), r.previous == previous else { return false }
            previous = hash(line)
        }
        return true
    }
}
