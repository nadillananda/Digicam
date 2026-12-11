import SwiftUI
import UIKit

@main
struct DigicamApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.dark)
        }
    }
}

/// Supplies the allowed interface orientations, so recording can pin the
/// screen to the orientation the clip started in.
final class AppDelegate: NSObject, UIApplicationDelegate {
    static var orientationMask: UIInterfaceOrientationMask = .allButUpsideDown

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Self.orientationMask
    }
}

/// Pins the interface to its current orientation (while recording) and
/// releases it again.
enum OrientationLock {
    @MainActor
    static func lockToCurrent() {
        guard let scene = activeScene else { return }
        switch scene.effectiveGeometry.interfaceOrientation {
        case .landscapeLeft: AppDelegate.orientationMask = .landscapeLeft
        case .landscapeRight: AppDelegate.orientationMask = .landscapeRight
        default: AppDelegate.orientationMask = .portrait
        }
        refresh(scene)
    }

    @MainActor
    static func unlock() {
        AppDelegate.orientationMask = .allButUpsideDown
        if let scene = activeScene { refresh(scene) }
    }

    @MainActor
    private static var activeScene: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
    }

    @MainActor
    private static func refresh(_ scene: UIWindowScene) {
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }
}
