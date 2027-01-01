import Foundation

// Call session logic. A call can stay active while the phone is locked.
// This file does not place a real phone call and does not measure a device.

enum CallPhase: String, Equatable, Sendable {
    case idle
    case active
    case locked
    case ended
}

struct CallLine: Equatable, Sendable {
    var speaker: String
    var text: String
}

struct StellaCallSession: Equatable, Sendable {
    private(set) var phase: CallPhase = .idle
    private(set) var lines: [CallLine] = []
    private(set) var locked = false

    mutating func start() {
        phase = .active
        locked = false
    }

    mutating func lockPhone() {
        guard phase == .active || phase == .locked else { return }
        locked = true
        phase = .locked
    }

    mutating func unlockPhone() {
        guard phase == .locked else { return }
        locked = false
        phase = .active
    }

    mutating func hear(speaker: String, text: String) {
        guard phase == .active || phase == .locked else { return }
        lines.append(CallLine(speaker: speaker, text: text))
    }

    mutating func hangUp() {
        phase = .ended
    }

    var continuesWhileLocked: Bool {
        phase == .locked && locked
    }
}

struct CallAnswerSample: Equatable, Sendable {
    var promptAt: TimeInterval
    var answerAt: TimeInterval
    var locked: Bool

    var delay: TimeInterval { answerAt - promptAt }
}

struct CallMeasureReport: Equatable, Sendable {
    var sampleCount: Int
    var lockedSampleCount: Int
    var medianDelay: TimeInterval
    var p95Delay: TimeInterval
    var callSeconds: TimeInterval
    var deviceMeasured: Bool
}

enum StellaCallMeasure {
    static let lockedCallSeconds: TimeInterval = 600

    /// Summarize answer delays. A harness report is never a device measurement.
    static func report(samples: [CallAnswerSample], callSeconds: TimeInterval, deviceMeasured: Bool) -> CallMeasureReport {
        let delays = samples.map(\.delay).sorted()
        let locked = samples.filter(\.locked).count
        return CallMeasureReport(
            sampleCount: samples.count,
            lockedSampleCount: locked,
            medianDelay: percentile(delays, 0.50),
            p95Delay: percentile(delays, 0.95),
            callSeconds: callSeconds,
            deviceMeasured: deviceMeasured
        )
    }

    static func tooSlow(_ report: CallMeasureReport, budget: TimeInterval) -> Bool {
        report.p95Delay > budget
    }

    private static func percentile(_ sorted: [TimeInterval], _ p: Double) -> TimeInterval {
        guard !sorted.isEmpty else { return 0 }
        let index = min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))
        return sorted[index]
    }
}
