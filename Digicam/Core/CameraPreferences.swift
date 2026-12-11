import Foundation

/// The user's camera choices, remembered between launches: the last look and
/// its intensity, the date stamp, the monitoring tools, and photo or video.
struct CameraPreferences: Codable, Equatable {
    var lookID = "chroma"
    var intensity: Double = 1
    var dateStamp = true
    var histogram = true
    var zebra = false
    var peaking = false
    var videoMode = false

    private static let key = "cameraPreferences.v1"

    static func load(from defaults: UserDefaults = .standard) -> CameraPreferences {
        guard let data = defaults.data(forKey: key),
              let stored = try? JSONDecoder().decode(CameraPreferences.self, from: data)
        else { return CameraPreferences() }
        return stored
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.key)
        }
    }
}
