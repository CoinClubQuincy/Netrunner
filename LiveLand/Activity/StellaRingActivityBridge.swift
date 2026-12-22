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
    private var recheck: Task<Void, Never>?
    private var pipeline: Task<Void, Never>?
    #if canImport(ActivityKit)
    private var activity: Activity<StellaRingActivityAttributes>?
    private var watcher: Task<Void, Never>?
    private var clearedLeftovers = false
    #endif

    /// The console's reading of Stella changed.
    func report(_ inputs: StellaRingInputs) {
        apply(driver.report(inputs, now: Date()))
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
