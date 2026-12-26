import Foundation

/// Which parts of a room its photographs show, from the camera positions alone.
///
/// Fast enough to run while the user is still standing in the room, which is the only time
/// anything can be done about a gap.
public struct PhotoCoverage: Sendable {
    /// A square of surface, for drawing over the camera.
    public struct Patch: Sendable, Identifiable {
        public let id: Int
        /// Four corners, in the coordinates the room was captured in.
        public var corners: [Point3]
        public var isSeen: Bool
    }

    public struct Part: Sendable, Hashable {
        public var name: String
        public var fraction: Double
    }

    public private(set) var patches: [Patch] = []
    public private(set) var parts: [Part] = []

    public init(room: Room, frames: [SurfaceFrame], step: Double = 0.5) {
        let scene = SurfaceProjector.Scene(room: room, frames: frames)
        for face in SurfaceProjector.faces(of: room, in: scene) {
            var seen = 0, all = 0
            // What stands in front of a wall, and the glass in it, is nobody's to photograph.
            for patch in face.patches(every: step) where !patch.spot.optional {
                let isSeen = scene.isSeen(patch.spot, on: face)
                all += 1
                if isSeen { seen += 1 }
                patches.append(Patch(id: patches.count, corners: Self.corners(patch, face, scene),
                                     isSeen: isSeen))
            }
            if all > 0 { parts.append(Part(name: face.name, fraction: Double(seen) / Double(all))) }
        }
    }

    /// By area, so that a missing broom cupboard does not count as much as a missing floor.
    public var fraction: Double {
        patches.isEmpty ? 1 : Double(patches.count { $0.isSeen }) / Double(patches.count)
    }

    /// The parts mostly missing, worst first.
    public var missing: [String] {
        parts.filter { $0.fraction < 0.5 }.sorted { $0.fraction < $1.fraction }.map(\.name)
    }

    private static func corners(
        _ patch: Face.Patch, _ face: Face, _ scene: SurfaceProjector.Scene
    ) -> [Point3] {
        // Across and down the surface from its own normal, so that a square at the edge of an
        // irregular room is still a square.
        let across: (Point2, Double), down: (Point2, Double)
        switch face.surface {
        case .floor, .ceiling: (across, down) = ((Point2(1, 0), 0), (Point2(0, 1), 0))
        case .wall: (across, down) = ((face.normal.plan.normalized.perpendicular, 0), (.zero, 1))
        case .slope:
            let level = face.normal.plan.normalized
            across = (level.perpendicular, 0)
            down = (level * face.normal.up, -face.normal.plan.length)
        }
        let half = patch.size * 0.46
        return [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)].map { a, d in
            scene.world(Spot(
                plan: patch.spot.plan + across.0 * (a * half.x) + down.0 * (d * half.y)
                    // A hand's breadth clear of the surface, or it flickers against it.
                    + face.normal.plan * 0.03,
                height: patch.spot.height + across.1 * (a * half.x) + down.1 * (d * half.y)
                    + face.normal.up * 0.03, optional: false))
        }
    }
}
