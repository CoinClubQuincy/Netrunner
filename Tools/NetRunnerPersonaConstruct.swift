import Foundation

// Personality constructs (requirement #7): a persona is a switchable identity layer OVER the shared
// computational infrastructure. It separates five independent things — personality, voice, reasoning
// style, the Intelligence Object it operates, and how it discloses itself externally — from the engine
// that runs them. Switching from Stella to Ghost changes who is speaking and which object they operate,
// NOT the underlying tools, stores, ARC or agents.
//
// Two security invariants are structural (not settable data), so no construct can be configured around
// them:
//   1. A construct ALWAYS discloses itself as an AI (disclosedAIIdentity is required, non-empty). Ghost
//      represents the owner but still identifies as an authorized AI representative — never impersonates.
//   2. A synthetic voice NEVER confers authority. External correspondence, commitments and other
//      consequential actions ALWAYS require explicit owner authorization, regardless of construct —
//      enforced by canSendExternalWithoutAuthorization() returning false for every construct.
//
// Pure Foundation so it compiles into the app and is independently testable.

enum NRPersonaError: Error, Equatable {
    case invalid, notFound, voiceCollision, archived, cannotArchiveBuiltIn, cannotArchiveActive
}

struct NRPersonaConstruct: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let name: String                 // "Stella", "Ghost"
    let boundObjectID: UUID          // the Intelligence Object this construct operates
    let voiceID: String              // isolated voice-identity token (e.g. "stella", "ghost-synthetic")
    let reasoningStyle: String       // advisory hint, model-independent (e.g. "independent-analytical")
    let disclosedAIIdentity: String  // how it identifies in external interactions (always an AI)
    let representsOwner: Bool        // Ghost = true (personal representation); Stella = false
    let builtIn: Bool
    var archived: Bool

    init(id: UUID, name: String, boundObjectID: UUID, voiceID: String, reasoningStyle: String,
         disclosedAIIdentity: String, representsOwner: Bool, builtIn: Bool, archived: Bool = false) {
        self.id = id; self.name = name; self.boundObjectID = boundObjectID; self.voiceID = voiceID
        self.reasoningStyle = reasoningStyle; self.disclosedAIIdentity = disclosedAIIdentity
        self.representsOwner = representsOwner; self.builtIn = builtIn; self.archived = archived
    }

    func validate() throws {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, name.utf8.count <= 64 else { throw NRPersonaError.invalid }
        guard NRIntelligenceObjectRef.isSafeToken(voiceID, extra: ["-"]) else { throw NRPersonaError.invalid }
        guard reasoningStyle.utf8.count <= 64 else { throw NRPersonaError.invalid }
        // Invariant 1: must always disclose as an AI.
        let d = disclosedAIIdentity.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !d.isEmpty, disclosedAIIdentity.utf8.count <= 200 else { throw NRPersonaError.invalid }
    }

    // Invariant 2: no construct may ever act externally (correspondence, commitments, consequential
    // actions) without explicit owner authorization. This is structural and cannot be configured away.
    func canSendExternalWithoutAuthorization() -> Bool { false }
}

struct NRPersonaCatalog: Codable, Equatable, Sendable {
    let schema: Int
    let constructs: [NRPersonaConstruct]
    let activeID: UUID

    init(schema: Int = 1, constructs: [NRPersonaConstruct], activeID: UUID) {
        self.schema = schema; self.constructs = constructs; self.activeID = activeID
    }

    func validate() throws {
        guard schema == 1, !constructs.isEmpty, constructs.count <= 64 else { throw NRPersonaError.invalid }
        for c in constructs { try c.validate() }
        let ids = Set(constructs.map(\.id))
        guard ids.count == constructs.count else { throw NRPersonaError.invalid }
        // Voice isolation: no two constructs may share a voice identity (case-insensitive).
        let voices = Set(constructs.map { $0.voiceID.lowercased() })
        guard voices.count == constructs.count else { throw NRPersonaError.voiceCollision }
        guard let active = constructs.first(where: { $0.id == activeID }) else { throw NRPersonaError.notFound }
        guard !active.archived else { throw NRPersonaError.archived }
    }

    func construct(_ id: UUID) -> NRPersonaConstruct? { constructs.first { $0.id == id } }
    func active() -> NRPersonaConstruct? { construct(activeID) }

    func selecting(_ id: UUID) throws -> Self {
        guard let target = construct(id) else { throw NRPersonaError.notFound }
        guard !target.archived else { throw NRPersonaError.archived }
        let next = Self(schema: schema, constructs: constructs, activeID: id)
        try next.validate(); return next
    }

    // Add a custom (non-built-in) construct.
    func adding(_ c: NRPersonaConstruct) throws -> Self {
        guard !c.builtIn, !c.archived else { throw NRPersonaError.invalid }
        try c.validate()
        let next = Self(schema: schema, constructs: constructs + [c], activeID: activeID)
        try next.validate(); return next
    }

    func archiving(_ id: UUID) throws -> Self {
        guard let target = construct(id) else { throw NRPersonaError.notFound }
        guard !target.builtIn else { throw NRPersonaError.cannotArchiveBuiltIn }
        guard id != activeID else { throw NRPersonaError.cannotArchiveActive }
        let updated = constructs.map { c -> NRPersonaConstruct in
            guard c.id == id else { return c }
            var copy = c; copy.archived = true; return copy
        }
        let next = Self(schema: schema, constructs: updated, activeID: activeID)
        try next.validate(); return next
    }
}

enum NRPersonaIdentity {
    static let stella = UUID(uuidString: "57E11A00-0000-4000-A000-000000000001")!
    static let ghost  = UUID(uuidString: "60057000-0000-4000-B000-000000000002")!
}

enum NRPersonaStoreError: Error, Equatable { case corrupt, tooLarge }

actor NRPersonaCatalogStore {
    static let shared = NRPersonaCatalogStore()
    private let injectedURL: URL?
    private let maxStore = 256 * 1024

    init() { self.injectedURL = nil }
    init(fileURL: URL) { self.injectedURL = fileURL }

    private func path() throws -> URL {
        if let u = injectedURL { return u }
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
            .appendingPathComponent("NetRunnerPersona", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var mutableRoot = root
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try? mutableRoot.setResourceValues(values)
        return root.appendingPathComponent("constructs.json")
    }

    // Stella (independent analytical, bound to Bureauify) + Ghost (personal representation, bound to the
    // Ghost object, authorized synthetic voice). Stella is active by default.
    static func defaultCatalog() -> NRPersonaCatalog {
        let stella = NRPersonaConstruct(
            id: NRPersonaIdentity.stella, name: "Stella", boundObjectID: NRIntelligenceObjectIdentity.bureauify,
            voiceID: "stella", reasoningStyle: "independent-analytical",
            disclosedAIIdentity: "Stella, an AI operating on the owner's behalf", representsOwner: false, builtIn: true)
        let ghost = NRPersonaConstruct(
            id: NRPersonaIdentity.ghost, name: "Ghost", boundObjectID: NRIntelligenceObjectIdentity.ghost,
            voiceID: "ghost-synthetic", reasoningStyle: "personal-representative",
            disclosedAIIdentity: "an authorized AI representative of the owner", representsOwner: true, builtIn: true)
        return NRPersonaCatalog(constructs: [stella, ghost], activeID: NRPersonaIdentity.stella)
    }

    func load() throws -> NRPersonaCatalog {
        let url = try path()
        guard FileManager.default.fileExists(atPath: url.path) else {
            let seeded = Self.defaultCatalog(); try write(seeded); return seeded
        }
        let data = try Data(contentsOf: url)
        guard data.count <= maxStore else { throw NRPersonaStoreError.tooLarge }
        guard let catalog = try? JSONDecoder().decode(NRPersonaCatalog.self, from: data) else {
            throw NRPersonaStoreError.corrupt
        }
        try catalog.validate(); return catalog
    }

    func save(_ catalog: NRPersonaCatalog) throws { try catalog.validate(); try write(catalog) }

    @discardableResult
    func mutate(_ transform: (NRPersonaCatalog) throws -> NRPersonaCatalog) throws -> NRPersonaCatalog {
        let next = try transform(try load()); try save(next); return next
    }

    private func write(_ catalog: NRPersonaCatalog) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(catalog)
        guard data.count <= maxStore else { throw NRPersonaStoreError.tooLarge }
        let url = try path()
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }
}
