import XCTest

/// Stella's ring as a Live Activity (simulator). Each state is held by the Debug-simulator
/// fixture (`-NRRingDemo <state>`) and photographed where iOS shows it: the Dynamic Island,
/// compact and expanded, and the Lock Screen. The last journey checks the ring against a real
/// turn instead of the fixture.
///
/// What the nine state journeys prove: the app starts the activity, iOS draws each state in
/// its color on each surface, and each carries its spoken label. They are rendering proofs.
/// The fixture holds a state through the app's lock, which real use cannot do: NetRunner locks
/// when it leaves the foreground, which stops a recording or a reply, and iOS may suspend a
/// locked app at any moment. So when it locks, the ring leaves unless an approval, background
/// work or a problem is still there to show. The real-turn journey checks that against real
/// replies: after the owner leaves, the island never shows a reply as still under way for
/// long, never calls a reply that leaving stopped "Done", and is left with no ring.
///
/// What none of this proves: anything about a physical phone. Where iOS shows a Live Activity
/// on the Duo is a device check.
final class StellaRingTests: NRJourney {
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    private var ringElements: XCUIElementQuery {
        springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Stella, "))
    }

    /// The ring's spoken label as iOS is presenting it now, or nil when it is not on screen.
    private func ringLabel(timeout: TimeInterval) -> String? {
        let first = ringElements.firstMatch
        return first.waitForExistence(timeout: timeout) ? first.label : nil
    }

    /// What iOS presents of the ring for the next `seconds`: every sample, with the time
    /// since `left`. nil is "no ring on screen".
    private func watchRing(since left: Date, for seconds: TimeInterval) -> [(label: String?, at: TimeInterval)] {
        var seen: [(label: String?, at: TimeInterval)] = []
        let until = Date().addingTimeInterval(seconds)
        while Date() < until {
            let now = (try? ringElements.firstMatch.snapshot())?.label
            seen.append((now, Date().timeIntervalSince(left)))
            usleep(150_000)
        }
        return seen
    }

    /// The samples as a sentence: each reading with the times it was first and last seen.
    private func told(_ seen: [(label: String?, at: TimeInterval)]) -> String {
        var runs: [(label: String?, from: TimeInterval, to: TimeInterval)] = []
        for sample in seen {
            if let last = runs.last, last.label == sample.label {
                runs[runs.count - 1].to = sample.at
            } else {
                runs.append((sample.label, sample.at, sample.at))
            }
        }
        return runs.map { String(format: "%@ (%.1f to %.1f s after leaving)", $0.label ?? "no ring", $0.from, $0.to) }
            .joined(separator: " → ") + " [\(seen.count) samples]"
    }

    /// A photograph of the whole screen (the app is in the background for most of these).
    private func screen(_ name: String) {
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        log.append("\(ms)ms \(name)")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = String(format: "%03d-", log.count) + name.replacingOccurrences(of: " ", with: "-")
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func attachSystemTree(_ name: String) {
        let tree = XCTAttachment(string: springboard.debugDescription)
        tree.name = name
        tree.lifetime = .keepAlways
        add(tree)
    }

    /// The hue each state's ring is drawn in (StellaRingTone): pink, cyan, green, violet, red.
    private static let hue: [String: Double] = [
        "idle": 328, "listening": 328, "speaking": 328, "interrupted": 328,
        "processing": 187, "agentWorking": 187, "completed": 141, "waitingForApproval": 267, "error": 0,
    ]

    /// How many pixels inside the ring's own frame are drawn in the state's color, read from a
    /// photograph of the screen. A ring that iOS announces but has not drawn counts zero.
    private func tonePixels(_ state: String) -> Int {
        let ring = ringElements.firstMatch
        guard ring.exists, let want = Self.hue[state] else { return 0 }
        let frame = ring.frame
        let shot = XCUIScreen.main.screenshot().image
        guard let whole = shot.cgImage, shot.size.width > 0 else { return 0 }
        let scale = CGFloat(whole.width) / shot.size.width
        let area = CGRect(x: frame.minX * scale, y: frame.minY * scale,
                          width: frame.width * scale, height: frame.height * scale).integral
        guard area.width >= 1, area.height >= 1, let crop = whole.cropping(to: area),
              let srgb = CGColorSpace(name: CGColorSpace.sRGB) else { return 0 }
        let w = crop.width, h = crop.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: srgb,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return 0 }
        var count = 0
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let r = Double(bytes[i]) / 255, g = Double(bytes[i + 1]) / 255, b = Double(bytes[i + 2]) / 255
            let top = max(r, g, b), spread = top - min(r, g, b)
            // Colored and lit: the black island, white text and the wallpaper do not count.
            guard top > 0.3, spread / top > 0.6 else { continue }
            var hue: Double
            if top == r { hue = 60 * ((g - b) / spread) } else if top == g { hue = 60 * ((b - r) / spread + 2) } else { hue = 60 * ((r - g) / spread + 4) }
            if hue < 0 { hue += 360 }
            let off = abs(hue - want)
            if min(off, 360 - off) <= 14 { count += 1 }
        }
        return count
    }

    /// Waits until the ring is drawn in its color (iOS can announce it a moment before it
    /// paints), notes how much of it there is, and returns that.
    @discardableResult
    private func drawn(_ state: String, _ surface: String, timeout: TimeInterval = 6) -> Int {
        let deadline = Date().addingTimeInterval(timeout)
        var count = tonePixels(state)
        while count < Self.enoughColor, Date() < deadline {
            usleep(300_000)
            count = tonePixels(state)
        }
        log.append("\(surface): \(count) pixels in the ring's color, frame \(ringElements.firstMatch.exists ? "\(ringElements.firstMatch.frame)" : "none")")
        return count
    }

    /// Fewer colored pixels than this inside the ring's frame means it was not drawn.
    private static let enoughColor = 120

    private func pressLockButton() {
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
    }

    /// Until the owner answers it, iOS asks under every Live Activity on the Lock Screen whether
    /// to keep allowing them from this app. That is Apple's own question, not part of the ring.
    /// Answer it as an owner who wants the ring would, so the picture shows the ring alone.
    @discardableResult
    private func allowLiveActivitiesIfAsked() -> Bool {
        let allow = springboard.buttons["Allow"]
        guard allow.waitForExistence(timeout: 2) else { return false }
        screen("live activities question")
        allow.tap()
        sleep(1)
        log.append("answered iOS's Live Activities question: Allow")
        return true
    }

    private func photograph(_ state: String, label: String) {
        // The fixture needs no model: enter the main interface the way the other model-free
        // journeys do, so a simulator with no model set up shows Stella and not first-run setup.
        launch(["-NRAutoUnlock", "YES", "-NRTestEnterRoot", "YES", "-NRRingDemo", state])
        XCTAssertTrue(mic.waitForExistence(timeout: 50), "Stella's main interface rendered")
        step("\(state) in the app")
        sleep(state == "idle" ? 4 : 2)   // the fixture reaches the state while the app is frontmost

        XCUIDevice.shared.press(.home)
        guard let island = ringLabel(timeout: 20) else {
            screen("\(state) no ring")
            attachSystemTree("system-tree-\(state)")
            XCTFail("iOS shows Stella's ring after leaving the app (\(state))")
            return
        }
        log.append("after leaving the app: " + island)
        XCTAssertTrue(island.hasPrefix("Stella, \(label)."), "the ring reads “\(label)”; it reads: \(island)")
        let compact = drawn(state, "compact")
        screen("\(state) compact")
        XCTAssertGreaterThanOrEqual(compact, Self.enoughColor, "the compact island draws the ring in its color (\(state))")

        ringElements.firstMatch.press(forDuration: 1.2)
        sleep(1)
        log.append("expanded: " + (ringLabel(timeout: 5) ?? "not found"))
        let expanded = drawn(state, "expanded")
        screen("\(state) expanded")
        XCTAssertGreaterThanOrEqual(expanded, Self.enoughColor, "the expanded island draws the ring in its color (\(state))")
        XCUIDevice.shared.press(.home)
        sleep(1)

        pressLockButton()
        sleep(2)
        pressLockButton()
        sleep(2)
        var locked = ringLabel(timeout: 10)
        log.append("lock screen: " + (locked ?? "not found"))
        if allowLiveActivitiesIfAsked() { locked = ringLabel(timeout: 5) ?? locked }
        let onLock = drawn(state, "lock screen")
        screen("\(state) lock screen")
        if locked == nil { attachSystemTree("system-tree-lock-\(state)") }
        XCTAssertTrue(locked?.hasPrefix("Stella, \(label).") == true,
                      "the Lock Screen shows the ring reading “\(label)”; it shows: \(locked ?? "no ring")")
        XCTAssertGreaterThanOrEqual(onLock, Self.enoughColor, "the Lock Screen draws the ring in its color (\(state))")

        // Leave the Lock Screen (the simulator has no passcode) and close the app.
        let bottom = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99))
        bottom.press(forDuration: 0.05, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)))
        app.terminate()
    }

    func testRingShowsListening() { photograph("listening", label: "Listening") }
    func testRingShowsThinking() { photograph("processing", label: "Thinking") }
    func testRingShowsSpeaking() { photograph("speaking", label: "Speaking") }
    func testRingShowsInterrupted() { photograph("interrupted", label: "Interrupted") }
    func testRingShowsBackgroundWork() { photograph("agentWorking", label: "Working") }
    func testRingShowsApprovalNeeded() { photograph("waitingForApproval", label: "Approval needed") }
    func testRingShowsDone() { photograph("completed", label: "Done") }
    func testRingShowsNeedsAttention() { photograph("error", label: "Needs attention") }
    func testRingShowsReadyAtRest() { photograph("idle", label: "Ready") }

    /// No fixture: real questions to the simulator's own on-device model, and the ring read from
    /// iOS from the moment the owner leaves the app. NetRunner locks when it leaves the
    /// foreground. Two cases: a reply that had finished, and a reply still being written, which
    /// leaving stops. In both the island must end with no ring, and a reply that leaving
    /// stopped must never be shown as Done.
    func testRingFollowsARealTurn() {
        // This journey pins the on-device model for this launch (FoundationModelsCatalog
        // .systemModelID, loadable only with its feature flag), so it never sends a question
        // to an account, whatever model is saved in the app.
        launch(["-NRAutoUnlock", "YES", "-ENABLE_FOUNDATION_MODELS_INFERENCE_SERVICE", "YES", "-NRNewConversation", "YES",
                "-PhoneClaw.selectedModelID", "foundation::system-language-model"])
        XCTAssertTrue(mic.waitForExistence(timeout: 50), "Stella's main interface rendered on the on-device model")
        waitIdle(240)

        // 1. A reply that finishes; then the owner leaves.
        let (reply, first, total) = ask("In one short sentence, what can you help with?")
        XCTAssertGreaterThan(first, 0, "the on-device model replied")
        XCTAssertFalse(reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Stella answered")
        log.append(String(format: "answered in %.1f s", total))
        var left = Date()
        XCUIDevice.shared.press(.home)
        let afterDone = watchRing(since: left, for: 12)
        log.append("after a finished reply: " + told(afterDone))
        screen("left after a finished reply")
        for reading in afterDone.compactMap(\.label) {
            XCTAssertTrue(["Done", "Ready"].contains { reading.hasPrefix("Stella, \($0).") },
                          "after a finished reply the ring reads only Done or Ready before it leaves; it read: \(told(afterDone))")
        }
        XCTAssertNil(afterDone.last?.label, "with nothing under way the ring leaves when NetRunner locks; it read: \(told(afterDone))")

        // 2. A reply still being written when the owner leaves. Leaving stops it.
        app.activate()
        unlock()
        waitIdle(240)
        pasteMessage("Write four detailed paragraphs about the history of the Moon landings.")
        send()
        let writingBy = Date().addingTimeInterval(30)
        var writing = false
        while Date() < writingBy, !writing {
            writing = mic.exists && mic.label.contains("Stop")
            if !writing { usleep(100_000) }
        }
        XCTAssertTrue(writing, "a reply was being written when the owner left")
        left = Date()
        XCUIDevice.shared.press(.home)
        let afterCut = watchRing(since: left, for: 14)
        log.append("after a reply that leaving stopped: " + told(afterCut))
        screen("left during a reply")
        let labels = afterCut.compactMap(\.label)
        XCTAssertFalse(labels.contains { $0.hasPrefix("Stella, Done.") },
                       "a reply that leaving stopped is never shown as Done; the ring read: \(told(afterCut))")
        XCTAssertNil(afterCut.last?.label, "the ring leaves when NetRunner locks; it read: \(told(afterCut))")
        // A reply shown as still under way after the owner has left is out of date. Any
        // sample that shows one later than this bound is a failure.
        let underWay = ["Stella, Thinking.", "Stella, Speaking.", "Stella, Listening."]
        let lastUnderWay = afterCut.filter { reading in underWay.contains { reading.label?.hasPrefix($0) == true } }.map(\.at).max()
        XCTAssertLessThan(lastUnderWay ?? 0, Self.staleReplyLimit,
                          "the island stops showing the reply as under way within \(Self.staleReplyLimit) s of leaving; it read: \(told(afterCut))")

        // Back in the app, the ring is free to follow the console again.
        app.activate()
        unlock()
        XCTAssertTrue(mic.waitForExistence(timeout: 20), "NetRunner unlocks again after the reply was stopped")
        app.terminate()
    }

    /// Seconds after leaving by which the island must have stopped showing a reply as under
    /// way. The app tells the ring as soon as its scene goes inactive, before it stops the
    /// reply.
    private static let staleReplyLimit: TimeInterval = 3
}
