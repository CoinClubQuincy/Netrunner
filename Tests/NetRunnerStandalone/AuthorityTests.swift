import Foundation

// Local Authority regression suite (roadmap §4 reference regression, M2.01–M2.09).
// Synthetic fixtures only. Nothing here sends real mail.

@main
enum AuthorityTests {
    static var passed = 0
    static func require(_ condition: Bool, _ name: String) {
        if !condition {
            FileHandle.standardError.write(Data(("FAILED: " + name + "\n").utf8))
            exit(1)
        }
        passed += 1
        print("PASS: " + name)
    }
    static func blocked(_ v: AuthorityVerdict, containing s: String) -> Bool {
        !v.allowed && v.blocks.contains { $0.contains(s) }
    }

    static func seed(_ store: AuthorityStore, now: Date) throws {
        try store.put(AuthorityIdentity(id: "corp", provider: "gmail", principal: "founder@corp.example", kindOfAccount: .corporate,
                                        projectIDs: ["biz"], allowedCapabilities: ["email.send", "email.draft"], credentialRef: "kc:corp", verifiedAt: now), actor: "owner")
        try store.put(AuthorityIdentity(id: "personal", provider: "gmail", principal: "me@personal.example", kindOfAccount: .personal,
                                        projectIDs: ["biz", "home"], allowedCapabilities: ["email.send"], credentialRef: "kc:personal", verifiedAt: now), actor: "owner")
        try store.put(AuthorityProject(id: "biz", name: "Bureauify", aliases: ["bureau", "the company"], objective: "Government navigability",
                                       identityIDs: ["corp", "personal"]), actor: "owner")
        try store.put(AuthorityProject(id: "home", name: "Household", aliases: [], objective: "Personal", identityIDs: ["personal"]), actor: "owner")
        try store.put(AuthorityRule(id: "biz-sender", version: 1, projectID: "biz", capability: "email.send", ruleKind: .requireIdentity,
                                    value: "founder@corp.example", mandatory: true, provenance: "owner ruling", approvedBy: "owner",
                                    activatedAt: now, revokedAt: nil), actor: "owner")
        try store.put(AuthorityRule(id: "biz-recontact", version: 1, projectID: "biz", capability: "email.send", ruleKind: .blockPriorContact,
                                    value: "14", mandatory: true, provenance: "owner ruling", approvedBy: "owner",
                                    activatedAt: now, revokedAt: nil), actor: "owner")
        try store.put(AuthorityRelationship(id: "apex", projectID: "biz", name: "State APEX", aliases: ["APEX"], addresses: ["apex.example"],
                                            stage: "partnership declined", declined: true, optedOut: false, lastContact: now.addingTimeInterval(-30 * 86_400),
                                            source: "sent mail", checkedAt: now), actor: "owner")
        try store.put(AuthorityRelationship(id: "seed", projectID: "biz", name: "Seed Org", aliases: [], addresses: ["seed.example"],
                                            stage: "followed up", declined: false, optedOut: false, lastContact: now.addingTimeInterval(-2 * 86_400),
                                            source: "sent mail", checkedAt: now), actor: "owner")
        try store.put(AuthorityDecision(id: "d1", projectID: "biz", text: "Outreach sends from the company account only", source: "owner", supersedes: nil, decidedAt: now), actor: "owner")
    }

    static func action(_ store: AuthorityStore, id: String = UUID().uuidString, principal: String = "founder@corp.example",
                       target: String = "hello@new.example", body: String = "Hello", project: String = "biz") -> AuthorityProposedAction {
        AuthorityProposedAction(id: id, projectID: project, principal: principal, capability: "email.send", target: target,
                                payload: Data(body.utf8), disclosure: .connected, policyRevision: store.policyRevision)
    }

    /// The store's folder is out of backups and owner-only, deleted rows are overwritten, and
    /// erase leaves no database, WAL, SHM or journal behind.
    static func atRestTests(dir: URL, now: Date) throws {
        let folder = dir.appendingPathComponent("at-rest", isDirectory: true)
        try AuthorityStore.prepareDirectory(folder)
        let excluded = try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        require(excluded == true, "store folder excluded from backup")
        let mode = (try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? NSNumber)?.intValue
        require(mode == 0o700, "store folder owner-only")
        let url = folder.appendingPathComponent("authority.sqlite")
        let store = try AuthorityStore(url: url)
        try seed(store, now: now)
        let marker = "erase-marker-" + UUID().uuidString
        try store.put(AuthorityDecision(id: "m", projectID: "biz", text: marker, source: "owner", supersedes: nil, decidedAt: now), actor: "owner")
        require(AuthorityStore.files(of: url).contains { FileManager.default.fileExists(atPath: $0.path) && $0.path.hasSuffix("-wal") },
                "write-ahead log present before erase")
        try store.erase()
        require(!AuthorityStore.files(of: url).contains { FileManager.default.fileExists(atPath: $0.path) },
                "erase removes database, WAL, SHM and journal")
        do { _ = try store.all(AuthorityProject.self); require(false, "erased store usable") }
        catch { require(true, "erased store refuses further use") }
        let reopened = try AuthorityStore(url: url)
        require(((try? reopened.all(AuthorityDecision.self)) ?? []).isEmpty, "reopened store after erase is empty")
        let leftovers = (try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))
            .compactMap { try? Data(contentsOf: $0) }
        require(!leftovers.contains { $0.range(of: Data(marker.utf8)) != nil }, "erased text absent from every file in the folder")
    }

    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("authority-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a.sqlite")
        let now = Date()
        var store = try AuthorityStore(url: url)
        try seed(store, now: now)
        var gw = AuthorityGateway(store: store)

        // Identity enforcement (reference regression)
        require(try gw.evaluate(action(store)).allowed, "corporate sender allowed for business project")
        require(blocked(try gw.evaluate(action(store, principal: "me@personal.example")), containing: "must use founder@corp.example"),
                "personal sender rejected for business project")
        require(blocked(try gw.evaluate(action(store, principal: "unknown@else.example")), containing: "fail closed"), "missing identity fails closed")
        require(blocked(try gw.evaluate(action(store, project: "nope")), containing: "unknown project"), "unknown project blocked")
        require(blocked(try gw.evaluate(action(store, principal: "founder@corp.example", project: "home")), containing: "not an authorized identity"),
                "project boundary: corporate identity outside its project")

        // Relationships: declines and recent contact
        require(blocked(try gw.evaluate(action(store, target: "lead@apex.example")), containing: "previously declined"), "prior decline blocks re-pitch")
        require(blocked(try gw.evaluate(action(store, target: "linda@seed.example")), containing: "minimum gap"), "recent contact blocks duplicate outreach")

        // Approval binding
        let a = action(store, id: "op-1")
        require(try gw.propose(a, actor: "stella").allowed, "propose allowed")
        try gw.approve(a, approver: "owner")
        var changed = a
        changed.payload = Data("Hello, edited".utf8)
        do { _ = try await gw.dispatch(changed, actor: "stella") { _ in "msg-x" }; require(false, "changed payload must not dispatch") }
        catch let e as AuthorityError { require(e == .approvalMismatch, "payload change after approval invalidates approval") }
        var retarget = a
        retarget.target = "other@new.example"
        do { _ = try await gw.dispatch(retarget, actor: "stella") { _ in "msg-x" }; require(false, "retarget") }
        catch let e as AuthorityError { require(e == .approvalMismatch, "recipient change after approval invalidates approval") }
        var sends = 0
        let receipt = try await gw.dispatch(a, actor: "stella") { _ in sends += 1; return "provider-msg-1" }
        require(receipt == "provider-msg-1" && sends == 1, "approved exact action dispatches once")
        do { _ = try await gw.dispatch(a, actor: "stella") { _ in sends += 1; return "again" }; require(false, "dup") }
        catch let e as AuthorityError { require(e == .duplicate("op-1") && sends == 1, "duplicate submission refused") }

        // Unapproved dispatch
        let b = action(store, id: "op-2")
        try gw.propose(b, actor: "stella")
        do { _ = try await gw.dispatch(b, actor: "stella") { _ in "x" }; require(false, "unapproved") }
        catch let e as AuthorityError { require(e == .approvalMismatch, "dispatch without approval refused") }

        // Stale policy: a rule change after approval
        let c = action(store, id: "op-3")
        try gw.approve(c, approver: "owner")
        try store.put(AuthorityDecision(id: "d2", projectID: "biz", text: "note", source: "owner", supersedes: nil, decidedAt: now), actor: "owner")
        require(try gw.evaluate(c).allowed, "decisions do not change policy revision")
        try gw.revokeRule(id: "biz-recontact", actor: "owner")
        do { _ = try await gw.dispatch(c, actor: "stella") { _ in "x" }; require(false, "stale") }
        catch let e as AuthorityError {
            if case .blocked(let r) = e { require(r.contains { $0.contains("stale policy") }, "stale policy snapshot refused at dispatch") }
            else { require(false, "stale policy error kind") }
        }

        // Provider failure: unknown outcome then reconcile
        let d = action(store, id: "op-4")
        try gw.approve(d, approver: "owner")
        struct Timeout: Error {}
        do { _ = try await gw.dispatch(d, actor: "stella") { _ in throw Timeout() }; require(false, "timeout") } catch {}
        require(try store.journal("op-4")?.state == .unknown, "ambiguous provider failure recorded as unknown")
        do { _ = try await gw.dispatch(d, actor: "stella") { _ in "x" }; require(false, "retry unknown") }
        catch let e as AuthorityError { require(e == .reconcileRequired("op-4"), "unknown outcome blocks blind retry") }
        try gw.reconcile(actionID: "op-4", providerReceipt: "provider-msg-4", actor: "stella")
        require(try store.journal("op-4")?.state == .succeeded, "reconcile with provider receipt")

        // Crash between dispatched and receipt -> unknown on restart
        let e = action(store, id: "op-5")
        try gw.approve(e, approver: "owner")
        var entry = try store.journal("op-5")!
        entry.state = .dispatched
        try store.putJournal(entry)

        // Restart: everything persists
        store = try AuthorityStore(url: url)
        gw = AuthorityGateway(store: store)
        require(try store.journal("op-5")?.state == .unknown, "interrupted dispatch becomes unknown after restart")
        require(blocked(try gw.evaluate(action(store, principal: "me@personal.example")), containing: "must use"), "identity rule survives restart")
        require(try store.journal("op-1")?.receipt == "provider-msg-1", "receipts survive restart")

        // Corrections -> approved rule
        let rule = AuthorityRule(id: "home-no-send", version: 1, projectID: "home", capability: "email.send", ruleKind: .forbidCapability,
                                 value: "", mandatory: true, provenance: "owner correction", approvedBy: nil, activatedAt: nil, revokedAt: nil)
        try gw.proposeCorrection(id: "c1", evidence: "sent from wrong place", rootCause: "no rule", rule: rule, actor: "stella")
        require(try gw.evaluate(action(store, principal: "me@personal.example", project: "home")).allowed, "proposed correction is not yet enforced")
        let active = try gw.approveCorrection(id: "c1", approver: "owner")
        require(active.active && active.version == 1, "approved correction becomes active rule")
        require(blocked(try gw.evaluate(action(store, principal: "me@personal.example", project: "home")), containing: "forbidden"), "approved correction enforced")

        // Conflicting mandatory rules
        try store.put(AuthorityRule(id: "biz-sender-2", version: 1, projectID: "biz", capability: "email.send", ruleKind: .requireIdentity,
                                    value: "other@corp.example", mandatory: true, provenance: "test", approvedBy: "owner",
                                    activatedAt: now, revokedAt: nil), actor: "owner")
        require(blocked(try gw.evaluate(action(store)), containing: "conflicting mandatory"), "conflicting mandatory rules block")
        try gw.revokeRule(id: "biz-sender-2", actor: "owner")
        require(try gw.evaluate(action(store)).allowed, "revoked rule no longer applies")

        // Context envelope: switched model/chat gets the same facts without repeating them
        let env = try AuthorityContext.envelope(for: "Email the Bureauify contact at APEX about workshops", store: store)
        require(env.project?.id == "biz", "envelope resolves project by name")
        require(env.relationships.contains { $0.id == "apex" && $0.declined }, "envelope surfaces prior decline")
        require(env.promptBlock.contains("founder@corp.example") && !env.promptBlock.contains("kc:corp"), "prompt block has identity but no credential reference")
        require(try AuthorityContext.envelope(for: "email the company", store: store).project?.id == "biz", "alias resolution")
        require(try AuthorityContext.envelope(for: "what's the weather", store: store).project == nil, "no project for unrelated text")
        let weather = "what's the weather"
        require(AuthorityContext.augment(weather, with: try AuthorityContext.envelope(for: weather, store: store)) == weather,
                "unrelated turn reaches the model unchanged")
        let ask = "Email the Bureauify contact at APEX about workshops"
        let augmented = AuthorityContext.augment(ask, with: env)
        require(augmented.hasSuffix("Owner: " + ask) && augmented.contains("founder@corp.example") && !augmented.contains("kc:corp"),
                "project turn carries identity facts, no credential refs, owner words last")

        // Audit chain integrity + tamper detection
        try store.verifyAuditChain()
        require(try store.auditEvents().count > 20, "audit events recorded")

        // Backup / restore
        let snap = try store.exportSnapshot()
        require(!String(decoding: snap.data, as: UTF8.self).contains("secret"), "snapshot carries references, not secrets")
        let url2 = dir.appendingPathComponent("b.sqlite")
        let other = try AuthorityStore(url: url2)
        do { try other.importSnapshot(snap.data, digest: "bad", actor: "owner"); require(false, "digest") }
        catch let e as AuthorityError { require(e == .integrity, "tampered backup rejected") }
        try other.importSnapshot(snap.data, digest: snap.digest, actor: "owner")
        let gw2 = AuthorityGateway(store: other)
        require(blocked(try gw2.evaluate(action(other, principal: "me@personal.example")), containing: "must use"), "restored store enforces same rules")
        do { try store.importSnapshot(try AuthorityStore(url: dir.appendingPathComponent("c.sqlite")).exportSnapshot().data,
                                      digest: try AuthorityStore(url: dir.appendingPathComponent("c.sqlite")).exportSnapshot().digest, actor: "owner")
             require(false, "rollback") }
        catch AuthorityError.corrupt(let m) { require(m.contains("rollback"), "older snapshot rollback refused") }
        catch AuthorityError.integrity { require(true, "older snapshot rollback refused (digest differs)") }

        // Corrupt store fails closed
        let bad = dir.appendingPathComponent("bad.sqlite")
        try Data("not a database".utf8).write(to: bad)
        do { _ = try AuthorityStore(url: bad); require(false, "corrupt") } catch { require(true, "corrupt store refuses to open") }

        // Local capability gate (Quickhack)
        require(try gw.checkLocal(capability: "quickhack.ble", scope: "nearby", actor: "owner") == nil, "local scan allowed without rule")
        try store.put(AuthorityRule(id: "no-radio", version: 1, projectID: nil, capability: "quickhack.*", ruleKind: .forbidCapability,
                                    value: "", mandatory: true, provenance: "owner", approvedBy: "owner", activatedAt: now, revokedAt: nil), actor: "owner")
        require(try gw.checkLocal(capability: "quickhack.ble", scope: "nearby", actor: "owner")?.contains("no-radio") == true, "wildcard forbid rule blocks local scan")
        require(try store.auditEvents().contains { $0.subject == "local:quickhack.ble" && $0.decision == "blocked" }, "local scan decisions audited")
        try await gmailTests(dir: dir, now: now)
        try await smtpTests(dir: dir, now: now)
        try grantTests(dir: dir, now: now)
        try atRestTests(dir: dir, now: now)
        print("Authority: \(passed) checks passed")
    }

    final class FakeGmail: AuthorityHTTPTransport, @unchecked Sendable {
        var account: String
        var sendStatus = 200
        var sent: [String] = []
        init(account: String) { self.account = account }
        func send(_ request: URLRequest) async throws -> (Data, Int) {
            let path = request.url?.path ?? ""
            if path.hasSuffix("/profile") { return (try JSONSerialization.data(withJSONObject: ["emailAddress": account]), 200) }
            if path.hasSuffix("/messages/send") {
                let obj = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
                var raw = (obj?["raw"] as? String ?? "").replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
                while raw.count % 4 != 0 { raw += "=" }
                sent.append(String(decoding: Data(base64Encoded: raw) ?? Data(), as: UTF8.self))
                return sendStatus == 200 ? (try JSONSerialization.data(withJSONObject: ["id": "m\(sent.count)"]), 200) : (Data(), sendStatus)
            }
            if path.hasSuffix("/messages") { return (try JSONSerialization.data(withJSONObject: ["messages": [["id": "m1"]]]), 200) }
            return (Data(), 404)
        }
    }

    static func gmailTests(dir: URL, now: Date) async throws {
        let store = try AuthorityStore(url: dir.appendingPathComponent("g.sqlite"))
        try seed(store, now: now)
        let gw = AuthorityGateway(store: store)
        let msg = GmailGovernedMessage(to: "hello@new.example", subject: "A founder's note", body: "Hello there")
        func act(_ id: String, principal: String = "founder@corp.example", m: GmailGovernedMessage = msg) -> AuthorityProposedAction {
            AuthorityProposedAction(id: id, projectID: "biz", principal: principal, capability: "email.send", target: m.to,
                                    payload: m.payload, disclosure: .connected, policyRevision: store.policyRevision)
        }
        let fake = FakeGmail(account: "founder@corp.example")
        let adapter = GmailAdapter(transport: fake)
        let a = act("g-1")
        try gw.approve(a, approver: "owner")
        let receipt = try await gw.dispatch(a, actor: "stella") { try await adapter.send($0, token: "t") }
        require(receipt == "gmail:m1" && fake.sent.count == 1, "governed Gmail send returns provider receipt")
        require(fake.sent[0].contains("From: founder@corp.example\r\n") && fake.sent[0].contains("To: hello@new.example"), "From header is the verified principal")
        require(fake.sent[0].contains("Message-ID: <g-1@netrunner.local>"), "deterministic Message-ID for reconciliation")

        // Token belongs to a different account than the approved principal
        fake.account = "me@personal.example"
        let b = act("g-2")
        try gw.approve(b, approver: "owner")
        do { _ = try await gw.dispatch(b, actor: "stella") { try await adapter.send($0, token: "t") }; require(false, "mismatch") }
        catch { let st = try store.journal("g-2")?.state; require(fake.sent.count == 1 && st == .failed, "token principal mismatch: nothing sent, known failure") }

        // 5xx -> unknown, reconcile via Sent search
        fake.account = "founder@corp.example"
        fake.sendStatus = 503
        let c = act("g-3")
        try gw.approve(c, approver: "owner")
        do { _ = try await gw.dispatch(c, actor: "stella") { try await adapter.send($0, token: "t") }; require(false, "503") } catch {}
        require(try store.journal("g-3")?.state == .unknown, "provider 5xx recorded as unknown outcome")
        let found = try await adapter.findSent(actionID: "g-3", token: "t")
        try gw.reconcile(actionID: "g-3", providerReceipt: found, actor: "stella")
        require(try store.journal("g-3")?.state == .succeeded, "unknown reconciled from Sent mail")

        // Header injection and multi-recipient rejected
        do { try GmailAdapter.validate(GmailGovernedMessage(to: "a@x.example, b@y.example", subject: "s", body: "b")); require(false, "multi") }
        catch { require(true, "multiple recipients rejected") }
        do { try GmailAdapter.validate(GmailGovernedMessage(to: "a@x.example", subject: "s\r\nBcc: z@z.example", body: "b")); require(false, "inject") }
        catch { require(true, "subject header injection rejected") }
    }

    /// Scripted fake SMTP server. `failAfterData` drops the connection after the final ".".
    final class FakeSMTP: SMTPLineTransport, @unchecked Sendable {
        var account = "founder@corp.example"
        var password = "abcd efgh ijkl mnop"
        var rcptCode = 250
        var finalCode = 250
        var failAfterData = false
        var written: [String] = []
        var accepted: [String] = []
        private var replies: [(Int, String)] = []
        private var inData = false
        func open() async throws { replies = [(220, "smtp.fake ready")] }
        func write(_ text: String) async throws {
            written.append(text)
            if inData {
                inData = false
                if failAfterData { accepted.append(text); throw SMTPAdapterError.connection("reset") }
                if finalCode == 250 { accepted.append(text) }
                replies.append((finalCode, finalCode == 250 ? "2.0.0 OK id\(accepted.count)" : "4.3.0 try later"))
                return
            }
            if text.hasPrefix("EHLO") { replies.append((250, "smtp.fake AUTH PLAIN")) }
            else if text.hasPrefix("AUTH PLAIN ") {
                let ok = text.dropFirst(11).trimmingCharacters(in: .whitespacesAndNewlines) == SMTPAdapter.authPlain(user: account, password: password)
                replies.append(ok ? (235, "accepted") : (535, "5.7.8 bad credentials"))
            }
            else if text.hasPrefix("MAIL FROM") { replies.append((250, "ok")) }
            else if text.hasPrefix("RCPT TO") { replies.append((rcptCode, rcptCode == 250 ? "ok" : "5.1.1 no such user")) }
            else if text == "DATA\r\n" { inData = true; replies.append((354, "go ahead")) }
            else if text.hasPrefix("QUIT") { replies.append((221, "bye")) }
        }
        func readReply() async throws -> (code: Int, text: String) {
            guard !replies.isEmpty else { throw SMTPAdapterError.connection("no reply") }
            let r = replies.removeFirst(); return (r.0, r.1)
        }
        func close() {}
    }

    static func smtpTests(dir: URL, now: Date) async throws {
        let store = try AuthorityStore(url: dir.appendingPathComponent("s.sqlite"))
        try seed(store, now: now)
        let gw = AuthorityGateway(store: store)
        let fake = FakeSMTP()
        let smtp = SMTPAdapter(makeTransport: { fake })
        func act(_ id: String, body: String = "Hello there\n.hidden line") -> AuthorityProposedAction {
            let m = GmailGovernedMessage(to: "hello@new.example", subject: "A founder's note", body: body)
            return AuthorityProposedAction(id: id, projectID: "biz", principal: "founder@corp.example", capability: "email.send",
                                           target: m.to, payload: m.payload, disclosure: .connected, policyRevision: store.policyRevision)
        }

        try await smtp.verify(principal: "founder@corp.example", password: "abcd efgh ijkl mnop")
        require(fake.accepted.isEmpty, "account key verification sends no mail")
        do { try await smtp.verify(principal: "founder@corp.example", password: "wrong"); require(false, "bad key") }
        catch { require((error as? SMTPAdapterError) == .unauthorized, "wrong account key refused at registration") }

        let a = act("s-1")
        try gw.approve(a, approver: "owner")
        let receipt = try await gw.dispatch(a, actor: "stella") { try await smtp.send($0, password: fake.password) }
        require(receipt.hasPrefix("smtp:2.0.0 OK") && fake.accepted.count == 1, "SMTP send returns server receipt")
        require(fake.written.contains("MAIL FROM:<founder@corp.example>\r\n") && fake.written.contains("RCPT TO:<hello@new.example>\r\n"),
                "envelope sender is the approved principal, one recipient")
        require(fake.accepted[0].contains("From: founder@corp.example\r\n") && fake.accepted[0].contains("\r\n..hidden line\r\n.\r\n"),
                "From header is the principal and body is dot-stuffed")

        fake.password = "rotated"
        let b = act("s-2", body: "second")
        try gw.approve(b, approver: "owner")
        do { _ = try await gw.dispatch(b, actor: "stella") { try await smtp.send($0, password: "abcd efgh ijkl mnop") }; require(false, "auth") }
        catch { require(try store.journal("s-2")?.state == .failed && fake.accepted.count == 1, "revoked key: nothing sent, known failure") }

        fake.password = "abcd efgh ijkl mnop"
        fake.rcptCode = 550
        let c = act("s-3", body: "third")
        try gw.approve(c, approver: "owner")
        do { _ = try await gw.dispatch(c, actor: "stella") { try await smtp.send($0, password: fake.password) }; require(false, "rcpt") }
        catch { require(try store.journal("s-3")?.state == .failed, "recipient refused: known failure") }

        fake.rcptCode = 250
        fake.finalCode = 451
        let d = act("s-4", body: "fourth")
        try gw.approve(d, approver: "owner")
        do { _ = try await gw.dispatch(d, actor: "stella") { try await smtp.send($0, password: fake.password) }; require(false, "451") }
        catch { require(try store.journal("s-4")?.state == .failed && fake.accepted.count == 1, "explicit refusal of message: known failure") }

        fake.finalCode = 250
        fake.failAfterData = true
        let e = act("s-5", body: "fifth")
        try gw.approve(e, approver: "owner")
        do { _ = try await gw.dispatch(e, actor: "stella") { try await smtp.send($0, password: fake.password) }; require(false, "drop") }
        catch { require(try store.journal("s-5")?.state == .unknown, "connection lost after message: unknown outcome, never auto-resent") }
        require(blocked(try gw.evaluate(e), containing: "unknown outcome"), "unknown SMTP send blocks retry until reconciled")
    }

    static func grantTests(dir: URL, now: Date) throws {
        let store = try AuthorityStore(url: dir.appendingPathComponent("grant.sqlite"))
        var clockNow = now
        let gw = AuthorityGateway(store: store, clock: { clockNow })
        let grant = AuthorityGrant(id: "g1", subject: "plan-1", title: "Slug", workspace: "/Users/example/code/slug", modes: ["build", "evaluate"],
                                   operations: ["swift test", "swift build"], endHash: "e1", approvedBy: "owner", approvedAt: now,
                                   expiresAt: now.addingTimeInterval(8 * 3600), revokedAt: nil)
        let rev0 = store.policyRevision
        try store.put(grant, actor: "owner")
        require(store.policyRevision > rev0, "granting changes policy revision")
        func covered(_ ws: String = "/Users/example/code/slug", mode: String = "build", ops: [String] = ["swift test"], end: String = "e1") throws -> Bool {
            try gw.coveringGrant(subject: "plan-1", workspace: ws, mode: mode, operations: ops, endHash: end, payloadHash: "h", actor: "stella") != nil
        }
        require(try covered(), "routine build within the grant needs no new approval")
        require(try covered(mode: "evaluate"), "evaluation within the grant covered")
        require(try !covered("/Users/example/code/other"), "other workspace not covered")
        require(try !covered(ops: ["swift test", "git push"]), "ungranted command not covered")
        require(try !covered(end: "e2"), "changed end condition voids the grant")
        require(try !covered(mode: "deploy"), "deploy never covered by a build grant")
        clockNow = now.addingTimeInterval(9 * 3600)
        require(try !covered(), "expired grant not covered")
        clockNow = now
        var revoked = grant; revoked.revokedAt = now
        try store.put(revoked, actor: "owner")
        require(try !covered(), "revoked grant not covered")
        require(try store.auditEvents().contains { $0.subject == "grant:g1" && $0.decision == "used" }
                && store.auditEvents().contains { $0.subject == "grant:plan-1" && $0.decision == "not-covered" }, "grant use and refusal audited")
    }
}
