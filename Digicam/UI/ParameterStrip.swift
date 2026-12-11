import SwiftUI

/// Which parameter's dial is open (Blackmagic ephemeral-dial pattern).
enum Parameter: String, CaseIterable, Identifiable {
    case fps = "FPS"
    case iso = "ISO"
    case shutter = "SHTR"
    case ev = "EV"
    case wb = "WB"
    case focus = "FOCUS"
    var id: String { rawValue }

    /// Spoken name for VoiceOver.
    var spokenName: String {
        switch self {
        case .fps: return "Frame rate"
        case .iso: return "ISO"
        case .shutter: return "Shutter"
        case .ev: return "Exposure compensation"
        case .wb: return "White balance"
        case .focus: return "Focus"
        }
    }
}

/// Bottom chip strip: every parameter's live value, visible at all times.
/// Amber = manual, white = auto (the camera's live value). Tap opens the
/// dial above the strip.
struct ParameterStrip: View {
    @ObservedObject var camera: CameraManager
    @Binding var active: Parameter?
    /// A row under the picture in portrait, a column beside it in landscape.
    var axis: Axis = .horizontal

    var body: some View {
        let layout = axis == .horizontal
            ? AnyLayout(HStackLayout(spacing: 6))
            : AnyLayout(VStackLayout(spacing: 6))
        layout {
            chips
        }
        .padding(axis == .horizontal ? .horizontal : .vertical, axis == .horizontal ? 10 : 0)
        .frame(width: axis == .vertical ? 84 : nil)
    }

    @ViewBuilder private var chips: some View {
        let shutterSeconds = camera.manual.shutter ? camera.shutterSeconds : camera.currentShutterSeconds
        Group {
            if camera.isVideoMode {
                readout(.fps, value: "\(camera.frameRate)")
            }
            chip(.iso, value: Format.iso(camera.manual.iso ? camera.iso : camera.currentISO),
                 isManual: camera.manual.iso)
            // Video shows shutter as an angle (Blackmagic-style); photo as 1/n.
            chip(.shutter,
                 value: camera.isVideoMode ? Format.shutterAngle(shutterSeconds, fps: Double(camera.frameRate))
                                           : Format.shutter(shutterSeconds),
                 isManual: camera.manual.shutter)
            chip(.ev, value: Format.ev(camera.evBias), isManual: camera.evBias != 0,
                 dimmed: !camera.isEVAvailable)
            chip(.wb, value: Format.kelvin(camera.manual.whiteBalance ? camera.wbTemperature
                                                                    : camera.currentWBTemperature),
                 isManual: camera.manual.whiteBalance)
            chip(.focus, value: camera.manual.focus ? Format.focus(camera.lensPosition) : "AF",
                 isManual: camera.manual.focus)
        }
    }

    private func chip(_ p: Parameter, value: String, isManual: Bool, dimmed: Bool = false) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.18)) {
                active = (active == p) ? nil : p
            }
        } label: {
            chipFace(p, value: value, valueColor: isManual ? Theme.amber : .white)
                .opacity(dimmed ? 0.45 : 1)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(active == p ? Color(white: 0.2) : Theme.chip)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(active == p ? Theme.amber.opacity(0.7) : .clear, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(p.spokenName)
        .accessibilityValue("\(value), \(isManual ? "manual" : "auto")")
        .accessibilityHint("Opens the \(p.spokenName.lowercased()) dial")
    }

    /// A value that can't be changed: same layout as a chip, no button, no
    /// chip background, so it doesn't look tappable.
    private func readout(_ p: Parameter, value: String) -> some View {
        chipFace(p, value: value, valueColor: Theme.textDim)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(p.spokenName)
            .accessibilityValue(value)
    }

    private func chipFace(_ p: Parameter, value: String, valueColor: Color) -> some View {
        VStack(spacing: 2) {
            Text(p.rawValue)
                .font(Theme.label())
                .foregroundStyle(Theme.textDim)
            Text(value)
                .font(Theme.value())
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7)
    }
}

/// The ephemeral dial for the active parameter: a detented horizontal slider
/// with an AUTO button to release the parameter back to the camera. The dial
/// opens on the camera's live value, so going manual never jumps.
struct ParameterDial: View {
    @ObservedObject var camera: CameraManager
    let parameter: Parameter

    private static let isoStops: [Float] = [25, 32, 40, 50, 64, 80, 100, 125, 160, 200, 250, 320, 400,
                                            500, 640, 800, 1000, 1250, 1600, 2000, 2500, 3200]
    private static let shutterStops: [Double] = [
        1.0 / 8000, 1.0 / 4000, 1.0 / 2000, 1.0 / 1000, 1.0 / 500, 1.0 / 250, 1.0 / 125,
        1.0 / 100, 1.0 / 60, 1.0 / 50, 1.0 / 30, 1.0 / 15, 1.0 / 8, 1.0 / 4,
    ]

    var body: some View {
        HStack(spacing: 10) {
            if parameter == .ev && !camera.isEVAvailable {
                Text("EV steers auto exposure. Set ISO and shutter to AUTO to use it.")
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.textDim)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface.opacity(0.9)))
            } else {
                dial
            }
            if let label = resetLabel {
                Button(label) { releaseToAuto() }
                    .font(Theme.label(11))
                    .foregroundStyle(isAuto ? Theme.amber : Theme.textDim)
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .frame(minHeight: 44)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.chip))
                    .accessibilityLabel(parameter == .ev ? "Reset exposure compensation" : "Automatic \(parameter.spokenName.lowercased())")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .onAppear { camera.prepareManualControl(parameter) }
        .onChange(of: parameter) { _, newValue in camera.prepareManualControl(newValue) }
    }

    /// AUTO for camera-driven parameters; EV resets to zero instead.
    private var resetLabel: String? {
        switch parameter {
        case .fps: return nil
        case .ev: return camera.isEVAvailable ? "0" : nil
        default: return "AUTO"
        }
    }

    private var isAuto: Bool {
        switch parameter {
        case .iso: return !camera.manual.iso
        case .shutter: return !camera.manual.shutter
        case .wb: return !camera.manual.whiteBalance
        case .focus: return !camera.manual.focus
        case .ev: return camera.evBias == 0
        case .fps: return false
        }
    }

    /// Video speaks in shutter angles, photos in fractions, same as the chip.
    private var shutterFormat: (Double) -> String {
        let video = camera.isVideoMode, fps = Double(camera.frameRate)
        return { video ? Format.shutterAngle($0, fps: fps) : Format.shutter($0) }
    }

    @ViewBuilder private var dial: some View {
        switch parameter {
        case .iso:
            DetentDial(values: Self.isoStops.filter { camera.isoRange.contains($0) },
                       selection: Binding(
                        get: { camera.iso },
                        set: { camera.iso = $0; camera.manual.iso = true; camera.applyExposure() }),
                       format: Format.iso)
        case .shutter:
            DetentDial(values: Self.shutterStops.filter { camera.shutterRange.contains($0) },
                       selection: Binding(
                        get: { camera.shutterSeconds },
                        set: { camera.shutterSeconds = $0; camera.manual.shutter = true; camera.applyExposure() }),
                       format: shutterFormat)
        case .ev:
            DetentDial(values: stride(from: Float(-2), through: 2, by: 1.0 / 3).map { $0 },
                       selection: Binding(
                        get: { camera.evBias },
                        set: { camera.evBias = $0; camera.applyExposure() }),
                       format: Format.ev)
        case .wb:
            DetentDial(values: stride(from: Float(2500), through: 8000, by: 100).map { $0 },
                       selection: Binding(
                        get: { camera.wbTemperature },
                        set: { camera.wbTemperature = $0; camera.manual.whiteBalance = true; camera.applyWhiteBalance() }),
                       format: Format.kelvin)
        case .focus:
            DetentDial(values: stride(from: Float(0), through: 1, by: 0.02).map { $0 },
                       selection: Binding(
                        get: { camera.lensPosition },
                        set: { camera.lensPosition = $0; camera.manual.focus = true; camera.applyFocus() }),
                       format: Format.focus,
                       endLabels: ("NEAR", "FAR"))
        case .fps:
            EmptyView() // display-only; its chip never opens a dial
        }
    }

    private func releaseToAuto() {
        switch parameter {
        case .iso: camera.manual.iso = false; camera.applyExposure()
        case .shutter: camera.manual.shutter = false; camera.applyExposure()
        case .ev: camera.evBias = 0; camera.applyExposure()
        case .wb: camera.manual.whiteBalance = false; camera.applyWhiteBalance()
        case .focus: camera.manual.focus = false; camera.applyFocus()
        case .fps: break
        }
    }
}

/// Horizontal drag dial that snaps to detents, with tick marks and haptics —
/// values land on photographic stops, not arbitrary floats.
struct DetentDial<V: BinaryFloatingPoint>: View {
    let values: [V]
    @Binding var selection: V
    let format: (V) -> String
    /// Optional words at the two ends of the ruler (e.g. NEAR / FAR).
    var endLabels: (String, String)?

    @State private var dragStartIndex: Int?
    private let tickSpacing: CGFloat = 14

    private var selectedIndex: Int {
        guard !values.isEmpty else { return 0 }
        return values.enumerated().min(by: { abs(Double($0.element - selection)) < abs(Double($1.element - selection)) })!.offset
    }

    var body: some View {
        VStack(spacing: 3) {
            HStack {
                if let endLabels { Text(endLabels.0).font(Theme.label(8)).foregroundStyle(Theme.textDim) }
                Spacer()
                Text(values.isEmpty ? "--" : format(values[selectedIndex]))
                    .font(Theme.value(15))
                    .foregroundStyle(Theme.amber)
                Spacer()
                if let endLabels { Text(endLabels.1).font(Theme.label(8)).foregroundStyle(Theme.textDim) }
            }
            .padding(.horizontal, 10)
            GeometryReader { geo in
                ZStack {
                    // Tick ruler, scrolled so the selected tick sits center.
                    HStack(spacing: tickSpacing - 1) {
                        ForEach(values.indices, id: \.self) { i in
                            Rectangle()
                                .fill(i == selectedIndex ? Theme.amber : Theme.textDim.opacity(0.6))
                                .frame(width: 1, height: i % 5 == 0 ? 16 : 9)
                        }
                    }
                    .frame(width: geo.size.width) // keep HStack centered, then shift
                    .offset(x: (CGFloat(values.count - 1) / 2 - CGFloat(selectedIndex)) * tickSpacing)
                    // Center indicator
                    Rectangle().fill(Theme.amber).frame(width: 2, height: 22)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 1)
                        .onChanged { drag in
                            guard !values.isEmpty else { return }
                            let start = dragStartIndex ?? selectedIndex
                            dragStartIndex = start
                            let delta = Int((-drag.translation.width / tickSpacing).rounded())
                            step(to: start + delta)
                        }
                        .onEnded { _ in dragStartIndex = nil }
                )
            }
            .frame(height: 30)
            .clipped()
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface.opacity(0.9)))
        .accessibilityElement(children: .ignore)
        .accessibilityValue(values.isEmpty ? "" : format(values[selectedIndex]))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(to: selectedIndex + 1)
            case .decrement: step(to: selectedIndex - 1)
            @unknown default: break
            }
        }
    }

    private func step(to index: Int) {
        guard !values.isEmpty else { return }
        let clamped = min(max(index, 0), values.count - 1)
        if values[clamped] != selection {
            selection = values[clamped]
            UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.6)
        }
    }
}
