import SwiftUI

/// The last photo, full screen, as it was saved: close, share, or open it
/// in the editor. Swipe down to close.
struct LastShotView: View {
    let jpeg: Data
    let onEdit: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var shareFile: URL?
    @GestureState private var drag: CGFloat = 0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .offset(y: max(drag, 0))
                    .accessibilityLabel("Last shot")
            } else {
                ProgressView().tint(Theme.amber)
            }
            VStack {
                HStack(spacing: 14) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Close")
                    Spacer()
                    if let shareFile {
                        ShareLink(item: shareFile) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 15))
                                .foregroundStyle(Theme.amber)
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Share")
                    }
                    Button("EDIT", action: onEdit)
                        .font(Theme.label(12))
                        .foregroundStyle(Theme.amber)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .padding(.horizontal, 10)
                .background(Theme.surface.opacity(0.85))
                Spacer()
            }
        }
        .statusBarHidden()
        .gesture(
            DragGesture(minimumDistance: 20)
                .updating($drag) { value, state, _ in state = value.translation.height }
                .onEnded { value in if value.translation.height > 100 { dismiss() } }
        )
        .task {
            // Decode a screen-sized version off the main thread.
            image = await Task.detached(priority: .userInitiated) {
                UIImage(data: jpeg)?.preparingThumbnail(of: CGSize(width: 2400, height: 2400))
            }.value
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("digicam-share-\(UUID().uuidString).jpg")
            if (try? jpeg.write(to: url)) != nil { shareFile = url }
        }
        .onDisappear {
            if let shareFile { try? FileManager.default.removeItem(at: shareFile) }
        }
    }
}
