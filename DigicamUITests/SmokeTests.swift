import XCTest

/// Simulator smoke test: no camera hardware exists there, so this verifies
/// the app launches, the chrome renders, and the main interactions (looks
/// drawer, mode switch, edit mode, tap-to-focus) don't crash. Camera-path
/// behavior still needs a physical device.
final class SmokeTests: XCTestCase {

    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()

        // Auto-accept camera/microphone permission alerts.
        addUIInterruptionMonitor(withDescription: "Permissions") { alert in
            for label in ["Allow", "OK", "Allow While Using App", "Allow Full Access", "Add Photos Only"] {
                let button = alert.buttons[label]
                if button.exists { button.tap(); return true }
            }
            return false
        }
        app.launch()
        app.tap() // nudge so any pending interruption monitor fires
        XCTAssertTrue(app.staticTexts["DIGICAM"].waitForExistence(timeout: 10))
    }

    /// Saves a screenshot both as an attachment and, when DIGICAM_SHOTS is set
    /// in the runner environment, as a PNG on disk for inspection.
    func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["DIGICAM_SHOTS"] {
            let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name).png")
            try? screenshot.pngRepresentation.write(to: url)
        }
    }

    func testChromeRendersAndDrawerOpens() throws {
        XCTAssertTrue(app.buttons["PHOTO"].exists)
        XCTAssertTrue(app.buttons["VIDEO"].exists)
        XCTAssertTrue(app.buttons["ISO"].exists)
        shot("01-portrait-home")

        // FX opens the looks drawer with both categories.
        app.buttons["Looks"].tap()
        XCTAssertTrue(app.staticTexts["LOOKS"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["DAYLIGHT"].exists)
        XCTAssertTrue(app.staticTexts["LOW LIGHT"].exists)
        shot("02-drawer-open")

        // Pick a low-light look; the pill reflects it.
        let nite = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'NIGHT'")).firstMatch
        XCTAssertTrue(nite.exists)
        nite.tap()
        let niteMentions = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'NIGHT'"))
        XCTAssertTrue(niteMentions.count >= 2, "look pill did not switch to NIGHT (\(niteMentions.count) mentions)")

        // Tapping the viewfinder (outside the drawer) should close it.
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        let closedByTap = !app.staticTexts["LOOKS"].waitForExistence(timeout: 1)
        shot("03-after-outside-tap")
        if !closedByTap {
            app.buttons["Close looks"].firstMatch.tap()
        }
        XCTAssertTrue(closedByTap, "tap outside the drawer did not close it")
    }

    func testModeSwitchAndMonitorToggles() throws {
        app.buttons["VIDEO"].tap()
        // Video mode shows FPS chip and shutter as an angle.
        XCTAssertTrue(app.descendants(matching: .any)["Frame rate"].waitForExistence(timeout: 3))
        
        app.buttons["PHOTO"].tap()

        // Monitor toggles flip without crashing.
        for label in ["Grid", "Zebra stripes", "Focus peaking", "Level", "Histogram"] {
            let button = app.buttons[label]
            XCTAssertTrue(button.exists, "\(label) rail button missing")
            button.tap()
        }
        shot("05-all-monitors-on")
        for label in ["Grid", "Zebra stripes", "Focus peaking", "Level", "Histogram"] { app.buttons[label].tap() }

        // Parameter dials open and close.
        for chip in ["ISO", "Shutter", "Exposure compensation", "White balance", "Focus"] {
            app.buttons[chip].tap()
            let reset = chip == "Exposure compensation" ? "Reset exposure compensation" : "Automatic \(chip.lowercased())"
            XCTAssertTrue(app.buttons[reset].waitForExistence(timeout: 2),
                          "\(chip) dial did not open")
            app.buttons[chip].tap()
        }
    }

    func testEditModeOpens() throws {
        app.buttons["Edit"].tap()
        // Library grid with the instructions above it.
        let intro = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Pick a photo or video'")).firstMatch
        XCTAssertTrue(intro.waitForExistence(timeout: 4))
        shot("10-edit-library")
        // Back out.
        app.buttons["Close edit mode"].tap()
        XCTAssertTrue(app.staticTexts["DIGICAM"].waitForExistence(timeout: 4))
    }

    /// Tap-to-focus must reach the viewfinder through the chrome overlay.
    /// SwiftUI shapes are not accessibility elements, so look for the amber
    /// reticle stroke in a screenshot taken right after the tap (it fades
    /// after 1.2s).
    func testTapToFocusShowsReticle() throws {
        let window = app.windows.firstMatch
        let tap = CGVector(dx: 0.5, dy: 0.45)
        window.coordinate(withNormalizedOffset: tap).tap()
        let screenshot = XCUIScreen.main.screenshot()
        shot("08-after-viewfinder-tap")
        let image = screenshot.image
        let cx = image.size.width * tap.dx, cy = image.size.height * tap.dy
        // Reticle is a 72pt square centered on the tap; probe its left edge.
        let hits = (-3...3).filter { dx in
            Self.isAmber(image, at: CGPoint(x: cx - 36 + CGFloat(dx), y: cy))
        }
        XCTAssertFalse(hits.isEmpty, "no amber reticle edge near the tap point: tap did not reach the viewfinder")
    }

    static func isAmber(_ image: UIImage, at point: CGPoint) -> Bool {
        guard let cg = image.cgImage else { return false }
        let scale = CGFloat(cg.width) / image.size.width
        let x = Int(point.x * scale), y = Int(point.y * scale)
        guard x >= 0, y >= 0, x < cg.width, y < cg.height else { return false }
        var px = [UInt8](repeating: 0, count: 4)
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        ctx.draw(cg, in: CGRect(x: -x, y: -(cg.height - 1 - y), width: cg.width, height: cg.height))
        return px[0] > 180 && px[1] > 110 && px[1] < 220 && px[2] < 90
    }

    /// Edit mode: pick a library photo, switch look, adjust, crop, compare, export.
    func testEditImportAndExport() throws {
        app.buttons["Edit"].tap()
        // The library grid is the system picker shown inline: pick the first image.
        let anyImage = app.images.firstMatch
        XCTAssertTrue(anyImage.waitForExistence(timeout: 10), "library grid showed no images")
        // Picker cells report as not hittable from outside the remote view;
        // tapping by coordinate works.
        anyImage.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        if !app.buttons["EXPORT"].waitForExistence(timeout: 10) {
            app.images.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(app.buttons["EXPORT"].waitForExistence(timeout: 15), "editor did not open after picking")
        sleep(2) // first render
        shot("11-edit-loaded")
        app.buttons["LOW LIGHT"].tap()
        let night = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'NIGHT'")).firstMatch
        XCTAssertTrue(night.waitForExistence(timeout: 2))
        night.tap()
        app.buttons["ADJUST"].tap()
        app.buttons["WARM"].tap()
        app.buttons["CROP"].tap()
        app.buttons["1:1"].tap()
        app.buttons["COMPARE"].tap()
        sleep(1)
        shot("12-edit-night-square-compare")
        app.buttons["DONE"].tap()
        app.buttons["EXPORT"].tap()
        // First export asks for add-only Photos access via a system alert.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons["Allow"]
        if allow.waitForExistence(timeout: 5) { allow.tap() }
        // Share appears only after a successful save, and stays; the
        // "Saved" notice is brief and can be gone before this check runs.
        XCTAssertTrue(app.buttons["Share"].waitForExistence(timeout: 30), "export did not save a copy")
        shot("13-edit-exported")
        let notice = app.descendants(matching: .any)["notice"]
        if notice.exists {
            XCTAssertFalse(notice.label.hasPrefix("Not saved"), "export reported: \(notice.label)")
        }
        app.buttons["Back to library"].tap()
        app.buttons["Close edit mode"].tap()
    }

    func testLandscapeLayout() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.staticTexts["DIGICAM"].waitForExistence(timeout: 3))
        sleep(1)
        shot("09-landscape")
        XCTAssertTrue(app.buttons["Looks"].exists)
        XCTAssertTrue(app.buttons["ISO"].exists)
        app.buttons["Looks"].tap()
        XCTAssertTrue(app.staticTexts["LOOKS"].waitForExistence(timeout: 3))
        
        app.buttons["Close looks"].firstMatch.tap()
        XCUIDevice.shared.orientation = .portrait
    }
}
