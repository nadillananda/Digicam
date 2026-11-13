import SwiftUI
import MetalKit
import CoreImage

/// Metal-backed viewfinder: draws the latest filtered CIImage from the
/// camera's FrameBox, aspect-filled, at display refresh.
struct ViewfinderView: UIViewRepresentable {
    let frames: FrameBox

    func makeCoordinator() -> Renderer { Renderer(frames: frames) }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.device = context.coordinator.device
        view.delegate = context.coordinator
        view.framebufferOnly = false
        view.preferredFramesPerSecond = 30
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {}

    final class Renderer: NSObject, MTKViewDelegate {
        let device = MTLCreateSystemDefaultDevice()!
        private lazy var commandQueue = device.makeCommandQueue()!
        private lazy var ciContext = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
        private let frames: FrameBox

        init(frames: FrameBox) { self.frames = frames }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            guard let image = frames.take(),
                  let drawable = view.currentDrawable,
                  let buffer = commandQueue.makeCommandBuffer()
            else { return }

            let drawableSize = view.drawableSize
            // Aspect-fill the drawable.
            let scale = max(drawableSize.width / image.extent.width,
                            drawableSize.height / image.extent.height)
            let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let origin = CGPoint(
                x: scaled.extent.origin.x - (scaled.extent.width - drawableSize.width) / 2,
                y: scaled.extent.origin.y - (scaled.extent.height - drawableSize.height) / 2)
            let positioned = scaled.transformed(by: CGAffineTransform(
                translationX: -origin.x, y: -origin.y))

            ciContext.render(positioned,
                             to: drawable.texture,
                             commandBuffer: buffer,
                             bounds: CGRect(origin: .zero, size: drawableSize),
                             colorSpace: CGColorSpaceCreateDeviceRGB())
            buffer.present(drawable)
            buffer.commit()
        }
    }
}
