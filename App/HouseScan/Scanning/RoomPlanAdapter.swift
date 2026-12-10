import Foundation
import simd
import HouseScanCore
#if canImport(RoomPlan)
import RoomPlan
#endif

/// The one place RoomPlan's own types are touched.
///
/// `CapturedRoom` is device-only and not `Sendable`, so everything it holds is copied into
/// `RawRoomSnapshot` here, on the main actor, and the rest of the app — mapper, solver,
/// exporters, tests — works from that. Keeping the device-only surface to a single file is
/// what lets the whole pipeline be exercised on a Mac against synthetic rooms.
enum RoomPlanAdapter {
    #if canImport(RoomPlan)
    static func snapshot(from room: CapturedRoom, story: Int = 0) -> RawRoomSnapshot {
        RawRoomSnapshot(
            identifier: UUID(),
            walls: room.walls.map { surface($0, category: .wall, story: story) },
            doors: room.doors.map {
                surface($0, category: .door(isOpen: false), story: story)
            },
            windows: room.windows.map { surface($0, category: .window, story: story) },
            openings: room.openings.map { surface($0, category: .opening, story: story) },
            floors: room.floors.map { surface($0, category: .floor, story: story) },
            objects: room.objects.map { object($0) },
            story: story,
            sectionLabel: room.sections.first.map { String(describing: $0.label) }
        )
    }

    private static func surface(
        _ s: CapturedRoom.Surface, category: RawSurfaceCategory, story: Int
    ) -> RawSurface {
        RawSurface(
            identifier: s.identifier,
            category: category,
            confidence: confidence(s.confidence),
            completedEdges: edges(s.completedEdges),
            dimensions: Point3(
                Double(s.dimensions.x), Double(s.dimensions.y), Double(s.dimensions.z)
            ),
            transform: matrix(s.transform),
            story: story,
            parentIdentifier: s.parentIdentifier,
            polygonCorners: s.polygonCorners.map {
                Point3(Double($0.x), Double($0.y), Double($0.z))
            }
        )
    }

    private static func object(_ o: CapturedRoom.Object) -> RawObject {
        RawObject(
            identifier: o.identifier,
            category: String(describing: o.category),
            confidence: confidence(o.confidence),
            dimensions: Point3(
                Double(o.dimensions.x), Double(o.dimensions.y), Double(o.dimensions.z)
            ),
            transform: matrix(o.transform)
        )
    }

    private static func confidence(_ value: CapturedRoom.Confidence) -> CaptureConfidence {
        switch value {
        case .high: .high
        case .medium: .medium
        case .low: .low
        @unknown default: .low
        }
    }

    private static func edges(_ value: Set<CapturedRoom.Surface.Edge>) -> Set<WallEdge> {
        var out: Set<WallEdge> = []
        for edge in value {
            switch edge {
            case .top: out.insert(.top)
            case .bottom: out.insert(.bottom)
            case .left: out.insert(.left)
            case .right: out.insert(.right)
            @unknown default: break
            }
        }
        return out
    }

    /// simd and `Mat4` are both column-major, so this is a straight widening copy.
    private static func matrix(_ m: simd_float4x4) -> Mat4 {
        Mat4([
            Double(m.columns.0.x), Double(m.columns.0.y),
            Double(m.columns.0.z), Double(m.columns.0.w),
            Double(m.columns.1.x), Double(m.columns.1.y),
            Double(m.columns.1.z), Double(m.columns.1.w),
            Double(m.columns.2.x), Double(m.columns.2.y),
            Double(m.columns.2.z), Double(m.columns.2.w),
            Double(m.columns.3.x), Double(m.columns.3.y),
            Double(m.columns.3.z), Double(m.columns.3.w),
        ])
    }
    #endif
}
