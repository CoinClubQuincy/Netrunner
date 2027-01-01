import Foundation

@main
struct StellaVoiceDesignTests {
    static func main() {
        let path = "Docs/NETRUNNER_N9_VOICE_SIGNATURE.md"
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            preconditionFailure("voice design document is missing")
        }
        let required = [
            "registered voice",
            "quiet",
            "add to the voice signature",
            "alone",
            "never an approval",
            "No enrollment code",
        ]
        for phrase in required {
            precondition(text.contains(phrase), "design must state: \(phrase)")
        }
        precondition(!FileManager.default.fileExists(atPath: "Tools/StellaVoiceSignature.swift"),
                     "enrollment code stays out until a second reader is named")
        print("StellaVoiceDesignTests passed")
    }
}
