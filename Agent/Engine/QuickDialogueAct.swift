import Foundation

/// Instant, deterministic replacement for the DialogueAct model probe (single-pass turns).
/// On the phone that probe cost a full extra model prefill (1.5-12 s) on every follow-up.
/// These rules only decide how a message relates to the previous tool result; anything
/// they cannot place is treated as conversation and the main reply (which sees history and
/// can call tools itself) handles it.
enum QuickDialogueAct {
    struct Decision: Equatable {
        let act: String          // DialogueAct raw value
        let executeTool: Bool
        let targetsPrevious: Bool
    }

    static func classify(_ text: String) -> Decision {
        let words = text.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "-" }
            .map(String.init)
        let t = words.joined(separator: " ")
        func starts(_ prefixes: [String]) -> Bool { prefixes.contains { t == $0 || t.hasPrefix($0 + " ") } }
        func has(_ phrases: [String]) -> Bool { phrases.contains { " \(t) ".contains(" \($0) ") } }

        if starts(["cancel", "stop", "never mind", "nevermind", "forget it", "don't", "do not"]) {
            return .init(act: "cancel_or_reject", executeTool: false, targetsPrevious: true)
        }
        if has(["again", "refresh", "update it", "re-run", "rerun", "check again", "try again", "latest"]) && words.count <= 8 {
            return .init(act: "refresh_result", executeTool: true, targetsPrevious: true)
        }
        if starts(["no", "not", "actually", "i meant", "instead", "make it", "change it", "use"]) && words.count <= 12 {
            return .init(act: "correct_parameters", executeTool: true, targetsPrevious: true)
        }
        if starts(["and", "what about", "how about", "also", "then", "next"]) && words.count <= 10 {
            return .init(act: "continue_task", executeTool: true, targetsPrevious: true)
        }
        if starts(["why", "explain", "what does that mean", "what do you mean", "how come"]) && words.count <= 12 {
            return .init(act: "explain_last_result", executeTool: false, targetsPrevious: true)
        }
        if starts(["are you sure", "is that right", "is that correct", "really"]) {
            return .init(act: "verify_last_result", executeTool: false, targetsPrevious: true)
        }
        if starts(["translate that", "summarize that", "shorten that", "rewrite that", "make that"]) {
            return .init(act: "transform_last_result", executeTool: false, targetsPrevious: true)
        }
        if starts(["thanks", "thank you", "ok", "okay", "cool", "great", "nice", "hi", "hello", "hey"]) && words.count <= 6 {
            return .init(act: "chitchat", executeTool: false, targetsPrevious: false)
        }
        return .init(act: "new_task", executeTool: true, targetsPrevious: false)
    }

    /// A request to create a Cyberdeck plan owns the turn: the plan's own words ("Steps: …",
    /// "check my calendar module", "health endpoint") describe the work, they are not requests
    /// to those skills. Matching them sent plan requests to the multi-skill planner, which
    /// failed (simulator Journey 3, 11-30).
    static func planRequestOwnsTurn(_ text: String) -> Bool {
        let t = text.lowercased()
        let phrases = ["cyberdeck plan", "make a plan", "create a plan", "new plan called",
                       "plan called", "build plan", "make a cyberdeck", "create a cyberdeck"]
        return phrases.contains { t.contains($0) }
    }

    /// Explicit execution requests must not be converted into another planning turn.
    ///
    /// The multi-skill planner is useful when the owner explicitly asks Stella to
    /// design a Cyberdeck plan. It is the wrong route for commands such as
    /// "deploy this", "fix it now", or "keep working": those requests need the
    /// tool-capable agent path immediately. This gate is deliberately deterministic
    /// so a model cannot reclassify a direct command as a request for more planning.
    static func isExecutionIntent(_ text: String) -> Bool {
        let normalized = text
            .lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !normalized.isEmpty, !planRequestOwnsTurn(normalized) else { return false }

        let actionPhrases = [
            "do it", "do this", "do that", "execute", "run it", "run this", "run that",
            "start it", "start this", "continue", "keep working", "keep going", "proceed",
            "fix it", "fix this", "implement", "build it", "build this", "test it", "test this",
            "deploy", "push", "merge", "release", "ship", "launch", "install", "send it",
            "make the change", "make these changes", "write the code", "right now", "immediately"
        ]

        return actionPhrases.contains { phrase in
            let pattern = "\\b" + NSRegularExpression.escapedPattern(for: phrase) + "\\b"
            return normalized.range(of: pattern, options: .regularExpression) != nil
        }
    }

    /// A reply that says an action was carried out ("Activated X.", "I've sent the email",
    /// "The reminder has been created") on a turn where no tool ran. Simulator Journey 4
    /// (11-30): the model answered "Activated 'Morning check'" with tools off.
    static func claimsExecution(_ reply: String) -> Bool {
        let t = reply.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let verbs = "activated|ran|executed|started|sent|created|scheduled|deleted|removed|saved|booked|paid|pushed|deployed|turned on|turned off|added|launched"
        let patterns = [
            "^(done[.!,]?\\s+)?(\(verbs))\\s+(the|your|a|an|it|that|this|quickhack|plan|reminder|event|revision|'|\"|\u{2018}|\u{201C})",
            "\\bi(?:'ve| have)?\\s+(?:just\\s+|now\\s+|already\\s+|successfully\\s+)?(\(verbs)|run)\\b",
            "\\b(?:has|have)\\s+been\\s+(?:successfully\\s+)?(\(verbs)|run)\\b",
            "\\bsuccessfully\\s+(\(verbs))\\b",
        ]
        return patterns.contains { t.range(of: $0, options: .regularExpression) != nil }
    }

    // MARK: - Deterministic Quickhack commands (hybrid routing)

    /// An unambiguous Quickhack command the app can carry out without the model. Names are
    /// matched against the owner's saved Quickhacks; check words against the supported checks.
    /// Anything that doesn't match exactly returns nil and goes to the model as before.
    enum QuickhackCommand: Equatable {
        case activate(String), run(String), restore(String, Int), create(String, [String])
    }

    static func quickhackCommand(_ text: String, saved: [String]) -> QuickhackCommand? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{2019}", with: "'")
        while let last = t.last, ".!?".contains(last) { t.removeLast() }
        for prefix in ["stella, ", "stella ", "please ", "hey stella, ", "hey stella "] where t.lowercased().hasPrefix(prefix) {
            t = String(t.dropFirst(prefix.count))
        }
        let lower = t.lowercased()
        func strip(_ s: String) -> String {
            var r = s.trimmingCharacters(in: .whitespaces)
            if r.lowercased().hasPrefix("the ") { r = String(r.dropFirst(4)) }
            if r.lowercased().hasPrefix("my ") { r = String(r.dropFirst(3)) }
            for suffix in [" quickhack", " quick hack"] where r.lowercased().hasSuffix(suffix) {
                r = String(r.dropLast(suffix.count))
            }
            return r.trimmingCharacters(in: .whitespaces)
        }
        func savedName(_ candidate: String) -> String? {
            let c = strip(candidate).lowercased()
            return saved.first { $0.lowercased() == c }
        }
        func rest(after verbs: [String]) -> String? {
            for v in verbs where lower.hasPrefix(v + " ") { return String(t.dropFirst(v.count + 1)) }
            return nil
        }

        if let r = rest(after: ["activate", "load", "open"]), let name = savedName(r) { return .activate(name) }
        if let r = rest(after: ["run", "execute"]), let name = savedName(r) { return .run(name) }
        if let r = rest(after: ["restore", "revert", "roll back"]) {
            let pattern = #"^(.*?)\s+(?:back\s+)?to\s+(?:revision|version|rev)\s+(\d+)$"#
            if let m = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
                .firstMatch(in: r, range: NSRange(r.startIndex..., in: r)),
               let nr = Range(m.range(at: 1), in: r), let vr = Range(m.range(at: 2), in: r),
               let name = savedName(String(r[nr])), let n = Int(r[vr]) {
                return .restore(name, n)
            }
        }
        // "Create a Quickhack called X that checks A, B and C"
        let createPattern = #"^(?:create|make|save|add)\s+(?:a\s+)?(?:new\s+)?quick\s?hack\s+(?:called|named)\s+(.+?)\s+(?:that|which|to)\s+(?:checks?|looks? at|tests?)\s+(.+)$"#
        if let m = try? NSRegularExpression(pattern: createPattern, options: .caseInsensitive)
            .firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
           let nr = Range(m.range(at: 1), in: t), let cr = Range(m.range(at: 2), in: t) {
            let name = String(t[nr]).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            let checks = String(t[cr])
                .replacingOccurrences(of: " and ", with: ",")
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                .map { $0.hasPrefix("the ") ? String($0.dropFirst(4)) : $0 }
                .filter { !$0.isEmpty }
            guard !name.isEmpty, name.count <= 60, !checks.isEmpty,
                  !saved.contains(where: { $0.lowercased() == name.lowercased() }),
                  checks.allSatisfy({ quickhackCheckWordIsKnown($0) }) else { return nil }
            return .create(name, checks)
        }
        return nil
    }

    /// Same vocabulary as StellaQuickhackTools.plainWordOperation (kept here so the router
    /// stays a pure function the core tests can exercise).
    static func quickhackCheckWordIsKnown(_ key: String) -> Bool {
        ["storage", "space", "disk", "network", "wifi", "wi-fi", "connect", "clock", "time",
         "notification", "status", "battery", "device"].contains { key.contains($0) }
    }

    enum LoadedQuickhackReply { case run, decline, other }

    /// Reply to "X is loaded … say run it". Short confirmations run it; short refusals don't;
    /// everything else is a normal turn.
    static func loadedQuickhackReply(_ text: String) -> LoadedQuickhackReply {
        let words = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .split { !$0.isLetter && $0 != "'" }.map(String.init)
        guard !words.isEmpty, words.count <= 6 else { return .other }
        let t = " " + words.joined(separator: " ") + " "
        if ["no", "nope", "cancel", "stop", "don't", "never", "not", "wait"].contains(where: { t.contains(" \($0) ") }) { return .decline }
        if ["run", "go", "yes", "yeah", "yep", "sure", "ok", "okay", "do it", "activate", "start", "execute", "proceed"]
            .contains(where: { t.contains(" \($0) ") }) { return .run }
        return .other
    }

    /// `{"name": tool, "arguments": {...}}` from a stored tool result's `phoneclaw_tool_request`.
    static func recordedToolCall(in toolResult: String) -> String? {
        guard let data = toolResult.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let request = json["phoneclaw_tool_request"] as? [String: Any],
              let tool = request["tool"] as? String, !tool.isEmpty else { return nil }
        let arguments = request["arguments"] as? [String: Any] ?? [:]
        guard let out = try? JSONSerialization.data(withJSONObject: ["name": tool, "arguments": arguments], options: [.sortedKeys]) else { return nil }
        return String(data: out, encoding: .utf8)
    }

    static let noToolRanNote = "(Nothing was run for this reply: no tool was used. Ask again if you want it done.)"
}

/// Plain text from a tool payload ({"result": …} / {"error": …}) for a confirmed call.
enum PendingConfirmationText {
    static func reply(from payload: String) -> String {
        guard let data = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return payload }
        for key in ["result", "message", "error"] {
            if let s = json[key] as? String, !s.isEmpty { return s }
        }
        return payload
    }
}
