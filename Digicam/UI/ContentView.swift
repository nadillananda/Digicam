import SwiftUI
import AVFoundation

/// Single-surface camera screen. The viewfinder is full-bleed; chrome overlays
/// it and rearranges between portrait (status top, rail right, controls
/// bottom) and landscape (rail left, record cluster right) — the HUD rotates,
/// not the world.
struct ContentView: View {
    @StateObject private var camera = CameraManager()
    @StateObject private var motion = MotionLevel()
    @State private var activeParameter: Parameter?
    @State private var drawerOpen = false
    @State private var gridOn = false
    @State private var levelOn = false
    @State private var showEditor = false
    @State private var shutterFlash = false
    @State private var pinchStartZoom: CGFloat = 1
    @State private var freeGigabytes: Int = 0

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height
            ZStack {
                Color.black.ignoresSafeArea()
                viewfinder(size: geo.size)
                if isLandscape {
                    landscapeChrome(size: geo.size)
                } else {
                    portraitChrome(size: geo.size)
                }
                if drawerOpen {
                    drawerOverlay
                }
                if shutterFlash {
                    Color.black.ignoresSafeArea().allowsHitTesting(false).transition(.opacity)
                }
                #if DEBUG
                // Invisible QA readout for the UI tests (see CameraManager.diagnostics).
                Text(camera.diagnostics)
                    .font(.system(size: 1))
                    .opacity(0.01)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("diagnostics")
                    .accessibilityLabel(camera.diagnostics)
                #endif
            }
            .onChange(of: isLandscape) { _, _ in syncInterfaceRotation() }
        }
        .statusBarHidden()
        .task {
            UIDevice.current.isBatteryMonitoringEnabled = true
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            freeGigabytes = Self.freeDiskGigabytes()
            syncInterfaceRotation()
            #if DEBUG
            if QAAutopilot.isRequested {
                let autopilot = QAAutopilot(camera: camera)
                Task { await autopilot.run() }
            }
            #endif
            await camera.start()
        }
        .onAppear { if levelOn { motion.start() } }
        .onChange(of: levelOn) { _, on in on ? motion.start() : motion.stop() }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            // Photos follow gravity, like the system camera, even when the
            // orientation lock keeps the UI in portrait. Face-up/face-down are
            // ignored so a landscape shot doesn't snap back mid-frame.
            let orientation = UIDevice.current.orientation
            guard orientation.isValidInterfaceOrientation else { return }
            camera.setCaptureRotation(Self.rotationAngle(for: orientation))
            // The window may or may not have rotated with it (orientation
            // lock); the preview must follow the window, not the device.
            syncInterfaceRotation()
        }
        .fullScreenCover(isPresented: $showEditor) {
            EditView(initialJPEG: camera.lastCaptureJPEG)
        }
    }

    /// Preview/recording rotation follows the window's interface orientation.
    private func syncInterfaceRotation() {
        camera.setInterfaceRotation(Self.interfaceRotationAngle())
    }

    // MARK: Viewfinder + overlays

    private func viewfinder(size: CGSize) -> some View {
        ZStack {
            if camera.isAuthorized {
                ViewfinderView(frames: camera.previewFrame)
                    .ignoresSafeArea()
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "camera.fill").font(.largeTitle)
                    Text("Camera access needed").font(Theme.value())
                    Text("Enable it in Settings → Digicam")
                        .font(Theme.label()).foregroundStyle(Theme.textDim)
                }
                .foregroundStyle(.white)
            }

            if gridOn { GridOverlay().ignoresSafeArea() }
            if levelOn { LevelOverlay(motion: motion) }

            if let point = camera.focusPoint {
                FocusReticle()
                    .position(x: point.x * size.width, y: point.y * size.height)
            }
        }
        .contentShape(Rectangle())
        .accessibilityIdentifier("viewfinder")
        .onTapGesture { location in
            if drawerOpen {
                withAnimation(.snappy(duration: 0.22)) { drawerOpen = false }
                return
            }
            withAnimation(.snappy) { activeParameter = nil }
            let normalized = CGPoint(x: location.x / size.width,
                                     y: location.y / size.height)
            camera.focusAndExpose(at: devicePoint(from: normalized, landscape: size.width > size.height))
            camera.focusPoint = normalized
        }
        .gesture(
            MagnificationGesture()
                .onChanged { camera.setZoom(pinchStartZoom * $0) }
                .onEnded { _ in pinchStartZoom = camera.zoomFactor }
        )
    }

    /// View-space tap → sensor-space point of interest. The sensor is
    /// landscape with (0,0) top-left; aspect-fill crop is ignored, which is
    /// close enough for a focus point.
    private func devicePoint(from p: CGPoint, landscape: Bool) -> CGPoint {
        landscape ? p : CGPoint(x: p.y, y: 1 - p.x)
    }

    // MARK: Portrait chrome

    private func portraitChrome(size: CGSize) -> some View {
        VStack(spacing: 0) {
            statusBar
            // Only real controls live in this layer; decorative overlays opt
            // out of hit-testing so taps and pinches fall through to the
            // viewfinder underneath.
            ZStack(alignment: .topTrailing) {
                VStack(alignment: .trailing, spacing: 0) {
                    ToolRail(camera: camera, drawerOpen: $drawerOpen, gridOn: $gridOn, levelOn: $levelOn)
                        .padding(.trailing, 12)
                        .padding(.top, 56)
                    Spacer()
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                VStack {
                    ActiveLookPill(camera: camera, drawerOpen: $drawerOpen)
                        .padding(.top, 12)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                VStack {
                    Spacer()
                    HStack(alignment: .bottom) {
                        if camera.histogramEnabled {
                            HistogramView(bins: camera.histogramBins)
                        }
                        Spacer()
                        if camera.dateStampEnabled {
                            Text(LookEngine.dateStampString())
                                .font(Theme.value(14))
                                .foregroundStyle(Theme.amber)
                                .shadow(color: Theme.amber.opacity(0.8), radius: 3)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
                }
                .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            bottomPanel
        }
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
            Text("DIGICAM")
                .font(Theme.label(12)).foregroundStyle(Theme.amber).kerning(2)
            if camera.isRecording {
                HStack(spacing: 4) {
                    Circle().fill(.red).frame(width: 8, height: 8)
                    Text(Format.timecode(camera.recordingSeconds))
                        .font(Theme.value(12)).foregroundStyle(.red)
                }
            }
            Spacer()
            Text(camera.isVideoMode ? videoFormatText : "4:3 • \(camera.photoMegapixels)MP")
                .font(Theme.label(9)).foregroundStyle(Theme.textDim)
            if freeGigabytes > 0 {
                Text("\(freeGigabytes)GB")
                    .font(Theme.label(9)).foregroundStyle(Theme.textDim)
            }
            Text(batteryText)
                .font(Theme.label(9)).foregroundStyle(Theme.textDim)
            Button { camera.dateStampEnabled.toggle() } label: {
                Text(String(LookEngine.dateStampString().prefix(3)))
                    .font(Theme.label(10))
                    .foregroundStyle(camera.dateStampEnabled ? Theme.amber : Theme.textDim)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Theme.surface)
    }

    /// Recording happens at the preview frame size, not a fixed "4K".
    private var videoFormatText: String {
        let lines = Int(min(camera.videoDimensions.width, camera.videoDimensions.height))
        return lines > 0 ? "\(lines)P • 30FPS" : "30FPS"
    }

    private var batteryText: String {
        let level = UIDevice.current.batteryLevel
        return level < 0 ? "--%" : "\(Int(level * 100))%"
    }

    private var bottomPanel: some View {
        VStack(spacing: 10) {
            if let parameter = activeParameter {
                ParameterDial(camera: camera, parameter: parameter)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            HStack(spacing: 18) {
                ForEach([false, true], id: \.self) { video in
                    Button(video ? "VIDEO" : "PHOTO") {
                        guard !camera.isRecording else { return }
                        camera.isVideoMode = video
                    }
                    .font(Theme.label(10))
                    .foregroundStyle(camera.isVideoMode == video ? Theme.amber : Theme.textDim)
                }
            }
            HStack {
                editEntry
                Spacer()
                ShutterButton(camera: camera, shutterFlash: $shutterFlash)
                Spacer()
                flipButton
            }
            .padding(.horizontal, 28)
            ParameterStrip(camera: camera, active: $activeParameter)
                .padding(.bottom, 6)
        }
        .padding(.top, 10)
        .background(Theme.surface)
    }

    // MARK: Landscape chrome

    private func landscapeChrome(size: CGSize) -> some View {
        ZStack {
            VStack {
                statusBar
                Spacer()
            }
            HStack {
                ToolRail(camera: camera, drawerOpen: $drawerOpen, gridOn: $gridOn, levelOn: $levelOn)
                    .padding(.leading, 14)
                Spacer()
                VStack(spacing: 18) {
                    flipButton
                    ShutterButton(camera: camera, shutterFlash: $shutterFlash)
                    editEntry
                }
                .padding(.trailing, 20)
            }
            VStack {
                ActiveLookPill(camera: camera, drawerOpen: $drawerOpen)
                    .padding(.top, 52)
                Spacer()
                HStack(alignment: .bottom) {
                    if camera.histogramEnabled {
                        HistogramView(bins: camera.histogramBins).allowsHitTesting(false)
                    }
                    Spacer()
                    ParameterStrip(camera: camera, active: $activeParameter)
                        .frame(maxWidth: size.width * 0.62)
                    Spacer()
                    if camera.dateStampEnabled {
                        Text(LookEngine.dateStampString())
                            .font(Theme.value(13))
                            .foregroundStyle(Theme.amber)
                            .shadow(color: Theme.amber.opacity(0.8), radius: 3)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
                if let parameter = activeParameter {
                    ParameterDial(camera: camera, parameter: parameter)
                        .frame(maxWidth: size.width * 0.6)
                        .padding(.bottom, 8)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
    }

    // MARK: Shared pieces

    private var drawerOverlay: some View {
        VStack {
            Spacer()
            LooksDrawer(camera: camera, isOpen: $drawerOpen)
        }
        .ignoresSafeArea(edges: .bottom)
        .transition(.move(edge: .bottom))
    }

    private var editEntry: some View {
        Button { showEditor = true } label: {
            VStack(spacing: 3) {
                Group {
                    if let image = camera.lastCapture {
                        Image(uiImage: image).resizable().scaledToFill()
                            .accessibilityIdentifier("lastCaptureThumb")
                    } else {
                        Image(systemName: "photo.on.rectangle")
                            .foregroundStyle(Theme.textDim)
                    }
                }
                .frame(width: 44, height: 44)
                .background(Theme.chip)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                Text("EDIT")
                    .font(Theme.label(7)).foregroundStyle(Theme.textDim)
            }
        }
        .buttonStyle(.plain)
    }

    private var flipButton: some View {
        Button { camera.flipCamera() } label: {
            Image(systemName: "arrow.triangle.2.circlepath.camera")
                .font(.system(size: 20))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Theme.chip))
        }
    }

    // MARK: Helpers

    static func rotationAngle(for orientation: UIDeviceOrientation) -> CGFloat {
        switch orientation {
        case .landscapeLeft: return 0
        case .landscapeRight: return 180
        case .portraitUpsideDown: return 270
        default: return 90
        }
    }

    /// The window's current interface orientation as an AVFoundation angle.
    /// Interface landscapeRight is the device held landscapeLeft, hence the
    /// swap relative to `rotationAngle(for:)`.
    static func interfaceRotationAngle() -> CGFloat {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive } ??
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        switch scene?.effectiveGeometry.interfaceOrientation {
        case .landscapeRight: return 0
        case .landscapeLeft: return 180
        case .portraitUpsideDown: return 270
        default: return 90
        }
    }

    static func freeDiskGigabytes() -> Int {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        let bytes = values?.volumeAvailableCapacityForImportantUsage ?? 0
        return Int(bytes / 1_000_000_000)
    }
}

/// Capture button: white for photo, red for video, red stop square while
/// recording. Haptic + full-screen blink on photo capture.
struct ShutterButton: View {
    @ObservedObject var camera: CameraManager
    @Binding var shutterFlash: Bool

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
            if camera.isVideoMode {
                camera.isRecording ? camera.stopRecording() : camera.startRecording()
            } else {
                camera.capturePhoto()
                withAnimation(.easeIn(duration: 0.06)) { shutterFlash = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    withAnimation(.easeOut(duration: 0.12)) { shutterFlash = false }
                }
            }
        } label: {
            ZStack {
                Circle().stroke(camera.isVideoMode ? .red : .white, lineWidth: 3)
                    .frame(width: 68, height: 68)
                if camera.isRecording {
                    RoundedRectangle(cornerRadius: 6).fill(.red)
                        .frame(width: 30, height: 30)
                } else {
                    Circle().fill(camera.isVideoMode ? .red
                                  : camera.isCapturing ? Theme.amber : .white)
                        .frame(width: 56, height: 56)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(!camera.isSessionRunning)
    }
}

struct GridOverlay: View {
    var body: some View {
        GeometryReader { geo in
            Path { path in
                for i in 1...2 {
                    let x = geo.size.width * CGFloat(i) / 3
                    let y = geo.size.height * CGFloat(i) / 3
                    path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: geo.size.height))
                    path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: geo.size.width, y: y))
                }
            }
            .stroke(.white.opacity(0.35), lineWidth: 0.5)
        }
        .allowsHitTesting(false)
    }
}

struct FocusReticle: View {
    @State private var appeared = false
    var body: some View {
        Rectangle()
            .stroke(Theme.amber, lineWidth: 1.5)
            .frame(width: 72, height: 72)
            .scaleEffect(appeared ? 1 : 1.4)
            .opacity(appeared ? 1 : 0)
            .animation(.snappy(duration: 0.2), value: appeared)
            .onAppear { appeared = true }
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Focus point")
            .accessibilityIdentifier("focusReticle")
    }
}
