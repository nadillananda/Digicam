import CoreImage
import CoreGraphics

/// A film-emulation recipe, layered Chromagraph-style:
/// white balance shift → color response → tone curve → bloom → sharpen → grain → vignette.
/// `intensity` scales every parameter toward neutral so the recipe weakens
/// coherently instead of cross-fading with the original image.
struct Look: Identifiable, Equatable {
    let id: String
    let name: String          // chip label, e.g. "CCD03"
    let subtitle: String      // era reference shown in the carousel

    // Tone curve: five (x, y) points for CIToneCurve. Identity = x == y.
    var curve: [CGPoint]

    // Color response
    var saturation: CGFloat       // 1 = neutral
    var temperature: CGFloat      // 6500 = neutral; lower = warmer output
    var tint: CGFloat             // 0 = neutral; CITemperatureAndTint tint axis
    var isMono: Bool = false

    // Texture
    var bloomIntensity: CGFloat = 0   // CCD highlight glow
    var bloomRadius: CGFloat = 8
    var halationAmount: CGFloat = 0   // red-orange glow around bright lights
    var halationRadius: CGFloat = 24  // relative to a 2500px frame
    var sharpness: CGFloat = 0        // early-digicam oversharpening
    var grainAmount: CGFloat = 0      // 0...1
    var vignetteIntensity: CGFloat = 0
    var vignetteRadius: CGFloat = 1.6

    /// Linearly interpolate every parameter toward neutral by (1 - t).
    func scaled(by t: CGFloat) -> Look {
        func lerp(_ a: CGFloat, _ neutral: CGFloat) -> CGFloat { neutral + (a - neutral) * t }
        var l = self
        l.curve = curve.map { CGPoint(x: $0.x, y: lerp($0.y, $0.x)) }
        l.saturation = isMono ? lerp(saturation, 0) + (1 - t) : lerp(saturation, 1)
        l.temperature = lerp(temperature, 6500)
        l.tint = lerp(tint, 0)
        l.bloomIntensity = lerp(bloomIntensity, 0)
        l.halationAmount = lerp(halationAmount, 0)
        l.sharpness = lerp(sharpness, 0)
        l.grainAmount = lerp(grainAmount, 0)
        l.vignetteIntensity = lerp(vignetteIntensity, 0)
        return l
    }

    static func == (a: Look, b: Look) -> Bool { a.id == b.id }
}

extension Look {
    static let identityCurve: [CGPoint] = [
        .init(x: 0, y: 0), .init(x: 0.25, y: 0.25), .init(x: 0.5, y: 0.5),
        .init(x: 0.75, y: 0.75), .init(x: 1, y: 1),
    ]

    /// The six launch looks. Order defines the carousel.
    static let all: [Look] = [
        // Straight-through reference
        Look(id: "off", name: "CLEAN", subtitle: "no look",
             curve: identityCurve, saturation: 1, temperature: 6500, tint: 0),

        // Early-2000s CCD point-and-shoot: cool whites, punchy saturation,
        // clipped highlights that bloom, oversharpened edges.
        Look(id: "ccd03", name: "CCD03", subtitle: "2003 digicam",
             curve: [.init(x: 0, y: 0.02), .init(x: 0.25, y: 0.22), .init(x: 0.5, y: 0.55),
                     .init(x: 0.75, y: 0.86), .init(x: 1, y: 1)],
             saturation: 1.18, temperature: 7100, tint: 2,
             bloomIntensity: 0.35, bloomRadius: 6, sharpness: 0.55,
             grainAmount: 0.06, vignetteIntensity: 0.12),

        // Color negative stock: lifted blacks, soft highlight rolloff,
        // muted greens / warm skin, mid-weighted grain.
        Look(id: "n400", name: "N400", subtitle: "color negative",
             curve: [.init(x: 0, y: 0.06), .init(x: 0.25, y: 0.26), .init(x: 0.5, y: 0.52),
                     .init(x: 0.75, y: 0.76), .init(x: 1, y: 0.94)],
             saturation: 0.88, temperature: 6100, tint: 6,
             halationAmount: 0.35, halationRadius: 22,
             grainAmount: 0.30, vignetteIntensity: 0.18),

        // Slide film: contrasty S-curve, warm, saturated, fine grain + halation.
        Look(id: "chr64", name: "CHR64", subtitle: "slide film",
             curve: [.init(x: 0, y: 0), .init(x: 0.25, y: 0.19), .init(x: 0.5, y: 0.52),
                     .init(x: 0.75, y: 0.84), .init(x: 1, y: 1)],
             saturation: 1.14, temperature: 5900, tint: -3,
             halationAmount: 0.5, halationRadius: 28,
             grainAmount: 0.14, vignetteIntensity: 0.14),

        // B&W 400: strong S-curve, coarse grain, vignette.
        Look(id: "mono", name: "MONO", subtitle: "b&w 400",
             curve: [.init(x: 0, y: 0.02), .init(x: 0.25, y: 0.18), .init(x: 0.5, y: 0.5),
                     .init(x: 0.75, y: 0.83), .init(x: 1, y: 0.98)],
             saturation: 0, temperature: 6500, tint: 0, isMono: true,
             grainAmount: 0.45, vignetteIntensity: 0.28),

        // Instant film: lifted blacks, cyan shadows, cream highlights,
        // heavy vignette, soft rendering.
        Look(id: "instnt", name: "INSTNT", subtitle: "instant film",
             curve: [.init(x: 0, y: 0.09), .init(x: 0.25, y: 0.3), .init(x: 0.5, y: 0.54),
                     .init(x: 0.75, y: 0.74), .init(x: 1, y: 0.9)],
             saturation: 0.8, temperature: 5700, tint: 10,
             bloomIntensity: 0.25, bloomRadius: 14,
             grainAmount: 0.12, vignetteIntensity: 0.45, vignetteRadius: 1.9),

        // Camcorder: crushed low contrast, blue-green shift, bloom, desat.
        Look(id: "vhs", name: "VHS", subtitle: "camcorder",
             curve: [.init(x: 0, y: 0.08), .init(x: 0.25, y: 0.28), .init(x: 0.5, y: 0.5),
                     .init(x: 0.75, y: 0.72), .init(x: 1, y: 0.9)],
             saturation: 0.72, temperature: 7600, tint: -8,
             bloomIntensity: 0.5, bloomRadius: 12,
             grainAmount: 0.22, vignetteIntensity: 0.35),
    ]
}
