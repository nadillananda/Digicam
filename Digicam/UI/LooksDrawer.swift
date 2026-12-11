import SwiftUI

/// Bottom-sheet look picker, opened from the FX rail button or the look pill.
/// Looks are grouped by shooting condition (DAYLIGHT / LOW LIGHT) and a single
/// intensity dial scales the whole recipe. The viewfinder stays live behind it.
struct LooksDrawer: View {
    @ObservedObject var camera: CameraManager
    @Binding var isOpen: Bool
    /// The screen edge it slides in from: bottom (portrait) or trailing (landscape).
    var edge: Edge = .bottom

    /// Follows the finger while dragging toward the edge; past the threshold
    /// on release, the drawer closes.
    @GestureState private var drag: CGFloat = 0

    /// Each look applied to what the camera sees right now.
    @State private var thumbnails: [String: UIImage] = [:]

    var body: some View {
        content
            .offset(x: edge == .trailing ? max(drag, 0) : 0,
                    y: edge == .bottom ? max(drag, 0) : 0)
            .gesture(
                DragGesture(minimumDistance: 10)
                    .updating($drag) { value, state, _ in
                        state = edge == .bottom ? value.translation.height : value.translation.width
                    }
                    .onEnded { value in
                        let distance = edge == .bottom ? value.translation.height : value.translation.width
                        if distance > 70 {
                            withAnimation(.snappy(duration: 0.22)) { isOpen = false }
                        }
                    }
            )
            .accessibilityAction(.escape) { isOpen = false }
            .task { thumbnails = await camera.lookThumbnails() }
    }

    private var content: some View {
        VStack(spacing: 14) {
            if edge == .bottom {
                Capsule()
                    .fill(Theme.textDim.opacity(0.6))
                    .frame(width: 36, height: 4)
                    .accessibilityHidden(true)
            }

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
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Close looks")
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
        .padding(.top, edge == .bottom ? 10 : 24)
        .padding(.bottom, 28)
        .frame(maxHeight: edge == .trailing ? .infinity : nil, alignment: .top)
        .background(
            Theme.surface
                .clipShape(edge == .bottom
                           ? UnevenRoundedRectangle(topLeadingRadius: 20, topTrailingRadius: 20)
                           : UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: 20))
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
                        LookChipButton(look: look, selected: camera.look == look,
                                       thumbnail: thumbnails[look.id]) {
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
    /// A preview of this look on the current scene, when available.
    var thumbnail: UIImage?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if let thumbnail {
                VStack(spacing: 4) {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 64, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6)
                            .stroke(selected ? Theme.amber : .clear, lineWidth: 2))
                    Text(look.name)
                        .font(Theme.value(11))
                        .foregroundStyle(selected ? Theme.amber : .white)
                }
            } else {
                VStack(spacing: 1) {
                    Text(look.name)
                        .font(Theme.value(12))
                        .foregroundStyle(selected ? .black : .white)
                    Text(look.subtitle)
                        .font(Theme.label(9))
                        .foregroundStyle(selected ? .black.opacity(0.7) : Theme.textDim)
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Capsule().fill(selected ? Theme.amber : Theme.chip.opacity(0.85)))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(look.name), \(look.subtitle)")
        .accessibilityAddTraits(selected ? .isSelected : [])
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
