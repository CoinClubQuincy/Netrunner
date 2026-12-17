#if DEBUG
import Foundation

// Automations pillar — functional self-test (DEBUG + simulator only).
//
// The automations surface is owner-defined app-to-app routes (StellaAppActions) plus App Intents /
// Shortcuts glue the OS drives. The verifiable governed core is the fail-closed validation gate
// that decides which routes may ever be registered or launched: it rejects empty/overlong names,
// control characters, embedded credentials, missing hosts, and a denylist of dangerous or
// privilege-escalating schemes (javascript/file/data/http/shortcuts/prefs/tel/sms/mailto/…). The
// catalog bound, unlock requirement and native consent prompt on launch are additional gates in
// StellaAppActions.save/launch (OS/consent-driven, not asserted here).
enum NetRunnerAutomationsSelfTest {
    struct Outcome { let ok: Bool; let summary: String }

    static func run() -> Outcome {
        #if targetEnvironment(simulator)
        func act(_ name: String, _ route: String) -> StellaAppAction { StellaAppAction(id: UUID(), name: name, route: route) }
        func accepts(_ name: String, _ route: String) -> Bool { (try? StellaAppActions.validate(act(name, route))) != nil }
        func rejects(_ name: String, _ route: String) -> Bool { (try? StellaAppActions.validate(act(name, route))) == nil }

        // Accepted: an https route with a host, and a benign custom app scheme.
        guard accepts("Open Maps", "https://maps.apple.com/?q=cafe") else { return fail("valid https rejected") }
        guard accepts("Open Spotify", "spotify:track:4uLU6hMCjMI75M1A2tKUQC") else { return fail("valid custom scheme rejected") }

        // Rejected (fail-closed):
        guard rejects("", "https://example.com") else { return fail("empty name accepted") }
        guard rejects(String(repeating: "a", count: 81), "https://example.com") else { return fail("overlong name accepted") }
        guard rejects("Newline", "https://example.com\nmalicious") else { return fail("control char accepted") }
        guard rejects("JS", "javascript:alert(1)") else { return fail("javascript scheme accepted") }
        guard rejects("File", "file:///etc/passwd") else { return fail("file scheme accepted") }
        guard rejects("Data", "data:text/html,<script>") else { return fail("data scheme accepted") }
        guard rejects("Plaintext", "http://example.com") else { return fail("http scheme accepted") }
        guard rejects("NoHost", "https:///path-only") else { return fail("https without host accepted") }
        guard rejects("Creds", "https://user:pass@example.com") else { return fail("embedded credentials accepted") }
        guard rejects("Shortcut", "shortcuts://run-shortcut?name=wipe") else { return fail("shortcuts scheme accepted") }
        guard rejects("Prefs", "prefs:root=General") else { return fail("prefs scheme accepted") }
        guard rejects("Mail", "mailto:x@example.com") else { return fail("mailto scheme accepted") }

        return Outcome(ok: true, summary: "AUTO PASS app-action-gate")
        #else
        return Outcome(ok: false, summary: "AUTO simulator only")
        #endif
    }

    private static func fail(_ why: String) -> Outcome { Outcome(ok: false, summary: "AUTO FAIL \(why)") }
}
#endif
