import Foundation

/// Builds a canonical `Room` from a raw capture snapshot.
///
/// RoomPlan's output is never treated as final: it becomes the `raw` geometry of each wall,
/// and the correction solver fills in `corrected` later.
public struct CanonicalMapper: Sendable {
    /// Openings whose host wall RoomPlan did not report are attached to the nearest wall
    /// within this distance, measured from the opening centre to the wall centreline.
    public var openingAttachTolerance: Double
    /// Default thickness when nothing better is known: 4.5" interior stud wall.
    public var defaultWallThickness: Double

    public init(openingAttachTolerance: Double = 0.45, defaultWallThickness: Double = 0.1143) {
        self.openingAttachTolerance = openingAttachTolerance
        self.defaultWallThickness = defaultWallThickness
    }

    public func room(
        from snapshot: RawRoomSnapshot,
        name: String,
        placement: RoomPlacement = RoomPlacement(),
        scannedAt: Date = Date()
    ) -> Room {
        // ARKit's zero is where the phone was when the session began, not the floor. Taking
        // heights straight from it put every window sill below zero, and so on the floor.
        let floor = snapshot.floorHeight

        // Walls first: everything else refers to them.
        var walls: [Wall] = []
        var wallIDBySource: [UUID: WallID] = [:]

        let orderedWalls = snapshot.walls.sorted { $0.identifier.uuidString < $1.identifier.uuidString }
        for surface in orderedWalls {
            let seg = transformed(surface.planSegment, by: placement)
            let geometry = WallGeometry(
                start: seg.a,
                end: seg.b,
                height: surface.dimensions.y,
                thickness: surface.dimensions.z > 0.01 ? surface.dimensions.z : defaultWallThickness
            )
            let missing = Set(WallEdge.allCases).subtracting(surface.completedEdges)
            let wall = Wall(
                raw: geometry,
                captureConfidence: surface.confidence,
                incompleteEdges: missing,
                label: "",
                sourceIdentifier: surface.identifier
            )
            wallIDBySource[surface.identifier] = wall.id
            walls.append(wall)
        }

        walls = Self.labelWalls(walls)

        // Openings: each is hosted by a wall and stored as an offset along it.
        var openings: [Opening] = []
        for surface in snapshot.allOpeningSurfaces {
            guard let kind = surface.category.openingKind else { continue }
            let centre = transformed(PlanProjection.plan(surface.transform.translation), by: placement)

            let hostID: WallID?
            if let parent = surface.parentIdentifier, let mapped = wallIDBySource[parent] {
                hostID = mapped
            } else {
                hostID = Self.nearestWall(to: centre, in: walls, tolerance: openingAttachTolerance)
            }
            guard let hostID, let host = walls.first(where: { $0.id == hostID }) else { continue }

            let seg = host.raw.segment
            let t = seg.closestParameter(to: centre)
            let offset = t * seg.length

            let isOpen: Bool = if case .door(let open) = surface.category { open } else { false }

            openings.append(
                Opening(
                    kind: kind,
                    hostWallID: hostID,
                    offsetFromWallStart: offset,
                    width: surface.dimensions.x,
                    height: surface.dimensions.y,
                    sill: max(0, surface.bottomElevation - floor),
                    isOpen: isOpen,
                    userConfirmed: false,
                    captureConfidence: surface.confidence,
                    sourceIdentifier: surface.identifier,
                    swing: kind == .door ? DoorSwing() : nil
                )
            )
        }

        // Furniture is a separate layer, toggleable in every export.
        let furniture = snapshot.objects.map { object -> FurnitureItem in
            FurnitureItem(
                category: object.category,
                center: transformed(PlanProjection.plan(object.transform.translation), by: placement),
                elevation: max(0, object.transform.translation.y - object.dimensions.y / 2 - floor),
                dimensions: object.dimensions,
                rotation: object.transform.yawAroundVertical + placement.rotation,
                captureConfidence: object.confidence,
                sourceIdentifier: object.identifier,
                attributes: object.attributes
            )
        }

        var room = Room(
            name: name,
            category: Self.category(fromSectionLabel: snapshot.sectionLabel),
            walls: walls,
            openings: openings,
            furniture: furniture,
            scannedAt: scannedAt,
            placement: placement
        )
        room.captureFloorHeight = floor
        room.bringUpToDate(from: snapshot)
        return room
    }

    // MARK: - Placement

    func transformed(_ p: Point2, by placement: RoomPlacement) -> Point2 {
        let c = cos(placement.rotation), s = sin(placement.rotation)
        let rotated = Point2(p.x * c - p.y * s, p.x * s + p.y * c)
        return rotated + placement.translation
    }

    func transformed(_ seg: Segment2, by placement: RoomPlacement) -> Segment2 {
        Segment2(a: transformed(seg.a, by: placement), b: transformed(seg.b, by: placement))
    }

    // MARK: - Helpers

    static func nearestWall(to p: Point2, in walls: [Wall], tolerance: Double) -> WallID? {
        var best: (id: WallID, d: Double)?
        for wall in walls {
            let d = wall.raw.segment.distance(to: p)
            if best == nil || d < best!.d { best = (wall.id, d) }
        }
        guard let best, best.d <= tolerance else { return nil }
        return best.id
    }

    /// Gives each unnamed wall a name from the way it faces, so instructions can say
    /// "North wall" rather than quoting an identifier.
    ///
    /// The way it faces, not where it sits. It used to go by the direction from the middle of
    /// the room, which is the same thing in a rectangle and wrong in an L: the inside corner's
    /// two walls got each other's names.
    public static func labelWalls(_ walls: [Wall], scanned: [Point2]? = nil) -> [Wall] {
        guard !walls.isEmpty else { return walls }
        let middles = walls.map(\.raw.midpoint)
        let centroid = middles.reduce(Point2.zero, +) / Double(walls.count)

        var counts: [String: Int] = [:]
        var result: [Wall] = []
        // Label in a stable order so repeated imports produce the same names.
        let order = walls.indices.sorted { a, b in
            let pa = middles[a], pb = middles[b]
            let aa = (pa - centroid).angle, ab = (pb - centroid).angle
            return aa < ab
        }
        var labels = [WallID: String]()
        for idx in order {
            let wall = walls[idx]
            let base = compassName(
                for: RoomPlacer.outwardNormal(of: wall.raw.segment, among: walls, scanned: scanned)
            )
            counts[base, default: 0] += 1
            let n = counts[base]!
            labels[wall.id] = n == 1 ? "\(base) wall" : "\(base) wall \(n)"
        }
        for wall in walls {
            var w = wall
            if w.label.isEmpty { w.label = labels[w.id] ?? "Wall" }
            result.append(w)
        }
        return result
    }

    /// Plan +Y is north, +X is east.
    static func compassName(for v: Point2) -> String {
        guard v.length > 1e-9 else { return "Interior" }
        let deg = (Angle.degrees(v.angle) + 360).truncatingRemainder(dividingBy: 360)
        switch deg {
        case 45..<135: return "North"
        case 135..<225: return "West"
        case 225..<315: return "South"
        default: return "East"
        }
    }

    static func category(fromSectionLabel label: String?) -> RoomCategory {
        guard let label else { return .unidentified }
        return RoomCategory(rawValue: label) ?? .unidentified
    }
}
