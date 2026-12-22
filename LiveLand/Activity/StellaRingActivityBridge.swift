import Foundation

#if canImport(ActivityKit)
import ActivityKit
#endif

/// Shows Stella's ring as a Live Activity. All decisions (when the ring appears, changes,
/// goes out of date and leaves) are made by `StellaRingLiveDriver`; this class only carries
/// them out with ActivityKit, in order.
///
/// The ring is an indication. It carries no buttons: nothing can be approved or run from the
/// Lock Screen or the Dynamic Island. Tapping it opens NetRunner.
///
/// iOS decides where and whether a Live Activity is shown, and the owner can turn Live
/// Activities off for NetRunner in Settings. When the ring cannot be shown, nothing else in
/// the app changes.
@MainActor
final class StellaRingLiveActivity {
    static let shared = StellaRingLiveActivity()

    private var driver = StellaRingLiveDriver()
    private var lockObserver: NSObjectProtocol?
    private var recheck: Task<Void, Never>?
    private var pipeline: Task<Void, Never>?
    #if canImport(ActivityKit)
    private var activity: Activity<StellaRingActivityAttributes>?
    private var watcher: Task<Void, Never>?
    private var clearedLeftovers = false
    #endif

    private init() {
        // NetRunner announces its own lock. A recording or a reply under way stops with it,
        // and iOS may suspend the app at any moment afterwards. The ring is settled now: it
        // leaves unless an approval, background work or a problem is still there to show.
        lockObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name("NetRunnerInferenceSessionRevoked"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.appLocked() }
        }
    }

    /// The console's reading of Stella changed. While NetRunner is locked nothing is being
    /// recorded, written or spoken, whatever a console that is still winding down reports.
    /// The UI-test fixture is exempt: it exists to photograph every state after leaving the app,
    /// and it exists only in a Debug simulator build (`StellaRingDemo.state` is nil elsewhere).
    func report(_ inputs: StellaRingInputs, heldByFixture: Bool = false) {
        let now = Date()
        let held = heldByFixture && StellaRingDemo.state != nil
        apply(driver.report(inputs, locked: !held && !StellaAppLock.shared.unlocked, now: now))
    }

    private func appLocked() {
        guard StellaRingDemo.state == nil else { return }
        apply(driver.report(driver.inputs, locked: true, now: Date()))
    }

    /// The reading the ring is built from, for surfaces inside the app.
    var inputs: StellaRingInputs { driver.inputs }

    private func tick() {
        apply(driver.tick(now: Date()))
    }

    private func apply(_ step: StellaRingLiveDriver.Step) {
        recheck?.cancel()
        recheck = nil
        switch step.action {
        case .none:
            break
        case .start(let snapshot, let staleAfter):
            enqueue { await $0.start(snapshot, staleAfter: staleAfter) }
        case .update(let snapshot, let staleAfter):
            enqueue { await $0.update(snapshot, staleAfter: staleAfter) }
        case .end:
            enqueue { await $0.end() }
        }
        guard let at = step.recheckAt else { return }
        recheck = Task { [weak self] in
            let wait = max(0.05, at.timeIntervalSinceNow)
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.tick()
        }
    }

    /// ActivityKit calls are asynchronous; run them one at a time in the order decided.
    private func enqueue(_ work: @escaping @MainActor (StellaRingLiveActivity) async -> Void) {
        let previous = pipeline
        pipeline = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await work(self)
        }
    }

    private func start(_ snapshot: StellaRingSnapshot, staleAfter: Date?) async {
        #if canImport(ActivityKit)
        await clearLeftovers()
        // The ring starts only from the unlocked, frontmost app, and gives way to the LIVE
        // voice session's own activity so the island never shows two of Stella.
        guard ActivityAuthorizationInfo().areActivitiesEnabled,
              (try? StellaAppLock.sessionTicket()) != nil,
              Activity<LiveLandActivityAttributes>.activities.isEmpty else {
            driver.surfaceLost()
            return
        }
        do {
            let started = try Activity.request(
                attributes: StellaRingActivityAttributes(startedAt: Date()),
                content: content(snapshot, staleAfter: staleAfter),
                pushType: nil
            )
            activity = started
            watch(started)
        } catch {
            print("[StellaRing] could not start: \(error.localizedDescription)")
            driver.surfaceLost()
        }
        #else
        driver.surfaceLost()
        #endif
    }

    private func update(_ snapshot: StellaRingSnapshot, staleAfter: Date?) async {
        #if canImport(ActivityKit)
        guard let activity else {
            driver.surfaceLost()
            return
        }
        guard Activity<LiveLandActivityAttributes>.activities.isEmpty else {
            await end()
            driver.surfaceLost()
            return
        }
        await activity.update(content(snapshot, staleAfter: staleAfter))
        #endif
    }

    private func end() async {
        #if canImport(ActivityKit)
        watcher?.cancel()
        watcher = nil
        guard let ending = activity else { return }
        activity = nil
        await ending.end(content(.idle, staleAfter: nil), dismissalPolicy: .immediate)
        #endif
    }

    #if canImport(ActivityKit)
    private func content(_ snapshot: StellaRingSnapshot, staleAfter: Date?) -> ActivityContent<StellaRingSnapshot> {
        // Among several Live Activities, the one that needs the owner is shown first.
        let relevance: Double
        switch snapshot.phase {
        case .waitingForApproval: relevance = 100
        case .error: relevance = 80
        case .listening, .speaking, .processing: relevance = 60
        case .agentWorking, .interrupted, .completed: relevance = 40
        case .idle: relevance = 10
        }
        return ActivityContent(state: snapshot, staleDate: staleAfter, relevanceScore: relevance)
    }

    /// A ring left on screen by an earlier run of the app describes nothing this run knows.
    private func clearLeftovers() async {
        guard !clearedLeftovers else { return }
        clearedLeftovers = true
        for old in Activity<StellaRingActivityAttributes>.activities where old.id != activity?.id {
            await old.end(nil, dismissalPolicy: .immediate)
        }
    }

    /// If the owner swipes the ring away or the system ends it, forget it; the next state
    /// that is not rest may raise it again.
    private func watch(_ started: Activity<StellaRingActivityAttributes>) {
        watcher?.cancel()
        watcher = Task { [weak self] in
            for await state in started.activityStateUpdates {
                guard !Task.isCancelled else { return }
                if state == .dismissed || state == .ended {
                    self?.lost(started.id)
                    return
                }
            }
        }
    }

    private func lost(_ id: String) {
        guard activity?.id == id else { return }
        activity = nil
        watcher = nil
        driver.surfaceLost()
    }
    #endif
}

/// Holds the ring in one state for simulator UI tests (`-NRRingDemo <state>`), so each state
/// can be photographed in the Dynamic Island and on the Lock Screen. Compiled only into Debug
/// simulator builds; on a device the ring always follows the console.
enum StellaRingDemo {
    /// The state a UI test asked for, or nil in normal use.
    static var state: StellaRingPhase? {
        #if DEBUG && targetEnvironment(simulator)
        return UserDefaults.standard.string(forKey: "NRRingDemo").flatMap(StellaRingPhase.init(rawValue:))
        #else
        return nil
        #endif
    }

    /// The console readings that produce a state. Rest ("idle") is shown only after something
    /// else, so it is reached through "listening".
    static func readings(for state: StellaRingPhase, now: Date) -> [StellaRingInputs] {
        switch state {
        case .idle: [StellaRingInputs(activity: .listening), StellaRingInputs()]
        case .listening: [StellaRingInputs(activity: .listening)]
        case .processing: [StellaRingInputs(activity: .thinking)]
        case .speaking: [StellaRingInputs(activity: .speaking)]
        case .interrupted: [StellaRingInputs(lastTurn: StellaRingTurnEnd(.interrupted, at: now))]
        case .agentWorking: [StellaRingInputs(agentTasks: 2)]
        case .waitingForApproval: [StellaRingInputs(approvalsWaiting: 1)]
        case .completed: [StellaRingInputs(lastTurn: StellaRingTurnEnd(.completed, at: now))]
        case .error: [StellaRingInputs(problem: .offline)]
        }
    }

    @MainActor private static var holding: Task<Void, Never>?

    /// Starts the fixture once per launch if a UI test asked for a state. It is not tied to
    /// the console's view: NetRunner locks when it leaves the foreground and removes that
    /// view, and the photographs are taken after leaving.
    @MainActor
    static func startIfAsked() {
        guard holding == nil, let state else { return }
        holding = Task { await hold(state) }
    }

    /// Runs until cancelled. The reading is sent again every two seconds so that "Done" and
    /// "Interrupted", which normally clear after a few seconds, stay up for the photograph.
    @MainActor
    static func hold(_ state: StellaRingPhase) async {
        // The ring starts only from the unlocked, frontmost app.
        while (try? StellaAppLock.sessionTicket()) == nil {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if Task.isCancelled { return }
        }
        let steps = readings(for: state, now: Date())
        for reading in steps.dropLast() {
            StellaRingLiveActivity.shared.report(reading, heldByFixture: true)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        }
        while !Task.isCancelled {
            if let last = readings(for: state, now: Date()).last { StellaRingLiveActivity.shared.report(last, heldByFixture: true) }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }
}
