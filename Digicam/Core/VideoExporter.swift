import AVFoundation
import CoreImage

/// Re-renders a video through an edit recipe and exports a new file. Uses
/// AVFoundation's Core Image composition hook, so the exact same LookEngine
/// recipes used live in the camera apply to imported footage.
enum VideoExporter {

    enum ExportError: LocalizedError {
        case noVideoTrack
        case exportFailed(String)

        var errorDescription: String? {
            switch self {
            case .noVideoTrack: return "the file has no video."
            case .exportFailed(let reason): return reason
            }
        }
    }

    /// A composition that renders every frame through `recipe`, for live
    /// playback in the editor and for export. Crop changes the frame size,
    /// so the render size follows the recipe.
    static func composition(for asset: AVAsset, recipe: EditRecipe) async throws -> AVVideoComposition {
        let engine = LookEngine()
        let composition = try await AVMutableVideoComposition.videoComposition(
            with: asset,
            applyingCIFiltersWithHandler: { request in
                let output = recipe.apply(to: request.sourceImage, engine: engine,
                                          grainOffset: CGPoint(x: .random(in: 0..<512), y: .random(in: 0..<512)))
                request.finish(with: output, context: nil)
            })
        let full = CGRect(origin: .zero, size: composition.renderSize)
        composition.renderSize = recipe.adjustments.crop.rect(in: full).size
        return composition
    }

    /// Exports to a temporary file and returns its URL; the caller saves it
    /// and removes the file. Cancelling the calling task cancels the export.
    static func export(url: URL, recipe: EditRecipe,
                       progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        let asset = AVURLAsset(url: url)
        guard try await !asset.loadTracks(withMediaType: .video).isEmpty else {
            throw ExportError.noVideoTrack
        }
        let composition = try await composition(for: asset, recipe: recipe)

        guard let session = AVAssetExportSession(asset: asset,
                                                 presetName: AVAssetExportPresetHighestQuality) else {
            throw ExportError.exportFailed("this video can't be exported.")
        }
        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("digicam-edit-\(UUID().uuidString).mov")
        session.videoComposition = composition
        session.outputURL = outURL
        session.outputFileType = .mov
        // Keep the original's date, location and other metadata.
        session.metadata = try await asset.load(.metadata)

        let box = SessionBox(session)
        return try await withTaskCancellationHandler {
            let poll = Task { @MainActor in
                while !Task.isCancelled {
                    progress(Double(box.session.progress))
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
            }
            defer { poll.cancel() }
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                box.session.exportAsynchronously {
                    switch box.session.status {
                    case .completed:
                        cont.resume()
                    case .cancelled:
                        cont.resume(throwing: CancellationError())
                    default:
                        cont.resume(throwing: ExportError.exportFailed(
                            box.session.error?.localizedDescription ?? "the export did not finish."))
                    }
                }
            }
            return outURL
        } onCancel: {
            box.session.cancelExport()
        }
    }

    /// Lets the export session cross into the cancellation handler and the
    /// progress poller; AVAssetExportSession is safe to read from any thread.
    private final class SessionBox: @unchecked Sendable {
        let session: AVAssetExportSession
        init(_ session: AVAssetExportSession) { self.session = session }
    }
}
