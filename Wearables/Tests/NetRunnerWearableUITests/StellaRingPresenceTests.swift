import XCTest
@testable import NetRunnerWearableUI

final class StellaRingPresenceTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func phase(_ inputs: StellaRingInputs, after seconds: TimeInterval = 0) -> StellaRingPhase {
        StellaRingPresence.resolve(inputs, now: t0.addingTimeInterval(seconds)).snapshot.phase
    }

    // MARK: Which state wins

    func testRestIsIdle() {
        let r = StellaRingPresence.resolve(StellaRingInputs(), now: t0)
        XCTAssertEqual(r.snapshot, .idle)
        XCTAssertNil(r.recheckAt)
    }

    func testConsoleStatesMapToRingStates() {
        XCTAssertEqual(phase(.init(activity: .listening)), .listening)
        XCTAssertEqual(phase(.init(activity: .thinking)), .processing)
        XCTAssertEqual(phase(.init(activity: .executing)), .processing)
        XCTAssertEqual(phase(.init(activity: .speaking)), .speaking)
        XCTAssertEqual(phase(.init(activity: .attention)), .error)
    }

    func testEveryFounderStateIsReachable() {
        let reached: Set<StellaRingPhase> = [
            phase(.init()),
            phase(.init(activity: .listening)),
            phase(.init(activity: .thinking)),
            phase(.init(activity: .speaking)),
            phase(.init(lastTurn: .init(.interrupted, at: t0))),
            phase(.init(agentTasks: 2)),
            phase(.init(approvalsWaiting: 1)),
            phase(.init(lastTurn: .init(.completed, at: t0))),
            phase(.init(problem: .offline)),
        ]
        XCTAssertEqual(reached, Set(StellaRingPhase.allCases))
    }

    func testTheLiveExchangeOutranksEverything() {
        let busy = StellaRingInputs(activity: .listening, agentTasks: 3, approvalsWaiting: 2, problem: .offline)
        XCTAssertEqual(phase(busy), .listening)
        var speaking = busy
        speaking.activity = .speaking
        XCTAssertEqual(phase(speaking), .speaking)
    }

    func testAnApprovalOutranksThinkingProblemsAndBackgroundWork() {
        XCTAssertEqual(phase(.init(activity: .thinking, agentTasks: 3, approvalsWaiting: 1, problem: .failed)), .waitingForApproval)
    }

    func testAProblemOutranksThinkingAndBackgroundWork() {
        XCTAssertEqual(phase(.init(activity: .thinking, agentTasks: 3, problem: .offline)), .error)
    }

    func testThinkingOutranksBackgroundWorkWhichOutranksAFinishedTurn() {
        XCTAssertEqual(phase(.init(activity: .thinking, agentTasks: 1)), .processing)
        XCTAssertEqual(phase(.init(agentTasks: 1, lastTurn: .init(.completed, at: t0))), .agentWorking)
    }

    // MARK: Short-lived states

    func testInterruptedAndDoneExpireAndSayWhen() {
        let interrupted = StellaRingInputs(lastTurn: .init(.interrupted, at: t0))
        XCTAssertEqual(StellaRingPresence.resolve(interrupted, now: t0).recheckAt, t0.addingTimeInterval(StellaRingPresence.interruptedLinger))
        XCTAssertEqual(phase(interrupted, after: StellaRingPresence.interruptedLinger - 0.1), .interrupted)
        XCTAssertEqual(phase(interrupted, after: StellaRingPresence.interruptedLinger), .idle)

        let done = StellaRingInputs(lastTurn: .init(.completed, at: t0))
        XCTAssertEqual(phase(done, after: StellaRingPresence.completedLinger - 0.1), .completed)
        XCTAssertEqual(phase(done, after: StellaRingPresence.completedLinger), .idle)
    }

    func testATurnStampedInTheFutureIsNotShown() {
        XCTAssertEqual(phase(.init(lastTurn: .init(.completed, at: t0.addingTimeInterval(60)))), .idle)
    }

    // MARK: What the Lock Screen may say

    func testDetailNeverCarriesAnythingButStateAndCounts() {
        // The inputs hold no free text at all, so nothing said, asked or run can reach the
        // detail line. This pins that property: every detail is one of a fixed set of
        // sentences once digits are removed.
        var seen = Set<String>()
        for activity in StellaActivity.allCases {
            for tasks in [0, 1, 7] {
                for approvals in [0, 1, 4] {
                    for problem in [StellaRingProblem?.none, .offline, .failed, .attention] {
                        for end in [StellaRingTurnEnd?.none, .init(.completed, at: t0), .init(.interrupted, at: t0)] {
                            let inputs = StellaRingInputs(activity: activity, agentTasks: tasks, approvalsWaiting: approvals,
                                                          problem: problem, lastTurn: end)
                            let s = StellaRingPresence.resolve(inputs, now: t0).snapshot
                            seen.insert(s.detail.replacingOccurrences(of: "[0-9]+", with: "N", options: .regularExpression))
                            XCTAssertLessThanOrEqual(s.detail.count, 70, s.detail)
                            XCTAssertTrue(s.accessibilityLabel.hasPrefix("Stella, \(s.phase.label). "))
                        }
                    }
                }
            }
        }
        XCTAssertEqual(seen, [
            "Ready when you are", "Listening to you", "Replying", "Working out a reply", "Running a step",
            "N task in the background", "N tasks in the background",
            "N action is waiting for you. Open NetRunner to review it.",
            "N actions are waiting for you. Open NetRunner to review them.",
            "Can't reach an endpoint. Open NetRunner to reconnect.",
            "The last request failed. Open NetRunner to see why.",
            "Something needs setting up. Open NetRunner.",
            "Stopped at your request", "Finished",
        ])
    }

    func testNegativeCountsAreTreatedAsNone() {
        XCTAssertEqual(StellaRingPresence.resolve(.init(agentTasks: -3, approvalsWaiting: -1), now: t0).snapshot, .idle)
    }

    // MARK: Look

    func testColorsFollowTheBrief() {
        XCTAssertEqual(StellaRingPhase.idle.tone, .signature)
        XCTAssertEqual(StellaRingPhase.listening.tone, .signature)
        XCTAssertEqual(StellaRingPhase.processing.tone, .working)
        XCTAssertEqual(StellaRingPhase.agentWorking.tone, .working)
        XCTAssertEqual(StellaRingPhase.completed.tone, .success)
        XCTAssertEqual(StellaRingPhase.waitingForApproval.tone, .approval)
        XCTAssertEqual(StellaRingPhase.error.tone, .failure)
        XCTAssertEqual(StellaRingTone.allCases.map(\.name), ["pink", "cyan", "green", "amber", "red"])
        XCTAssertEqual(Set(StellaRingTone.allCases.map { "\($0.rgb)" }).count, StellaRingTone.allCases.count)
    }

    func testEveryStateHasItsOwnLabelAndSymbolSoColorIsNeverTheOnlyCue() {
        XCTAssertEqual(Set(StellaRingPhase.allCases.map(\.label)).count, StellaRingPhase.allCases.count)
        XCTAssertEqual(Set(StellaRingPhase.allCases.map(\.symbol)).count, StellaRingPhase.allCases.count)
    }

    // MARK: When the ring appears, changes and leaves

    private func snap(_ phase: StellaRingPhase, _ detail: String = "x") -> StellaRingSnapshot {
        StellaRingSnapshot(phase: phase, detail: detail)
    }

    func testTheRingIsNotRaisedForRest() {
        var policy = StellaRingLivePolicy()
        XCTAssertEqual(policy.next(.idle, now: t0), .none)
        XCTAssertFalse(policy.isShowing)
        XCTAssertNil(policy.recheckAt)
    }

    func testItAppearsWhenSomethingStartsAndInFlightStatesCarryAStaleTime() {
        var policy = StellaRingLivePolicy(inFlightStaleAfter: 120)
        XCTAssertEqual(policy.next(snap(.listening), now: t0), .start(snap(.listening), staleAfter: t0.addingTimeInterval(120)))
        XCTAssertTrue(policy.isShowing)
        XCTAssertEqual(policy.next(snap(.waitingForApproval), now: t0), .update(snap(.waitingForApproval), staleAfter: nil))
    }

    func testAnUnchangedSettledStateIsNotSentAgainButAnInFlightOneIsRefreshed() {
        var policy = StellaRingLivePolicy()
        _ = policy.next(snap(.waitingForApproval), now: t0)
        XCTAssertEqual(policy.next(snap(.waitingForApproval), now: t0.addingTimeInterval(5)), .none)
        _ = policy.next(snap(.agentWorking), now: t0.addingTimeInterval(6))
        XCTAssertEqual(policy.next(snap(.agentWorking), now: t0.addingTimeInterval(60)),
                       .update(snap(.agentWorking), staleAfter: t0.addingTimeInterval(180)))
    }

    func testItLingersAtRestThenLeavesAndCanComeBack() {
        var policy = StellaRingLivePolicy(restLinger: 90)
        _ = policy.next(snap(.speaking), now: t0)
        XCTAssertEqual(policy.next(.idle, now: t0.addingTimeInterval(10)), .update(.idle, staleAfter: nil))
        XCTAssertEqual(policy.recheckAt, t0.addingTimeInterval(100))
        XCTAssertEqual(policy.next(.idle, now: t0.addingTimeInterval(99)), .none)
        XCTAssertEqual(policy.next(.idle, now: t0.addingTimeInterval(100)), .end)
        XCTAssertFalse(policy.isShowing)
        XCTAssertEqual(policy.next(.idle, now: t0.addingTimeInterval(101)), .none)
        XCTAssertEqual(policy.next(snap(.listening), now: t0.addingTimeInterval(102)),
                       .start(snap(.listening), staleAfter: t0.addingTimeInterval(222)))
    }

    func testActivityDuringTheLingerCancelsLeaving() {
        var policy = StellaRingLivePolicy(restLinger: 90)
        _ = policy.next(snap(.speaking), now: t0)
        _ = policy.next(.idle, now: t0.addingTimeInterval(10))
        _ = policy.next(snap(.processing), now: t0.addingTimeInterval(80))
        XCTAssertNil(policy.recheckAt)
        XCTAssertEqual(policy.next(.idle, now: t0.addingTimeInterval(120)), .update(.idle, staleAfter: nil))
        XCTAssertTrue(policy.isShowing)
    }

    // MARK: The driver: readings in, Live Activity actions out

    func testATurnFromStartToRestProducesStartUpdatesAndEnd() {
        var driver = StellaRingLiveDriver(policy: StellaRingLivePolicy(restLinger: 90, inFlightStaleAfter: 120))
        var at = t0
        func stale(_ seconds: TimeInterval) -> Date { at.addingTimeInterval(seconds) }

        var step = driver.report(.init(activity: .listening), now: at)
        XCTAssertEqual(step.action, .start(.init(phase: .listening, detail: "Listening to you"), staleAfter: stale(120)))
        XCTAssertEqual(step.recheckAt, stale(60), "an in-flight state is refreshed at half its stale time")

        at = t0.addingTimeInterval(3)
        step = driver.report(.init(activity: .thinking), now: at)
        XCTAssertEqual(step.action, .update(.init(phase: .processing, detail: "Working out a reply"), staleAfter: stale(120)))

        at = t0.addingTimeInterval(9)
        step = driver.report(.init(activity: .ready, lastTurn: .init(.completed, at: at)), now: at)
        XCTAssertEqual(step.action, .update(.init(phase: .completed, detail: "Finished"), staleAfter: nil))
        XCTAssertEqual(step.recheckAt, stale(StellaRingPresence.completedLinger))

        at = t0.addingTimeInterval(15)
        step = driver.tick(now: at)
        XCTAssertEqual(step.action, .update(.idle, staleAfter: nil))
        XCTAssertEqual(step.recheckAt, stale(90))

        at = t0.addingTimeInterval(105)
        step = driver.tick(now: at)
        XCTAssertEqual(step.action, .end)
        XCTAssertNil(step.recheckAt)
    }

    func testBackgroundWorkKeepsTheRingFreshUntilItEnds() {
        var driver = StellaRingLiveDriver(policy: StellaRingLivePolicy(restLinger: 90, inFlightStaleAfter: 120))
        _ = driver.report(.init(agentTasks: 2), now: t0)
        let later = t0.addingTimeInterval(60)
        let step = driver.tick(now: later)
        XCTAssertEqual(step.action, .update(.init(phase: .agentWorking, detail: "2 tasks in the background", agentTasks: 2),
                                            staleAfter: later.addingTimeInterval(120)))
        XCTAssertEqual(step.recheckAt, later.addingTimeInterval(60))
    }

    func testAnApprovalStaysUpWithNoRefreshAndNoLeaving() {
        var driver = StellaRingLiveDriver()
        let step = driver.report(.init(approvalsWaiting: 1), now: t0)
        guard case .start(let snapshot, let staleAfter) = step.action else { return XCTFail("expected start") }
        XCTAssertEqual(snapshot.phase, .waitingForApproval)
        XCTAssertNil(staleAfter, "a waiting approval does not go out of date by itself")
        XCTAssertNil(step.recheckAt)
        XCTAssertEqual(driver.tick(now: t0.addingTimeInterval(3600)).action, .none)
    }

    func testAfterTheRingIsRemovedTheNextActiveStateRaisesItAgain() {
        var driver = StellaRingLiveDriver()
        _ = driver.report(.init(agentTasks: 1), now: t0)
        driver.surfaceLost()
        XCTAssertEqual(driver.tick(now: t0.addingTimeInterval(1)).action,
                       .start(.init(phase: .agentWorking, detail: "1 task in the background", agentTasks: 1),
                              staleAfter: t0.addingTimeInterval(121)))
        driver.surfaceLost()
        XCTAssertEqual(driver.report(.init(), now: t0.addingTimeInterval(2)).action, .none)
    }

    // MARK: A reading the system has marked out of date

    func testAStaleReadingNeverClaimsToBeCurrent() {
        let listening = StellaRingSnapshot(phase: .listening, detail: "Listening to you")
        let live = StellaRingReading(listening, isStale: false)
        XCTAssertEqual(live.label, "Listening")
        XCTAssertEqual(live.tone, .signature)
        XCTAssertEqual(live.accessibilityLabel, "Stella, Listening. Listening to you")

        let stale = StellaRingReading(listening, isStale: true)
        XCTAssertEqual(stale.label, "Last known: Listening")
        XCTAssertEqual(stale.detail, "Not updated recently. Open NetRunner to refresh.")
        XCTAssertNil(stale.tone, "no color: it may no longer be true")
        XCTAssertNotEqual(stale.symbol, live.symbol)
        XCTAssertEqual(stale.accessibilityLabel, "Stella, Last known: Listening. Not updated recently. Open NetRunner to refresh.")
    }

    func testCountsShowOnlyForTheStateTheyBelongTo() {
        let working = StellaRingSnapshot(phase: .agentWorking, detail: "x", agentTasks: 3, approvalsWaiting: 1)
        XCTAssertEqual(StellaRingReading(working, isStale: false).count, 3)
        XCTAssertNil(StellaRingReading(working, isStale: true).count)
        let approval = StellaRingSnapshot(phase: .waitingForApproval, detail: "x", agentTasks: 3, approvalsWaiting: 1)
        XCTAssertEqual(StellaRingReading(approval, isStale: false).count, 1)
        let thinking = StellaRingSnapshot(phase: .processing, detail: "x", agentTasks: 3, approvalsWaiting: 0)
        XCTAssertNil(StellaRingReading(thinking, isStale: false).count)
    }

    // MARK: How the last turn ended

    func testATypedReplyThatFinishesIsDone() {
        var turns = StellaRingTurnTracker()
        turns.update(replying: true, speaking: false, at: t0)
        XCTAssertTrue(turns.isOpen)
        XCTAssertNil(turns.lastTurn)
        turns.update(replying: false, speaking: false, at: t0.addingTimeInterval(5))
        XCTAssertEqual(turns.lastTurn, .init(.completed, at: t0.addingTimeInterval(5)))
        XCTAssertFalse(turns.isOpen)
    }

    func testASpokenReplyIsDoneOnlyWhenSheStopsSpeaking() {
        var turns = StellaRingTurnTracker()
        turns.update(replying: true, speaking: false, at: t0)
        turns.update(replying: true, speaking: true, at: t0.addingTimeInterval(1))
        turns.update(replying: false, speaking: true, at: t0.addingTimeInterval(4))
        XCTAssertNil(turns.lastTurn, "the reply is written but she is still reading it out")
        turns.update(replying: false, speaking: false, at: t0.addingTimeInterval(9))
        XCTAssertEqual(turns.lastTurn, .init(.completed, at: t0.addingTimeInterval(9)))
    }

    func testStoppingHerIsInterruptedNotDone() {
        var turns = StellaRingTurnTracker()
        turns.update(replying: true, speaking: true, at: t0)
        turns.ownerInterrupted()
        turns.update(replying: false, speaking: false, at: t0.addingTimeInterval(2))
        XCTAssertEqual(turns.lastTurn, .init(.interrupted, at: t0.addingTimeInterval(2)))
    }

    func testAnInterruptionBetweenTurnsDoesNotMarkTheNextOne() {
        var turns = StellaRingTurnTracker()
        turns.ownerInterrupted()
        turns.update(replying: true, speaking: false, at: t0)
        turns.update(replying: false, speaking: false, at: t0.addingTimeInterval(3))
        XCTAssertEqual(turns.lastTurn?.outcome, .completed)

        turns.update(replying: true, speaking: false, at: t0.addingTimeInterval(10))
        turns.ownerInterrupted()
        turns.update(replying: false, speaking: false, at: t0.addingTimeInterval(11))
        turns.update(replying: true, speaking: false, at: t0.addingTimeInterval(20))
        turns.update(replying: false, speaking: false, at: t0.addingTimeInterval(22))
        XCTAssertEqual(turns.lastTurn, .init(.completed, at: t0.addingTimeInterval(22)),
                       "one interruption marks one turn")
    }

    func testNothingIsReportedWhenNoReplyWasEverStarted() {
        var turns = StellaRingTurnTracker()
        turns.update(replying: false, speaking: false, at: t0)
        turns.update(replying: false, speaking: false, at: t0.addingTimeInterval(30))
        XCTAssertNil(turns.lastTurn, "a recording that was thrown away is not a finished turn")
    }

    func testTheTrackerFeedsTheRingFromReplyToRest() {
        var turns = StellaRingTurnTracker()
        var driver = StellaRingLiveDriver()
        turns.update(replying: true, speaking: false, at: t0)
        _ = driver.report(.init(activity: .thinking, lastTurn: turns.lastTurn), now: t0)
        let end = t0.addingTimeInterval(4)
        turns.ownerInterrupted()
        turns.update(replying: false, speaking: false, at: end)
        let step = driver.report(.init(activity: .ready, lastTurn: turns.lastTurn), now: end)
        XCTAssertEqual(step.action, .update(.init(phase: .interrupted, detail: "Stopped at your request"), staleAfter: nil))
        XCTAssertEqual(step.recheckAt, end.addingTimeInterval(StellaRingPresence.interruptedLinger))
    }

    func testResetForgetsARingTheOwnerOrSystemRemoved() {
        var policy = StellaRingLivePolicy()
        _ = policy.next(snap(.agentWorking), now: t0)
        policy.reset()
        XCTAssertEqual(policy.next(snap(.agentWorking), now: t0.addingTimeInterval(1)),
                       .start(snap(.agentWorking), staleAfter: t0.addingTimeInterval(121)))
    }
}
