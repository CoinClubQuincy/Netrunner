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
        XCTAssertEqual(StellaRingTone.allCases.map(\.name), ["pink", "cyan", "green", "violet", "red"])
        XCTAssertEqual(Set(StellaRingTone.allCases.map { "\($0.rgb)" }).count, StellaRingTone.allCases.count)
    }

    private func hue(_ tone: StellaRingTone) -> Double {
        let c = tone.rgb
        let top = max(c.red, c.green, c.blue), spread = top - min(c.red, c.green, c.blue)
        var h = top == c.red ? 60 * ((c.green - c.blue) / spread)
            : top == c.green ? 60 * ((c.blue - c.red) / spread + 2) : 60 * ((c.red - c.green) / spread + 4)
        if h < 0 { h += 360 }
        return h
    }

    private func apart(_ a: Double, _ b: Double) -> Double { min(abs(a - b), 360 - abs(a - b)) }

    func testApprovalHasItsOwnHueAndIsNotAWarning() {
        // Amber (about 38 degrees) means "warning" in the app and in its sibling products. Asking
        // the owner to decide is not a warning and not a failure, so it sits far from both.
        let approval = hue(.approval)
        XCTAssertGreaterThan(apart(approval, 38), 90, "approval is nowhere near warning amber")
        for other in StellaRingTone.allCases where other != .approval {
            XCTAssertGreaterThan(apart(approval, hue(other)), 55, "approval is told apart from \(other.name)")
        }
    }

    func testTheRingInTheAppUsesTheIslandRingsTones() {
        // One ring: the same moment has the same color in the app and in the Dynamic Island.
        for (activity, phase) in [(StellaActivity.ready, StellaRingPhase.idle), (.listening, .listening),
                                  (.speaking, .speaking), (.thinking, .processing), (.executing, .agentWorking)] {
            XCTAssertEqual(activity.tone, phase.tone, "\(activity) in the app, \(phase) in the island")
        }
        // Work is never drawn in Stella's own pink, and never in failure red.
        XCTAssertEqual(StellaActivity.executing.tone, .working)
        // "Attention" is a warning (something to look at, nothing broken): amber, no island tone.
        XCTAssertNil(StellaActivity.attention.tone)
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

    func testAReplyStoppedOnLeavingIsNeverShownAsDone() {
        var turns = StellaRingTurnTracker()
        turns.update(replying: true, speaking: false, at: t0)
        turns.leftForeground()
        turns.update(replying: false, speaking: false, at: t0.addingTimeInterval(2))
        XCTAssertEqual(turns.lastTurn, .init(.stoppedOnLeaving, at: t0.addingTimeInterval(2)))

        let shown = StellaRingPresence.resolve(StellaRingInputs(lastTurn: turns.lastTurn), now: t0.addingTimeInterval(3))
        XCTAssertEqual(shown.snapshot.phase, .interrupted)
        XCTAssertEqual(shown.snapshot.detail, "Stopped when you left NetRunner")
        XCTAssertEqual(shown.recheckAt, t0.addingTimeInterval(2 + StellaRingPresence.interruptedLinger))
        let later = StellaRingPresence.resolve(StellaRingInputs(lastTurn: turns.lastTurn),
                                               now: t0.addingTimeInterval(2 + StellaRingPresence.interruptedLinger))
        XCTAssertEqual(later.snapshot, .idle, "it returns to rest like any interruption")
    }

    func testLeavingBetweenTurnsDoesNotMarkTheNextOneAndTheOwnersStopWins() {
        var turns = StellaRingTurnTracker()
        turns.leftForeground()
        turns.update(replying: true, speaking: false, at: t0)
        turns.update(replying: false, speaking: false, at: t0.addingTimeInterval(3))
        XCTAssertEqual(turns.lastTurn?.outcome, .completed, "leaving before the reply began says nothing about it")

        turns.update(replying: true, speaking: true, at: t0.addingTimeInterval(10))
        turns.ownerInterrupted()
        turns.leftForeground()
        turns.update(replying: false, speaking: false, at: t0.addingTimeInterval(11))
        XCTAssertEqual(turns.lastTurn?.outcome, .interrupted, "she was stopped by the owner first")

        turns.update(replying: true, speaking: false, at: t0.addingTimeInterval(20))
        turns.update(replying: false, speaking: false, at: t0.addingTimeInterval(24))
        XCTAssertEqual(turns.lastTurn?.outcome, .completed, "leaving does not carry over to the next reply")
    }

    func testWhenTheAppLocksAReplyUnderWayStopsBeingShownAtOnce() {
        for activity in [StellaActivity.listening, .thinking, .executing, .speaking] {
            let locked = StellaRingInputs(activity: activity).endedByLock(at: t0)
            XCTAssertEqual(locked.activity, .ready, "\(activity)")
            XCTAssertEqual(locked.lastTurn, .init(.stoppedOnLeaving, at: t0), "\(activity)")
            let shown = StellaRingPresence.resolve(locked, now: t0.addingTimeInterval(1)).snapshot
            XCTAssertEqual(shown.phase, .interrupted, "\(activity)")
            XCTAssertEqual(shown.detail, "Stopped when you left NetRunner", "\(activity)")
        }
    }

    func testWhenTheAppLocksWhatIsStillTrueStaysUp() {
        let done = StellaRingTurnEnd(.completed, at: t0)
        XCTAssertEqual(StellaRingInputs(lastTurn: done).endedByLock(at: t0.addingTimeInterval(1)),
                       StellaRingInputs(lastTurn: done), "nothing was under way: a finished reply stays Done")
        XCTAssertEqual(StellaRingInputs(activity: .attention).endedByLock(at: t0), StellaRingInputs(activity: .attention))

        let waiting = StellaRingInputs(activity: .thinking, approvalsWaiting: 1).endedByLock(at: t0)
        XCTAssertEqual(StellaRingPresence.resolve(waiting, now: t0).snapshot.phase, .waitingForApproval,
                       "an approval is still waiting after the lock")
        let working = StellaRingInputs(activity: .speaking, agentTasks: 2).endedByLock(at: t0)
        XCTAssertEqual(StellaRingPresence.resolve(working, now: t0).snapshot.phase, .agentWorking,
                       "background work is still under way after the lock")
        let offline = StellaRingInputs(activity: .thinking, problem: .offline).endedByLock(at: t0)
        XCTAssertEqual(StellaRingPresence.resolve(offline, now: t0).snapshot.phase, .error)
    }

    // MARK: Locked: the app may be suspended, so nothing is left up that it would have to clear

    func testOnlyWhatIsStillTrueWithoutTheAppOutlivesTheLock() {
        let outlive = StellaRingPhase.allCases.filter(\.outlivesLock)
        XCTAssertEqual(Set(outlive), [.waitingForApproval, .agentWorking, .error])
    }

    func testLockingMidReplyTakesTheRingAwayAtOnceAndItStaysAway() {
        var driver = StellaRingLiveDriver()
        _ = driver.report(.init(activity: .thinking), now: t0)
        var step = driver.report(driver.inputs, locked: true, now: t0.addingTimeInterval(2))
        XCTAssertEqual(step.action, .end, "the reply stopped with the lock; the ring does not stay to say so")
        XCTAssertNil(step.recheckAt, "nothing is left that the app would have to come back for")
        XCTAssertEqual(driver.inputs.lastTurn, .init(.stoppedOnLeaving, at: t0.addingTimeInterval(2)))

        // A console still winding down keeps reporting; none of it raises the ring again.
        for late in [StellaRingInputs(activity: .thinking), .init(activity: .speaking), .init(),
                     .init(lastTurn: .init(.completed, at: t0.addingTimeInterval(3)))] {
            step = driver.report(late, locked: true, now: t0.addingTimeInterval(3))
            XCTAssertEqual(step.action, .none, "\(late)")
            XCTAssertNil(step.recheckAt, "\(late)")
        }
    }

    func testLockingAfterAFinishedReplyOrAtRestTakesTheRingAway() {
        var driver = StellaRingLiveDriver()
        _ = driver.report(.init(activity: .speaking), now: t0)
        _ = driver.report(.init(lastTurn: .init(.completed, at: t0.addingTimeInterval(4))), now: t0.addingTimeInterval(4))
        XCTAssertEqual(driver.report(driver.inputs, locked: true, now: t0.addingTimeInterval(5)).action, .end,
                       "Done is cleared by the app; a locked app cannot be counted on to do it")

        var resting = StellaRingLiveDriver()
        _ = resting.report(.init(activity: .listening), now: t0)
        _ = resting.report(.init(), now: t0.addingTimeInterval(2))
        let step = resting.report(resting.inputs, locked: true, now: t0.addingTimeInterval(3))
        XCTAssertEqual(step.action, .end, "a resting ring is taken away by the app; it does not wait 90 seconds locked")
        XCTAssertNil(step.recheckAt)
    }

    func testWhatIsStillTrueStaysUpThroughTheLock() {
        var waiting = StellaRingLiveDriver()
        _ = waiting.report(.init(activity: .thinking, approvalsWaiting: 1), now: t0)
        var step = waiting.report(waiting.inputs, locked: true, now: t0.addingTimeInterval(1))
        XCTAssertEqual(step.action, .none, "the approval was already showing and is still waiting")
        XCTAssertNil(step.recheckAt)

        var working = StellaRingLiveDriver()
        _ = working.report(.init(activity: .speaking, agentTasks: 2), now: t0)
        let at = t0.addingTimeInterval(1)
        step = working.report(working.inputs, locked: true, now: at)
        XCTAssertEqual(step.action, .update(.init(phase: .agentWorking, detail: "2 tasks in the background", agentTasks: 2),
                                            staleAfter: at.addingTimeInterval(120)),
                       "speaking stopped; the background work is what is left, and it goes out of date if the app is suspended")

        var offline = StellaRingLiveDriver()
        _ = offline.report(.init(activity: .thinking), now: t0)
        step = offline.report(.init(activity: .thinking, problem: .offline), locked: true, now: at)
        XCTAssertEqual(step.action.snapshotPhase, .error)
    }

    func testUnlockingLetsTheRingFollowTheConsoleAgain() {
        var driver = StellaRingLiveDriver()
        _ = driver.report(.init(activity: .thinking), now: t0)
        _ = driver.report(driver.inputs, locked: true, now: t0.addingTimeInterval(2))
        // Back in the app within the four seconds: the console says what happened.
        var step = driver.report(driver.inputs, now: t0.addingTimeInterval(4))
        XCTAssertEqual(step.action, .start(.init(phase: .interrupted, detail: "Stopped when you left NetRunner"), staleAfter: nil))
        step = driver.report(.init(activity: .listening), now: t0.addingTimeInterval(5))
        XCTAssertEqual(step.action.snapshotPhase, .listening)
        XCTAssertFalse(driver.locked)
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

private extension StellaRingLivePolicy.Action {
    var snapshotPhase: StellaRingPhase? {
        switch self {
        case .start(let snapshot, _), .update(let snapshot, _): snapshot.phase
        case .none, .end: nil
        }
    }
}
