import XCTest
import CoreImage
import ImageIO
import UniformTypeIdentifiers
@testable import Digicam

final class LookTests: XCTestCase {

    func testScaledToZeroIsNeutral() {
        for look in Look.all where !look.isMono {
            let neutral = look.scaled(by: 0)
            XCTAssertEqual(neutral.curve, Look.identityCurve, "\(look.name) curve")
            XCTAssertEqual(neutral.saturation, 1, accuracy: 0.0001)
            XCTAssertEqual(neutral.temperature, 6500, accuracy: 0.0001)
            XCTAssertEqual(neutral.grainAmount, 0)
            XCTAssertEqual(neutral.noiseReduction, 0)
            XCTAssertEqual(neutral.exposureBoost, 0)
        }
    }

    func testScaledToOneIsUnchanged() {
        for look in Look.all {
            let same = look.scaled(by: 1)
            XCTAssertEqual(same.curve, look.curve)
            XCTAssertEqual(same.saturation, look.saturation, accuracy: 0.0001)
            XCTAssertEqual(same.grainAmount, look.grainAmount, accuracy: 0.0001)
        }
    }

    func testMonoAtZeroIntensityKeepsColor() {
        let mono = Look.all.first { $0.isMono }!
        XCTAssertEqual(mono.print?.monochrome, true)
        XCTAssertEqual(mono.scaled(by: 0).printMix, 0, accuracy: 0.0001)
        XCTAssertEqual(mono.scaled(by: 1).printMix, 1, accuracy: 0.0001)
    }

    func testEveryLowLightLookCleansNoise() {
        for look in Look.all where look.category == .lowLight {
            XCTAssertGreaterThan(look.noiseReduction, 0, "\(look.name) adds grain without denoising")
        }
    }

    func testLookIDsAreUnique() {
        XCTAssertEqual(Set(Look.all.map(\.id)).count, Look.all.count)
    }

    func testEngineKeepsExtentForEveryLook() {
        let input = CIImage(color: CIColor(red: 0.5, green: 0.4, blue: 0.3)).cropped(to: CGRect(x: 0, y: 0, width: 400, height: 300))
        let engine = LookEngine()
        for look in Look.all {
            let out = engine.apply(look, to: input, dateStamp: "'26 12 11")
            XCTAssertEqual(out.extent, input.extent, "\(look.name) changed the frame size")
        }
    }
}

final class FormatTests: XCTestCase {

    func testShutter() {
        XCTAssertEqual(Format.shutter(1.0 / 60), "1/60")
        XCTAssertEqual(Format.shutter(1.0 / 8000), "1/8000")
        XCTAssertEqual(Format.shutter(0.5), "0.5\"")
    }

    func testShutterAngle() {
        XCTAssertEqual(Format.shutterAngle(1.0 / 60, fps: 30), "180°")
        XCTAssertEqual(Format.shutterAngle(1.0 / 30, fps: 30), "360°")
    }

    func testKelvinRoundsToHundreds() {
        XCTAssertEqual(Format.kelvin(5649), "5600K")
        XCTAssertEqual(Format.kelvin(5651), "5700K")
    }

    func testTimecodeAndFocus() {
        XCTAssertEqual(Format.timecode(3725), "01:02:05")
        XCTAssertEqual(Format.focus(0.42), "42%")
    }

    func testDateStampFormat() {
        var components = DateComponents()
        components.year = 2026; components.month = 3; components.day = 7
        let date = Calendar.current.date(from: components)!
        XCTAssertEqual(LookEngine.dateStampString(for: date), "'26  3  7")
    }
}

final class SevenSegmentTests: XCTestCase {

    func testRendersAtRequestedHeight() throws {
        let image = try XCTUnwrap(SevenSegment.image("'26 12 11", height: 40))
        XCTAssertGreaterThanOrEqual(image.height, 40)
        XCTAssertGreaterThan(image.width, image.height * 3)
    }

    func testLongerTextIsWider() throws {
        let short = try XCTUnwrap(SevenSegment.image("1", height: 30))
        let long = try XCTUnwrap(SevenSegment.image("12345", height: 30))
        XCTAssertGreaterThan(long.width, short.width)
    }

    func testEmptyTextRendersNothing() {
        XCTAssertNil(SevenSegment.image("", height: 30))
    }
}

final class CameraPreferencesTests: XCTestCase {

    func testRoundTrip() {
        let defaults = UserDefaults(suiteName: "digicam.tests.\(UUID().uuidString)")!
        var prefs = CameraPreferences()
        prefs.lookID = "night"
        prefs.intensity = 0.6
        prefs.zebra = true
        prefs.videoMode = true
        prefs.save(to: defaults)
        XCTAssertEqual(CameraPreferences.load(from: defaults), prefs)
    }

    func testMissingDataGivesDefaults() {
        let defaults = UserDefaults(suiteName: "digicam.tests.\(UUID().uuidString)")!
        XCTAssertEqual(CameraPreferences.load(from: defaults), CameraPreferences())
    }
}

@MainActor
final class EditSessionTests: XCTestCase {

    /// A tiny JPEG carrying an EXIF capture date and a rotated orientation.
    private func jpegWithMetadata() throws -> Data {
        let image = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 40, height: 30))
        let cg = try XCTUnwrap(CIContext().createCGImage(image, from: image.extent))
        let data = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        let props: [String: Any] = [
            kCGImagePropertyOrientation as String: 6,
            kCGImagePropertyExifDictionary as String: [
                kCGImagePropertyExifDateTimeOriginal as String: "2019:08:24 17:05:00",
            ],
        ]
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return data as Data
    }

    func testPhotoSourceReadsTakenDateAndUprightsOrientation() throws {
        let photo = try XCTUnwrap(EditSession.photoSource(from: jpegWithMetadata()))
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: try XCTUnwrap(photo.takenAt))
        XCTAssertEqual(parts.year, 2019)
        XCTAssertEqual(parts.month, 8)
        XCTAssertEqual(parts.day, 24)
        // Orientation 6 (rotated) is applied to the pixels: 40x30 becomes 30x40.
        XCTAssertEqual(photo.image.extent.size, CGSize(width: 30, height: 40))
        XCTAssertEqual(photo.metadata[kCGImagePropertyOrientation as String] as? Int, 1)
    }

    func testStampUsesTheDateThePhotoWasTaken() throws {
        let session = EditSession(initialJPEG: try jpegWithMetadata())
        session.stampOn = true
        XCTAssertEqual(session.recipe().dateStamp, "'19  8 24")
        XCTAssertEqual(session.look.id, "off", "opening a shot must not stack a second look")
    }
}

final class EditRecipeTests: XCTestCase {

    /// A gradient so any processing shows up in the pixels.
    private func gradient() -> CIImage {
        CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 64, y: 48),
            "inputColor0": CIColor(red: 0.1, green: 0.3, blue: 0.2),
            "inputColor1": CIColor(red: 0.9, green: 0.7, blue: 0.4),
        ])!.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: 64, height: 48))
    }

    private func pixels(_ image: CIImage) -> [UInt8] {
        let context = CIContext()
        let w = Int(image.extent.width), h = Int(image.extent.height)
        var data = [UInt8](repeating: 0, count: w * h * 4)
        context.render(image, toBitmap: &data, rowBytes: w * 4, bounds: image.extent,
                       format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return data
    }

    /// The editor's "before" side is the CLEAN recipe with only the crop: it
    /// must leave the picture's pixels exactly as they were.
    func testCleanRecipeLeavesPixelsUnchanged() {
        let input = gradient()
        let clean = EditRecipe(look: Look.all[0], adjustments: Adjustments())
        let out = clean.apply(to: input, engine: LookEngine())
        let a = pixels(input), b = pixels(out)
        let maxDiff = zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0
        XCTAssertLessThanOrEqual(maxDiff, 1, "CLEAN changed pixels by up to \(maxDiff)")
    }
}

/// Every look must keep a dark scene visible and the picture opaque. A
/// compositing bug once made every bloom look render dark scenes pure black
/// (alpha summed to 2, then the grain blend went negative); bright test
/// photos didn't show it.
final class LookRenderingTests: XCTestCase {

    private func gradient(from a: CGFloat, to b: CGFloat) -> CIImage {
        CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 1080, y: 0),
            "inputColor0": CIColor(red: a, green: a, blue: a),
            "inputColor1": CIColor(red: b, green: b, blue: b),
        ])!.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: 1080, height: 1440))
    }

    /// Mean RGBA as floats (no clamping, so negatives and NaN show).
    private func mean(_ image: CIImage) -> [Float] {
        let avg = image.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: image.extent)])
        var px = [Float](repeating: 0, count: 4)
        CIContext().render(avg, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                           format: .RGBAf, colorSpace: nil)
        return px
    }

    func testEveryLookKeepsDarkScenesVisibleAndOpaque() {
        let engine = LookEngine()
        for (name, input) in [("dark", gradient(from: 0, to: 0.15)), ("bright", gradient(from: 0.2, to: 0.9))] {
            for look in Look.all {
                for offset in [CGPoint.zero, CGPoint(x: 137, y: 291)] {
                    let m = mean(engine.apply(look, to: input, dateStamp: nil, grainOffset: offset))
                    XCTAssert(m[0...2].allSatisfy { $0.isFinite && $0 > 0.001 },
                              "\(look.name) on \(name) gradient rendered \(m)")
                    XCTAssertEqual(m[3], 1, accuracy: 0.001, "\(look.name) on \(name) gradient alpha \(m[3])")
                }
            }
        }
    }
}
