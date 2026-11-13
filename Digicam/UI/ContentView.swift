import SwiftUI

struct ContentView: View {
    @StateObject private var camera = CameraManager()
    @State private var activeParameter: Parameter?
    @State private var intensityOpen = false
    @State private var gridOn = false
    @State private var showLastCapture = false
    @State private var shutterFlash = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                viewfinder
                bottomPanel
            }

            // Full-screen shutter blink, point-and-shoot style.
            if shutterFlash {
                Color.black.ignoresSafeArea().transition(.opacity)
            }
        }
        .statusBarHidden()
        .task { await camera.start() }
        .sheet(isPresented: $showLastCapture) {
            if let image = camera.lastCapture {
                ZStack {
                    Color.black.ignoresSafeArea()
                    Image(uiImage: image)
                        .resizable().scaledToFit()
                }
                .presentationDragIndicator(.visible)
            }
        }
    }

    // MARK: Top status bar — status up top, verbs at the bottom.

    private var topBar: some View {
        HStack {
            Text("DIGICAM")
                .font(Theme.label(12))
                .foregroundStyle(Theme.amber)
                .kerning(2)
            Spacer()
            Button { gridOn.toggle() } label: {
                Image(systemName: "grid")
                    .foregroundStyle(gridOn ? Theme.amber : Theme.textDim)
            }
            Button { camera.dateStampEnabled.toggle() } label: {
                Text(LookEngine.dateStampString())
                    .font(Theme.label(10))
                    .foregroundStyle(camera.dateStampEnabled ? Theme.amber : Theme.textDim)
            }
            .padding(.leading, 14)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Theme.surface)
    }

    // MARK: Viewfinder — filtered live preview, tap to focus/expose.

    private var viewfinder: some View {
        GeometryReader { geo in
            ZStack {
                if camera.isAuthorized {
                    ViewfinderView(frames: camera.previewFrame)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "camera.fill").font(.largeTitle)
                        Text("Camera access needed")
                            .font(Theme.value())
                        Text("Enable it in Settings → Digicam")
                            .font(Theme.label()).foregroundStyle(Theme.textDim)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if gridOn { GridOverlay() }

                if let point = camera.focusPoint {
                    FocusReticle()
                        .position(x: point.x * geo.size.width,
                                  y: point.y * geo.size.height)
                }

                if camera.dateStampEnabled {
                    VStack { Spacer()
                        HStack { Spacer()
                            Text(LookEngine.dateStampString())
                                .font(Theme.value(14))
                                .foregroundStyle(Theme.amber)
                                .shadow(color: Theme.amber.opacity(0.8), radius: 3)
                                .padding(14)
                        }
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                withAnimation(.snappy) { activeParameter = nil; intensityOpen = false }
                let normalized = CGPoint(x: location.x / geo.size.width,
                                         y: location.y / geo.size.height)
                camera.focusAndExpose(at: devicePoint(from: normalized))
                // reticle uses view coordinates
                camera.focusPoint = normalized
            }
        }
        .clipped()
    }

    /// View-space (portrait) → sensor-space point of interest.
    /// Sensor is landscape with (0,0) at its top-left; with a 90° rotation to
    /// portrait, view (x, y) maps to roughly (y, 1 - x). Aspect-fill crop is
    /// ignored — close enough for a focus point of interest.
    private func devicePoint(from p: CGPoint) -> CGPoint {
        CGPoint(x: p.y, y: 1 - p.x)
    }

    // MARK: Bottom panel — dial, carousel, capture row, parameter strip.

    private var bottomPanel: some View {
        VStack(spacing: 8) {
            if let parameter = activeParameter {
                ParameterDial(camera: camera, parameter: parameter)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if intensityOpen {
                IntensityDial(camera: camera)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            LookCarousel(camera: camera, intensityOpen: $intensityOpen)

            HStack {
                galleryThumb
                Spacer()
                shutterButton
                Spacer()
                Button { camera.flipCamera() } label: {
                    Image(systemName: "arrow.triangle.2.circlepath.camera")
                        .font(.system(size: 20))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(Theme.chip))
                }
            }
            .padding(.horizontal, 28)

            ParameterStrip(camera: camera, active: $activeParameter)
                .padding(.bottom, 4)
        }
        .padding(.top, 10)
        .background(Theme.surface)
    }

    private var shutterButton: some View {
        Button {
            camera.capturePhoto()
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
            withAnimation(.easeIn(duration: 0.06)) { shutterFlash = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                withAnimation(.easeOut(duration: 0.12)) { shutterFlash = false }
            }
        } label: {
            ZStack {
                Circle().stroke(.white, lineWidth: 3).frame(width: 68, height: 68)
                Circle().fill(camera.isCapturing ? Theme.amber : .white)
                    .frame(width: 56, height: 56)
            }
        }
        .buttonStyle(.plain)
        .disabled(!camera.isSessionRunning)
    }

    private var galleryThumb: some View {
        Button { if camera.lastCapture != nil { showLastCapture = true } } label: {
            Group {
                if let image = camera.lastCapture {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "photo.on.rectangle")
                        .foregroundStyle(Theme.textDim)
                }
            }
            .frame(width: 44, height: 44)
            .background(Theme.chip)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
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
    }
}
