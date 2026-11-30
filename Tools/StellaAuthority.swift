import Foundation
import LocalAuthentication
import Security
import SwiftUI

// App integration of the Local Authority (M2.02, M2.05, M2.06, M3.03).
// Stella reads policy through these tools but never decides permission:
// AuthorityGateway does, deterministically, on this device.

enum AuthorityRuntime {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: (AuthorityStore, AuthorityGateway)?
    nonisolated(unsafe) static var openError: String?

    /// nil when the store cannot be opened or is corrupt. Callers fail closed.
    /// Text sent to the model for this turn: the owner's words, prefixed with Local Authority
    /// facts only when a registered project is named. Never alters what is saved or routed.
    static func turnPrompt(_ text: String) -> String {
        guard let runtime = shared(),
              let envelope = try? AuthorityContext.envelope(for: text, store: runtime.store) else { return text }
        return AuthorityContext.augment(text, with: envelope)
    }

    static func shared() -> (store: AuthorityStore, gateway: AuthorityGateway)? {
        lock.lock(); defer { lock.unlock() }
        if let cached { return cached }
        do {
            let store = try AuthorityStore(url: try AuthorityStore.defaultURL())
            let pair = (store, AuthorityGateway(store: store))
            cached = pair
            openError = nil
            return pair
        } catch {
            openError = String(describing: error)
            return nil
        }
    }
    static func reset() { lock.lock(); cached = nil; lock.unlock() }

    // Device-only Keychain behind Face ID; credential references only ever leave this enum.
    // The account key is readable only after a fresh biometric match on this phone, and
    // re-enrolling Face ID invalidates it (.biometryCurrentSet).
    private static let service = "NetRunner.Authority.Credential"
    static func storeCredential(_ secret: String, ref: String) throws {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: ref]
        SecItemDelete(base as CFDictionary)
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                           .biometryCurrentSet, nil) else {
            throw AuthorityError.storage("keychain access control")
        }
        var add = base
        add[kSecValueData as String] = Data(secret.utf8)
        add[kSecAttrAccessControl as String] = access
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw AuthorityError.storage(status == errSecNotAvailable || status == errSecAuthFailed
                ? "Face ID and a passcode must be set up on this iPhone to store an account key"
                : "keychain write (\(status))")
        }
    }

    /// Reads the account key. Shows Face ID with `reason`; nil if declined or missing.
    static func credential(_ ref: String, reason: String) async -> String? {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let context = LAContext()
                context.localizedReason = reason
                let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                        kSecAttrAccount as String: ref, kSecReturnData as String: true,
                                        kSecMatchLimit as String: kSecMatchLimitOne,
                                        kSecUseAuthenticationContext as String: context]
                var value: CFTypeRef?
                let ok = SecItemCopyMatching(q as CFDictionary, &value) == errSecSuccess
                cont.resume(returning: ok ? (value as? Data).flatMap { String(data: $0, encoding: .utf8) } : nil)
            }
        }
    }

    /// Whether a key is stored, without prompting Face ID.
    static func hasCredential(_ ref: String) -> Bool {
        let context = LAContext()
        context.interactionNotAllowed = true
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: ref, kSecReturnAttributes as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne, kSecUseAuthenticationContext as String: context]
        var value: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &value)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    /// Native Mail cannot enforce the sender, so governed projects and declined
    /// or opted-out recipients may not use it. Returns the reason to refuse, or nil.
    static func nativeMailBlock(to: String, subject: String, body: String) -> String? {
        guard let (store, _) = shared() else { return "Local Authority store unavailable (\(openError ?? "unknown")); communications fail closed." }
        do {
            for r in try store.all(AuthorityRelationship.self) where r.matches(to) {
                if r.optedOut { return "\(r.name) opted out of contact." }
                if r.declined { return "\(r.name) previously declined (\(r.stage)). Not re-contacting without an explicit owner decision." }
            }
            let env = try AuthorityContext.envelope(for: [to, subject, body].joined(separator: " "), store: store)
            if let project = env.project,
               env.rules.contains(where: { $0.mandatory && ($0.capability == "email.send" || $0.capability == "*") &&
                                           ($0.ruleKind == .requireIdentity || $0.ruleKind == .requireIdentityKind) }) {
                return "\(project.name) mail must go through governed send (stella-governed-email) so the sender account is enforced. The native composer cannot guarantee the From address."
            }
            return nil
        } catch { return "Local Authority check failed: " + String(describing: error) }
    }

    /// The single principal the gateway would accept for this project, if determinable.
    static func sender(for project: AuthorityProject, store: AuthorityStore) throws -> String? {
        let rules = try store.all(AuthorityRule.self).filter { $0.applies(project: project.id, capability: "email.send") && $0.mandatory }
        let required = Set(rules.filter { $0.ruleKind == .requireIdentity }.map { $0.value.lowercased() })
        if required.count == 1 { return required.first }
        if required.count > 1 { return nil }
        let ids = try store.all(AuthorityIdentity.self).filter { project.identityIDs.contains($0.id) && $0.allowedCapabilities.contains("email.send") }
        let corporate = ids.filter { $0.kindOfAccount == .corporate }
        if corporate.count == 1 { return corporate[0].principal }
        return ids.count == 1 ? ids[0].principal : nil
    }
}

enum StellaAuthorityTools {
    static func register(into registry: ToolRegistry) {
        registry.register(RegisteredTool(name: "stella-authority-context",
            description: "Read the local project facts, identities, rules, decisions and relationships that apply to a request. Use before drafting outreach or acting for a project.",
            parameters: "request: the owner's request text; project: optional project id", requiredParameters: ["request"], execute: { args in
                guard let request = args["request"] as? String, request.count <= 4000 else { throw StellaDeviceError.invalid }
                guard let (store, _) = AuthorityRuntime.shared() else { return failurePayload(error: "Local Authority unavailable.") }
                let env = try AuthorityContext.envelope(for: request, store: store, projectHint: args["project"] as? String)
                return successPayload(result: env.promptBlock)
            }))
        registry.register(RegisteredTool(name: "stella-authority-record-decision",
            description: "Record an owner decision for a project so it never has to be repeated. Only for decisions the owner stated.",
            parameters: "project: project id; decision: the decision text; supersedes: optional decision id", requiredParameters: ["project", "decision"], execute: { args in
                guard let projectID = args["project"] as? String, let text = args["decision"] as? String, (1...2000).contains(text.count) else {
                    throw StellaDeviceError.invalid
                }
                guard let (store, _) = AuthorityRuntime.shared(), try store.get(AuthorityProject.self, projectID) != nil else {
                    return failurePayload(error: "Unknown project. Register it in Settings first.")
                }
                try await StellaAppLock.requireUnlocked()
                guard await StellaNativeConsent.ask(title: "Save owner decision?", detail: text) else { throw StellaDeviceError.cancelled }
                let id = "d-" + UUID().uuidString.prefix(8).lowercased()
                try store.put(AuthorityDecision(id: id, projectID: projectID, text: text, source: "owner via Stella",
                                                supersedes: args["supersedes"] as? String, decidedAt: Date()), actor: "owner")
                return successPayload(result: "Decision \(id) saved locally for \(projectID).")
            }))
        registry.register(RegisteredTool(name: "stella-authority-propose-correction",
            description: "When the owner corrects a repeated mistake, propose a permanent rule. It only takes effect after the owner approves it in Settings > Local Authority.",
            parameters: "project: project id or *; capability: e.g. email.send; rule: requireIdentity|requireIdentityKind|forbidCapability|blockPriorContact; value: rule value; evidence: what went wrong; cause: why",
            requiredParameters: ["project", "capability", "rule", "value", "evidence", "cause"], execute: { args in
                guard let project = args["project"] as? String, let capability = args["capability"] as? String,
                      let rawRule = args["rule"] as? String, let kind = AuthorityRuleKind(rawValue: rawRule), kind != .requireApproval,
                      let value = args["value"] as? String, let evidence = args["evidence"] as? String, let cause = args["cause"] as? String,
                      capability.count <= 64, value.count <= 254, evidence.count <= 2000, cause.count <= 2000 else { throw StellaDeviceError.invalid }
                guard let (_, gateway) = AuthorityRuntime.shared() else { return failurePayload(error: "Local Authority unavailable.") }
                let ruleID = "r-" + UUID().uuidString.prefix(8).lowercased()
                let rule = AuthorityRule(id: ruleID, version: 1, projectID: project == "*" ? nil : project, capability: capability,
                                         ruleKind: kind, value: value, mandatory: true, provenance: "owner correction: " + evidence,
                                         approvedBy: nil, activatedAt: nil, revokedAt: nil)
                let cid = "c-" + UUID().uuidString.prefix(8).lowercased()
                try gateway.proposeCorrection(id: cid, evidence: evidence, rootCause: cause, rule: rule, actor: "stella")
                return successPayload(result: "Proposed rule \(ruleID) (correction \(cid)). It is not enforced until you approve it in Settings > Local Authority.")
            }))
        registry.register(RegisteredTool(name: "stella-governed-email",
            description: "Send email for a registered project from its authorized account through Gmail, after Local Authority checks and the owner's approval of the exact message.",
            parameters: "to: one exact address; subject: one line; body: plain text; project: optional project id", requiredParameters: ["to", "subject", "body"],
            skipFollowUp: true, execute: { args in
                guard let to = args["to"] as? String, let subject = args["subject"] as? String, let body = args["body"] as? String else {
                    throw StellaDeviceError.invalid
                }
                return try await governedEmail(to: to, subject: subject, body: body, projectHint: args["project"] as? String)
            }))
    }

    static func governedEmail(to: String, subject: String, body: String, projectHint: String?) async throws -> String {
        guard !NetRunnerNetworkPolicy.isolated else { return failurePayload(error: "Network isolation is on. Nothing was sent.") }
        guard let (store, gateway) = AuthorityRuntime.shared() else { return failurePayload(error: "Local Authority unavailable; sending fails closed.") }
        let message = GmailGovernedMessage(to: to.trimmingCharacters(in: .whitespaces), subject: subject, body: body)
        do { try GmailAdapter.validate(message) } catch { return failurePayload(error: String(describing: error)) }
        let env = try AuthorityContext.envelope(for: [to, subject, body].joined(separator: " "), store: store, projectHint: projectHint)
        guard let project = env.project else { return failurePayload(error: "Which project is this email for? No registered project matched.") }
        guard let principal = try AuthorityRuntime.sender(for: project, store: store) else {
            return failurePayload(error: "No single authorized sending identity for \(project.name). Resolve identities or rules in Settings.")
        }
        let action = AuthorityProposedAction(id: "mail-" + UUID().uuidString.lowercased(), projectID: project.id, principal: principal,
                                             capability: "email.send", target: message.to, payload: message.payload,
                                             disclosure: .connected, policyRevision: store.policyRevision)
        let verdict = try gateway.propose(action, actor: "stella")
        guard verdict.allowed else { return failurePayload(error: "Blocked: " + verdict.blocks.joined(separator: "; ")) }
        guard let identity = try store.all(AuthorityIdentity.self).first(where: { $0.principal.lowercased() == principal }),
              let ref = identity.credentialRef, AuthorityRuntime.hasCredential(ref) else {
            return failurePayload(error: "No account key stored for \(principal). Add it in Settings > Local Authority.")
        }
        try await StellaAppLock.requireUnlocked()
        let warn = verdict.warnings.isEmpty ? "" : "\n\nNote: " + verdict.warnings.joined(separator: "; ")
        guard await StellaNativeConsent.ask(title: "Send this exact email?",
                                            detail: "From: \(principal)\nTo: \(message.to)\nSubject: \(subject)\n\n\(body.prefix(600))\(warn)"),
              !Task.isCancelled else { return failurePayload(error: "Not approved. Nothing was sent.") }
        try await StellaAppLock.requireUnlocked()
        guard let key = await AuthorityRuntime.credential(ref, reason: "Send as \(principal)") else {
            return failurePayload(error: "Face ID was not confirmed. Nothing was sent.")
        }
        try await StellaAppLock.requireUnlocked()
        try gateway.approve(action, approver: "owner")
        let adapter = SMTPAdapter(makeTransport: { SMTPNetworkTransport() })
        do {
            let receipt = try await gateway.dispatch(action, actor: "stella") { try await adapter.send($0, password: key) }
            for var r in try store.all(AuthorityRelationship.self) where r.matches(message.to) && r.projectID == project.id {
                r.lastContact = Date(); r.checkedAt = Date(); r.source = "governed send " + receipt
                try store.put(r, actor: "authority")
            }
            return successPayload(result: "Sent from \(principal) to \(message.to). Provider receipt \(receipt).")
        } catch {
            let state = (try? store.journal(action.id)?.state).flatMap { $0?.rawValue } ?? "unknown"
            return failurePayload(error: "Send \(state): \(error). " + (state == "unknown" ? "The connection dropped after the message was handed over. Check the Sent folder before retrying; Stella will not resend automatically." : ""))
        }
    }
}

struct StellaAuthoritySettings: View {
    @State private var refresh = 0
    @State private var projectName = ""
    @State private var principal = ""
    @State private var token = ""
    @State private var selectedProject = ""
    @State private var status = ""

    private var pair: (store: AuthorityStore, gateway: AuthorityGateway)? { AuthorityRuntime.shared() }

    var body: some View {
        let _ = refresh
        VStack(alignment: .leading, spacing: 8) {
            Text("Local Authority").font(.headline)
            if let pair {
                let projects = (try? pair.store.all(AuthorityProject.self)) ?? []
                let identities = (try? pair.store.all(AuthorityIdentity.self)) ?? []
                let rules = (try? pair.store.all(AuthorityRule.self)) ?? []
                let corrections = ((try? pair.store.all(AuthorityCorrection.self)) ?? []).filter { $0.status == .proposed }
                Text("Policy revision \(pair.store.policyRevision). Rules here are enforced on this device for every model and chat.").font(.caption)
                ForEach(projects, id: \.id) { p in
                    VStack(alignment: .leading) {
                        Text(p.name).font(.subheadline.monospaced())
                        ForEach(identities.filter { p.identityIDs.contains($0.id) }, id: \.id) { i in
                            Text("  \(i.principal) · \(i.kindOfAccount.rawValue) · \(i.verifiedAt == nil ? "UNVERIFIED" : "verified") · \(i.credentialRef.map(AuthorityRuntime.hasCredential) == true ? "key locked by Face ID" : "no key")")
                                .font(.caption.monospaced())
                        }
                    }
                }
                ForEach(rules.filter(\.active), id: \.id) { r in
                    HStack {
                        Text("\(r.id) v\(r.version): \(r.projectID ?? "*") \(r.capability) \(r.ruleKind.rawValue) \(r.value)").font(.caption.monospaced())
                        Spacer()
                        Button("Revoke", role: .destructive) { try? pair.gateway.revokeRule(id: r.id, actor: "owner"); refresh += 1 }
                    }
                }
                if !corrections.isEmpty { Text("Proposed rules awaiting approval").font(.subheadline) }
                ForEach(corrections, id: \.id) { c in
                    VStack(alignment: .leading) {
                        Text("\(c.proposedRule.projectID ?? "*") \(c.proposedRule.capability) \(c.proposedRule.ruleKind.rawValue) \(c.proposedRule.value)").font(.caption.monospaced())
                        Text(c.evidence).font(.caption2)
                        HStack {
                            Button("Approve") { _ = try? pair.gateway.approveCorrection(id: c.id, approver: "owner"); refresh += 1 }
                            Button("Reject", role: .destructive) {
                                var r = c; r.status = .rejected; try? pair.store.put(r, actor: "owner"); refresh += 1
                            }
                        }
                    }
                }
                Divider()
                NRSpokenField("Project name", text: $projectName, exact: true)
                Button("Add project") {
                    let name = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty else { return }
                    let id = name.lowercased().filter { $0.isLetter || $0.isNumber }
                    try? pair.store.put(AuthorityProject(id: id, name: name, aliases: [], objective: "", identityIDs: []), actor: "owner")
                    projectName = ""; refresh += 1
                }
                Picker("Project", selection: $selectedProject) {
                    Text("Choose").tag("")
                    ForEach(projects, id: \.id) { Text($0.name).tag($0.id) }
                }
                NRSpokenField("Company sending address", text: $principal, exact: true)
                NetRunnerCredentialInput(title: "Account key (Google app password) for that address", value: $token)
                Text("Google Account > Security > App passwords (needs 2-Step Verification). Paste the 16 characters once; NetRunner stores the key on this iPhone behind Face ID and asks for Face ID on every send. No Google sign-in.")
                    .font(.caption2).foregroundStyle(.secondary)
                Button("Verify key and register as the project's required sender") {
                    Task { await registerCorporateSender(pair: pair) }
                }.disabled(selectedProject.isEmpty || principal.isEmpty || token.isEmpty)
                if !status.isEmpty { Text(status).font(.caption) }
                Button("Export integrity-checked backup") {
                    do {
                        let snap = try pair.store.exportSnapshot()
                        let dir = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                        try snap.data.write(to: dir.appendingPathComponent("authority-backup-\(snap.digest.prefix(12)).json"), options: .completeFileProtection)
                        status = "Backup written to Files > NetRunner. SHA-256 \(snap.digest.prefix(16))… Credentials are not included."
                    } catch { status = "Backup failed: \(error)" }
                }
            } else {
                Text("Local Authority store unavailable: \(AuthorityRuntime.openError ?? "unknown"). Governed actions are blocked.").font(.caption).foregroundStyle(.red)
            }
        }
    }

    private func registerCorporateSender(pair: (store: AuthorityStore, gateway: AuthorityGateway)) async {
        let address = principal.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        do {
            guard !NetRunnerNetworkPolicy.isolated else { status = "Network isolation is on; turn it off to verify the key."; return }
            let key = token.filter { !$0.isWhitespace }
            // Logging in as `address` with this key proves the key belongs to that account. Nothing is sent.
            try await SMTPAdapter(makeTransport: { SMTPNetworkTransport() }).verify(principal: address, password: key)
            guard var project = try pair.store.get(AuthorityProject.self, selectedProject) else { return }
            let ref = "smtp:" + address
            try AuthorityRuntime.storeCredential(key, ref: ref)
            let id = "id-" + address.filter { $0.isLetter || $0.isNumber }
            try pair.store.put(AuthorityIdentity(id: id, provider: "gmail-smtp", principal: address, kindOfAccount: .corporate,
                                                 projectIDs: [project.id], allowedCapabilities: ["email.send", "email.draft"],
                                                 credentialRef: ref, verifiedAt: Date()), actor: "owner")
            if !project.identityIDs.contains(id) { project.identityIDs.append(id) }
            try pair.store.put(project, actor: "owner")
            try pair.store.put(AuthorityRule(id: "sender-" + project.id, version: 1, projectID: project.id, capability: "email.send",
                                             ruleKind: .requireIdentity, value: address, mandatory: true, provenance: "owner registration",
                                             approvedBy: "owner", activatedAt: Date(), revokedAt: nil), actor: "owner")
            token = ""
            status = "Key verified for \(address), locked behind Face ID, and made the required sender for \(project.name)."
            refresh += 1
        } catch { status = "Verification failed: \(error)" }
    }
}
