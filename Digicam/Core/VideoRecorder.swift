import AVFoundation
import CoreImage

/// Writes filtered camera frames plus microphone audio to an H.264 .mov file.
/// Video frames arrive on the camera's video queue (already rendered), audio
/// on the audio queue; a lock guards the writer state. The recorded file
/// shows exactly what the viewfinder showed — the look is baked in.
final class VideoRecorder {

    let url: URL
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let lock = NSLock()
    private var sessionStarted = false
    private var finished = false
    private var firstVideoTime = CMTime.invalid
    private var lastVideoTime = CMTime.invalid

    /// Length of the clip so far, from the recorded frame timestamps (not a
    /// wall clock), so the on-screen timecode matches the file.
    var duration: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        guard firstVideoTime.isValid, lastVideoTime.isValid else { return 0 }
        return (lastVideoTime - firstVideoTime).seconds
    }

    init(videoSize: CGSize) throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("digicam-\(UUID().uuidString).mov")
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)

        let width = Int(videoSize.width.rounded())
        let height = Int(videoSize.height.rounded())
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                // Grain needs bits: ~10 Mbps at 1080p30 instead of the
                // encoder's default, which smears film grain into blocks.
                AVVideoAverageBitRateKey: max(width * height * 5, 2_000_000),
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ] as [String: Any],
        ])
        videoInput.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ])

        audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 96_000,
        ])
        audioInput.expectsMediaDataInRealTime = true

        if writer.canAdd(videoInput) { writer.add(videoInput) }
        if writer.canAdd(audioInput) { writer.add(audioInput) }
        guard writer.startWriting() else {
            throw writer.error ?? NSError(domain: "Digicam", code: 1)
        }
    }

    /// Camera video queue. Takes the already-rendered BGRA frame the
    /// viewfinder shows. The first frame starts the writer's timeline.
    func appendVideo(_ buffer: CVPixelBuffer, at time: CMTime) {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }
        if !sessionStarted {
            writer.startSession(atSourceTime: time)
            sessionStarted = true
            firstVideoTime = time
        }
        guard videoInput.isReadyForMoreMediaData else { return }
        if adaptor.append(buffer, withPresentationTime: time) {
            lastVideoTime = time
        }
    }

    /// Camera audio queue. Audio before the first video frame is dropped so
    /// the tracks stay aligned.
    func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard !finished, sessionStarted, audioInput.isReadyForMoreMediaData else { return }
        audioInput.append(sampleBuffer)
    }

    /// Flips the finished flag under the lock; returns whether a session had
    /// started. Split out because NSLock cannot be held across await.
    private func beginFinish() -> Bool? {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return nil }
        finished = true
        return sessionStarted
    }

    /// Returns the finished file URL, or nil if nothing was written.
    func finish() async -> URL? {
        guard let started = beginFinish() else { return nil }
        guard started else {
            writer.cancelWriting()
            return nil
        }
        videoInput.markAsFinished()
        audioInput.markAsFinished()
        await writer.finishWriting()
        return writer.status == .completed ? url : nil
    }
}
