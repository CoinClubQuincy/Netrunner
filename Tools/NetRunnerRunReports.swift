import Foundation

// Run progress for Stella (cohesion C3). The run store calls this observer after every real
// run-store event; it turns the durable run log (and the store's own dispatch outcomes) into
// at most one short plain-language line per meaningful change, appends it to a durable
// per-plan report log, and posts `.nrRunReport` once. Nothing here is synthesized: every line
// comes from a logged event or an outcome the store actually returned. A report already in
// the per-plan log is never posted again (relaunch, reconcile, repeated sync).

extension Notification.Name {
    /// userInfo: "planID" UUID, "id" UUID (stable per report), "title" String (plan title),
    /// "text" String (the one line), "final" Bool (the run reached a terminal state), "kind" String.
    static let nrRunReport = Notification.Name("netrunner.runReport")
}

struct NetRunnerRunReport: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case started, evaluationFailed, buildFailed, evaluationPassed, finished
        case stopped, needsOwner, macUnreachable
        /// Not posted: marks where reporting began for a run first seen after launch.
        case baseline
    }
    var id: UUID
    var planID: UUID
    /// Identifies one run log (its `started` time, ms); a new run after New run gets a new key.
    var runKey: String
    /// Highest run-log seq this record covers.
    var seq: Int
    var kind: Kind
    var title: String
    var text: String
    var final: Bool
    var at: Date
}

// MARK: - Pure text (unit-testable: no files, no UI)

enum NetRunnerRunReportText {
    struct Line: Equatable, Sendable {
        var seq: Int
        var kind: NetRunnerRunReport.Kind
        var text: String
        var final: Bool
    }

    static func runKey(_ events: [NetRunnerRunEvent]) -> String? {
        guard let first = events.first, first.kind == .started else { return nil }
        return String(Int((first.at.timeIntervalSince1970 * 1000).rounded()))
    }

    /// Plain reason from recorded evidence ("claude: fail. 3 tests failing" -> "3 tests failing").
    static func reason(_ evidence: String?) -> String {
        var s = (evidence ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["claude: fail.", "claude: pass.", "claude: fail", "claude: pass"] where s.lowercased().hasPrefix(prefix) {
            s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines); break
        }
        if s.lowercased() == "owner: failed" { return "you marked it failed" }
        if s.lowercased() == "owner: passed" { return "you marked it passed" }
        s = s.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        if s.count > 140 { s = String(s.prefix(139)) + "…" }
        return s.isEmpty ? "no reason given" : s
    }

    private static func isEvaluation(_ node: NetRunnerGraphNode?) -> Bool {
        guard let node else { return false }
        return node.role == .evaluator || node.kind == .end
    }

    /// Report lines for log events with seq > `cursor`. The whole log is scanned so loop numbers
    /// are right; only events after the cursor produce lines. Silent events: attempt starts,
    /// dispatch markers, build cards passing, re-entry after interruption.
    static func fromLog(graph: NetRunnerGoalGraph, events: [NetRunnerRunEvent], after cursor: Int,
                        maxLoops: Int) -> [Line] {
        let title = graph.title
        func node(_ id: UUID?) -> NetRunnerGraphNode? { graph.nodes.first { $0.id == id } }
        var out: [Line] = []
        var loops = 0
        var lastFinished: NetRunnerRunEvent?
        for e in events {
            let emit = e.seq > cursor
            switch e.kind {
            case .started:
                if emit { out.append(.init(seq: e.seq, kind: .started, text: "\(title): run started.", final: false)) }
            case .attemptStarted, .endCheck, .dispatched, .expertPlan:
                break
            case .attemptFinished:
                lastFinished = e
            case .edge:
                guard let edge = graph.edges.first(where: { $0.id == e.edge }) else { continue }
                let feedback = edge.condition == .failure || edge.condition == .reassess
                if feedback { loops += 1 }
                guard emit, e.note == nil, let finished = lastFinished, finished.node == e.node else { continue }
                let from = node(finished.node)
                let to = node(edge.to)?.title ?? "the previous card"
                if finished.result?.outcome == .failure && feedback {
                    let why = reason(finished.result?.evidence)
                    if isEvaluation(from) {
                        out.append(.init(seq: e.seq, kind: .evaluationFailed,
                                         text: "\(title): evaluation failed on loop \(loops) — \(why); sent back to \(to).", final: false))
                    } else {
                        out.append(.init(seq: e.seq, kind: .buildFailed,
                                         text: "\(title): \(from?.title ?? "a card") failed on loop \(loops) — \(why); sent back to \(to).", final: false))
                    }
                } else if finished.result?.outcome == .success && isEvaluation(from) {
                    out.append(.init(seq: e.seq, kind: .evaluationPassed,
                                     text: "\(title): evaluation passed on \(from?.title ?? "the check"); moving on to \(to).", final: false))
                }
            case .finished:
                guard emit else { continue }
                let last = lastFinished?.result?.outcome == .failure ? " Last result: \(reason(lastFinished?.result?.evidence))." : ""
                let text: String
                switch e.status ?? .blocked {
                case .accepted: text = "\(title): end condition met — the run is accepted."
                case .budgetExhausted:
                    text = "\(title): stopped — the run's budget is used up (loops \(loops)/\(maxLoops))." + last
                case .blocked: text = "\(title): stopped — no path forward from \(node(e.node)?.title ?? "this card")." + last
                case .endConditionChanged: text = "\(title): stopped — the end condition was changed; review the plan before running again."
                case .journalFailed: text = "\(title): stopped — the run log could not be saved."
                case .running, .reconcileRequired: continue
                }
                out.append(.init(seq: e.seq, kind: .finished, text: text, final: true))
            }
        }
        return out
    }

    /// A store outcome that is not in the run log (Stop, owner needed, Mac unreachable).
    static func outcome(_ kind: NetRunnerRunReport.Kind, title: String, card: String?, detail: String) -> String {
        let on = card.map { " on \($0)" } ?? ""
        switch kind {
        case .stopped: return "\(title): stopped\(on). \(detail)"
        case .macUnreachable: return "\(title): the Mac could not be reached\(on). \(detail)"
        default: return "\(title): needs you\(on) — \(detail)"
        }
    }

    /// Transport errors: a cancelled request is the owner's Stop; any other URL error means the
    /// Mac could not be reached. Nil for anything else (the caller decides; app error types are
    /// mapped in the run store so this file stays Foundation-only for standalone tests).
    static func classify(_ error: Error) -> NetRunnerRunReport.Kind? {
        if error is CancellationError { return .stopped }
        if let u = error as? URLError { return u.code == .cancelled ? .stopped : .macUnreachable }
        return nil
    }
}

// MARK: - Multi-Terminal pane status (pure)

enum NetRunnerAgentPaneStatus: Equatable, Sendable {
    case empty, running, idle, stopped, waitingForApproval
    case failed(String)

    var label: String {
        switch self {
        case .empty: return "Empty — nothing sent yet"
        case .running: return "Running"
        case .idle: return "Idle"
        case .stopped: return "Stopped"
        case .waitingForApproval: return "Waiting for your approval"
        case .failed(let why): return "Failed — " + why
        }
    }

    /// From the session's real state only: the store's running set, the last agent turn's text
    /// (markers written by the session store), and whether this session's card awaits the owner.
    static func of(hasTurns: Bool, lastAgentText: String?, isRunning: Bool, awaitingOwner: Bool) -> Self {
        if isRunning { return .running }
        if awaitingOwner { return .waitingForApproval }
        guard hasTurns else { return .empty }
        let text = (lastAgentText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix("[stopped by owner]") { return .stopped }
        if text.contains("[The Mac no longer accepts this phone") { return .failed("the Mac no longer accepts this phone") }
        if text.contains("[Mac gateway returned HTTP") { return .failed("the Mac gateway refused the request") }
        if text.contains("[connection to the Mac lost") { return .failed("connection to the Mac lost") }
        if lastAgentText != nil && text.isEmpty { return .failed("no reply received") }
        return .idle
    }
}

// MARK: - Observer (durable log + notification)

@MainActor
final class NetRunnerRunReports {
    static let shared = NetRunnerRunReports()
    private var cache: [UUID: [NetRunnerRunReport]] = [:]

    private static func url(_ planID: UUID) throws -> URL {
        let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("NetRunnerRunReports", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return dir.appendingPathComponent(planID.uuidString + ".jsonl")
    }

    /// The durable report log for one plan, oldest first.
    func reports(for planID: UUID) -> [NetRunnerRunReport] {
        if let c = cache[planID] { return c }
        var list: [NetRunnerRunReport] = []
        if let url = try? Self.url(planID), let text = try? String(contentsOf: url, encoding: .utf8) {
            let d = JSONDecoder(); d.dateDecodingStrategy = .millisecondsSince1970
            list = text.split(separator: "\n").compactMap { try? d.decode(NetRunnerRunReport.self, from: Data($0.utf8)) }
        }
        cache[planID] = list
        return list
    }

    /// Writes before posting; a report that cannot be saved is not posted (it could repeat later).
    private func record(_ r: NetRunnerRunReport) -> Bool {
        var list = reports(for: r.planID)
        list.append(r)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .millisecondsSince1970; enc.outputFormatting = .sortedKeys
        do {
            let url = try Self.url(r.planID)
            if list.count > 300 {
                list = Array(list.suffix(200))
                let body = try list.map { String(decoding: try enc.encode($0), as: UTF8.self) }.joined(separator: "\n") + "\n"
                try Data(body.utf8).write(to: url, options: .atomic)
            } else {
                var line = try enc.encode(r); line.append(0x0A)
                if FileManager.default.fileExists(atPath: url.path) {
                    let h = try FileHandle(forWritingTo: url)
                    defer { try? h.close() }
                    try h.seekToEnd(); try h.write(contentsOf: line)
                } else {
                    try line.write(to: url, options: .atomic)
                }
            }
        } catch { return false }
        cache[r.planID] = list
        return true
    }

    private func post(_ r: NetRunnerRunReport) {
        guard record(r), r.kind != .baseline else { return }
        NotificationCenter.default.post(name: .nrRunReport, object: nil,
                                        userInfo: ["planID": r.planID, "id": r.id, "title": r.title,
                                                   "text": r.text, "final": r.final, "kind": r.kind.rawValue])
    }

    private func cursor(planID: UUID, runKey: String) -> Int? {
        reports(for: planID).filter { $0.runKey == runKey }.map(\.seq).max()
    }

    /// A run the owner just started: report from its first event.
    func runStarted(graph: NetRunnerGoalGraph, run: NetRunnerGraphRun) { sync(graph: graph, run: run, fromStart: true) }

    /// Report what the run log gained since the last report. A run first seen without a start
    /// (loaded from disk after launch) is baselined silently, so old history is never re-sent.
    func sync(graph: NetRunnerGoalGraph, run: NetRunnerGraphRun, fromStart: Bool = false) {
        let events = run.events
        guard let key = NetRunnerRunReportText.runKey(events), let lastSeq = events.last?.seq else { return }
        guard let from = cursor(planID: graph.id, runKey: key) ?? (fromStart ? 0 : nil) else {
            post(.init(id: UUID(), planID: graph.id, runKey: key, seq: lastSeq, kind: .baseline, title: graph.title,
                       text: "", final: false, at: Date()))
            return
        }
        for line in NetRunnerRunReportText.fromLog(graph: run.graph, events: events, after: from, maxLoops: run.budget.maxLoops) {
            post(.init(id: UUID(), planID: graph.id, runKey: key, seq: line.seq, kind: line.kind, title: graph.title,
                       text: line.text, final: line.final, at: Date()))
        }
    }

    /// A store outcome outside the run log. At most one per kind for the same log position.
    func outcome(graph: NetRunnerGoalGraph, run: NetRunnerGraphRun, kind: NetRunnerRunReport.Kind, card: String?, detail: String) {
        sync(graph: graph, run: run)
        let events = run.events
        guard let key = NetRunnerRunReportText.runKey(events), let lastSeq = events.last?.seq else { return }
        guard !reports(for: graph.id).contains(where: { $0.runKey == key && $0.seq == lastSeq && $0.kind == kind }) else { return }
        post(.init(id: UUID(), planID: graph.id, runKey: key, seq: lastSeq, kind: kind, title: graph.title,
                   text: NetRunnerRunReportText.outcome(kind, title: graph.title, card: card, detail: detail),
                   final: false, at: Date()))
    }
}
