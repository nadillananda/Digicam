import SwiftUI
import PhotosUI
import AVKit

/// Edit mode (the Chromagraph / Dazz synthesis): pick a photo or video from
/// the library grid, apply the same look recipes the camera uses plus basic
/// adjustments and crop, compare before/after, and export a copy. The
/// original is never touched.
struct EditView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var session: EditSession
    @State private var pickerItem: PhotosPickerItem?
    @State private var showPicker = false
    @State private var tab: Tab = .looks
    @State private var comparing = false
    @State private var split: CGFloat = 0.5
    @State private var adjustment: AdjustmentKind = .exposure

    enum Tab: String, CaseIterable { case looks = "LOOKS", adjust = "ADJUST", crop = "CROP" }

    init(initialJPEG: Data? = nil) {
        _session = StateObject(wrappedValue: EditSession(initialJPEG: initialJPEG))
    }

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            ZStack {
                Color.black.ignoresSafeArea()
                VStack(spacing: 0) {
                    topBar
                    if session.hasSource {
                        if landscape {
                            HStack(spacing: 0) {
                                canvas
                                controls.frame(width: min(360, geo.size.width * 0.42))
                            }
                        } else {
                            canvas
                            controls
                        }
                    } else {
                        library
                    }
                }
                if session.isExporting { exportingOverlay }
                if session.isLoading { loadingOverlay }
            }
            .overlay(alignment: .top) {
                if let notice = session.notice {
                    NoticeView(notice: notice)
                        .padding(.top, 52)
                        .padding(.horizontal, 16)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .id(notice.id)
                }
            }
            .animation(.snappy(duration: 0.2), value: session.notice)
        }
        .statusBarHidden()
        .photosPicker(isPresented: $showPicker, selection: $pickerItem,
                      matching: .any(of: [.images, .videos]))
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            comparing = false
            Task { await session.load(item) }
            pickerItem = nil
        }
        .task(id: session.renderKey) {
            // Coalesce rapid dial changes, then render off the main thread.
            try? await Task.sleep(nanoseconds: 40_000_000)
            guard !Task.isCancelled else { return }
            await session.refreshPreview()
        }
        .onDisappear { session.cleanUp() }
    }

    // MARK: Library

    /// The library grid (the system picker, inline: no Photos permission
    /// needed, and it only hands over what the user picks).
    private var library: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Pick a photo or video. Looks apply to a copy; your original stays as it is.")
                .font(Theme.label(11))
                .foregroundStyle(Theme.textDim)
                .padding(.horizontal, 16)
                .padding(.top, 10)
            PhotosPicker(selection: $pickerItem, matching: .any(of: [.images, .videos])) {
                Text("Choose")
            }
            .photosPickerStyle(.inline)
            .photosPickerDisabledCapabilities([.selectionActions, .stagingArea])
            .photosPickerAccessoryVisibility(.hidden, edges: .bottom)
            .accessibilityIdentifier("libraryPicker")
        }
    }

    // MARK: Canvas

    @ViewBuilder private var canvas: some View {
        ZStack(alignment: .topLeading) {
            if let player = session.player {
                VideoPlayer(player: player)
                    .accessibilityIdentifier("videoPreview")
            } else if let preview = session.preview {
                CompareCanvas(processed: preview,
                              original: comparing ? session.originalPreview : nil,
                              split: $split)
            } else {
                ProgressView().tint(Theme.amber)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack(spacing: 8) {
                // Dark backing keeps it readable over bright pictures.
                Text(session.look.name)
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.amber)
                    .kerning(1)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(Capsule().fill(.black.opacity(0.55)))
                if session.isVideo {
                    Text("VIDEO").font(Theme.label(10)).foregroundStyle(Theme.textDim)
                }
                Spacer()
                if !session.isVideo, session.preview != nil {
                    Button(comparing ? "DONE" : "COMPARE") {
                        withAnimation(.snappy(duration: 0.2)) { comparing.toggle() }
                    }
                    .font(Theme.label(10))
                    .foregroundStyle(comparing ? .black : Theme.amber)
                    .buttonStyle(TargetButtonStyle(fill: comparing ? Theme.amber : .black.opacity(0.6),
                                                   capsule: true, horizontalPadding: 10, verticalPadding: 6))
                    .accessibilityHint("Shows the original beside the edited picture")
                }
            }
            .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    // MARK: Controls

    private var controls: some View {
        VStack(spacing: 12) {
            segmented(Tab.allCases.map(\.rawValue), selected: tab.rawValue) { tab = Tab(rawValue: $0)! }
            ScrollView(.vertical, showsIndicators: false) {
                switch tab {
                case .looks: looksPanel
                case .adjust: adjustPanel
                case .crop: cropPanel
                }
            }
        }
        .padding(.vertical, 10)
        .frame(maxHeight: 300)
        .background(Theme.surface)
    }

    private var looksPanel: some View {
        VStack(spacing: 12) {
            segmented(LookCategory.allCases.map(\.rawValue), selected: session.category.rawValue) {
                session.category = LookCategory(rawValue: $0)!
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Look.all.filter { $0.category == session.category }) { candidate in
                        LookChipButton(look: candidate, selected: session.look == candidate) {
                            session.look = candidate
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            if session.look.id != "off" {
                labeled("INTENSITY") {
                    DetentDial(values: stride(from: CGFloat(0.2), through: 1.0, by: 0.05).map { $0 },
                               selection: $session.intensity,
                               format: { "\(Int(($0 * 100).rounded()))%" })
                }
            }
            if !session.isVideo {
                Toggle(isOn: $session.stampOn) {
                    Text("DATE STAMP")
                        .font(Theme.label(10)).foregroundStyle(Theme.textDim).kerning(1.5)
                }
                .tint(Theme.amber)
                .padding(.horizontal, 16)
            }
        }
    }

    enum AdjustmentKind: String, CaseIterable {
        case exposure = "EXP", contrast = "CON", saturation = "SAT", warmth = "WARM", grain = "GRAIN"
    }

    private var adjustPanel: some View {
        VStack(spacing: 12) {
            HStack(spacing: 6) {
                ForEach(AdjustmentKind.allCases, id: \.self) { kind in
                    Button { adjustment = kind } label: {
                        Text(kind.rawValue).frame(maxWidth: .infinity)
                    }
                    .font(Theme.label(10))
                    .foregroundStyle(adjustment == kind ? .black : (isAdjusted(kind) ? Theme.amber : .white))
                    .buttonStyle(TargetButtonStyle(fill: adjustment == kind ? Theme.amber : Theme.chip,
                                                   horizontalPadding: 4, verticalPadding: 11))
                }
            }
            .padding(.horizontal, 16)
            HStack(spacing: 10) {
                adjustmentDial
                Button("RESET") { resetAdjustment() }
                    .font(Theme.label(10))
                    .foregroundStyle(isAdjusted(adjustment) ? Theme.amber : Theme.textDim)
                    .buttonStyle(TargetButtonStyle(fill: Theme.chip, horizontalPadding: 10, verticalPadding: 14))
            }
            .padding(.horizontal, 16)
        }
    }

    @ViewBuilder private var adjustmentDial: some View {
        switch adjustment {
        case .exposure:
            DetentDial(values: stride(from: CGFloat(-2), through: 2, by: 0.1).map { $0 },
                       selection: $session.adjustments.exposure,
                       format: { String(format: "%+.1f EV", $0) })
        case .contrast:
            DetentDial(values: stride(from: CGFloat(0.5), through: 1.5, by: 0.05).map { $0 },
                       selection: $session.adjustments.contrast,
                       format: { String(format: "%+d", Int((($0 - 1) * 100).rounded())) })
        case .saturation:
            DetentDial(values: stride(from: CGFloat(0), through: 2, by: 0.05).map { $0 },
                       selection: $session.adjustments.saturation,
                       format: { String(format: "%+d", Int((($0 - 1) * 100).rounded())) })
        case .warmth:
            DetentDial(values: stride(from: CGFloat(-1), through: 1, by: 0.05).map { $0 },
                       selection: $session.adjustments.warmth,
                       format: { String(format: "%+d", Int(($0 * 100).rounded())) },
                       endLabels: ("COOL", "WARM"))
        case .grain:
            DetentDial(values: stride(from: CGFloat(0), through: 1, by: 0.05).map { $0 },
                       selection: $session.adjustments.grain,
                       format: { "\(Int(($0 * 100).rounded()))" })
        }
    }

    private func isAdjusted(_ kind: AdjustmentKind) -> Bool {
        let a = session.adjustments, neutral = Adjustments()
        switch kind {
        case .exposure: return a.exposure != neutral.exposure
        case .contrast: return a.contrast != neutral.contrast
        case .saturation: return a.saturation != neutral.saturation
        case .warmth: return a.warmth != neutral.warmth
        case .grain: return a.grain != neutral.grain
        }
    }

    private func resetAdjustment() {
        let neutral = Adjustments()
        switch adjustment {
        case .exposure: session.adjustments.exposure = neutral.exposure
        case .contrast: session.adjustments.contrast = neutral.contrast
        case .saturation: session.adjustments.saturation = neutral.saturation
        case .warmth: session.adjustments.warmth = neutral.warmth
        case .grain: session.adjustments.grain = neutral.grain
        }
    }

    private var cropPanel: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(CropAspect.allCases) { aspect in
                    let selected = session.adjustments.crop == aspect
                    Button(aspect.rawValue) { session.adjustments.crop = aspect }
                        .font(Theme.label(11))
                        .foregroundStyle(selected ? .black : .white)
                        .buttonStyle(TargetButtonStyle(fill: selected ? Theme.amber : Theme.chip, capsule: true,
                                                       horizontalPadding: 14, verticalPadding: 12))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: Pieces

    private func segmented(_ options: [String], selected: String, select: @escaping (String) -> Void) -> some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                Button(option) { select(option) }
                    .font(Theme.label(10))
                    .foregroundStyle(option == selected ? .black : Theme.textDim)
                    .buttonStyle(TargetButtonStyle(fill: option == selected ? Theme.amber : .clear,
                                                   cornerRadius: 6, horizontalPadding: 14, verticalPadding: 7))
                    .accessibilityAddTraits(option == selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.chip))
    }

    private func labeled<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(Theme.label(9)).foregroundStyle(Theme.textDim).kerning(1.5)
            content()
        }
        .padding(.horizontal, 16)
    }

    private var topBar: some View {
        HStack(spacing: 14) {
            Button {
                // From an open picture, back goes to the library; from the
                // library, back closes edit mode.
                if session.hasSource { session.clearSource() } else { dismiss() }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(session.hasSource ? "Back to library" : "Close edit mode")
            Spacer()
            Text("EDIT")
                .font(Theme.label(12)).foregroundStyle(Theme.amber).kerning(2)
            Spacer()
            if session.hasSource {
                Button { showPicker = true } label: {
                    Image(systemName: "plus.rectangle.on.rectangle")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.textDim)
                        .frame(width: 36, height: 44)
                }
                .accessibilityLabel("Pick another photo or video")
                if let shared = session.sharedFile {
                    ShareLink(item: shared) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.amber)
                            .frame(width: 36, height: 44)
                    }
                    .accessibilityLabel("Share")
                }
                Button("EXPORT") { session.export() }
                    .font(Theme.label(11))
                    .foregroundStyle(Theme.amber)
                    .buttonStyle(TargetButtonStyle(horizontalPadding: 6))
                    .disabled(session.isExporting)
            } else {
                Color.clear.frame(width: 44, height: 44)
            }
        }
        .padding(.horizontal, 10)
        .background(Theme.surface)
    }

    private var exportingOverlay: some View {
        VStack(spacing: 12) {
            if let progress = session.exportProgress {
                ProgressView(value: progress)
                    .tint(Theme.amber)
                    .frame(width: 180)
                Text("EXPORTING \(Int(progress * 100))%")
                    .font(Theme.label(10)).foregroundStyle(Theme.textDim).kerning(1.5)
                Button("CANCEL") { session.cancelExport() }
                    .font(Theme.label(11))
                    .foregroundStyle(Theme.amber)
                    .buttonStyle(TargetButtonStyle())
            } else {
                ProgressView().tint(Theme.amber)
                Text("EXPORTING")
                    .font(Theme.label(10)).foregroundStyle(Theme.textDim).kerning(1.5)
            }
        }
        .padding(28)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.surface))
        .accessibilityElement(children: .combine)
    }

    private var loadingOverlay: some View {
        VStack(spacing: 10) {
            ProgressView().tint(Theme.amber)
            Text("OPENING")
                .font(Theme.label(10)).foregroundStyle(Theme.textDim).kerning(1.5)
        }
        .padding(24)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.surface))
    }
}

/// The edited picture with an optional before/after divider: drag it to
/// reveal the original on the left.
struct CompareCanvas: View {
    let processed: UIImage
    /// Present while comparing.
    let original: UIImage?
    @Binding var split: CGFloat

    var body: some View {
        GeometryReader { geo in
            let rect = FrameGeometry.fit(aspect: processed.size.width / max(processed.size.height, 1),
                                         in: geo.size)
            ZStack(alignment: .topLeading) {
                Image(uiImage: processed)
                    .resizable()
                    .frame(width: rect.width, height: rect.height)
                if let original {
                    Image(uiImage: original)
                        .resizable()
                        .frame(width: rect.width, height: rect.height)
                        .mask(alignment: .leading) {
                            Rectangle().frame(width: rect.width * split)
                        }
                    divider(height: rect.height)
                        .position(x: rect.width * split, y: rect.height / 2)
                    // Bottom-left, clear of the look name at the top.
                    Text("BEFORE")
                        .font(Theme.label(9)).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(Capsule().fill(.black.opacity(0.55)))
                        .padding(8)
                        .frame(width: rect.width, height: rect.height, alignment: .bottomLeading)
                }
            }
            .frame(width: rect.width, height: rect.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard original != nil else { return }
                        split = min(max(value.location.x / rect.width, 0), 1)
                    }
            )
            .position(x: rect.midX, y: rect.midY)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(original == nil ? "Edited picture" : "Before and after comparison")
        .accessibilityValue(original == nil ? "" : "\(Int(split * 100)) percent original")
        .accessibilityAdjustableAction { direction in
            guard original != nil else { return }
            split = min(max(split + (direction == .increment ? 0.1 : -0.1), 0), 1)
        }
    }

    private func divider(height: CGFloat) -> some View {
        ZStack {
            Rectangle().fill(.white).frame(width: 2, height: height)
            Circle().fill(.white).frame(width: 28, height: 28)
            Image(systemName: "arrow.left.and.right")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.black)
        }
    }
}
