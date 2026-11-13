import SwiftUI

/// Bottom-sheet look picker, opened from the FX rail button or the look pill.
/// Looks are grouped by shooting condition (DAYLIGHT / LOW LIGHT) and a single
/// intensity dial scales the whole recipe. The viewfinder stays live behind it.
struct LooksDrawer: View {
    @ObservedObject var camera: CameraManager
    @Binding var isOpen: Bool

    var body: some View {
        VStack(spacing: 14) {
            Capsule()
                .fill(Theme.textDim.opacity(0.6))
                .frame(width: 36, height: 4)

            HStack {
                Text("LOOKS")
                    .font(Theme.label(12))
                    .foregroundStyle(.white)
                    .kerning(2)
                Spacer()
                Button {
                    withAnimation(.snappy(duration: 0.22)) { isOpen = false }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.textDim)
                }
            }

            ForEach(LookCategory.allCases, id: \.self) { category in
                section(category)
            }

            if camera.look.id != "off" {
                VStack(spacing: 4) {
                    HStack {
                        Text("INTENSITY")
                            .font(Theme.label(9))
                            .foregroundStyle(Theme.textDim)
                            .kerning(1.5)
                        Spacer()
                    }
                    IntensityDial(camera: camera)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 28)
        .background(
            Theme.surface
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 20, topTrailingRadius: 20))
        )
    }

    private func section(_ category: LookCategory) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(category.rawValue)
                .font(Theme.label(9))
                .foregroundStyle(Theme.textDim)
                .kerning(1.5)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Look.all.filter { $0.category == category }) { look in
                        LookChipButton(look: look, selected: camera.look == look) {
                            camera.look = look
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One look capsule: name + era subtitle. Selected = amber with black text.
struct LookChipButton: View {
    let look: Look
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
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
                set: { camera.lookIntensity = $0 }),
            format: { "\(Int(($0 * 100).rounded()))%" }
        )
    }
}
