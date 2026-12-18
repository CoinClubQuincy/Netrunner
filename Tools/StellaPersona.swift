import Foundation

// Voice-native switching and creation of personality constructs (requirement #4 applied to #7): the
// operator tells Stella to switch to Ghost, or back to Stella, or to create a custom construct. These are
// non-consequential identity operations:
//   list   -> observe  (read the persona catalog)
//   select -> record   (switch the active construct)
//   create -> mutate   (add a custom construct)
// Backed by the live NRPersonaCatalogStore; requires an unlocked session. Switching a construct never
// confers authority to act externally — that remains gated wherever external actions actually happen
// (the construct type guarantees canSendExternalWithoutAuthorization() == false).
enum StellaPersona {
    private static let allowedKeys: Set<String> =
        ["action", "construct_id", "name", "bound_object_id", "voice_id", "reasoning", "discloses_as", "represents_owner"]

    private static func slug(_ s: String) -> String {
        var out = ""
        for c in s.lowercased() {
            if c.isASCII && (c.isLetter || c.isNumber) { out.append(c) }
            else if !out.isEmpty && out.last != "-" { out.append("-") }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out
    }

    private static func dict(_ c: NRPersonaConstruct, active: UUID) -> [String: Any] {
        ["id": c.id.uuidString, "name": c.name, "voice_id": c.voiceID,
         "bound_object_id": c.boundObjectID.uuidString, "reasoning": c.reasoningStyle,
         "discloses_as": c.disclosedAIIdentity, "represents_owner": c.representsOwner,
         "built_in": c.builtIn, "archived": c.archived, "active": c.id == active]
    }

    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "stella-persona",
            description: "Switch or manage the active personality construct by voice. "
                + "action=list returns the constructs (Stella — independent analytical; Ghost — the owner's authorized AI representative; plus any custom) and which is active. "
                + "action=select switches the active construct (by construct_id, or by name when unambiguous), changing who speaks and which Intelligence Object they operate — not the underlying tools or data. "
                + "action=create adds a custom construct (name, discloses_as are required; bound_object_id, voice_id, reasoning optional). "
                + "A construct always discloses itself as an AI and never impersonates the owner, and switching construct never authorizes external actions. Requires an unlocked session.",
            parameters: "action: list | select | create; "
                + "construct_id: string uuid (select); name: string (select by name, or the new construct's name); "
                + "bound_object_id: string uuid (create — the Intelligence Object it operates; defaults to the active object); "
                + "voice_id: string (create — isolated voice token; derived from name if omitted); reasoning: string (create); "
                + "discloses_as: string (create — REQUIRED; how it identifies as an AI externally); represents_owner: bool (create)",
            requiredParameters: ["action"], skipFollowUp: true,
            execute: { args in
                guard Set(args.keys).isSubset(of: allowedKeys),
                      let action = args["action"] as? String else { throw StellaDeviceError.invalid }
                try await StellaAppLock.requireUnlocked()

                switch action.lowercased() {
                case "list":
                    let catalog = try await NRPersonaCatalogStore.shared.load()
                    let active = catalog.activeID
                    return successPayload(result: "\(catalog.constructs.count) personality constructs; active: \(catalog.active()?.name ?? "unknown").",
                                          extras: ["constructs": catalog.constructs.map { dict($0, active: active) },
                                                   "active_id": active.uuidString])

                case "select":
                    let catalog = try await NRPersonaCatalogStore.shared.load()
                    let target: NRPersonaConstruct
                    if let idStr = args["construct_id"] as? String, let id = UUID(uuidString: idStr),
                       let c = catalog.construct(id) {
                        target = c
                    } else if let name = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                        let matches = catalog.constructs.filter { !$0.archived && $0.name.caseInsensitiveCompare(name) == .orderedSame }
                        guard matches.count == 1 else {
                            return failurePayload(error: matches.isEmpty
                                ? "No active construct named \"\(name)\". Use action=list to see the options."
                                : "More than one construct named \"\(name)\". Select by construct_id.")
                        }
                        target = matches[0]
                    } else { throw StellaDeviceError.invalid }
                    guard !target.archived else {
                        return failurePayload(error: "\"\(target.name)\" is archived and cannot be made active.")
                    }
                    let updated = try await NRPersonaCatalogStore.shared.mutate { try $0.selecting(target.id) }
                    return successPayload(result: "Active construct is now \(target.name) (\(target.disclosedAIIdentity)).",
                                          extras: ["active_id": updated.activeID.uuidString])

                case "create":
                    guard let rawName = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !rawName.isEmpty,
                          let discloses = (args["discloses_as"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !discloses.isEmpty else {
                        return failurePayload(error: "A construct needs a name and discloses_as (how it identifies as an AI). "
                            + "A construct must always disclose itself as an AI.")
                    }
                    // Bind to a real Intelligence Object (the active one by default).
                    let objCatalog = try await NRIntelligenceObjectCatalogStore.shared.load()
                    let boundID: UUID
                    if let bStr = args["bound_object_id"] as? String, let bID = UUID(uuidString: bStr) {
                        guard objCatalog.object(bID) != nil else {
                            return failurePayload(error: "bound_object_id does not name a known Intelligence Object.")
                        }
                        boundID = bID
                    } else { boundID = objCatalog.activeID }
                    let voice = (args["voice_id"] as? String).map(slug) ?? String("voice-\(slug(rawName))".prefix(63))
                    let construct = NRPersonaConstruct(id: UUID(), name: rawName, boundObjectID: boundID,
                        voiceID: voice.isEmpty ? "voice-custom" : voice,
                        reasoningStyle: (args["reasoning"] as? String) ?? "custom",
                        disclosedAIIdentity: discloses,
                        representsOwner: (args["represents_owner"] as? Bool) ?? false, builtIn: false)
                    do { try construct.validate() } catch {
                        return failurePayload(error: "Could not build a valid construct (check name/voice_id/discloses_as).")
                    }
                    do {
                        let updated = try await NRPersonaCatalogStore.shared.mutate { try $0.adding(construct) }
                        return successPayload(result: "Created construct \"\(rawName)\" (discloses as: \(discloses)). Switch to it with action=select.",
                                              extras: ["id": construct.id.uuidString, "voice_id": construct.voiceID,
                                                       "count": updated.constructs.count])
                    } catch NRPersonaError.voiceCollision {
                        return failurePayload(error: "Another construct already uses that voice. Choose a different name or voice_id.")
                    }

                default:
                    throw StellaDeviceError.invalid
                }
            }))
    }
}
