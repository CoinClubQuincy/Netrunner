import XCTest

/// Live-model lane (no UI steps): launches straight into the golden requests with real Gemma
/// on the real prompt path, tools in dry run, the app's command router off. Checks tool
/// choice and the generated argument values. The JSON report is exported by the runner.
/// Set the subset with NR_GOLDEN_ONLY (comma-separated case ids); default: Quickhack + plan.
final class ModelLaneGoldenTests: NRJourney {
    func testGoldenSubset() {
        let only = ProcessInfo.processInfo.environment["NR_GOLDEN_ONLY"]
            ?? "Q01-quickhack-create,Q02-quickhack-modify,Q03-quickhack-run,Q04-quickhack-load,T08-cyberdeck-plan,T10-plan-mentions-steps"
        launch(["-netrunner.quickhack.enabled", "YES", "-NRGolden", "YES", "-NRGoldenOnly", only])
        unlock()
        let summary = app.staticTexts["golden.summary"]
        XCTAssertTrue(summary.waitForExistence(timeout: 1800), "golden run finished")
        log.append("golden: " + summary.label)
        step("golden done")
        // Pass/fail detail is in the exported golden-*.json; the test fails if any case failed.
        let parts = summary.label.components(separatedBy: " passed")[0].replacingOccurrences(of: "Golden: ", with: "").split(separator: "/")
        XCTAssertEqual(parts.first, parts.last, "every golden case passed: \(summary.label)")
    }
}
