import AppKit
import ApplicationServices
import Foundation

// The real screen backend for the Gateway's screen tools: reads the front app's controls through
// the macOS accessibility interface and posts pointer and keyboard events.
//
// Nothing constructs this type yet. It is not wired into the gateway, and it has never been run:
// it needs two macOS permissions for the Gateway app (Accessibility, and permission to post
// events) that only the owner can give in System Settings. Without them `unavailable()` says so
// and every screen_start is refused. This file never asks macOS for a permission.
//
// It reads controls, not pixels: no screen recording, so no Screen Recording permission, and
// nothing the owner sees as an image ever leaves the Mac.
//
// Proven by tests: the pure parts (which controls are listed, that secure fields are never read,
// limits, key names to key codes, positions to points). NOT proven: that macOS accepts the events,
// and that the owner's own input is told apart from injected input. If that last part is wrong it
// fails toward stopping: injected input would look like the owner's and end the session.

// MARK: - Controls (pure)

/// One node of an app's control tree, as much as the listing needs. `children` is read only when
/// the walk gets there, so a huge tree costs no more than the limit.
struct ScreenNode {
    var role: String
    var subrole: String?
    var label: String
    var value: String?
    /// In screen points, origin at the top left of the main display. Nil when the control has no place.
    var frame: CGRect?
    var children: () -> [ScreenNode] = { [] }
}

enum ScreenControls {
    static let maxVisited = 4000
    static let maxDepth = 30
    static let maxListed = 600

    /// Roles worth acting on or reading. Layout containers are walked but not listed.
    static let listed: [String: String] = [
        "AXButton": "button", "AXTextField": "text field", "AXTextArea": "text area", "AXCheckBox": "checkbox",
        "AXRadioButton": "radio button", "AXPopUpButton": "pop-up button", "AXMenuButton": "menu button",
        "AXMenuItem": "menu item", "AXMenuBarItem": "menu bar item", "AXLink": "link", "AXSlider": "slider",
        "AXComboBox": "combo box", "AXStaticText": "text", "AXDisclosureTriangle": "disclosure", "AXIncrementor": "stepper",
        "AXCell": "cell", "AXHeading": "heading", "AXSearchField": "search field",
    ]
    static let valued: Set<String> = ["AXTextField", "AXTextArea", "AXCheckBox", "AXRadioButton", "AXSlider", "AXComboBox",
                                      "AXPopUpButton", "AXSearchField"]

    static func isSecure(role: String, subrole: String?) -> Bool {
        subrole == "AXSecureTextField" || role == "AXSecureTextField"
    }

    /// Flattens a control tree into what screen_look returns. A secure field keeps its place and
    /// label and loses its value here, whatever the reader supplied.
    static func list(_ roots: [ScreenNode], display: CGRect) -> [ScreenElement] {
        guard display.width > 0, display.height > 0 else { return [] }
        var out: [ScreenElement] = []
        var visited = 0
        var queue: [(ScreenNode, Int)] = roots.map { ($0, 0) }
        var head = 0
        while head < queue.count, visited < maxVisited, out.count < maxListed {
            let (node, depth) = queue[head]; head += 1; visited += 1
            let secure = isSecure(role: node.role, subrole: node.subrole)
            if let name = secure ? "text field" : listed[node.role], let frame = node.frame, frame.width > 0, frame.height > 0 {
                let x = (frame.midX - display.minX) / display.width
                let y = (frame.midY - display.minY) / display.height
                let text = node.role == "AXStaticText" && node.label.isEmpty ? (node.value ?? "") : node.label
                let hasWords = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if x >= 0, x <= 1, y >= 0, y <= 1, hasWords || secure || valued.contains(node.role) {
                    let value = secure || !valued.contains(node.role) ? nil : node.value
                    out.append(ScreenElement(role: name, label: text, x: x, y: y, secure: secure, value: value))
                }
            }
            if depth < maxDepth, !secure {
                for child in node.children() { queue.append((child, depth + 1)) }
            }
        }
        return out
    }
}

// MARK: - Keys and positions (pure)

enum ScreenKeys {
    static let codes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
        "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29,
        "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "return": 36, "enter": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41,
        "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50, "delete": 51, "backspace": 51,
        "esc": 53, "left": 123, "right": 124, "down": 125, "up": 126, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
        "forwarddelete": 117, "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101,
        "f10": 109, "f11": 103, "f12": 111,
    ]

    struct Chord: Equatable { var keyCode: UInt16; var command = false; var control = false; var option = false; var shift = false }

    /// "cmd+shift+z" to a key code and modifiers. Nil for anything that is not exactly one known
    /// key with known modifiers: an unknown name is refused, never guessed.
    static func chord(_ key: String) -> Chord? {
        let parts = ScreenInputTool.normalizedChord(key).split(separator: "+").map(String.init)
        let modifiers: Set<String> = ["cmd", "ctrl", "option", "shift"]
        let keys = parts.filter { !modifiers.contains($0) }
        guard keys.count == 1, let code = codes[keys[0]] else { return nil }
        return Chord(keyCode: code, command: parts.contains("cmd"), control: parts.contains("ctrl"),
                     option: parts.contains("option"), shift: parts.contains("shift"))
    }

    /// Text is typed in pieces macOS accepts in one event, never splitting a character.
    static func pieces(_ text: String, unitsPerPiece: Int = 20) -> [[UInt16]] {
        var out: [[UInt16]] = []
        var current: [UInt16] = []
        for character in text {
            let units = Array(String(character).utf16)
            if !current.isEmpty, current.count + units.count > unitsPerPiece { out.append(current); current = [] }
            current += units
        }
        if !current.isEmpty { out.append(current) }
        return out
    }
}

enum ScreenGeometry {
    /// A position given as fractions of the screen, as a point on the display. Clamped inside it.
    static func point(x: Double, y: Double, in display: CGRect) -> CGPoint {
        let cx = min(1, max(0, x)), cy = min(1, max(0, y))
        return CGPoint(x: display.minX + cx * max(0, display.width - 1), y: display.minY + cy * max(0, display.height - 1))
    }
}

// MARK: - The backend

struct MacScreenBackend: GatewayScreenBackend {
    /// Marks events this backend posts, so they can be told from the owner's.
    static let marker: Int64 = 0x4E52_4757

    func unavailable() -> String? {
        if !AXIsProcessTrusted() {
            return "macOS has not given the Gateway the Accessibility permission, so it cannot see or operate the screen. The owner can give it in System Settings, Privacy & Security, Accessibility."
        }
        if !CGPreflightPostEventAccess() {
            return "macOS has not given the Gateway permission to control the pointer and keyboard. The owner can give it in System Settings, Privacy & Security, Accessibility."
        }
        return nil
    }

    private var display: CGRect { CGDisplayBounds(CGMainDisplayID()) }

    func look() async throws -> ScreenObservation {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication else { throw ReachActuationUnavailable() }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 1.0)
        let windows = (Self.attribute(element, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        let titles = windows.compactMap { Self.attribute($0, kAXTitleAttribute) as? String }.filter { !$0.isEmpty }
        var roots = windows.prefix(8).map(Self.node)
        if let menuBar = Self.attribute(element, kAXMenuBarAttribute), CFGetTypeID(menuBar as CFTypeRef) == AXUIElementGetTypeID() {
            roots.append(Self.node(menuBar as! AXUIElement))
        }
        return ScreenObservation(frontApp: app.localizedName ?? "Unknown app", windows: Array(titles.prefix(20)),
                                 elements: ScreenControls.list(Array(roots), display: display))
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func node(_ element: AXUIElement) -> ScreenNode {
        let role = (attribute(element, kAXRoleAttribute) as? String) ?? ""
        let subrole = attribute(element, kAXSubroleAttribute) as? String
        let secure = ScreenControls.isSecure(role: role, subrole: subrole)
        let label = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute].lazy
            .compactMap { attribute(element, $0) as? String }.first { !$0.isEmpty } ?? ""
        // A secure field's value is never asked for.
        var value: String?
        if !secure, let raw = attribute(element, kAXValueAttribute) {
            value = (raw as? String) ?? (raw as? NSNumber).map { $0.stringValue }
        }
        var frame: CGRect?
        if let p = attribute(element, kAXPositionAttribute), let s = attribute(element, kAXSizeAttribute),
           CFGetTypeID(p as CFTypeRef) == AXValueGetTypeID(), CFGetTypeID(s as CFTypeRef) == AXValueGetTypeID() {
            var origin = CGPoint.zero, size = CGSize.zero
            if AXValueGetValue(p as! AXValue, .cgPoint, &origin), AXValueGetValue(s as! AXValue, .cgSize, &size) {
                frame = CGRect(origin: origin, size: size)
            }
        }
        return ScreenNode(role: role, subrole: subrole, label: label, value: value, frame: frame, children: {
            ((attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []).map(node)
        })
    }

    private func post(_ event: CGEvent?) throws {
        guard let event else { throw ReachActuationUnavailable() }
        event.setIntegerValueField(.eventSourceUserData, value: Self.marker)
        event.post(tap: .cghidEventTap)
    }

    private func mouse(_ type: CGEventType, at point: CGPoint, button: CGMouseButton, source: CGEventSource?) throws {
        try post(CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button))
    }

    private func press(_ chord: ScreenKeys.Chord, source: CGEventSource?) throws {
        var flags: CGEventFlags = []
        if chord.command { flags.insert(.maskCommand) }
        if chord.control { flags.insert(.maskControl) }
        if chord.option { flags.insert(.maskAlternate) }
        if chord.shift { flags.insert(.maskShift) }
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: chord.keyCode, keyDown: down)
            event?.flags = flags
            try post(event)
        }
    }

    func inject(_ event: ReachControlEvent) async throws {
        guard CGPreflightPostEventAccess() else { throw ReachActuationUnavailable() }
        // Validated again here: this is the last place before the Mac acts.
        _ = try ScreenInputTool.validated(ReachControlWire.encode(event))
        let source = CGEventSource(stateID: .privateState)
        let display = self.display
        let at = ScreenGeometry.point(x: event.x ?? 0.5, y: event.y ?? 0.5, in: display)
        switch event.kind {
        case .moveMouse:
            try mouse(.mouseMoved, at: at, button: .left, source: source)
        case .click:
            let right = event.button == 1
            try mouse(.mouseMoved, at: at, button: .left, source: source)
            try mouse(right ? .rightMouseDown : .leftMouseDown, at: at, button: right ? .right : .left, source: source)
            try mouse(right ? .rightMouseUp : .leftMouseUp, at: at, button: right ? .right : .left, source: source)
        case .drag:
            let end = ScreenGeometry.point(x: (event.x ?? 0) + (event.dx ?? 0), y: (event.y ?? 0) + (event.dy ?? 0), in: display)
            try mouse(.leftMouseDown, at: at, button: .left, source: source)
            try mouse(.leftMouseDragged, at: end, button: .left, source: source)
            try mouse(.leftMouseUp, at: end, button: .left, source: source)
        case .scroll:
            let vertical = Int32((-(event.dy ?? 0) * display.height).rounded())
            let horizontal = Int32((-(event.dx ?? 0) * display.width).rounded())
            try post(CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: vertical, wheel2: horizontal, wheel3: 0))
        case .typeText:
            for piece in ScreenKeys.pieces(event.text ?? "") {
                for down in [true, false] {
                    let key = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                    piece.withUnsafeBufferPointer { key?.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) }
                    try post(key)
                }
            }
        case .keyPress:
            guard let chord = ScreenKeys.chord(event.key ?? "") else { throw ReachActuationUnavailable() }
            try press(chord, source: source)
        case .switchWindow:
            try press(ScreenKeys.Chord(keyCode: 50, command: true), source: source)
        }
    }

    /// Hardware input only (keyboard, mouse, trackpad), from the system's own counters.
    func ownerUsedMac(since date: Date) -> Bool {
        let elapsed = Date().timeIntervalSince(date)
        let kinds: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .mouseMoved, .scrollWheel, .leftMouseDragged, .flagsChanged]
        return kinds.contains { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) < elapsed }
    }
}
