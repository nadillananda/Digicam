import Foundation

/// Free space on the device, as iOS reports it for user-initiated saves.
enum StorageInfo {
    /// Below this, a recording is refused: it would fail within seconds.
    static let minimumForRecording: Int64 = 500_000_000
    /// Below this, the user is warned that storage is getting low.
    static let lowWarning: Int64 = 2_000_000_000

    static var freeBytes: Int64 {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    static var freeGigabytes: Int { Int(freeBytes / 1_000_000_000) }
}
