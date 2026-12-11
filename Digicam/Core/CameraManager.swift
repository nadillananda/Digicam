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

/// Session work runs on `sessionQueue`; all @Published state is written on the
/// main thread (UI bindings also mutate it there). Preview frames flow through
/// `previewFrame`, a lock-guarded mailbox, to the Metal viewfinder.
final class CameraManager: NSObject, ObservableObject {

    // MARK: Published state (drives the parameter chips)
    @Published var isAuthorized = false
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

    @Published var position: AVCaptureDevice.Position = .back
    @Published var isCapturing = false
    @Published var lastCapture: UIImage?             // small thumbnail for the EDIT button
    private(set) var lastCaptureJPEG: Data?          // full render, handed to the editor
    @Published var videoDimensions = CGSize.zero     // actual recorded frame size
    @Published var photoMegapixels = 12
    @Published var focusPoint: CGPoint?              // normalized, for the reticle
    @Published var zoomFactor: CGFloat = 1.0

    // Video recording
    @Published var isVideoMode = false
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
    private var device: AVCaptureDevice?
    private var videoInput: AVCaptureDeviceInput?
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private var audioInput: AVCaptureDeviceInput?
    private let audioQueue = DispatchQueue(label: "digicam.audio")
    private var kvoObservations: [NSKeyValueObservation] = []
    private let captureEngine = LookEngine()
    private let captureContext = CIContext(options: [.cacheIntermediates: false])
    private let monitorContext = CIContext(options: [.cacheIntermediates: false])
    private var frameCounter = 0 // videoQueue only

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

    // MARK: Lifecycle

    func start() async {
        let granted = await AVCaptureDevice.requestAccess(for: .video)
        onMain { self.isAuthorized = granted }
        guard granted else { return }
        _ = await AVCaptureDevice.requestAccess(for: .audio) // for video sound
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.configureSession()
            self.session.startRunning()
            self.onMain { self.isSessionRunning = true }
        }
    }

    /// sessionQueue only.
    private func configureSession() {
        let position = DispatchQueue.main.sync { self.position }
        session.beginConfiguration()
        session.sessionPreset = .photo

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
              let input = try? AVCaptureDeviceInput(device: device)
        else {
            session.commitConfiguration()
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
        // Microphone (for video). If permission was denied, video records silent.
        if audioInput == nil,
           AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
           let mic = AVCaptureDevice.default(for: .audio),
           let micInput = try? AVCaptureDeviceInput(device: mic),
           session.canAddInput(micInput) {
            session.addInput(micInput)
            audioInput = micInput
        }
        if audioInput != nil, !session.outputs.contains(audioOutput),
           session.canAddOutput(audioOutput) {
            audioOutput.setSampleBufferDelegate(self, queue: audioQueue)
            session.addOutput(audioOutput)
        }

        orientConnections(position: position)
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

    /// Rotation in AVFoundation terms (90 = portrait, 0/180 = landscape).
    /// The preview/recording connection follows the *interface* orientation
    /// so the viewfinder is upright on screen even with the orientation lock
    /// on; the photo connection follows the *physical* orientation so stills
    /// come out upright in the world, like the system camera. Written on
    /// main, read on sessionQueue; worst case is one stale frame.
    private var previewRotation: CGFloat = 90
    private var captureRotation: CGFloat = 90

    private func orientConnections(position: AVCaptureDevice.Position) {
        let pairs: [(AVCaptureConnection?, CGFloat)] = [
            (videoOutput.connection(with: .video), previewRotation),
            (photoOutput.connection(with: .video), captureRotation),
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
    /// recording so one clip keeps one orientation.
    func setInterfaceRotation(_ angle: CGFloat) {
        guard !isRecording, angle != previewRotation else { return }
        previewRotation = angle
        let position = position
        sessionQueue.async { [weak self] in self?.orientConnections(position: position) }
    }

    /// Called when the physical device orientation changes (gravity).
    func setCaptureRotation(_ angle: CGFloat) {
        guard angle != captureRotation else { return }
        captureRotation = angle
        let position = position
        sessionQueue.async { [weak self] in self?.orientConnections(position: position) }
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

    func flipCamera() {
        guard !isRecording else { return } // can't swap sensors mid-file
        position = (position == .back) ? .front : .back
        manual = ManualState() // new sensor, back to full auto
        sessionQueue.async { [weak self] in self?.configureSession() }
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

    /// Tap-to-focus/expose with reticle feedback; drops focus back to auto.
    func focusAndExpose(at devicePoint: CGPoint) {
        manual.focus = false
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.focusPoint = nil
        }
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

    func startRecording() {
        guard !isRecording else { return }
        isRecording = true
        recordingSeconds = 0
        recordingTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.recordingSeconds += 1
        }
        videoQueue.async { [weak self] in self?.recorderArmed = true }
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
                guard let url = await recorder.finish() else { return }
                PHPhotoLibrary.shared().performChanges({
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                }, completionHandler: { success, error in
                    if !success { print("Digicam: video save failed: \(String(describing: error))") }
                    try? FileManager.default.removeItem(at: url)
                })
            }
        }
    }

    // MARK: Photo capture

    func capturePhoto() {
        guard !isCapturing else { return }
        isCapturing = true
        #if DEBUG
        diagShutterPressed = CFAbsoluteTimeGetCurrent()
        #endif
        sessionQueue.async { [weak self] in
            guard let self else { return }
            // Uncompressed BGRA lets us filter the sensor data directly; fall
            // back to the default (compressed) format rather than trip the
            // AVFoundation exception on devices that don't offer it.
            let bgra = kCVPixelFormatType_32BGRA
            let settings = self.photoOutput.availablePhotoPixelFormatTypes.contains(bgra)
                ? AVCapturePhotoSettings(format: [kCVPixelBufferPixelFormatTypeKey as String: bgra])
                : AVCapturePhotoSettings()
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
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
        var image: CIImage
        if error == nil, let pixelBuffer = photo.pixelBuffer {
            image = CIImage(cvPixelBuffer: pixelBuffer)
        } else if error == nil, let cg = photo.cgImageRepresentation() {
            image = CIImage(cgImage: cg)
        } else {
            print("Digicam: capture failed: \(String(describing: error))")
            onMain { self.isCapturing = false }
            return
        }

        // Snapshot render inputs, then do the heavy render off the main thread.
        var position: AVCaptureDevice.Position = .back
        var look = self.look
        var intensity: CGFloat = 1
        var stampEnabled = true
        DispatchQueue.main.sync {
            position = self.position
            look = self.look
            intensity = self.lookIntensity
            stampEnabled = self.dateStampEnabled
        }

        // Photo buffers arrive sensor-oriented; the capture metadata carries
        // the upright orientation for whatever rotation was active.
        if let raw = photo.metadata[String(kCGImagePropertyOrientation)] as? UInt32,
           let orientation = CGImagePropertyOrientation(rawValue: raw) {
            image = image.oriented(orientation)
        } else {
            image = image.oriented(position == .front ? .leftMirrored : .right)
        }

        let stamp = stampEnabled ? LookEngine.dateStampString() : nil
        let rendered = captureEngine.apply(look.scaled(by: intensity), to: image, dateStamp: stamp)

        guard let jpeg = captureContext.jpegRepresentation(
            of: rendered,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.92]
        ) else {
            onMain { self.isCapturing = false }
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
        PHPhotoLibrary.shared().performChanges({
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, data: jpeg, options: nil)
        }, completionHandler: { success, error in
            if !success { print("Digicam: save failed: \(String(describing: error))") }
        })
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
