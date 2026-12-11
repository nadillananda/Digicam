import CoreImage
import CoreMotion
import Foundation

/// Which monitoring overlays are baked into the preview render (never into
/// captured photos or recorded video — they are aids, not looks).
struct MonitorState {
    var zebra = false     // stripes over ~95 IRE highlights
    var peaking = false   // red edge highlight where focus bites
}

/// Core Image implementations of the viewfinder monitoring overlays.
enum MonitorRender {

    /// Diagonal stripes over near-clipped highlights (zebra at ~95 IRE).
    /// `signal` is the camera image before the look: a look that pulls
    /// highlights down must not hide real clipping.
    static func zebra(over image: CIImage, measuring signal: CIImage) -> CIImage {
        let extent = image.extent
        // Mask: luma above ~0.95 → white, else black.
        let luma = signal.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
        let mask = luma.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 20, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 20, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 20, w: 0),
            "inputBiasVector": CIVector(x: -19, y: -19, z: -19, w: 0),
        ]).applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1),
        ])

        // Diagonal stripe pattern, scaled to the frame.
        let stripeWidth = max(extent.width, extent.height) / 160
        let stripes = CIFilter(name: "CIStripesGenerator", parameters: [
            "inputColor0": CIColor(red: 0, green: 0, blue: 0, alpha: 0),
            "inputColor1": CIColor(red: 1, green: 1, blue: 1, alpha: 0.8),
            "inputWidth": stripeWidth,
            "inputCenter": CIVector(x: 0, y: 0),
        ])!.outputImage!
            .transformed(by: CGAffineTransform(rotationAngle: .pi / 4))
            .cropped(to: extent)

        let striped = stripes.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty().cropped(to: extent),
            kCIInputMaskImageKey: mask,
        ])
        return striped.composited(over: image).cropped(to: extent)
    }

    /// Red edge overlay where luminance edges are strong (focus peaking).
    /// Measured on the camera image before the look, lightly smoothed, so
    /// film grain and sensor noise don't light up as false focus.
    static func peaking(over image: CIImage, measuring signal: CIImage) -> CIImage {
        let extent = image.extent
        let edges = signal
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 0.8])
            .cropped(to: extent)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
            .applyingFilter("CIEdges", parameters: [kCIInputIntensityKey: 8])
            // Threshold the edge response, then paint it red.
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 6, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: -2.4, y: 0, z: 0, w: 0),
                "inputAVector": CIVector(x: 1, y: 0, z: 0, w: 0),
            ])
            .applyingFilter("CIColorClamp", parameters: [
                "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputMaxComponents": CIVector(x: 1, y: 0, z: 0, w: 1),
            ])
        return edges.applyingFilter("CIScreenBlendMode", parameters: [
            kCIInputBackgroundImageKey: image,
        ]).cropped(to: extent)
    }

    /// 32-bin luma histogram of a frame, as raw bin values (not normalized;
    /// the caller scales them so the display doesn't jump between frames).
    /// Costs a small render; call every few frames, not every frame.
    static func histogram(of image: CIImage, context: CIContext) -> [Float] {
        let bins = 32
        let histImage = image.applyingFilter("CIAreaHistogram", parameters: [
            kCIInputExtentKey: CIVector(cgRect: image.extent),
            "inputCount": bins,
            "inputScale": 32.0,
        ])
        var pixels = [UInt8](repeating: 0, count: bins * 4)
        context.render(histImage,
                       toBitmap: &pixels,
                       rowBytes: bins * 4,
                       bounds: CGRect(x: 0, y: 0, width: bins, height: 1),
                       format: .RGBA8,
                       colorSpace: nil)
        var out = [Float](repeating: 0, count: bins)
        for i in 0..<bins {
            let r = Float(pixels[i * 4]), g = Float(pixels[i * 4 + 1]), b = Float(pixels[i * 4 + 2])
            out[i] = (r + g + b) / (3 * 255)
        }
        return out
    }
}

/// CoreMotion wrapper for the horizon level indicator.
final class MotionLevel: ObservableObject {
    @Published var rollDegrees: Double = 0
    /// Phone lying flat (screen up or down): roll is meaningless then.
    @Published var isFlat = false
    private let manager = CMMotionManager()

    func start() {
        guard manager.isDeviceMotionAvailable else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 30
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let motion else { return }
            // Gravity vector → roll relative to the current interface orientation.
            let g = motion.gravity
            self?.isFlat = abs(g.z) > 0.9
            self?.rollDegrees = atan2(g.x, g.y) * 180 / .pi + 180
        }
    }

    func stop() { manager.stopDeviceMotionUpdates() }
}
