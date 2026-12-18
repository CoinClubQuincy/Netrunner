import Foundation

// Multiple Intelligence Objects (product requirement #3): independent objects, each with an
// ISOLATED knowledge snapshot (an NRIntelligenceSnapshot keyed by objectID — isolation already
// enforced at the store layer by NRLocalIntelligenceSource's `wrongObject` guard), an isolated
// on-disk store-name component and an isolated credential namespace.
//
// This file adds the layer ABOVE a single object: a catalog of objects (one `primary` — Bureauify;
// `secondary` — Ghost; and `provisional`, objective-specific objects created/archived on demand),
// active-object selection, and set-wide isolation invariants.
//
// Cross-object retrieval is NEVER silent. It requires an explicit, exact-match grant naming the
// record ids and the authorizer, and every imported record is re-minted as `knowledge` (data, never
// an objective/policy that could act), with graph edges stripped and provenance stamped. Fail-closed:
// any mismatch refuses the whole operation and returns nothing.
//
// Pure Foundation so it compiles into the app and is independently testable.

enum NRIntelligenceRole: String, Codable, CaseIterable, Sendable {
    case primary       // exactly one, never archived (Bureauify — institutional)
    case secondary     // persistent personal object (Ghost)
    case provisional   // objective-specific; created and archived on demand
}

enum NRIntelligenceObjectError: Error, Equatable {
    case invalid, notFound, isolationViolation, archived
    case cannotArchivePrimary, cannotArchiveActive, grantMismatch
}

// A reference to one Intelligence Object. The snapshot itself lives behind an object-scoped source;
// this is the catalog entry that binds an identity to its isolated store and credential namespace.
struct NRIntelligenceObjectRef: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let role: NRIntelligenceRole
    let storeName: String            // isolated filename component, e.g. "bureauify"
    let credentialNamespace: String  // isolated key/Vault namespace, e.g. "io.bureauify"
    var archived: Bool

    init(id: UUID, name: String, role: NRIntelligenceRole,
                storeName: String, credentialNamespace: String, archived: Bool = false) {
        self.id = id; self.name = name; self.role = role
        self.storeName = storeName; self.credentialNamespace = credentialNamespace
        self.archived = archived
    }

    // A conservative, traversal-safe token: lowercase alphanumerics plus the given separators,
    // bounded length, no leading separator. Used for both store names (files) and namespaces (keys).
    static func isSafeToken(_ s: String, extra: Set<Character>) -> Bool {
        guard (1...63).contains(s.count) else { return false }
        guard let first = s.first, first.isASCII, first.isLetter || first.isNumber else { return false }
        for c in s {
            guard c.isASCII else { return false }
            if c.isLetter { guard c.isLowercase else { return false }; continue }
            if c.isNumber { continue }
            if extra.contains(c) { continue }
            return false
        }
        return true
    }

    func validate() throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, name.utf8.count <= 128 else { throw NRIntelligenceObjectError.invalid }
        guard Self.isSafeToken(storeName, extra: ["-"]) else { throw NRIntelligenceObjectError.invalid }
        guard Self.isSafeToken(credentialNamespace, extra: [".", "-"]) else { throw NRIntelligenceObjectError.invalid }
        if role == .primary && archived { throw NRIntelligenceObjectError.cannotArchivePrimary }
    }
}

// The catalog of all known Intelligence Objects plus which one is active. Exactly one object is
// active at a time; the application reads and writes only the active object's isolated snapshot.
struct NRIntelligenceObjectCatalog: Codable, Equatable, Sendable {
    let schema: Int
    let objects: [NRIntelligenceObjectRef]
    let activeID: UUID

    init(schema: Int = 1, objects: [NRIntelligenceObjectRef], activeID: UUID) {
        self.schema = schema; self.objects = objects; self.activeID = activeID
    }

    func validate() throws {
        guard schema == 1, !objects.isEmpty, objects.count <= 256 else { throw NRIntelligenceObjectError.invalid }
        for o in objects { try o.validate() }
        // Identity and ISOLATION uniqueness: no two objects may share an id, a store name or a
        // credential namespace (case-insensitive) — that would break compartmentalization.
        let ids = Set(objects.map(\.id))
        guard ids.count == objects.count else { throw NRIntelligenceObjectError.invalid }
        let stores = Set(objects.map { $0.storeName.lowercased() })
        let namespaces = Set(objects.map { $0.credentialNamespace.lowercased() })
        guard stores.count == objects.count, namespaces.count == objects.count else {
            throw NRIntelligenceObjectError.isolationViolation
        }
        // Exactly one, non-archived, primary.
        let primaries = objects.filter { $0.role == .primary }
        guard primaries.count == 1, primaries[0].archived == false else { throw NRIntelligenceObjectError.invalid }
        // The active object must exist and must not be archived.
        guard let active = objects.first(where: { $0.id == activeID }) else { throw NRIntelligenceObjectError.notFound }
        guard !active.archived else { throw NRIntelligenceObjectError.archived }
    }

    func object(_ id: UUID) -> NRIntelligenceObjectRef? { objects.first { $0.id == id } }
    func active() -> NRIntelligenceObjectRef? { object(activeID) }
    var primary: NRIntelligenceObjectRef? { objects.first { $0.role == .primary } }

    // Switch the active object. The target must exist and not be archived.
    func selecting(_ id: UUID) throws -> Self {
        guard let target = object(id) else { throw NRIntelligenceObjectError.notFound }
        guard !target.archived else { throw NRIntelligenceObjectError.archived }
        let next = Self(schema: schema, objects: objects, activeID: id)
        try next.validate()
        return next
    }

    // Add a provisional object. Only `provisional` objects may be added (the primary and secondary
    // are established, not spawned). Isolation uniqueness is enforced by validate().
    func adding(_ ref: NRIntelligenceObjectRef) throws -> Self {
        guard ref.role == .provisional, !ref.archived else { throw NRIntelligenceObjectError.invalid }
        try ref.validate()
        let next = Self(schema: schema, objects: objects + [ref], activeID: activeID)
        try next.validate()
        return next
    }

    // Archive an object. The primary can never be archived, and the active object must be switched
    // away from first (archiving the active object would leave the catalog without a valid context).
    func archiving(_ id: UUID) throws -> Self {
        guard let target = object(id) else { throw NRIntelligenceObjectError.notFound }
        guard target.role != .primary else { throw NRIntelligenceObjectError.cannotArchivePrimary }
        guard id != activeID else { throw NRIntelligenceObjectError.cannotArchiveActive }
        let updated = objects.map { o -> NRIntelligenceObjectRef in
            guard o.id == id else { return o }
            return NRIntelligenceObjectRef(id: o.id, name: o.name, role: o.role,
                                           storeName: o.storeName,
                                           credentialNamespace: o.credentialNamespace, archived: true)
        }
        let next = Self(schema: schema, objects: updated, activeID: activeID)
        try next.validate()
        return next
    }
}

// An explicit, owner-authorized grant to retrieve specific records from one object into another.
// There is no implicit or ambient cross-object access: without a matching grant, nothing crosses.
struct NRCrossObjectGrant: Codable, Equatable, Sendable {
    let sourceObjectID: UUID
    let targetObjectID: UUID
    let recordIDs: [UUID]   // the exact set authorized to cross
    let approvedBy: String  // provenance of the authorization (owner or named authority)

    init(sourceObjectID: UUID, targetObjectID: UUID, recordIDs: [UUID], approvedBy: String) {
        self.sourceObjectID = sourceObjectID; self.targetObjectID = targetObjectID
        self.recordIDs = recordIDs; self.approvedBy = approvedBy
    }
}

enum NRIntelligenceObjects {
    // Produce the records to merge into the TARGET snapshot for an authorized cross-object copy.
    // Fail-closed — the whole operation is refused (throws, returns nothing) unless:
    //   • the grant names a non-empty, duplicate-free, bounded set of record ids,
    //   • source and target are different objects and match the grant exactly,
    //   • the two snapshots belong to those objects,
    //   • every requested record exists in the source.
    // Each imported record is re-minted as `knowledge` (data, never an actionable objective/policy),
    // with a fresh id, graph edges stripped (no structural leak), and provenance stamped so the
    // origin and the authorizer are always recoverable. The caller still applies these via
    // snapshot.applying(_:expectedRevision:) and the host still authorizes that exact write.
    static func authorizedImportRecords(
        from source: NRIntelligenceSnapshot,
        into target: NRIntelligenceSnapshot,
        grant: NRCrossObjectGrant
    ) throws -> [NRIntelligenceRecord] {
        try source.validate()
        try target.validate()
        guard grant.sourceObjectID != grant.targetObjectID else { throw NRIntelligenceObjectError.grantMismatch }
        guard source.objectID == grant.sourceObjectID, target.objectID == grant.targetObjectID else {
            throw NRIntelligenceObjectError.grantMismatch
        }
        let approver = grant.approvedBy.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !approver.isEmpty, grant.approvedBy.utf8.count <= 512 else { throw NRIntelligenceObjectError.grantMismatch }
        guard !grant.recordIDs.isEmpty, grant.recordIDs.count <= 256,
              Set(grant.recordIDs).count == grant.recordIDs.count else { throw NRIntelligenceObjectError.grantMismatch }

        let byID = Dictionary(uniqueKeysWithValues: source.records.map { ($0.id, $0) })
        var imported: [NRIntelligenceRecord] = []
        imported.reserveCapacity(grant.recordIDs.count)
        for rid in grant.recordIDs {
            guard let origin = byID[rid] else { throw NRIntelligenceObjectError.notFound }
            let provenance = "cross-object import · from \(grant.sourceObjectID.uuidString) record \(rid.uuidString) · approved-by \(approver)"
            imported.append(NRIntelligenceRecord(
                id: UUID(),
                kind: .knowledge,                        // imported as data, never as authority
                revision: 1,                             // a new record in the target
                title: origin.title,
                content: origin.content,
                related: [],                             // strip edges — no cross-object graph leak
                provenance: String(provenance.prefix(2_048))
            ))
        }
        return imported
    }
}
