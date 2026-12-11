import SwiftUI
import PhotosUI
import AVFoundation
import ImageIO

/// The editor's state and work: loading a photo or video, rendering the
/// preview off the main thread, live video playback with the recipe applied,
/// export with progress and cancel, and cleaning up temporary files.
@MainActor
final class EditSession: ObservableObject {

    /// A picked or just-shot photo, with what's needed to keep its identity
    /// on export: camera metadata and the date it was taken.
    struct PhotoSource {
        let image: CIImage              // upright
        let metadata: [String: Any]     // orientation reset to "up"
        let takenAt: Date?
    }

    enum Source {
        case photo(PhotoSource)
        case video(URL)
    }

    // MARK: Published state

    @Published private(set) var source: Source?
    @Published private(set) var isLoading = false
    @Published var look: Look = Look.all[1]
    @Published var intensity: CGFloat = 1
    @Published var category: LookCategory = .daylight
    @Published var stampOn = false
    @Published var adjustments = Adjustments()

    /// Downscaled renders for the canvas: with the recipe, and crop only
    /// (for the before/after comparison).
    @Published private(set) var preview: UIImage?
    @Published private(set) var originalPreview: UIImage?

    /// Video playback with the recipe applied live.
    @Published private(set) var player: AVPlayer?

    @Published private(set) var isExporting = false
    /// 0...1 while a video exports; nil for photos (they finish quickly).
    @Published private(set) var exportProgress: Double?
    /// The last exported file, offered through Share.
    @Published private(set) var sharedFile: URL?
    @Published private(set) var notice: Notice?

    private let engine = LookEngine()
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var loadToken = 0
    private var exportTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var tempFiles: Set<URL> = []
    private var playerLooper: NSObjectProtocol?

    /// Opening from the camera's EDIT thumb starts on the last shot. That
    /// shot already has its look baked in, so the editor starts on CLEAN
    /// instead of stacking a second look on top.
    init(initialJPEG: Data? = nil) {
        Self.sweepTemporaryFiles()
        if let data = initialJPEG, let photo = Self.photoSource(from: data) {
            source = .photo(photo)
            look = Look.all[0]
        }
    }

    var hasSource: Bool { source != nil }

    var isVideo: Bool {
        if case .video = source { return true }
        return false
    }

    /// The recipe as currently set. Photos get the date stamp when it is on.
    func recipe() -> EditRecipe {
        var stamp: String?
        if stampOn, case .photo(let photo) = source {
            // The date the photo was taken, like a camera that stamped it then.
            stamp = LookEngine.dateStampString(for: photo.takenAt ?? Date())
        }
        return EditRecipe(look: look.scaled(by: intensity), adjustments: adjustments, dateStamp: stamp)
    }

    /// A key that changes whenever the preview needs re-rendering.
    var renderKey: String {
        let a = adjustments
        return "\(loadToken)|\(look.id)|\(intensity)|\(stampOn)|\(a.exposure)|\(a.contrast)|\(a.saturation)|\(a.warmth)|\(a.grain)|\(a.crop.rawValue)"
    }

    // MARK: Loading

    func load(_ item: PhotosPickerItem) async {
        loadToken += 1
        let token = loadToken
        isLoading = true
        defer { if token == loadToken { isLoading = false } }
        clearSource()

        let isMovie = item.supportedContentTypes.contains { $0.conforms(to: .movie) }
        do {
            if isMovie {
                guard let movie = try await item.loadTransferable(type: EditMovie.self) else {
                    throw LoadError.unreadable
                }
                guard token == loadToken else { try? FileManager.default.removeItem(at: movie.url); return }
                tempFiles.insert(movie.url)
                source = .video(movie.url)
                look = Look.all[1]
            } else {
                guard let data = try await item.loadTransferable(type: Data.self),
                      let photo = Self.photoSource(from: data) else {
                    throw LoadError.unreadable
                }
                guard token == loadToken else { return }
                source = .photo(photo)
                look = Look.all[1]
            }
        } catch {
            guard token == loadToken else { return }
            post(Notice(message: "Couldn't open this item. If it's in iCloud, check your connection and try again.",
                        isError: true))
        }
    }

    enum LoadError: Error { case unreadable }

    /// Back to the library grid.
    func clearSource() {
        player?.pause()
        player = nil
        if let playerLooper { NotificationCenter.default.removeObserver(playerLooper) }
        playerLooper = nil
        if case .video(let url) = source {
            try? FileManager.default.removeItem(at: url)
            tempFiles.remove(url)
        }
        source = nil
        preview = nil
        originalPreview = nil
        adjustments = Adjustments()
        removeSharedFile()
    }

    /// Reads an image's pixels (upright) plus its metadata and capture date.
    static func photoSource(from data: Data) -> PhotoSource? {
        guard let image = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return nil }
        var metadata: [String: Any] = [:]
        if let src = CGImageSourceCreateWithData(data as CFData, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] {
            metadata = props
        }
        // The orientation is baked into the pixels now, and the size will
        // change with crops; drop the keys that would contradict the result.
        metadata[String(kCGImagePropertyOrientation)] = 1
        metadata.removeValue(forKey: String(kCGImagePropertyPixelWidth))
        metadata.removeValue(forKey: String(kCGImagePropertyPixelHeight))
        if var tiff = metadata[String(kCGImagePropertyTIFFDictionary)] as? [String: Any] {
            tiff[String(kCGImagePropertyTIFFOrientation)] = 1
            metadata[String(kCGImagePropertyTIFFDictionary)] = tiff
        }
        var takenAt: Date?
        if var exif = metadata[String(kCGImagePropertyExifDictionary)] as? [String: Any] {
            if let original = exif[String(kCGImagePropertyExifDateTimeOriginal)] as? String {
                takenAt = exifDateFormatter.date(from: original)
            }
            exif.removeValue(forKey: String(kCGImagePropertyExifPixelXDimension))
            exif.removeValue(forKey: String(kCGImagePropertyExifPixelYDimension))
            metadata[String(kCGImagePropertyExifDictionary)] = exif
        }
        return PhotoSource(image: image, metadata: metadata, takenAt: takenAt)
    }

    private static let exifDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter
    }()

    // MARK: Preview

    /// Renders the photo preview off the main thread, or refreshes the live
    /// video composition. Called whenever `renderKey` changes.
    func refreshPreview() async {
        switch source {
        case .photo(let photo):
            let recipe = recipe(), engine = engine, context = context
            let crop = EditRecipe(look: Look.all[0], adjustments: Adjustments(crop: adjustments.crop))
            let rendered = await Task.detached(priority: .userInitiated) {
                (Self.renderPreview(photo.image, recipe: recipe, engine: engine, context: context),
                 Self.renderPreview(photo.image, recipe: crop, engine: engine, context: context))
            }.value
            preview = rendered.0
            originalPreview = rendered.1
        case .video(let url):
            await refreshVideo(url: url)
        case nil:
            break
        }
    }

    nonisolated private static func renderPreview(_ base: CIImage, recipe: EditRecipe,
                                                  engine: LookEngine, context: CIContext) -> UIImage? {
        // Downscaled for interactive speed; export renders full-res.
        let maxDim = max(base.extent.width, base.extent.height)
        let scale = min(1, 1600 / maxDim)
        let small = base.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let out = recipe.apply(to: small, engine: engine)
        guard let cg = context.createCGImage(out, from: out.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    private func refreshVideo(url: URL) async {
        let asset = AVURLAsset(url: url)
        guard let composition = try? await VideoExporter.composition(for: asset, recipe: recipe()),
              case .video(let current) = source, current == url else { return }
        if let item = player?.currentItem {
            item.videoComposition = composition
        } else {
            let item = AVPlayerItem(asset: asset)
            item.videoComposition = composition
            let player = AVPlayer(playerItem: item)
            player.actionAtItemEnd = .none
            playerLooper = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak player] _ in
                player?.seek(to: .zero)
                player?.play()
            }
            self.player = player
            player.play()
        }
    }

    // MARK: Export

    func export() {
        guard !isExporting, let source else { return }
        isExporting = true
        exportProgress = isVideo ? 0 : nil
        removeSharedFile()
        let recipe = recipe(), engine = engine, context = context
        // A locked screen would send the app to the background and stop the
        // export partway; keep it awake until the export ends.
        UIApplication.shared.isIdleTimerDisabled = true
        exportTask = Task {
            defer {
                isExporting = false
                exportProgress = nil
                UIApplication.shared.isIdleTimerDisabled = false
            }
            guard await PhotoSaver.requestAccess() else {
                post(.photosDenied)
                return
            }
            do {
                let outcome: PhotoSaver.Outcome
                switch source {
                case .photo(let photo):
                    // Full-resolution render off the main thread: no frozen screen.
                    let jpeg = try await Task.detached(priority: .userInitiated) {
                        let rendered = recipe.apply(to: photo.image, engine: engine)
                            .settingProperties(photo.metadata)
                        guard let data = context.jpegRepresentation(
                            of: rendered, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.92])
                        else { throw VideoExporter.ExportError.exportFailed("the photo could not be rendered.") }
                        return data
                    }.value
                    outcome = await PhotoSaver.savePhoto(jpeg)
                    if outcome == .saved { keepForSharing(jpeg) }
                case .video(let url):
                    let outURL = try await VideoExporter.export(url: url, recipe: recipe) { [weak self] value in
                        self?.exportProgress = value
                    }
                    outcome = await PhotoSaver.saveVideo(at: outURL, removeAfterwards: false)
                    if outcome == .saved {
                        tempFiles.insert(outURL)
                        sharedFile = outURL
                    } else {
                        try? FileManager.default.removeItem(at: outURL)
                    }
                }
                post(.forOutcome(outcome, savedMessage: "Saved a copy to Photos"))
            } catch is CancellationError {
                post(Notice(message: "Export cancelled."))
            } catch {
                post(.saveFailed(error.localizedDescription))
            }
        }
    }

    func cancelExport() {
        exportTask?.cancel()
    }

    private func keepForSharing(_ jpeg: Data) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("digicam-share-\(UUID().uuidString).jpg")
        guard (try? jpeg.write(to: url)) != nil else { return }
        tempFiles.insert(url)
        sharedFile = url
    }

    private func removeSharedFile() {
        if let sharedFile {
            try? FileManager.default.removeItem(at: sharedFile)
            tempFiles.remove(sharedFile)
        }
        sharedFile = nil
    }

    // MARK: Notices and cleanup

    func post(_ notice: Notice) {
        noticeTask?.cancel()
        self.notice = notice
        noticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(notice.duration * 1_000_000_000))
            guard !Task.isCancelled, self?.notice?.id == notice.id else { return }
            self?.notice = nil
        }
    }

    /// Removes everything this session wrote to temporary storage.
    func cleanUp() {
        exportTask?.cancel()
        player?.pause()
        if let playerLooper { NotificationCenter.default.removeObserver(playerLooper) }
        for url in tempFiles { try? FileManager.default.removeItem(at: url) }
        tempFiles.removeAll()
    }

    /// Imports, exports and share files left behind by an earlier session
    /// that ended abruptly. Camera recordings use a different prefix and are
    /// never touched.
    private static func sweepTemporaryFiles() {
        let tmp = FileManager.default.temporaryDirectory
        let prefixes = ["digicam-import-", "digicam-edit-", "digicam-share-"]
        let files = (try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? []
        for file in files where prefixes.contains(where: file.lastPathComponent.hasPrefix) {
            try? FileManager.default.removeItem(at: file)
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
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let copy = FileManager.default.temporaryDirectory
                .appendingPathComponent("digicam-import-\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: copy)
            return EditMovie(url: copy)
        }
    }
}
