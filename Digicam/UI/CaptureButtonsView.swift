import SwiftUI
import AVKit

/// Makes the volume buttons (and the Action button where configured) work
/// as a shutter, like the system camera. iOS delivers these presses only
/// to an app with a running capture session. Needs iOS 17.2; earlier
/// versions simply keep the buttons controlling volume.
struct CaptureButtonsView: UIViewRepresentable {
    let action: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = true
        if #available(iOS 17.2, *) {
            let interaction = AVCaptureEventInteraction { [weak coordinator = context.coordinator] event in
                // Fire once per press, when the button goes down.
                if event.phase == .began { coordinator?.action() }
            }
            view.addInteraction(interaction)
        }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.action = action
    }

    final class Coordinator {
        var action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }
    }
}
