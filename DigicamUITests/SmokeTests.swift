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
        XCTAssertTrue(app.staticTexts["ISO"].exists)
        shot("01-portrait-home")

        // FX opens the looks drawer with both categories.
        app.buttons["FX"].tap()
        XCTAssertTrue(app.staticTexts["LOOKS"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["DAYLIGHT"].exists)
        XCTAssertTrue(app.staticTexts["LOW LIGHT"].exists)
        shot("02-drawer-open")

        // Pick a low-light look; the pill reflects it.
        XCTAssertTrue(app.staticTexts["NITE"].exists)
        app.staticTexts["NITE"].tap()
        let niteMentions = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'NITE'"))
        XCTAssertTrue(niteMentions.count >= 2, "look pill did not switch to NITE (\(niteMentions.count) mentions)")

        // Tapping the viewfinder (outside the drawer) should close it.
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        let closedByTap = !app.staticTexts["LOOKS"].waitForExistence(timeout: 1)
        shot("03-after-outside-tap")
        if !closedByTap {
            app.buttons["xmark"].firstMatch.tap()
        }
        XCTAssertTrue(closedByTap, "tap outside the drawer did not close it")
    }

    func testModeSwitchAndMonitorToggles() throws {
        app.buttons["VIDEO"].tap()
        // Video mode shows FPS chip and shutter as an angle.
        XCTAssertTrue(app.staticTexts["FPS"].waitForExistence(timeout: 3))
        
        app.buttons["PHOTO"].tap()

        // Monitor toggles flip without crashing.
        for label in ["GRID", "ZBRA", "PEAK", "LVL", "HIST"] {
            let button = app.buttons[label]
            XCTAssertTrue(button.exists, "\(label) rail button missing")
            button.tap()
        }
        shot("05-all-monitors-on")
        for label in ["GRID", "ZBRA", "PEAK", "LVL", "HIST"] { app.buttons[label].tap() }

        // Parameter dials open and close.
        for chip in ["ISO", "SHTR", "EV", "WB", "FOCUS"] {
            app.staticTexts[chip].tap()
            XCTAssertTrue(app.buttons["AUTO"].waitForExistence(timeout: 2) || chip == "EV",
                          "\(chip) dial did not open")
            if chip == "WB" {  }
            app.staticTexts[chip].tap()
        }
    }

    func testEditModeOpens() throws {
        app.staticTexts["EDIT"].firstMatch.tap()
        // Import prompt with the dashed IMPORT button.
        XCTAssertTrue(app.staticTexts["IMPORT"].waitForExistence(timeout: 4))
        
        // Back out.
        app.buttons["chevron.left"].firstMatch.tap()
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

    /// Edit mode: import a library photo, switch look, drag intensity, export.
    func testEditImportAndExport() throws {
        app.staticTexts["EDIT"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["IMPORT"].waitForExistence(timeout: 4))
        app.staticTexts["IMPORT"].tap()

        // System Photos picker: pick the first thumbnail.
        let picker = app.images.matching(NSPredicate(format: "label CONTAINS 'Photo'")).firstMatch
        let anyImage = picker.waitForExistence(timeout: 8) ? picker : app.images.firstMatch
        XCTAssertTrue(anyImage.waitForExistence(timeout: 8), "photos picker showed no images")
        // Picker cells report as not hittable from outside the remote view;
        // tapping by coordinate works.
        anyImage.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        if !app.buttons["EXPORT"].waitForExistence(timeout: 10) {
            // The remote picker sometimes needs a second tap once settled.
            app.images.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(app.buttons["EXPORT"].waitForExistence(timeout: 15), "editor did not open after import")
        sleep(2) // first render
        shot("11-edit-loaded")
        app.buttons["LOW LIGHT"].tap()
        let vhs = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'VHS'")).firstMatch
        XCTAssertTrue(vhs.waitForExistence(timeout: 2))
        vhs.tap()
        sleep(1)
        shot("12-edit-vhs")
        app.buttons["EXPORT"].tap()
        // First export asks for add-only Photos access via a system alert.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons["Allow"]
        if allow.waitForExistence(timeout: 5) { allow.tap() }
        let saved = app.staticTexts["Saved a copy to Photos"].waitForExistence(timeout: 30)
        shot("13-edit-exported")
        let failure = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Export failed' OR label BEGINSWITH 'Photos access'")).firstMatch
        XCTAssertTrue(saved, "export did not report success: \(failure.exists ? failure.label : "no message")")
        app.buttons["chevron.left"].firstMatch.tap()
    }

    func testLandscapeLayout() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.staticTexts["DIGICAM"].waitForExistence(timeout: 3))
        sleep(1)
        shot("09-landscape")
        XCTAssertTrue(app.buttons["FX"].exists)
        XCTAssertTrue(app.staticTexts["ISO"].exists)
        app.buttons["FX"].tap()
        XCTAssertTrue(app.staticTexts["LOOKS"].waitForExistence(timeout: 3))
        
        app.buttons["xmark"].firstMatch.tap()
        XCUIDevice.shared.orientation = .portrait
    }
}
