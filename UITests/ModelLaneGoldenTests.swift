import XCTest

/// Live-model lane (no UI steps): launches straight into the golden requests with real Gemma
/// on the real prompt path, tools in dry run, the app's command router off. Checks tool
/// choice and the generated argument values. The JSON report is exported by the runner.
/// Set the subset with NR_GOLDEN_ONLY (comma-separated case ids); default: Quickhack + plan.
final class ModelLaneGoldenTests: NRJourney {
    func testGoldenSubset() {
        // Default: every golden case (a 6-case subset is too small to judge reliability).
        var args = ["-netrunner.quickhack.enabled", "YES", "-NRGolden", "YES"]
        if let only = ProcessInfo.processInfo.environment["NR_GOLDEN_ONLY"], !only.isEmpty { args += ["-NRGoldenOnly", only] }
        launch(args)
        unlock()
        let summary = app.staticTexts["golden.summary"]
        XCTAssertTrue(summary.waitForExistence(timeout: 5400), "golden run finished")
        log.append("golden: " + summary.label)
        step("golden done")
        // Pass/fail detail is in the exported golden-*.json; the test fails if any case failed.
        let parts = summary.label.components(separatedBy: " passed")[0].replacingOccurrences(of: "Golden: ", with: "").split(separator: "/")
        XCTAssertEqual(parts.first, parts.last, "every golden case passed: \(summary.label)")
    }
}
