import CoreGraphics
import CoreImage

/// Draws text in the seven-segment style of a '90s compact camera's date
/// stamp: digits, apostrophe and space, slightly slanted. Used for the
/// stamp baked into photos and for the live preview of it, so both match.
enum SevenSegment {

    /// Where the stamp sits, shared by the photo and the preview: digit
    /// height and margin as fractions of the picture's long side.
    static let heightFraction: CGFloat = 0.034
    static let marginFraction: CGFloat = 0.034

    /// Amber with a slight orange cast, like the LED digits.
    static let color = CGColor(srgbRed: 1.0, green: 0.55, blue: 0.1, alpha: 1)

    // Segments, in a cell 0...1 wide and 0...2 tall (top-left origin).
    private enum Segment: CaseIterable { case a, b, c, d, e, f, g }

    private static let digits: [Character: Set<Segment>] = [
        "0": [.a, .b, .c, .d, .e, .f],
        "1": [.b, .c],
        "2": [.a, .b, .g, .e, .d],
        "3": [.a, .b, .g, .c, .d],
        "4": [.f, .g, .b, .c],
        "5": [.a, .f, .g, .c, .d],
        "6": [.a, .f, .g, .e, .d, .c],
        "7": [.a, .b, .c],
        "8": Set(Segment.allCases),
        "9": [.a, .b, .c, .d, .f, .g],
        "-": [.g],
    ]

    /// Renders `text` with digits `height` pixels tall. Returns nil for an
    /// empty string.
    static func image(_ text: String, height: CGFloat, color: CGColor = color) -> CGImage? {
        let digitWidth = height * 0.55
        let gap = height * 0.2
        let thickness = max(1, height * 0.13)
        let slant = height * 0.12
        let widths = text.map { width(of: $0, digitWidth: digitWidth, thickness: thickness) }
        guard !widths.isEmpty else { return nil }
        let totalWidth = widths.reduce(0, +) + gap * CGFloat(widths.count - 1) + slant + thickness
        let size = CGSize(width: ceil(totalWidth), height: ceil(height + thickness))

        guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Top-left origin, then a forward slant.
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.concatenate(CGAffineTransform(a: 1, b: 0, c: -slant / height, d: 1, tx: slant, ty: 0))
        ctx.setFillColor(color)

        var x = thickness / 2
        for (char, charWidth) in zip(text, widths) {
            if char == "'" {
                // A short tick at the top, like the quote before the year.
                ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: thickness / 2, width: thickness, height: height * 0.3),
                                   cornerWidth: thickness / 2, cornerHeight: thickness / 2, transform: nil))
            } else if let segments = digits[char] {
                for segment in segments {
                    ctx.addPath(path(for: segment, origin: CGPoint(x: x, y: thickness / 2),
                                     width: digitWidth, height: height, thickness: thickness))
                }
            }
            x += charWidth + gap
        }
        ctx.fillPath()
        return ctx.makeImage()
    }

    private static func width(of char: Character, digitWidth: CGFloat, thickness: CGFloat) -> CGFloat {
        switch char {
        case "'": return thickness
        case " ": return digitWidth * 0.35
        default: return digitWidth
        }
    }

    /// One segment as a rounded bar inside a digit cell.
    private static func path(for segment: Segment, origin: CGPoint, width w: CGFloat,
                             height h: CGFloat, thickness t: CGFloat) -> CGPath {
        let half = h / 2
        let inset = t * 0.6   // small gaps where segments meet
        let rect: CGRect
        switch segment {
        case .a: rect = CGRect(x: inset, y: 0, width: w - 2 * inset, height: t)
        case .g: rect = CGRect(x: inset, y: half - t / 2, width: w - 2 * inset, height: t)
        case .d: rect = CGRect(x: inset, y: h - t, width: w - 2 * inset, height: t)
        case .f: rect = CGRect(x: 0, y: inset, width: t, height: half - 2 * inset + t / 2)
        case .b: rect = CGRect(x: w - t, y: inset, width: t, height: half - 2 * inset + t / 2)
        case .e: rect = CGRect(x: 0, y: half + inset - t / 2, width: t, height: half - 2 * inset + t / 2)
        case .c: rect = CGRect(x: w - t, y: half + inset - t / 2, width: t, height: half - 2 * inset + t / 2)
        }
        return CGPath(roundedRect: rect.offsetBy(dx: origin.x, dy: origin.y),
                      cornerWidth: t / 2, cornerHeight: t / 2, transform: nil)
    }
}
