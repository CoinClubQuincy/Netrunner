import XCTest
@testable import PhoneClawGateway

// The pure parts of the real screen backend. Nothing here reads a screen or posts an event.
final class GatewayMacScreenBackendTests: XCTestCase {
    private let display = CGRect(x: 0, y: 0, width: 1000, height: 500)

    private func node(_ role: String, _ label: String = "", value: String? = nil, subrole: String? = nil,
                      frame: CGRect? = CGRect(x: 100, y: 100, width: 100, height: 50), children: [ScreenNode] = []) -> ScreenNode {
        ScreenNode(role: role, subrole: subrole, label: label, value: value, frame: frame, children: { children })
    }

    func testControlsAreListedWithTheirCentreAsFractionsOfTheScreen() {
        let window = node("AXWindow", "Notes", children: [
            node("AXGroup", children: [node("AXButton", "New Note", frame: CGRect(x: 50, y: 20, width: 100, height: 20))]),
            node("AXTextField", "Title", value: "Shopping"),
            node("AXStaticText", "", value: "Buy milk"),
        ])
        let listed = ScreenControls.list([window], display: display)
        XCTAssertEqual(listed.map(\.role), ["text field", "text", "button"], "containers are walked, not listed")
        let button = listed[2]
        XCTAssertEqual(button.label, "New Note")
        XCTAssertEqual(button.x, 0.1, accuracy: 0.0001)
        XCTAssertEqual(button.y, 0.06, accuracy: 0.0001)
        XCTAssertEqual(listed[0].value, "Shopping")
        XCTAssertEqual(listed[1].label, "Buy milk", "plain text shows its words")
        XCTAssertNil(listed[2].value, "a button has no value to report")
    }

    func testASecureFieldKeepsItsPlaceAndNeverItsValue() {
        var walkedInside = false
        let inner = ScreenNode(role: "AXStaticText", subrole: nil, label: "hunter2", value: "hunter2",
                               frame: CGRect(x: 1, y: 1, width: 5, height: 5))
        let secret = ScreenNode(role: "AXTextField", subrole: "AXSecureTextField", label: "Password", value: "hunter2",
                                frame: CGRect(x: 100, y: 100, width: 100, height: 50), children: { walkedInside = true; return [inner] })
        let byRole = node("AXSecureTextField", "", value: "hunter2")
        let listed = ScreenControls.list([secret, byRole], display: display)
        XCTAssertEqual(listed.count, 2)
        for element in listed {
            XCTAssertTrue(element.secure)
            XCTAssertNil(element.value)
            XCTAssertFalse("\(element)".contains("hunter2"))
        }
        XCTAssertFalse(walkedInside, "nothing inside a secure field is read")
    }

    func testControlsWithNoPlaceOffScreenOrWithNothingToSayAreLeftOut() {
        let listed = ScreenControls.list([
            node("AXButton", "No frame", frame: nil),
            node("AXButton", "Off screen", frame: CGRect(x: 5000, y: 100, width: 10, height: 10)),
            node("AXButton", "Zero", frame: CGRect(x: 10, y: 10, width: 0, height: 0)),
            node("AXButton", "   "),
            node("AXUnknownThing", "Mystery"),
            node("AXButton", "Kept"),
        ], display: display)
        XCTAssertEqual(listed.map(\.label), ["Kept"])
        XCTAssertTrue(ScreenControls.list([node("AXButton", "Kept")], display: .zero).isEmpty)
    }

    func testAHugeOrEndlessTreeStopsAtTheLimits() {
        func endless(_ depth: Int) -> ScreenNode {
            ScreenNode(role: "AXGroup", subrole: nil, label: "", value: nil, frame: nil, children: { [endless(depth + 1)] })
        }
        XCTAssertTrue(ScreenControls.list([endless(0)], display: display).isEmpty, "depth is bounded")

        var asked = 0
        let wide = ScreenNode(role: "AXGroup", subrole: nil, label: "", value: nil, frame: nil, children: {
            (0..<10_000).map { i in
                ScreenNode(role: "AXButton", subrole: nil, label: "B\(i)", value: nil, frame: CGRect(x: 10, y: 10, width: 10, height: 10),
                           children: { asked += 1; return [] })
            }
        })
        let listed = ScreenControls.list([wide], display: display)
        XCTAssertEqual(listed.count, ScreenControls.maxListed)
        XCTAssertLessThanOrEqual(asked, ScreenControls.maxVisited)
    }

    func testKeyNamesBecomeKeyCodesAndUnknownNamesAreRefused() {
        XCTAssertEqual(ScreenKeys.chord("return"), .init(keyCode: 36))
        XCTAssertEqual(ScreenKeys.chord("cmd+c"), .init(keyCode: 8, command: true))
        XCTAssertEqual(ScreenKeys.chord("Shift + Cmd + Z"), .init(keyCode: 6, command: true, shift: true))
        XCTAssertEqual(ScreenKeys.chord("ctrl+option+left"), .init(keyCode: 123, control: true, option: true))
        XCTAssertEqual(ScreenKeys.chord("escape"), .init(keyCode: 53))
        for bad in ["", "cmd", "cmd+shift", "a+b", "hyper+x", "launch", "cmd+power", "cmd+"] {
            XCTAssertNil(ScreenKeys.chord(bad), bad)
        }
    }

    func testEveryKeyTheBackendWouldPressPassesTheSameRefusalsAsTheTool() {
        for key in ["cmd+q", "ctrl+cmd+q", "cmd+shift+q", "cmd+option+esc"] {
            XCTAssertThrowsError(try ScreenInputTool.validated(["kind": "keyPress", "key": key]), key)
        }
    }

    func testTextIsCutIntoPiecesWithoutSplittingACharacter() {
        XCTAssertEqual(ScreenKeys.pieces(""), [])
        XCTAssertEqual(ScreenKeys.pieces("milk").map(\.count), [4])
        let long = String(repeating: "a", count: 45)
        XCTAssertEqual(ScreenKeys.pieces(long).map(\.count), [20, 20, 5])
        let family = "👨‍👩‍👧‍👦"
        let pieces = ScreenKeys.pieces(String(repeating: family, count: 3))
        XCTAssertEqual(pieces.count, 3, "each long character travels whole")
        for piece in pieces { XCTAssertEqual(String(utf16CodeUnits: piece, count: piece.count), family) }
        XCTAssertEqual(pieces.flatMap { $0 }, Array(String(repeating: family, count: 3).utf16))
    }

    func testPositionsBecomePointsInsideTheDisplay() {
        let second = CGRect(x: 1000, y: -200, width: 800, height: 600)
        XCTAssertEqual(ScreenGeometry.point(x: 0, y: 0, in: second), CGPoint(x: 1000, y: -200))
        XCTAssertEqual(ScreenGeometry.point(x: 1, y: 1, in: second), CGPoint(x: 1799, y: 399), "the far corner is still on the display")
        XCTAssertEqual(ScreenGeometry.point(x: 7, y: -3, in: display), CGPoint(x: 999, y: 0), "out of range is clamped, never off screen")
        XCTAssertEqual(ScreenGeometry.point(x: 0.5, y: 0.5, in: .zero), .zero)
    }

    func testTheBackendIsNotInTheStandardToolsAndNothingBuildsIt() throws {
        XCTAssertFalse(GatewayTools.standard().contains { $0.name.hasPrefix("screen_") })
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/PhoneClawGateway")
        for file in try FileManager.default.contentsOfDirectory(atPath: sources.path) where file.hasSuffix(".swift") && file != "GatewayMacScreenBackend.swift" {
            let text = try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
            XCTAssertFalse(text.contains("MacScreenBackend("), "\(file) must not construct the real screen backend until the owner decides")
            XCTAssertFalse(text.contains("AXIsProcessTrustedWithOptions"), "\(file) must not ask macOS for the permission")
        }
    }
}
