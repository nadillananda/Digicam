import SwiftUI
import AVFoundation

/// Single-surface camera screen. The viewfinder shows the whole frame that
/// will be captured (fitted, never cropped); the grid, focus square and date
/// stamp are drawn inside that frame. Chrome rearranges between portrait
/// (status top, rail right, controls bottom) and landscape (rail left,
/// record cluster right) — the HUD rotates, not the world.
struct ContentView: View {
    @StateObject private var camera = CameraManager()
    @StateObject private var motion = MotionLevel()
    @State private var activeParameter: Parameter?
    @State private var drawerOpen = false
    @AppStorage("gridOn") private var gridOn = false
    @AppStorage("levelOn") private var levelOn = false
    @State private var showEditor = false
    @State private var shutterFlash = false
    @State private var pinchStartZoom: CGFloat = 1
    @State private var freeGigabytes: Int = 0

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height
            ZStack {
                Color.black.ignoresSafeArea()
                if camera.access == .denied {
                    CameraAccessView(openEditor: { showEditor = true })
                } else if isLandscape {
                    landscapeLayout(size: geo.size)
                } else {
                    portraitLayout
                }
                if drawerOpen {
                    drawerOverlay(landscape: isLandscape)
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
            .overlay(alignment: .top) {
                if let notice = camera.notice {
                    NoticeView(notice: notice)
                        .padding(.top, 52)
                        .padding(.horizontal, 16)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .id(notice.id)
                }
            }
            .animation(.snappy(duration: 0.2), value: camera.notice)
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
        .onChange(of: camera.isRecording) { _, recording in
            // One clip, one orientation: rotating mid-take would turn the
            // controls while the picture stays put.
            if recording { OrientationLock.lockToCurrent() } else { OrientationLock.unlock() }
        }
        .onChange(of: camera.zoomFactor) { _, zoom in
            // Flipping cameras resets zoom; keep the next pinch in step.
            if zoom == 1 { pinchStartZoom = 1 }
        }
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

    // MARK: Viewfinder

    /// Width / height of the frame being captured, as displayed. Before the
    /// first frame arrives, assume the photo format (4:3) in this orientation.
    private func frameAspect(landscape: Bool) -> CGFloat {
        let dims = camera.videoDimensions
        if dims.width > 0, dims.height > 0 {
            let aspect = dims.width / dims.height
            // Frames can lag a rotation by a moment; follow the screen.
            return (aspect > 1) == landscape ? aspect : 1 / aspect
        }
        return landscape ? 4.0 / 3.0 : 3.0 / 4.0
    }

    /// The picture and everything drawn on it, fitted inside `size`. Taps on
    /// the picture focus there; pinches zoom.
    private func viewfinder(size: CGSize, landscape: Bool) -> some View {
        let rect = FrameGeometry.fit(aspect: frameAspect(landscape: landscape), in: size)
        return ZStack(alignment: .topLeading) {
            Color.black
            if camera.access == .granted {
                ViewfinderView(frames: camera.previewFrame)
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
            }
            frameOverlays(in: rect)
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .allowsHitTesting(false)
            if let reason = camera.interruption {
                Text(reason)
                    .font(Theme.label(12))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Capsule().fill(.black.opacity(0.7)))
                    .position(x: rect.midX, y: rect.midY)
                    .accessibilityIdentifier("interruption")
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .accessibilityIdentifier("viewfinder")
        .onTapGesture { location in handleTap(at: location, frame: rect) }
        .gesture(
            MagnificationGesture()
                .onChanged { camera.setZoom(pinchStartZoom * $0) }
                .onEnded { _ in pinchStartZoom = camera.zoomFactor }
        )
    }

    /// Overlays positioned in the picture's own coordinates.
    private func frameOverlays(in rect: CGRect) -> some View {
        ZStack {
            if gridOn { GridOverlay() }
            if levelOn { LevelOverlay(motion: motion) }
            if let point = camera.focusPoint {
                FocusReticle()
                    .position(x: point.x * rect.width, y: point.y * rect.height)
            }
            // Same size and margin as the stamp baked into photos. Videos
            // carry no stamp, so neither does the video preview.
            if camera.dateStampEnabled && !camera.isVideoMode {
                let fontSize = max(rect.width, rect.height) * 0.028
                Text(LookEngine.dateStampString())
                    .font(.custom("Menlo-Bold", size: fontSize))
                    .foregroundStyle(Theme.amber)
                    .shadow(color: Theme.amber.opacity(0.8), radius: fontSize * 0.2)
                    .padding(fontSize * 1.2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
        }
    }

    private func handleTap(at location: CGPoint, frame rect: CGRect) {
        if drawerOpen {
            withAnimation(.snappy(duration: 0.22)) { drawerOpen = false }
            return
        }
        withAnimation(.snappy) { activeParameter = nil }
        guard rect.contains(location), camera.access == .granted else { return }
        let point = CGPoint(x: (location.x - rect.minX) / rect.width,
                            y: (location.y - rect.minY) / rect.height)
        camera.focusAndExpose(atDisplayPoint: point)
    }

    // MARK: Portrait

    private var portraitLayout: some View {
        VStack(spacing: 0) {
            statusBar
            GeometryReader { geo in
                ZStack(alignment: .topTrailing) {
                    viewfinder(size: geo.size, landscape: false)
                    portraitControls
                }
            }
            bottomPanel
        }
    }

    /// Controls over the picture. Only real controls take touches; empty
    /// space falls through to the viewfinder.
    private var portraitControls: some View {
        ZStack(alignment: .topTrailing) {
            ToolRail(camera: camera, drawerOpen: $drawerOpen, gridOn: $gridOn, levelOn: $levelOn)
                .padding(.trailing, 12)
                .padding(.top, 52)
            ActiveLookPill(camera: camera, drawerOpen: $drawerOpen)
                .padding(.top, 12)
                .frame(maxWidth: .infinity, alignment: .top)
            if camera.histogramEnabled {
                HistogramView(bins: camera.histogramBins)
                    .padding(14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .allowsHitTesting(false)
            }
            zoomReadout
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }

    /// Current zoom, shown only when zoomed in; tap to go back to 1×.
    @ViewBuilder private var zoomReadout: some View {
        if camera.zoomFactor > 1.01 {
            Button {
                camera.setZoom(1)
                pinchStartZoom = 1
            } label: {
                Text(String(format: "%.1f×", camera.zoomFactor))
                    .font(Theme.value(12))
                    .foregroundStyle(Theme.amber)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Capsule().fill(.black.opacity(0.6)))
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Zoom")
            .accessibilityValue(String(format: "%.1f times", camera.zoomFactor))
            .accessibilityHint("Resets to 1×")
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
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Recording, \(camera.recordingSeconds) seconds")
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
            .accessibilityLabel("Date stamp")
            .accessibilityValue(camera.dateStampEnabled ? "On" : "Off")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Theme.surface)
    }

    /// The real recorded size, from the frames themselves.
    private var videoFormatText: String {
        let lines = Int(min(camera.videoDimensions.width, camera.videoDimensions.height))
        return lines > 0 ? "\(lines)P • \(camera.frameRate)FPS" : "\(camera.frameRate)FPS"
    }

    private var batteryText: String {
        let level = UIDevice.current.batteryLevel
        return level < 0 ? "--%" : "\(Int(level * 100))%"
    }

    private var modeSwitch: some View {
        HStack(spacing: 18) {
            ForEach([false, true], id: \.self) { video in
                Button(video ? "VIDEO" : "PHOTO") { camera.setVideoMode(video) }
                    .font(Theme.label(10))
                    .foregroundStyle(camera.isVideoMode == video ? Theme.amber : Theme.textDim)
                    .accessibilityAddTraits(camera.isVideoMode == video ? .isSelected : [])
            }
        }
    }

    private var bottomPanel: some View {
        VStack(spacing: 10) {
            if let parameter = activeParameter {
                ParameterDial(camera: camera, parameter: parameter)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            modeSwitch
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

    // MARK: Landscape

    private func landscapeLayout(size: CGSize) -> some View {
        ZStack {
            viewfinder(size: size, landscape: true)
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
                    modeSwitch
                }
                .padding(.trailing, 20)
            }
            VStack {
                ActiveLookPill(camera: camera, drawerOpen: $drawerOpen)
                    .padding(.top, 52)
                Spacer()
                zoomReadout
                HStack(alignment: .bottom) {
                    if camera.histogramEnabled {
                        HistogramView(bins: camera.histogramBins).allowsHitTesting(false)
                    }
                    Spacer()
                    ParameterStrip(camera: camera, active: $activeParameter)
                        .frame(maxWidth: size.width * 0.62)
                    Spacer()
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

    /// Portrait: a bottom sheet. Landscape: a side panel, so most of the
    /// picture stays visible while choosing a look.
    @ViewBuilder
    private func drawerOverlay(landscape: Bool) -> some View {
        if landscape {
            HStack {
                Spacer()
                LooksDrawer(camera: camera, isOpen: $drawerOpen, edge: .trailing)
                    .frame(width: 330)
            }
            .ignoresSafeArea(edges: [.trailing, .vertical])
            .transition(.move(edge: .trailing))
        } else {
            VStack {
                Spacer()
                LooksDrawer(camera: camera, isOpen: $drawerOpen, edge: .bottom)
            }
            .ignoresSafeArea(edges: .bottom)
            .transition(.move(edge: .bottom))
        }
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
        .disabled(camera.isRecording)
        .opacity(camera.isRecording ? 0.4 : 1)
        .accessibilityLabel("Edit")
        .accessibilityHint(camera.lastCapture == nil ? "Opens the editor" : "Opens your last shot in the editor")
    }

    private var flipButton: some View {
        Button { camera.flipCamera() } label: {
            Image(systemName: "arrow.triangle.2.circlepath.camera")
                .font(.system(size: 20))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Theme.chip))
        }
        .accessibilityLabel("Switch camera")
        .accessibilityIdentifier("flipCamera")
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

/// Shown when camera access is off: explains why, offers Settings, and
/// keeps edit mode reachable, since editing needs no camera.
struct CameraAccessView: View {
    let openEditor: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "camera.fill")
                .font(.system(size: 34))
                .foregroundStyle(Theme.amber)
            Text("Camera access is off")
                .font(Theme.value(15)).foregroundStyle(.white)
            Text("Digicam needs the camera to shoot.\nYou can still edit photos from your library.")
                .font(Theme.label(11)).foregroundStyle(Theme.textDim)
                .multilineTextAlignment(.center)
            Button("OPEN SETTINGS") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .font(Theme.label(12))
            .foregroundStyle(.black)
            .padding(.horizontal, 18).padding(.vertical, 10)
            .background(Capsule().fill(Theme.amber))
            Button("EDIT A PHOTO", action: openEditor)
                .font(Theme.label(11))
                .foregroundStyle(Theme.amber)
        }
        .padding(24)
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
        .accessibilityIdentifier("shutter")
        .accessibilityLabel(shutterLabel)
    }

    private var shutterLabel: String {
        if camera.isVideoMode { return camera.isRecording ? "Stop recording" : "Record video" }
        return "Take photo"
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
