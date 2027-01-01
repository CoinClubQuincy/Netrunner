import Foundation

public enum FactBucket: String, Codable, Sendable {
    case live, stuck, needsPerson, unknown
}

/// One fact Stella may speak. Age is computed from `observedAt`. Unknown stays unknown.
public struct Fact: Equatable, Codable, Sendable {
    public var id: String
    public var text: String
    public var source: String
    public var observedAt: Date
    public var bucket: FactBucket
    public var known: Bool

    public init(id: String, text: String, source: String, observedAt: Date, bucket: FactBucket, known: Bool) {
        self.id = id
        self.text = text
        self.source = source
        self.observedAt = observedAt
        self.bucket = bucket
        self.known = known
    }

    public func age(now: Date) -> TimeInterval {
        max(0, now.timeIntervalSince(observedAt))
    }

    public func agePhrase(now: Date) -> String {
        guard known else { return "unknown" }
        let seconds = Int(age(now: now).rounded(.down))
        if seconds < 60 {
            return seconds == 1 ? "1 second ago" : "\(seconds) seconds ago"
        }
        let minutes = seconds / 60
        if minutes < 60 {
            return minutes == 1 ? "1 minute ago" : "\(minutes) minutes ago"
        }
        let hours = minutes / 60
        if hours < 48 {
            return hours == 1 ? "1 hour ago" : "\(hours) hours ago"
        }
        let days = hours / 24
        return days == 1 ? "1 day ago" : "\(days) days ago"
    }

    public func spoken(now: Date) -> String {
        if !known { return "\(text): unknown" }
        return "\(text) (\(agePhrase(now: now)), source \(source))"
    }
}

public struct Briefing: Equatable, Sendable {
    public var person: PersonID
    public var live: [Fact]
    public var stuck: [Fact]
    public var needsPerson: [Fact]
    public var unknown: [Fact]

    public init(person: PersonID, live: [Fact], stuck: [Fact], needsPerson: [Fact], unknown: [Fact]) {
        self.person = person
        self.live = live
        self.stuck = stuck
        self.needsPerson = needsPerson
        self.unknown = unknown
    }

    public static func unreachable(person: PersonID, now: Date) -> Briefing {
        Briefing(
            person: person,
            live: [],
            stuck: [],
            needsPerson: [],
            unknown: [
                Fact(
                    id: "arc.unreachable",
                    text: "ARC did not answer",
                    source: "netrunner.front-door",
                    observedAt: now,
                    bucket: .unknown,
                    known: false
                )
            ]
        )
    }
}

public enum SharedScreenKind: String, Sendable {
    case live, stuck, needsYou, briefing
}

public struct ScreenRow: Equatable, Sendable {
    public var line: String
    public init(line: String) { self.line = line }
}

public struct SharedScreen: Equatable, Sendable {
    public var kind: SharedScreenKind
    public var title: String
    public var rows: [ScreenRow]
}

public enum SharedScreens {
    public static func render(_ briefing: Briefing, now: Date) -> [SharedScreen] {
        [
            screen(.live, title: "Live", facts: briefing.live, now: now, empty: "Nothing live is known."),
            screen(.stuck, title: "Stuck", facts: briefing.stuck, now: now, empty: "Nothing stuck is known."),
            screen(.needsYou, title: "Needs you", facts: briefing.needsPerson, now: now, empty: "Nothing needs you."),
            briefingScreen(briefing, now: now)
        ]
    }

    private static func screen(_ kind: SharedScreenKind, title: String, facts: [Fact], now: Date, empty: String) -> SharedScreen {
        let rows = facts.isEmpty
            ? [ScreenRow(line: empty)]
            : facts.map { ScreenRow(line: $0.spoken(now: now)) }
        return SharedScreen(kind: kind, title: title, rows: rows)
    }

    private static func briefingScreen(_ briefing: Briefing, now: Date) -> SharedScreen {
        var rows: [ScreenRow] = []
        for fact in briefing.live + briefing.stuck + briefing.needsPerson + briefing.unknown {
            rows.append(ScreenRow(line: fact.spoken(now: now)))
        }
        if rows.isEmpty {
            rows = [ScreenRow(line: "No facts.")]
        }
        return SharedScreen(kind: .briefing, title: "Briefing", rows: rows)
    }
}
