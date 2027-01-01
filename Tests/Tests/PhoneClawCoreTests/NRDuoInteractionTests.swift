import CoreGraphics
import Foundation
import XCTest
@testable import PhoneClawCore

/// Duo workstation interactions (NetRunner N01/N02/N04/N06/N08, interaction verification
/// 2026-12-07). Each test names the item it proves; evidence/INTERACTION-VERIFICATION.md maps
/// them to the founder's list.
@MainActor
final class NRDuoInteractionTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suite = "nr.duo.tests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    // MARK: Item 1 · per-terminal voice routing

    private let terminals = [
        NRVoiceAddress(sourceID: "agent-6F1C3A52-0000-4000-8000-000000000001", title: "Checkout", subtitle: "Build · Claude Code · Mac"),
        NRVoiceAddress(sourceID: "agent-9B07D2E1-0000-4000-8000-000000000002", title: "Checkout", subtitle: "Evaluation · Claude Code · Mac"),
        NRVoiceAddress(sourceID: "session-1D2E3F40-0000-4000-8000-000000000003", title: "New chat", subtitle: "Saved conversation"),
        NRVoiceAddress(sourceID: "session-5A6B7C80-0000-4000-8000-000000000004", title: "New chat", subtitle: "Saved conversation"),
    ]

    func testItem1_EachTerminalHasItsOwnMicChannelInEveryLayout() {
        let ids = terminals.map { NRTerminalVoice.fieldID(for: $0.sourceID) }
        XCTAssertEqual(Set(ids).count, 4, "four terminals, four separate microphone channels")
        // The channel depends only on the session, so the compact column and the expanded row of
        // the same terminal (two different views) share it: a capture started before a fold can
        // still be stopped and routed after it.
        for t in terminals {
            XCTAssertEqual(NRTerminalVoice.fieldID(for: t.sourceID), NRTerminalVoice.fieldID(for: String(t.sourceID)))
        }
        XCTAssertNotEqual(NRTerminalVoice.fieldID(for: "device"), NRTerminalVoice.fieldID(for: "arc"))
    }

    func testItem1_SpeechIsAddressedToItsOwnSessionEvenWhenTitlesMatch() throws {
        let lines = try terminals.map { try XCTUnwrap(NRTerminalVoice.reviewLine("  run the tests again ", to: $0)) }
        XCTAssertEqual(lines[0], "For Checkout (Build · Claude Code · Mac) [6f1c3a52]: run the tests again")
        XCTAssertEqual(lines[1], "For Checkout (Evaluation · Claude Code · Mac) [9b07d2e1]: run the tests again")
        // Two chats with the same title and subtitle: the session tag still tells them apart.
        XCTAssertEqual(lines[2], "For New chat (Saved conversation) [1d2e3f40]: run the tests again")
        XCTAssertEqual(lines[3], "For New chat (Saved conversation) [5a6b7c80]: run the tests again")
        XCTAssertEqual(Set(lines).count, 4)
        // A plan terminal's id is the plan's UUID.
        XCTAssertEqual(NRTerminalVoice.tag("00000000-0000-4000-8000-00000000C0DE"), "00000000")
        XCTAssertNil(NRTerminalVoice.reviewLine(" \n ", to: terminals[0]), "silence routes nothing")
    }

    func testItem1_RoutedSpeechGoesToReviewAndNeverReplacesTheDraft() throws {
        // The owner had started a draft; terminal 2 and terminal 4 are then spoken to.
        var draft = "Compare both runs"
        let two = try XCTUnwrap(NRTerminalVoice.reviewLine("stop after the build step", to: terminals[1]))
        let four = try XCTUnwrap(NRTerminalVoice.reviewLine("summarize the last answer", to: terminals[3]))
        draft = NRTerminalVoice.merge(two, into: draft)
        draft = NRTerminalVoice.merge(four, into: draft)
        draft = NRTerminalVoice.merge(four, into: draft)   // same delivery twice: kept once
        XCTAssertEqual(draft.components(separatedBy: "\n"), ["Compare both runs", two, four])
        // Each line names only its own session; terminals 1 and 3 were not addressed.
        XCTAssertFalse(draft.contains("[6f1c3a52]"))
        XCTAssertFalse(draft.contains("[1d2e3f40]"))
        XCTAssertEqual(draft.components(separatedBy: "[9b07d2e1]").count - 1, 1)
        XCTAssertEqual(draft.components(separatedBy: "[5a6b7c80]").count - 1, 1)
        XCTAssertEqual(NRTerminalVoice.merge(two, into: ""), two)
        XCTAssertLessThanOrEqual(NRTerminalVoice.merge(two, into: String(repeating: "x", count: 9_000)).count, 8_000)
    }

    func testItem1_DecisionNeverSends() {
        XCTAssertEqual(NRTerminalVoice.decide(text: "For A (B) [c]: go", unlocked: true, stellaBusy: false), .review)
        XCTAssertEqual(NRTerminalVoice.decide(text: "For A (B) [c]: go", unlocked: true, stellaBusy: true), .busy)
        XCTAssertEqual(NRTerminalVoice.decide(text: "For A (B) [c]: go", unlocked: false, stellaBusy: false), .ignore)
        XCTAssertEqual(NRTerminalVoice.decide(text: "   ", unlocked: true, stellaBusy: false), .ignore)
        XCTAssertEqual(NRTerminalVoice.decide(text: nil, unlocked: true, stellaBusy: false), .ignore)
        // There is no "send" outcome at all: the only results are review, busy and ignore.
    }

    // MARK: Item 2 · Stop isolation

    /// Three sessions stream at once (real concurrent tasks). Stop on one cancels exactly that
    /// one; the other two keep streaming to their end.
    func testItem2_StopCancelsOnlyThatSessionWhileOthersKeepStreaming() async throws {
        let work = NRSessionWork<UUID>()
        let sessions = [UUID(), UUID(), UUID()]
        let log = Log()
        for id in sessions {
            work.start(id) {
                for _ in 0..<40 {
                    do { try await Task.sleep(for: .milliseconds(10)) } catch { log.cancelled.insert(id); return }
                    log.chunks[id, default: 0] += 1
                }
                log.finished.insert(id)
            }
        }
        XCTAssertEqual(work.activeIDs, Set(sessions))
        try await Task.sleep(for: .milliseconds(120))
        let stopped = sessions[1]
        XCTAssertEqual(work.stop(stopped), 1, "one piece of work cancelled")
        let atStop = log.chunks[stopped, default: 0]
        let others = sessions.filter { $0 != stopped }
        let othersAtStop = others.map { log.chunks[$0, default: 0] }
        try await waitUntil { log.finished.count == 2 }
        XCTAssertEqual(log.cancelled, [stopped], "only the stopped session was cancelled")
        XCTAssertEqual(log.finished, Set(others), "the others ran to their end")
        XCTAssertLessThanOrEqual(log.chunks[stopped, default: 0], atStop + 1, "the stopped session streams no more")
        for (i, id) in others.enumerated() {
            XCTAssertEqual(log.chunks[id], 40, "session kept streaming after the other stopped")
            XCTAssertGreaterThan(log.chunks[id, default: 0], othersAtStop[i])
        }
        try await waitUntil { work.activeIDs.isEmpty }
    }

    /// The store tracks a request's stream separately from its dispatch task; Stop cancels both
    /// for that session only, and stopAll reaches every session.
    func testItem2_StreamsAreTrackedPerSession() async throws {
        let work = NRSessionWork<UUID>()
        let a = UUID(), b = UUID()
        let streamA = Task<String, Error> { try await Task.sleep(for: .seconds(30)); return "a" }
        let streamB = Task<String, Error> { try await Task.sleep(for: .seconds(30)); return "b" }
        let tokenA = work.track(a, streamA)
        let tokenB = work.track(b, streamB)
        XCTAssertTrue(work.isActive(a) && work.isActive(b))
        work.stop(a)
        do { _ = try await streamA.value; XCTFail("A must be cancelled") } catch is CancellationError {}
        XCTAssertFalse(streamB.isCancelled, "B keeps streaming")
        work.end(a, token: tokenA)
        XCTAssertFalse(work.isActive(a))
        XCTAssertTrue(work.isActive(b))
        work.stop(b)
        work.end(b, token: tokenB)
        XCTAssertTrue(work.activeIDs.isEmpty)
        XCTAssertEqual(work.stop(UUID()), 0, "Stop on an idle session stops nothing")
    }

    func testItem2_TerminalStopTargetsOnlyItsOwnWork() {
        let chat = UUID(), other = UUID(), run = UUID(), activeRun = UUID(), agent = UUID()
        XCTAssertEqual(NRTerminalStop.action(for: .agent(agent), currentConversation: chat, activeObservation: run), .stopAgent(agent))
        XCTAssertEqual(NRTerminalStop.action(for: .conversation(chat), currentConversation: chat, activeObservation: nil), .cancelStellaReply)
        // A saved conversation that is not Stella's current one has no reply in flight.
        XCTAssertEqual(NRTerminalStop.action(for: .conversation(other), currentConversation: chat, activeObservation: nil), .nothing)
        XCTAssertEqual(NRTerminalStop.action(for: .observation(run), currentConversation: chat, activeObservation: run), .stopObservation(run))
        // Defect fixed 2026-12-07: Stop on an observation terminal stopped whichever run was
        // active, even another one.
        XCTAssertEqual(NRTerminalStop.action(for: .observation(run), currentConversation: chat, activeObservation: activeRun), .nothing)
        XCTAssertEqual(NRTerminalStop.action(for: .none, currentConversation: chat, activeObservation: run), .nothing)
    }

    // MARK: Item 3 · dividers persist across relaunch and layout changes

    func testItem3_StellaDividerIsClampedAndSurvivesRelaunchAndLayoutChanges() {
        let total: CGFloat = 1100
        // Drag far left / far right: clamped to 340...520.
        XCTAssertEqual(NRAdaptiveLayout.stellaWidth(total: total, fraction: NRAdaptiveLayout.stellaFraction(total: total, width: 100)), 340, accuracy: 0.01)
        XCTAssertEqual(NRAdaptiveLayout.stellaWidth(total: total, fraction: NRAdaptiveLayout.stellaFraction(total: total, width: 900)), 520, accuracy: 0.01)
        // The owner drags to 470 pt; the drag ends and is saved.
        let fraction = NRAdaptiveLayout.stellaFraction(total: total, width: 470)
        let store = NRDuoLayoutStore(defaults: defaults)
        store.save(arrangement: store.arrangement(), stellaFraction: fraction, boardFraction: 0.6)
        // Relaunch: a new store over the same defaults.
        let relaunched = NRDuoLayoutStore(defaults: defaults)
        XCTAssertEqual(relaunched.stellaFraction(), fraction, accuracy: 1e-9)
        XCTAssertEqual(relaunched.boardFraction(), 0.6, accuracy: 1e-9)
        XCTAssertEqual(NRAdaptiveLayout.stellaWidth(total: total, fraction: relaunched.stellaFraction()), 470, accuracy: 0.01)
        // Layout changes: fold to compact (no divider), medium on a narrower window (clamped so
        // the workspace keeps 340 pt), back to the same expanded window: exactly 470 again.
        var mode = NRAdaptiveLayout.mode(width: total, height: 800, previous: nil)
        XCTAssertEqual(mode, .expanded)
        for (w, h) in [(CGFloat(440), CGFloat(874)), (744, 1000), (1100, 800), (832, 419), (1100, 800)] {
            mode = NRAdaptiveLayout.mode(width: w, height: h, previous: mode)
            if mode.twoColumn {
                let width = NRAdaptiveLayout.stellaWidth(total: w, fraction: relaunched.stellaFraction())
                XCTAssertGreaterThanOrEqual(width, 340)
                XCTAssertLessThanOrEqual(width, 520)
                XCTAssertGreaterThanOrEqual(w - width - 1, 340, "the workspace keeps its minimum")
            }
        }
        XCTAssertEqual(NRAdaptiveLayout.stellaWidth(total: total, fraction: relaunched.stellaFraction()), 470, accuracy: 0.01)
        // Larger text: the drag is clamped with the same text scale the layout uses.
        XCTAssertEqual(NRAdaptiveLayout.stellaWidth(total: total, fraction: NRAdaptiveLayout.stellaFraction(total: total, width: 360, textScale: 1.2), textScale: 1.2), 408, accuracy: 0.01)
    }

    func testItem3_TerminalHeightsSurviveRelaunchFoldAndUnfold() {
        let store = NRDuoLayoutStore(defaults: defaults)
        var arrangement = store.arrangement()
        arrangement.setCount(4)
        let height: CGFloat = 700
        let start = arrangement.currentFractions
        arrangement.resize(divider: 0, delta: 90, from: start, visible: 4, height: height)
        arrangement.resize(divider: 2, delta: -40, from: arrangement.currentFractions, visible: 4, height: height)
        arrangement.setPin("agent-x", slot: 1)
        let dragged = arrangement.heights(visible: 4, height: height)
        store.save(arrangement: arrangement, stellaFraction: 0.4, boardFraction: 0.5)

        // Relaunch.
        var restored = NRDuoLayoutStore(defaults: defaults).arrangement()
        XCTAssertEqual(restored, arrangement)
        XCTAssertEqual(restored.heights(visible: 4, height: height), dragged)
        // Fold (a short window shows fewer terminals) and unfold: the stored heights are kept.
        XCTAssertEqual(restored.visibleCount(height: 300), 2)
        _ = restored.heights(visible: 2, height: 300)
        restored.setCount(4)   // the count picker re-selecting the same count changes nothing
        XCTAssertEqual(restored.heights(visible: 4, height: height), dragged)
        XCTAssertEqual(restored.pin(slot: 1), "agent-x")
        XCTAssertEqual(NRDuoLayoutStore(defaults: defaults).arrangement().currentFractions, arrangement.currentFractions)
    }

    func testItem3_CorruptOrMissingValuesFallBackToDefaults() {
        defaults.set(Data("not json".utf8), forKey: NRDuoLayoutStore.arrangementKey)
        defaults.set(7.0, forKey: NRDuoLayoutStore.stellaFractionKey)
        let store = NRDuoLayoutStore(defaults: defaults)
        XCTAssertEqual(store.arrangement(), NRTerminalArrangement(count: 3))
        XCTAssertEqual(store.stellaFraction(), NRAdaptiveLayout.defaultStellaFraction)
        XCTAssertEqual(store.boardFraction(), NRDuoLayoutStore.defaultBoardFraction)
        XCTAssertEqual(store.selections(), NRDuoSelections())
    }

    // MARK: Item 4 · fullscreen and restore

    func testItem4_FullscreenAndRestoreReturnTheExactArrangement() {
        var arrangement = NRTerminalArrangement(count: 4)
        arrangement.resize(divider: 1, delta: 60, from: arrangement.currentFractions, visible: 4, height: 720)
        arrangement.setPin("session-b", slot: 0)
        let slots = NRTerminalArrangement.resolveSlots(count: 4, automatic: ["agent-a", "session-b", "plan-c", "device"],
                                                       pool: ["agent-a", "session-b", "plan-c", "device"], pins: arrangement.pins)
            .compactMap { $0 }
        let before = NRTerminalFocus.shown(slots: slots, focused: nil, visible: arrangement.visibleCount(height: 720))
        let heightsBefore = arrangement.heights(visible: before.count, height: 720)
        XCTAssertEqual(before, ["session-b", "agent-a", "plan-c", "device"])

        var focus = NRTerminalFocus.toggled(nil, "plan-c")
        XCTAssertEqual(NRTerminalFocus.shown(slots: slots, focused: focus, visible: 4), ["plan-c"], "fullscreen shows one")
        // The focus survives a fold/unfold and a relaunch (it is saved with the selections).
        let store = NRDuoLayoutStore(defaults: defaults)
        store.save(selections: NRDuoSelections(focus: ["multi": focus!], workspace: "multi"))
        focus = NRDuoLayoutStore(defaults: defaults).selections().focus["multi"]
        XCTAssertEqual(focus, "plan-c")

        focus = NRTerminalFocus.toggled(focus, "plan-c")
        XCTAssertNil(focus)
        let after = NRTerminalFocus.shown(slots: slots, focused: focus, visible: arrangement.visibleCount(height: 720))
        XCTAssertEqual(after, before, "same terminals in the same order")
        XCTAssertEqual(arrangement.heights(visible: after.count, height: 720), heightsBefore, "same heights")
        // Focusing another terminal while one is fullscreen switches to it.
        XCTAssertEqual(NRTerminalFocus.toggled("plan-c", "agent-a"), "agent-a")
    }

    // MARK: Item 5 · Cyberdeck Board and Map in sync

    func testItem5_CompactBoardCardTapOpensTheCardOnTheMap() {
        let plan = UUID(), node = UUID(), other = UUID()
        var deck = NRCyberdeckFocus(showsBoard: true, boardPlanID: other, directoryProjectID: other, mapFocus: nil)
        let beside = NRCyberdeckFocus.mapBesideBoard(mode: .compact, showsBoard: true, width: 440)
        XCTAssertFalse(beside)
        deck.openCard(planID: plan, nodeID: node, mapBesideBoard: beside)
        XCTAssertFalse(deck.showsBoard, "compact: the Map replaces the Board")
        XCTAssertEqual(deck.mapFocus, plan.uuidString, "the card's plan is open on the Map")
        XCTAssertEqual(deck.mapNodeID, node, "with the card selected")
        XCTAssertEqual(deck.boardPlanID, plan)
        XCTAssertEqual(deck.directoryProjectID, plan)
        // Medium and a narrow expanded workspace behave the same.
        XCTAssertFalse(NRCyberdeckFocus.mapBesideBoard(mode: .medium, showsBoard: true, width: 900))
        XCTAssertFalse(NRCyberdeckFocus.mapBesideBoard(mode: .expanded, showsBoard: true, width: 700))
    }

    func testItem5_ExpandedBoardCardTapShowsTheMapBesideTheBoard() {
        let plan = UUID(), node = UUID()
        var deck = NRCyberdeckFocus(showsBoard: true)
        let beside = NRCyberdeckFocus.mapBesideBoard(mode: .expanded, showsBoard: true, width: 900)
        XCTAssertTrue(beside)
        deck.openCard(planID: plan, nodeID: node, mapBesideBoard: beside)
        XCTAssertTrue(deck.showsBoard, "the Board stays; its map is beside it")
        XCTAssertEqual(deck.mapFocus, plan.uuidString)
        XCTAssertEqual(deck.boardPlanID, plan)
        XCTAssertEqual(deck.mapNodeID, node)
    }

    func testItem5_MapAndDirectorySelectionsKeepTheBoardInSync() {
        let a = UUID(), b = UUID()
        var deck = NRCyberdeckFocus(showsBoard: false)
        deck.openPlan(a)                  // a plan node tapped on the Map
        XCTAssertEqual(deck.boardPlanID, a)
        XCTAssertEqual(deck.directoryProjectID, a)
        // Defect fixed 2026-12-07: choosing another project in the directory while a plan was
        // open on the Map moved the Board but left the Map on the old plan.
        deck.selectProject(b)
        XCTAssertEqual(deck.boardPlanID, b)
        XCTAssertEqual(deck.mapFocus, b.uuidString, "the Map follows the directory")
        XCTAssertNil(deck.mapNodeID)
        // With nothing focused on the Map the overview stays (the project is just ordered first).
        var overview = NRCyberdeckFocus(showsBoard: false)
        overview.selectProject(a)
        XCTAssertNil(overview.mapFocus)
        XCTAssertEqual(overview.boardPlanID, a)
        // A non-plan pane focused on the Map (an observation run) is not replaced.
        var run = NRCyberdeckFocus(showsBoard: false, mapFocus: "run-1")
        run.selectProject(a)
        XCTAssertEqual(run.mapFocus, "run-1")
    }

    // MARK: Item 6 · Quickhacks

    private struct QH: Identifiable, Equatable { let id: UUID; let revision: Int }
    private enum Tool: Hashable { case network, activity }

    func testItem6_LibrarySelectionAndToolsAreExclusive() {
        var s = NRQuickhackSelection<QH, Tool>()
        let q1 = QH(id: UUID(), revision: 2), q2 = QH(id: UUID(), revision: 1)
        s.select(q1)
        XCTAssertEqual(s.selected, q1)
        s.open(.network)
        XCTAssertNil(s.selected, "a tool replaces the selected workflow")
        XCTAssertEqual(s.path, [.network])
        s.select(q2)
        XCTAssertEqual(s.path, [], "selecting a Quickhack closes the tool")
        XCTAssertEqual(s.selected, q2)
        s.close()
        XCTAssertEqual(s, NRQuickhackSelection<QH, Tool>())
    }

    func testItem6_ActivationOnlyLoadsIntoStella() {
        let effects = NRQuickhackActivation.effects(name: "Morning check")
        XCTAssertEqual(effects, [.closeTools, .showStella, .loadIntoStella(name: "Morning check")])
        // N07: the effect set has no execution case; running needs the owner's confirmation in
        // Stella (engine.runLoadedQuickhack), which activation never calls.
    }

    // MARK: Item 7 · fold/unfold continuity

    func testItem7_InactiveSceneShorterThanTheGraceStopsNothing() async throws {
        let grace = NRInactiveGrace()               // the production 1 s grace
        XCTAssertEqual(grace.grace, .seconds(1))
        let log = Log()
        // A fold: inactive for 0.7 s, then active again.
        grace.phase(.inactive) { log.stops += 1 }
        try await Task.sleep(for: .milliseconds(700))
        grace.phase(.active) { log.stops += 1 }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(log.stops, 0, "a momentary inactive scene never stops the reply or microphone")
        XCTAssertFalse(grace.isPending)
    }

    func testItem7_RepeatedFoldsNeverStopAndARealInactiveStopsOnce() async throws {
        let grace = NRInactiveGrace(grace: .milliseconds(200))
        let log = Log()
        for _ in 0..<10 {                            // ten quick fold/unfold flaps
            grace.phase(.inactive) { log.stops += 1 }
            try await Task.sleep(for: .milliseconds(40))
            grace.phase(.active) { log.stops += 1 }
        }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(log.stops, 0)
        // Inactive twice in a row (a second notification) still stops once, after the grace.
        grace.phase(.inactive) { log.stops += 1 }
        try await Task.sleep(for: .milliseconds(80))
        grace.phase(.inactive) { log.stops += 1 }
        try await waitUntil(timeout: 2) { log.stops > 0 }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(log.stops, 1, "a scene that stays inactive stops exactly once")
        XCTAssertEqual(grace.stops, 1)
        // Background: the pending grace is dropped (the caller stops at once).
        grace.phase(.inactive) { log.stops += 1 }
        grace.phase(.background) { log.stops += 1 }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(log.stops, 1)
    }

    /// A terminal's stream lives in the session store, not in the view: layout switches
    /// (size-class and window-size changes, fold/unfold) while it streams neither restart, nor
    /// duplicate, nor interrupt it.
    func testItem7_TerminalStreamIsUntouchedByLayoutSwitches() async throws {
        let work = NRSessionWork<UUID>()
        let id = UUID()
        let log = Log()
        work.start(id) {
            log.starts += 1
            for i in 0..<30 {
                do { try await Task.sleep(for: .milliseconds(8)) } catch { return }
                log.received.append(i)
            }
        }
        var mode: NRLayoutMode? = nil
        var switches = 0
        // Folded portrait, unfolded, landscape phone, iPad split view... while streaming.
        let windows: [(CGFloat, CGFloat)] = [(440, 874), (904, 640), (832, 419), (440, 874), (1133, 724), (744, 1113), (440, 874), (904, 640)]
        for (w, h) in windows {
            let new = NRAdaptiveLayout.mode(width: w, height: h, previous: mode)
            if new != mode { switches += 1 }
            mode = new
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertGreaterThanOrEqual(switches, 6, "the layout really switched")
        try await waitUntil { !work.isActive(id) }
        XCTAssertEqual(log.starts, 1, "never restarted")
        XCTAssertEqual(log.received, Array(0..<30), "every chunk once, in order")
    }

    // MARK: Item 8 · commentary isolation (N06), static guard over the app sources

    /// Talking to Stella goes through ContentView and the engine. Terminal input
    /// (NetRunnerAgentSessionStore.send / dispatch) and plan runs (NetRunnerRunStore
    /// dispatch/start/verdict/next/grant) may only be reached from the Board's own buttons, the
    /// run store itself and the consented `stella-agent-session` tool. This test fails if any
    /// other app file gains such a call.
    func testItem8_OnlyOwnerControlsAndTheConsentedToolReachTerminalInput() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let dirs = ["UI", "Agent", "Tools", "LLM", "App", "Shared", "Live", "LiveLand", "Skills"]
        let patterns = ["NetRunnerAgentSessionStore.shared.send(", "store.send(", "agents.send(", ".dispatch(sessionID",
                        "agentStore.send(", "dispatchToClaude(", "runAutomatically(", "runs.start(", "runs.verdict(",
                        "runs.next(", "grantBuild(", "NRBoardPlanStore.update(", ".shared.dispatch("]
        var hits: [String: Set<String>] = [:]
        for dir in dirs {
            let url = root.appendingPathComponent(dir)
            guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in files where file.pathExtension == "swift" {
                guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
                for p in patterns where text.contains(p) {
                    hits[p, default: []].insert(file.lastPathComponent)
                }
            }
        }
        XCTAssertFalse(hits.isEmpty, "the audit found the sources (\(root.path))")
        let allowed: Set<String> = ["NetRunnerAgentSessions.swift", "NetRunnerRunStore.swift", "NRCyberdeckBoard.swift",
                                    "NetRunnerRoot.swift"]   // NetRunnerRoot: DEBUG snapshot tour sample run only
        for (pattern, files) in hits {
            XCTAssertTrue(files.isSubset(of: allowed), "\(pattern) reached from \(files.subtracting(allowed).sorted())")
            XCTAssertFalse(files.contains("ContentView.swift"), "Stella's conversation never sends terminal input")
            XCTAssertFalse(files.contains("NRTerminalPane.swift"), "a terminal's voice never sends")
        }
        // The one model-reachable path to a terminal asks the owner first.
        let tool = try String(contentsOf: root.appendingPathComponent("Tools/NetRunnerAgentSessions.swift"), encoding: .utf8)
        let sendCase = try XCTUnwrap(tool.range(of: "case \"send\":"))
        let consent = try XCTUnwrap(tool.range(of: "StellaNativeConsent.ask(", range: sendCase.upperBound..<tool.endIndex))
        let send = try XCTUnwrap(tool.range(of: "store.send(", range: sendCase.upperBound..<tool.endIndex))
        XCTAssertLessThan(consent.lowerBound, send.lowerBound, "consent before any terminal input")
        // The snapshot tour's sample run is debug-only.
        let rootView = try String(contentsOf: root.appendingPathComponent("UI/NetRunnerRoot.swift"), encoding: .utf8)
        if let tour = rootView.range(of: "runs.start(") {
            let before = rootView[..<tour.lowerBound]
            XCTAssertNotNil(before.range(of: "#if DEBUG", options: .backwards), "the sample run is inside DEBUG")
        }
        // A terminal's voice only posts to Stella's review box.
        let pane = try String(contentsOf: root.appendingPathComponent("UI/NRTerminalPane.swift"), encoding: .utf8)
        let route = try XCTUnwrap(pane.range(of: "private func routeVoice("))
        let body = pane[route.upperBound...].prefix(600)
        XCTAssertTrue(body.contains(".nrReviewDraft"))
        XCTAssertFalse(body.contains("nrSendPrompt"))
    }

    // MARK: Helpers

    /// What the concurrent work in a test observed (main actor only).
    @MainActor private final class Log {
        var chunks: [UUID: Int] = [:]
        var finished: Set<UUID> = []
        var cancelled: Set<UUID> = []
        var stops = 0
        var starts = 0
        var received: [Int] = []
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: @escaping @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { XCTFail("condition not met within \(timeout) s"); return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
