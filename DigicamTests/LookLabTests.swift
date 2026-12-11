import XCTest
import CoreImage
import ImageIO
import UniformTypeIdentifiers
@testable import Digicam

/// Renders every look onto real photos for visual review. Runs only when
/// LOOK_LAB_DIR is set (pass TEST_RUNNER_LOOK_LAB_DIR to xcodebuild): reads
/// images from $LOOK_LAB_DIR/in and writes $LOOK_LAB_DIR/out/<photo>-<look>.jpg.
final class LookLabTests: XCTestCase {

    func testRenderLookLab() throws {
        guard let dir = ProcessInfo.processInfo.environment["LOOK_LAB_DIR"] else {
            throw XCTSkip("Set LOOK_LAB_DIR to render the look lab.")
        }
        let inDir = URL(fileURLWithPath: dir).appendingPathComponent("in")
        let outDir = URL(fileURLWithPath: dir).appendingPathComponent("out")
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let context = CIContext()
        let engine = LookEngine()
        let files = try FileManager.default.contentsOfDirectory(at: inDir, includingPropertiesForKeys: nil)
            .filter { ["jpg", "jpeg", "heic", "png"].contains($0.pathExtension.lowercased()) }
        XCTAssertFalse(files.isEmpty, "no input photos in \(inDir.path)")
        for file in files {
            guard var image = CIImage(contentsOf: file, options: [.applyOrientationProperty: true]) else { continue }
            // Work at 1200 px on the long side, like a screen-sized check.
            let scale = 1200 / max(image.extent.width, image.extent.height)
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let name = file.deletingPathExtension().lastPathComponent
            for look in Look.all {
                let out = engine.apply(look, to: image)
                let url = outDir.appendingPathComponent("\(name)-\(look.name).jpg")
                try context.writeJPEGRepresentation(of: out, to: url,
                                                    colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            }
        }
    }
}
