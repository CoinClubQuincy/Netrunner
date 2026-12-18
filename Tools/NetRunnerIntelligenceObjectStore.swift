import Foundation

// Live persistence + authority model for the multiple-Intelligence-Object catalog (requirement #3,
// feeding the voice-native control in #4). The catalog itself and its isolation/cross-object rules
// live in NetRunnerIntelligenceObjects.swift; this file persists it and classifies the authority an
// operation on it requires, so the Stella tool layer can gate consequential acts behind biometrics.
//
// Fail-closed: a corrupt or wrong-schema catalog file is NEVER silently reset (that would be a silent
// loss of the owner's object set). It throws, and recovery is an explicit owner action. Only a genuine
// ABSENCE of the file seeds the default catalog.

// Stable identities for the two established objects, so they persist across launches and devices.
enum NRIntelligenceObjectIdentity {
    // Deterministic, hardcoded UUIDs (not random) — the primary and secondary objects are the same
    // object every launch. Provisional objects get fresh random ids when created.
    static let bureauify = UUID(uuidString: "B0000000-0000-4000-A000-000000000001")!
    static let ghost     = UUID(uuidString: "60057000-0000-4000-A000-000000000002")!
}

// Authority an operation on the catalog or its objects requires. Ordered least→most. The tool layer
// maps `.consequential` to a genuine biometric gesture (StellaAppLock.confirmWithBiometrics), per the
// inc68 posture: moving data across compartments is consequential and must be owner-authorized.
enum NRIntelligenceAuthority: String, Codable, Equatable, Sendable, Comparable {
    case observe       // read-only: list objects, search within the active object
    case record        // low-risk state: switch the active object
    case mutate         // create a provisional object
    case consequential  // cross-object retrieval (compartment-crossing data movement)

    private var rank: Int {
        switch self { case .observe: return 0; case .record: return 1; case .mutate: return 2; case .consequential: return 3 }
    }
    static func < (l: Self, r: Self) -> Bool { l.rank < r.rank }
}

// A classified operation request against the catalog. Pure data; carries no permission to act.
enum NRIntelligenceObjectOp: Equatable {
    case list
    case query(String)                       // search within the active object
    case select(UUID)                        // switch active object
    case createProvisional(NRIntelligenceObjectRef)
    case importRecords(NRCrossObjectGrant)   // authorized cross-object retrieval

    var authority: NRIntelligenceAuthority {
        switch self {
        case .list, .query:        return .observe
        case .select:              return .record
        case .createProvisional:   return .mutate
        case .importRecords:       return .consequential
        }
    }
}

enum NRIntelligenceObjectStoreError: Error, Equatable { case corrupt, tooLarge }

// Single-writer actor store for the catalog, mirroring StellaKnowledgeStore's protection posture.
actor NRIntelligenceObjectCatalogStore {
    static let shared = NRIntelligenceObjectCatalogStore()

    private let injectedURL: URL?
    private let maxStore = 1 * 1024 * 1024

    init() { self.injectedURL = nil }
    init(fileURL: URL) { self.injectedURL = fileURL }  // for tests / explicit locations

    private func path() throws -> URL {
        if let u = injectedURL { return u }
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
            .appendingPathComponent("NetRunnerIntelligence", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableRoot = root
        try? mutableRoot.setResourceValues(values)
        return root.appendingPathComponent("objects.json")
    }

    // The established objects. Bureauify is the primary and starts active; Ghost is the secondary.
    static func defaultCatalog() -> NRIntelligenceObjectCatalog {
        let bureauify = NRIntelligenceObjectRef(id: NRIntelligenceObjectIdentity.bureauify, name: "Bureauify",
                                                role: .primary, storeName: "bureauify", credentialNamespace: "io.bureauify")
        let ghost = NRIntelligenceObjectRef(id: NRIntelligenceObjectIdentity.ghost, name: "Ghost",
                                            role: .secondary, storeName: "ghost", credentialNamespace: "io.ghost")
        return NRIntelligenceObjectCatalog(objects: [bureauify, ghost], activeID: NRIntelligenceObjectIdentity.bureauify)
    }

    func load() throws -> NRIntelligenceObjectCatalog {
        let url = try path()
        guard FileManager.default.fileExists(atPath: url.path) else {
            let seeded = Self.defaultCatalog()
            try write(seeded)
            return seeded
        }
        let data = try Data(contentsOf: url)
        guard data.count <= maxStore else { throw NRIntelligenceObjectStoreError.tooLarge }
        guard let catalog = try? JSONDecoder().decode(NRIntelligenceObjectCatalog.self, from: data) else {
            throw NRIntelligenceObjectStoreError.corrupt   // never silently reset
        }
        try catalog.validate()
        return catalog
    }

    func save(_ catalog: NRIntelligenceObjectCatalog) throws {
        try catalog.validate()
        try write(catalog)
    }

    // Load, transform (the transform must itself re-validate via the catalog's own methods), persist.
    @discardableResult
    func mutate(_ transform: (NRIntelligenceObjectCatalog) throws -> NRIntelligenceObjectCatalog) throws -> NRIntelligenceObjectCatalog {
        let current = try load()
        let next = try transform(current)
        try save(next)
        return next
    }

    private func write(_ catalog: NRIntelligenceObjectCatalog) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(catalog)
        guard data.count <= maxStore else { throw NRIntelligenceObjectStoreError.tooLarge }
        let url = try path()
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }
}
