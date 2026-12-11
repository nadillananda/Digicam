#if DEBUG
import SwiftUI
import AVFoundation
import Photos
import CoreImage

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

        camera.look = Look.all.first { $0.id == "chr64" }!
        camera.monitor = MonitorState(zebra: true, peaking: true)
        camera.histogramEnabled = true
        await pause(3)
        snapshot("03-chr64-all-monitors")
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
        camera.look = Look.all.first { $0.id == "ccd03" }!
        await pause(1.5)
        let previewSize = camera.videoDimensions
        let shutterTime = Date()
        camera.capturePhoto()
        let captured = await wait(seconds: 25) { self.camera.lastCapture != nil }
        log(String(format: "photo: captured=%@ seconds=%.2f preview frame=%dx%d",
                   captured ? "yes" : "no", Date().timeIntervalSince(shutterTime),
                   Int(previewSize.width), Int(previewSize.height)))
        if let jpeg = camera.lastCaptureJPEG {
            try? jpeg.write(to: dir.appendingPathComponent("04-photo.jpg"))
            if let image = CIImage(data: jpeg) {
                log("photo size=\(Int(image.extent.width))x\(Int(image.extent.height)) bytes=\(jpeg.count)")
                reproduceEditor(on: jpeg)
            }
        }
        await pause(3)
        log("photosAdd after capture=\(PHPhotoLibrary.authorizationStatus(for: .addOnly).rawValue)")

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
        camera.look = Look.all.first { $0.id == "ccd03" }!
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

    /// What EditView shows when opened from the thumbnail: CCD03 at 100% over
    /// the already-processed shot (finding C6), plus the export render time on
    /// the main thread (finding E1).
    private func reproduceEditor(on jpeg: Data) {
        guard let image = CIImage(data: jpeg, options: [.applyOrientationProperty: true]) else { return }
        let engine = LookEngine()
        let doubled = engine.apply(Look.all[1], to: image)
        let start = Date()
        if let data = context.jpegRepresentation(of: doubled, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) {
            try? data.write(to: dir.appendingPathComponent("04-photo-as-editor-shows.jpg"))
        }
        log(String(format: "editor full-res render on main thread: %.2f s", Date().timeIntervalSince(start)))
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
