// Generates the Digicam app icon (1024x1024 PNG) with CoreGraphics.
// Design: near-black body, amber lens rings, viewfinder dot — the app's
// amber-on-black camcorder-OSD visual system as an icon.
// Run: swift tools/make_icon.swift Digicam/Assets.xcassets/AppIcon.appiconset/icon-1024.png

import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let size: CGFloat = 1024
let outPath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "icon-1024.png"

let ctx = CGContext(
    data: nil, width: Int(size), height: Int(size),
    bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r, green: g, blue: b, alpha: a)
}
let amber = rgb(1.0, 0.69, 0.0)

// Body: vertical near-black gradient with a faint top sheen.
let bodyColors = [rgb(0.13, 0.13, 0.14), rgb(0.05, 0.05, 0.055)] as CFArray
let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                          colors: bodyColors, locations: [0, 1])!
ctx.drawLinearGradient(gradient,
                       start: CGPoint(x: 0, y: size),
                       end: CGPoint(x: 0, y: 0), options: [])

let center = CGPoint(x: size / 2, y: size / 2)
func circle(_ radius: CGFloat, color: CGColor, lineWidth: CGFloat? = nil) {
    let rect = CGRect(x: center.x - radius, y: center.y - radius,
                      width: radius * 2, height: radius * 2)
    if let lw = lineWidth {
        ctx.setStrokeColor(color); ctx.setLineWidth(lw); ctx.strokeEllipse(in: rect)
    } else {
        ctx.setFillColor(color); ctx.fillEllipse(in: rect)
    }
}

// Lens: dark barrel, two amber rings, deep glass, aperture highlight.
circle(340, color: rgb(0.09, 0.09, 0.095))                 // outer barrel
circle(340, color: amber, lineWidth: 14)                   // outer amber ring
circle(260, color: rgb(0.03, 0.03, 0.035))                 // inner barrel step
circle(260, color: rgb(1.0, 0.69, 0.0, 0.55), lineWidth: 8) // inner ring, dimmer
circle(190, color: rgb(0.02, 0.02, 0.03))                  // glass

// Glass bloom: soft amber glow low-left, like a CCD highlight.
let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                      colors: [rgb(1.0, 0.69, 0.0, 0.45), rgb(1.0, 0.69, 0.0, 0.0)] as CFArray,
                      locations: [0, 1])!
ctx.saveGState()
ctx.addEllipse(in: CGRect(x: center.x - 190, y: center.y - 190, width: 380, height: 380))
ctx.clip()
ctx.drawRadialGradient(glow,
                       startCenter: CGPoint(x: center.x - 80, y: center.y - 80), startRadius: 0,
                       endCenter: CGPoint(x: center.x - 80, y: center.y - 80), endRadius: 230,
                       options: [])
ctx.restoreGState()

// Lens highlight dot, upper right.
circle(0, color: rgb(0, 0, 0, 0)) // no-op keeps structure clear
ctx.setFillColor(rgb(1, 1, 1, 0.85))
ctx.fillEllipse(in: CGRect(x: center.x + 60, y: center.y + 90, width: 56, height: 56))

// Viewfinder dot, top-right corner — the "REC" eye.
ctx.setFillColor(amber)
ctx.fillEllipse(in: CGRect(x: size - 190, y: size - 190, width: 80, height: 80))

let image = ctx.makeImage()!
let url = URL(fileURLWithPath: outPath) as CFURL
let dest = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, image, nil)
CGImageDestinationFinalize(dest)
print("wrote \(outPath)")
