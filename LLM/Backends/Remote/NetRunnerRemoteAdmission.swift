import Foundation

/// Synchronous admission fence for requests that subsequently hop to MainActor.
/// A cancelled or superseded request can never resurrect itself after that hop.
final class NetRunnerRemoteAdmission: @unchecked Sendable {
    private let lock = NSLock()
    private var lifecycle = UUID()
    private var loaded = false
    private var generation: UUID?

    @discardableResult
    func invalidateModel() -> UUID {
        lock.lock(); defer { lock.unlock() }
        lifecycle = UUID()
        loaded = false
        generation = nil
        return lifecycle
    }

    func ownsLifecycle(_ id: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return lifecycle == id
    }

    func publishLoaded(_ id: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard lifecycle == id else { return false }
        loaded = true
        return true
    }

    func beginGeneration() -> UUID? {
        lock.lock(); defer { lock.unlock() }
        guard loaded else { return nil }
        let id = UUID()
        generation = id
        return id
    }

    func accepts(_ id: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return loaded && generation == id
    }

    @discardableResult
    func cancelGeneration() -> UUID? {
        lock.lock(); defer { lock.unlock() }
        let old = generation
        generation = nil
        return old
    }

    func finish(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        if generation == id { generation = nil }
    }
}

/// Once revoked, a request stays revoked even if a user immediately re-enables networking.
final class NetRunnerRemoteRevocation: @unchecked Sendable {
    private let lock = NSLock()
    private var revoked = false

    var isRevoked: Bool {
        lock.lock(); defer { lock.unlock() }
        return revoked
    }

    func revoke() {
        lock.lock(); defer { lock.unlock() }
        revoked = true
    }
}
