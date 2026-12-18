import Foundation

// Voice-native management of the multiple Intelligence Objects (requirement #4 applied to #3):
// the operator tells Stella to list, switch or create an Intelligence Object; Stella operates the
// catalog on their behalf. These are the non-consequential object-management operations:
//   list   -> observe  (read the catalog)
//   select -> record   (switch the active object)
//   create -> mutate   (spawn a provisional object)
// All are backed by the live NRIntelligenceObjectCatalogStore and require an unlocked session, matching
// the rest of NetRunner's posture. The consequential operation — authorized cross-object retrieval —
// is deliberately NOT here; it is gated behind a genuine biometric gesture in a following increment.
enum StellaIntelligenceObjects {
    private static let allowedKeys: Set<String> =
        ["action", "object_id", "name", "store_name", "namespace", "source_id", "target_id", "record_ids"]

    // A traversal-safe lowercase token (matches NRIntelligenceObjectRef.isSafeToken's rules).
    private static func slug(_ s: String, allowDot: Bool) -> String {
        var out = ""
        for c in s.lowercased() {
            if c.isASCII && (c.isLetter || c.isNumber) { out.append(c) }
            else if c == "." && allowDot { out.append(".") }
            else if !out.isEmpty && out.last != "-" && !allowDot { out.append("-") }
        }
        while out.hasSuffix("-") || out.hasSuffix(".") { out.removeLast() }
        return out
    }

    private static func objectDict(_ o: NRIntelligenceObjectRef, active: UUID) -> [String: Any] {
        ["id": o.id.uuidString, "name": o.name, "role": o.role.rawValue,
         "archived": o.archived, "active": o.id == active]
    }

    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "stella-intelligence-object",
            description: "Manage the owner's Intelligence Objects by voice. "
                + "action=list returns every object (Bureauify is the primary; Ghost the secondary; plus any provisional) and which is active. "
                + "action=select switches the active object (by object_id, or by name when unambiguous). "
                + "action=create spawns a provisional, objective-specific object (give name; store_name/namespace are derived if omitted). "
                + "action=import performs authorized cross-object retrieval: it copies named records from source_id into target_id "
                + "as inert knowledge with stamped provenance. This is a consequential action and requires a genuine Face ID / Touch ID gesture; "
                + "it never happens on the agent's say-so. Each object is isolated: separate knowledge, credential namespace and history. Requires an unlocked session.",
            parameters: "action: list | select | create | import; "
                + "object_id: string uuid (select); name: string (select by name, or the new object's name for create); "
                + "store_name: string (optional, create — isolated store token); namespace: string (optional, create — isolated credential namespace); "
                + "source_id, target_id: string uuid (import — the objects to copy from/into); record_ids: array of string uuid (import — the exact records to copy)",
            requiredParameters: ["action"], skipFollowUp: true,
            execute: { args in
                guard Set(args.keys).isSubset(of: allowedKeys),
                      let action = args["action"] as? String else { throw StellaDeviceError.invalid }
                try await StellaAppLock.requireUnlocked()

                switch action.lowercased() {
                case "list":
                    let catalog = try await NRIntelligenceObjectCatalogStore.shared.load()
                    let active = catalog.activeID
                    let objs = catalog.objects.map { objectDict($0, active: active) }
                    let activeName = catalog.active()?.name ?? "unknown"
                    return successPayload(result: "\(catalog.objects.count) Intelligence Objects; active: \(activeName).",
                                          extras: ["objects": objs, "active_id": active.uuidString])

                case "select":
                    let catalog = try await NRIntelligenceObjectCatalogStore.shared.load()
                    let target: NRIntelligenceObjectRef
                    if let idStr = args["object_id"] as? String, let id = UUID(uuidString: idStr),
                       let o = catalog.object(id) {
                        target = o
                    } else if let name = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                              !name.isEmpty {
                        let matches = catalog.objects.filter { !$0.archived && $0.name.caseInsensitiveCompare(name) == .orderedSame }
                        guard matches.count == 1 else {
                            return failurePayload(error: matches.isEmpty
                                ? "No active Intelligence Object named \"\(name)\". Use action=list to see the options."
                                : "More than one object named \"\(name)\". Select by object_id instead.")
                        }
                        target = matches[0]
                    } else {
                        throw StellaDeviceError.invalid
                    }
                    guard !target.archived else {
                        return failurePayload(error: "\"\(target.name)\" is archived and cannot be made active.")
                    }
                    let updated = try await NRIntelligenceObjectCatalogStore.shared.mutate { try $0.selecting(target.id) }
                    return successPayload(result: "Active Intelligence Object is now \(target.name).",
                                          extras: ["active_id": updated.activeID.uuidString])

                case "create":
                    guard let rawName = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !rawName.isEmpty, rawName.utf8.count <= 128 else { throw StellaDeviceError.invalid }
                    let base = slug(rawName, allowDot: false)
                    let token = base.isEmpty ? "obj" : base
                    let storeName = (args["store_name"] as? String).map { slug($0, allowDot: false) }
                        ?? String("prov-\(token)".prefix(63))
                    let nsBase = slug(rawName, allowDot: true).replacingOccurrences(of: "-", with: "")
                    let namespace = (args["namespace"] as? String).map { slug($0, allowDot: true) }
                        ?? String("io.prov.\(nsBase.isEmpty ? "obj" : nsBase)".prefix(63))
                    let ref = NRIntelligenceObjectRef(id: UUID(), name: rawName, role: .provisional,
                                                      storeName: storeName, credentialNamespace: namespace)
                    do { try ref.validate() } catch {
                        return failurePayload(error: "Could not derive a valid, isolated store for \"\(rawName)\". "
                            + "Provide store_name and namespace explicitly (lowercase letters, digits, '-'/'.').")
                    }
                    do {
                        let updated = try await NRIntelligenceObjectCatalogStore.shared.mutate { try $0.adding(ref) }
                        return successPayload(result: "Created provisional Intelligence Object \"\(rawName)\". It is isolated; switch to it with action=select when you want it active.",
                                              extras: ["id": ref.id.uuidString, "store_name": storeName,
                                                       "namespace": namespace, "count": updated.objects.count])
                    } catch NRIntelligenceObjectError.isolationViolation {
                        return failurePayload(error: "An Intelligence Object already uses that store name or credential namespace. "
                            + "Choose a different name, or pass a unique store_name/namespace.")
                    }

                case "import":
                    let catalog = try await NRIntelligenceObjectCatalogStore.shared.load()
                    guard let srcStr = args["source_id"] as? String, let sID = UUID(uuidString: srcStr),
                          let src = catalog.object(sID),
                          let tgtStr = args["target_id"] as? String, let tID = UUID(uuidString: tgtStr),
                          let tgt = catalog.object(tID) else { throw StellaDeviceError.invalid }
                    guard let rawIDs = args["record_ids"] as? [String] else { throw StellaDeviceError.invalid }
                    let recordIDs = rawIDs.compactMap { UUID(uuidString: $0) }
                    guard sID != tID else {
                        return failurePayload(error: "Source and target must be different Intelligence Objects.")
                    }
                    guard !recordIDs.isEmpty, recordIDs.count == rawIDs.count, recordIDs.count <= 256 else {
                        return failurePayload(error: "Provide 1–256 valid record ids to import.")
                    }
                    // Consequential: a genuine owner biometric gesture, bound to the exact cross-object
                    // movement. Voice is never authorization; the agent-supplied call is only a request.
                    let approved = await StellaAppLock.confirmWithBiometrics(
                        "Import \(recordIDs.count) record(s) from \(src.name) into \(tgt.name) — cross-object retrieval")
                    guard approved else {
                        return failurePayload(error: "Cross-object import was not authorized (\(NetRunnerBiometricModality.currentName) not confirmed). Nothing was copied.")
                    }
                    let root = try NRIntelligenceObjectStores.defaultRoot()
                    let merged = try await NRIntelligenceObjectStores.authorizedImport(
                        from: src, into: tgt, recordIDs: recordIDs, approvedBy: "owner:biometric", root: root)
                    return successPayload(result: "Imported \(recordIDs.count) record(s) from \(src.name) into \(tgt.name).",
                                          extras: ["target_id": tgt.id.uuidString, "target_revision": merged.revision,
                                                   "target_record_count": merged.records.count])

                default:
                    throw StellaDeviceError.invalid
                }
            }))
    }
}
