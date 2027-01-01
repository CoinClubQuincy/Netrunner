import Foundation

/// At-rest rules for folders that hold the owner's content (conversations, agent transcripts,
/// run logs, reports): owner-only, out of device backups, and protected on iOS. New files in a
/// prepared folder inherit its class; writes use `writeOptions` as well, so the class holds even
/// for a folder prepared by an older build.
///
/// Levels:
/// - `complete`: unreadable and unwritable while locked; for state only the open app changes.
/// - `sealed` ("complete unless open"): a file can be created while the phone is locked (a reply
///   that finishes in the background is still saved) but cannot be read until the owner unlocks.
///   For content rewritten whole, such as conversations.
/// - `appendable` ("until first unlock"): for logs that runs append to in the background, where
///   an existing file must be reopened while locked.
enum NRDataProtection {
    enum Level { case complete, sealed, appendable }

    #if os(iOS)
    static func fileClass(_ level: Level) -> FileProtectionType {
        switch level {
        case .complete: return .complete
        case .sealed: return .completeUnlessOpen
        case .appendable: return .completeUntilFirstUserAuthentication
        }
    }
    static func writeOptions(_ level: Level) -> Data.WritingOptions {
        switch level {
        case .complete: return [.atomic, .completeFileProtection]
        case .sealed: return [.atomic, .completeFileProtectionUnlessOpen]
        case .appendable: return [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        }
    }
    static func rank(_ type: FileProtectionType?) -> Int {
        switch type {
        case .complete?: return 3
        case .completeUnlessOpen?: return 2
        case .completeUntilFirstUserAuthentication?: return 1
        default: return 0
        }
    }
    #else
    static func writeOptions(_ level: Level) -> Data.WritingOptions { [.atomic] }
    #endif

    /// Creates `dir` if needed and applies the rules to it. Existing files are brought up to the
    /// folder's class once per folder per launch.
    @discardableResult
    static func prepare(_ dir: URL, _ level: Level = .sealed) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        #if os(iOS)
        try? fm.setAttributes([.protectionKey: fileClass(level)], ofItemAtPath: dir.path)
        #endif
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = dir
        try target.setResourceValues(values)
        upgradeExisting(in: dir, level)
        return dir
    }

    /// Writes `data` to `url` inside a prepared folder.
    static func write(_ data: Data, to url: URL, _ level: Level = .sealed) throws {
        try prepare(url.deletingLastPathComponent(), level)
        try data.write(to: url, options: writeOptions(level))
    }

    private static let upgradedLock = NSLock()
    nonisolated(unsafe) private static var upgraded: Set<String> = []

    private static func upgradeExisting(in dir: URL, _ level: Level) {
        upgradedLock.lock()
        let first = upgraded.insert(dir.standardizedFileURL.path).inserted
        upgradedLock.unlock()
        guard first else { return }
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey]) else { return }
        for case let item as URL in walker {
            #if os(iOS)
            // Raise only: a file that already has a stronger class keeps it.
            let current = (try? fm.attributesOfItem(atPath: item.path)[.protectionKey]) as? FileProtectionType
            if rank(current) < rank(fileClass(level)) {
                try? fm.setAttributes([.protectionKey: fileClass(level)], ofItemAtPath: item.path)
            }
            #endif
            if (try? item.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: item.path)
            }
        }
    }
}
