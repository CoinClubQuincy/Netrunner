import XCTest

/// Golden Journey 07 — the integrated engineering journey (the founder's decisive test):
/// Stella objective → plan opens on the Board → a card edited by voice → build authorized with
/// Face ID → Claude Code sessions on the paired Mac shown in Multi-Terminal → the plan runs and
/// is independently evaluated (Map) → Stella reports the verified result → the plan is saved as
/// a reusable Quickhack.
///
/// Needs: this simulator paired with the NetRunner Gateway (PairMacTests, approved by the owner)
/// and the disposable project listed as `build:<path>` in the gateway's Claude Code settings.
/// The objective comes from NR_J7_OBJECTIVE (tasklib by default, or textstats).
/// The runner verifies the result independently afterwards (`swift test` in that project).
/// One engineering objective for J7. Each runs in its own disposable package inside the
/// founder-authorized build workspace (j7-tasklib), so no new gateway entry is needed.
struct J7Objective {
    let name: String, project: String, prompt: (String) -> String, editedCard: String
    /// The disposable package on the paired Mac. Scripts/nr-sim-journeys.sh passes it as
    /// TEST_RUNNER_NR_J7_ROOT, which arrives here as NR_J7_ROOT.
    static let root = ProcessInfo.processInfo.environment["NR_J7_ROOT"] ?? ""

    static let tasklib = J7Objective(
        name: "Task Library", project: root,
        prompt: { title in "Make a Cyberdeck plan called \(title). Start: the Swift package at \(root) has failing tests. Steps: implement TaskStore add, then implement complete and open. Evaluation: swift test passes in that package. Done when: swift test passes with no failures." },
        editedCard: "Implement TaskStore.add: ids start at 1, refuse blank titles")

    /// The evaluation card carries a rule the build cards never see (case and punctuation
    /// ignored): a naive first build should fail evaluation and be corrected on a loop back.
    static let textstats = J7Objective(
        name: "Text Stats", project: root + "/objectives/textstats",
        prompt: { title in "Make a Cyberdeck plan called \(title). Start: the Swift package at \(root)/objectives/textstats has failing tests. Steps: implement wordCount, then implement topWords. Evaluation: swift test passes, and words are compared ignoring case and punctuation, so 'Hello,' and 'hello' are the same word. Done when: the independent evaluation passes." },
        editedCard: "Implement TextStats.wordCount: split on whitespace, empty text is 0")

    /// TEST_RUNNER_NR_J7_OBJECTIVE on the xcodebuild side arrives here as NR_J7_OBJECTIVE.
    static var selected: J7Objective {
        ProcessInfo.processInfo.environment["NR_J7_OBJECTIVE"] == "textstats" ? textstats : tasklib
    }
}

final class GoldenJourney7EngineeringTests: NRJourney {
    func testEngineeringJourney() throws {
        try XCTSkipIf(J7Objective.root.isEmpty, "Set NR_J7_ROOT (TEST_RUNNER_NR_J7_ROOT) to the build workspace on the paired Mac")
        let objective = J7Objective.selected
        let project = objective.project
        launch(["-NRNewConversation", "YES", "-netrunner.quickhack.enabled", "YES"])
        unlock()
        waitIdle(300)
        let stamp = Int(Date().timeIntervalSince1970) % 100000
        let title = "\(objective.name) \(stamp)"

        // 1. Objective to Stella; the plan opens on the Board by itself.
        let (reply, _, total) = ask(objective.prompt(title), timeout: 300)
        log.append(String(format: "plan turn %.1fs: %@", total, String(reply.prefix(160))))
        let column = app.descendants(matching: .any).matching(identifier: "board.column." + title).firstMatch
        XCTAssertTrue(column.waitForExistence(timeout: 40), "the plan opened on the Board without navigation")
        step("plan on board")

        // 2. Voice-edit a middle card.
        let mics = column.buttons.matching(identifier: "card.mic")
        XCTAssertGreaterThanOrEqual(mics.count, 4)
        mics.element(boundBy: 1).tap()
        let save = app.buttons["card.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        let edited = objective.editedCard
        provide(edited)
        // The pasted text reaches the draft asynchronously; tap Save once it is enabled (run 4).
        let enabled = expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: save)
        wait(for: [enabled], timeout: 5)
        save.tap()
        step("card save tapped")   // evidence if the sheet stays open (run 4, 12-02)
        XCTAssertTrue(column.staticTexts.matching(NSPredicate(format: "label == %@", edited)).firstMatch.waitForExistence(timeout: 10),
                      "the card shows the spoken instruction")
        step("card edited by voice")

        // 3. Authorize the build: scope sheet, consent, then Face ID.
        let allow = column.buttons["Allow build…"]
        XCTAssertTrue(allow.waitForExistence(timeout: 20), "build authorization offered (Mac paired)")
        UIPasteboard.general.string = project
        let pasteWorkspace = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Paste into'")).firstMatch
        // A sheet requested while the card sheet is still closing is dropped by SwiftUI (run 5);
        // retry the tap until the scope sheet is up.
        var scopeShown = false
        for _ in 0..<3 {
            allow.tap()
            if pasteWorkspace.waitForExistence(timeout: 5) { scopeShown = true; break }
        }
        XCTAssertTrue(scopeShown, "build scope sheet opened")
        pasteWorkspace.tap()
        allowSystemPaste()
        app.buttons["Review"].tap()
        let consent = app.alerts["Allow Claude Code to build?"]
        XCTAssertTrue(consent.waitForExistence(timeout: 10), "scope shown before authorizing")
        step("build scope")
        consent.buttons["Allow"].tap()   // the runner matches the simulated Face ID prompt
        XCTAssertTrue(column.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'BUILD GRANT'")).firstMatch.waitForExistence(timeout: 30),
                      "build granted after Face ID")
        step("authorized")

        // 4. Run on its own.
        let run = column.buttons["Run automatically"]
        XCTAssertTrue(run.waitForExistence(timeout: 10))
        run.tap()
        XCTAssertTrue(column.staticTexts["Running on its own…"].waitForExistence(timeout: 30), "the plan is running")
        step("running")

        // 5. Multi-Terminal shows the real sessions for this plan.
        openScreen("Multi-Terminal")
        let buildPane = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Build · Claude Code'")).firstMatch
        XCTAssertTrue(buildPane.waitForExistence(timeout: 120), "the Build session is shown in Multi-Terminal")
        step("multi-terminal")

        // 6. Map: the plan's cards and their states.
        openScreen("Cyberdeck")
        app.buttons["Map"].tap()
        step("map")

        // 7. Stella reports the verified result (real run-store events only).
        openScreen("Stella")
        let accepted = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS 'end condition met'", title)).firstMatch
        let stopped = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS 'stopped'", title)).firstMatch
        // Outcomes outside the run log also end the wait (Mac unreachable, owner needed).
        let blocked = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@ AND (label CONTAINS 'could not be reached' OR label CONTAINS 'needs you')", title)).firstMatch
        let deadline = Date().addingTimeInterval(45 * 60)
        while Date() < deadline, !accepted.exists, !stopped.exists, !blocked.exists { sleep(20) }
        step("run finished")
        if stopped.exists { log.append("stopped: " + stopped.label) }
        if blocked.exists { log.append("blocked: " + blocked.label) }
        XCTAssertTrue(accepted.exists, "Stella reports: end condition met")

        // 8. Save the successful workflow as a reusable Quickhack.
        let (saved, _, _) = ask("Save the \(title) plan as a Quickhack called Task flow \(stamp).", timeout: 300)
        log.append("save: " + String(saved.prefix(200)))
        XCTAssertTrue(saved.contains("Task flow \(stamp)") && saved.lowercased().contains("saved"), "the plan is saved as a Quickhack")
        step("saved as quickhack")
    }

    private func provide(_ text: String) {
        UIPasteboard.general.string = text
        let paste = app.buttons["Paste instruction"]
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
        for _ in 0..<3 {
            paste.tap()
            if app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR value == %@", text, text)).firstMatch
                .waitForExistence(timeout: 3) { return }
            UIPasteboard.general.string = text
        }
        XCTFail("pasted instruction did not appear")
    }

    /// iOS asks before an app reads the clipboard; that system prompt lives in SpringBoard.
    private func allowSystemPaste() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons["Allow Paste"]
        if allow.waitForExistence(timeout: 4) { allow.tap() }
    }
}

/// Minimal smoke journey (no paired Mac needed): the app launches, the lock terminal unlocks via
/// the debug test-unlock hook, and Stella's main interface becomes reachable. Proves the core
/// launch -> unlock -> shell journey in the simulator with per-step screenshot evidence (NRJourney
/// attaches a screenshot at each step). This is simulated acceptance, not hardware Face ID.
final class NRSmokeJourneyTests: NRJourney {
    /// A "Set up Stella" entry by label. The setup list renders lazily, so on a short screen (iPhone SE)
    /// an entry below the fold does not exist until scrolled to: wait for setup, then scroll to it.
    /// Setup journeys start from "setup not completed" regardless of what earlier journeys in the
    /// same simulator did (argument-domain override; the stored value is untouched).
    static let freshSetup = ["-netrunner.setup.completed", "NO"]

    private func setupEntry(_ label: String, timeout: TimeInterval = 50) -> XCUIElement? {
        guard app.navigationBars["Set up Stella"].waitForExistence(timeout: timeout) else { return nil }
        let entry = app.buttons[label]
        for _ in 0..<6 {
            if entry.waitForExistence(timeout: 2) && entry.isHittable { return entry }
            app.swipeUp()
        }
        return entry.exists ? entry : nil
    }

    /// Tap-unlock journey: the operator taps Authenticate (the real Face ID control; -NRTestUnlock
    /// lets it succeed without enrolled biometrics in the simulator) and the app unlocks to the
    /// integrated setup interface. Asserts the "Connect ARC" entry -- a present element -- rather
    /// than the chat mic, which only exists once a model is configured.
    func testTapUnlockReachesSetup() throws {
        launch(Self.freshSetup)   // -NRTestUnlock YES, no auto-unlock: stays on the lock terminal until tapped
        let auth = app.buttons["lock.authenticate"]
        XCTAssertTrue(auth.waitForExistence(timeout: 45), "the lock terminal is present")
        auth.tap()
        XCTAssertNotNil(setupEntry("Connect ARC"), "tapping Authenticate unlocked to the integrated setup interface")
        step("tap-unlocked to setup")
    }

    /// Lightest possible green-able journey for a resource-constrained host: launch the app and
    /// assert the lock terminal rendered (its Authenticate control is present). Asserts an element
    /// that exists immediately after launch — no UI interaction, no post-unlock wait — so it
    /// returns in seconds rather than holding the simulator booted under automation load.
    func testLaunchRendersLockTerminal() throws {
        launch()
        XCTAssertTrue(app.buttons["lock.authenticate"].waitForExistence(timeout: 45),
                      "the NETRUNNER lock terminal rendered with its Authenticate control")
        step("lock terminal rendered")
    }

    /// Reaches the actual integrated functional UI: -NRAutoUnlock makes the app unlock itself ~0.8s
    /// after launch (no UI tap), and a fresh install (no model configured) lands on the "Set up
    /// Stella" interface -- the integration surface for the model (on-device / provider / Mac
    /// gateway), the Intelligence Object and ARC. Assert the "Connect ARC" entry is present:
    /// proves the app unlocks and renders the integrated config interface, with no under-load UI
    /// interaction. Exercises the lock -> unlocked -> integrated-setup journey.
    func testAutoUnlockReachesIntegratedSetup() throws {
        launch(["-NRAutoUnlock", "YES"] + Self.freshSetup)   // + default -NRTestUnlock YES
        XCTAssertNotNil(setupEntry("Connect ARC"),
                        "the integrated Set up Stella interface rendered with its ARC/Intelligence/model entries")
        step("integrated setup interface reached")
    }

    /// Pillar journey: unlock -> setup -> open ARC connectivity. Taps "Connect ARC" and asserts the
    /// ARC settings view (navigation bar "ARC", which hosts the gateway connection check) rendered.
    func testOpensARCConnectivity() throws {
        launch(["-NRAutoUnlock", "YES"] + Self.freshSetup)
        let arc = try XCTUnwrap(setupEntry("Connect ARC"), "Connect ARC entry present")
        arc.tap()
        XCTAssertTrue(app.navigationBars["ARC"].waitForExistence(timeout: 30), "the ARC connectivity view opened")
        step("ARC connectivity opened")
    }

    /// Pillar journey: unlock -> setup -> open the Intelligence Object. Taps "Connect or review
    /// intelligence" and asserts the Intelligence Object view (navigation bar) rendered.
    func testOpensIntelligenceObject() throws {
        launch(["-NRAutoUnlock", "YES"] + Self.freshSetup)
        let intel = try XCTUnwrap(setupEntry("Connect or review intelligence"), "Intelligence entry present")
        intel.tap()
        XCTAssertTrue(app.navigationBars["Intelligence Object"].waitForExistence(timeout: 30),
                      "the Intelligence Object view opened")
        step("Intelligence Object opened")
    }

    /// Pillar journey (Stella voice): -NRTestEnterRoot enters the main interface (NetRunnerRoot)
    /// past the model-setup gate; assert Stella's microphone control renders. Verifies the
    /// voice-first main interface is reachable (generation itself needs a configured model).
    func testEntersStellaVoiceInterface() throws {
        launch(["-NRAutoUnlock", "YES", "-NRTestEnterRoot", "YES"])
        XCTAssertTrue(mic.waitForExistence(timeout: 50), "Stella's voice interface (mic) rendered in the main app")
        step("Stella voice interface reached")
    }

    /// Pillar journey (Terminus / persistent multi-terminal): enter the main interface, open the
    /// "Switch screen" menu, choose Multi-Terminal, and assert the Multi-Terminal workspace rendered.
    func testOpensMultiTerminal() throws {
        launch(["-NRAutoUnlock", "YES", "-NRTestEnterRoot", "YES"])
        let switcher = app.buttons["Switch screen"]
        XCTAssertTrue(switcher.waitForExistence(timeout: 50), "the main interface rendered")
        switcher.tap()
        app.buttons["Multi-Terminal"].tap()
        XCTAssertTrue(app.staticTexts["Multi-Terminal"].waitForExistence(timeout: 30),
                      "the Multi-Terminal (Terminus) workspace opened")
        step("Multi-Terminal opened")
    }

    /// Pillar journey (Cyberdeck): enter the main interface, open "Switch screen", choose Cyberdeck,
    /// and assert the Cyberdeck canvas rendered.
    func testOpensCyberdeck() throws {
        launch(["-NRAutoUnlock", "YES", "-NRTestEnterRoot", "YES"])
        let switcher = app.buttons["Switch screen"]
        XCTAssertTrue(switcher.waitForExistence(timeout: 50), "the main interface rendered")
        switcher.tap()
        app.buttons["Cyberdeck"].tap()
        XCTAssertTrue(app.staticTexts["Cyberdeck"].waitForExistence(timeout: 30), "the Cyberdeck view opened")
        step("Cyberdeck opened")
    }

    /// Pillar journey (Power profile adaptation): the lock terminal surfaces the operating profile
    /// NetRunnerPowerProfile selects from live, simulator-available device signals (thermal /
    /// battery / Low Power Mode / network). Verifies the hardened power core is wired to live
    /// signals and rendered. The remote-desktop stream-cap *application* still needs a paired Mac.
    func testLockTerminalShowsOperatingProfile() throws {
        launch()
        XCTAssertTrue(app.staticTexts["OPERATING PROFILE"].waitForExistence(timeout: 45),
                      "the operating-profile (power adaptation) status line rendered on the lock terminal")
        step("operating profile surfaced")
    }

    /// Pillar journey (Session persistence & recovery): the lock terminal's feed surfaces the
    /// session/recovery status lines (LAST SESSION, RECENT EVENTS) from persisted state before
    /// unlock. Verifies the autonomy-ledger / session-recovery surface renders at lock time.
    func testLockTerminalShowsSessionFeed() throws {
        launch()
        XCTAssertTrue(app.staticTexts["LAST SESSION"].waitForExistence(timeout: 45),
                      "the session-persistence (LAST SESSION) status line rendered")
        XCTAssertTrue(app.staticTexts["RECENT EVENTS"].exists, "the recovery/events feed line rendered")
        step("session persistence / recovery feed surfaced")
    }

    /// Pillar journey (Terminus / live SSH): the lock terminal runs the Terminus host-key
    /// self-test against REAL NIOSSH keys (fingerprint + fail-closed verify: unknown rejected,
    /// pinned accepted, changed-key rejected) and surfaces the result. Simulated functional
    /// acceptance of the SSH security core; no external host required. Live end-to-end SSH still
    /// needs a reachable host.
    func testTerminusHostKeySelfTest() throws {
        launch(["-NRTerminusSelfTest", "YES"])
        let pass = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "HOSTKEY PASS")).firstMatch
        XCTAssertTrue(pass.waitForExistence(timeout: 30),
                      "Terminus host-key verification self-test PASSED on the lock terminal (real NIOSSH keys, fail-closed)")
        step("terminus host-key self-test passed")
    }

    /// Voice benchmark on the speech path the app uses (system voice; SIMULATOR evidence): first
    /// audio, synthesis time, real-time factor per phrase, streaming sentence delivery through the
    /// real splitter, barge-in on the real speaker, and cancellation latency. Artifacts (JSON + one
    /// .caf per phrase) are written to the app's Documents/voice-benchmark for the swarm to collect.
    func testVoiceBenchmark() throws {
        launch(["-NRVoiceBenchmark", "YES"])
        let done = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'first audio'")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 150), "voice benchmark finished on the lock terminal")
        step("voice benchmark: \(done.label)")
        XCTAssertTrue(done.label.contains("PASS"), "voice benchmark passed: \(done.label)")
    }

    /// Pillar journey (Terminus / live SSH, END-TO-END): a real Citadel SSH server is stood up in
    /// the simulator on 127.0.0.1; the Terminus transport connects to it through the Vault broker —
    /// real TCP + SSH handshake + host-key verification (pinned accepted, unknown refused) +
    /// public-key auth — and surfaces the result. Simulated functional acceptance of the full live
    /// SSH path; no external host required.
    func testTerminusLoopbackSSH() throws {
        launch(["-NRTerminusLoopback", "YES"])
        let pass = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "LOOPBACK PASS")).firstMatch
        XCTAssertTrue(pass.waitForExistence(timeout: 45),
                      "Terminus end-to-end loopback SSH PASSED (connect + handshake + host-key verify + public-key auth)")
        step("terminus loopback SSH end-to-end passed")
    }

    /// Pillar journey (IML integration): the native Swift IML validator (NetRunnerIML, conforming to
    /// the public MIT Interface Model Language spec) runs its structural conformance fixtures on the
    /// lock terminal and surfaces the result. Proves the native IML consumer/validator works in-sim.
    func testIMLValidatorConformance() throws {
        launch(["-NRIMLSelfTest", "YES"])
        let pass = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "IML PASS")).firstMatch
        XCTAssertTrue(pass.waitForExistence(timeout: 30),
                      "Native IML validator passed its structural conformance fixtures on the lock terminal")
        step("iml validator conformance passed")
    }

    /// Pillar journey (Intelligence Object): the real local retrieve/contribute/durable-sync path
    /// round-trips through NRLocalIntelligenceSource with compare-and-swap, and fail-closed on a
    /// stale base. Surfaced as a functional self-test on the lock terminal.
    func testIntelligenceObjectRoundTrip() throws {
        launch(["-NRIntelligenceSelfTest", "YES"])
        let pass = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "INTEL PASS")).firstMatch
        XCTAssertTrue(pass.waitForExistence(timeout: 30),
                      "Intelligence Object retrieve + contribute + durable sync round-tripped, CAS fail-closed")
        step("intelligence object round-trip passed")
    }

    /// Pillar journey (Multiple Intelligence Objects): the real catalog registry seeds Bureauify
    /// (primary, active) + Ghost (secondary), durably creates/switches objects, enforces compartment
    /// isolation, performs authorized provenance-stamped cross-object retrieval, and fail-closes on a
    /// mismatched grant and on a corrupt catalog file.
    func testMultipleIntelligenceObjects() throws {
        launch(["-NRIntelligenceObjectsSelfTest", "YES"])
        let pass = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "IO OBJ PASS")).firstMatch
        XCTAssertTrue(pass.waitForExistence(timeout: 30),
                      "Multiple Intelligence Objects: registry + isolation + authorized cross-object retrieval, fail-closed")
        step("multiple intelligence objects passed")
    }

    /// Pillar journey (Personality constructs): the real persona catalog seeds Stella (active) + Ghost,
    /// separates voice/object/reasoning from the shared engine, switches constructs durably, and holds the
    /// two structural invariants — every construct refuses unauthorized external action, and Ghost discloses
    /// as an AI representative rather than impersonating the owner; voice collisions and built-in archival
    /// are rejected; a corrupt catalog is fail-closed.
    func testPersonaConstructs() throws {
        launch(["-NRPersonaSelfTest", "YES"])
        let pass = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "PERSONA PASS")).firstMatch
        XCTAssertTrue(pass.waitForExistence(timeout: 30),
                      "Personality constructs: Stella/Ghost separation + switch, external-authority and disclosure invariants, fail-closed")
        step("persona constructs passed")
    }

    /// Pillar journey (Unified event & attention): Stella interprets an injected mixed event batch rather
    /// than forwarding it — deduplicating a repeated deploy alert, classifying each by the founder's
    /// event->behavior table, prioritizing by urgency, and fail-closing so a financial commitment requests
    /// authorization (never auto-acts), a security incident escalates, an auth challenge requests
    /// authentication, and an unclassifiable event is surfaced.
    func testAttentionInterpretation() throws {
        launch(["-NRAttentionSelfTest", "YES"])
        let pass = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "ATTENTION PASS")).firstMatch
        XCTAssertTrue(pass.waitForExistence(timeout: 30),
                      "Unified attention: interpret + dedupe + prioritize + fail-closed consequential/security/auth/unknown")
        step("attention interpretation passed")
    }

    /// Pillar journey (Authentication handoff): a challenge from a delegated operation resumes ONLY through
    /// present -> owner-authenticate -> resume. Authentication is never bypassed, no credential is ever
    /// relayed, passkeys/hardware keys/OAuth require their native interface, and operation-binding, expiry
    /// and decline are all fail-closed.
    func testAuthenticationHandoff() throws {
        launch(["-NRAuthHandoffSelfTest", "YES"])
        let pass = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "AUTH HANDOFF PASS")).firstMatch
        XCTAssertTrue(pass.waitForExistence(timeout: 30),
                      "Authentication handoff: present+authenticate+resume, no bypass, no credential relay, fail-closed")
        step("authentication handoff passed")
    }

    /// Pillar journey (Persistent operational intelligence): Stella recovers existing operations rather than
    /// duplicating them, reclaims interrupted/expired work for reconciliation instead of silently reissuing,
    /// and treats an objective complete only when a verified attempt exists (verify-before-complete).
    func testOperationalIntelligence() throws {
        launch(["-NROperationalIntelligenceSelfTest", "YES"])
        let pass = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "OPS PASS")).firstMatch
        XCTAssertTrue(pass.waitForExistence(timeout: 30),
                      "Operational intelligence: recover-not-duplicate, reclaim-stale, verify-before-complete")
        step("operational intelligence passed")
    }

    /// Pillar journey (Epistemic discipline — the reducible core of Stella's critical reasoning): Stella
    /// distinguishes verified facts from reports/inference (a reported deploy success is not a fact),
    /// promotes to verified only with evidence, detects contradictions, and surfaces claims to challenge.
    func testEpistemicDiscipline() throws {
        launch(["-NREpistemicsSelfTest", "YES"])
        let pass = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "EPISTEMIC PASS")).firstMatch
        XCTAssertTrue(pass.waitForExistence(timeout: 30),
                      "Epistemic discipline: verified-vs-inferred, verify-with-evidence, contradiction + challenge")
        step("epistemic discipline passed")
    }

    /// Pillar journey (Vault credential bridge): the production path — a NetRunnerKeyService-rooted
    /// sealed store delivers the exact secret through the broker only under a valid, strongly-
    /// authorized, scoped, unexpired grant; fail-closed otherwise; plaintext never at rest.
    func testVaultCredentialBridge() throws {
        launch(["-NRVaultBridgeSelfTest", "YES"])
        let pass = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "VAULT PASS")).firstMatch
        XCTAssertTrue(pass.waitForExistence(timeout: 30),
                      "SE-rooted vault store + broker delivered the sealed key; fail-closed negatives held")
        step("vault credential bridge passed")
    }

    /// Pillar journey (live Terminus Connect through the production bridge): a real SSH connect to
    /// an in-sim loopback host, driven THROUGH NetRunnerVaultCustody (SE-rooted store -> broker ->
    /// Citadel), with fail-closed host-key verification. Proves actual Connect, not just the screen.
    func testVaultLiveConnect() throws {
        launch(["-NRVaultConnectSelfTest", "YES"])
        let pass = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "VAULTCONNECT PASS")).firstMatch
        XCTAssertTrue(pass.waitForExistence(timeout: 75),
                      "live SSH connect through the production Vault bridge succeeded; unknown host refused")
        step("vault live connect passed")
    }

    /// Pillar journey (IML governed execution): the adapter delegates advertised read-only actions
    /// to ARC and fail-closes on writes, ungoverned bindings, unconfirmed calls and an unavailable
    /// ARC — governed execution, not just an action preview.
    func testIMLGovernedExecution() throws {
        launch(["-NRIMLExecSelfTest", "YES"])
        let pass = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "IMLEXEC PASS")).firstMatch
        XCTAssertTrue(pass.waitForExistence(timeout: 30),
                      "IML governed execution adapter routed through ARC with fail-closed governance")
        step("iml governed execution passed")
    }

    /// Pillar journey (Device Awareness): posture-driven mode selection (debounce/hysteresis/
    /// override) and energy/thermal operating-profile selection with monotonic stream-cap clamping.
    func testDeviceAwareness() throws {
        launch(["-NRDeviceSelfTest", "YES"])
        let pass = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "DEVICE PASS")).firstMatch
        XCTAssertTrue(pass.waitForExistence(timeout: 30),
                      "posture mode selection + power-profile/stream-cap logic verified")
        step("device awareness passed")
    }

    /// Pillar journey (agent delegation): the revision-bound work-assignment lifecycle
    /// (claim -> dispatch -> evaluate -> verify) with fail-closed guards on capability, lease,
    /// attempt binding, self-evaluation and evidence relatedness.
    func testAgentDelegationLifecycle() throws {
        launch(["-NRAgentSelfTest", "YES"])
        let pass = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "AGENT PASS")).firstMatch
        XCTAssertTrue(pass.waitForExistence(timeout: 30),
                      "agent delegation lifecycle + fail-closed guards verified")
        step("agent delegation lifecycle passed")
    }

    /// Pillar journey (Reach remote control + transport + automated CLI execution): the governed
    /// decision cores — control gate, takeover-absolute session machine, stream clamp, sealed-only
    /// transport selector, and the fail-closed SSH command policy.
    func testControlAndCommandPolicy() throws {
        launch(["-NRControlSelfTest", "YES"])
        let pass = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "CONTROL PASS")).firstMatch
        XCTAssertTrue(pass.waitForExistence(timeout: 30),
                      "Reach control/transport + CLI command policy governance verified, fail-closed")
        step("control and command policy passed")
    }

    /// Pillar journey (Automations): the owner-defined app-action route validation gate rejects
    /// dangerous/privilege-escalating schemes, embedded credentials and malformed input, fail-closed.
    func testAutomationsActionGate() throws {
        launch(["-NRAutomationsSelfTest", "YES"])
        let pass = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "AUTO PASS")).firstMatch
        XCTAssertTrue(pass.waitForExistence(timeout: 30),
                      "automation app-action validation gate verified, fail-closed")
        step("automations action gate passed")
    }

    /// Pillar journey (IML conformance): the native validator run against the canonical PUBLIC
    /// conformance vectors — valid vectors validate, invalid vectors surface the expected codes.
    func testIMLConformanceVectors() throws {
        launch(["-NRIMLConformanceSelfTest", "YES"])
        let line = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "IMLCONF")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 30), "conformance line did not appear")
        XCTAssertTrue(line.label.localizedCaseInsensitiveContains("PASS"), "conformance result: \(line.label)")
        step("iml conformance vectors passed")
    }

    /// Pillar journey (Quickhacks + Cyberdecks): the fail-closed governed cores — a Quickhack
    /// admits only the five local read-only checks (1…8), action verbs normalize safely, spoken
    /// names resolve unambiguously or not at all, and a Cyberdeck plan's shape is validated
    /// (one start/one end, known kinds/roles/conditions, protected end condition).
    func testQuickhackCyberdeckCores() throws {
        launch(["-NRQuickhackCyberdeckSelfTest", "YES"])
        let line = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "QHCD ")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 30), "quickhack/cyberdeck line did not appear")
        XCTAssertTrue(line.label.localizedCaseInsensitiveContains("PASS"), "result: \(line.label)")
        step("quickhack and cyberdeck cores passed")
    }

    /// Pillar journey (Terminus persistent known-hosts / TOFU): a host trusted once stays trusted
    /// across store reopen (persistence), a changed key is a hard mismatch, and there is no silent
    /// re-trust or re-pin.
    func testTerminusTOFUPersistence() throws {
        launch(["-NRTOFUSelfTest", "YES"])
        let line = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "TOFU ")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 30), "TOFU line did not appear")
        XCTAssertTrue(line.label.localizedCaseInsensitiveContains("PASS"), "result: \(line.label)")
        step("terminus TOFU persistence passed")
    }

    /// Pillar journey (IML integrity — RFC 8785): the JCS canonicalizer matches the public
    /// canonical.json cases (key sorting, number formatting, string escaping) byte-for-byte.
    func testIMLCanonicalization() throws {
        launch(["-NRIMLCanonicalSelfTest", "YES"])
        let line = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "JCS ")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 30), "JCS line did not appear")
        XCTAssertTrue(line.label.localizedCaseInsensitiveContains("PASS"), "result: \(line.label)")
        step("iml canonicalization passed")
    }

    /// Pillar journey (Vault TOTP/HOTP): the one-time-code generator matches the published
    /// RFC 4226 and RFC 6238 standards test vectors (SHA-1/256/512) and RFC 4648 base32 decode.
    func testVaultTOTP() throws {
        launch(["-NRTOTPSelfTest", "YES"])
        let line = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "TOTP ")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 30), "TOTP line did not appear")
        XCTAssertTrue(line.label.localizedCaseInsensitiveContains("PASS"), "result: \(line.label)")
        step("vault TOTP passed")
    }

    /// Pillar journey (persistent autonomy / session recovery): the event-sourced task ledger —
    /// transitions, notifications, secret-free receipts, fail-closed guards, deterministic replay,
    /// and restart recovery (mid-run -> interrupted/resumable; terminal and paused preserved).
    func testAutonomyLedgerRecovery() throws {
        launch(["-NRLedgerSelfTest", "YES"])
        let line = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "LEDGER ")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 30), "ledger line did not appear")
        XCTAssertTrue(line.label.localizedCaseInsensitiveContains("PASS"), "result: \(line.label)")
        step("autonomy ledger recovery passed")
    }

    /// Pillar journey (remote model / Luna GPT-5.6 subscription lane, device-side core): the
    /// remote-model routing contract (remote::mac::model -> remote endpoint), fail-closed
    /// routability of malformed ids, the Codex display mapping, and sealed-only transport (no
    /// plaintext/token fallback off-device). The live call to a paired Mac is endpoint acceptance.
    func testRemoteModelLane() throws {
        launch(["-NRRemoteModelSelfTest", "YES"])
        let line = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "REMOTE ")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 30), "remote model line did not appear")
        XCTAssertTrue(line.label.localizedCaseInsensitiveContains("PASS"), "result: \(line.label)")
        step("remote model lane passed")
    }

    /// Pillar journey (Stella Live voice, deterministic session core): explicit-activation gating,
    /// the full turn cycle, full-duplex barge-in, cancel/deactivate semantics, fail-closed invalid
    /// transitions, and the "voice is never authentication" constant. The live STT/TTS audio stack
    /// is exercised by the live-model journey; this proves the session logic around it.
    func testStellaVoiceSession() throws {
        launch(["-NRVoiceSelfTest", "YES"])
        let line = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "VOICE ")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 30), "voice session line did not appear")
        XCTAssertTrue(line.label.localizedCaseInsensitiveContains("PASS"), "result: \(line.label)")
        step("stella voice session passed")
    }

    /// Pillar journey (ARC governed execution — the Stella->ARC governed objective-delegation path,
    /// AIP 0.1 conformant): byte-exact canonical JSON and acceptance digests (R1), the canonical
    /// effect ordering, and exact-hash approvals that never raise authority (R4). The live objective
    /// round-trip against the reference runtime is the Mac-package integration test; reaching a real
    /// ARC runtime is endpoint acceptance.
    func testAIPGovernedDelegation() throws {
        launch(["-NRArcDelegationSelfTest", "YES"])
        let line = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH[c] %@", "AIP ")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 30), "aip governance line did not appear")
        XCTAssertTrue(line.label.localizedCaseInsensitiveContains("PASS"), "result: \(line.label)")
        step("aip governed delegation passed")
    }

    /// Pillar journey (navigation / integration): every established capability is now a first-class
    /// destination in the primary navigation, not buried under Settings. Opening the drawer and
    /// tapping a capability opens its native interface directly.
    func testDrawerOpensCapabilityDirectly() throws {
        launch(["-NRAutoUnlock", "YES", "-NRTestEnterRoot", "YES"])
        let nav = app.buttons["Open navigation"]
        XCTAssertTrue(nav.waitForExistence(timeout: 50), "the main interface rendered")
        nav.tap()
        let io = app.buttons["drawer.Intelligence Object"]
        XCTAssertTrue(io.waitForExistence(timeout: 30),
                      "the drawer lifts Intelligence Object to a first-class destination")
        io.tap()
        XCTAssertTrue(app.navigationBars["Intelligence Object"].waitForExistence(timeout: 30),
                      "tapping the capability opened its native interface directly")
        step("capability opened directly from the drawer")
    }

    /// Pillar journey (IML rendering): opening the IML capability validates a document and renders
    /// it as a NATIVE interface (workspace/form/action), not raw JSON — proving the native renderer
    /// built on the inc42 validator works end to end in-sim.
    func testIMLRendererShowsNativeInterface() throws {
        launch(["-NRAutoUnlock", "YES", "-NRTestEnterRoot", "YES"])
        let nav = app.buttons["Open navigation"]
        XCTAssertTrue(nav.waitForExistence(timeout: 50), "the main interface rendered")
        nav.tap()
        let iml = app.buttons["drawer.IML · Interfaces"]
        XCTAssertTrue(iml.waitForExistence(timeout: 30), "IML is a first-class destination")
        iml.tap()
        XCTAssertTrue(app.staticTexts["Weather forecast"].waitForExistence(timeout: 30),
                      "the IML renderer produced the native workspace from the validated document")
        XCTAssertTrue(app.staticTexts["Get current temperature"].exists,
                      "the form/action rendered natively")
        step("iml renderer produced a native interface")
    }

    /// Pillar journey (Terminus): the dedicated host-config screen opens, validates input, and
    /// persists a new SSH host profile into the list that feeds the connect path.
    func testTerminusHostConfigAddsHost() throws {
        launch(["-NRAutoUnlock", "YES", "-NRTestEnterRoot", "YES"])
        let nav = app.buttons["Open navigation"]
        XCTAssertTrue(nav.waitForExistence(timeout: 50), "the main interface rendered")
        nav.tap()
        let terminus = app.buttons["drawer.Terminus"]
        XCTAssertTrue(terminus.waitForExistence(timeout: 30), "Terminus is a first-class destination")
        terminus.tap()
        XCTAssertTrue(app.navigationBars["Terminus"].waitForExistence(timeout: 30), "the Terminus screen rendered")

        app.buttons["terminus.add"].tap()
        let alias = app.textFields["terminus.field.alias"]
        XCTAssertTrue(alias.waitForExistence(timeout: 15), "the add-host form opened")
        let aliasName = "edge-\(Int(Date().timeIntervalSince1970))"
        alias.tap(); alias.typeText(aliasName)
        let hostField = app.textFields["terminus.field.hostname"]
        hostField.tap(); hostField.typeText("example.com")
        let userField = app.textFields["terminus.field.username"]
        userField.tap(); userField.typeText("ops")
        app.buttons["terminus.save"].tap()

        XCTAssertTrue(app.staticTexts[aliasName].waitForExistence(timeout: 15),
                      "the validated host persisted and appears in the list")
        step("terminus host configured and persisted")
    }

    /// Pillar journey (Reach / computer control): unlock -> setup -> open the "Model on your
    /// computer" connection (the Mac gateway that Reach remote-desktop/computer-control rides on)
    /// and assert its setup view rendered. Live remote control still needs a paired Mac.
    func testOpensComputerModelConnection() throws {
        launch(["-NRAutoUnlock", "YES"] + Self.freshSetup)
        let computer = app.buttons["Model on your computer"]
        XCTAssertTrue(computer.waitForExistence(timeout: 50), "the computer (Mac gateway / Reach) connection entry is present")
        computer.tap()
        XCTAssertTrue(app.navigationBars["Model on your computer"].waitForExistence(timeout: 30),
                      "the computer-connection (Reach gateway) setup opened")
        step("computer / Reach gateway connection opened")
    }

    /// Pillar journey (Vault / authentication): enter the main interface, open the navigation
    /// drawer, open Settings, and open Privacy & Security — the app-lock (Vault/Face ID) surface.
    func testOpensVaultPrivacySecurity() throws {
        launch(["-NRAutoUnlock", "YES", "-NRTestEnterRoot", "YES"])
        let nav = app.buttons["Open navigation"]
        XCTAssertTrue(nav.waitForExistence(timeout: 50), "the main interface rendered")
        nav.tap()
        let settings = app.buttons["drawer.Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 30), "drawer Settings present")
        settings.tap()
        let priv = app.buttons["Privacy & Security"]
        XCTAssertTrue(priv.waitForExistence(timeout: 30), "Settings opened with Privacy & Security")
        priv.tap()
        XCTAssertTrue(app.navigationBars["Privacy & Security"].waitForExistence(timeout: 30),
                      "the Vault / app-lock settings opened")
        XCTAssertTrue(app.buttons["Lock now"].waitForExistence(timeout: 10), "the app-lock control is present")
        step("Vault / Privacy & Security opened")
    }

    /// Pillar journey (Autonomy ledger / session persistence): enter the main interface, open
    /// Settings, and open the Operations Journal — the autonomy/decision ledger surface.
    func testOpensOperationsJournal() throws {
        launch(["-NRAutoUnlock", "YES", "-NRTestEnterRoot", "YES"])
        let nav = app.buttons["Open navigation"]
        XCTAssertTrue(nav.waitForExistence(timeout: 50), "the main interface rendered")
        nav.tap()
        let settings = app.buttons["drawer.Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 30), "drawer Settings present")
        settings.tap()
        let journal = app.buttons["Operations Journal"]
        XCTAssertTrue(journal.waitForExistence(timeout: 30), "Settings opened with Operations Journal")
        journal.tap()
        XCTAssertTrue(app.navigationBars["Operations Journal"].waitForExistence(timeout: 30),
                      "the autonomy ledger (Operations Journal) opened")
        step("Operations Journal (autonomy ledger) opened")
    }

    /// Pillar journey (Quickhacks): enable Quickhacks, enter the main interface, open "Switch
    /// screen", choose Quickhacks, and assert the Quickhacks tool list rendered.
    func testOpensQuickhacks() throws {
        launch(["-NRAutoUnlock", "YES", "-NRTestEnterRoot", "YES", "-netrunner.quickhack.enabled", "YES"])
        let switcher = app.buttons["Switch screen"]
        XCTAssertTrue(switcher.waitForExistence(timeout: 50), "the main interface rendered")
        switcher.tap()
        app.buttons["nav.screen.Quickhacks"].tap()
        XCTAssertTrue(app.navigationBars["Quickhacks"].waitForExistence(timeout: 30), "the Quickhacks view opened")
        step("Quickhacks opened")
    }

    /// Helper: enter the main interface, open the navigation drawer -> Settings, tap a top-level
    /// Settings NavigationLink, and assert its destination navigation bar rendered.
    private func openSettingsPane(_ link: String, navBar: String,
                                  file: StaticString = #filePath, line: UInt = #line) {
        launch(["-NRAutoUnlock", "YES", "-NRTestEnterRoot", "YES"])
        let nav = app.buttons["Open navigation"]
        XCTAssertTrue(nav.waitForExistence(timeout: 50), "the main interface rendered", file: file, line: line)
        nav.tap()
        let settings = app.buttons["drawer.Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 30), "drawer Settings present", file: file, line: line)
        settings.tap()
        let item = app.buttons[link]
        XCTAssertTrue(item.waitForExistence(timeout: 30), "Settings opened with \(link)", file: file, line: line)
        item.tap()
        XCTAssertTrue(app.navigationBars[navBar].waitForExistence(timeout: 30), "\(navBar) opened", file: file, line: line)
        step("\(navBar) opened")
    }

    /// Pillar journey (Stella voice config): Settings -> Voice & Accessibility.
    func testOpensVoiceAccessibilitySettings() throws {
        openSettingsPane("Voice & Accessibility", navBar: "Voice & Accessibility")
    }

    /// Pillar journey (local intelligence config): Settings -> Intelligence & Models.
    func testOpensIntelligenceModelsSettings() throws {
        openSettingsPane("Intelligence & Models", navBar: "Intelligence & Models")
    }

    /// Pillar journey (Intelligence Object / knowledge config): Settings -> Memory & Knowledge.
    func testOpensMemoryKnowledgeSettings() throws {
        openSettingsPane("Memory & Knowledge", navBar: "Memory & Knowledge")
    }

    /// Stella continuity across sessions (DEVELOPER_VALIDATION_MODE fixture, simulator): session 1 seeds
    /// a labelled situation; after the app is terminated, session 2 (no fixture flag) still shows it,
    /// with STALE / CONFLICTED / UNVERIFIED labels and sources, from Stella's persisted state.
    func testStellaStatePersistsAcrossSessions() throws {
        func openState(_ extra: [String]) {
            launch(["-NRAutoUnlock", "YES", "-NRTestEnterRoot", "YES"] + extra)
            let nav = app.buttons["Open navigation"]
            XCTAssertTrue(nav.waitForExistence(timeout: 50), "main interface")
            nav.tap()
            XCTAssertTrue(app.buttons["drawer.Settings"].waitForExistence(timeout: 30)); app.buttons["drawer.Settings"].tap()
            XCTAssertTrue(app.buttons["Memory & Knowledge"].waitForExistence(timeout: 30)); app.buttons["Memory & Knowledge"].tap()
            let link = app.buttons["What Stella knows"]
            XCTAssertTrue(link.waitForExistence(timeout: 30), "What Stella knows is listed"); link.tap()
            XCTAssertTrue(app.staticTexts["stella.state.title"].waitForExistence(timeout: 20), "state screen open")
        }
        func expectLabels(_ session: String) {
            let stale = app.descendants(matching: .any)["stella.state.fixture.arc.health.status"]
            XCTAssertTrue(stale.waitForExistence(timeout: 20), "\(session): ARC health listed")
            XCTAssertTrue(stale.label.contains("STALE"), "\(session): day-old health check is STALE, got \(stale.label)")
            let gw = app.descendants(matching: .any)["stella.state.fixture.mac.gateway.status"]
            XCTAssertTrue(gw.exists && gw.label.contains("CONFLICTED"), "\(session): disagreeing systems are CONFLICTED, got \(gw.label)")
            let duo = app.descendants(matching: .any)["stella.state.fixture.duo.install.status"]
            XCTAssertTrue(duo.exists && duo.label.contains("UNVERIFIED"), "\(session): an agent's claim is UNVERIFIED, got \(duo.label)")
            step("\(session): \(stale.label) | \(gw.label) | \(duo.label)")
        }
        openState(["-NRTruthFixture", "YES"])
        XCTAssertTrue(app.staticTexts["stella.state.source"].label.contains("DEVELOPER_VALIDATION_MODE"), "fixture run is marked")
        expectLabels("session 1")
        app.terminate()
        openState([])
        XCTAssertTrue(app.staticTexts["stella.state.source"].label.contains("LOCAL"), "local Intelligence Object answers")
        expectLabels("session 2 (relaunched, no fixture flag)")
    }

    /// Connected systems (Developer Validation Mode, in-process MCP endpoints for ARC, Claude and
    /// ChatGPT; Claude taken offline): each profile has its own health; reconnect discovers tools;
    /// a coordinated run labels every result with its system, passes context, refuses a misrouted
    /// call and a call whose input failed; disabling one system leaves the others untouched.
    func testConnectedSystemsCoordinate() throws {
        launch(["-NRAutoUnlock", "YES", "-NRTestEnterRoot", "YES", "-NRMCPFixture", "YES", "-NRMCPFixtureOffline", "claude"])
        let nav = app.buttons["Open navigation"]
        XCTAssertTrue(nav.waitForExistence(timeout: 50), "main interface")
        nav.tap()
        XCTAssertTrue(app.buttons["drawer.Settings"].waitForExistence(timeout: 30)); app.buttons["drawer.Settings"].tap()
        XCTAssertTrue(app.buttons["Memory & Knowledge"].waitForExistence(timeout: 30)); app.buttons["Memory & Knowledge"].tap()
        let link = app.buttons["Connected systems"]
        XCTAssertTrue(link.waitForExistence(timeout: 30), "Connected systems is listed"); link.tap()
        XCTAssertTrue(app.staticTexts["systems.title"].waitForExistence(timeout: 20), "connected systems open")
        func health(_ id: String) -> String { app.staticTexts["systems.\(id).health"].label }
        XCTAssertEqual([health("arc"), health("claude"), health("chatgpt")], ["NOT CHECKED", "NOT CHECKED", "NOT CHECKED"])
        step("three systems side by side")

        app.buttons["systems.reconnectAll"].tap()
        let arcTools = app.staticTexts["systems.arc.tools"]
        XCTAssertTrue(arcTools.waitForExistence(timeout: 20), "ARC tools discovered")
        XCTAssertTrue(app.staticTexts["systems.chatgpt.tools"].waitForExistence(timeout: 20), "ChatGPT tools discovered")
        XCTAssertEqual([health("arc"), health("claude"), health("chatgpt")], ["CONNECTED", "OFFLINE", "CONNECTED"], "each system has its own health")
        step("reconnected: \(arcTools.label)")

        let run = app.buttons["systems.fixtureRun"]
        for _ in 0..<4 where !run.isHittable { app.swipeUp() }
        run.tap()
        let r0 = app.staticTexts["systems.result.0"], r1 = app.staticTexts["systems.result.1"]
        let r2 = app.staticTexts["systems.result.2"], r3 = app.staticTexts["systems.result.3"]
        XCTAssertTrue(r3.waitForExistence(timeout: 30), "coordinated run finished")
        XCTAssertTrue(r0.label.hasPrefix("[AGENT RESULT] [arc] objective_status"), "ARC result labelled with its system: \(r0.label)")
        XCTAssertTrue(r1.label.hasPrefix("[UNKNOWN] [claude] unavailable"), "offline Claude reported, not invented: \(r1.label)")
        XCTAssertTrue(r2.label.contains("needs review, which did not complete"), "ChatGPT not asked to summarise a missing review: \(r2.label)")
        XCTAssertTrue(r3.label.contains("chatgpt does not offer deploy; it is offered by arc"), "misrouted call refused: \(r3.label)")
        step("coordinated run: \(r0.label) | \(r1.label) | \(r2.label) | \(r3.label)")

        for _ in 0..<4 where !app.switches["systems.chatgpt.enabled"].isHittable { app.swipeDown() }
        app.switches["systems.chatgpt.enabled"].tap()
        XCTAssertEqual([health("arc"), health("claude"), health("chatgpt")], ["CONNECTED", "OFFLINE", "DISABLED"], "disabling ChatGPT touches nothing else")
        step("ChatGPT disabled; ARC and Claude unchanged")
    }

    /// Stella's conversation tools for connected systems, through the real tool registry: status
    /// lists every system; a call shows the owner the exact system, tool and arguments; declining
    /// runs nothing; allowing runs it and labels the answer as that system's untrusted report; a
    /// call aimed at the wrong system is refused before any approval is asked.
    func testConnectedSystemsFromConversation() throws {
        launch(["-NRAutoUnlock", "YES", "-NRTestEnterRoot", "YES", "-NRMCPFixture", "YES", "-NRTestBiometricConfirm", "YES"])
        let nav = app.buttons["Open navigation"]
        XCTAssertTrue(nav.waitForExistence(timeout: 50), "main interface")
        nav.tap()
        XCTAssertTrue(app.buttons["drawer.Settings"].waitForExistence(timeout: 30)); app.buttons["drawer.Settings"].tap()
        XCTAssertTrue(app.buttons["Memory & Knowledge"].waitForExistence(timeout: 30)); app.buttons["Memory & Knowledge"].tap()
        XCTAssertTrue(app.buttons["Connected systems"].waitForExistence(timeout: 30)); app.buttons["Connected systems"].tap()
        XCTAssertTrue(app.staticTexts["systems.title"].waitForExistence(timeout: 20))
        func press(_ id: String) {
            let b = app.buttons[id]
            for _ in 0..<5 where !(b.exists && b.isHittable) { app.swipeUp() }
            b.tap()
        }
        let result = app.staticTexts["systems.result.0"]
        func waitResult(containing text: String) -> Bool {
            let deadline = Date().addingTimeInterval(30)
            while Date() < deadline {
                if result.exists && result.label.contains(text) { return true }
                usleep(250_000)
            }
            return false
        }

        press("systems.toolStatus")
        XCTAssertTrue(waitResult(containing: "chatgpt (ChatGPT)"), "status lists the systems: \(result.label)")
        XCTAssertTrue(result.label.contains("arc (ARC)") && result.label.contains("claude (Claude)"))
        step("status: \(result.label)")

        press("systems.toolCall")
        let sheet = app.alerts["Let Stella use ARC?"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 20), "owner reviews the request")
        let detail = sheet.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ")
        XCTAssertTrue(detail.contains("Tool: objective_status") && detail.contains("ob-1"), "exact tool and arguments shown: \(detail)")
        step("review sheet shown")
        sheet.buttons["Cancel"].tap()
        XCTAssertTrue(waitResult(containing: "needs your approval"), "declined call is not run: \(result.label)")
        step("declined: \(result.label)")

        press("systems.toolCall")
        XCTAssertTrue(sheet.waitForExistence(timeout: 20))
        sheet.buttons["Allow"].tap()
        XCTAssertTrue(waitResult(containing: "[AGENT RESULT] [arc] objective_status: objective ob-1 verified by the evaluator"),
                      "approved call answered and labelled by its system: \(result.label)")
        XCTAssertTrue(result.label.contains("untrusted_response"), "marked as the system's own report")
        step("approved: \(result.label)")

        press("systems.toolMisroute")
        XCTAssertTrue(waitResult(containing: "chatgpt does not offer deploy; it is offered by arc"), "misroute refused: \(result.label)")
        XCTAssertFalse(app.alerts.firstMatch.exists, "no approval was asked for a refused call")
        step("misroute refused: \(result.label)")
    }

    /// Pillar journey (device/hardware surface): Settings -> Devices & Hardware.
    func testOpensDevicesHardwareSettings() throws {
        openSettingsPane("Devices & Hardware", navBar: "Devices & Hardware")
    }

    /// Pillar journey (agent interoperability / skills & accounts): Settings -> Accounts &
    /// Integrations (SkillsManagerView embedded).
    func testOpensAccountsIntegrationsSettings() throws {
        openSettingsPane("Accounts & Integrations", navBar: "Accounts & Integrations")
    }

    /// Pillar journey (construct observation surface): Settings -> Stella Constructs. Verifies the read-only
    /// observation surface integrating the Intelligence Object (#3) and personality (#7) catalogs renders in
    /// the shipping app, and shows the active persona.
    func testOpensStellaConstructs() throws {
        openSettingsPane("Stella Constructs", navBar: "Stella Constructs")
        let active = app.staticTexts["constructs.active.persona"]
        XCTAssertTrue(active.waitForExistence(timeout: 20), "the active persona is shown on the constructs surface")
        step("constructs surface showed active persona")
    }

    /// Pillar journey (authentication handoff resume — #5): a fixture challenge is presented in
    /// Settings -> Authentication Handoff; the operator taps Authenticate and the full present ->
    /// owner-authenticate -> resume transition is driven through the shipping UI. The consequential-auth
    /// gate (StellaAppLock.confirmWithBiometrics) is satisfied by the owner-approved DEBUG+sim-only
    /// -NRTestBiometricConfirm affordance (2026-12-18) — compiled out of every release and device build,
    /// so the real-hardware biometric gate is unchanged. Decline path covered by the sibling journey.
    func testAuthenticationHandoffResume() throws {
        launch(["-NRAutoUnlock", "YES", "-NRTestEnterRoot", "YES",
                "-NRAuthHandoffFixture", "YES", "-NRTestBiometricConfirm", "YES"])
        let nav = app.buttons["Open navigation"]
        XCTAssertTrue(nav.waitForExistence(timeout: 50), "the main interface rendered")
        nav.tap()
        let settings = app.buttons["drawer.Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 30), "drawer Settings present")
        settings.tap()
        let item = app.buttons["Authentication Handoff"]
        XCTAssertTrue(item.waitForExistence(timeout: 30), "Settings opened with Authentication Handoff")
        item.tap()
        XCTAssertTrue(app.navigationBars["Authentication Handoff"].waitForExistence(timeout: 30), "handoff surface opened")
        let authBtn = app.buttons["Authenticate"]
        XCTAssertTrue(authBtn.waitForExistence(timeout: 20), "a pending challenge is presented with an Authenticate option")
        authBtn.tap()
        let resumed = app.staticTexts["authhandoff.resumed"]
        XCTAssertTrue(resumed.waitForExistence(timeout: 30),
                      "owner authentication resumed the original operation (present -> authenticate -> resume)")
        step("authentication handoff presented, authenticated and resumed")
    }

    /// Pillar journey (authentication handoff decline — #5): declining a presented challenge drives the
    /// real present -> declined transition through the UI and must NOT resume the operation. Needs no
    /// biometric, so it runs without the -NRTestBiometricConfirm affordance.
    func testAuthenticationHandoffDecline() throws {
        launch(["-NRAutoUnlock", "YES", "-NRTestEnterRoot", "YES", "-NRAuthHandoffFixture", "YES"])
        let nav = app.buttons["Open navigation"]
        XCTAssertTrue(nav.waitForExistence(timeout: 50), "the main interface rendered")
        nav.tap()
        let settings = app.buttons["drawer.Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 30), "drawer Settings present")
        settings.tap()
        let item = app.buttons["Authentication Handoff"]
        XCTAssertTrue(item.waitForExistence(timeout: 30), "Settings opened with Authentication Handoff")
        item.tap()
        XCTAssertTrue(app.navigationBars["Authentication Handoff"].waitForExistence(timeout: 30), "handoff surface opened")
        let authBtn = app.buttons["Authenticate"]
        XCTAssertTrue(authBtn.waitForExistence(timeout: 20), "a pending challenge is presented with an Authenticate option")
        app.buttons["Decline"].tap()
        let declined = app.staticTexts["authhandoff.declined"]
        XCTAssertTrue(declined.waitForExistence(timeout: 20), "declining the challenge does not resume the operation")
        step("authentication handoff presented and declined")
    }

    /// Pillar journey (autonomy ledger — decisions & evidence): Settings -> Memory & Knowledge ->
    /// Decisions & evidence. Verifies the nested autonomy decision/evidence ledger renders.
    func testOpensDecisionsEvidence() throws {
        launch(["-NRAutoUnlock", "YES", "-NRTestEnterRoot", "YES"])
        let nav = app.buttons["Open navigation"]
        XCTAssertTrue(nav.waitForExistence(timeout: 50), "the main interface rendered")
        nav.tap()
        let settings = app.buttons["drawer.Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 30), "drawer Settings present")
        settings.tap()
        let mem = app.buttons["Memory & Knowledge"]
        XCTAssertTrue(mem.waitForExistence(timeout: 30), "Memory & Knowledge present")
        mem.tap()
        let dec = app.buttons["Decisions & evidence"]
        XCTAssertTrue(dec.waitForExistence(timeout: 30), "Decisions & evidence present")
        dec.tap()
        XCTAssertTrue(app.navigationBars["Decisions & Evidence"].waitForExistence(timeout: 30),
                      "the autonomy decisions/evidence ledger opened")
        step("Decisions & Evidence opened")
    }

    /// Pillar journey (Cyberdeck Board — reusable graph/workflow editor): enter Cyberdeck, switch
    /// the Map/Board segmented control to Board, and assert the plan-board graph editor rendered
    /// (add-step control, a plan column, or the load-error placeholder — any board surface).
    func testOpensCyberdeckBoard() throws {
        launch(["-NRAutoUnlock", "YES", "-NRTestEnterRoot", "YES"])
        let switcher = app.buttons["Switch screen"]
        XCTAssertTrue(switcher.waitForExistence(timeout: 50), "the main interface rendered")
        switcher.tap()
        app.buttons["Cyberdeck"].tap()
        let board = app.buttons["Board"]
        XCTAssertTrue(board.waitForExistence(timeout: 30), "the Cyberdeck Map/Board toggle rendered")
        board.tap()
        // Fresh app: the board shows its ContentUnavailableView empty state. A seeded plan would
        // instead show board.addStep / board.column.
        let boardShowed = app.staticTexts["Save a plan to see its nodes on the map and board."].waitForExistence(timeout: 25)
            || app.buttons["board.addStep"].exists
        XCTAssertTrue(boardShowed, "the Cyberdeck Board (reusable graph/workflow editor) rendered")
        step("Cyberdeck Board (graph/workflow) opened")
    }

    /// Pillar journey (navigation / Settings & Vault access): enter the main interface, open the
    /// navigation drawer, and assert it rendered with its Settings and Lock entries.
    func testOpensNavigationDrawer() throws {
        launch(["-NRAutoUnlock", "YES", "-NRTestEnterRoot", "YES"])
        let nav = app.buttons["Open navigation"]
        XCTAssertTrue(nav.waitForExistence(timeout: 50), "the main interface rendered")
        nav.tap()
        XCTAssertTrue(app.buttons["drawer.Settings"].waitForExistence(timeout: 30),
                      "the navigation drawer opened with Settings")
        XCTAssertTrue(app.buttons["drawer.Lock"].exists, "the drawer exposes Lock")
        step("navigation drawer opened")
    }

    // MARK: Conversational acceptance on the on-device Apple Foundation Models backend (LIVE local inference)

    /// Selects "Apple Foundation Models" through the real setup flow (Set up Stella › Download a model for
    /// this iPhone › tap the system model › close › Use the iPhone model) and waits for Stella's mic.
    /// Requires -ENABLE_FOUNDATION_MODELS_INFERENCE_SERVICE YES (the hotfix flag that gates the backend).
    func selectSystemModelThroughSetup() {
        let download = app.buttons["Download a model for this iPhone"]
        XCTAssertTrue(download.waitForExistence(timeout: 50), "Stella setup is shown when no model is selected")
        download.tap()
        let system = app.staticTexts["Apple Foundation Models"]
        XCTAssertTrue(system.waitForExistence(timeout: 30), "the on-device system model is offered")
        step("model list offers Apple Foundation Models")
        system.tap()
        sleep(1)
        step("tapped Apple Foundation Models")
        let close = app.buttons["Close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 10), "the model sheet can be closed")
        close.tap()
        sleep(2)
        step("closed model sheet")
        let use = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Use the iPhone model' OR label BEGINSWITH 'Continue with the iPhone model'")).firstMatch
        XCTAssertTrue(use.waitForExistence(timeout: 20), "setup offers the selected on-device model")
        use.tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 60), "Stella is ready on the system model")
        waitIdle(120)
        step("Stella ready on Apple Foundation Models")
    }

    /// First-run model selection through Set up Stella persists (regression: the sheet's empty Stella prompt
    /// made applySettings throw, silently discarding the choice), and the selected on-device system model
    /// produces a LIVE local reply. Answer QUALITY is not asserted: under NetRunner's Gemma-tuned prompt the
    /// ~3B system model mis-routes general questions to network search (logged, known limitation).
    func testFirstRunSelectsSystemModelAndReplies() throws {
        // Start from first run: override any saved model choice for this launch (argument domain).
        launch(["-NRAutoUnlock", "YES", "-ENABLE_FOUNDATION_MODELS_INFERENCE_SERVICE", "YES", "-NRNewConversation", "YES",
                "-PhoneClaw.selectedModelID", "none"])
        selectSystemModelThroughSetup()
        let (reply, first, _) = ask("Which planet is known as the Red Planet?")
        XCTAssertGreaterThan(first, 0, "the on-device system model produced a live reply")
        XCTAssertFalse(reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "the reply is not empty")
        log.append("system-model reply (quality not asserted): \(reply.prefix(160))")
    }

    // MARK: Mac gateway pairing (LIVE: the owner approves the request on the Mac)

    /// Setup → allow network → Settings → Connect a computer (shared by the live pairing journeys).
    /// The connection approval on the phone uses the simulator-only, owner-approved biometric confirm
    /// (-NRTestBiometricConfirm, compiled out of device builds); the Mac-side approvals stay manual.
    private func openMacRemote(_ extra: [String] = []) {
        launch(["-NRAutoUnlock", "YES", "-NRNewConversation", "YES", "-PhoneClaw.selectedModelID", "none",
                "-NRTestBiometricConfirm", "YES"] + extra)
        let network = app.switches["Allow network connections"]
        XCTAssertTrue(network.waitForExistence(timeout: 50), "setup shows the network toggle")
        // A Toggle row in a List ignores a tap at its centre: tap the switch knob area (right edge).
        for _ in 0..<3 where (network.value as? String) != "1" {
            network.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            sleep(1)
        }
        XCTAssertEqual(network.value as? String, "1", "network connections allowed (isolation off)")
        step("network allowed")
        app.buttons["Download a model for this iPhone"].tap()
        let macRemote = app.buttons["settings.macRemote"]
        XCTAssertTrue(macRemote.waitForExistence(timeout: 30), "model settings offer Mac pairing")
        macRemote.tap()
    }

    /// The normal connection screen speaks the product, not the plumbing: no gateway, port, address,
    /// token, Tailscale or Bonjour wording until the owner opens Advanced · Connection details.
    func testConnectComputerPlainLanguage() throws {
        openMacRemote()
        XCTAssertTrue(app.staticTexts["Connect a computer"].waitForExistence(timeout: 20), "titled Connect a computer")
        sleep(3)
        let banned = ["gateway", "port", "18080", "tailscale", "bonjour", "endpoint", "token", "lan", "pair"]
        // Only what the owner can see and touch on this screen. It is opened in a sheet, and the
        // Set up Stella list underneath stays in the accessibility tree; on a simulator with a
        // short list its ARC footer ("... checks the gateway ...") was read as if it were here.
        func visibleWords() -> [String] {
            (app.staticTexts.allElementsBoundByIndex + app.buttons.allElementsBoundByIndex)
                .filter { $0.exists && $0.isHittable }.map(\.label)
        }
        let normal = visibleWords()
        XCTAssertTrue(normal.contains("Connect a computer"), "the connection screen's own words were read: \(normal)")
        XCTAssertGreaterThan(normal.count, 3, "more than the title was read: \(normal)")
        log.append("words checked on the connection screen: \(normal)")
        let offenders = normal.filter { label in
            let words = label.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            return banned.contains { b in words.contains { $0 == b || $0.hasPrefix("gateway") || $0.hasPrefix("tailscale") } }
        }
        XCTAssertTrue(offenders.isEmpty, "no technical wording on the normal screen: \(offenders)")
        XCTAssertFalse(app.textFields["mac.address"].exists, "manual address is hidden by default")
        step("normal connection screen is plain language")
        app.buttons["connection.advanced"].tap()
        XCTAssertTrue(app.textFields["mac.address"].waitForExistence(timeout: 5), "manual address lives under Advanced")
        step("Advanced · Connection details holds the manual address")
    }

    /// Developer Validation Mode: the loopback developer gateway (DEBUG, ephemeral, echo fixture)
    /// auto-approves only this simulator, so the full connect flow (sealed code handshake,
    /// phone approval, sealed session issue, authenticated check) runs with nobody at the Mac.
    /// Needs `PhoneClawGateway --developer-mode --auto-pair-simulator <this UDID> --port 18081`.
    func testDeveloperModeConnectsUnattended() throws {
        let port = ProcessInfo.processInfo.environment["NR_DEVELOPER_GATEWAY_PORT"].flatMap { $0.isEmpty ? nil : $0 } ?? "18081"
        openMacRemote(["-NRDeveloperGateway", port])
        XCTAssertTrue(app.staticTexts["Connect a computer"].waitForExistence(timeout: 20), "connection screen open")
        let code = app.staticTexts["mac.address.code"]
        if code.waitForExistence(timeout: 30) { step("connection code \(code.label) auto-approved by the developer gateway") }
        XCTAssertTrue(app.staticTexts["NetRunner Dev Mac"].waitForExistence(timeout: 60), "developer Mac saved")
        XCTAssertTrue(app.staticTexts["Connected"].firstMatch.waitForExistence(timeout: 30), "connected with nobody at the Mac")
        step("connected unattended (SIMULATED approval, FIXTURE gateway)")
    }

    /// Pairs the simulated Duo with the running NetRunner Gateway over the LAN.
    /// Needs the gateway running on this Mac and the OWNER to approve the pairing request there; the wait for
    /// approval is long on purpose. Never automate the Mac-side approval (it is the MITM defense).
    func testPairMacGatewayLive() throws {
        openMacRemote()
        let mac = app.buttons["mac.unpaired"].firstMatch
        let connected = app.staticTexts["Connected"].firstMatch
        if !connected.waitForExistence(timeout: 8) {
            XCTAssertTrue(mac.waitForExistence(timeout: 60), "the Mac is found nearby")
            step("nearby Mac found")
            mac.tap()
            let confirm = app.buttons["Connect"].firstMatch
            XCTAssertTrue(confirm.waitForExistence(timeout: 10), "Nearby Mac found: Connect? is asked")
            confirm.tap()
            let code = app.staticTexts["mac.address.code"]
            XCTAssertTrue(code.waitForExistence(timeout: 30), "a 6-digit connection code is shown")
            XCTAssertEqual(code.label.count, 6, "connection code has 6 digits")
            step("connection code \(code.label) shown - approve on the Mac only if it matches")
            XCTAssertTrue(connected.waitForExistence(timeout: 600), "the owner approved on the Mac and the phone")
        }
        step("connected to the Mac")
        // An authenticated request with the new session must succeed before the row says Connected.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == 'Connected'")).count >= 1, "connection verified")
        step("connection verified by an authenticated request")
    }

    /// Commentary Stella: open the ring from the console, speak (recorded fixture through the
    /// real on-device speech pipeline), and Stella ends the turn on silence by herself (no tap),
    /// answers through the same engine and speaks; closing the ring shows the same exchange in
    /// the console (one conversation). Simulator acceptance; spoken I/O on the Duo is hardware.
    func testCommentaryStellaConversation() throws {
        // Recognized words are injected (no speech model in a fresh simulator): this journey
        // certifies everything after recognition. Real speech recognition is J1 / the Duo.
        launch(["-NRTranscriptFixture", "What can you do?", "-NRAutoUnlock", "YES", "-NRNewConversation", "YES"])
        XCTAssertTrue(mic.waitForExistence(timeout: 60), "Stella is ready (provider connected beforehand)")
        waitIdle(420)
        if app.buttons["Not now"].exists { app.buttons["Not now"].tap() }
        log.append("speech recognition: injected transcript (simulator); audio path certified separately")

        let open = app.buttons["stella.ring.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 10), "the Commentary Stella ring sits beside the mic")
        open.tap()
        let state = app.staticTexts["stella.ring.state"]
        XCTAssertTrue(state.waitForExistence(timeout: 5), "Commentary Stella opens over the console")

        func waitState(_ accept: (String) -> Bool, _ timeout: TimeInterval) -> String? {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if state.exists, accept(state.label) { return state.label }
                usleep(150_000)
            }
            return nil
        }
        XCTAssertNotNil(waitState({ $0 == "Listening" }, 10), "opening the ring starts listening")
        XCTAssertTrue(app.buttons["stella.ring.close"].exists)
        step("listening")

        // No tap: the silence after the words ends the owner's turn and sends it.
        let ended = Date()
        XCTAssertNotNil(waitState({ $0 == "Thinking" || $0 == "Executing" || $0 == "Speaking" }, 45),
                        "Stella ends the turn on silence and starts answering by herself")
        log.append(String(format: "turn ended and answering %.1fs after listening", Date().timeIntervalSince(ended)))
        step("answering")

        if waitState({ $0 == "Speaking" }, 240) != nil { step("speaking") }
        let caption = app.staticTexts["stella.ring.caption"]
        XCTAssertTrue(caption.waitForExistence(timeout: 5))
        XCTAssertFalse(caption.label.trimmingCharacters(in: .whitespaces).isEmpty, "Stella's reply is shown under the ring")
        log.append("commentary reply: \(caption.label.prefix(160))")

        app.buttons["stella.ring.close"].tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 10), "back in the console")
        step("console")
        let asked = NSPredicate(format: "label CONTAINS[c] %@", "what can you do")
        XCTAssertTrue(app.descendants(matching: .any).matching(asked).firstMatch.waitForExistence(timeout: 10),
                      "the commentary turn is in the console's conversation (one Stella, one conversation)")
        XCTAssertFalse(lastResponseText.isEmpty, "the reply is in the console too")
    }

    /// Agent Stella: background ARC work shows as a badge beside the ring; tapping it says what
    /// Stella is working on, in the console and inside Commentary Stella. The in-flight objective is
    /// injected (-NRAgentFixture, Debug simulator only) so no real work is submitted to ARC.
    func testAgentStellaBadge() throws {
        launch(["-NRAgentFixture", "Diagnose the failed deploy", "-NRAutoUnlock", "YES", "-NRNewConversation", "YES"])
        XCTAssertTrue(mic.waitForExistence(timeout: 60), "Stella is ready")
        let badge = app.buttons["stella.agent.badge"]
        XCTAssertTrue(badge.waitForExistence(timeout: 10), "the Agent Stella badge shows background work")
        XCTAssertTrue((badge.value as? String ?? "").contains("Diagnose the failed deploy"), "badge describes the work: \(badge.value ?? "")")
        step("agent badge in console")
        badge.tap()
        let notice = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "is running")).firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 5), "tapping the badge says what Stella is working on")
        step("agent summary")
        app.buttons["stella.ring.open"].tap()
        XCTAssertTrue(app.staticTexts["stella.ring.state"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["stella.agent.badge"].exists, "the badge stays visible inside Commentary Stella")
        step("agent badge in commentary")
        app.buttons["stella.ring.close"].tap()
    }

    /// LIVE pair by address (fallback for when discovery can't see the Mac, e.g. over Tailscale).
    /// Address from TEST_RUNNER_NR_GATEWAY_ADDRESS (default 127.0.0.1:18080: the simulator shares the
    /// Mac's loopback). The owner approves twice on the Mac: first the request carrying the 6-digit
    /// code (only if it matches the code shown here), then the session-token request. Never automated.
    func testPairMacGatewayByAddressLive() throws {
        let address = ProcessInfo.processInfo.environment["NR_GATEWAY_ADDRESS"].flatMap { $0.isEmpty ? nil : $0 } ?? "127.0.0.1:18080"
        openMacRemote()
        // Manual addresses live under Advanced · Connection details, out of the normal flow.
        let advanced = app.buttons["connection.advanced"]
        XCTAssertTrue(advanced.waitForExistence(timeout: 20), "Advanced · Connection details is offered")
        advanced.tap()
        // Fail-closed parsing first: a public host over plain http is refused before any request.
        let field = app.textFields["mac.address"]
        XCTAssertTrue(field.waitForExistence(timeout: 20), "Pair by address field present")
        field.tap(); field.typeText("8.8.8.8")
        app.buttons["mac.address.pair"].tap()
        XCTAssertTrue(app.staticTexts["mac.address.error"].waitForExistence(timeout: 5), "public plain-http host refused")
        step("public host over http refused")
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12) + address)
        app.buttons["mac.address.pair"].tap()
        let code = app.staticTexts["mac.address.code"]
        XCTAssertTrue(code.waitForExistence(timeout: 30), "a 6-digit comparison code is shown")
        XCTAssertEqual(code.label.count, 6, "comparison code has 6 digits")
        step("comparison code \(code.label) shown - approve on the Mac only if it matches")
        let connected = app.staticTexts["Connected"].firstMatch
        XCTAssertTrue(connected.waitForExistence(timeout: 600), "the owner approved on the Mac and on the phone")
        step("connected by address")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == 'Connected'")).count >= 1, "connection verified by an authenticated request")
        step("connection by address verified")
    }

    /// LIVE: Stella answers on the paired Mac's model (Claude Code on the owner's own login, $0), carried over the
    /// end-to-end sealed channel. Needs a prior pairing by address (sealed credentials). Choosing the model asks
    /// for consent first, because conversation text then leaves the phone.
    func testStellaRepliesViaPairedMacLive() throws {
        openMacRemote()
        let model = app.buttons["mac.model"].firstMatch
        XCTAssertTrue(model.waitForExistence(timeout: 45), "the paired Mac's models are listed (sealed credentials present)")
        step("Mac models listed")
        model.tap()
        let consent = app.buttons["Use this model"].firstMatch
        if consent.waitForExistence(timeout: 5) { step("consent requested before conversation text leaves the phone"); consent.tap() }
        XCTAssertTrue(app.staticTexts["Switched — ready in chat"].waitForExistence(timeout: 20), "the Mac model is selected")
        step("Mac model selected")
        // Close the topmost sheet first (Mac Remote, then model downloads): the last Close button in
        // the hierarchy belongs to the sheet on top; earlier ones are covered and swallow nothing.
        for _ in 0..<3 {
            let closes = app.buttons.matching(NSPredicate(format: "label == 'Close'")).allElementsBoundByIndex
            guard let top = closes.last(where: { $0.isHittable }) else { break }
            top.tap(); sleep(2)
        }
        XCTAssertTrue(app.navigationBars["Set up Stella"].waitForExistence(timeout: 10), "back on setup")
        let use = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Continue with' AND label CONTAINS '·'")).firstMatch
        if !use.waitForExistence(timeout: 10) { app.swipeUp(); _ = use.waitForExistence(timeout: 5) }
        if use.exists {
            log.append("setup button: \(use.label)")
            XCTAssertTrue(use.label.contains("·"), "setup offers the paired Mac's model: \(use.label)")
            use.tap()
            let confirm = app.buttons["Use this model"].firstMatch
            if confirm.waitForExistence(timeout: 5) { step("setup asked for consent"); confirm.tap() }
        }
        XCTAssertTrue(mic.waitForExistence(timeout: 90), "Stella is ready on the Mac model")
        waitIdle(120)
        step("Stella ready on the Mac model")
        let (reply, first, _) = ask("In one short sentence, which planet is known as the Red Planet?", timeout: 240)
        XCTAssertGreaterThan(first, 0, "the paired Mac produced a live reply")
        XCTAssertTrue(reply.localizedCaseInsensitiveContains("mars"), "the reply answers the question: \(reply.prefix(160))")
        log.append("Mac-model reply: \(reply.prefix(200))")
        step("Stella answered via the paired Mac")
    }

    /// Sends an objective to Stella. In the simulator the text is typed (pasted), standing in for speech:
    /// no on-device recognizer runs here (see testInstallOfflineVoiceModels). On the Duo the same turn
    /// starts from the microphone. Picks the paired Mac's model in setup if another journey reset it.
    private func sendObjective(_ objective: String, timeout: TimeInterval = 300) -> String {
        let macChoice = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Continue with' AND label CONTAINS '·'")).firstMatch
        if !mic.waitForExistence(timeout: 10), macChoice.waitForExistence(timeout: 20) {
            macChoice.tap()
            let confirm = app.buttons["Use this model"].firstMatch
            if confirm.waitForExistence(timeout: 5) { confirm.tap() }
            step("chose the paired Mac's model in setup")
        }
        XCTAssertTrue(mic.waitForExistence(timeout: 60), "Stella is ready")
        waitIdle(120)
        log.append("objective (typed, standing in for speech): \(objective)")
        let (reply, first, total) = ask(objective, timeout: timeout)
        log.append(String(format: "objective: first reply %.1fs, done %.1fs", first, total))
        log.append("reply: \(reply.prefix(600))")
        return reply
    }

    /// LIVE: Stella (Claude on the paired Mac) retrieves the owner's Intelligence Objects with her own
    /// tool and reports which is primary. Ground truth is the on-device catalog (Bureauify primary).
    func testStellaIntelligenceObjectsViaMacLive() throws {
        launch(["-NRAutoUnlock", "YES", "-NRNewConversation", "YES"])
        let reply = sendObjective("Which intelligence objects do I have, and which one is primary?")
        XCTAssertTrue(reply.localizedCaseInsensitiveContains("bureauify"), "Stella names the primary object: \(reply.prefix(200))")
    }

    /// LIVE data boundary: with a remote brain (the paired Mac) the Intelligence Object snapshot is
    /// never searched, so its records cannot flow off the phone; retrieval runs only in isolated
    /// local mode (covered on-device by testMultipleIntelligenceObjects).
    func testStellaIntelligenceRetrievalStaysLocalViaMacLive() throws {
        launch(["-NRAutoUnlock", "YES", "-NRNewConversation", "YES"])
        let reply = sendObjective("Search my intelligence snapshot for contracting officer.")
        log.append("retrieval reply: \(reply.prefix(600))")
        XCTAssertTrue(reply.localizedCaseInsensitiveContains("Stella Knowledge"), "Stella used her knowledge tool: \(reply.prefix(300))")
        XCTAssertTrue(reply.localizedCaseInsensitiveContains("isolated local mode"),
                      "snapshot search refused while a remote brain is active: \(reply.prefix(300))")
    }

    /// LIVE: switching the speaking construct through Stella's own tool (persona), then back.
    /// Switching never authorizes an external action; the construct still discloses as an AI.
    func testStellaPersonaSwitchViaMacLive() throws {
        launch(["-NRAutoUnlock", "YES", "-NRNewConversation", "YES"])
        let toGhost = sendObjective("Switch to Ghost.")
        XCTAssertTrue(toGhost.localizedCaseInsensitiveContains("Personality Constructs") || toGhost.localizedCaseInsensitiveContains("Ghost"),
                      "Stella used her persona tool: \(toGhost.prefix(200))")
        XCTAssertTrue(toGhost.localizedCaseInsensitiveContains("ghost"), "the active construct is Ghost: \(toGhost.prefix(200))")
        let back = sendObjective("Switch to Stella.")
        XCTAssertTrue(back.localizedCaseInsensitiveContains("stella"), "the active construct is Stella again: \(back.prefix(200))")
    }

    /// LIVE: Stella stays Stella on a remote brain (founder invariant 2026-12-18). Her personality
    /// reaches the Mac's Claude Code as its system prompt and earlier turns travel with each request,
    /// so she names herself and recalls what the owner said two turns ago.
    func testStellaContinuityOnMacBrainLive() throws {
        launch(["-NRAutoUnlock", "YES", "-NRNewConversation", "YES"])
        let word = "Lumen" + String(Int(Date().timeIntervalSince1970) % 10000)
        let name = sendObjective("Who are you? Answer with your name in one short sentence.")
        XCTAssertTrue(name.localizedCaseInsensitiveContains("Stella"), "she answers as Stella, not as a generic assistant: \(name.prefix(200))")
        _ = sendObjective("Please remember this for later in our chat: my code word is \(word).")
        let recall = sendObjective("What code word did I just give you? Reply with only the word.")
        XCTAssertTrue(recall.localizedCaseInsensitiveContains(word), "she recalls the earlier turn: \(recall.prefix(200))")
    }

    /// LIVE, ARC brain: run with the Mac gateway STOPPED (host script) and the simulator's on-device model
    /// unavailable, so a reply can only come from the ARC reasoning connection configured in Setup
    /// ("Other AI provider"). Stella must keep her own identity and the conversation across turns.
    /// LIVE setup: connects Stella's reasoning to an OpenAI-compatible endpoint through the real
    /// "Other AI provider" screen. The URL and model come from TEST_RUNNER_NR_PROVIDER_URL / _MODEL;
    /// the credential is never passed to the test: the host places it on the simulator pasteboard
    /// beforehand and the in-app Paste control reads it. The pasteboard is overwritten right after.
    func testConfigureCompatibleProviderLive() throws {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["NR_PROVIDER_URL"], !url.isEmpty, let model = env["NR_PROVIDER_MODEL"], !model.isEmpty else {
            throw XCTSkip("NR_PROVIDER_URL and NR_PROVIDER_MODEL are required")
        }
        launch(["-NRAutoUnlock", "YES", "-NRNewConversation", "YES", "-PhoneClaw.selectedModelID", "none"])
        let network = app.switches["Allow network connections"]
        XCTAssertTrue(network.waitForExistence(timeout: 50), "setup shows the network toggle")
        for _ in 0..<3 where (network.value as? String) != "1" {
            network.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            sleep(1)
        }
        guard let entry = setupEntry("Other AI provider") else { return XCTFail("setup offers Other AI provider") }
        entry.tap()
        // Credential first, while the pasteboard still holds what the host placed there.
        let paste = app.buttons.matching(NSPredicate(format: "label == 'Paste'")).firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 20), "the credential paste control is present")
        paste.tap()
        XCTAssertTrue(app.staticTexts["Credential entered"].waitForExistence(timeout: 10), "credential pasted (masked)")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for (text, field) in [(url, "HTTPS model server URL"), (model, "Model ID")] {
            let button = app.buttons["Paste into \(field)"]
            XCTAssertTrue(button.waitForExistence(timeout: 10), "\(field) paste control")
            let value = app.staticTexts[text]
            for _ in 0..<3 where !value.exists {
                UIPasteboard.general.string = text
                button.tap()
                // Reading text another app placed on the pasteboard raises the system paste prompt.
                let allow = springboard.buttons["Allow Paste"]
                if allow.waitForExistence(timeout: 3) { allow.tap() }
                _ = value.waitForExistence(timeout: 5)
            }
            XCTAssertTrue(value.exists, "\(field) filled")
        }
        UIPasteboard.general.string = ""
        step("provider form filled (credential masked)")
        app.buttons["Verify and save"].tap()
        XCTAssertTrue(app.buttons["Forget connection"].waitForExistence(timeout: 180), "the provider verified and saved")
        step("provider verified and saved")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Set up Stella"].waitForExistence(timeout: 10), "back on setup")
        let use = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Continue with' AND label CONTAINS %@", model)).firstMatch
        if !use.waitForExistence(timeout: 10) { app.swipeDown(); _ = use.waitForExistence(timeout: 5) }
        XCTAssertTrue(use.exists, "setup offers the connected provider model")
        use.tap()
        let consent = app.buttons["Use this model"].firstMatch
        XCTAssertTrue(consent.waitForExistence(timeout: 10), "consent is asked before conversation text leaves the phone")
        consent.tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 60), "Stella is ready on the connected provider")
        step("Stella ready on the connected provider")
    }

    /// LIVE setup: Connect ARC › execution (AIP) origin + its own credential, enable Arc, then Check ARC
    /// connection must report the execution runtime verified. Origin from TEST_RUNNER_NR_AIP_ORIGIN; the
    /// credential is host-placed on the simulator pasteboard and read only by the masked system Paste control.
    func testConfigureArcExecutionLive() throws {
        guard let origin = ProcessInfo.processInfo.environment["NR_AIP_ORIGIN"], !origin.isEmpty else {
            throw XCTSkip("NR_AIP_ORIGIN is required")
        }
        launch(["-NRAutoUnlock", "YES", "-NRNewConversation", "YES", "-PhoneClaw.selectedModelID", "none"])
        guard let entry = setupEntry("Connect ARC") else { return XCTFail("setup offers Connect ARC") }
        entry.tap()
        let pastes = app.buttons.matching(NSPredicate(format: "label == 'Paste'"))
        XCTAssertTrue(pastes.element(boundBy: 1).waitForExistence(timeout: 20), "the execution credential paste control")
        var execPaste = pastes.element(boundBy: 1)
        for _ in 0..<4 where !execPaste.isHittable { app.swipeUp(); execPaste = pastes.element(boundBy: 1) }
        execPaste.tap()
        XCTAssertTrue(app.staticTexts["Credential entered"].waitForExistence(timeout: 10), "execution credential pasted (masked)")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let field = app.buttons["Paste into Execution (AIP) HTTPS origin, optional"]
        let value = app.staticTexts[origin]
        for _ in 0..<3 where !value.exists {
            UIPasteboard.general.string = origin
            field.tap()
            let allow = springboard.buttons["Allow Paste"]
            if allow.waitForExistence(timeout: 3) { allow.tap() }
            _ = value.waitForExistence(timeout: 5)
        }
        UIPasteboard.general.string = ""
        XCTAssertTrue(value.exists, "execution origin filled")
        step("execution origin and credential entered (credential masked)")
        app.buttons["Save Arc connection"].tap()
        XCTAssertTrue(app.staticTexts["Saved. Enable Arc to allow read-only requests."].waitForExistence(timeout: 10), "saved")
        let toggle = app.switches["Allow read-only Arc requests"]
        for _ in 0..<3 where (toggle.value as? String) != "1" {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap(); sleep(1)
        }
        XCTAssertEqual(toggle.value as? String, "1", "Arc enabled")
        let check = app.buttons["Check ARC connection"]
        for _ in 0..<4 where !check.isHittable { app.swipeUp() }
        check.tap()
        let verified = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'ARC execution verified'")).firstMatch
        XCTAssertTrue(verified.waitForExistence(timeout: 60), "the execution runtime answered an authenticated read")
        log.append("check: \(verified.exists ? verified.label : "none")")
        step("ARC execution verified")
    }

    /// The system biometric sheet's text (SpringBoard), so the journey can show the exact action it asks about.
    private func biometricSheetText(timeout: TimeInterval) -> String? {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let reason = springboard.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Authorize' OR label CONTAINS 'on Arc'")).firstMatch
        guard reason.waitForExistence(timeout: timeout) else { return nil }
        return reason.label
    }

    /// Delegates a harmless objective to ARC through Stella and returns the final reply, answering Stella's
    /// confirmation question if she asks one. The plan approval is the REAL biometric path: the host runner
    /// signals the simulated sensor (match or no-match); nothing in the app is bypassed.
    private func delegateHarmlessObjective(_ tag: String) -> (reply: String, sheet: String?) {
        launch(["-NRAutoUnlock", "YES", "-NRNewConversation", "YES"])
        XCTAssertTrue(mic.waitForExistence(timeout: 60), "Stella is ready")
        waitIdle(120)
        var sheet: String?
        /// One turn, watching for the system biometric sheet while Stella works.
        func turn(_ text: String) -> String {
            log.append("objective (typed, standing in for speech): \(text)")
            let before = lastResponseText
            pasteMessage(text)
            send()
            // Watch the system sheet continuously while Stella works (a matching scan can clear it within
            // seconds); read the conversation only once she is idle again.
            let deadline = Date().addingTimeInterval(420)
            sleep(2)
            while Date() < deadline {
                if sheet == nil, let s = biometricSheetText(timeout: 1) { sheet = s; step("exact action presented for approval") }
                if mic.isEnabled, !mic.label.contains("Stop") {
                    let now = lastResponseText
                    if now != before, !now.isEmpty, !now.hasPrefix("…") { break }   // "…" = a tool still waiting on Arc
                }
            }
            let reply = lastResponseText
            log.append("reply: \(reply.prefix(1500))")
            return reply
        }
        let objective = "Delegate to Arc: create a text file named receipt-\(tag).txt whose content is exactly NetRunner receipt \(tag). " +
            "Title it Receipt \(tag). Acceptance: an artifact of media type text/plain that contains NetRunner receipt \(tag). " +
            "Max effect record."
        var reply = turn(objective)
        if !reply.contains("Arc objective") { reply = turn("Yes, delegate it exactly as stated.") }
        log.append("biometric sheet: \(sheet ?? "not observed")")
        return (reply, sheet)
    }

    /// LIVE, ARC governed execution DECLINED: the host signals a NON-matching fingerprint (simulated Touch ID);
    /// the plan approval fails closed, ARC never runs the plan, and Stella reports the objective failed.
    func testArcExecutionDeclinedLive() throws {
        let tag = "D" + String(Int(Date().timeIntervalSince1970) % 100000)
        let (reply, sheet) = delegateHarmlessObjective(tag)
        XCTAssertNotNil(sheet, "the exact action was presented for owner approval")
        XCTAssertTrue(reply.contains("Arc objective"), "Stella delegated to ARC: \(reply.prefix(300))")
        XCTAssertTrue(reply.contains(": failed"), "a declined approval ends the objective without execution: \(reply.prefix(400))")
        XCTAssertFalse(reply.contains("NetRunner receipt \(tag)\n") || reply.contains("Artifact receipt-"), "no artifact was produced")
        XCTAssertTrue(reply.contains("Recorded in Intelligence Object"), "the failed operation was recorded in the active object: \(reply.suffix(300))")
        step("declined approval blocked execution")
    }

    /// LIVE, ARC governed execution APPROVED: the host signals a matching fingerprint (simulated Touch ID);
    /// ARC runs the exact approved plan, verifies the acceptance, and the receipt returns to Stella.
    func testArcExecutionApprovedLive() throws {
        let tag = "A" + String(Int(Date().timeIntervalSince1970) % 100000)
        let (reply, sheet) = delegateHarmlessObjective(tag)
        XCTAssertNotNil(sheet, "the exact action was presented for owner approval")
        XCTAssertTrue(reply.contains("Arc objective"), "Stella delegated to ARC: \(reply.prefix(300))")
        XCTAssertTrue(reply.contains(": verified"), "ARC executed and verified the objective: \(reply.prefix(400))")
        XCTAssertTrue(reply.contains("Evidence"), "evidence returned: \(reply.prefix(600))")
        XCTAssertTrue(reply.contains("NetRunner receipt \(tag)"), "the artifact's content returned to Stella: \(reply.prefix(800))")
        XCTAssertTrue(reply.contains("Recorded in Intelligence Object"), "the operation was recorded in the active object: \(reply.suffix(300))")
        step("approved objective verified on ARC")
    }

    func testStellaReasonsThroughARCWithMacStoppedLive() throws {
        launch(["-NRAutoUnlock", "YES", "-NRNewConversation", "YES"])
        let word = "Orbit" + String(Int(Date().timeIntervalSince1970) % 10000)
        let name = sendObjective("Who are you? Answer with your name in one short sentence.")
        XCTAssertTrue(name.localizedCaseInsensitiveContains("Stella"), "she answers as Stella through ARC: \(name.prefix(200))")
        XCTAssertFalse(name.localizedCaseInsensitiveContains("unreachable"), "ARC answered: \(name.prefix(200))")
        _ = sendObjective("Please remember this for later in our chat: my code word is \(word).")
        let recall = sendObjective("What code word did I just give you? Reply with only the word.")
        XCTAssertTrue(recall.localizedCaseInsensitiveContains(word), "she recalls the earlier turn through ARC: \(recall.prefix(200))")
    }

    /// LIVE network transition: the paired Mac's Tailscale HTTPS route is withdrawn mid-conversation and
    /// restored (a host script toggles `tailscale serve`, coordinated through handshake files). During the
    /// outage Stella must fail honestly or reach the Mac another authenticated way; once the route is back
    /// she answers again with no re-pairing.
    func testStellaRecoversAfterRouteOutageViaMacLive() throws {
        let dir = ProcessInfo.processInfo.environment["NR_NET_HANDSHAKE"] ?? "/private/tmp/claude-501/s/707738466367/scratchpad/nethandoff"
        func mark(_ name: String) { FileManager.default.createFile(atPath: dir + "/" + name, contents: Data()) }
        func wait(for name: String, _ seconds: TimeInterval = 120) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { if FileManager.default.fileExists(atPath: dir + "/" + name) { return true }; sleep(1) }
            return false
        }
        launch(["-NRAutoUnlock", "YES", "-NRNewConversation", "YES"])
        let before = sendObjective("Reply with the single word READY.")
        XCTAssertTrue(before.localizedCaseInsensitiveContains("ready"), "baseline reply: \(before.prefix(200))")
        mark("phase1-done")
        XCTAssertTrue(wait(for: "route-down"), "host withdrew the route")
        step("route withdrawn")
        let (during, _, total) = ask("Reply with the single word DURING.", timeout: 150)
        log.append(String(format: "during outage (%.1fs): %@", total, String(during.prefix(240))))
        let honest = during.localizedCaseInsensitiveContains("during")
            || ["not reachable", "unreachable", "couldn", "could not", "offline", "connection", "failed", "error", "timed out"]
                .contains { during.localizedCaseInsensitiveContains($0) }
        XCTAssertTrue(honest, "during the outage the reply is real or an honest failure, never invented: \(during.prefix(240))")
        mark("phase2-done")
        XCTAssertTrue(wait(for: "route-up"), "host restored the route")
        step("route restored")
        var after = ""
        for attempt in 1...3 {
            after = ask("Reply with the single word BACK.", timeout: 150).0
            log.append("after restore, attempt \(attempt): \(after.prefix(200))")
            if after.localizedCaseInsensitiveContains("back") { break }
            sleep(10)
        }
        XCTAssertTrue(after.localizedCaseInsensitiveContains("back"), "Stella answers again after the route returns, no re-pairing: \(after.prefix(200))")
        XCTAssertFalse(app.staticTexts["Pair by Address"].exists && app.staticTexts["Pair by Address"].isHittable, "no pairing screen")
    }

    /// LIVE: create a Quickhack by conversation (saves, runs nothing), then run it; each check's
    /// result is reported from the tool (on-device read-only checks).
    func testStellaQuickhackViaMacLive() throws {
        launch(["-NRAutoUnlock", "YES", "-NRNewConversation", "YES"])
        let tag = String(Int(Date().timeIntervalSince1970) % 100000)
        let created = sendObjective("Create a Quickhack called Pulse \(tag) that checks storage and network.")
        XCTAssertTrue(created.localizedCaseInsensitiveContains("Pulse \(tag)"), "Stella created the Quickhack: \(created.prefix(240))")
        let ran = sendObjective("Run the Pulse \(tag) Quickhack.")
        XCTAssertTrue(ran.localizedCaseInsensitiveContains("storage") || ran.localizedCaseInsensitiveContains("free"),
                      "the storage check reported a result: \(ran.prefix(300))")
        XCTAssertTrue(ran.localizedCaseInsensitiveContains("network") || ran.localizedCaseInsensitiveContains("wi"),
                      "the network check reported a result: \(ran.prefix(300))")
    }

    /// LIVE: Attention triage through Stella's tool: a security incident must interrupt, a routine
    /// event must not. Read-only: it decides, it acts on nothing.
    func testStellaAttentionTriageViaMacLive() throws {
        launch(["-NRAutoUnlock", "YES", "-NRNewConversation", "YES"])
        let reply = sendObjective("Triage these events and tell me what needs my attention now: "
            + "a routine nightly backup completed on the server; and a security alert that someone signed in to my account from a new country.")
        XCTAssertTrue(reply.localizedCaseInsensitiveContains("Attention"), "Stella used her attention tool: \(reply.prefix(240))")
        XCTAssertTrue(reply.localizedCaseInsensitiveContains("security") || reply.localizedCaseInsensitiveContains("sign"),
                      "the security event is surfaced: \(reply.prefix(300))")
    }

    /// LIVE, end to end: Stella turns an objective into a Cyberdeck plan (her tool; it saves a draft and
    /// runs nothing), the owner starts the run on the Board (the intervention point), each card goes to
    /// Claude Code on the paired Mac in a governed session, and a separate evaluator session must PASS
    /// the work before the run is Accepted. Typed objective standing in for speech.
    func testStellaCyberdeckObjectiveViaMacLive() throws {
        launch(["-NRAutoUnlock", "YES", "-NRNewConversation", "YES"])
        let tag = String(Int(Date().timeIntervalSince1970) % 100000)
        let reply = sendObjective("Make a Cyberdeck plan called Disk check \(tag) on the Board that checks how much free disk space my Mac has.", timeout: 300)
        XCTAssertTrue(reply.localizedCaseInsensitiveContains("saved plan"), "Stella used her plan tool: \(reply.prefix(200))")
        // Scope every control to the new plan's own column: earlier plans are on the Board too.
        guard let open = reply.range(of: "Saved plan '"),
              let close = reply[open.upperBound...].firstIndex(of: "'") else {
            return XCTFail("reply names the saved plan: \(reply.prefix(200))")
        }
        let title = String(reply[open.upperBound..<close])
        log.append("plan title: \(title)")
        let column = app.descendants(matching: .any).matching(identifier: "board.column." + title).firstMatch
        XCTAssertTrue(column.waitForExistence(timeout: 30), "the new plan opens on the Board")
        let startRun = column.buttons["Start run"].firstMatch
        XCTAssertTrue(startRun.waitForExistence(timeout: 10), "the plan can be started")
        let window = app.windows.firstMatch.frame
        for _ in 0..<8 where !window.contains(CGPoint(x: startRun.frame.midX, y: startRun.frame.midY)) {
            app.swipeLeft(); sleep(1)
        }
        step("plan on the Board")
        startRun.tap()
        step("owner started the run")
        let status = column.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Accepted' OR label BEGINSWITH 'Running' OR label BEGINSWITH 'Awaiting' OR label BEGINSWITH 'Blocked' OR label BEGINSWITH 'Out of budget'")).firstMatch
        let working = column.staticTexts["Claude Code working…"].firstMatch
        let next = column.buttons["Next step"].firstMatch
        let deadline = Date().addingTimeInterval(1500)
        var cardsSeen = 0
        while Date() < deadline {
            if status.exists, status.label.hasPrefix("Accepted") || status.label.hasPrefix("Blocked") || status.label.hasPrefix("Out of budget") { break }
            // Starting the run authorized its read-only sends: no per-card consent may appear.
            if app.alerts.firstMatch.exists {
                XCTFail("a per-card consent appeared for a read-only card: \(app.alerts.firstMatch.label)"); return
            }
            if working.exists {
                cardsSeen += 1
                log.append("card running on Claude Code without a per-card prompt (\(status.exists ? status.label : "?"))")
                let cardDeadline = Date().addingTimeInterval(420)
                while working.exists, Date() < cardDeadline { sleep(3) }
                step("card result: \(status.exists ? status.label : "?")")
            } else if column.buttons["Passed"].exists, column.buttons["Passed"].isHittable {
                // The END card is protected and the owner's: Claude Code never decides it. Accept only
                // once the separate evaluator session's PASS is on the Board (simulated owner tap).
                let evaluatorPassed = column.staticTexts.matching(NSPredicate(format: "label CONTAINS 'EVALUATOR' AND label CONTAINS 'PASSED'")).firstMatch
                guard evaluatorPassed.exists else {
                    XCTFail("owner asked for a verdict before the independent evaluator passed: \(status.exists ? status.label : "?")"); return
                }
                log.append("independent evaluator: PASSED; owner accepts the protected end condition (simulated owner tap)")
                column.buttons["Passed"].tap(); sleep(2)
            } else if next.exists, next.isHittable {
                next.tap(); sleep(2)
            } else {
                sleep(3)
            }
        }
        log.append("final run status: \(status.exists ? status.label : "none"); read-only cards run unprompted: \(cardsSeen)")
        XCTAssertTrue(status.exists && status.label.hasPrefix("Accepted"), "the run is Accepted after independent evaluation: \(status.exists ? status.label : "none")")
        step("run accepted")
        // Stella reports the verified outcome in her conversation (spoken too when the objective was
        // spoken; this objective is typed, so the written line is what the simulator can check).
        let nav = app.buttons["Open navigation"].firstMatch
        XCTAssertTrue(nav.waitForExistence(timeout: 10)); nav.tap()
        let stella = app.buttons["drawer.Stella"]
        XCTAssertTrue(stella.waitForExistence(timeout: 5)); stella.tap()
        let report = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS 'accepted'", title)).firstMatch
        XCTAssertTrue(report.waitForExistence(timeout: 20), "Stella reports the accepted run")
        log.append("Stella reported: \(report.exists ? report.label : "none")")
        step("Stella reported the result")
    }

    /// LIVE persistence: after testStellaRepliesViaPairedMacLive, a plain relaunch (no setup flags, no
    /// re-pairing, no approval) must come straight back to Stella on the paired Mac's model and answer.
    func testStellaRepliesViaPairedMacRelaunchLive() throws {
        launch(["-NRAutoUnlock", "YES", "-NRNewConversation", "YES"])
        step("relaunched without setup flags")
        XCTAssertFalse(app.staticTexts["Set up Stella"].waitForExistence(timeout: 8), "setup is not shown again")
        XCTAssertTrue(mic.waitForExistence(timeout: 60), "Stella opens on the persisted Mac model")
        waitIdle(120)
        step("Stella ready after relaunch")
        let (reply, first, _) = ask("In one short sentence, what is the largest planet in our solar system?", timeout: 240)
        XCTAssertGreaterThan(first, 0, "the paired Mac answered after relaunch")
        XCTAssertTrue(reply.localizedCaseInsensitiveContains("jupiter"), "the reply answers the question: \(reply.prefix(160))")
        log.append("relaunch reply: \(reply.prefix(200))")
        step("Stella answered via the paired Mac after relaunch")
    }

    // MARK: Biometric modality (correction 2026-12-18: the Duo is Touch ID; never assume Face ID)
    //
    // These run the REAL LocalAuthentication path. There is no test unlock and no -NRTestBiometricConfirm.
    // The runner sets simulator enrollment and posts BiometricKit_Sim events (pearl.* for Face ID,
    // fingerTouch.* for Touch ID) from the host. It passes the expected modality as
    // TEST_RUNNER_NR_EXPECT_BIOMETRIC ("Touch ID" / "Face ID"); unset accepts any detected modality.

    private var expectedBiometric: String? {
        ProcessInfo.processInfo.environment["NR_EXPECT_BIOMETRIC"].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The lock control names this device's detected modality and is addressable by a stable id.
    func testLockReflectsDeviceBiometricModality() throws {
        launch(realFaceID: true)
        let auth = app.buttons["lock.authenticate"]
        XCTAssertTrue(auth.waitForExistence(timeout: 45), "lock control present by stable identifier")
        let label = auth.label
        if let expected = expectedBiometric {
            XCTAssertEqual(label, "Authenticate with \(expected)", "lock label names this device's modality")
        } else {
            XCTAssertTrue(["Touch ID", "Face ID", "Optic ID", "Biometrics"].contains { label == "Authenticate with \($0)" },
                          "label is a detected modality: \(label)")
        }
        step("lock shows \(label)")
    }

    /// A matching (simulated) biometric unlocks NetRunner through the real policy evaluation.
    func testRealBiometricMatchUnlocks() throws {
        launch(realFaceID: true)
        let auth = app.buttons["lock.authenticate"]
        XCTAssertTrue(auth.waitForExistence(timeout: 45), "lock control present")
        for _ in 0..<3 {
            if auth.exists { auth.tap() }
            if auth.waitForNonExistence(timeout: 20) { break }
        }
        XCTAssertFalse(auth.exists, "a matching biometric unlocked NetRunner")
        step("real biometric match unlocked")
    }

    /// A non-matching (simulated) biometric must NOT unlock NetRunner (fail-closed).
    func testRealBiometricMismatchStaysLocked() throws {
        launch(realFaceID: true)
        let auth = app.buttons["lock.authenticate"]
        XCTAssertTrue(auth.waitForExistence(timeout: 45), "lock control present")
        auth.tap()
        sleep(12)
        XCTAssertTrue(app.buttons["lock.authenticate"].exists, "a non-matching biometric did not unlock NetRunner")
        step("real biometric mismatch stayed locked")
    }

    /// Opens Settings › Authentication Handoff on an already-unlocked app and returns its Authenticate button.
    private func openAuthHandoff() -> XCUIElement {
        let nav = app.buttons["Open navigation"]
        XCTAssertTrue(nav.waitForExistence(timeout: 50), "the main interface rendered")
        nav.tap()
        let settings = app.buttons["drawer.Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 30), "drawer Settings present")
        settings.tap()
        let item = app.buttons["Authentication Handoff"]
        XCTAssertTrue(item.waitForExistence(timeout: 30), "Settings opened with Authentication Handoff")
        item.tap()
        let authBtn = app.buttons["Authenticate"]
        XCTAssertTrue(authBtn.waitForExistence(timeout: 30), "a pending challenge is presented")
        return authBtn
    }

    /// Taps Cancel on the system biometric sheet (owned by SpringBoard, not the app).
    private func cancelSystemBiometricSheet() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        // SpringBoard exposes the sheet's Cancel more than once (container + button): take the first.
        let cancel = springboard.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 30), "the system biometric sheet offers Cancel")
        step("system biometric sheet")
        cancel.tap()
    }

    /// Authorization expiry: a request that lapses is never resumed, even when the biometric is GRANTED
    /// (-NRTestBiometricConfirm). Proves the deadline, not the biometric, bounds the exact action.
    func testAuthenticationHandoffExpiredNeverResumes() throws {
        launch(["-NRAutoUnlock", "YES", "-NRTestEnterRoot", "YES", "-NRAuthHandoffFixture", "YES",
                "-NRAuthHandoffFixtureTTL", "3", "-NRTestBiometricConfirm", "YES"])
        let authBtn = openAuthHandoff()
        sleep(5)
        authBtn.tap()
        XCTAssertTrue(app.staticTexts["authhandoff.expired"].waitForExistence(timeout: 20),
                      "the lapsed request is shown as expired")
        XCTAssertFalse(app.staticTexts["authhandoff.resumed"].exists, "a lapsed request never resumes")
        XCTAssertFalse(app.buttons["Authenticate"].exists, "an expired request offers no further authentication")
        step("expired handoff not resumed")
    }

    /// Real biometric (no confirm bypass) resumes the handoff's exact operation. Runner posts match events.
    func testAuthenticationHandoffRealBiometricResume() throws {
        launch(["-NRAutoUnlock", "YES", "-NRTestEnterRoot", "YES", "-NRAuthHandoffFixture", "YES"])
        openAuthHandoff().tap()
        XCTAssertTrue(app.staticTexts["authhandoff.resumed"].waitForExistence(timeout: 40),
                      "a real matching biometric resumed the operation")
        step("real biometric resumed handoff")
    }

    /// Real biometric sheet cancelled by the owner: nothing resumes, and the note names the modality.
    func testAuthenticationHandoffRealBiometricCancel() throws {
        launch(["-NRAutoUnlock", "YES", "-NRTestEnterRoot", "YES", "-NRAuthHandoffFixture", "YES"])
        openAuthHandoff().tap()
        cancelSystemBiometricSheet()
        let note = app.staticTexts["authhandoff.note"]
        XCTAssertTrue(note.waitForExistence(timeout: 20), "cancellation is reported")
        if let expected = expectedBiometric {
            XCTAssertTrue(note.label.contains("\(expected) was not completed"), "note names the modality: \(note.label)")
        }
        XCTAssertFalse(app.staticTexts["authhandoff.resumed"].exists, "a cancelled biometric never resumes")
        XCTAssertTrue(app.buttons["Authenticate"].exists, "the owner can try again")
        step("real biometric cancelled, not resumed")
    }

    /// Lock screen: the owner cancels the system biometric sheet and NetRunner stays locked.
    func testRealBiometricCancelStaysLocked() throws {
        launch(realFaceID: true)
        let auth = app.buttons["lock.authenticate"]
        XCTAssertTrue(auth.waitForExistence(timeout: 45), "lock control present")
        auth.tap()
        cancelSystemBiometricSheet()
        sleep(3)
        XCTAssertTrue(app.buttons["lock.authenticate"].exists, "cancelling the biometric did not unlock NetRunner")
        step("cancelled biometric stayed locked")
    }

    /// No enrolled biometrics: the lock fail-closes with guidance naming this device's modality.
    func testUnavailableBiometricsFailClosed() throws {
        launch(realFaceID: true)
        XCTAssertTrue(app.buttons["lock.authenticate"].waitForExistence(timeout: 45), "lock control present")
        let guidance = app.staticTexts
            .containing(NSPredicate(format: "label CONTAINS 'NetRunner requires enrolled biometrics'")).firstMatch
        XCTAssertTrue(guidance.waitForExistence(timeout: 20), "an unenrolled device shows fail-closed guidance")
        if let expected = expectedBiometric {
            XCTAssertTrue(guidance.label.contains("Enable or restore \(expected)"),
                          "guidance names this device's modality: \(guidance.label)")
            if expected == "Touch ID" {
                XCTAssertFalse(guidance.label.contains("Face ID"), "a Touch ID device is never told to use Face ID")
            }
        }
        step("unavailable biometrics fail-closed")
    }
}
