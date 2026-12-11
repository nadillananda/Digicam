import AVFoundation
import CoreImage
import ImageIO
import UIKit
import Photos
import Combine

/// Which parameters are under manual control (Blackmagic-style per-parameter A/M).
struct ManualState {
    var iso = false
    var shutter = false
    var whiteBalance = false
    var focus = false
}

/// Camera access as the UI needs it: unknown until the user answers.
enum CameraAccess {
    case unknown, granted, denied
}

/// Everything a photo needs from the moment the shutter is pressed, so
/// changing the look while the photo is still processing doesn't change it.
struct CaptureRequest {
    let look: Look                 // already scaled by intensity
    let dateStamp: String?
    let position: AVCaptureDevice.Position
}

/// Session work runs on `sessionQueue`; all @Published state is written on the
/// main thread (UI bindings also mutate it there). Preview frames flow through
/// `previewFrame`, a lock-guarded mailbox, to the Metal viewfinder. No queue
/// ever waits synchronously on the main thread.
final class CameraManager: NSObject, ObservableObject {

    // MARK: Published state (drives the parameter chips)
    @Published private(set) var access = CameraAccess.unknown
    @Published var isSessionRunning = false
    @Published var manual = ManualState()

    @Published var iso: Float = 100                  // manual target
    @Published var shutterSeconds: Double = 1.0 / 60 // manual target
    @Published var evBias: Float = 0                 // auto-exposure bias
    @Published var wbTemperature: Float = 5600       // manual target, Kelvin
    @Published var lensPosition: Float = 0.5         // manual target, 0...1

    // Live auto values read from the device (shown on chips while in A)
    @Published var currentISO: Float = 100
    @Published var currentShutterSeconds: Double = 1.0 / 60

    @Published private(set) var position: AVCaptureDevice.Position = .back
    @Published var isCapturing = false
    @Published var lastCapture: UIImage?             // small thumbnail for the EDIT button
    private(set) var lastCaptureJPEG: Data?          // full render, handed to the editor
    @Published var videoDimensions = CGSize.zero     // actual recorded frame size
    @Published var photoMegapixels = 12
    @Published var focusPoint: CGPoint?              // normalized display point, for the reticle
    @Published var zoomFactor: CGFloat = 1.0

    /// The preview connection's rotation (90 = portrait). The viewfinder
    /// needs it to map taps back to the sensor.
    @Published private(set) var previewRotation: CGFloat = 90
    private var captureRotation: CGFloat = 90        // main only; follows gravity

    /// Short message for the user: saved, not saved and why, camera not ready.
    @Published var notice: Notice?

    // Video recording
    @Published private(set) var isVideoMode = false
    @Published var isRecording = false
    @Published var recordingSeconds = 0
    // Recorder is created on the video queue but also read from the audio
    // queue, so access goes through a lock.
    private let recorderLock = NSLock()
    private var _recorder: VideoRecorder?
    private var recorder: VideoRecorder? {
        get { recorderLock.lock(); defer { recorderLock.unlock() }; return _recorder }
        set { recorderLock.lock(); _recorder = newValue; recorderLock.unlock() }
    }
    private var recorderArmed = false                // videoQueue only
    private var recordingTimer: Timer?

    // Look state (drives both preview and capture render)
    @Published var look: Look = Look.all[1] {        // CCD03 by default
        didSet { previewFrame.setLook(look, intensity: lookIntensity) }
    }
    @Published var lookIntensity: CGFloat = 1.0 {
        didSet { previewFrame.setLook(look, intensity: lookIntensity) }
    }
    @Published var dateStampEnabled = true

    // Monitoring overlays (preview-only aids; never baked into captures)
    @Published var monitor = MonitorState() {
        didSet { previewFrame.setMonitor(monitor) }
    }
    @Published var histogramEnabled = true {
        didSet { previewFrame.setHistogramEnabled(histogramEnabled) }
    }
    @Published var histogramBins: [Float] = Array(repeating: 0, count: 32)

    // Device capability ranges (for dial bounds)
    @Published var isoRange: ClosedRange<Float> = 32...3200
    @Published var shutterRange: ClosedRange<Double> = (1.0 / 8000)...(1.0 / 3)

    // MARK: Internals
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "digicam.session")
    private let videoQueue = DispatchQueue(label: "digicam.video")
    private var device: AVCaptureDevice?             // sessionQueue only
    private var videoInput: AVCaptureDeviceInput?    // sessionQueue only
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private var audioInput: AVCaptureDeviceInput?    // sessionQueue only
    private let audioQueue = DispatchQueue(label: "digicam.audio")
    private var kvoObservations: [NSKeyValueObservation] = []
    private let captureEngine = LookEngine()
    private let captureContext = CIContext(options: [.cacheIntermediates: false])
    private let monitorContext = CIContext(options: [.cacheIntermediates: false])
    private var frameCounter = 0 // videoQueue only
    private let pendingCaptures = PendingCaptures()
    private var noticeDismissal: DispatchWorkItem?   // main only
    private var focusDismissal: DispatchWorkItem?    // main only

    // One render per camera frame: the look recipe is rendered once into a
    // pooled BGRA buffer on the video queue; the viewfinder blits it, the
    // recorder appends it as-is, and the histogram samples it. Rendering the
    // lazy CIImage in each consumer (the old design) ran the whole filter
    // chain two to three times per frame and choked an A12.
    private let renderContext = CIContext(options: [.cacheIntermediates: false]) // videoQueue only
    private var renderPool: CVPixelBufferPool?       // videoQueue only
    private var renderPoolSize = CGSize.zero         // videoQueue only

    /// Latest filtered preview frame, consumed by the Metal viewfinder.
    let previewFrame = FrameBox()

    #if DEBUG
    // QA instrumentation: frame rate, render cost, frame size, capture latency.
    // Read by the UI tests through a hidden accessibility element.
    @Published var diagnostics = ""
    private var diagWindowStart = CFAbsoluteTimeGetCurrent() // videoQueue only
    private var diagFrames = 0                                // videoQueue only
    private var diagRenderTotal = 0.0                         // videoQueue only
    private var diagShutterPressed: CFAbsoluteTime = 0        // main only
    private var diagLastCaptureMs = 0                         // main only
    #endif

    private func onMain(_ body: @escaping () -> Void) {
        if Thread.isMainThread { body() } else { DispatchQueue.main.async(execute: body) }
    }

    // MARK: Notices

    /// Shows a notice and hides it after its duration. Main thread.
    func post(_ notice: Notice) {
        onMain {
            self.noticeDismissal?.cancel()
            self.notice = notice
            let dismissal = DispatchWorkItem { [weak self] in
                if self?.notice?.id == notice.id { self?.notice = nil }
            }
            self.noticeDismissal = dismissal
            DispatchQueue.main.asyncAfter(deadline: .now() + notice.duration, execute: dismissal)
        }
    }

    // MARK: Lifecycle

    /// Asks for camera access only; the microphone is requested the first
    /// time the user switches to video, so the preview never waits on it.
    @MainActor
    func start() async {
        let granted = await AVCaptureDevice.requestAccess(for: .video)
        access = granted ? .granted : .denied
        guard granted else { return }
        let position = position, preview = previewRotation, capture = captureRotation
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.configureSession(position: position, preview: preview, capture: capture)
            self.session.startRunning()
            self.onMain { self.isSessionRunning = self.session.isRunning }
        }
    }

    /// sessionQueue only.
    private func configureSession(position: AVCaptureDevice.Position, preview: CGFloat, capture: CGFloat) {
        session.beginConfiguration()
        session.sessionPreset = .photo

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
              let input = try? AVCaptureDeviceInput(device: device)
        else {
            session.commitConfiguration()
            post(Notice(message: "Camera unavailable.", isError: true))
            return
        }
        self.device = device

        if let old = videoInput { session.removeInput(old) }
        if session.canAddInput(input) {
            session.addInput(input)
            videoInput = input
        }
        if !session.outputs.contains(photoOutput), session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
        }
        if !session.outputs.contains(videoOutput), session.canAddOutput(videoOutput) {
            videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ]
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
            session.addOutput(videoOutput)
        }

        orientConnections(position: position, preview: preview, capture: capture)
        session.commitConfiguration()
        observeDevice(device)

        let fmt = device.activeFormat
        let minShutter = max(fmt.minExposureDuration.seconds, 1.0 / 8000)
        let maxShutter = min(fmt.maxExposureDuration.seconds, 1.0 / 3)
        let isoRange = fmt.minISO...fmt.maxISO
        let dims = fmt.supportedMaxPhotoDimensions.last ?? fmt.formatDescription.dimensions
        let megapixels = max(1, Int((Double(dims.width) * Double(dims.height) / 1_000_000).rounded()))
        onMain {
            self.isoRange = isoRange
            self.shutterRange = minShutter...maxShutter
            self.photoMegapixels = megapixels
            self.zoomFactor = 1
        }
    }

    /// sessionQueue only. Adds or removes the microphone. It is attached only
    /// in video mode, so photo mode never shows the orange microphone dot and
    /// never interrupts music the user is playing.
    private func configureAudio(enabled: Bool) {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if enabled {
            guard audioInput == nil,
                  let mic = AVCaptureDevice.default(for: .audio),
                  let input = try? AVCaptureDeviceInput(device: mic),
                  session.canAddInput(input) else { return }
            session.addInput(input)
            audioInput = input
            if !session.outputs.contains(audioOutput), session.canAddOutput(audioOutput) {
                audioOutput.setSampleBufferDelegate(self, queue: audioQueue)
                session.addOutput(audioOutput)
            }
        } else {
            if let input = audioInput {
                session.removeInput(input)
                audioInput = nil
            }
            if session.outputs.contains(audioOutput) {
                session.removeOutput(audioOutput)
            }
        }
    }

    /// Rotation in AVFoundation terms (90 = portrait, 0/180 = landscape).
    /// The preview/recording connection follows the *interface* orientation
    /// so the viewfinder is upright on screen even with the orientation lock
    /// on; the photo connection follows the *physical* orientation so stills
    /// come out upright in the world, like the system camera.
    /// sessionQueue only.
    private func orientConnections(position: AVCaptureDevice.Position, preview: CGFloat, capture: CGFloat) {
        let pairs: [(AVCaptureConnection?, CGFloat)] = [
            (videoOutput.connection(with: .video), preview),
            (photoOutput.connection(with: .video), capture),
        ]
        for (connection, angle) in pairs {
            guard let connection else { continue }
            if connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = (position == .front)
            }
        }
    }

    /// Called when the window's interface orientation changes. Locked while
    /// recording so one clip keeps one orientation. Main thread.
    func setInterfaceRotation(_ angle: CGFloat) {
        guard !isRecording, angle != previewRotation else { return }
        previewRotation = angle
        reorient()
    }

    /// Called when the physical device orientation changes (gravity). Main thread.
    func setCaptureRotation(_ angle: CGFloat) {
        guard angle != captureRotation else { return }
        captureRotation = angle
        reorient()
    }

    private func reorient() {
        let position = position, preview = previewRotation, capture = captureRotation
        sessionQueue.async { [weak self] in
            self?.orientConnections(position: position, preview: preview, capture: capture)
        }
    }

    /// Surface the device's live auto values so chips show real state in A mode.
    private func observeDevice(_ device: AVCaptureDevice) {
        kvoObservations = []
        kvoObservations.append(device.observe(\.iso, options: [.initial, .new]) { [weak self] d, _ in
            let value = d.iso
            self?.onMain { self?.currentISO = value }
        })
        kvoObservations.append(device.observe(\.exposureDuration, options: [.initial, .new]) { [weak self] d, _ in
            let value = d.exposureDuration.seconds
            self?.onMain { self?.currentShutterSeconds = value }
        })
    }

    /// Main thread.
    func flipCamera() {
        guard !isRecording else { return } // can't swap sensors mid-file
        position = (position == .back) ? .front : .back
        manual = ManualState() // new sensor, back to full auto
        let position = position, preview = previewRotation, capture = captureRotation
        sessionQueue.async { [weak self] in
            self?.configureSession(position: position, preview: preview, capture: capture)
        }
    }

    /// Switches between photo and video. Entering video asks for the
    /// microphone the first time, without holding up the preview.
    @MainActor
    func setVideoMode(_ on: Bool) {
        guard !isRecording, on != isVideoMode else { return }
        isVideoMode = on
        guard on else {
            sessionQueue.async { [weak self] in self?.configureAudio(enabled: false) }
            return
        }
        Task { @MainActor in
            var allowed = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                allowed = await AVCaptureDevice.requestAccess(for: .audio)
            }
            guard self.isVideoMode, allowed else { return }
            self.sessionQueue.async { [weak self] in self?.configureAudio(enabled: true) }
        }
    }

    // MARK: Manual control application (called from the main thread / UI)

    private func withDevice(_ body: @escaping (AVCaptureDevice) -> Void) {
        sessionQueue.async { [weak self] in
            guard let device = self?.device else { return }
            do {
                try device.lockForConfiguration()
                body(device)
                device.unlockForConfiguration()
            } catch {
                print("Digicam: device lock failed: \(error)")
            }
        }
    }

    /// AVFoundation ties ISO and shutter in custom exposure mode, so if either
    /// is manual we run custom exposure; the auto one holds its last live value.
    func applyExposure() {
        let m = manual
        let iso = m.iso ? iso : currentISO
        let shutter = m.shutter ? shutterSeconds : currentShutterSeconds
        let bias = evBias
        let isoRange = isoRange
        let shutterRange = shutterRange
        withDevice { device in
            if m.iso || m.shutter {
                let clampedISO = min(max(iso, isoRange.lowerBound), isoRange.upperBound)
                let clampedShutter = min(max(shutter, shutterRange.lowerBound), shutterRange.upperBound)
                let duration = CMTime(seconds: clampedShutter, preferredTimescale: 1_000_000)
                device.setExposureModeCustom(duration: duration, iso: clampedISO)
            } else if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
                device.setExposureTargetBias(bias)
            }
        }
    }

    func applyWhiteBalance() {
        let isManual = manual.whiteBalance
        let kelvin = wbTemperature
        withDevice { device in
            if isManual {
                let tt = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: kelvin, tint: 0)
                var gains = device.deviceWhiteBalanceGains(for: tt)
                let maxGain = device.maxWhiteBalanceGain
                gains.redGain = min(max(gains.redGain, 1), maxGain)
                gains.greenGain = min(max(gains.greenGain, 1), maxGain)
                gains.blueGain = min(max(gains.blueGain, 1), maxGain)
                device.setWhiteBalanceModeLocked(with: gains)
            } else if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }
        }
    }

    func applyFocus() {
        let isManual = manual.focus
        let lens = lensPosition
        withDevice { device in
            if isManual, device.isLockingFocusWithCustomLensPositionSupported {
                device.setFocusModeLocked(lensPosition: lens)
            } else if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
        }
    }

    /// Tap-to-focus/expose. `displayPoint` is where the user tapped on the
    /// picture (0...1); the reticle is drawn there and the camera focuses on
    /// the matching sensor point. Drops focus back to auto. Main thread.
    func focusAndExpose(atDisplayPoint displayPoint: CGPoint) {
        manual.focus = false
        focusPoint = displayPoint
        let devicePoint = FrameGeometry.devicePoint(fromDisplay: displayPoint,
                                                    rotationAngle: previewRotation,
                                                    mirrored: position == .front)
        withDevice { device in
            if device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = devicePoint
                device.focusMode = .continuousAutoFocus
            }
            if device.isExposurePointOfInterestSupported, device.exposureMode != .custom {
                device.exposurePointOfInterest = devicePoint
                device.exposureMode = .continuousAutoExposure
            }
        }
        // Each tap restarts the timer, so a quick second tap keeps its reticle.
        focusDismissal?.cancel()
        let dismissal = DispatchWorkItem { [weak self] in self?.focusPoint = nil }
        focusDismissal = dismissal
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: dismissal)
    }

    func setZoom(_ factor: CGFloat) {
        let clamped = min(max(factor, 1), 10)
        onMain { self.zoomFactor = clamped }
        withDevice { device in
            device.videoZoomFactor = min(clamped, device.maxAvailableVideoZoomFactor)
        }
    }

    // MARK: Video recording
    // The recorder consumes the already-filtered frames from the preview path,
    // so the file matches the viewfinder exactly.

    /// Main thread. Checks Photos access first: a clip that cannot be saved
    /// is not worth recording.
    @MainActor
    func startRecording() {
        guard !isRecording else { return }
        Task { @MainActor in
            guard await PhotoSaver.requestAccess() else {
                self.post(.photosDenied)
                return
            }
            guard !self.isRecording, self.isVideoMode else { return }
            self.isRecording = true
            self.recordingSeconds = 0
            self.recordingTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                self?.recordingSeconds += 1
            }
            self.videoQueue.async { [weak self] in self?.recorderArmed = true }
            if AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
                self.post(Notice(message: "Recording without sound: microphone access is off.",
                                 action: .openSettings, isError: true))
            }
        }
    }

    func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        recordingTimer?.invalidate()
        recordingTimer = nil
        videoQueue.async { [weak self] in
            guard let self else { return }
            self.recorderArmed = false
            guard let recorder = self.recorder else { return }
            self.recorder = nil
            Task {
                guard let url = await recorder.finish() else {
                    self.post(.saveFailed("the video could not be written."))
                    return
                }
                let outcome = await PhotoSaver.saveVideo(at: url)
                self.post(.forOutcome(outcome, savedMessage: "Video saved to Photos"))
            }
        }
    }

    // MARK: Photo capture

    /// Main thread. The look and date stamp are fixed at the moment the
    /// shutter is pressed.
    @MainActor
    func capturePhoto() {
        guard !isCapturing else { return }
        isCapturing = true
        #if DEBUG
        diagShutterPressed = CFAbsoluteTimeGetCurrent()
        #endif
        let request = CaptureRequest(look: look.scaled(by: lookIntensity),
                                     dateStamp: dateStampEnabled ? LookEngine.dateStampString() : nil,
                                     position: position)
        Task { @MainActor in
            guard await PhotoSaver.requestAccess() else {
                self.isCapturing = false
                self.post(.photosDenied)
                return
            }
            self.sessionQueue.async { [weak self] in self?.startCapture(request) }
        }
    }

    /// sessionQueue only.
    private func startCapture(_ request: CaptureRequest) {
        // Capturing without an active video connection throws an exception
        // and crashes, for example while the camera is still starting.
        guard let connection = photoOutput.connection(with: .video),
              connection.isEnabled, connection.isActive else {
            onMain {
                self.isCapturing = false
                self.post(Notice(message: "Camera not ready. Try again.", isError: true))
            }
            return
        }
        // Uncompressed BGRA lets us filter the sensor data directly; fall
        // back to the default (compressed) format rather than trip the
        // AVFoundation exception on devices that don't offer it.
        let bgra = kCVPixelFormatType_32BGRA
        let settings = photoOutput.availablePhotoPixelFormatTypes.contains(bgra)
            ? AVCapturePhotoSettings(format: [kCVPixelBufferPixelFormatTypeKey as String: bgra])
            : AVCapturePhotoSettings()
        pendingCaptures.insert(request, for: settings.uniqueID)
        photoOutput.capturePhoto(with: settings, delegate: self)
    }
}

// MARK: - Live preview frames (videoQueue) + audio frames (audioQueue)
// Both delegate protocols share the same callback; output type disambiguates.

extension CameraManager: AVCaptureAudioDataOutputSampleBufferDelegate {}

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        // Audio frames (audioQueue) go straight to the recorder.
        if output is AVCaptureAudioDataOutput {
            recorder?.appendAudio(sampleBuffer)
            return
        }

        // Video frames (videoQueue): filter once, render once, feed everyone.
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        let (look, intensity) = previewFrame.lookState
        #if DEBUG
        let renderStart = CFAbsoluteTimeGetCurrent()
        #endif
        let recipe = previewFrame.engine.apply(look.scaled(by: intensity), to: image)
        guard let rendered = render(recipe) else { return }
        let filtered = CIImage(cvPixelBuffer: rendered)
        #if DEBUG
        recordDiagnostics(renderSeconds: CFAbsoluteTimeGetCurrent() - renderStart,
                          size: filtered.extent.size)
        #endif

        // Recorder gets the clean look — monitoring overlays are preview-only.
        if recorderArmed {
            if recorder == nil {
                recorder = try? VideoRecorder(videoSize: filtered.extent.size)
            }
            let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            recorder?.appendVideo(rendered, at: time)
        }

        var preview = filtered
        let m = previewFrame.monitorSnapshot
        if m.zebra { preview = MonitorRender.zebra(over: preview) }
        if m.peaking { preview = MonitorRender.peaking(over: preview) }
        previewFrame.store(preview)

        frameCounter += 1
        if frameCounter == 1 || filtered.extent.size != previewFrame.lastSize {
            previewFrame.lastSize = filtered.extent.size
            let size = filtered.extent.size
            onMain { self.videoDimensions = size }
        }

        // Histogram: a small extra render, throttled to every 6th frame.
        if previewFrame.histogramOn, frameCounter % 6 == 0 {
            let small = filtered.transformed(by: CGAffineTransform(scaleX: 0.2, y: 0.2))
            let bins = MonitorRender.histogram(of: small, context: monitorContext)
            onMain { self.histogramBins = bins }
        }
    }

    #if DEBUG
    /// videoQueue only. Publishes a once-per-second summary for QA.
    private func recordDiagnostics(renderSeconds: Double, size: CGSize) {
        diagFrames += 1
        diagRenderTotal += renderSeconds
        let now = CFAbsoluteTimeGetCurrent()
        guard now - diagWindowStart >= 1 else { return }
        let fps = Double(diagFrames) / (now - diagWindowStart)
        let renderMs = diagRenderTotal / Double(diagFrames) * 1000
        diagWindowStart = now; diagFrames = 0; diagRenderTotal = 0
        let summary = String(format: "fps=%.1f renderMs=%.1f frame=%dx%d",
                             fps, renderMs, Int(size.width), Int(size.height))
        onMain {
            self.diagnostics = summary + " captureMs=\(self.diagLastCaptureMs)"
                + " thermal=\(ProcessInfo.processInfo.thermalState.rawValue)"
        }
    }
    #endif

    /// videoQueue only. Renders a recipe into a pooled BGRA/sRGB buffer.
    private func render(_ image: CIImage) -> CVPixelBuffer? {
        let width = Int(image.extent.width.rounded())
        let height = Int(image.extent.height.rounded())
        guard width > 0, height > 0 else { return nil }
        let size = CGSize(width: width, height: height)
        if renderPool == nil || renderPoolSize != size {
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ]
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil,
                                    [kCVPixelBufferPoolMinimumBufferCountKey as String: 4] as CFDictionary,
                                    attrs as CFDictionary, &pool)
            renderPool = pool
            renderPoolSize = size
        }
        guard let pool = renderPool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { return nil }
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        renderContext.render(image, to: buffer, bounds: image.extent, colorSpace: srgb)
        CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, srgb, .shouldPropagate)
        return buffer
    }
}

// MARK: - Photo capture → full-res render → Photos

extension CameraManager: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        let request = pendingCaptures.remove(photo.resolvedSettings.uniqueID)
            ?? CaptureRequest(look: Look.all[0], dateStamp: nil, position: .back)

        var image: CIImage
        if error == nil, let pixelBuffer = photo.pixelBuffer {
            image = CIImage(cvPixelBuffer: pixelBuffer)
        } else if error == nil, let cg = photo.cgImageRepresentation() {
            image = CIImage(cgImage: cg)
        } else {
            print("Digicam: capture failed: \(String(describing: error))")
            onMain {
                self.isCapturing = false
                self.post(Notice(message: "Capture failed. Try again.", isError: true))
            }
            return
        }

        // Photo buffers arrive sensor-oriented; the capture metadata carries
        // the upright orientation for whatever rotation was active.
        if let raw = photo.metadata[String(kCGImagePropertyOrientation)] as? UInt32,
           let orientation = CGImagePropertyOrientation(rawValue: raw) {
            image = image.oriented(orientation)
        } else {
            image = image.oriented(request.position == .front ? .leftMirrored : .right)
        }

        let rendered = captureEngine.apply(request.look, to: image, dateStamp: request.dateStamp)

        guard let jpeg = captureContext.jpegRepresentation(
            of: rendered,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.92]
        ) else {
            onMain {
                self.isCapturing = false
                self.post(.saveFailed("the photo could not be processed."))
            }
            return
        }

        // The EDIT button only needs a small thumbnail; keep the full JPEG
        // separately so the editor can open the shot without a re-decode of
        // 12MP into the view hierarchy.
        let thumbnail = UIImage(data: jpeg)?.preparingThumbnail(of: CGSize(width: 180, height: 180))
        onMain {
            self.lastCaptureJPEG = jpeg
            self.lastCapture = thumbnail
            self.isCapturing = false
            #if DEBUG
            self.diagLastCaptureMs = Int((CFAbsoluteTimeGetCurrent() - self.diagShutterPressed) * 1000)
            #endif
        }
        Task {
            let outcome = await PhotoSaver.savePhoto(jpeg)
            self.post(.forOutcome(outcome, savedMessage: "Saved to Photos"))
        }
    }

    /// Called for every capture, including ones that failed before a photo
    /// was delivered, so the shutter never stays stuck in the busy state.
    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        guard let error else { return }
        _ = pendingCaptures.remove(resolvedSettings.uniqueID)
        print("Digicam: capture did not finish: \(error)")
        onMain {
            guard self.isCapturing else { return }
            self.isCapturing = false
            self.post(Notice(message: "Capture failed. Try again.", isError: true))
        }
    }
}

/// Capture requests waiting for their photo, keyed by settings ID. Written
/// on the session queue, read on the photo delegate's queue.
final class PendingCaptures: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [Int64: CaptureRequest] = [:]

    func insert(_ request: CaptureRequest, for id: Int64) {
        lock.lock(); requests[id] = request; lock.unlock()
    }

    func remove(_ id: Int64) -> CaptureRequest? {
        lock.lock(); defer { lock.unlock() }
        return requests.removeValue(forKey: id)
    }
}

/// Lock-guarded mailbox between the video queue and the Metal draw loop,
/// carrying both the latest filtered frame and the look state to render with.
final class FrameBox: @unchecked Sendable {
    private let lock = NSLock()
    private var frame: CIImage?
    private var _look: Look = Look.all[1]
    private var _intensity: CGFloat = 1
    let engine = LookEngine() // only ever used on the video queue
    var lastSize = CGSize.zero // videoQueue only

    func store(_ image: CIImage) {
        lock.lock(); frame = image; lock.unlock()
    }
    func take() -> CIImage? {
        lock.lock(); defer { lock.unlock() }; return frame
    }
    var lookState: (Look, CGFloat) {
        lock.lock(); defer { lock.unlock() }; return (_look, _intensity)
    }
    func setLook(_ look: Look, intensity: CGFloat) {
        lock.lock(); _look = look; _intensity = intensity; lock.unlock()
    }

    // Monitoring state, mirrored in from the main thread for the video queue.
    private var _monitor = MonitorState()
    private var _histogramOn = true
    var monitorSnapshot: MonitorState {
        lock.lock(); defer { lock.unlock() }; return _monitor
    }
    var histogramOn: Bool {
        lock.lock(); defer { lock.unlock() }; return _histogramOn
    }
    func setMonitor(_ m: MonitorState) {
        lock.lock(); _monitor = m; lock.unlock()
    }
    func setHistogramEnabled(_ on: Bool) {
        lock.lock(); _histogramOn = on; lock.unlock()
    }
}
