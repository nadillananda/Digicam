import AVFoundation
import CoreImage

/// Re-renders an imported video through a Look recipe and exports a new file.
/// Uses AVFoundation's Core Image composition hook, so the exact same
/// LookEngine recipes used live in the camera apply to imported footage.
enum VideoExporter {

    enum ExportError: Error {
        case noVideoTrack
        case exportFailed(String)
    }

    /// Returns a temporary URL of the processed video. The caller saves it to
    /// Photos and removes the file.
    static func export(url: URL, look: Look, intensity: CGFloat) async throws -> URL {
        let asset = AVURLAsset(url: url)
        guard try await !asset.loadTracks(withMediaType: .video).isEmpty else {
            throw ExportError.noVideoTrack
        }

        let engine = LookEngine()
        let scaled = look.scaled(by: intensity)
        let composition = try await AVMutableVideoComposition.videoComposition(
            with: asset,
            applyingCIFiltersWithHandler: { request in
                let output = engine.apply(scaled, to: request.sourceImage)
                request.finish(with: output, context: nil)
            })

        guard let session = AVAssetExportSession(asset: asset,
                                                 presetName: AVAssetExportPresetHighestQuality) else {
            throw ExportError.exportFailed("no export session")
        }
        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("digicam-edit-\(UUID().uuidString).mov")
        session.videoComposition = composition
        session.outputURL = outURL
        session.outputFileType = .mov

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            session.exportAsynchronously {
                switch session.status {
                case .completed:
                    cont.resume()
                default:
                    cont.resume(throwing: ExportError.exportFailed(
                        session.error?.localizedDescription ?? "status \(session.status.rawValue)"))
                }
            }
        }
        return outURL
    }
}
