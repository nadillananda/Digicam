import SwiftUI

/// A short message shown at the top of the screen: capture saved, capture
/// not saved and why, camera not ready. Failures can carry an action.
struct Notice: Identifiable, Equatable {
    enum Action: Equatable {
        case openSettings
    }

    let id = UUID()
    let message: String
    var action: Action?
    var isError = false

    /// How long the notice stays up. Errors with an action stay longer so the
    /// user has time to tap it.
    var duration: TimeInterval {
        if action != nil { return 5 }
        return isError ? 3.5 : 1.6
    }

    static let photosDenied = Notice(
        message: "Not saved: Photos access is off.",
        action: .openSettings, isError: true)

    static func saveFailed(_ reason: String) -> Notice {
        Notice(message: "Not saved: \(reason)", isError: true)
    }
}

extension Notice {
    /// The notice to show for a save outcome.
    static func forOutcome(_ outcome: PhotoSaver.Outcome, savedMessage: String) -> Notice {
        switch outcome {
        case .saved: return Notice(message: savedMessage)
        case .denied: return .photosDenied
        case .failed(let reason): return .saveFailed(reason)
        }
    }
}

struct NoticeView: View {
    let notice: Notice

    var body: some View {
        HStack(spacing: 10) {
            Text(notice.message)
                .font(Theme.label(11))
                .foregroundStyle(notice.isError ? .white : .black)
                .multilineTextAlignment(.leading)
            if notice.action == .openSettings {
                Button("SETTINGS") { openSettings() }
                    .font(Theme.label(11))
                    .foregroundStyle(Theme.amber)
                    .buttonStyle(TargetButtonStyle(horizontalPadding: 4, verticalPadding: 0))
                    .accessibilityHint("Opens Digicam's settings")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(
            Capsule().fill(notice.isError ? Color(white: 0.16) : Theme.amber)
        )
        .overlay(
            Capsule().stroke(notice.isError ? Theme.amber.opacity(0.6) : .clear, lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("notice")
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}
