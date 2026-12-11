import SwiftUI

/// Vertical rail of monitoring toggles on the viewfinder edge. Text labels in
/// circles keep the mono-OSD aesthetic; an amber ring means active.
struct ToolRail: View {
    @ObservedObject var camera: CameraManager
    @Binding var drawerOpen: Bool
    @Binding var gridOn: Bool
    @Binding var levelOn: Bool

    var body: some View {
        VStack(spacing: 8) {
            railButton("FX", spoken: "Looks", active: drawerOpen) {
                withAnimation(.snappy(duration: 0.22)) { drawerOpen.toggle() }
            }
            railButton("GRID", spoken: "Grid", active: gridOn) { gridOn.toggle() }
            railButton("ZBRA", spoken: "Zebra stripes", active: camera.monitor.zebra) { camera.monitor.zebra.toggle() }
            railButton("PEAK", spoken: "Focus peaking", active: camera.monitor.peaking) { camera.monitor.peaking.toggle() }
            railButton("LVL", spoken: "Level", active: levelOn) { levelOn.toggle() }
            railButton("HIST", spoken: "Histogram", active: camera.histogramEnabled) { camera.histogramEnabled.toggle() }
        }
    }

    private func railButton(_ label: String, spoken: String, active: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(Theme.label(9))
                .minimumScaleFactor(0.7)
                .lineLimit(1)
                .foregroundStyle(active ? Theme.amber : Color(white: 0.78))
                .frame(width: 44, height: 44)
                .background(Circle().fill(.black.opacity(0.55)))
                .overlay(Circle().stroke(active ? Theme.amber.opacity(0.9) : .clear, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spoken)
        .accessibilityValue(spoken == "Looks" ? "" : (active ? "On" : "Off"))
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// The only on-viewfinder trace of the look system: current look + intensity.
/// Tapping it opens the drawer.
struct ActiveLookPill: View {
    @ObservedObject var camera: CameraManager
    @Binding var drawerOpen: Bool

    var body: some View {
        Button {
            withAnimation(.snappy(duration: 0.22)) { drawerOpen.toggle() }
        } label: {
            HStack(spacing: 6) {
                Text(camera.look.name)
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.amber)
                Text("\(Int((camera.lookIntensity * 100).rounded()))%")
                    .font(Theme.label(9))
                    .foregroundStyle(Theme.textDim)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(.black.opacity(0.55)))
            .overlay(Capsule().stroke(Theme.amber.opacity(0.8), lineWidth: 1))
            .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Look")
        .accessibilityValue("\(camera.look.name), \(Int((camera.lookIntensity * 100).rounded())) percent")
        .accessibilityHint("Opens the looks")
    }
}

/// Small luma histogram scope, Blackmagic-style.
struct HistogramView: View {
    let bins: [Float]

    var body: some View {
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(bins.indices, id: \.self) { i in
                RoundedRectangle(cornerRadius: 0.5)
                    .fill(.white.opacity(0.65))
                    .frame(width: 2.5, height: max(CGFloat(bins[i]) * 40, 1))
            }
        }
        .frame(height: 42, alignment: .bottom)
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.55)))
        .accessibilityHidden(true)
    }
}

/// Horizon level: side ticks fixed, center segment rotates with device roll
/// and snaps amber when level (within 1.5°).
struct LevelOverlay: View {
    @ObservedObject var motion: MotionLevel

    private var roll: Double {
        // Normalize to -180...180 around upright.
        var r = motion.rollDegrees.truncatingRemainder(dividingBy: 360)
        if r > 180 { r -= 360 }
        if r < -180 { r += 360 }
        // Fold to nearest orientation so it works in portrait and landscape.
        let folded = (r + 360).truncatingRemainder(dividingBy: 90)
        return folded > 45 ? folded - 90 : folded
    }

    var body: some View {
        let isLevel = abs(roll) < 1.5
        HStack(spacing: 20) {
            Rectangle().fill(.white.opacity(0.5)).frame(width: 60, height: 1)
            if motion.isFlat {
                // Lying flat, roll is meaningless; say so instead of spinning.
                Text("FLAT")
                    .font(Theme.label(10))
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: 56)
            } else {
                Rectangle()
                    .fill(isLevel ? Theme.amber : .white.opacity(0.8))
                    .frame(width: 56, height: isLevel ? 2 : 1.5)
                    .rotationEffect(.degrees(isLevel ? 0 : -roll))
            }
            Rectangle().fill(.white.opacity(0.5)).frame(width: 60, height: 1)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
