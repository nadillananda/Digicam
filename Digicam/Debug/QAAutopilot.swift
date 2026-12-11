#if DEBUG
import SwiftUI
import AVFoundation
import Photos
import CoreImage
import ImageIO

/// Debug-only QA walk-through, started with the `-qaJourney` launch argument.
/// It drives the camera the way a user would (every look, monitors, a photo,
/// a short video, the front camera, landscape) and writes a log, preview
/// frames, UI snapshots and the captured photo to Documents/qa so they can be
/// copied off the device with `devicectl device copy from`.
@MainActor
final class QAAutopilot {
    static var isRequested: Bool { ProcessInfo.processInfo.arguments.contains("-qaJourney") }

    private let camera: CameraManager
    private let dir: URL
    private var lines: [String] = []
    private let context = CIContext()

    init(camera: CameraManager) {
        self.camera = camera
        dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("qa", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func run() async {
        let args = ProcessInfo.processInfo.arguments
        let runID = args.firstIndex(of: "-qaRun").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } ?? "manual"
        log("run=\(runID)")
        log("start: camera=\(AVCaptureDevice.authorizationStatus(for: .video).rawValue) "
            + "mic=\(AVCaptureDevice.authorizationStatus(for: .audio).rawValue) "
            + "photosAdd=\(PHPhotoLibrary.authorizationStatus(for: .addOnly).rawValue) "
            + "(0=not asked 1=restricted 2=denied 3=allowed 4=limited)")

        // Every look on a fixed gradient, rendered on this device's GPU, so
        // looks can be checked regardless of what the camera is pointed at.
        logSyntheticLooks()

        // Does the session start without anyone answering prompts?
        let started = await wait(seconds: 15) { self.camera.isSessionRunning }
        log("session running after launch: \(started)")
        await pause(4)
        snapshot("01-home")

        for look in Look.all {
            camera.look = look
            await pause(2.5)
            snapshot("02-look-\(look.name)")
        }

        camera.look = Look.all.first { $0.id == "golden" }!
        camera.monitor = MonitorState(zebra: true, peaking: true)
        camera.histogramEnabled = true
        await pause(3)
        snapshot("03-golden-all-monitors")
        camera.monitor = MonitorState()

        // Dials must open on the live values (finding M1): prepare each as
        // the dial does when it opens, then compare with the chips.
        for parameter in [Parameter.iso, .shutter, .wb, .focus] { camera.prepareManualControl(parameter) }
        log(String(format: "dials: live ISO=%.0f dial ISO=%.0f | live shutter=1/%.0f dial shutter=1/%.0f | live WB=%.0fK dial WB=%.0fK | live focus=%.2f dial focus=%.2f",
                   camera.currentISO, camera.iso,
                   1 / max(camera.currentShutterSeconds, 0.0001), 1 / camera.shutterSeconds,
                   camera.currentWBTemperature, camera.wbTemperature,
                   camera.currentLensPosition, camera.lensPosition))

        // Photo capture.
        camera.look = Look.all.first { $0.id == "chroma" }!
        await pause(1.5)
        let previewSize = camera.videoDimensions
        let shutterTime = Date()
        camera.capturePhoto()
        let captured = await wait(seconds: 25) { self.camera.lastCapture != nil }
        log(String(format: "photo: captured=%@ seconds=%.2f preview frame=%dx%d",
                   captured ? "yes" : "no", Date().timeIntervalSince(shutterTime),
                   Int(previewSize.width), Int(previewSize.height)))
        // Wait for the full render to replace the instant thumbnail.
        _ = await wait(seconds: 10) { self.camera.lastCaptureJPEG != nil && !self.camera.isCapturing }
        if let jpeg = camera.lastCaptureJPEG {
            try? jpeg.write(to: dir.appendingPathComponent("04-photo.jpg"))
            if let image = CIImage(data: jpeg) {
                log("photo size=\(Int(image.extent.width))x\(Int(image.extent.height)) bytes=\(jpeg.count)")
            }
            log("photo metadata: \(Self.describeMetadata(jpeg))")
            await exerciseEditor(with: jpeg)
        }
        await pause(3)
        log("photosAdd after capture=\(PHPhotoLibrary.authorizationStatus(for: .addOnly).rawValue)")

        // Looks drawer thumbnails: every look on the current scene.
        let thumbStart = Date()
        let thumbnails = await camera.lookThumbnails()
        log(String(format: "look thumbnails: %d of %d in %.2f s", thumbnails.count, Look.all.count,
                   Date().timeIntervalSince(thumbStart)))
        if let nite = thumbnails["night"]?.jpegData(compressionQuality: 0.8) {
            try? nite.write(to: dir.appendingPathComponent("04b-thumbnail-NIGHT.jpg"))
        }

        // Video.
        camera.setVideoMode(true)
        await pause(2)
        snapshot("05-video-idle")
        // Video renders every look at full 1080p: measure each one's cost.
        for look in Look.all {
            camera.look = look
            await pause(2.2)
            log("video look \(look.name): \(camera.diagnostics)")
        }
        camera.look = Look.all.first { $0.id == "chroma" }!
        await pause(1)
        camera.startRecording()
        await pause(5)
        snapshot("06-recording")
        camera.stopRecording()
        await pause(4)
        log("video: stopped, see console for save result")
        camera.setVideoMode(false)

        // Front camera.
        camera.flipCamera()
        await pause(4)
        snapshot("07-front")
        camera.flipCamera()
        await pause(3)

        // Landscape.
        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { error in
                print("QA: landscape request failed: \(error)")
            }
            await pause(4)
            snapshot("08-landscape")
            let dims = camera.videoDimensions
            log("landscape: frames \(Int(dims.width))x\(Int(dims.height)) (should be wider than tall)")
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
            await pause(3)
            let back = camera.videoDimensions
            log("portrait again: frames \(Int(back.width))x\(Int(back.height)) (should be taller than wide)")
        }

        snapshot("09-end")
        log("done")
        try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("journey.txt"),
                                                  atomically: true, encoding: .utf8)
    }

    /// The editor on the shot just taken: it must open on CLEAN (no second
    /// look), render a preview, apply adjustments, and export a copy that
    /// keeps the photo's metadata, without blocking the main thread.
    private func exerciseEditor(with jpeg: Data) async {
        let session = EditSession(initialJPEG: jpeg)
        log("editor: opens on \(session.look.name)")
        session.look = Look.all.first { $0.id == "night" }!
        session.adjustments.exposure = 0.5
        session.adjustments.crop = .square
        session.stampOn = true
        await session.refreshPreview()
        if let preview = session.preview?.jpegData(compressionQuality: 0.8) {
            try? preview.write(to: dir.appendingPathComponent("04c-editor-preview.jpg"))
        }
        log("editor: preview \(session.preview.map { "\(Int($0.size.width))x\(Int($0.size.height))" } ?? "missing")")

        // Export, measuring how long the main thread stays responsive.
        var mainThreadGaps: [Double] = []
        var last = Date()
        let start = Date()
        session.export()
        while session.isExporting, Date().timeIntervalSince(start) < 30 {
            try? await Task.sleep(nanoseconds: 20_000_000)
            mainThreadGaps.append(Date().timeIntervalSince(last))
            last = Date()
        }
        log(String(format: "editor export: %.2f s, longest main-thread stall %.0f ms, result: %@",
                   Date().timeIntervalSince(start), (mainThreadGaps.max() ?? 0) * 1000,
                   session.notice?.message ?? "no notice"))
        if let shared = session.sharedFile, let data = try? Data(contentsOf: shared) {
            try? data.write(to: dir.appendingPathComponent("04d-editor-export.jpg"))
            log("editor export metadata: \(Self.describeMetadata(data))")
        }
        session.cleanUp()
    }

    /// Size, orientation, date taken, ISO and exposure from a JPEG's metadata.
    private static func describeMetadata(_ data: Data) -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        else { return "unreadable" }
        let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        let iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [Int])?.first
        let exposure = exif[kCGImagePropertyExifExposureTime as String] as? Double
        return "\(props[kCGImagePropertyPixelWidth as String] ?? "?")x\(props[kCGImagePropertyPixelHeight as String] ?? "?")"
            + " orientation=\(props[kCGImagePropertyOrientation as String] ?? "none")"
            + " taken=\(exif[kCGImagePropertyExifDateTimeOriginal as String] ?? "none")"
            + " iso=\(iso.map(String.init) ?? "none")"
            + " exposure=\(exposure.map { String(format: "1/%.0f", 1 / $0) } ?? "none")"
    }

    /// Mean brightness (0-255) of each look applied to a dark and a bright
    /// gray gradient. A look that crushes everything to black shows ~0.
    private func logSyntheticLooks() {
        func gradient(from a: CGFloat, to b: CGFloat) -> CIImage {
            CIFilter(name: "CILinearGradient", parameters: [
                "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 1080, y: 0),
                "inputColor0": CIColor(red: a, green: a, blue: a),
                "inputColor1": CIColor(red: b, green: b, blue: b),
            ])!.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: 1080, height: 1440))
        }
        let engine = LookEngine()
        for (name, input) in [("dark", gradient(from: 0.0, to: 0.15)), ("bright", gradient(from: 0.2, to: 0.9))] {
            var parts: [String] = []
            for look in Look.all {
                let out = engine.apply(look, to: input)
                let mean = out.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: out.extent)])
                var px = [UInt8](repeating: 0, count: 4)
                context.render(mean, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                               format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
                parts.append("\(look.name)=\(px[0])/\(px[1])/\(px[2])")
            }
            log("synthetic \(name): " + parts.joined(separator: " "))
        }
    }

    // MARK: Helpers

    private func log(_ line: String) {
        let stamped = "[\(String(format: "%.1f", ProcessInfo.processInfo.systemUptime))] \(line)"
        lines.append(stamped)
        print("QA: \(stamped)")
    }

    /// Logs diagnostics and saves the current preview frame plus the UI.
    private func snapshot(_ name: String) {
        log("\(name): \(camera.diagnostics) look=\(camera.look.name)")
        if let frame = camera.previewFrame.take(),
           let data = context.jpegRepresentation(of: frame, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) {
            try? data.write(to: dir.appendingPathComponent("\(name)-frame.jpg"))
        }
        if let window = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow {
            let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
            let image = renderer.image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
            try? image.jpegData(compressionQuality: 0.8)?.write(to: dir.appendingPathComponent("\(name)-ui.jpg"))
        }
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private func wait(seconds: Double, until condition: @escaping () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            await pause(0.2)
        }
        return condition()
    }
}
#endif
