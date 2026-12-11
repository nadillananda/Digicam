import CoreGraphics

/// Geometry shared by the viewfinder and everything drawn on it, so the
/// preview, grid, date stamp and tap-to-focus all agree on where the picture
/// actually is on screen.
enum FrameGeometry {

    /// The largest rectangle with the given aspect ratio (width / height)
    /// centered inside `container`. The viewfinder shows the whole frame
    /// that will be captured, with black bars, never a crop.
    static func fit(aspect: CGFloat, in container: CGSize) -> CGRect {
        guard aspect > 0, container.width > 0, container.height > 0 else {
            return CGRect(origin: .zero, size: container)
        }
        var size = CGSize(width: container.width, height: container.width / aspect)
        if size.height > container.height {
            size = CGSize(width: container.height * aspect, height: container.height)
        }
        return CGRect(x: (container.width - size.width) / 2,
                      y: (container.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    /// Converts a point on the displayed picture (0...1, top-left origin) to
    /// AVFoundation's point-of-interest space, which is the sensor's native
    /// landscape orientation, unmirrored.
    ///
    /// - Parameters:
    ///   - rotationAngle: the preview connection's `videoRotationAngle`
    ///     (0, 90, 180 or 270), i.e. how far the sensor image was rotated
    ///     clockwise to display it.
    ///   - mirrored: whether the preview is mirrored (front camera).
    static func devicePoint(fromDisplay point: CGPoint, rotationAngle: CGFloat, mirrored: Bool) -> CGPoint {
        let x = mirrored ? 1 - point.x : point.x
        let y = point.y
        switch Int(rotationAngle.rounded()) % 360 {
        case 90: return CGPoint(x: y, y: 1 - x)
        case 180: return CGPoint(x: 1 - x, y: 1 - y)
        case 270: return CGPoint(x: 1 - y, y: x)
        default: return CGPoint(x: x, y: y)
        }
    }
}
