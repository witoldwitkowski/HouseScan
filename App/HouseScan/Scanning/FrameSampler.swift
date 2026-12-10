import Foundation
import CoreImage
import UIKit
#if canImport(RoomPlan)
import ARKit
#endif

/// Keeps a few photographs from a scan, for naming the room afterwards.
///
/// Frames are taken from the AR session that RoomPlan is already running, so scanning costs
/// nothing extra and the user is not asked to stop and take pictures. They are spread across
/// the scan rather than taken together, because four views of one wall say less about a room
/// than four views of four walls.
///
/// Everything here is sized for what it is for. The images go to a vision model priced by
/// the pixel and are never shown at full size, so they are reduced hard: a model can tell a
/// kitchen from a bedroom at 768 points across, and anything beyond that is money.
@MainActor
final class FrameSampler {
    /// How many frames to keep. Four covers a room's corners without the cost of a gallery.
    static let maximumFrames = 4
    /// Longest edge, in pixels. Vision models tile images; this sits inside one tile for
    /// most of them, which is the difference between a tenth of a cent and several cents.
    static let longestEdge: CGFloat = 768
    static let jpegQuality: CGFloat = 0.6
    /// The shortest gap between kept frames. Two frames a second apart show the same wall.
    static let minimumInterval: TimeInterval = 2.5

    private(set) var frames: [Data] = []
    private var lastCapture: Date = .distantPast
    private let context = CIContext(options: [.useSoftwareRenderer: false])

    var isFull: Bool { frames.count >= Self.maximumFrames }

    func reset() {
        frames.removeAll()
        lastCapture = .distantPast
    }

    #if canImport(RoomPlan)
    /// Takes a frame if enough time has passed and there is still room for one.
    ///
    /// Silent about failure on purpose: a dropped frame costs a slightly worse suggestion,
    /// and interrupting a scan to report one would be out of all proportion.
    func consider(_ session: ARSession, orientation: UIDeviceOrientation) {
        guard !isFull, Date().timeIntervalSince(lastCapture) >= Self.minimumInterval,
              let frame = session.currentFrame
        else { return }
        guard let data = jpeg(from: frame.capturedImage, orientation: orientation) else { return }
        frames.append(data)
        lastCapture = Date()
    }

    private func jpeg(from buffer: CVPixelBuffer, orientation: UIDeviceOrientation) -> Data? {
        var image = CIImage(cvPixelBuffer: buffer)

        // The camera buffer arrives in the sensor's own orientation, which is landscape
        // whichever way the phone is held. A sideways photograph of a kitchen is still a
        // kitchen, but it costs the model accuracy for no reason.
        image = image.oriented(Self.exifOrientation(for: orientation))

        let extent = image.extent
        let scale = min(1, Self.longestEdge / max(extent.width, extent.height))
        if scale < 1 {
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }

        guard let cgImage = context.createCGImage(image, from: image.extent) else { return nil }
        return UIImage(cgImage: cgImage).jpegData(compressionQuality: Self.jpegQuality)
    }

    /// Maps the device's orientation onto the EXIF orientation of the rear camera's buffer.
    static func exifOrientation(for orientation: UIDeviceOrientation) -> CGImagePropertyOrientation {
        switch orientation {
        case .landscapeLeft: .up
        case .landscapeRight: .down
        case .portraitUpsideDown: .left
        default: .right   // portrait, face up, face down, unknown
        }
    }
    #endif
}
