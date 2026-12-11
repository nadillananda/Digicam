import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit

/// Applies a Look recipe to a CIImage. Stateless after init, so one instance
/// can serve a render path from any thread.
final class LookEngine {

    /// Cached grain tile (expensive to generate, reused and tiled per frame).
    /// Built eagerly: AVFoundation's filter handler may call `apply` from
    /// several threads at once, and a lazy var is not safe for that.
    private let grainTile: CIImage = {
        let noise = CIFilter.randomGenerator().outputImage!
        // Desaturate so grain is luminance-only, like silver halide.
        let mono = noise.applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: 0,
            kCIInputContrastKey: 1.6,
        ])
        return mono.cropped(to: CGRect(x: 0, y: 0, width: 1024, height: 1024))
    }()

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

        // 2. Color response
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

        // 4. Highlight bloom (CCD glow)
        if look.bloomIntensity > 0 {
            image = image.applyingFilter("CIBloom", parameters: [
                kCIInputIntensityKey: look.bloomIntensity,
                kCIInputRadiusKey: look.bloomRadius,
            ]).cropped(to: input.extent)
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

    private func addHalation(to image: CIImage, amount: CGFloat, radius: CGFloat) -> CIImage {
        let extent = image.extent
        // Keep only values above ~0.75; scale what remains back to full range.
        let highlights = image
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
        // Blur scaled to frame size so the glow is resolution-independent.
        let blurRadius = radius * max(extent.width, extent.height) / 2500.0
        let glow = highlights
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blurRadius])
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
        let tiled = grainTile
            .transformed(by: CGAffineTransform(scaleX: max(scale, 0.5), y: max(scale, 0.5)))
            .applyingFilter("CIAffineTile")
            .transformed(by: CGAffineTransform(translationX: offset.x, y: offset.y))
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

    /// Classic orange 7-segment-style date stamp, bottom-right like a '98 compact.
    private func bakeDateStamp(_ text: String, over image: CIImage) -> CIImage {
        let extent = image.extent
        let fontSize = max(extent.width, extent.height) * 0.028
        guard let textFilter = CIFilter(name: "CITextImageGenerator") else { return image }
        textFilter.setValue(text, forKey: "inputText")
        textFilter.setValue("Menlo-Bold", forKey: "inputFontName")
        textFilter.setValue(fontSize, forKey: "inputFontSize")
        textFilter.setValue(1.0, forKey: "inputScaleFactor")
        guard var stamp = textFilter.outputImage else { return image }

        // Tint the white text the classic amber-orange, slight glow.
        stamp = stamp.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 1.0, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 0.55, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0.1, w: 0),
        ])
        stamp = stamp.applyingFilter("CIBloom", parameters: [
            kCIInputIntensityKey: 0.8, kCIInputRadiusKey: fontSize * 0.12,
        ])

        let margin = fontSize * 1.2
        let offset = CGAffineTransform(
            translationX: extent.maxX - stamp.extent.width - margin,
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
