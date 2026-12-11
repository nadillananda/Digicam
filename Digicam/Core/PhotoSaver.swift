import Photos

/// Saves photos and videos to the photo library and reports the outcome, so a
/// capture is never silently lost. Asks for add-only access the first time it
/// is needed, before the shot rather than in the middle of processing.
enum PhotoSaver {

    enum Outcome: Equatable {
        case saved
        case denied
        case failed(String)
    }

    /// True once the user has granted add-only access (or limited access).
    static var hasAccess: Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        return status == .authorized || status == .limited
    }

    /// Returns whether saving is allowed, asking the user if they have not
    /// decided yet.
    static func requestAccess() async -> Bool {
        switch PHPhotoLibrary.authorizationStatus(for: .addOnly) {
        case .authorized, .limited:
            return true
        case .notDetermined:
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            return status == .authorized || status == .limited
        default:
            return false
        }
    }

    static func savePhoto(_ jpeg: Data) async -> Outcome {
        guard await requestAccess() else { return .denied }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: jpeg, options: nil)
            }
            return .saved
        } catch {
            return outcome(for: error)
        }
    }

    /// Saves the video file. By default the file is then deleted from
    /// temporary storage; the editor keeps it for sharing.
    static func saveVideo(at url: URL, removeAfterwards: Bool = true) async -> Outcome {
        defer { if removeAfterwards { try? FileManager.default.removeItem(at: url) } }
        guard await requestAccess() else { return .denied }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: nil)
            }
            return .saved
        } catch {
            return outcome(for: error)
        }
    }

    private static func outcome(for error: Error) -> Outcome {
        if let photosError = error as? PHPhotosError,
           photosError.code == .accessUserDenied || photosError.code == .accessRestricted {
            return .denied
        }
        return .failed(error.localizedDescription)
    }
}
