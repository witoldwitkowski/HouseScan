import Foundation
import CoreImage
import UIKit
import HouseScanCore
#if canImport(RoomPlan)
import ARKit

/// Photographs a room's surfaces while it is being scanned, noting where the camera was.
///
/// Separate from `FrameSampler`, which wants four small upright pictures for a vision model
/// to name the room from. These stay on the device, are kept exactly as the sensor saw
/// them, and are only useful together with their pose.
@MainActor
final class SurfaceRecorder {
    /// Longest edge as stored. A wall texture is at most 768 texels, so more is only disk.
    static let longestEdge: CGFloat = 1280

    /// One place per pose in `chosen`, empty until its picture has been encoded.
    private var slots: [(shot: SurfaceShot, anchor: UUID)?] = []
    private var chosen = KeyframeSet()
    private var last: (pose: KeyframeSet.Pose, time: TimeInterval)?
    private var prompt = HoldStillPrompt()
    private let encoder = FrameEncoder()
    /// Counts rooms, so a picture still encoding when one ends is not filed under the next.
    private var generation = 0

    var shots: [SurfaceShot] { slots.compactMap { $0?.shot } }
    /// The user is being asked to pause.
    var wantsStillness: Bool { prompt.isAsking }

    /// - Parameter capacity: the most photographs to keep.
    func reset(capacity: Int? = nil) {
        slots = []
        chosen = capacity.map(KeyframeSet.init) ?? KeyframeSet()
        last = nil
        prompt = HoldStillPrompt()
        generation += 1
    }

    /// The photographs with their positions as ARKit understands them now.
    ///
    /// Each was pinned with an anchor when it was taken. As the phone recognises places it
    /// has been before it corrects its own drift, and moves the anchors to match; a position
    /// merely written down at the time would keep the error.
    func settledShots(in session: ARSession) -> [SurfaceShot] {
        let anchors = Dictionary(
            (session.currentFrame?.anchors ?? []).map { ($0.identifier, $0.transform) },
            uniquingKeysWith: { a, _ in a }
        )
        return slots.compactMap { slot in
            guard var shot = slot?.shot, let id = slot?.anchor else { return nil }
            if let now = anchors[id] { shot.frame.transform = RoomPlanAdapter.matrix(now) }
            return shot
        }
    }

    /// The next room has pictures of its own to pin.
    func releaseAnchors(from session: ARSession) {
        let mine = Set(slots.compactMap { $0?.anchor })
        for anchor in session.currentFrame?.anchors ?? [] where mine.contains(anchor.identifier) {
            session.remove(anchor: anchor)
        }
    }

    /// Offers the current frame. Call about ten times a second: a hand is only still for a
    /// moment at a time.
    ///
    /// - Returns: true when a pause that was asked for has been used.
    func consider(_ session: ARSession, orientation: UIDeviceOrientation) async -> Bool {
        guard let frame = session.currentFrame else { return false }
        // A pose from a camera that is lost is worse than no picture.
        guard case .normal = frame.camera.trackingState else { last = nil; return false }

        let transform = RoomPlanAdapter.matrix(frame.camera.transform)
        var pose = KeyframeSet.Pose(position: transform.translation, forward: transform.zAxis * -1)
        defer { last = (pose, frame.timestamp) }
        guard let last, frame.timestamp > last.time else { return false }

        let size = frame.camera.imageResolution
        let scale = min(1, Self.longestEdge / max(size.width, size.height))
        let k = frame.camera.intrinsics
        let elapsed = frame.timestamp - last.time
        let dot = pose.forward.x * last.pose.forward.x + pose.forward.y * last.pose.forward.y
            + pose.forward.z * last.pose.forward.z
        pose.blur = KeyframeSet.blur(
            turning: acos(min(max(dot, -1), 1)) / elapsed,
            moving: pose.position.distance(to: last.pose.position) / elapsed,
            exposure: frame.camera.exposureDuration,
            focalLength: Double(k.columns.0.x) * scale
        )

        // Asked for only when facing a wall: nobody needs to pause over the floor.
        let missing = abs(pose.forward.y) < 0.6 && chosen.lacksSharp(pose)
            && pose.blur > KeyframeSet.sharp
        let satisfied = prompt.update(missing: missing, time: frame.timestamp)

        let decision = chosen.consider(pose)
        guard decision != .skip else { return satisfied }

        let index: Int
        if case .replace(let i) = decision { index = i } else { index = chosen.poses.count - 1 }
        while slots.count <= index { slots.append(nil) }

        let id = UUID()
        let surface = SurfaceFrame(
            id: id, filename: "\(id).jpg", transform: transform,
            fx: Double(k.columns.0.x) * scale, fy: Double(k.columns.1.y) * scale,
            cx: Double(k.columns.2.x) * scale, cy: Double(k.columns.2.y) * scale,
            width: Int((size.width * scale).rounded()),
            height: Int((size.height * scale).rounded()),
            uprightOrientation: Int(FrameSampler.exifOrientation(for: orientation).rawValue)
        )
        let anchor = ARAnchor(name: "HouseScan photograph", transform: frame.camera.transform)
        session.add(anchor: anchor)
        let room = generation
        let jpeg = await encoder.jpeg(FrameBuffer(pixels: frame.capturedImage), scale: scale)
        // The room may have been finished while this was encoding.
        guard let jpeg, room == generation, slots.indices.contains(index) else { return satisfied }
        slots[index] = (SurfaceShot(frame: surface, jpeg: jpeg), anchor.identifier)
        return satisfied
    }
}

/// `CVPixelBuffer` is not `Sendable`, but ARKit never writes to one it has handed over.
private struct FrameBuffer: @unchecked Sendable { let pixels: CVPixelBuffer }

private actor FrameEncoder {
    private let context = CIContext(options: [.useSoftwareRenderer: false])

    func jpeg(_ buffer: FrameBuffer, scale: CGFloat) -> Data? {
        let image = CIImage(cvPixelBuffer: buffer.pixels)
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = context.createCGImage(image, from: image.extent) else { return nil }
        return UIImage(cgImage: cg).jpegData(compressionQuality: 0.7)
    }
}
#endif
