import SwiftUI

/// Digicam visual system: near-black surfaces, amber accent (the color of a
/// camcorder OSD), monospaced values everywhere a number lives.
enum Theme {
    static let amber = Color(red: 1.0, green: 0.69, blue: 0.0)
    static let surface = Color(white: 0.07)
    static let chip = Color(white: 0.13)
    static let textDim = Color(white: 0.55)

    static func value(_ size: CGFloat = 13) -> Font {
        .system(size: size, weight: .semibold, design: .monospaced)
    }
    static func label(_ size: CGFloat = 9) -> Font {
        .system(size: size, weight: .bold, design: .monospaced)
    }
}

enum Format {
    static func shutter(_ seconds: Double) -> String {
        guard seconds > 0 else { return "--" }
        if seconds >= 0.4 { return String(format: "%.1f\"", seconds) }
        return "1/\(Int((1.0 / seconds).rounded()))"
    }
    static func iso(_ iso: Float) -> String { "\(Int(iso.rounded()))" }
    static func ev(_ bias: Float) -> String { String(format: "%+.1f", bias) }
    static func kelvin(_ k: Float) -> String { "\(Int(k.rounded() / 100) * 100)K" }
}
