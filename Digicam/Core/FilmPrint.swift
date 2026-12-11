import Foundation
import CoreImage

/// A film-print rendering of tone and color, the core of Digicam's looks.
///
/// Modeled on what Chromagraph's look shows (see docs/CHROMAGRAPH-RESEARCH.md):
/// lower midtones with deep but unclipped shadows and soft highlights, a
/// golden cast in the highlights, blues that go deep and teal, greens that go
/// olive, and saturated colors that get denser (darker) rather than neon.
///
/// All of it is baked into a 3D color table and applied in one GPU pass, in
/// display (sRGB-encoded) space, where tone-curve points land where they
/// look like they should.
struct FilmPrint: Equatable {
    // Tone
    /// Stops of brightness before the curve, applied as a lift that keeps
    /// white at white: shadows and midtones open up, nothing clips.
    var exposure: Double = 0
    /// The print curve, sRGB-encoded in → out, drawn as a smooth monotone
    /// curve through these points. The default sits midtones lower than the
    /// input, keeps shadows deep but not crushed, and flattens toward a
    /// white below 1, so highlights roll off instead of blowing out.
    var tonePoints: [ToneCurvePoint] = FilmPrint.printCurve

    // Color
    var saturation: Double = 1        // overall, after the curve
    var density: Double = 0.3         // how much saturated colors darken
    var blueToTeal: Double = 0.4      // 0...1, pull blues toward teal/cyan
    var greenToOlive: Double = 0.3    // 0...1, pull greens toward olive, quieter
    var warmthHighlights: Double = 0.06 // golden cream in highlights
    var coolShadows: Double = 0.02    // slight teal in the deepest shadows
    var skinWarmth: Double = 0.05     // oranges and skin toward golden
    var purpleTaming: Double = 0.3    // film never renders neon violet
    var monochrome = false

    /// Calibrated against Chromagraph's published samples: midtones about a
    /// stop lower than the input, dense shadows, highlights ending at 93%.
    static let printCurve: [ToneCurvePoint] = [
        .init(0, 0.01), .init(0.10, 0.03), .init(0.25, 0.12), .init(0.46, 0.33),
        .init(0.70, 0.60), .init(0.88, 0.80), .init(1, 0.93),
    ]

    static let identity = FilmPrint(tonePoints: [.init(0, 0), .init(1, 1)],
                                    density: 0, blueToTeal: 0, greenToOlive: 0,
                                    warmthHighlights: 0, coolShadows: 0, skinWarmth: 0,
                                    purpleTaming: 0)

    // MARK: Color table

    /// Table resolution per axis: 33 is the grading standard (smooth, about
    /// 140k floats per look).
    static let cubeSize = 33

    /// The 3D table for CIColorCubeWithColorSpace, RGBA float, red fastest.
    func makeCube() -> Data {
        let n = Self.cubeSize
        var values = [Float](repeating: 0, count: n * n * n * 4)
        let curve = MonotoneCurve(points: tonePoints)
        var i = 0
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    let out = render(Double(r) / Double(n - 1),
                                     Double(g) / Double(n - 1),
                                     Double(b) / Double(n - 1), curve: curve)
                    values[i] = Float(out.0)
                    values[i + 1] = Float(out.1)
                    values[i + 2] = Float(out.2)
                    values[i + 3] = 1
                    i += 4
                }
            }
        }
        return values.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// One color, sRGB-encoded in and out.
    func render(_ r0: Double, _ g0: Double, _ b0: Double,
                curve: MonotoneCurve? = nil) -> (Double, Double, Double) {
        let curve = curve ?? MonotoneCurve(points: tonePoints)
        // 1. Exposure in linear light, as a lift that maps white to white.
        let gain = pow(2, exposure)
        let lift = { (x: Double) in x * gain / (1 + (gain - 1) * x) }
        var r = encode(lift(decode(r0)))
        var g = encode(lift(decode(g0)))
        var b = encode(lift(decode(b0)))

        // 2. Print tone curve, per channel like film dye layers: this also
        // gives the natural saturation lift in the midtones.
        r = curve.value(at: r); g = curve.value(at: g); b = curve.value(at: b)

        if monochrome {
            let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let warm = warmthHighlights * y * y
            return clamp3(y + warm, y + warm * 0.6, y - warm * 0.3)
        }

        // 3. Per-hue rendering in HSV.
        var (h, s, v) = toHSV(r, g, b)
        // Blues (around 220°) pulled toward teal (195°).
        let blueW = window(h, center: 220, width: 50)
        h -= blueToTeal * 25 * blueW
        s *= 1 + 0.1 * blueToTeal * blueW
        // Greens (around 120°) toward olive (85°), quieter and deeper.
        let greenW = window(h, center: 120, width: 55)
        h -= greenToOlive * 30 * greenW
        s *= 1 - 0.45 * greenToOlive * greenW
        v *= 1 - 0.15 * greenToOlive * greenW
        // Skin and oranges (around 28°) toward golden, slightly richer.
        let skinW = window(h, center: 28, width: 30)
        h += skinWarmth * 40 * (32 - h) / 32 * skinW
        s *= 1 + skinWarmth * skinW
        // Violets and magentas (around 290°) calmed.
        let purpleW = window(h, center: 290, width: 45)
        s *= 1 - purpleTaming * 0.5 * purpleW
        // Density: saturated colors darken, like dye on film.
        v *= 1 - density * pow(s, 1.5) * 0.35
        s = min(1, s * saturation)
        (r, g, b) = fromHSV(h, s, v)

        // 4. Split warmth: golden cream in bright neutrals (not in blue sky,
        // which stays blue), slightly teal deep shadows.
        let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let hi = smoothstep(0.45, 1.0, y) * warmthHighlights * (1 - blueW) * (1 - 0.6 * s)
        let lo = (1 - smoothstep(0.0, 0.25, y)) * coolShadows
        r += hi * 0.9 - lo * 0.6
        g += hi * 0.45 + lo * 0.15
        b += -hi * 0.6 + lo * 0.5

        return clamp3(r, g, b)
    }

    // MARK: Math

    private func decode(_ v: Double) -> Double {
        v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    private func encode(_ v: Double) -> Double {
        let c = min(max(v, 0), 1)
        return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
    }

    /// 1 at `center`, fading smoothly to 0 at ±width degrees (wraps at 360).
    private func window(_ hue: Double, center: Double, width: Double) -> Double {
        var d = abs(hue - center).truncatingRemainder(dividingBy: 360)
        if d > 180 { d = 360 - d }
        guard d < width else { return 0 }
        return 0.5 * (1 + cos(.pi * d / width))
    }

    private func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    private func clamp3(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        (min(max(r, 0), 1), min(max(g, 0), 1), min(max(b, 0), 1))
    }

    private func toHSV(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let maxV = max(r, g, b), minV = min(r, g, b), delta = maxV - minV
        var h = 0.0
        if delta > 1e-6 {
            if maxV == r { h = 60 * ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
            else if maxV == g { h = 60 * ((b - r) / delta + 2) }
            else { h = 60 * ((r - g) / delta + 4) }
        }
        if h < 0 { h += 360 }
        let s = maxV > 1e-6 ? delta / maxV : 0
        return (h, s, maxV)
    }

    private func fromHSV(_ h0: Double, _ s: Double, _ v: Double) -> (Double, Double, Double) {
        var h = h0.truncatingRemainder(dividingBy: 360)
        if h < 0 { h += 360 }
        let c = v * s
        let x = c * (1 - abs((h / 60).truncatingRemainder(dividingBy: 2) - 1))
        let m = v - c
        let (r, g, b): (Double, Double, Double)
        switch h {
        case ..<60: (r, g, b) = (c, x, 0)
        case ..<120: (r, g, b) = (x, c, 0)
        case ..<180: (r, g, b) = (0, c, x)
        case ..<240: (r, g, b) = (0, x, c)
        case ..<300: (r, g, b) = (x, 0, c)
        default: (r, g, b) = (c, 0, x)
        }
        return (r + m, g + m, b + m)
    }
}

/// A point on a tone curve, sRGB-encoded input → output.
struct ToneCurvePoint: Equatable {
    let x: Double
    let y: Double
    init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

/// Smooth curve through points that never overshoots or reverses
/// (Fritsch–Carlson monotone cubic), so a tone curve can't create bands or
/// make a brighter input come out darker.
struct MonotoneCurve {
    private let xs: [Double], ys: [Double], slopes: [Double]

    init(points: [ToneCurvePoint]) {
        let sorted = points.sorted { $0.x < $1.x }
        xs = sorted.map(\.x); ys = sorted.map(\.y)
        let n = xs.count
        guard n > 1 else { slopes = Array(repeating: 0, count: n); return }
        var secants = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) { secants[i] = (ys[i + 1] - ys[i]) / (xs[i + 1] - xs[i]) }
        var m = [Double](repeating: 0, count: n)
        m[0] = secants[0]; m[n - 1] = secants[n - 2]
        for i in 1..<(n - 1) {
            m[i] = secants[i - 1] * secants[i] <= 0 ? 0 : (secants[i - 1] + secants[i]) / 2
        }
        for i in 0..<(n - 1) where secants[i] != 0 {
            let a = m[i] / secants[i], b = m[i + 1] / secants[i]
            let h = a * a + b * b
            if h > 9 {
                let t = 3 / h.squareRoot()
                m[i] = t * a * secants[i]; m[i + 1] = t * b * secants[i]
            }
        }
        slopes = m
    }

    func value(at x: Double) -> Double {
        guard xs.count > 1 else { return ys.first ?? x }
        if x <= xs[0] { return ys[0] }
        if x >= xs[xs.count - 1] { return ys[ys.count - 1] }
        var i = 0
        while x > xs[i + 1] { i += 1 }
        let h = xs[i + 1] - xs[i], t = (x - xs[i]) / h
        let t2 = t * t, t3 = t2 * t
        return (2 * t3 - 3 * t2 + 1) * ys[i] + (t3 - 2 * t2 + t) * h * slopes[i]
            + (-2 * t3 + 3 * t2) * ys[i + 1] + (t3 - t2) * h * slopes[i + 1]
    }
}
