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
    @State private var presented: Presented?
    @State private var shutterFlash = false
    @AppStorage("selfTimer") private var selfTimer = 0   // seconds: 0, 3 or 10
    @State private var countdown: Int?
    @State private var countdownTask: Task<Void, Never>?
    @State private var pinchStartZoom: CGFloat = 1
    @State private var freeGigabytes: Int = 0
    @State private var batteryLevel: Float = -1
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height
            ZStack {
                Color.black.ignoresSafeArea()
                if camera.access == .denied {
                    CameraAccessView(openEditor: { presented = .editor(nil) })
                } else if isLandscape {
                    landscapeLayout(size: geo.size)
                } else {
                    portraitLayout
                }
                if drawerOpen {
                    drawerOverlay(landscape: isLandscape)
                }
                if let countdown {
                    Text("\(countdown)")
                        .font(.system(size: 120, weight: .bold, design: .monospaced))
                        .foregroundStyle(Theme.amber)
                        .shadow(color: .black.opacity(0.6), radius: 8)
                        .allowsHitTesting(false)
                        .accessibilityLabel("Self-timer, \(countdown)")
                        .id(countdown)
                        .transition(.scale.combined(with: .opacity))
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
            .onChange(of: isLandscape) { _, landscape in syncInterfaceRotation(expectLandscape: landscape) }
        }
        .statusBarHidden()
        // The volume buttons work as a shutter, like the system camera.
        .background(CaptureButtonsView(action: shutterPressed))
        .task {
            UIDevice.current.isBatteryMonitoringEnabled = true
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            refreshDeviceStatus()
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
        .onChange(of: scenePhase) { _, phase in if phase == .active { refreshDeviceStatus() } }
        .onChange(of: presented == nil) { _, cameraVisible in
            // The camera pauses while the editor or viewer covers it.
            if cameraVisible { camera.resume() } else { camera.suspend() }
        }
        // Keep the screen awake while the camera is live, like Blackmagic
        // Camera: otherwise Auto-Lock ends a tripod shot or a long take
        // after a minute without touches (seen on the iPhone).
        .onChange(of: camera.isSessionRunning) { _, running in
            UIApplication.shared.isIdleTimerDisabled = running
        }
        .onChange(of: camera.lastCapture) { _, _ in refreshDeviceStatus() }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in
            batteryLevel = UIDevice.current.batteryLevel
        }
        .onChange(of: levelOn) { _, on in on ? motion.start() : motion.stop() }
        .onChange(of: camera.isRecording) { _, recording in
            // One clip, one orientation: rotating mid-take would turn the
            // controls while the picture stays put.
            if recording { OrientationLock.lockToCurrent() } else { OrientationLock.unlock(); refreshDeviceStatus() }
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
        .fullScreenCover(item: $presented) { destination in
            switch destination {
            case .viewer(let jpeg):
                LastShotView(jpeg: jpeg, onEdit: { presented = .editor(jpeg) })
            case .editor(let jpeg):
                EditView(initialJPEG: jpeg)
            }
        }
    }

    /// What's shown over the camera: the last shot, or the editor.
    enum Presented: Identifiable {
        case viewer(Data)
        case editor(Data?)

        var id: String {
            switch self {
            case .viewer: return "viewer"
            case .editor: return "editor"
            }
        }
    }

    // MARK: Shutter

    /// Shutter button, volume buttons: take a photo, start or stop a
    /// recording, or run the self-timer first. Pressing during a countdown
    /// cancels it.
    private func shutterPressed() {
        if let task = countdownTask {
            task.cancel()
            countdownTask = nil
            withAnimation { countdown = nil }
            return
        }
        if camera.isRecording {
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
            camera.stopRecording()
            return
        }
        guard camera.isSessionRunning, presented == nil else { return }
        guard selfTimer > 0 else {
            fire()
            return
        }
        countdownTask = Task { @MainActor in
            for remaining in stride(from: selfTimer, to: 0, by: -1) {
                withAnimation(.snappy(duration: 0.2)) { countdown = remaining }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
            }
            withAnimation { countdown = nil }
            countdownTask = nil
            fire()
        }
    }

    private func fire() {
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        if camera.isVideoMode {
            camera.startRecording()
        } else {
            camera.capturePhoto()
            withAnimation(.easeIn(duration: 0.06)) { shutterFlash = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                withAnimation(.easeOut(duration: 0.12)) { shutterFlash = false }
            }
        }
    }

    /// Preview/recording rotation follows the window's interface orientation.
    ///
    /// When the layout changes size, iOS may not have updated the scene's
    /// interface orientation yet; reading it right away gave the previous
    /// orientation, leaving the preview one rotation behind (seen on the
    /// iPhone). With `expectLandscape`, retry briefly until the scene agrees
    /// with the layout.
    private func syncInterfaceRotation(expectLandscape: Bool? = nil, attempt: Int = 0) {
        let angle = Self.interfaceRotationAngle()
        let sceneIsLandscape = angle == 0 || angle == 180
        if let expected = expectLandscape, sceneIsLandscape != expected, attempt < 20 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                syncInterfaceRotation(expectLandscape: expected, attempt: attempt + 1)
            }
            return
        }
        camera.setInterfaceRotation(angle)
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
            // Inside the picture, bottom left, opposite the date stamp.
            if camera.histogramEnabled {
                HistogramView(bins: camera.histogramBins)
                    .padding(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
            if let point = camera.focusPoint {
                FocusReticle()
                    .position(x: point.x * rect.width, y: point.y * rect.height)
            }
            // Same size and margin as the stamp baked into photos. Videos
            // carry no stamp, so neither does the video preview.
            if camera.dateStampEnabled && !camera.isVideoMode {
                let longSide = max(rect.width, rect.height)
                DateStampPreview(text: LookEngine.dateStampString(),
                                 height: longSide * SevenSegment.heightFraction)
                    .padding(longSide * SevenSegment.marginFraction)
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

    /// Status on the left (wordmark or the recording timecode, flash,
    /// timer), readouts on the right. Everything stays on one line; controls
    /// that don't apply right now are hidden rather than squeezed.
    private var statusBar: some View {
        HStack(spacing: 12) {
            if camera.isRecording {
                HStack(spacing: 5) {
                    Circle().fill(.red).frame(width: 8, height: 8)
                    Text(Format.timecode(camera.recordingSeconds))
                        .font(Theme.value(12)).foregroundStyle(.red)
                }
                .fixedSize()
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Recording, \(camera.recordingSeconds) seconds")
            } else {
                Text("DIGICAM")
                    .font(Theme.label(12)).foregroundStyle(Theme.amber).kerning(2)
                    .fixedSize()
            }
            if camera.isFlashAvailable {
                statusButton(symbol: camera.flash == .off ? "bolt.slash" : "bolt.fill",
                             badge: camera.flash == .auto ? "A" : nil,
                             active: camera.flash != .off,
                             label: camera.isVideoMode ? "Torch" : "Flash",
                             value: camera.flash.rawValue) { camera.cycleFlash() }
            }
            if !camera.isRecording {
                statusButton(symbol: "timer", badge: selfTimer > 0 ? "\(selfTimer)" : nil,
                             active: selfTimer > 0, label: "Self-timer",
                             value: selfTimer > 0 ? "\(selfTimer) seconds" : "Off") {
                    selfTimer = selfTimer == 0 ? 3 : (selfTimer == 3 ? 10 : 0)
                }
            }
            Spacer(minLength: 4)
            Group {
                Text(camera.isVideoMode ? videoFormatText : "4:3 \(camera.photoMegapixels)MP")
                if freeGigabytes > 0 { Text("\(freeGigabytes)GB") }
                Text(batteryText)
            }
            .font(Theme.label(9)).foregroundStyle(Theme.textDim)
            .lineLimit(1)
            .fixedSize()
            // Videos never carry a date stamp, so its toggle is photo-only.
            if !camera.isVideoMode {
                Button { camera.dateStampEnabled.toggle() } label: {
                    Text(String(LookEngine.dateStampString().prefix(3)))
                        .font(Theme.label(10))
                        .foregroundStyle(camera.dateStampEnabled ? Theme.amber : Theme.textDim)
                        .fixedSize()
                        .frame(minWidth: 30, minHeight: 30)
                }
                .accessibilityLabel("Date stamp")
                .accessibilityValue(camera.dateStampEnabled ? "On" : "Off")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Theme.surface)
    }

    /// A small status-bar toggle: an icon, an optional badge (A, 3, 10).
    private func statusButton(symbol: String, badge: String?, active: Bool, label: String,
                              value: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 1) {
                Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
                if let badge { Text(badge).font(Theme.label(9)) }
            }
            .foregroundStyle(active ? Theme.amber : Theme.textDim)
            .frame(minWidth: 30, minHeight: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }

    /// The real recorded size, from the frames themselves.
    private var videoFormatText: String {
        let lines = Int(min(camera.videoDimensions.width, camera.videoDimensions.height))
        return lines > 0 ? "\(lines)P\(camera.frameRate)" : "\(camera.frameRate)FPS"
    }

    private var batteryText: String {
        batteryLevel < 0 ? "--%" : "\(Int(batteryLevel * 100))%"
    }

    /// Free storage and battery, refreshed on launch, return to the app,
    /// after each capture and after each recording.
    private func refreshDeviceStatus() {
        freeGigabytes = StorageInfo.freeGigabytes
        batteryLevel = UIDevice.current.batteryLevel
    }

    private var modeSwitch: some View {
        HStack(spacing: 18) {
            ForEach([false, true], id: \.self) { video in
                Button(video ? "VIDEO" : "PHOTO") { camera.setVideoMode(video) }
                    .buttonStyle(TargetButtonStyle(horizontalPadding: 8, verticalPadding: 0))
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
                ShutterButton(camera: camera, isCounting: countdown != nil, action: shutterPressed)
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

    /// The picture is fitted below the status bar, between two side bars
    /// that hold the controls: tool rail and parameter column on the left
    /// thumb, capture cluster on the right. Nothing covers the picture (the
    /// date stamp and histogram stay visible) except a dial while it's open.
    private func landscapeLayout(size: CGSize) -> some View {
        let side: CGFloat = 150
        return VStack(spacing: 0) {
            statusBar
            HStack(spacing: 0) {
                HStack(alignment: .top, spacing: 10) {
                    ToolRail(camera: camera, drawerOpen: $drawerOpen, gridOn: $gridOn, levelOn: $levelOn)
                    ScrollView(.vertical, showsIndicators: false) {
                        ParameterStrip(camera: camera, active: $activeParameter, axis: .vertical)
                    }
                }
                .padding(.leading, 10)
                .padding(.top, 8)
                .frame(width: side, alignment: .topLeading)

                GeometryReader { geo in
                    ZStack {
                        viewfinder(size: geo.size, landscape: true)
                        VStack {
                            ActiveLookPill(camera: camera, drawerOpen: $drawerOpen)
                                .padding(.top, 8)
                            Spacer()
                            zoomReadout
                            if let parameter = activeParameter {
                                ParameterDial(camera: camera, parameter: parameter)
                                    .padding(.bottom, 8)
                                    .transition(.move(edge: .bottom).combined(with: .opacity))
                            }
                        }
                    }
                }

                VStack(spacing: 16) {
                    flipButton
                    ShutterButton(camera: camera, isCounting: countdown != nil, action: shutterPressed)
                    editEntry
                    modeSwitch
                }
                .frame(width: side)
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
        Button {
            if let jpeg = camera.lastCaptureJPEG {
                presented = .viewer(jpeg)
            } else {
                presented = .editor(nil)
            }
        } label: {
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
                Text(camera.lastCaptureJPEG == nil ? "EDIT" : "VIEW")
                    .font(Theme.label(9)).foregroundStyle(Theme.textDim)
            }
        }
        .buttonStyle(.plain)
        .disabled(camera.isRecording)
        .opacity(camera.isRecording ? 0.4 : 1)
        .accessibilityLabel(camera.lastCaptureJPEG == nil ? "Edit" : "Last shot")
        .accessibilityHint(camera.lastCaptureJPEG == nil ? "Opens the editor" : "Shows your last shot")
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
            .buttonStyle(TargetButtonStyle(fill: Theme.amber, capsule: true,
                                           horizontalPadding: 18, verticalPadding: 12))
            Button("EDIT A PHOTO", action: openEditor)
                .font(Theme.label(11))
                .foregroundStyle(Theme.amber)
                .buttonStyle(TargetButtonStyle())
        }
        .padding(24)
    }
}

/// Capture button: white for photo, red for video, red stop square while
/// recording, amber ring while the self-timer counts down. The action lives
/// in ContentView so the volume buttons share it.
struct ShutterButton: View {
    @ObservedObject var camera: CameraManager
    let isCounting: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().stroke(isCounting ? Theme.amber : (camera.isVideoMode ? .red : .white), lineWidth: 3)
                    .frame(width: 68, height: 68)
                if camera.isRecording {
                    RoundedRectangle(cornerRadius: 6).fill(.red)
                        .frame(width: 30, height: 30)
                } else if isCounting {
                    RoundedRectangle(cornerRadius: 4).fill(Theme.amber)
                        .frame(width: 24, height: 24)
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
        if isCounting { return "Cancel self-timer" }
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

/// The seven-segment date stamp as it will appear in the photo.
struct DateStampPreview: View {
    let text: String
    let height: CGFloat
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        if let cg = SevenSegment.image(text, height: height * displayScale) {
            Image(decorative: cg, scale: displayScale)
                .shadow(color: Theme.amber.opacity(0.7), radius: height * 0.18)
                .accessibilityHidden(true)
        }
    }
}
