import Foundation

@main
struct StellaPhoneControlDesignTests {
    static func main() {
        let path = "Docs/NETRUNNER_N11_PHONE_CONTROL.md"
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            preconditionFailure("phone-control design document is missing")
        }
        for phrase in ["App Intents", "Shortcuts", "written plan only", "off by default", "does not turn the plan on", "No screen-control code"] {
            precondition(text.contains(phrase), "design must state: \(phrase)")
        }
        precondition(!FileManager.default.fileExists(atPath: "Tools/StellaScreenControl.swift"),
                     "screen-control code stays out until a second reader is named")
        print("StellaPhoneControlDesignTests passed")
    }
}
