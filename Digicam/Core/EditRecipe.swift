import CoreImage

/// Basic corrections applied before the look, the way Dazz Cam and
/// Chromagraph offer them: exposure, contrast, saturation, warmth, extra
/// grain, and a crop to a fixed aspect ratio.
struct Adjustments: Equatable {
    var exposure: CGFloat = 0      // stops, -2...2
    var contrast: CGFloat = 1      // 0.5...1.5
    var saturation: CGFloat = 1    // 0...2
    var warmth: CGFloat = 0        // -1 (cooler) ... 1 (warmer)
    var grain: CGFloat = 0         // extra grain on top of the look, 0...1
    var crop: CropAspect = .original

    var isNeutral: Bool { self == Adjustments() }
}

/// Crop presets, centered on the picture.
enum CropAspect: String, CaseIterable, Identifiable {
    case original = "ORIGINAL"
    case square = "1:1"
    case portrait4x5 = "4:5"
    case classic3x2 = "3:2"
    case wide16x9 = "16:9"
    case story9x16 = "9:16"

    var id: String { rawValue }

    /// Width / height, or nil to keep the picture's own shape.
    var ratio: CGFloat? {
        switch self {
        case .original: return nil
        case .square: return 1
        case .portrait4x5: return 4.0 / 5.0
        case .classic3x2: return 3.0 / 2.0
        case .wide16x9: return 16.0 / 9.0
        case .story9x16: return 9.0 / 16.0
        }
    }

    /// The largest centered rectangle of this shape inside `extent`.
    func rect(in extent: CGRect) -> CGRect {
        guard let ratio else { return extent }
        var size = CGSize(width: extent.width, height: extent.width / ratio)
        if size.height > extent.height {
            size = CGSize(width: extent.height * ratio, height: extent.height)
        }
        return CGRect(x: (extent.midX - size.width / 2).rounded(),
                      y: (extent.midY - size.height / 2).rounded(),
                      width: size.width.rounded(), height: size.height.rounded())
    }
}

/// Everything the editor applies to a picture: crop, corrections, look,
/// and optionally a date stamp. The same recipe drives the live preview,
/// photo export and every frame of a video export.
struct EditRecipe {
    var look: Look              // already scaled by intensity
    var adjustments = Adjustments()
    var dateStamp: String?

    func apply(to input: CIImage, engine: LookEngine, grainOffset: CGPoint = .zero) -> CIImage {
        let cropRect = adjustments.crop.rect(in: input.extent)
        // Crop, then move the result back to the origin so later stages and
        // video render sizes see a plain (0, 0, w, h) picture.
        var image = input.cropped(to: cropRect)
            .transformed(by: CGAffineTransform(translationX: -cropRect.minX, y: -cropRect.minY))
        image = correct(image)
        var look = look
        look.grainAmount = min(1, look.grainAmount + adjustments.grain)
        return engine.apply(look, to: image, dateStamp: dateStamp, grainOffset: grainOffset)
    }

    private func correct(_ input: CIImage) -> CIImage {
        let a = adjustments
        var image = input
        if a.exposure != 0 {
            image = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: a.exposure])
        }
        if a.contrast != 1 || a.saturation != 1 {
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: a.contrast,
                kCIInputSaturationKey: a.saturation,
            ])
        }
        if a.warmth != 0 {
            // Positive warmth renders as if lit by warmer light.
            image = image.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500, y: 0),
                "inputTargetNeutral": CIVector(x: 6500 - a.warmth * 1800, y: 0),
            ])
        }
        return image.cropped(to: input.extent)
    }
}
