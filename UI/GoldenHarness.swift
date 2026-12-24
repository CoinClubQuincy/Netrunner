import Foundation
import SwiftUI
import UIKit

/// Runs the golden requests on the phone against the loaded model, in throwaway chat
/// sessions, with every tool in dry-run mode. Writes Documents/golden-<timestamp>.json
/// (routing, tool calls, argument validity, timings, verdicts; no reply text) and a
/// one-line summary to the perf log. The owner's current conversation is restored after.
@MainActor
final class GoldenHarness: ObservableObject {
    static let shared = GoldenHarness()

    @Published private(set) var running = false
    @Published private(set) var progress = ""
    @Published private(set) var lastSummary: String?

    private struct CaseResult: Codable {
        let id: String
        let category: String
        let passed: Bool
        let checks: [GoldenCheck]
        let turns: [GoldenTurnObservation]
    }

    private struct Report: Codable {
        let startedAt: Date
        let app: String
        let device: String
        let os: String
        let model: String
        let backend: String
        let singlePass: Bool
        let toolsDryRun: Bool
        let passed: Int
        let total: Int
        let byCategory: [String: String]
        let medianFirstTokenMs: Int?
        let medianTotalMs: Int?
        let notCovered: [String]
        let cases: [CaseResult]
    }

    func run(engine: AgentEngine, only: Set<String>? = nil) async {
        guard !running else { return }
        guard engine.isModelReady else { progress = "Model not ready."; return }
        running = true
        defer { running = false }
        let ownerSession = engine.sessionStore.currentSessionID
        engine.flushPendingSessionSave()
        var created: [UUID] = []
        GoldenProbe.begin()
        let started = Date()
        NRPerf.mark("golden.start", "cases=\(GoldenRequests.cases.count)")
        var results: [CaseResult] = []
        let cases = GoldenRequests.cases.filter { only == nil || only!.contains($0.id) }

        for (n, c) in cases.enumerated() {
            progress = "\(n + 1)/\(cases.count) \(c.id)"
            engine.startNewSession()
            created.append(engine.sessionStore.currentSessionID)
            try? await Task.sleep(nanoseconds: 400_000_000)   // let the cache reset finish
            var turns: [GoldenTurnObservation] = []
            var reply = ""
            for (i, text) in c.turns.enumerated() {
                GoldenProbe.promptLabel = "\(c.id)-\(i + 1)"
                if c.reloadBefore.contains(i) {
                    let id = engine.sessionStore.currentSessionID
                    engine.flushPendingSessionSave()
                    engine.startNewSession()
                    created.append(engine.sessionStore.currentSessionID)
                    engine.loadSession(id: id)
                    try? await Task.sleep(nanoseconds: 400_000_000)
                }
                let (obs, text) = await runTurn(engine: engine, text: text)
                turns.append(obs)
                reply = text
                if obs.timedOut { break }
            }
            let checks = GoldenRequests.score(c, turns: turns, reply: reply)
            let ok = checks.allSatisfy(\.passed)
            results.append(CaseResult(id: c.id, category: c.category.rawValue, passed: ok, checks: checks, turns: turns))
            NRPerf.mark("golden.case", "\(c.id) \(ok ? "PASS" : "FAIL") ttft=\(turns.last?.firstTokenMs ?? -1) total=\(turns.last?.totalMs ?? -1)")
        }

        GoldenProbe.end()
        // Restore the owner's conversation and remove the throwaway sessions.
        engine.loadSession(id: ownerSession)
        for id in Set(created) where id != ownerSession { engine.deleteSession(id: id) }

        let passed = results.filter(\.passed).count
        var byCategory: [String: String] = [:]
        for cat in GoldenCase.Category.allCases {
            let r = results.filter { $0.category == cat.rawValue }
            if !r.isEmpty { byCategory[cat.rawValue] = "\(r.filter(\.passed).count)/\(r.count)" }
        }
        let firsts = results.flatMap(\.turns).compactMap(\.firstTokenMs).sorted()
        let totals = results.flatMap(\.turns).map(\.totalMs).sorted()
        let report = Report(
            startedAt: started,
            app: (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") + " (" + (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?") + ")",
            device: Self.deviceModel(), os: UIDevice.current.systemVersion,
            model: engine.catalog.selectedModel.displayName, backend: engine.config.preferredBackend,
            singlePass: HotfixFeatureFlags.singlePassTurns, toolsDryRun: true,
            passed: passed, total: results.count, byCategory: byCategory,
            medianFirstTokenMs: firsts.isEmpty ? nil : firsts[firsts.count / 2],
            medianTotalMs: totals.isEmpty ? nil : totals[totals.count / 2],
            notCovered: ["cross-workspace navigation (UI; measured by the screen tour)",
                         "real tool outcomes (tools run in dry-run mode)",
                         "voice input and spoken output (measured by the voice turn marks)"],
            cases: results)
        let summary = "Golden: \(passed)/\(results.count) passed · " + byCategory.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: " · ")
            + " · median first token \(report.medianFirstTokenMs.map { "\($0) ms" } ?? "n/a")"
        lastSummary = summary
        progress = ""
        NRPerf.mark("golden.done", summary)
        if let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
            try? enc.encode(report).write(to: dir.appendingPathComponent("golden-\(f.string(from: started)).json"))
        }
    }

    /// Sends one message and waits for the turn to finish, timing the first visible token.
    private func runTurn(engine: AgentEngine, text: String) async -> (GoldenTurnObservation, String) {
        // Like the app's send: after a Stop the model may still be finishing a pass, and the
        // engine refuses new turns until it has. Wait for that instead of failing every later
        // case with an instant rejection (run 63: one timeout took down 20 cases).
        let waitStart = Date()
        while engine.stopRequested || engine.isProcessing, Date().timeIntervalSince(waitStart) < 300 {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        let waitedMs = Int(Date().timeIntervalSince(waitStart) * 1000)
        if waitedMs > 200 { NRPerf.mark("golden.stop_wait", "ms=\(waitedMs)") }
        GoldenProbe.resetTurn()
        let base = engine.messages.count
        let t0 = Date()
        var first: Int?
        let task = Task { await engine.processInput(text) }
        let deadline = t0.addingTimeInterval(120)
        var timedOut = false
        while true {
            if first == nil, Self.reply(engine, after: base).isEmpty == false {
                first = Int(Date().timeIntervalSince(t0) * 1000)
            }
            if !engine.isProcessing, Date().timeIntervalSince(t0) > 0.3 {
                await task.value
                if !engine.isProcessing { break }
            }
            if Date() > deadline { timedOut = true; engine.cancelActiveGeneration(); break }
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        let reply = Self.reply(engine, after: base)
        if first == nil, !reply.isEmpty { first = Int(Date().timeIntervalSince(t0) * 1000) }
        var obs = GoldenProbe.turn
        obs.firstTokenMs = first
        obs.totalMs = Int(Date().timeIntervalSince(t0) * 1000)
        obs.timedOut = timedOut
        obs.replyChars = reply.count
        obs.reply = String(reply.prefix(400))
        if engine.messages.count > base {
            obs.notice = GoldenRequests.notice(in: engine.messages[base...].map {
                (role: $0.role == .assistant ? "assistant" : ($0.role == .system ? "system" : "user"),
                 content: $0.content, isSkillCard: $0.skillName != nil)
            })
        }
        return (obs, reply)
    }

    private static func reply(_ engine: AgentEngine, after base: Int) -> String {
        guard engine.messages.count > base else { return "" }
        return engine.messages[base...].last(where: { $0.role == .assistant })?.content
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private static func deviceModel() -> String {
        var s = utsname(); uname(&s)
        return withUnsafeBytes(of: &s.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}

/// Settings › Agent: run the golden requests and see the last summary.
struct GoldenHarnessRow: View {
    let engine: AgentEngine
    @ObservedObject private var harness = GoldenHarness.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Golden requests").font(.subheadline.weight(.semibold))
            Text("\(GoldenRequests.cases.count) test requests: conversation, follow-ups, tool choice, arguments, safety, persistence and speed. Tools run in dry-run mode, so nothing is sent or changed. Your conversation is restored afterwards.")
                .font(.footnote).foregroundStyle(.secondary)
            if harness.running {
                HStack(spacing: 8) { ProgressView(); Text(harness.progress).font(.footnote.monospaced()) }
            } else {
                Button { Task { await harness.run(engine: engine) } } label: {
                    Label("Run golden requests", systemImage: "checklist")
                }
                .buttonStyle(.bordered)
                .disabled(!engine.isModelReady)
            }
            if let s = harness.lastSummary { Text(s).font(.footnote.monospaced()).textSelection(.enabled) }
        }
    }
}


/// Shown only when launched with -NRGolden: progress and the final summary, so the model-lane
/// simulator test (and the owner on the phone) can see when the run is done.
struct NRGoldenStatus: View {
    @ObservedObject private var harness = GoldenHarness.shared
    var body: some View {
        if UserDefaults.standard.bool(forKey: "NRGolden") {
            let text = harness.lastSummary ?? (harness.running ? "Golden \(harness.progress)" : "Golden: waiting for the model")
            Text(text)
                .font(.caption2.monospaced())
                .padding(6)
                .background(.black.opacity(0.7))
                .foregroundStyle(.white)
                .accessibilityIdentifier(harness.lastSummary == nil ? "golden.progress" : "golden.summary")
                .padding(.bottom, 4)
        }
    }
}
