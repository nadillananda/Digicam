import CoreImage
import CoreGraphics

/// A look: Digicam's film-print rendering (`FilmPrint`, one color table that
/// carries the tone curve and per-hue color) plus texture, layered as
/// low-light cleanup → white balance → film print → bloom → halation →
/// grain → vignette.
/// `intensity` weakens the whole look coherently: the print is mixed toward
/// the original and every texture parameter is scaled toward neutral.
/// Looks are grouped by shooting condition: the same signature look, tuned
/// for the light you're in (what Chromagraph users ask for most; see
/// docs/CHROMAGRAPH-RESEARCH.md).
enum LookCategory: String, CaseIterable {
    case daylight = "DAYLIGHT"
    case lowLight = "LOW LIGHT"
}

struct Look: Identifiable, Equatable {
    let id: String
    let name: String          // chip label, e.g. "CHROMA"
    let subtitle: String      // the light it's tuned for, shown in the drawer
    var category: LookCategory = .daylight

    // Legacy per-look tone and color, kept for looks without a film print.
    var curve: [CGPoint] = Look.identityCurve   // five points for CIToneCurve
    var saturation: CGFloat = 1                 // 1 = neutral
    var temperature: CGFloat = 6500             // 6500 = neutral; lower = warmer output
    var tint: CGFloat = 0                       // CITemperatureAndTint tint axis
    var isMono: Bool = false

    /// The film-print color table; nil renders without one (CLEAN).
    var print: FilmPrint?
    /// How much of the print to apply, 0...1 (set by `scaled(by:)`).
    var printMix: CGFloat = 1

    // Low-light help, applied first so the look works on a cleaner image.
    var noiseReduction: CGFloat = 0   // CINoiseReduction level; ~0.02 cleans high-ISO noise
    var shadowLift: CGFloat = 0       // 0...1, opens up dark areas without blowing highlights
    var exposureBoost: CGFloat = 0    // stops of digital gain for dim scenes

    // Texture
    var bloomIntensity: CGFloat = 0   // glow on light sources
    var bloomRadius: CGFloat = 8
    var halationAmount: CGFloat = 0   // red-orange glow around bright areas, like film
    var halationRadius: CGFloat = 24  // relative to a 2500px frame
    var sharpness: CGFloat = 0        // kept at 0 by the film looks: soft, natural edges
    var grainAmount: CGFloat = 0      // 0...1
    var vignetteIntensity: CGFloat = 0
    var vignetteRadius: CGFloat = 1.6

    /// Weaken the look by t (0 = no look, 1 = full).
    func scaled(by t: CGFloat) -> Look {
        func lerp(_ a: CGFloat, _ neutral: CGFloat) -> CGFloat { neutral + (a - neutral) * t }
        var l = self
        l.printMix = printMix * t
        l.curve = curve.map { CGPoint(x: $0.x, y: lerp($0.y, $0.x)) }
        l.saturation = isMono ? lerp(saturation, 0) + (1 - t) : lerp(saturation, 1)
        l.temperature = lerp(temperature, 6500)
        l.tint = lerp(tint, 0)
        l.noiseReduction = lerp(noiseReduction, 0)
        l.shadowLift = lerp(shadowLift, 0)
        l.exposureBoost = lerp(exposureBoost, 0)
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

    /// The signature film print: darker midtones, deep shadows, soft
    /// highlights, golden warmth, teal blues, olive greens, dense color.
    static let signaturePrint = FilmPrint(saturation: 0.88, density: 0.45, blueToTeal: 0.5,
                                          greenToOlive: 0.55, warmthHighlights: 0.05)

    /// A gentler curve for flat light: midtones less low, same soft top.
    static let softCurve: [ToneCurvePoint] = [
        .init(0, 0.015), .init(0.10, 0.055), .init(0.25, 0.18), .init(0.46, 0.41),
        .init(0.70, 0.67), .init(0.88, 0.85), .init(1, 0.95),
    ]

    /// The looks. Order defines each category's row in the drawer, and
    /// `all[1]` (CHROMA) is the default.
    static let all: [Look] = [
        // Straight-through reference.
        Look(id: "off", name: "CLEAN", subtitle: "no look"),

        // The signature look, for daylight: everything in the research.
        Look(id: "chroma", name: "CHROMA", subtitle: "signature",
             temperature: 6250,   // the golden undertone through the midtones
             print: signaturePrint,
             halationAmount: 0.3, halationRadius: 26,
             grainAmount: 0.07, vignetteIntensity: 0.05),

        // Low sun: warmer midtones and skin, longer glow; skies stay blue.
        Look(id: "golden", name: "GOLDEN", subtitle: "golden hour",
             temperature: 5850,
             print: FilmPrint(saturation: 0.95, density: 0.45, blueToTeal: 0.5, greenToOlive: 0.55,
                              warmthHighlights: 0.07, skinWarmth: 0.1),
             halationAmount: 0.4, halationRadius: 30,
             grainAmount: 0.07, vignetteIntensity: 0.07),

        // Gray skies: Chromagraph turns these muddy brown (its most common
        // complaint). Gentler curve, no added warmth, blues and greens kept.
        Look(id: "overcast", name: "OVERCAST", subtitle: "gray days",
             temperature: 6800,
             print: FilmPrint(tonePoints: softCurve, saturation: 1.02, density: 0.3,
                              blueToTeal: 0.3, greenToOlive: 0.3, warmthHighlights: 0,
                              coolShadows: 0.02),
             halationAmount: 0.15, halationRadius: 22,
             grainAmount: 0.06),

        // Lamps and bulbs: cools the orange cast so skin doesn't turn
        // "ghoulish" (the other common complaint), glow on light sources.
        Look(id: "indoor", name: "INDOOR", subtitle: "warm lamps", category: .lowLight,
             temperature: 7500, tint: -3,
             print: FilmPrint(exposure: 0.35, saturation: 0.9, density: 0.4,
                              greenToOlive: 0.4, warmthHighlights: 0.01, skinWarmth: 0),
             noiseReduction: 0.02,
             halationAmount: 0.35, halationRadius: 24,
             grainAmount: 0.09),

        // City at night: shadows lifted without blowing lights out, clean
        // blacks, strong glow on lights.
        Look(id: "night", name: "NIGHT", subtitle: "after dark", category: .lowLight,
             temperature: 7000,
             print: FilmPrint(exposure: 0.7, tonePoints: softCurve, saturation: 0.95, density: 0.35,
                              blueToTeal: 0.55, greenToOlive: 0.4, warmthHighlights: 0.02,
                              coolShadows: 0.05),
             noiseReduction: 0.035,
             halationAmount: 0.5, halationRadius: 30,
             grainAmount: 0.1, vignetteIntensity: 0.07),

        // Black-and-white print with the same tone curve and a warm paper tone.
        Look(id: "mono", name: "MONO", subtitle: "b&w print", category: .lowLight,
             isMono: true,
             print: FilmPrint(exposure: 0.2, warmthHighlights: 0.03, monochrome: true),
             noiseReduction: 0.02,
             halationAmount: 0.1,
             grainAmount: 0.14, vignetteIntensity: 0.08),
    ]
}
