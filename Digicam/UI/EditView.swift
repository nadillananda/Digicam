import SwiftUI
import PhotosUI
import AVFoundation
import Photos

/// Edit mode (the Chromagraph / Dazz synthesis): import a photo or video from
/// the system gallery, apply the same look recipes the camera uses, compare
/// before/after, and export a copy. The original is never touched.
struct EditView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var pickerItem: PhotosPickerItem?
    @State private var sourceImage: CIImage?        // photo path
    @State private var sourceVideoURL: URL?         // video path
    @State private var videoPosterImage: CIImage?   // first frame, for preview
    @State private var sourceToken = 0              // bumps per import, keys the render
    @State private var preview: UIImage?            // cached render for the canvas

    /// Opening from the camera's EDIT thumb starts on the last shot. That
    /// shot already has its look baked in, so the editor starts on CLEAN
    /// instead of stacking a second look on top.
    init(initialJPEG: Data? = nil) {
        if let data = initialJPEG,
           let image = CIImage(data: data, options: [.applyOrientationProperty: true]) {
            _sourceImage = State(initialValue: image)
            _look = State(initialValue: Look.all[0])
        }
    }

    @State private var look: Look = Look.all[1]
    @State private var intensity: CGFloat = 1.0
    @State private var category: LookCategory = .daylight
    @State private var stampOn = false
    @State private var showOriginal = false         // press-and-hold compare
    @State private var isExporting = false
    @State private var exportMessage: String?

    private let engine = LookEngine()
    private let context = CIContext(options: [.cacheIntermediates: false])

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                if sourceImage == nil && sourceVideoURL == nil {
                    importPrompt
                } else {
                    canvas
                    controls
                }
            }
            if isExporting {
                exportingOverlay
            }
        }
        .statusBarHidden()
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task { await load(item) }
        }
        // Render off the main thread whenever an input changes, instead of
        // re-rendering a 1600px image inside every body evaluation.
        .task(id: renderKey) {
            let source = sourceImage ?? videoPosterImage
            let request = (source, look.scaled(by: intensity), showOriginal,
                           (stampOn && sourceVideoURL == nil) ? LookEngine.dateStampString() : nil)
            let engine = engine, context = context
            preview = await Task.detached(priority: .userInitiated) {
                Self.render(request.0, look: request.1, original: request.2,
                            stamp: request.3, engine: engine, context: context)
            }.value
        }
    }

    private var renderKey: String {
        "\(sourceToken)|\(look.id)|\(intensity)|\(showOriginal)|\(stampOn)|\(sourceVideoURL != nil)"
    }

    // MARK: Import

    private var importPrompt: some View {
        VStack {
            Spacer()
            PhotosPicker(selection: $pickerItem, matching: .any(of: [.images, .videos])) {
                VStack(spacing: 12) {
                    Image(systemName: "plus")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(Theme.amber)
                    Text("IMPORT")
                        .font(Theme.label(11)).foregroundStyle(Theme.amber).kerning(1.5)
                    Text("Pick a photo or video from your gallery.\nLooks apply non-destructively; export saves a copy.")
                        .font(Theme.label(9)).foregroundStyle(Theme.textDim)
                        .multilineTextAlignment(.center)
                }
                .frame(width: 240, height: 170)
                .background(
                    RoundedRectangle(cornerRadius: 14)
                        .fill(Theme.chip.opacity(0.5))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(Theme.amber.opacity(0.9), style: StrokeStyle(lineWidth: 1, dash: [6, 5]))
                )
            }
            Spacer()
        }
    }

    private func load(_ item: PhotosPickerItem) async {
        sourceImage = nil; sourceVideoURL = nil; videoPosterImage = nil
        exportMessage = nil
        sourceToken += 1
        if let movie = try? await item.loadTransferable(type: EditMovie.self) {
            sourceVideoURL = movie.url
            videoPosterImage = await Self.firstFrame(of: movie.url)
            return
        }
        if let data = try? await item.loadTransferable(type: Data.self),
           let image = CIImage(data: data, options: [.applyOrientationProperty: true]) {
            sourceImage = image
        }
    }

    static func firstFrame(of url: URL) async -> CIImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        guard let cg = try? await generator.image(at: .zero).image else { return nil }
        return CIImage(cgImage: cg)
    }

    // MARK: Preview canvas

    /// Downscaled for interactive speed; export renders full-res.
    private static func render(_ base: CIImage?, look: Look, original: Bool,
                               stamp: String?, engine: LookEngine, context: CIContext) -> UIImage? {
        guard let base else { return nil }
        let maxDim = max(base.extent.width, base.extent.height)
        let scale = min(1, 1600 / maxDim)
        let small = base.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let out = original ? small : engine.apply(look, to: small, dateStamp: stamp)
        guard let cg = context.createCGImage(out, from: out.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    private var canvas: some View {
        ZStack(alignment: .topLeading) {
            if let preview {
                Image(uiImage: preview)
                    .resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().tint(Theme.amber)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack(spacing: 8) {
                Text(showOriginal ? "BEFORE" : look.name)
                    .font(Theme.label(8))
                    .foregroundStyle(showOriginal ? .white : Theme.amber)
                    .kerning(1)
                if sourceVideoURL != nil {
                    Text("VIDEO")
                        .font(Theme.label(8)).foregroundStyle(Theme.textDim)
                }
            }
            .padding(10)
        }
        .contentShape(Rectangle())
        .onLongPressGesture(minimumDuration: .infinity, pressing: { pressing in
            showOriginal = pressing
        }, perform: {})
    }

    // MARK: Controls

    private var controls: some View {
        VStack(spacing: 14) {
            // Category segmented control
            HStack(spacing: 0) {
                ForEach(LookCategory.allCases, id: \.self) { cat in
                    Button(cat.rawValue) { category = cat }
                        .font(Theme.label(9))
                        .foregroundStyle(category == cat ? .black : Theme.textDim)
                        .padding(.horizontal, 16).padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(category == cat ? Theme.amber : .clear)
                        )
                }
            }
            .padding(3)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.chip))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Look.all.filter { $0.category == category }) { candidate in
                        LookChipButton(look: candidate, selected: look == candidate) {
                            look = candidate
                        }
                    }
                }
                .padding(.horizontal, 16)
            }

            if look.id != "off" {
                DetentDial(
                    values: stride(from: CGFloat(0.2), through: 1.0, by: 0.05).map { $0 },
                    selection: $intensity,
                    format: { "\(Int(($0 * 100).rounded()))%" }
                )
                .padding(.horizontal, 16)
            }

            if sourceVideoURL == nil {
                HStack {
                    Text("DATE STAMP")
                        .font(Theme.label(9)).foregroundStyle(Theme.textDim).kerning(1.5)
                    Spacer()
                    Toggle("", isOn: $stampOn).labelsHidden().tint(Theme.amber)
                }
                .padding(.horizontal, 16)
            }

            if let message = exportMessage {
                Text(message)
                    .font(Theme.label(9)).foregroundStyle(Theme.amber)
            }
        }
        .padding(.vertical, 14)
        .background(Theme.surface)
    }

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
            }
            Spacer()
            Text("EDIT")
                .font(Theme.label(12)).foregroundStyle(Theme.amber).kerning(2)
            Spacer()
            if sourceImage != nil || sourceVideoURL != nil {
                PhotosPicker(selection: $pickerItem, matching: .any(of: [.images, .videos])) {
                    Image(systemName: "plus.rectangle.on.rectangle")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.textDim)
                }
                Button("EXPORT") { Task { await exportCurrent() } }
                    .font(Theme.label(10))
                    .foregroundStyle(Theme.amber)
                    .padding(.leading, 14)
                    .disabled(isExporting)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Theme.surface)
    }

    private var exportingOverlay: some View {
        VStack(spacing: 10) {
            ProgressView().tint(Theme.amber)
            Text("EXPORTING")
                .font(Theme.label(9)).foregroundStyle(Theme.textDim).kerning(1.5)
        }
        .padding(28)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.surface))
    }

    // MARK: Export

    private func exportCurrent() async {
        isExporting = true
        defer { isExporting = false }
        exportMessage = nil
        guard await PhotoSaver.requestAccess() else {
            exportMessage = "Photos access is off. Allow it in Settings → Digicam → Photos."
            return
        }
        do {
            let outcome: PhotoSaver.Outcome
            if let image = sourceImage {
                let stamp = stampOn ? LookEngine.dateStampString() : nil
                let rendered = engine.apply(look.scaled(by: intensity), to: image, dateStamp: stamp)
                guard let jpeg = context.jpegRepresentation(
                    of: rendered,
                    colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                    options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.92]
                ) else { throw VideoExporter.ExportError.exportFailed("render failed") }
                outcome = await PhotoSaver.savePhoto(jpeg)
            } else if let url = sourceVideoURL {
                let outURL = try await VideoExporter.export(url: url, look: look, intensity: intensity)
                outcome = await PhotoSaver.saveVideo(at: outURL)
            } else {
                return
            }
            switch outcome {
            case .saved: exportMessage = "Saved a copy to Photos"
            case .denied: exportMessage = "Photos access is off. Allow it in Settings → Digicam → Photos."
            case .failed(let reason): exportMessage = "Export failed: \(reason)"
            }
        } catch {
            exportMessage = "Export failed: \(error.localizedDescription)"
        }
    }
}

/// PhotosPicker transferable that lands an imported video as a temp file.
struct EditMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let copy = FileManager.default.temporaryDirectory
                .appendingPathComponent("digicam-import-\(UUID().uuidString).mov")
            try FileManager.default.copyItem(at: received.file, to: copy)
            return EditMovie(url: copy)
        }
    }
}
