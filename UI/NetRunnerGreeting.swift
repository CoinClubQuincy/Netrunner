import SwiftUI

// C6 — Stella's contextual greeting on open (UX spec: "Ready when you are." plus the real
// state of the owner's work and quick access to the exact place). Every word comes from local
// state read at this moment: saved plans (the same file and cap the Board uses), their run
// logs, Claude Code sessions tagged to a plan, the Mac pairing and Quickhack mode. Nothing is
// sent anywhere; nothing is invented when a store cannot be read.

extension Notification.Name {
    /// Opens one saved plan in a named place.
    /// userInfo: ["planID": UUID, "place": NRGreetingPlace.rawValue] ("board" or "terminal").
    /// Handled by NetRunnerRoot (board: Cyberdeck › Board with the plan selected;
    /// terminal: Multi-Terminal with that project selected and its sessions first).
    static let nrOpenPlanPlace = Notification.Name("netrunner.openPlanPlace")
}

enum NRGreetingPlace: String, Equatable {
    case board, terminal, quickhacks
}

struct NRGreetingItem: Identifiable, Equatable {
    let place: NRGreetingPlace
    let planID: UUID?
    let title: String
    let detail: String
    var id: String { place.rawValue + "-" + (planID?.uuidString ?? "library") }
}

/// What the greeting knows, read from local state. Pure data so the wording is testable.
struct NRGreetingFacts: Equatable {
    struct Plan: Equatable {
        let id: UUID
        let title: String
        /// A run exists and is running or awaiting a result.
        let active: Bool
        /// Why the owner is needed now (stopped run, failed evaluation, lost result, a card
        /// waiting to be sent or allowed to build); nil when nothing waits on the owner.
        let attention: String?
        /// The run reached its end conditions after the previous unlock.
        let finishedSinceUnlock: Bool
        /// Claude Code sessions tagged to this plan exist in Multi-Terminal.
        let hasMacSessions: Bool
    }
    var plans: [Plan] = []
    var plansUnreadable = false
    var macName: String?
    var quickhackEnabled = false
}

enum NRGreeting {
    static let opening = "Ready when you are."
    static let maxItems = 3

    static func sentence(_ f: NRGreetingFacts) -> String {
        var parts = [opening]
        if f.plansUnreadable {
            parts.append("Saved plans couldn’t be read.")
        } else if !f.plans.isEmpty {
            let n = f.plans.count
            let active = f.plans.filter(\.active).count
            var line = capitalized(count(n)) + (n == 1 ? " plan is" : " plans are") + " on the Board"
            if active > 0 { line += ", " + count(active) + " active" }
            parts.append(line + ".")
        }
        if let mac = f.macName {
            parts.append("Your Mac “\(mac)” is paired.")
        } else if !f.plans.isEmpty {
            parts.append("No Mac is paired.")
        }
        let waiting = f.plans.filter { $0.attention != nil }.count
        if waiting > 0 {
            parts.append(capitalized(count(waiting)) + (waiting == 1 ? " plan needs you." : " plans need you."))
        }
        let finished = f.plans.filter(\.finishedSinceUnlock).count
        if finished > 0 {
            parts.append(capitalized(count(finished)) + (finished == 1 ? " run" : " runs")
                         + " finished since your last unlock.")
        }
        return parts.joined(separator: " ")
    }

    /// Up to three places, most urgent first: plans that need the owner, runs that finished
    /// since the last unlock, active plans with Mac sessions; the last slot is kept for the
    /// Quickhack library when Quickhack mode is on. One item per plan.
    static func items(_ f: NRGreetingFacts) -> [NRGreetingItem] {
        var out: [NRGreetingItem] = []
        var used = Set<UUID>()
        func add(_ plan: NRGreetingFacts.Plan, _ place: NRGreetingPlace, _ detail: String) {
            guard used.insert(plan.id).inserted else { return }
            out.append(NRGreetingItem(place: place, planID: plan.id, title: plan.title, detail: detail))
        }
        for p in f.plans { if let why = p.attention { add(p, .board, why + " · Board") } }
        for p in f.plans where p.finishedSinceUnlock { add(p, .board, "Finished since your last unlock · Board") }
        for p in f.plans where p.active && p.hasMacSessions { add(p, .terminal, "Claude Code sessions · Multi-Terminal") }
        let planSlots = f.quickhackEnabled ? maxItems - 1 : maxItems
        var items = Array(out.prefix(planSlots))
        if f.quickhackEnabled {
            items.append(NRGreetingItem(place: .quickhacks, planID: nil, title: "Quickhacks", detail: "Library"))
        }
        return items
    }

    static func count(_ n: Int) -> String {
        let words = ["no", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"]
        return n >= 0 && n < words.count ? words[n] : String(n)
    }

    private static func capitalized(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

    // MARK: Reading local state

    /// The plans the Board shows: same file, same validation, same 24-plan cap as
    /// NRWorkspaceModel.reload, but a read failure is reported instead of shown as "no plans".
    @MainActor
    static func savedPlans() throws -> [NetRunnerGoalGraph] {
        let file = try NRWorkspaceModel.storeURL()
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let data = try Data(contentsOf: file)
        guard data.count <= 8 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
        let stored = try JSONDecoder().decode([NetRunnerGoalGraph].self, from: data)
        try stored.forEach { try $0.validate() }
        return Array(stored.prefix(24))
    }

    @MainActor
    static func facts(graphs: [NetRunnerGoalGraph], plansUnreadable: Bool, previousUnlock: Date?,
                      quickhackEnabled: Bool) -> NRGreetingFacts {
        let runs = NetRunnerRunStore.shared
        let sessions = NetRunnerAgentSessionStore.shared.sessions
        let plans = graphs.map { g -> NRGreetingFacts.Plan in
            let tagged = sessions.contains { $0.projectID == g.id }
            guard let r = runs.run(for: g) else {
                return .init(id: g.id, title: g.title, active: false, attention: nil,
                             finishedSinceUnlock: false, hasMacSessions: tagged)
            }
            let s = r.state
            let active = s.status == .running || s.status == .reconcileRequired
            var attention: String?
            var finished = false
            switch s.status {
            case .accepted:
                let at = r.events.last(where: { $0.kind == .finished && $0.status == .accepted })?.at
                if let at, let previousUnlock { finished = at > previousUnlock }
            case .blocked, .budgetExhausted, .endConditionChanged, .journalFailed:
                attention = s.status.title
            case .reconcileRequired:
                // Out with Claude Code right now, or running on its own: nothing waits on the owner.
                let busy = runs.autoRunning.contains(g.id) || (s.pendingAttempt.map { runs.dispatching.contains($0) } ?? false)
                guard !busy else { break }
                let pendingNode = r.graph.nodes.first(where: { $0.id == s.pendingAttempt })
                let lastOutcome = r.events.last(where: { $0.kind == .attemptFinished })
                let lastNode = r.graph.nodes.first(where: { $0.id == lastOutcome?.node })
                if lastOutcome?.result?.outcome == .failure, lastNode?.role == .evaluator || lastNode?.kind == .end {
                    attention = "Evaluation failed"
                } else if s.pendingDispatched {
                    attention = "Result lost; check and decide"
                } else if pendingNode?.role == .executor, pendingNode?.kind == .middle, runs.activeGrant(for: g) == nil {
                    attention = "Waiting for build approval or a send"
                } else {
                    attention = "Next card waits for you"
                }
            case .running:
                break
            }
            return .init(id: g.id, title: g.title, active: active, attention: attention,
                         finishedSinceUnlock: finished, hasMacSessions: tagged)
        }
        return NRGreetingFacts(plans: plans, plansUnreadable: plansUnreadable,
                               macName: NetRunnerAgentSessionStore.pairedMac()?.binding.name,
                               quickhackEnabled: quickhackEnabled)
    }

    /// Opens the item's exact place through the root's notifications.
    @MainActor
    static func open(_ item: NRGreetingItem) {
        switch item.place {
        case .quickhacks:
            NotificationCenter.default.post(name: .nrOpenQuickhack, object: nil)
        case .board, .terminal:
            guard let id = item.planID else { return }
            NotificationCenter.default.post(name: .nrOpenPlanPlace, object: nil,
                                            userInfo: ["planID": id, "place": item.place.rawValue])
        }
    }
}

/// The greeting itself: one sentence and up to three places. Shown on Stella's opening
/// (empty conversation) inside StellaBriefingView. Shows nothing until the state is read.
struct NRGreetingCard: View {
    private struct Refresh: Equatable {
        let phase: ScenePhase
        let runs: Int
        let sessions: Int
        let plans: Int
        let quickhack: Bool
    }

    @ObservedObject private var runs = NetRunnerRunStore.shared
    @ObservedObject private var agents = NetRunnerAgentSessionStore.shared
    @AppStorage("netrunner.quickhack.enabled") private var quickhackEnabled = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var facts: NRGreetingFacts?
    @State private var plansRevision = 0

    private var previousUnlock: Date? {
        UserDefaults.standard.object(forKey: "netrunner.lock.previousUnlockAt") as? Date
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let facts {
                Text(NRGreeting.sentence(facts))
                    .font(.body)
                    .foregroundStyle(Theme.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("stella.greeting")
                ForEach(NRGreeting.items(facts)) { item in
                    itemButton(item)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nrSavedGraphs)) { _ in
            plansRevision += 1
        }
        .task(id: Refresh(phase: scenePhase, runs: runs.revision, sessions: agents.sessions.count,
                          plans: plansRevision, quickhack: quickhackEnabled)) {
            if scenePhase == .active { load() }
        }
    }

    private func load() {
        guard let ticket = try? StellaAppLock.sessionTicket() else { facts = nil; return }
        var graphs: [NetRunnerGoalGraph] = []
        var unreadable = false
        do { graphs = try NRGreeting.savedPlans() } catch { unreadable = true }
        let next = NRGreeting.facts(graphs: graphs, plansUnreadable: unreadable,
                                    previousUnlock: previousUnlock, quickhackEnabled: quickhackEnabled)
        guard (try? StellaAppLock.validateTicket(ticket)) != nil else { facts = nil; return }
        facts = next
        PromptBuilder.liveStateNote = (NRGreeting.sentence(next), Date())
    }

    private func itemButton(_ item: NRGreetingItem) -> some View {
        Button { NRGreeting.open(item) } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol(item.place))
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.textPrimary).lineLimit(1)
                    Text(item.detail).font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.textSecondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(minHeight: 44)
            .background(Theme.bgElevated, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.border))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.title)
        .accessibilityValue(item.detail)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("stella.greeting." + item.place.rawValue)
    }

    private func symbol(_ place: NRGreetingPlace) -> String {
        switch place {
        case .board: return "rectangle.split.3x1"
        case .terminal: return "terminal"
        case .quickhacks: return "hexagon"
        }
    }
}
