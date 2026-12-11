import SwiftUI
import UIKit

/// Digicam visual system: near-black surfaces, amber accent (the color of a
/// camcorder OSD), monospaced values everywhere a number lives.
enum Theme {
    static let amber = Color(red: 1.0, green: 0.69, blue: 0.0)
    static let surface = Color(white: 0.07)
    static let chip = Color(white: 0.13)
    static let textDim = Color(white: 0.55)

    static func value(_ size: CGFloat = 13) -> Font {
        .system(size: scaled(size), weight: .semibold, design: .monospaced)
    }
    /// Labels are never smaller than 9 pt, whatever a call site asks for.
    static func label(_ size: CGFloat = 9) -> Font {
        .system(size: scaled(max(size, 9)), weight: .bold, design: .monospaced)
    }

    /// Follows the system text size, capped at 140% so the camera's dense
    /// layout still fits.
    private static func scaled(_ size: CGFloat) -> CGFloat {
        min(UIFontMetrics.default.scaledValue(for: size), size * 1.4)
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
    static func kelvin(_ k: Float) -> String { "\(Int((k / 100).rounded()) * 100)K" }
    /// Manual focus as a percentage of the lens travel (0% near, 100% far).
    static func focus(_ lensPosition: Float) -> String { "\(Int((lensPosition * 100).rounded()))%" }
    /// Video shutter as an angle, Blackmagic-style: 1/60 at 30fps = 180°.
    static func shutterAngle(_ seconds: Double, fps: Double) -> String {
        "\(Int((seconds * fps * 360).rounded()))°"
    }
    static func timecode(_ totalSeconds: Int) -> String {
        String(format: "%02d:%02d:%02d", totalSeconds / 3600, (totalSeconds / 60) % 60, totalSeconds % 60)
    }
}

/// Text buttons: the padding and background are part of the tappable area
/// (styling applied outside a Button is not), and the touch target is at
/// least 44 pt tall and wide even when the visible pill is smaller.
/// Found on the device run: several buttons were only tappable on their
/// 12 pt-tall text.
struct TargetButtonStyle: ButtonStyle {
    var fill: Color = .clear
    var capsule = false
    var cornerRadius: CGFloat = 8
    var horizontalPadding: CGFloat = 12
    var verticalPadding: CGFloat = 7

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background {
                if capsule {
                    Capsule().fill(fill)
                } else {
                    RoundedRectangle(cornerRadius: cornerRadius).fill(fill)
                }
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}
