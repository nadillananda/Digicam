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
        private var drawnGeneration = -1
        private let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

        init(frames: FrameBox) { self.frames = frames }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            drawnGeneration = -1 // new size: redraw even if the frame is the same
        }

        func draw(in view: MTKView) {
            // Skip the render entirely when no new camera frame has arrived.
            guard let (image, generation) = frames.take(newerThan: drawnGeneration),
                  let drawable = view.currentDrawable,
                  let buffer = commandQueue.makeCommandBuffer()
            else { return }
            drawnGeneration = generation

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
                             colorSpace: srgb) // same color space as saved photos
            buffer.present(drawable)
            buffer.commit()
        }
    }
}
