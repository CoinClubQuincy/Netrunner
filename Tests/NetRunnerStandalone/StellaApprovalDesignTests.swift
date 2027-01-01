import Foundation

@main
struct StellaApprovalDesignTests {
    static func main() {
        let path = "Docs/NETRUNNER_N10_APPROVALS.md"
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            preconditionFailure("approval design document is missing")
        }
        for phrase in ["Face ID", "unlocked watch", "second tap", "Voice never approves", "new approval", "No new approval path"] {
            precondition(text.contains(phrase), "design must state: \(phrase)")
        }
        precondition(!FileManager.default.fileExists(atPath: "Tools/StellaApprovalGate.swift"),
                     "new approval code stays out until a second reader is named")
        print("StellaApprovalDesignTests passed")
    }
}
