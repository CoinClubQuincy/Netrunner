import CoreGraphics
import Foundation

// MARK: - Duo workstation interactions (pure rules, unit tested)
//
// The interaction rules behind Multi-Terminal, the Cyberdeck and Stella's review box, kept free
// of SwiftUI and UIKit so the core test package compiles this file on macOS
// (Tests/Sources/PhoneClawCore symlink) and tests every rule
// (Tests/Tests/PhoneClawCoreTests/NRDuoInteractionTests.swift). The views only call these.

// MARK: 1. Per-terminal voice routing

/// Which terminal a spoken instruction is for: the pane source id (the session) and the names
/// the owner sees on that terminal.
struct NRVoiceAddress: Equatable, Sendable {
    var sourceID: String
    var title: String
    var subtitle: String
}

enum NRTerminalVoice {
    /// userInfo keys of `.nrReviewDraft`.
    static let textKey = "text"
    static let targetKey = "target"

    /// Each terminal's microphone channel (an NRSpeech field id) is derived from its session, so
    /// the same terminal has the same channel in the compact, medium and expanded layouts. A
    /// fold or unfold during capture rebuilds the terminal's view; with a per-view random id the
    /// running capture could no longer be stopped or routed (and every other microphone stayed
    /// disabled). Deterministic: two FNV-1a hashes of the id.
    static func fieldID(for sourceID: String) -> UUID {
        func fnv(_ seed: UInt64) -> UInt64 {
            var h = seed
            for b in sourceID.utf8 { h ^= UInt64(b); h = h &* 0x0000_0100_0000_01B3 }
            return h
        }
        let a = fnv(0xCBF2_9CE4_8422_2325), b = fnv(0x84222325_CBF29CE4)
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 { bytes[i] = UInt8(truncatingIfNeeded: a >> (8 * UInt64(i))) }
        for i in 0..<8 { bytes[8 + i] = UInt8(truncatingIfNeeded: b >> (8 * UInt64(i))) }
        bytes[6] = (bytes[6] & 0x0F) | 0x80   // version 8 (custom)
        bytes[8] = (bytes[8] & 0x3F) | 0x80   // RFC 4122 variant
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// The short session tag in the review line: two terminals can carry the same title (two
    /// chats named alike), the tag keeps the address exact.
    static func tag(_ sourceID: String) -> String {
        // "session-<uuid>", "agent-<uuid>", "run-<uuid>" -> the uuid; a plan id is the uuid itself.
        var core = Substring(sourceID)
        if let dash = sourceID.firstIndex(of: "-"), sourceID[..<dash].allSatisfy(\.isLetter),
           sourceID[..<dash].count > 0, UUID(uuidString: String(sourceID[sourceID.index(after: dash)...])) != nil {
            core = sourceID[sourceID.index(after: dash)...]
        }
        return String(core.prefix(8)).lowercased()
    }

    /// The line placed in Stella's review box for words spoken into one terminal's microphone.
    /// nil when nothing was said.
    static func reviewLine(_ spoken: String, to address: NRVoiceAddress) -> String? {
        let words = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return nil }
        return "For \(address.title) (\(address.subtitle)) [\(tag(address.sourceID))]: \(words)"
    }

    /// Adds a routed line to what is already in the review box: nothing the owner drafted is
    /// replaced, and the same delivery twice is kept once.
    static func merge(_ line: String, into draft: String, limit: Int = 8_000) -> String {
        let existing = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if existing.isEmpty { return String(line.prefix(limit)) }
        if existing.hasSuffix(line) { return draft }
        return String((existing + "\n" + line).prefix(limit))
    }

    enum Decision: Equatable, Sendable {
        /// Into the review box; never sent until the owner sends it.
        case review
        /// Stella is replying or listening: the owner is told to speak again (nothing changes).
        case busy
        /// Locked or empty: dropped.
        case ignore
    }

    static func decide(text: String?, unlocked: Bool, stellaBusy: Bool) -> Decision {
        guard unlocked, let text, text.contains(where: { !$0.isWhitespace }) else { return .ignore }
        return stellaBusy ? .busy : .review
    }
}

// MARK: 2. Per-session work and Stop isolation

/// The work each session has in flight, keyed by session. Stop on one terminal cancels exactly
/// that session's work; every other session keeps streaming. Used by NetRunnerAgentSessionStore
/// for both the dispatch task and the stream of a request.
@MainActor
final class NRSessionWork<ID: Hashable & Sendable> {
    private var cancels: [ID: [Int: () -> Void]] = [:]
    private var nextToken = 0

    init() {}

    /// Sessions with work in flight.
    var activeIDs: Set<ID> { Set(cancels.keys) }

    func isActive(_ id: ID) -> Bool { cancels[id] != nil }

    /// Tracks a task for `id`. Call `end` with the returned token when the task is over.
    @discardableResult
    func track<T: Sendable, E: Error>(_ id: ID, _ task: Task<T, E>) -> Int {
        add(id) { task.cancel() }
    }

    /// Starts `body` as `id`'s work; it is tracked until it returns.
    @discardableResult
    func start(_ id: ID, _ body: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let token = reserve()
        let task = Task { @MainActor [weak self] in
            await body()
            self?.end(id, token: token)
        }
        insert(id, token: token) { task.cancel() }
        return task
    }

    func end(_ id: ID, token: Int) {
        cancels[id]?[token] = nil
        if cancels[id]?.isEmpty == true { cancels[id] = nil }
    }

    /// Cancels `id`'s work only. Returns how many tasks were cancelled.
    @discardableResult
    func stop(_ id: ID) -> Int {
        let handlers = cancels[id]?.values.map { $0 } ?? []
        handlers.forEach { $0() }
        return handlers.count
    }

    private func reserve() -> Int { nextToken += 1; return nextToken }

    private func add(_ id: ID, cancel: @escaping () -> Void) -> Int {
        let token = reserve()
        insert(id, token: token, cancel: cancel)
        return token
    }

    private func insert(_ id: ID, token: Int, cancel: @escaping () -> Void) {
        cancels[id, default: [:]][token] = cancel
    }
}

/// What a terminal's Stop button stops: only that terminal's own work.
enum NRTerminalStop {
    enum Work: Equatable, Sendable {
        case agent(UUID)
        /// A Stella conversation shown in a terminal.
        case conversation(UUID)
        /// An observation run shown in a terminal.
        case observation(UUID)
        case none
    }

    enum Action: Equatable, Sendable {
        case stopAgent(UUID)
        case cancelStellaReply
        case stopObservation(UUID)
        case nothing
    }

    /// `currentConversation`: the conversation Stella is generating in (only that one can have a
    /// reply in flight). `activeObservation`: the observation run in progress, if any.
    static func action(for work: Work, currentConversation: UUID?, activeObservation: UUID?) -> Action {
        switch work {
        case .agent(let id):
            return .stopAgent(id)
        case .conversation(let id):
            return id == currentConversation ? .cancelStellaReply : .nothing
        case .observation(let id):
            // Only the run this terminal shows; never whichever other run happens to be active.
            return id == activeObservation ? .stopObservation(id) : .nothing
        case .none:
            return .nothing
        }
    }
}

// MARK: 3. Persisted layout geometry and workspace selections

/// Workspace selections kept across mode changes, fold/unfold and launches.
struct NRDuoSelections: Codable, Equatable, Sendable {
    /// The fullscreen (focused) pane per workspace ("multi", "map").
    var focus: [String: String] = [:]
    var directoryProjectID: UUID?
    var boardPlanID: UUID?
    var workspace = "multi"
}

/// Saves and restores the owner's arrangement (terminal heights and pins, the Stella and Board
/// dividers, the selections). The defaults are injectable so a "relaunch" can be tested.
struct NRDuoLayoutStore {
    static let arrangementKey = "nr.duo.terminalArrangement.v1"
    static let stellaFractionKey = "nr.duo.stellaFraction"
    static let boardFractionKey = "nr.duo.cyberdeckBoardFraction"
    static let overrideKey = "nr.duo.layoutOverride"
    static let selectionsKey = "nr.duo.selections.v1"
    static let defaultBoardFraction: CGFloat = 0.5

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func arrangement() -> NRTerminalArrangement {
        guard let data = defaults.data(forKey: Self.arrangementKey),
              let saved = try? JSONDecoder().decode(NRTerminalArrangement.self, from: data) else {
            return NRTerminalArrangement(count: 3)
        }
        return saved
    }

    func stellaFraction() -> CGFloat {
        let s = defaults.double(forKey: Self.stellaFractionKey)
        return s > 0 && s < 1 ? CGFloat(s) : NRAdaptiveLayout.defaultStellaFraction
    }

    func boardFraction() -> CGFloat {
        let b = defaults.double(forKey: Self.boardFractionKey)
        return b > 0 && b < 1 ? CGFloat(b) : Self.defaultBoardFraction
    }

    func selections() -> NRDuoSelections {
        guard let data = defaults.data(forKey: Self.selectionsKey),
              let saved = try? JSONDecoder().decode(NRDuoSelections.self, from: data) else { return NRDuoSelections() }
        return saved
    }

    func save(arrangement: NRTerminalArrangement, stellaFraction: CGFloat, boardFraction: CGFloat) {
        if let data = try? JSONEncoder().encode(arrangement) { defaults.set(data, forKey: Self.arrangementKey) }
        defaults.set(Double(stellaFraction), forKey: Self.stellaFractionKey)
        defaults.set(Double(boardFraction), forKey: Self.boardFractionKey)
    }

    func save(selections: NRDuoSelections) {
        if let data = try? JSONEncoder().encode(selections) { defaults.set(data, forKey: Self.selectionsKey) }
    }
}

// MARK: 4. Fullscreen and restore

enum NRTerminalFocus {
    /// The terminals Multi-Terminal shows: the focused one alone (fullscreen), otherwise the
    /// arranged slots that fit. Focusing never changes the arrangement, so restoring shows the
    /// same terminals, in the same order, at the same heights.
    static func shown(slots: [String], focused: String?, visible: Int) -> [String] {
        if let focused { return [focused] }
        return Array(slots.prefix(max(0, visible)))
    }

    /// The toggle on a terminal's fullscreen control.
    static func toggled(_ focused: String?, _ id: String) -> String? { focused == id ? nil : id }
}

// MARK: 5. Cyberdeck: Board and Map in sync

/// The Cyberdeck selection: the plan selected on the Board, in the project directory and open
/// on the Map is one plan. Board card taps, Map node taps and directory choices all go
/// through here.
struct NRCyberdeckFocus: Equatable, Sendable {
    /// The Board is the Cyberdeck view on screen (otherwise the Map).
    var showsBoard: Bool
    var boardPlanID: UUID?
    var directoryProjectID: UUID?
    /// The plan open (focused) on the Map, as the map pane's id (the plan's UUID string).
    var mapFocus: String?
    /// One-shot: the card to select when the map opens.
    var mapNodeID: UUID?

    /// The Board and the selected plan's map side by side (expanded and wide enough).
    static func mapBesideBoard(mode: NRLayoutMode, showsBoard: Bool, width: CGFloat) -> Bool {
        mode == .expanded && showsBoard && width >= NRAdaptiveLayout.cyberdeckSplitMinWidth
    }

    /// A plan opened from the Map, a greeting or Stella: selected everywhere, focused on the Map.
    mutating func openPlan(_ id: UUID) {
        mapFocus = id.uuidString
        boardPlanID = id
        directoryProjectID = id
    }

    /// A Board card tapped: its plan is selected everywhere and the card opens on the Map. When
    /// the map sits beside the Board it shows there; otherwise (compact, medium, narrow) the Map
    /// replaces the Board.
    mutating func openCard(planID: UUID, nodeID: UUID, mapBesideBoard: Bool) {
        openPlan(planID)
        mapNodeID = nodeID
        if !mapBesideBoard { showsBoard = false }
    }

    /// A project chosen in the directory: the Board selects it and, when the Map has a plan open,
    /// the Map moves to it, so the two never show different plans.
    mutating func selectProject(_ id: UUID?) {
        directoryProjectID = id
        guard let id else { return }
        boardPlanID = id
        if let focus = mapFocus, UUID(uuidString: focus) != nil, focus != id.uuidString {
            mapFocus = id.uuidString
            mapNodeID = nil
        }
    }
}

// MARK: 6. Quickhacks: library, selected workflow, activation

/// Where the owner is in the Quickhacks workspace (expanded: library beside the selected
/// Quickhack's workflow and revision history, or beside a tool).
struct NRQuickhackSelection<Quickhack: Identifiable & Equatable, Tool: Hashable>: Equatable {
    var selected: Quickhack?
    var path: [Tool] = []

    mutating func select(_ q: Quickhack) { path = []; selected = q }
    mutating func open(_ tool: Tool) { selected = nil; path = [tool] }
    mutating func close() { selected = nil; path = [] }
}

/// What activating a Quickhack does (N07): its tools close, Stella is shown and the Quickhack
/// is loaded into her conversation, waiting for the owner's confirmation. Nothing runs.
enum NRQuickhackActivation {
    enum Effect: Equatable, Sendable {
        case closeTools
        case showStella
        case loadIntoStella(name: String)
    }

    static func effects(name: String) -> [Effect] {
        [.closeTools, .showStella, .loadIntoStella(name: name)]
    }
}

// MARK: 7. A momentary inactive scene (fold/unfold) never stops work

/// Stops Stella's reply and microphone only when the scene stays inactive for the whole grace
/// period. A fold, unfold or Control Center glance makes the scene inactive for a moment; that
/// must not cut a reply off. Background is handled at once by the caller.
@MainActor
final class NRInactiveGrace {
    enum Phase: Sendable { case active, inactive, background }

    let grace: Duration
    private var pending: Task<Void, Never>?
    private var generation = 0
    /// Stops carried out (diagnostics and tests).
    private(set) var stops = 0

    init(grace: Duration = .seconds(1)) { self.grace = grace }

    var isPending: Bool { pending != nil }

    /// Drops a pending stop (the scene changed phase again).
    func cancel() {
        pending?.cancel()
        pending = nil
        generation += 1
    }

    /// Any phase change settles a pending stop; `inactive` starts a new grace period, after
    /// which `stop` runs once unless the phase changed in between.
    func phase(_ phase: Phase, stop: @escaping @MainActor () -> Void) {
        cancel()
        guard phase == .inactive else { return }
        let mine = generation
        let grace = self.grace
        pending = Task { @MainActor [weak self] in
            try? await Task.sleep(for: grace)
            guard let self, !Task.isCancelled, self.generation == mine else { return }
            self.pending = nil
            self.stops += 1
            stop()
        }
    }
}
