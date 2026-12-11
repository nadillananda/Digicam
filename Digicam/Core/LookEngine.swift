import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit

/// Applies a Look recipe to a CIImage. Stateless after init, so one instance
/// can serve a render path from any thread.
final class LookEngine {

    /// Each look's film-print color table, built once for the whole app
    /// (a Swift static is initialized once, thread-safely) and keyed by look ID.
    private static let cubes: [String: Data] = {
        var tables: [String: Data] = [:]
        for look in Look.all {
            if let print = look.print { tables[look.id] = print.makeCube() }
        }
        return tables
    }()

    /// The table for a look: the shared one for a stock look, or built on
    /// the spot for a look whose print was changed.
    static func cube(for look: Look) -> Data? {
        guard let print = look.print else { return nil }
        if let stock = Look.all.first(where: { $0.id == look.id }), stock.print == print {
            return cubes[look.id]
        }
        return print.makeCube()
    }

    /// Grain source: endless random noise, desaturated so grain is
    /// luminance-only like silver halide. It is never tiled: a repeated tile
    /// showed its edges as faint straight lines across the picture (seen in
    /// the editor on a real photo). Built eagerly: AVFoundation's filter
    /// handler may call `apply` from several threads at once.
    private let grainSource: CIImage = CIFilter.randomGenerator().outputImage!
        .applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: 0,
            kCIInputContrastKey: 1.6,
        ])

    /// Full recipe, applied in Chromagraph stack order. `grainOffset` shifts
    /// the grain pattern: the live preview and video pass a new random
    /// offset per frame so grain moves like real film; stills pass zero.
    func apply(_ look: Look, to input: CIImage, dateStamp: String? = nil,
               grainOffset: CGPoint = .zero) -> CIImage {
        var image = input

        // 0. Low-light help, before anything else: clean the high-ISO noise
        // (so the film grain added later lands on a clean base instead of
        // stacking on sensor noise), then brighten and open the shadows.
        if look.noiseReduction > 0 {
            image = image.applyingFilter("CINoiseReduction", parameters: [
                "inputNoiseLevel": look.noiseReduction,
                "inputSharpness": 0.4,
            ])
        }
        if look.exposureBoost > 0 {
            image = image.applyingFilter("CIExposureAdjust", parameters: [
                kCIInputEVKey: look.exposureBoost,
            ])
        }
        if look.shadowLift > 0 {
            image = image.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputShadowAmount": look.shadowLift,
                "inputHighlightAmount": 1.0,
            ])
        }

        // 1. White-balance shift (output rendering, not sensor WB)
        if look.temperature != 6500 || look.tint != 0 {
            image = image.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500, y: 0),
                "inputTargetNeutral": CIVector(x: look.temperature, y: look.tint),
            ])
        }

        // 2. Film print: tone curve and per-hue color in one color-table
        // pass, evaluated in sRGB-encoded space. Intensity mixes it with
        // the unprinted image.
        if let cube = Self.cube(for: look), look.printMix > 0 {
            let printed = image.applyingFilter("CIColorCubeWithColorSpace", parameters: [
                "inputCubeDimension": FilmPrint.cubeSize,
                "inputCubeData": cube,
                "inputColorSpace": CGColorSpace(name: CGColorSpace.sRGB)!,
            ])
            image = look.printMix >= 0.999 ? printed : printed.applyingFilter("CIDissolveTransition", parameters: [
                kCIInputTargetImageKey: image,
                kCIInputTimeKey: 1 - look.printMix,
            ])
        }

        // 2b. Legacy color response, for looks without a print
        if look.saturation != 1 {
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: look.saturation,
            ])
        }

        // 3. Tone curve
        if look.curve != Look.identityCurve {
            image = image.applyingFilter("CIToneCurve", parameters: [
                "inputPoint0": CIVector(cgPoint: look.curve[0]),
                "inputPoint1": CIVector(cgPoint: look.curve[1]),
                "inputPoint2": CIVector(cgPoint: look.curve[2]),
                "inputPoint3": CIVector(cgPoint: look.curve[3]),
                "inputPoint4": CIVector(cgPoint: look.curve[4]),
            ])
        }

        // 4. Highlight bloom (CCD glow). The glow is soft, so it's computed
        // at half resolution and only the glow itself (bloomed minus
        // unbloomed) is added back at full resolution: same look, about a
        // quarter of the GPU work (measured on an A12, where full-res bloom
        // pushed 1080p video past its frame budget).
        if look.bloomIntensity > 0 {
            image = addBloom(to: image, intensity: look.bloomIntensity, radius: look.bloomRadius)
        }

        // 5. Halation: film's red-orange glow around bright lights.
        // Extract highlights, blur them wide, tint warm, screen-blend back.
        if look.halationAmount > 0 {
            image = addHalation(to: image, amount: look.halationAmount,
                                radius: look.halationRadius)
        }

        // 6. Early-digicam oversharpening
        if look.sharpness > 0 {
            image = image.applyingFilter("CISharpenLuminance", parameters: [
                kCIInputSharpnessKey: look.sharpness,
            ])
        }

        // 7. Grain, scaled to output size so it stays resolution-independent
        if look.grainAmount > 0 {
            image = blendGrain(over: image, amount: look.grainAmount, offset: grainOffset)
        }

        // 8. Vignette
        if look.vignetteIntensity > 0 {
            image = image.applyingFilter("CIVignette", parameters: [
                kCIInputIntensityKey: look.vignetteIntensity,
                kCIInputRadiusKey: look.vignetteRadius,
            ])
        }

        // 9. Baked date stamp (capture path only)
        if let stamp = dateStamp {
            image = bakeDateStamp(stamp, over: image)
        }

        return image.cropped(to: input.extent)
    }

    private func addBloom(to image: CIImage, intensity: CGFloat, radius: CGFloat) -> CIImage {
        let extent = image.extent
        let half = CGAffineTransform(scaleX: 0.5, y: 0.5)
        let small = image.transformed(by: half)
        let bloomed = small
            .applyingFilter("CIBloom", parameters: [
                kCIInputIntensityKey: intensity,
                kCIInputRadiusKey: radius * 0.5,
            ])
            .cropped(to: small.extent)
        // Glow only: what bloom added on top of the small image. The subtract
        // blend computes background minus input, so this is bloomed − small.
        let glow = small
            .applyingFilter("CISubtractBlendMode", parameters: [kCIInputBackgroundImageKey: bloomed])
            .transformed(by: half.inverted())
            .cropped(to: extent)
        // Linear dodge adds the glow's color but keeps the picture opaque.
        // (CIAdditionCompositing also added the alpha, making it 2; the grain
        // blend after it then produced negative values, which turned dark
        // scenes black — caught by the dark-gradient check on the iPhone.)
        return glow
            .applyingFilter("CILinearDodgeBlendMode", parameters: [kCIInputBackgroundImageKey: image])
            .cropped(to: extent)
    }

    private func addHalation(to image: CIImage, amount: CGFloat, radius: CGFloat) -> CIImage {
        let extent = image.extent
        // Work at half resolution: the glow is a wide blur, so the lost
        // detail is invisible and the GPU does a quarter of the work.
        let half = CGAffineTransform(scaleX: 0.5, y: 0.5)
        // Keep only values above ~0.75; scale what remains back to full range.
        let highlights = image
            .transformed(by: half)
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 4, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 4, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 4, w: 0),
                "inputBiasVector": CIVector(x: -3, y: -3, z: -3, w: 0),
            ])
            .applyingFilter("CIColorClamp", parameters: [
                "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1),
            ])
        // Blur scaled to frame size so the glow is resolution-independent
        // (halved, because the highlights are at half resolution).
        let blurRadius = radius * max(extent.width, extent.height) / 2500.0 * 0.5
        let glow = highlights
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blurRadius])
            .transformed(by: half.inverted())
            .cropped(to: extent)
            // Tint the glow warm: full red, some green, almost no blue.
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 1.0 * amount, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 0.35 * amount, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0.08 * amount, w: 0),
            ])
        return glow.applyingFilter("CIScreenBlendMode", parameters: [
            kCIInputBackgroundImageKey: image,
        ]).cropped(to: extent)
    }

    private func blendGrain(over image: CIImage, amount: CGFloat, offset: CGPoint) -> CIImage {
        let extent = image.extent
        // ~1.5px grain on a 12MP frame, proportionally larger on preview frames.
        let scale = max(extent.width, extent.height) / 2500.0 * 1.5
        let tiled = grainSource
            .transformed(by: CGAffineTransform(translationX: offset.x, y: offset.y))
            .transformed(by: CGAffineTransform(scaleX: max(scale, 0.5), y: max(scale, 0.5)))
            .cropped(to: extent)
        // Center grain around mid-gray, weight by amount, soft-light over the image.
        let weighted = tiled.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: amount, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: amount, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: amount, w: 0),
            "inputBiasVector": CIVector(x: 0.5 * (1 - amount), y: 0.5 * (1 - amount), z: 0.5 * (1 - amount), w: 0),
        ])
        return weighted.applyingFilter("CISoftLightBlendMode", parameters: [
            kCIInputBackgroundImageKey: image,
        ])
    }

    /// Classic amber seven-segment date stamp, bottom-right like a '98
    /// compact, with a slight LED glow.
    private func bakeDateStamp(_ text: String, over image: CIImage) -> CIImage {
        let extent = image.extent
        let longSide = max(extent.width, extent.height)
        let height = longSide * SevenSegment.heightFraction
        guard let digits = SevenSegment.image(text, height: height) else { return image }
        var stamp = CIImage(cgImage: digits)
        let glow = stamp
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: height * 0.18])
            .cropped(to: stamp.extent.insetBy(dx: -height * 0.5, dy: -height * 0.5))
        stamp = stamp.composited(over: glow.applyingFilter("CIColorMatrix", parameters: [
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.7),
        ]))

        let margin = longSide * SevenSegment.marginFraction
        let offset = CGAffineTransform(
            translationX: extent.maxX - CGFloat(digits.width) - margin,
            y: extent.minY + margin)
        return stamp.transformed(by: offset)
            .composited(over: image)
    }
}

extension LookEngine {
    /// "'26 11 13" — the classic quote-decade stamp format.
    static func dateStampString(for date: Date = Date()) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "'%02d %2d %2d", (c.year ?? 0) % 100, c.month ?? 0, c.day ?? 0)
    }
}
