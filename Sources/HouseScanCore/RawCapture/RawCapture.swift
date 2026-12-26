import Foundation

/// A 4x4 transform, stored column-major to match `simd_float4x4`.
///
/// `columns[3]` is the translation.
public struct Mat4: Hashable, Codable, Sendable {
    /// 16 values, column-major: `[c0x,c0y,c0z,c0w, c1x,...]`.
    public var m: [Double]

    public init(_ m: [Double]) {
        precondition(m.count == 16, "Mat4 needs exactly 16 values")
        self.m = m
    }

    public static let identity = Mat4([
        1, 0, 0, 0,
        0, 1, 0, 0,
        0, 0, 1, 0,
        0, 0, 0, 1,
    ])

    public subscript(column: Int, row: Int) -> Double {
        get { m[column * 4 + row] }
        set { m[column * 4 + row] = newValue }
    }

    /// World-space position of the surface or object centre.
    public var translation: Point3 { Point3(self[3, 0], self[3, 1], self[3, 2]) }

    /// The local X axis in world space: along a wall's length.
    public var xAxis: Point3 { Point3(self[0, 0], self[0, 1], self[0, 2]) }
    /// The local Y axis: up, for RoomPlan surfaces.
    public var yAxis: Point3 { Point3(self[1, 0], self[1, 1], self[1, 2]) }
    /// The local Z axis: the surface normal.
    public var zAxis: Point3 { Point3(self[2, 0], self[2, 1], self[2, 2]) }

    /// Rotation about the world vertical axis, radians, taken from the local X axis.
    public var yawAroundVertical: Double {
        let ax = xAxis
        return atan2(-ax.z, ax.x)
    }

    /// Builds a transform that places a surface along a plan-space segment.
    /// Used by the fixtures so synthetic rooms look exactly like real captures.
    public static func surface(centre: Point3, yaw: Double) -> Mat4 {
        let c = cos(yaw), s = sin(yaw)
        // Local X in plan is (cos, sin) => world (cos, 0, -sin). Y stays up.
        // Z (normal) is X rotated -90° in plan: (sin, 0, cos).
        return Mat4([
            c, 0, -s, 0,
            0, 1, 0, 0,
            s, 0, c, 0,
            centre.x, centre.y, centre.z, 1,
        ])
    }
}

/// Converts between RoomPlan's world axes (Y up) and the level's plan axes.
public enum PlanProjection {
    /// World (x, y, z) with Y up becomes plan (x, -z); the vertical becomes elevation.
    public static func plan(_ p: Point3) -> Point2 { Point2(p.x, -p.z) }
    public static func elevation(_ p: Point3) -> Double { p.y }
    public static func world(_ p: Point2, elevation: Double = 0) -> Point3 {
        Point3(p.x, elevation, -p.y)
    }
}

public enum RawSurfaceCategory: Sendable, Hashable, Codable {
    case wall
    case opening
    case window
    case door(isOpen: Bool)
    case floor

    public var openingKind: OpeningKind? {
        switch self {
        case .door: .door
        case .window: .window
        case .opening: .opening
        case .wall, .floor: nil
        }
    }
}

/// A `CapturedRoom.Surface` in portable form.
///
/// RoomPlan's own type has no public initializer, so the app converts each surface into
/// this on device. Everything downstream — mapping, correction, export — works from here,
/// which is what lets the whole pipeline be tested on the Mac against fixtures.
public struct RawSurface: Codable, Sendable, Identifiable {
    public var identifier: UUID
    public var category: RawSurfaceCategory
    public var confidence: CaptureConfidence
    public var completedEdges: Set<WallEdge>
    /// `x` = width along the surface, `y` = height, `z` = thickness.
    public var dimensions: Point3
    public var transform: Mat4
    public var story: Int
    /// For a door or window, the wall it sits in.
    public var parentIdentifier: UUID?
    public var polygonCorners: [Point3]

    public var id: UUID { identifier }

    public init(
        identifier: UUID = UUID(),
        category: RawSurfaceCategory,
        confidence: CaptureConfidence = .high,
        completedEdges: Set<WallEdge> = Set(WallEdge.allCases),
        dimensions: Point3,
        transform: Mat4,
        story: Int = 0,
        parentIdentifier: UUID? = nil,
        polygonCorners: [Point3] = []
    ) {
        self.identifier = identifier
        self.category = category
        self.confidence = confidence
        self.completedEdges = completedEdges
        self.dimensions = dimensions
        self.transform = transform
        self.story = story
        self.parentIdentifier = parentIdentifier
        self.polygonCorners = polygonCorners
    }

    /// The wall's centreline in plan space, from its centre, width and yaw.
    public var planSegment: Segment2 {
        let centre = PlanProjection.plan(transform.translation)
        let yaw = transform.yawAroundVertical
        let dir = Point2(cos(yaw), sin(yaw))
        let half = dimensions.x / 2
        return Segment2(a: centre - dir * half, b: centre + dir * half)
    }

    /// Height of the surface's bottom edge above the storey's floor.
    public var bottomElevation: Double {
        transform.translation.y - dimensions.y / 2
    }
}

/// A `CapturedRoom.Object` in portable form.
public struct RawObject: Codable, Sendable, Identifiable {
    public var identifier: UUID
    /// `CapturedRoom.Object.Category` as its string name, e.g. `"refrigerator"`.
    public var category: String
    public var confidence: CaptureConfidence
    public var dimensions: Point3
    public var transform: Mat4
    public var story: Int
    public var parentIdentifier: UUID?
    /// RoomPlan attributes, flattened to `["sofaType": "lShaped"]` form.
    public var attributes: [String: String]

    public var id: UUID { identifier }

    public init(
        identifier: UUID = UUID(),
        category: String,
        confidence: CaptureConfidence = .medium,
        dimensions: Point3,
        transform: Mat4,
        story: Int = 0,
        parentIdentifier: UUID? = nil,
        attributes: [String: String] = [:]
    ) {
        self.identifier = identifier
        self.category = category
        self.confidence = confidence
        self.dimensions = dimensions
        self.transform = transform
        self.story = story
        self.parentIdentifier = parentIdentifier
        self.attributes = attributes
    }
}

/// A `CapturedRoom` in portable form: exactly the fields the canonical mapping needs.
public struct RawRoomSnapshot: Codable, Sendable, Identifiable {
    public var identifier: UUID
    public var walls: [RawSurface]
    public var doors: [RawSurface]
    public var windows: [RawSurface]
    public var openings: [RawSurface]
    public var floors: [RawSurface]
    public var objects: [RawObject]
    public var story: Int
    /// `CapturedRoom.Section.Label` of the dominant section, when RoomPlan identified one.
    public var sectionLabel: String?
    public var version: Int

    public var id: UUID { identifier }

    public init(
        identifier: UUID = UUID(),
        walls: [RawSurface] = [],
        doors: [RawSurface] = [],
        windows: [RawSurface] = [],
        openings: [RawSurface] = [],
        floors: [RawSurface] = [],
        objects: [RawObject] = [],
        story: Int = 0,
        sectionLabel: String? = nil,
        version: Int = 1
    ) {
        self.identifier = identifier
        self.walls = walls
        self.doors = doors
        self.windows = windows
        self.openings = openings
        self.floors = floors
        self.objects = objects
        self.story = story
        self.sectionLabel = sectionLabel
        self.version = version
    }

    /// A name to offer for this room when it is first kept.
    ///
    /// RoomPlan sometimes labels a section — "bedroom", "kitchen" — and that beats a
    /// numbered placeholder, which is what a house full of "Room 7" would otherwise come
    /// to. The label arrives in RoomPlan's own spelling, so it is tidied rather than shown
    /// raw: `String(describing:)` on its enum yields things like "bedroom" and, where a
    /// section has been split, "bathroom_2".
    public func suggestedRoomName(existing: Int) -> String {
        guard let label = sectionLabel else { return "Room \(existing + 1)" }
        // RoomPlan's labels are camel case — "livingRoom", "diningRoom" — so the word
        // boundary has to be restored before capitalising, or the field book reads
        // "LivingRoom".
        var spaced = ""
        for character in label.replacingOccurrences(of: "_", with: " ") {
            if character.isUppercase, let last = spaced.last, last.isLowercase {
                spaced.append(" ")
            }
            spaced.append(character)
        }
        let cleaned = spaced.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "Room \(existing + 1)" }
        return cleaned
            .split(separator: " ")
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }

    /// The floor's height in the capture's own coordinates: the median of the walls' bottom
    /// edges, which one badly fitted wall cannot drag away.
    public var floorHeight: Double {
        let bottoms = walls.map(\.bottomElevation).sorted()
        return bottoms.isEmpty ? 0 : bottoms[bottoms.count / 2]
    }

    public var allOpeningSurfaces: [RawSurface] { doors + windows + openings }
}
