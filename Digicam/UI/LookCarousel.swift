import SwiftUI

/// Dazz-style look carousel: the viewfinder is the preview, so switching a
/// look here re-renders the live image instantly. Tapping the selected look
/// again opens its intensity dial (same ephemeral-dial grammar as parameters).
struct LookCarousel: View {
    @ObservedObject var camera: CameraManager
    @Binding var intensityOpen: Bool

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Look.all) { look in
                        lookChip(look)
                            .id(look.id)
                    }
                }
                .padding(.horizontal, 16)
            }
            .onAppear { proxy.scrollTo(camera.look.id, anchor: .center) }
            .onChange(of: camera.look) { _, newLook in
                withAnimation(.snappy) { proxy.scrollTo(newLook.id, anchor: .center) }
            }
        }
    }

    private func lookChip(_ look: Look) -> some View {
        let selected = camera.look == look
        return Button {
            if selected, look.id != "off" {
                withAnimation(.snappy(duration: 0.18)) { intensityOpen.toggle() }
            } else {
                camera.look = look
                camera.previewFrame.setLook(look, intensity: camera.lookIntensity)
                intensityOpen = false
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }
        } label: {
            VStack(spacing: 1) {
                Text(look.name)
                    .font(Theme.value(12))
                    .foregroundStyle(selected ? .black : .white)
                Text(look.subtitle)
                    .font(Theme.label(7))
                    .foregroundStyle(selected ? .black.opacity(0.7) : Theme.textDim)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(selected ? Theme.amber : Theme.chip.opacity(0.85)))
        }
        .buttonStyle(.plain)
    }
}

/// Intensity dial for the current look — scales the whole recipe coherently.
struct IntensityDial: View {
    @ObservedObject var camera: CameraManager

    var body: some View {
        DetentDial(
            values: stride(from: CGFloat(0.2), through: 1.0, by: 0.05).map { $0 },
            selection: Binding(
                get: { camera.lookIntensity },
                set: {
                    camera.lookIntensity = $0
                    camera.previewFrame.setLook(camera.look, intensity: $0)
                }),
            format: { "\(Int(($0 * 100).rounded()))%" }
        )
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}
