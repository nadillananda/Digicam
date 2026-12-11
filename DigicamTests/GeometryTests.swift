import XCTest
@testable import Digicam

final class FrameGeometryTests: XCTestCase {

    func testFitPortraitFrameInTallScreenLetterboxesTopAndBottom() {
        // 3:4 photo in a 390 x 600 area: full width, centered vertically.
        let rect = FrameGeometry.fit(aspect: 3.0 / 4.0, in: CGSize(width: 390, height: 600))
        XCTAssertEqual(rect.width, 390, accuracy: 0.01)
        XCTAssertEqual(rect.height, 520, accuracy: 0.01)
        XCTAssertEqual(rect.minY, 40, accuracy: 0.01)
    }

    func testFitWideFrameInLandscapePillarboxes() {
        // 4:3 in 844 x 390: full height, bars left and right.
        let rect = FrameGeometry.fit(aspect: 4.0 / 3.0, in: CGSize(width: 844, height: 390))
        XCTAssertEqual(rect.height, 390, accuracy: 0.01)
        XCTAssertEqual(rect.width, 520, accuracy: 0.01)
        XCTAssertEqual(rect.minX, 162, accuracy: 0.01)
    }

    func testFitNeverCrops() {
        for aspect in [0.5, 0.75, 1, 1.333, 1.777, 2.5] as [CGFloat] {
            let container = CGSize(width: 300, height: 500)
            let rect = FrameGeometry.fit(aspect: aspect, in: container)
            XCTAssertLessThanOrEqual(rect.width, container.width + 0.01)
            XCTAssertLessThanOrEqual(rect.height, container.height + 0.01)
            XCTAssertEqual(rect.width / rect.height, aspect, accuracy: 0.01)
        }
    }

    func testDevicePointPortraitBackCamera() {
        // Top-left of the portrait picture is the sensor's bottom-left
        // (sensor is landscape, rotated 90° clockwise for display).
        let p = FrameGeometry.devicePoint(fromDisplay: CGPoint(x: 0, y: 0), rotationAngle: 90, mirrored: false)
        XCTAssertEqual(p, CGPoint(x: 0, y: 1))
        let center = FrameGeometry.devicePoint(fromDisplay: CGPoint(x: 0.5, y: 0.5), rotationAngle: 90, mirrored: false)
        XCTAssertEqual(center, CGPoint(x: 0.5, y: 0.5))
    }

    func testDevicePointRoundTripsForEveryRotation() {
        // Rotating the display point back must land inside the unit square,
        // and distinct display points must stay distinct.
        let points = [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.9, y: 0.7)]
        for angle in [0, 90, 180, 270] as [CGFloat] {
            for mirrored in [false, true] {
                let mapped = points.map {
                    FrameGeometry.devicePoint(fromDisplay: $0, rotationAngle: angle, mirrored: mirrored)
                }
                for p in mapped {
                    XCTAssert((0...1).contains(p.x) && (0...1).contains(p.y))
                }
                XCTAssertNotEqual(mapped[0], mapped[1])
            }
        }
    }

    func testMirroringFlipsHorizontally() {
        let plain = FrameGeometry.devicePoint(fromDisplay: CGPoint(x: 0.2, y: 0.5), rotationAngle: 0, mirrored: false)
        let mirrored = FrameGeometry.devicePoint(fromDisplay: CGPoint(x: 0.2, y: 0.5), rotationAngle: 0, mirrored: true)
        XCTAssertEqual(plain.x, 0.2, accuracy: 0.0001)
        XCTAssertEqual(mirrored.x, 0.8, accuracy: 0.0001)
    }
}

final class CropAspectTests: XCTestCase {

    func testOriginalKeepsExtent() {
        let extent = CGRect(x: 0, y: 0, width: 4032, height: 3024)
        XCTAssertEqual(CropAspect.original.rect(in: extent), extent)
    }

    func testSquareIsCentered() {
        let rect = CropAspect.square.rect(in: CGRect(x: 0, y: 0, width: 4000, height: 3000))
        XCTAssertEqual(rect, CGRect(x: 500, y: 0, width: 3000, height: 3000))
    }

    func testEveryPresetFitsInsideAndHasItsRatio() {
        let extent = CGRect(x: 0, y: 0, width: 3024, height: 4032)
        for aspect in CropAspect.allCases {
            let rect = aspect.rect(in: extent)
            XCTAssertTrue(extent.contains(rect), "\(aspect) escapes the picture")
            if let ratio = aspect.ratio {
                XCTAssertEqual(rect.width / rect.height, ratio, accuracy: 0.01)
            }
        }
    }
}
