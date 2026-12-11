import XCTest

/// End-to-end QA pass on a physical iPhone: walks the app the way a user
/// would, with the real camera, and records screenshots plus the debug
/// diagnostics readout (fps, render cost, frame size, capture latency) at
/// each step. Skipped on the Simulator, which has no camera.
///
/// This test is an audit tool: it records findings instead of failing on
/// the first one, so a single run covers the whole journey.
final class DeviceJourneyTests: XCTestCase {

    private var app: XCUIApplication!
    private var findings: [String] = []

    override func setUpWithError() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Device-only journey: the Simulator has no camera.")
        #endif
        continueAfterFailure = true
        app = XCUIApplication()
        app.launch()
        acceptSystemAlerts()
        XCTAssertTrue(app.staticTexts["DIGICAM"].waitForExistence(timeout: 10))
    }

    override func tearDownWithError() throws {
        let report = XCTAttachment(string: findings.joined(separator: "\n"))
        report.name = "journey-log"
        report.lifetime = .keepAlways
        add(report)
    }

    // MARK: Helpers

    /// Taps through camera, microphone, and Photos permission prompts.
    private func acceptSystemAlerts(timeout: TimeInterval = 3) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let labels = ["Allow", "OK", "Allow While Using App", "Allow Full Access", "Allow Access to All Photos"]
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            var tapped = false
            for label in labels where springboard.buttons[label].exists {
                springboard.buttons[label].tap()
                tapped = true
                break
            }
            if !tapped { usleep(300_000) }
        }
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private var diagnostics: String {
        let element = app.descendants(matching: .any)["diagnostics"]
        return element.exists ? element.label : "(no diagnostics)"
    }

    private func log(_ step: String) {
        findings.append("\(step): \(diagnostics)")
    }

    // MARK: Journey

    func testFullUserJourney() throws {
        // 1. Live preview settles, default look.
        sleep(4)
        shot("01-home-portrait")
        log("home CHROMA")

        // 2. Every look, live, with frame-rate cost.
        app.buttons["Looks"].tap()
        XCTAssertTrue(app.staticTexts["LOOKS"].waitForExistence(timeout: 3))
        shot("02-drawer")
        for name in ["CLEAN", "CHROMA", "GOLDEN", "OVERCAST", "INDOOR", "NIGHT", "MONO"] {
            let chip = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
            guard chip.exists else { findings.append("look \(name): chip missing"); continue }
            chip.tap()
            sleep(2)
            shot("03-look-\(name)")
            log("look \(name)")
        }
        app.buttons["Close looks"].firstMatch.tap()

        // 3. Heaviest look + all monitors: the worst-case preview load.
        app.buttons["Looks"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'GOLDEN'")).firstMatch.tap()
        app.buttons["Close looks"].firstMatch.tap()
        for label in ["Grid", "Zebra stripes", "Focus peaking", "Level", "Histogram"] where app.buttons[label].exists {
            app.buttons[label].tap()
        }
        sleep(3)
        shot("04-all-monitors")
        log("GOLDEN + all monitors")
        for label in ["Grid", "Zebra stripes", "Focus peaking", "Level"] where app.buttons[label].exists {
            app.buttons[label].tap()
        }

        // 4. Each manual dial: does the dial open on the value the chip shows?
        for chip in ["ISO", "Shutter", "Exposure compensation", "White balance", "Focus"] {
            let chipValueBefore = chipValue(chip)
            app.buttons[chip].tap()
            sleep(1)
            shot("05-dial-\(chip)")
            findings.append("dial \(chip): chip showed \(chipValueBefore)")
            app.buttons[chip].tap()
        }

        // 5. Photo capture latency and Photos permission prompt.
        let shutter = app.buttons.matching(identifier: "shutter").firstMatch
        let shutterButton = shutter.exists ? shutter : shutterCandidate()
        shutterButton.tap()
        acceptSystemAlerts(timeout: 4)
        let thumb = app.images["lastCaptureThumb"]
        let gotThumb = thumb.waitForExistence(timeout: 20)
        findings.append("photo: thumbnail appeared=\(gotThumb)")
        sleep(1)
        shot("06-after-photo")
        log("after photo")

        // 6. Tap-to-focus near the left edge (crop / mapping check).
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.4)).tap()
        shot("07-focus-left-edge")

        // 7. Video: record 5 seconds.
        app.buttons["VIDEO"].tap()
        sleep(1)
        shot("08-video-mode")
        log("video idle")
        shutterButton.tap()
        acceptSystemAlerts(timeout: 2)
        sleep(5)
        shot("09-recording")
        log("recording")
        shutterButton.tap()
        sleep(3)
        shot("10-after-recording")
        app.buttons["PHOTO"].tap()

        // 8. Front camera.
        flipButton()?.tap()
        sleep(3)
        shot("11-front-camera")
        log("front camera")
        flipButton()?.tap()
        sleep(2)

        // 9. Landscape.
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        shot("12-landscape")
        log("landscape")
        app.buttons["Looks"].tap()
        sleep(1)
        shot("13-landscape-drawer")
        if app.buttons["Close looks"].exists { app.buttons["Close looks"].firstMatch.tap() }
        app.buttons["ISO"].tap()
        sleep(1)
        shot("14-landscape-dial")
        app.buttons["ISO"].tap()
        XCUIDevice.shared.orientation = .portrait
        sleep(2)

        // 10. Edit the last shot, then export.
        // The thumbnail opens the last-shot viewer; EDIT there opens the editor.
        app.buttons["Last shot"].tap()
        sleep(2)
        shot("15a-last-shot-viewer")
        app.buttons["EDIT"].tap()
        sleep(3)
        shot("15-edit-last-shot")
        if app.buttons["EXPORT"].exists {
            let start = Date()
            app.buttons["EXPORT"].tap()
            acceptSystemAlerts(timeout: 3)
            let notice = app.descendants(matching: .any)["notice"]
            let saved = notice.waitForExistence(timeout: 30) && notice.label.contains("Saved a copy")
            findings.append(String(format: "edit export: saved=%@ seconds=%.1f",
                                   saved ? "yes" : "no", Date().timeIntervalSince(start)))
            shot("16-edit-exported")
        } else {
            findings.append("edit: EXPORT button missing after opening last shot")
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        shot("17-edit-landscape")
        XCUIDevice.shared.orientation = .portrait
        app.buttons["Back to library"].tap()
        app.buttons["Close edit mode"].tap()
    }

    // MARK: Element lookup

    private func chipValue(_ label: String) -> String {
        // The chip is a button whose label joins the parameter name and value.
        let button = app.buttons[label]
        return button.exists ? (button.value as? String ?? button.label) : "?"
    }

    /// The shutter has no accessibility label yet; it is the largest button
    /// near the bottom center of the screen.
    private func shutterCandidate() -> XCUIElement {
        let screen = app.windows.firstMatch.frame
        let buttons = app.buttons.allElementsBoundByIndex
        let best = buttons
            .filter { $0.frame.width >= 60 && $0.frame.midY > screen.height * 0.6 }
            .min { abs($0.frame.midX - screen.midX) < abs($1.frame.midX - screen.midX) }
        return best ?? app.windows.firstMatch
    }

    private func flipButton() -> XCUIElement? {
        let candidates = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'camera'"))
        return candidates.count > 0 ? candidates.firstMatch : nil
    }
}
