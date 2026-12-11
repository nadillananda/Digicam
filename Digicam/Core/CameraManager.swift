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
    var flash: AVCaptureDevice.FlashMode = .off
}

/// Flash for photos; in video mode ON means the torch.
enum FlashSetting: String, CaseIterable {
    case off = "OFF", on = "ON", auto = "AUTO"

    var captureMode: AVCaptureDevice.FlashMode {
        switch self {
        case .off: return .off
        case .on: return .on
        case .auto: return .auto
        }
    }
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

    // Live auto values read from the device (shown on chips while in A, and
    // the starting point when the user takes manual control)
    @Published var currentISO: Float = 100
    @Published var currentShutterSeconds: Double = 1.0 / 60
    @Published var currentWBTemperature: Float = 5600
    @Published var currentLensPosition: Float = 0.5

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

    /// Set while iOS has paused the camera (a call, Siri, another app using
    /// it). The viewfinder shows why instead of a frozen frame.
    @Published private(set) var interruption: String?

    /// Video frame rate. The camera is locked to it in video mode, and the
    /// FPS chip and shutter angles use it.
    let frameRate = 30

    /// True when the phone is hot and the preview has been simplified.
    @Published private(set) var isThermallyLimited = false

    /// Flash (photo) or torch (video), when the current camera has one.
    @Published var flash = FlashSetting.off {
        didSet { applyTorch() }
    }
    @Published private(set) var isFlashAvailable = false

    /// Cycles OFF → ON → AUTO for photos, OFF → ON for the video torch.
    func cycleFlash() {
        switch flash {
        case .off: flash = .on
        case .on: flash = isVideoMode ? .off : .auto
        case .auto: flash = .off
        }
    }

    /// The torch follows the flash setting in video mode only.
    private func applyTorch() {
        let on = isVideoMode && flash != .off
        withDevice { device in
            guard device.hasTorch, device.isTorchModeSupported(on ? .on : .off) else { return }
            device.torchMode = on ? .on : .off
        }
    }
    private var observers: [NSObjectProtocol] = []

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

    // Look state (drives both preview and capture render)
    @Published var look: Look = Look.all[1] {        // CHROMA by default
        didSet { previewFrame.setLook(look, intensity: lookIntensity); savePreferences() }
    }
    @Published var lookIntensity: CGFloat = 1.0 {
        didSet { previewFrame.setLook(look, intensity: lookIntensity); savePreferences() }
    }
    @Published var dateStampEnabled = true {
        didSet { savePreferences() }
    }

    // Monitoring overlays (preview-only aids; never baked into captures)
    @Published var monitor = MonitorState() {
        didSet { previewFrame.setMonitor(monitor); savePreferences() }
    }
    @Published var histogramEnabled = true {
        didSet { previewFrame.setHistogramEnabled(histogramEnabled); savePreferences() }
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
    /// Full-resolution photo renders: never on the main thread.
    private let processingQueue = DispatchQueue(label: "digicam.photo-processing", qos: .userInitiated)
    private var kvoObservations: [NSKeyValueObservation] = []
    private let captureEngine = LookEngine()
    private let captureContext = CIContext(options: [.cacheIntermediates: false])
    private let monitorContext = CIContext(options: [.cacheIntermediates: false])
    private var frameCounter = 0 // videoQueue only
    private var histogramPeak: Float = 0.0001 // videoQueue only
    private let pendingCaptures = PendingCaptures()
    private var noticeDismissal: DispatchWorkItem?   // main only
    private var focusDismissal: DispatchWorkItem?    // main only
    private var wantsSuspended = false               // main only

    // One render per camera frame: the look recipe is rendered once into a
    // pooled BGRA buffer on the video queue; the viewfinder blits it, the
    // recorder appends it as-is, and the histogram samples it. Rendering the
    // lazy CIImage in each consumer (the old design) ran the whole filter
    // chain two to three times per frame and choked an A12.
    private let renderContext = CIContext(options: [.cacheIntermediates: false]) // videoQueue only
    private var renderPool: CVPixelBufferPool?       // videoQueue only
    private var renderPoolSize = CGSize.zero         // videoQueue only
    private var pendingFrame: PendingFrame?          // videoQueue only: rendering on the GPU

    /// Latest filtered preview frame, consumed by the Metal viewfinder.
    let previewFrame = FrameBox()

    #if DEBUG
    // QA instrumentation: frame rate, render cost, frame size, capture latency.
    // Read by the UI tests through a hidden accessibility element.
    @Published var diagnostics = ""
    private var diagWindowStart = CFAbsoluteTimeGetCurrent() // videoQueue only
    private var diagFrames = 0                                // videoQueue only
    private var diagRenderTotal = 0.0                         // videoQueue only
    private var diagKernelTotal = 0.0                         // videoQueue only: GPU time
    private var diagPasses = 0                                // videoQueue only
    private var diagShutterPressed: CFAbsoluteTime = 0        // main only
    private var diagLastCaptureMs = 0                         // main only
    #endif

    override init() {
        super.init()
        // Restore the last session's choices. Property observers don't run
        // during init, so push the restored state to the frame box directly.
        let prefs = CameraPreferences.load()
        look = Look.all.first { $0.id == prefs.lookID } ?? Look.all[1]
        lookIntensity = CGFloat(min(max(prefs.intensity, 0.2), 1))
        dateStampEnabled = prefs.dateStamp
        histogramEnabled = prefs.histogram
        monitor = MonitorState(zebra: prefs.zebra, peaking: prefs.peaking)
        isVideoMode = prefs.videoMode
        previewFrame.setLook(look, intensity: lookIntensity)
        previewFrame.setHistogramEnabled(histogramEnabled)
        previewFrame.setMonitor(monitor)
        previewFrame.setPreviewLimit(isVideoMode ? nil : Self.photoPreviewMaxDimension)
    }

    private func savePreferences() {
        CameraPreferences(lookID: look.id, intensity: Double(lookIntensity),
                          dateStamp: dateStampEnabled, histogram: histogramEnabled,
                          zebra: monitor.zebra, peaking: monitor.peaking,
                          videoMode: isVideoMode).save()
    }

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
        observeSystemEvents()
        let setup = currentSetup()
        // Restored into video mode: attach the mic only if already allowed;
        // never prompt for it at launch.
        let micAllowed = setup.video && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.configureSession(setup)
            if micAllowed { self.configureAudio(enabled: true) }
            self.session.startRunning()
            self.onMain { self.isSessionRunning = self.session.isRunning }
        }
    }

    /// What the session should look like, snapshotted on the main thread.
    private struct SessionSetup {
        let position: AVCaptureDevice.Position
        let preview: CGFloat
        let capture: CGFloat
        let video: Bool
    }

    private func currentSetup() -> SessionSetup {
        SessionSetup(position: position, preview: previewRotation,
                     capture: captureRotation, video: isVideoMode)
    }

    /// Stops the camera while another screen covers it (the editor, the
    /// last-shot viewer): no battery, heat or processing spent on frames
    /// nobody sees. Main thread.
    func suspend() {
        guard access == .granted, !isRecording else { return }
        wantsSuspended = true
        // A photo still being captured would be lost if the camera stopped
        // now; wait for it to arrive first.
        guard !isCapturing else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                if self?.wantsSuspended == true { self?.suspend() }
            }
            return
        }
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
            self.onMain { self.isSessionRunning = false }
        }
    }

    /// Restarts the camera after `suspend()`. Main thread.
    func resume() {
        wantsSuspended = false
        guard access == .granted else { return }
        sessionQueue.async { [weak self] in
            guard let self, !self.session.isRunning else { return }
            self.session.startRunning()
            let running = self.session.isRunning
            self.onMain { self.isSessionRunning = running }
        }
    }

    /// sessionQueue only. Photo mode uses the full 4:3 sensor; video mode
    /// uses 1080p 16:9 locked to `frameRate`, which is also what gets recorded.
    private func configureSession(_ setup: SessionSetup) {
        session.beginConfiguration()
        let preset: AVCaptureSession.Preset = setup.video ? .hd1920x1080 : .photo
        if session.canSetSessionPreset(preset) { session.sessionPreset = preset }
        let position = setup.position

        // Keep the current camera when only the mode changes; swap it on flip.
        let device: AVCaptureDevice
        if let current = videoInput, current.device.position == position {
            device = current.device
        } else {
            guard let newDevice = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
                  let input = try? AVCaptureDeviceInput(device: newDevice)
            else {
                session.commitConfiguration()
                post(Notice(message: "Camera unavailable.", isError: true))
                return
            }
            if let old = videoInput {
                session.removeInput(old)
                videoInput = nil
            }
            if session.canAddInput(input) {
                session.addInput(input)
                videoInput = input
            }
            device = newDevice
        }
        self.device = device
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

        orientConnections(position: position, preview: setup.preview, capture: setup.capture)
        session.commitConfiguration()
        observeDevice(device)
        applyFormat(device: device, video: setup.video)
    }

    /// sessionQueue only. Frame rate, photo size and the dial ranges that
    /// depend on the active format.
    private func applyFormat(device: AVCaptureDevice, video: Bool) {
        let fmt = device.activeFormat
        let frameDuration = CMTime(value: 1, timescale: CMTimeScale(frameRate))
        if video, (try? device.lockForConfiguration()) != nil {
            let supported = fmt.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= Double(frameRate) && Double(frameRate) <= $0.maxFrameRate
            }
            if supported {
                device.activeVideoMinFrameDuration = frameDuration
                device.activeVideoMaxFrameDuration = frameDuration
            }
            device.unlockForConfiguration()
        }
        let photoDims = fmt.supportedMaxPhotoDimensions.last ?? fmt.formatDescription.dimensions
        if !video { photoOutput.maxPhotoDimensions = photoDims }

        let minShutter = max(fmt.minExposureDuration.seconds, 1.0 / 8000)
        // A shutter slower than one frame would silently drop the frame rate.
        let slowest = video ? 1.0 / Double(frameRate) : 1.0 / 3
        let maxShutter = min(fmt.maxExposureDuration.seconds, slowest)
        let isoRange = fmt.minISO...fmt.maxISO
        let megapixels = max(1, Int((Double(photoDims.width) * Double(photoDims.height) / 1_000_000).rounded()))
        let flashAvailable = video ? device.hasTorch : photoOutput.supportedFlashModes.contains(.on)
        onMain {
            self.isFlashAvailable = flashAvailable
            if !flashAvailable { self.flash = .off }
            if video, self.flash == .auto { self.flash = .on }
            self.applyTorch()
            self.isoRange = isoRange
            self.shutterRange = minShutter...maxShutter
            self.photoMegapixels = megapixels
            self.zoomFactor = 1
            self.previewFrame.setPreviewLimit(video ? nil : (self.isThermallyLimited ? 960 : CameraManager.photoPreviewMaxDimension))
            // The device starts each format fresh; restore the user's settings.
            self.shutterSeconds = min(self.shutterSeconds, maxShutter)
            self.applyExposure()
            self.applyWhiteBalance()
            self.applyFocus()
        }
    }

    /// Long side of the live photo-mode preview. The full sensor frame is
    /// only rendered for the photo itself; the viewfinder never needs it.
    static let photoPreviewMaxDimension: CGFloat = 1440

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
        kvoObservations.append(device.observe(\.deviceWhiteBalanceGains, options: [.initial, .new]) { [weak self] d, _ in
            let kelvin = d.temperatureAndTintValues(for: d.deviceWhiteBalanceGains).temperature
            guard kelvin.isFinite else { return }
            self?.onMain { self?.currentWBTemperature = kelvin }
        })
        kvoObservations.append(device.observe(\.lensPosition, options: [.initial, .new]) { [weak self] d, _ in
            let value = d.lensPosition
            self?.onMain { self?.currentLensPosition = value }
        })
    }

    /// Before the user takes manual control of a parameter, start its dial
    /// from what the camera is doing right now, so the first drag doesn't
    /// jump exposure, color or focus. Main thread.
    func prepareManualControl(_ parameter: Parameter) {
        switch parameter {
        case .iso where !manual.iso:
            iso = min(max(currentISO, isoRange.lowerBound), isoRange.upperBound)
        case .shutter where !manual.shutter:
            shutterSeconds = min(max(currentShutterSeconds, shutterRange.lowerBound), shutterRange.upperBound)
        case .wb where !manual.whiteBalance:
            wbTemperature = min(max(currentWBTemperature, 2500), 8000)
        case .focus where !manual.focus:
            lensPosition = currentLensPosition
        default:
            break
        }
    }

    /// Every look applied to a small snapshot of what the camera sees now,
    /// keyed by look ID, for the drawer. Empty if no frame arrives.
    func lookThumbnails() async -> [String: UIImage] {
        let frames = previewFrame
        let snapshot: CGImage? = await withCheckedContinuation { continuation in
            frames.requestRawSnapshot { continuation.resume(returning: $0) }
            // If no frame arrives (camera paused), give up after a second.
            // Taking the request is atomic, so it resumes exactly once.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                frames.takeRawSnapshotRequest()?(nil)
            }
        }
        guard let snapshot else { return [:] }
        return await Task.detached(priority: .userInitiated) {
            let engine = LookEngine()
            let context = CIContext(options: [.cacheIntermediates: false])
            let base = CIImage(cgImage: snapshot)
            var thumbnails: [String: UIImage] = [:]
            for look in Look.all {
                let out = engine.apply(look, to: base)
                if let cg = context.createCGImage(out, from: out.extent) {
                    thumbnails[look.id] = UIImage(cgImage: cg)
                }
            }
            return thumbnails
        }.value
    }

    /// EV only steers auto exposure; with ISO or shutter manual it has no effect.
    var isEVAvailable: Bool { !manual.iso && !manual.shutter }

    /// Main thread.
    func flipCamera() {
        guard !isRecording else { return } // can't swap sensors mid-file
        position = (position == .back) ? .front : .back
        manual = ManualState() // new sensor, back to full auto
        let setup = currentSetup()
        sessionQueue.async { [weak self] in self?.configureSession(setup) }
    }

    /// Switches between photo and video. Entering video asks for the
    /// microphone the first time, without holding up the preview.
    @MainActor
    func setVideoMode(_ on: Bool) {
        guard !isRecording, on != isVideoMode else { return }
        isVideoMode = on
        savePreferences()
        let setup = currentSetup()
        guard on else {
            sessionQueue.async { [weak self] in
                self?.configureAudio(enabled: false)
                self?.configureSession(setup)
            }
            return
        }
        sessionQueue.async { [weak self] in self?.configureSession(setup) }
        Task { @MainActor in
            var allowed = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                allowed = await AVCaptureDevice.requestAccess(for: .audio)
            }
            guard self.isVideoMode, allowed else { return }
            self.sessionQueue.async { [weak self] in self?.configureAudio(enabled: true) }
        }
    }

    // MARK: System events

    /// Interruptions, runtime errors, backgrounding and heat. Main thread.
    private func observeSystemEvents() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVCaptureSession.wasInterruptedNotification,
                                            object: session, queue: .main) { [weak self] note in
            self?.handleInterruption(note)
        })
        observers.append(center.addObserver(forName: AVCaptureSession.interruptionEndedNotification,
                                            object: session, queue: .main) { [weak self] _ in
            self?.interruption = nil
        })
        observers.append(center.addObserver(forName: AVCaptureSession.runtimeErrorNotification,
                                            object: session, queue: .main) { [weak self] note in
            self?.handleRuntimeError(note)
        })
        // A recording cannot continue in the background; save what we have.
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            if self?.isRecording == true { self?.stopRecording() }
        })
        observers.append(center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            self?.handleThermalState()
        })
        handleThermalState()
    }

    private func handleInterruption(_ note: Notification) {
        if isRecording { stopRecording() }
        let raw = note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int
        switch raw.flatMap(AVCaptureSession.InterruptionReason.init(rawValue:)) {
        case .videoDeviceInUseByAnotherClient:
            interruption = "Camera paused: another app is using it."
        case .audioDeviceInUseByAnotherClient:
            interruption = "Camera paused: the microphone is in use."
        case .videoDeviceNotAvailableDueToSystemPressure:
            interruption = "Camera paused: the phone is too hot."
        default:
            interruption = "Camera paused."
        }
    }

    /// Media services can be reset by iOS; the session must be restarted.
    private func handleRuntimeError(_ note: Notification) {
        let error = note.userInfo?[AVCaptureSessionErrorKey] as? AVError
        if isRecording { stopRecording() }
        print("Digicam: session runtime error: \(String(describing: error))")
        // Paused behind the editor: it restarts on its own when the editor closes.
        guard !wantsSuspended else { return }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if !self.session.isRunning { self.session.startRunning() }
            let running = self.session.isRunning
            self.onMain {
                self.isSessionRunning = running
                if !running {
                    self.post(Notice(message: "The camera stopped. Reopen Digicam.", isError: true))
                }
            }
        }
    }

    /// When the phone gets hot, simplify the preview before iOS has to stop
    /// the camera: no zebra or peaking, and a smaller live frame.
    private func handleThermalState() {
        let hot = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        guard hot != isThermallyLimited else { return }
        isThermallyLimited = hot
        if hot {
            monitor = MonitorState()
            previewFrame.setPreviewLimit(isVideoMode ? nil : 960)
            post(Notice(message: "Phone is warm: preview simplified.", isError: true))
        } else {
            previewFrame.setPreviewLimit(isVideoMode ? nil : Self.photoPreviewMaxDimension)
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
            let free = StorageInfo.freeBytes
            guard free >= StorageInfo.minimumForRecording else {
                self.post(Notice(message: "Storage is full. Free up space to record.", isError: true))
                return
            }
            if free < StorageInfo.lowWarning {
                self.post(Notice(message: "Storage is low: about \(free / 1_000_000) MB left.", isError: true))
            }
            self.isRecording = true
            self.recordingSeconds = 0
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
                                     position: position,
                                     flash: isFlashAvailable ? flash.captureMode : .off)
        Task { @MainActor in
            guard await PhotoSaver.requestAccess() else {
                self.isCapturing = false
                self.post(.photosDenied)
                return
            }
            self.showInstantThumbnail()
            self.sessionQueue.async { [weak self] in self?.startCapture(request) }
        }
    }

    /// The full-resolution render takes a moment; show the frame that was on
    /// screen right away, then swap in the finished photo.
    private func showInstantThumbnail() {
        guard let frame = previewFrame.takeClean() else { return }
        let scale = 180 / max(frame.extent.width, frame.extent.height)
        let small = frame.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        if let cg = captureContext.createCGImage(small, from: small.extent) {
            lastCapture = UIImage(cgImage: cg)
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
        settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions
        if photoOutput.supportedFlashModes.contains(request.flash) {
            settings.flashMode = request.flash
        }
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
        var image = CIImage(cvPixelBuffer: pixelBuffer)
        // Photo mode only needs a screen-sized preview; video mode renders the
        // full 1080p frame because that is what gets recorded.
        if let limit = previewFrame.previewLimit {
            let longSide = max(image.extent.width, image.extent.height)
            if longSide > limit {
                let scale = limit / longSide
                image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                    .cropped(to: CGRect(x: 0, y: 0,
                                        width: (image.extent.width * scale).rounded(.down),
                                        height: (image.extent.height * scale).rounded(.down)))
            }
        }
        if let snapshotRequest = previewFrame.takeRawSnapshotRequest() {
            let scale = 200 / max(image.extent.width, image.extent.height)
            let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            snapshotRequest(monitorContext.createCGImage(small, from: small.extent))
        }
        let (look, intensity) = previewFrame.lookState
        #if DEBUG
        let setupStart = CFAbsoluteTimeGetCurrent()
        #endif
        // A new grain position every frame, so grain moves like film.
        let grainOffset = CGPoint(x: CGFloat.random(in: 0..<512), y: CGFloat.random(in: 0..<512))
        let recipe = previewFrame.engine.apply(look.scaled(by: intensity), to: image,
                                               grainOffset: grainOffset)
        // Pipelined: start this frame on the GPU, then finish and hand out
        // the previous one, which the GPU worked on while this frame's render
        // was being prepared. Each frame then costs only its GPU time instead
        // of setup plus GPU (measured on an A12: 1080p video went from about
        // 33 ms to the 23-27 ms of GPU work). Costs one frame of latency.
        guard let started = startRender(recipe) else { return }
        #if DEBUG
        let setupSeconds = CFAbsoluteTimeGetCurrent() - setupStart
        #endif
        let previous = pendingFrame
        pendingFrame = PendingFrame(task: started.task, buffer: started.buffer,
                                    time: CMSampleBufferGetPresentationTimeStamp(sampleBuffer),
                                    signal: image)
        if let previous {
            #if DEBUG
            deliver(previous, setupSeconds: setupSeconds)
            #else
            deliver(previous)
            #endif
        }
    }

    /// A frame whose look render was started on the GPU but not yet waited on.
    struct PendingFrame {
        let task: CIRenderTask
        let buffer: CVPixelBuffer
        let time: CMTime
        let signal: CIImage   // the camera image before the look, for the exposure tools
    }

    /// videoQueue only. Waits for a frame's render, then feeds the recorder,
    /// the viewfinder, the exposure tools and the histogram.
    #if DEBUG
    private func deliver(_ frame: PendingFrame, setupSeconds: Double) {
        let waitStart = CFAbsoluteTimeGetCurrent()
        guard let info = try? frame.task.waitUntilCompleted() else { return }
        diagKernelTotal += info.kernelExecutionTime
        diagPasses = info.passCount
        let blocked = setupSeconds + (CFAbsoluteTimeGetCurrent() - waitStart)
        deliverRendered(frame)
        recordDiagnostics(renderSeconds: blocked, size: CGSize(width: CVPixelBufferGetWidth(frame.buffer),
                                                               height: CVPixelBufferGetHeight(frame.buffer)))
    }
    #else
    private func deliver(_ frame: PendingFrame) {
        guard (try? frame.task.waitUntilCompleted()) != nil else { return }
        deliverRendered(frame)
    }
    #endif

    private func deliverRendered(_ frame: PendingFrame) {
        let rendered = frame.buffer
        let image = frame.signal
        let filtered = CIImage(cvPixelBuffer: rendered)
        previewFrame.storeClean(filtered)

        // Recorder gets the clean look — monitoring overlays are preview-only.
        if recorderArmed {
            if recorder == nil {
                recorder = try? VideoRecorder(videoSize: filtered.extent.size)
            }
            recorder?.appendVideo(rendered, at: frame.time)
            // Timecode from the recorded frames, not a separate clock.
            if frameCounter % 10 == 0, let seconds = recorder.map({ Int($0.duration) }) {
                onMain { if self.isRecording { self.recordingSeconds = seconds } }
            }
        }

        // Exposure and focus tools measure the camera signal (before the
        // look), and are drawn over the look.
        var preview = filtered
        let m = previewFrame.monitorSnapshot
        if m.zebra { preview = MonitorRender.zebra(over: preview, measuring: image) }
        if m.peaking { preview = MonitorRender.peaking(over: preview, measuring: image) }
        previewFrame.store(preview)

        frameCounter += 1
        if frameCounter == 1 || filtered.extent.size != previewFrame.lastSize {
            previewFrame.lastSize = filtered.extent.size
            let size = filtered.extent.size
            onMain { self.videoDimensions = size }
        }

        // Histogram: a small extra render, throttled to every 6th frame.
        if previewFrame.histogramOn, frameCounter % 6 == 0 {
            let scale = 256 / max(image.extent.width, image.extent.height)
            let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let raw = MonitorRender.histogram(of: small, context: monitorContext)
            // Scale against a slowly decaying peak so the bars don't jump to
            // full height on every update; square root keeps small bins visible.
            histogramPeak = max(raw.max() ?? 0, histogramPeak * 0.92, 0.0001)
            let bins = raw.map { min(1, ($0 / histogramPeak).squareRoot()) }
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
        let gpuMs = diagKernelTotal / Double(diagFrames) * 1000
        diagWindowStart = now; diagFrames = 0; diagRenderTotal = 0; diagKernelTotal = 0
        let summary = String(format: "fps=%.1f renderMs=%.1f gpuMs=%.1f passes=%d frame=%dx%d",
                             fps, renderMs, gpuMs, diagPasses, Int(size.width), Int(size.height))
        onMain {
            self.diagnostics = summary + " captureMs=\(self.diagLastCaptureMs)"
                + " thermal=\(ProcessInfo.processInfo.thermalState.rawValue)"
        }
    }
    #endif

    /// videoQueue only. Starts rendering a recipe into a pooled BGRA/sRGB
    /// buffer on the GPU and returns without waiting for it.
    private func startRender(_ image: CIImage) -> (task: CIRenderTask, buffer: CVPixelBuffer)? {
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
            // The encoder holds frames while it compresses them and the
            // viewfinder holds the latest; 8 buffers keeps both fed without
            // dropping frames while recording.
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil,
                                    [kCVPixelBufferPoolMinimumBufferCountKey as String: 8] as CFDictionary,
                                    attrs as CFDictionary, &pool)
            renderPool = pool
            renderPoolSize = size
        }
        guard let pool = renderPool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { return nil }
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let destination = CIRenderDestination(pixelBuffer: buffer)
        destination.colorSpace = srgb
        CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, srgb, .shouldPropagate)
        guard let task = try? renderContext.startTask(toRender: image, from: image.extent,
                                                      to: destination, at: .zero) else { return nil }
        return (task, buffer)
    }
}

// MARK: - Photo capture → full-res render → Photos

extension CameraManager: AVCapturePhotoCaptureDelegate {
    /// AVFoundation can deliver this on the main thread (seen in a crash
    /// report from the iPhone), so the full-resolution render, about a second
    /// on an A12, moves to its own queue instead of freezing the screen.
    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        processingQueue.async { [weak self] in
            self?.process(photo, error: error)
        }
    }

    /// processingQueue only.
    private func process(_ photo: AVCapturePhoto, error: Error?) {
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

        // Keep the camera's metadata (date taken, ISO, shutter, lens). The
        // orientation is already baked into the pixels, so reset it to "up".
        var metadata = photo.metadata
        metadata[String(kCGImagePropertyOrientation)] = 1
        if var tiff = metadata[String(kCGImagePropertyTIFFDictionary)] as? [String: Any] {
            tiff[String(kCGImagePropertyTIFFOrientation)] = 1
            tiff[String(kCGImagePropertyTIFFSoftware)] = "Digicam"
            metadata[String(kCGImagePropertyTIFFDictionary)] = tiff
        }
        let rendered = captureEngine.apply(request.look, to: image, dateStamp: request.dateStamp)
            .settingProperties(metadata)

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

    private var generation = 0

    func store(_ image: CIImage) {
        lock.lock(); frame = image; generation &+= 1; lock.unlock()
    }
    func take() -> CIImage? {
        lock.lock(); defer { lock.unlock() }; return frame
    }
    /// The latest frame if it is newer than `seen`, with its generation, so
    /// the viewfinder only redraws when the camera delivered something new.
    func take(newerThan seen: Int) -> (CIImage, Int)? {
        lock.lock(); defer { lock.unlock() }
        guard let frame, generation != seen else { return nil }
        return (frame, generation)
    }
    var lookState: (Look, CGFloat) {
        lock.lock(); defer { lock.unlock() }; return (_look, _intensity)
    }
    func setLook(_ look: Look, intensity: CGFloat) {
        lock.lock(); _look = look; _intensity = intensity; lock.unlock()
    }

    // One-shot request for a small copy of the next camera frame before the
    // look (for the looks drawer thumbnails). The frame is copied, so no
    // camera buffer is held.
    private var rawSnapshotRequest: ((CGImage?) -> Void)?
    func requestRawSnapshot(_ completion: @escaping (CGImage?) -> Void) {
        lock.lock(); rawSnapshotRequest = completion; lock.unlock()
    }
    func takeRawSnapshotRequest() -> ((CGImage?) -> Void)? {
        lock.lock(); defer { lock.unlock() }
        let request = rawSnapshotRequest
        rawSnapshotRequest = nil
        return request
    }

    // The latest frame with the look but without monitoring overlays, for the
    // instant capture thumbnail.
    private var cleanFrame: CIImage?
    func storeClean(_ image: CIImage) {
        lock.lock(); cleanFrame = image; lock.unlock()
    }
    func takeClean() -> CIImage? {
        lock.lock(); defer { lock.unlock() }; return cleanFrame
    }

    // Long-side limit for the live frame; nil renders the camera frame as-is.
    private var _previewLimit: CGFloat? = CameraManager.photoPreviewMaxDimension
    var previewLimit: CGFloat? {
        lock.lock(); defer { lock.unlock() }; return _previewLimit
    }
    func setPreviewLimit(_ limit: CGFloat?) {
        lock.lock(); _previewLimit = limit; lock.unlock()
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
