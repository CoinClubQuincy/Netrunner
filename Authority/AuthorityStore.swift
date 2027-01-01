import Foundation
import SQLite3

// Transactional local Authority store (M2.01). SQLite with versioned migrations,
// file protection on iOS, hash-chained audit log, durable action journal.

final class AuthorityStore: @unchecked Sendable {
    static let schemaVersion = 1
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    let url: URL
    private let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .millisecondsSince1970; e.outputFormatting = .sortedKeys; return e }()
    private let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .millisecondsSince1970; return d }()
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private static let migrations: [String] = [
        """
        CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
        CREATE TABLE records(kind TEXT NOT NULL, id TEXT NOT NULL, json BLOB NOT NULL, updated REAL NOT NULL, PRIMARY KEY(kind, id));
        CREATE TABLE audit(seq INTEGER PRIMARY KEY, json BLOB NOT NULL);
        CREATE TABLE journal(action_id TEXT PRIMARY KEY, json BLOB NOT NULL);
        INSERT INTO meta VALUES('policy_revision', '1');
        """,
    ]

    static func defaultURL() throws -> URL {
        let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                              appropriateFor: nil, create: true)
            .appendingPathComponent("StellaAuthority", isDirectory: true)
        try prepareDirectory(dir)
        return dir.appendingPathComponent("authority.sqlite")
    }

    /// The store's folder: owner-only, out of device backups, and (on iOS) protected so the
    /// database, its WAL and SHM files and anything else created there inherit the class.
    static func prepareDirectory(_ dir: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        #if os(iOS)
        try? fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: dir.path)
        #endif
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = dir
        try target.setResourceValues(values)
    }

    /// Every file SQLite keeps for the database at `url`.
    static func files(of url: URL) -> [URL] {
        ["", "-wal", "-shm", "-journal"].map { URL(fileURLWithPath: url.path + $0) }
    }

    init(url: URL) throws {
        self.url = url
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw AuthorityError.storage("open failed")
        }
        // Deleted rows are overwritten, not left in free pages.
        try exec("PRAGMA secure_delete=ON; PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON;")
        Self.protect(url)
        guard try scalar("PRAGMA integrity_check") == "ok" else { throw AuthorityError.corrupt("integrity_check") }
        try migrate()
        try markInterruptedDispatches()
        try verifyAuditChain()
    }
    deinit { if db != nil { sqlite3_close(db) } }

    private static func protect(_ url: URL) {
        for file in files(of: url) where FileManager.default.fileExists(atPath: file.path) {
            #if os(iOS)
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                                   ofItemAtPath: file.path)
            #endif
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }

    /// Overwrites every record, closes the database and removes it with its WAL, SHM and journal.
    /// The store cannot be used afterwards.
    func erase() throws {
        lock.lock(); defer { lock.unlock() }
        guard db != nil else { return }
        try exec("DELETE FROM records; DELETE FROM audit; DELETE FROM journal; DELETE FROM meta;")
        try exec("PRAGMA wal_checkpoint(TRUNCATE); VACUUM;")
        sqlite3_close(db)
        db = nil
        for file in Self.files(of: url) {
            do { try FileManager.default.removeItem(at: file) } catch CocoaError.fileNoSuchFile {
            } catch { throw AuthorityError.storage("erase: \((error as NSError).code)") }
        }
    }

    // MARK: SQL helpers
    private func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let message = err.map { String(cString: $0) } ?? "exec"
            sqlite3_free(err)
            throw AuthorityError.storage(message)
        }
    }
    private func prepare(_ sql: String, _ binds: [Any]) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else {
            throw AuthorityError.storage(String(cString: sqlite3_errmsg(db)))
        }
        for (i, value) in binds.enumerated() {
            let index = Int32(i + 1)
            switch value {
            case let v as String: sqlite3_bind_text(s, index, v, -1, Self.transient)
            case let v as Data: _ = v.withUnsafeBytes { sqlite3_bind_blob(s, index, $0.baseAddress, Int32(v.count), Self.transient) }
            case let v as Double: sqlite3_bind_double(s, index, v)
            case let v as Int: sqlite3_bind_int64(s, index, Int64(v))
            default: sqlite3_finalize(s); throw AuthorityError.storage("bind type")
            }
        }
        return s
    }
    private func run(_ sql: String, _ binds: [Any] = []) throws {
        let s = try prepare(sql, binds)
        defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_DONE else { throw AuthorityError.storage(String(cString: sqlite3_errmsg(db))) }
    }
    private func rows(_ sql: String, _ binds: [Any] = []) throws -> [Data] {
        let s = try prepare(sql, binds)
        defer { sqlite3_finalize(s) }
        var out: [Data] = []
        while true {
            let rc = sqlite3_step(s)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw AuthorityError.storage(String(cString: sqlite3_errmsg(db))) }
            let n = Int(sqlite3_column_bytes(s, 0))
            out.append(n == 0 ? Data() : Data(bytes: sqlite3_column_blob(s, 0), count: n))
        }
        return out
    }
    private func scalar(_ sql: String, _ binds: [Any] = []) throws -> String? {
        let s = try prepare(sql, binds)
        defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_ROW, let c = sqlite3_column_text(s, 0) else { return nil }
        return String(cString: c)
    }
    func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE")
        do { let v = try body(); try exec("COMMIT"); return v }
        catch { try? exec("ROLLBACK"); throw error }
    }

    private func migrate() throws {
        let current = Int(try scalar("PRAGMA user_version") ?? "0") ?? 0
        guard current <= Self.migrations.count else { throw AuthorityError.corrupt("schema newer than app (\(current))") }
        for v in current..<Self.migrations.count {
            try transaction {
                try exec(Self.migrations[v])
                try exec("PRAGMA user_version = \(v + 1)")
            }
        }
    }

    // MARK: Policy revision
    var policyRevision: Int {
        lock.lock(); defer { lock.unlock() }
        return Int((try? scalar("SELECT value FROM meta WHERE key='policy_revision'")) ?? "1") ?? 1
    }
    private func bumpRevision() throws {
        try run("UPDATE meta SET value = CAST(CAST(value AS INTEGER) + 1 AS TEXT) WHERE key='policy_revision'")
    }

    // MARK: Records
    func put<R: AuthorityRecord>(_ record: R, actor: String) throws {
        try transaction {
            let data = try encoder.encode(record)
            try run("INSERT OR REPLACE INTO records(kind,id,json,updated) VALUES(?,?,?,?)",
                    [R.kind.rawValue, record.id, data, Date().timeIntervalSince1970])
            if R.affectsPolicy { try bumpRevision() }
            try appendAudit(actor: actor, subject: R.kind.rawValue + ":" + record.id, decision: "write", detail: AuthorityHash.hex(data))
        }
    }
    func get<R: AuthorityRecord>(_ type: R.Type, _ id: String) throws -> R? {
        lock.lock(); defer { lock.unlock() }
        guard let data = try rows("SELECT json FROM records WHERE kind=? AND id=?", [R.kind.rawValue, id]).first else { return nil }
        return try decoder.decode(R.self, from: data)
    }
    func all<R: AuthorityRecord>(_ type: R.Type) throws -> [R] {
        lock.lock(); defer { lock.unlock() }
        return try rows("SELECT json FROM records WHERE kind=? ORDER BY id", [R.kind.rawValue]).map { try decoder.decode(R.self, from: $0) }
    }
    func delete<R: AuthorityRecord>(_ type: R.Type, _ id: String, actor: String) throws {
        try transaction {
            try run("DELETE FROM records WHERE kind=? AND id=?", [R.kind.rawValue, id])
            if R.affectsPolicy { try bumpRevision() }
            try appendAudit(actor: actor, subject: R.kind.rawValue + ":" + id, decision: "delete", detail: "")
        }
    }

    // MARK: Audit (hash chain)
    @discardableResult
    func appendAudit(actor: String, subject: String, decision: String, detail: String) throws -> AuthorityAuditEvent {
        lock.lock(); defer { lock.unlock() }
        let last = try rows("SELECT json FROM audit ORDER BY seq DESC LIMIT 1").first.map { try decoder.decode(AuthorityAuditEvent.self, from: $0) }
        let seq = (last?.seq ?? 0) + 1
        let at = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 * 1000).rounded() / 1000)
        let prev = last?.hash ?? "genesis"
        let rev = Int(try scalar("SELECT value FROM meta WHERE key='policy_revision'") ?? "1") ?? 1
        let hash = AuthorityAuditEvent.computeHash(seq: seq, at: at, actor: actor, revision: rev, subject: subject,
                                                   decision: decision, detail: detail, prev: prev)
        let event = AuthorityAuditEvent(seq: seq, at: at, actor: actor, policyRevision: rev, subject: subject,
                                        decision: decision, detail: detail, prevHash: prev, hash: hash)
        try run("INSERT INTO audit(seq,json) VALUES(?,?)", [seq, try encoder.encode(event)])
        return event
    }
    func auditEvents() throws -> [AuthorityAuditEvent] {
        lock.lock(); defer { lock.unlock() }
        return try rows("SELECT json FROM audit ORDER BY seq").map { try decoder.decode(AuthorityAuditEvent.self, from: $0) }
    }
    func verifyAuditChain() throws {
        var prev = "genesis"
        for (i, e) in try auditEvents().enumerated() {
            let expected = AuthorityAuditEvent.computeHash(seq: e.seq, at: e.at, actor: e.actor, revision: e.policyRevision,
                                                           subject: e.subject, decision: e.decision, detail: e.detail, prev: prev)
            guard e.seq == i + 1, e.prevHash == prev, e.hash == expected else { throw AuthorityError.corrupt("audit chain at \(e.seq)") }
            prev = e.hash
        }
    }

    // MARK: Journal (idempotency, M2.07)
    func journal(_ actionID: String) throws -> AuthorityJournalEntry? {
        lock.lock(); defer { lock.unlock() }
        return try rows("SELECT json FROM journal WHERE action_id=?", [actionID]).first.map { try decoder.decode(AuthorityJournalEntry.self, from: $0) }
    }
    func putJournal(_ entry: AuthorityJournalEntry) throws {
        lock.lock(); defer { lock.unlock() }
        try run("INSERT OR REPLACE INTO journal(action_id,json) VALUES(?,?)", [entry.actionID, try encoder.encode(entry)])
    }
    func journalEntries() throws -> [AuthorityJournalEntry] {
        lock.lock(); defer { lock.unlock() }
        return try rows("SELECT json FROM journal ORDER BY action_id").map { try decoder.decode(AuthorityJournalEntry.self, from: $0) }
    }
    /// A dispatch that never recorded an outcome may have taken effect. Never retry it blindly.
    private func markInterruptedDispatches() throws {
        for var e in try journalEntries() where e.state == .dispatched {
            e.state = .unknown
            e.updatedAt = Date()
            try putJournal(e)
            try appendAudit(actor: "authority", subject: "action:" + e.actionID, decision: "unknown", detail: "dispatch interrupted before receipt")
        }
    }

    // MARK: Backup (M2.08: local, integrity-checked; credentials never included)
    struct Snapshot: Codable {
        var schema: Int
        var policyRevision: Int
        var records: [String: [Data]]
        var exportedAt: Date
    }
    func exportSnapshot() throws -> (data: Data, digest: String) {
        lock.lock(); defer { lock.unlock() }
        var records: [String: [Data]] = [:]
        for kind in AuthorityRecordKind.allCases {
            records[kind.rawValue] = try rows("SELECT json FROM records WHERE kind=? ORDER BY id", [kind.rawValue])
        }
        let snap = Snapshot(schema: Self.schemaVersion, policyRevision: policyRevision, records: records, exportedAt: Date())
        let data = try encoder.encode(snap)
        return (data, AuthorityHash.hex(data))
    }
    func importSnapshot(_ data: Data, digest: String, actor: String) throws {
        guard AuthorityHash.hex(data) == digest else { throw AuthorityError.integrity }
        let snap = try decoder.decode(Snapshot.self, from: data)
        guard snap.schema <= Self.schemaVersion else { throw AuthorityError.corrupt("snapshot schema \(snap.schema)") }
        guard snap.policyRevision >= policyRevision else {
            throw AuthorityError.corrupt("rollback: snapshot revision \(snap.policyRevision) older than local \(policyRevision)")
        }
        try transaction {
            try run("DELETE FROM records")
            for (kind, list) in snap.records {
                guard AuthorityRecordKind(rawValue: kind) != nil else { throw AuthorityError.corrupt("kind " + kind) }
                for json in list {
                    guard let obj = try JSONSerialization.jsonObject(with: json) as? [String: Any], let id = obj["id"] as? String else {
                        throw AuthorityError.corrupt("record without id")
                    }
                    try run("INSERT INTO records(kind,id,json,updated) VALUES(?,?,?,?)", [kind, id, json, Date().timeIntervalSince1970])
                }
            }
            try run("UPDATE meta SET value=? WHERE key='policy_revision'", [String(snap.policyRevision + 1)])
            try appendAudit(actor: actor, subject: "snapshot", decision: "restore", detail: digest)
        }
    }
}
