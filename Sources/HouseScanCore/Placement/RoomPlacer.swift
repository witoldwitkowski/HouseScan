import Foundation

/// A rotation about the vertical followed by a slide, in plan.
public struct PlanMove: Sendable, Hashable {
    public var rotation: Double
    public var translation: Point2

    public init(rotation: Double = 0, translation: Point2 = .zero) {
        self.rotation = rotation
        self.translation = translation
    }

    /// Turns about a point rather than the origin, which is what a person means by "turn".
    public init(rotation: Double, about pivot: Point2, then slide: Point2 = .zero) {
        self.rotation = rotation
        self.translation = pivot - Self.rotate(pivot, by: rotation) + slide
    }

    static func rotate(_ p: Point2, by angle: Double) -> Point2 {
        let c = cos(angle), s = sin(angle)
        return Point2(p.x * c - p.y * s, p.x * s + p.y * c)
    }

    public func apply(_ p: Point2) -> Point2 { Self.rotate(p, by: rotation) + translation }
    public func apply(_ s: Segment2) -> Segment2 { Segment2(a: apply(s.a), b: apply(s.b)) }
}

extension CeilingSurface {
    /// The same ceiling after its room has been moved. Heights do not change; the ridge does.
    public func moved(by move: PlanMove) -> CeilingSurface {
        switch self {
        case .flat: self
        case .shed(let low, let high, let edge):
            .shed(lowHeight: low, highHeight: high, lowEdge: move.apply(edge))
        case .gabled(let ridgeHeight, let eave, let ridge, let halfSpan):
            .gabled(ridgeHeight: ridgeHeight, eaveHeight: eave,
                    ridge: move.apply(ridge), halfSpan: halfSpan)
        case .hipped(let ridgeHeight, let eave, let inset, let centre):
            .hipped(ridgeHeight: ridgeHeight, eaveHeight: eave,
                    flatInset: inset, centre: move.apply(centre))
        case .sloped(let height, let slopes):
            .sloped(height: height, slopes: slopes.map { $0.moved(by: move) })
        }
    }
}

extension RoomPlacement {
    /// From raw capture coordinates to the level's plan.
    public func apply(_ raw: Point2) -> Point2 {
        PlanMove(rotation: rotation, translation: translation).apply(raw)
    }

    /// From the level's plan back to raw capture coordinates.
    public func invert(_ placed: Point2) -> Point2 {
        PlanMove.rotate(placed - translation, by: -rotation)
    }
}

extension Room {
    /// Moves the room bodily. A placement, not a correction: no length or angle changes.
    public mutating func move(by move: PlanMove) {
        for i in walls.indices {
            let seg = move.apply(walls[i].raw.segment)
            walls[i].raw.start = seg.a
            walls[i].raw.end = seg.b
            // The old solution was for the old position; the next solve replaces it.
            walls[i].corrected = nil
        }
        for i in furniture.indices {
            furniture[i].center = move.apply(furniture[i].center)
            furniture[i].rotation += move.rotation
        }
        ceiling = ceiling?.moved(by: move)
        scannedOutline = scannedOutline?.map(move.apply)
        placement.rotation = Angle.normalize(placement.rotation + move.rotation)
        placement.translation = move.apply(placement.translation)
        // Turned, what was the south wall faces somewhere else.
        if move.rotation != 0 { refreshWallNames() }
    }
}

/// Works out where rooms go on a level when the scanner could not say.
///
/// Two visits to the scanner have unrelated origins, so without a relocalised world map a
/// new room arrives on top of the old ones — and overlapping corners are then *merged* by
/// the adjustment, which bends both rooms. Being visibly off to one side is far better.
public enum RoomPlacer {
    /// Clear of the corner graph's 0.3 m snap by a comfortable margin.
    static let gap = 1.0

    /// Slides `rooms` clear of everything already on the level.
    public static func beside(_ rooms: [Room], existing: [Room]) -> PlanMove {
        let there = existing.flatMap(Self.corners), here = rooms.flatMap(Self.corners)
        guard !there.isEmpty, !here.isEmpty else { return PlanMove() }
        let a = Polygon2.boundingBox(there), b = Polygon2.boundingBox(here)
        return PlanMove(translation: Point2(a.max.x + gap - b.min.x, a.min.y - b.min.y))
    }

    /// Hangs `room` on the far side of a doorway that both rooms saw.
    ///
    /// One doorway settles everything: its centre fixes the position, and the two rooms
    /// must face away from each other across it, which fixes the turn.
    public static func match(
        opening: OpeningID, of room: Room, to target: OpeningID, of anchor: Room
    ) -> PlanMove? {
        guard let from = Self.doorway(opening, in: room),
              let to = Self.doorway(target, in: anchor) else { return nil }
        let rotation = Angle.normalize((-to.outward).angle - from.outward.angle)
        return PlanMove(rotation: rotation, about: from.centre, then: to.centre - from.centre)
    }

    static func doorway(_ id: OpeningID, in room: Room) -> (centre: Point2, outward: Point2)? {
        guard let opening = room.opening(id: id),
              let wall = room.wall(id: opening.hostWallID), wall.raw.length > 1e-6
        else { return nil }
        // Raw geometry throughout, because that is what a move is applied to.
        let g = wall.raw
        let centre = g.start + g.direction * opening.offsetFromWallStart
        return (centre, outwardNormal(of: g.segment, in: room))
    }

    /// Which way out of the room a wall faces, tested against the outline rather than the
    /// centroid: an L-shaped room's centroid can be on the wrong side of one of its walls.
    public static func outwardNormal(of wall: Segment2, in room: Room) -> Point2 {
        outwardNormal(of: wall, among: room.walls, scanned: room.scannedOutline)
    }

    /// - Parameter scanned: the scanner's own outline, for when the walls do not make one.
    static func outwardNormal(
        of wall: Segment2, among walls: [Wall], scanned: [Point2]? = nil
    ) -> Point2 {
        var outline = WallLoop.outline(of: walls.map(\.raw.segment))
        if let scanned, scanned.count >= 3, !Polygon2.isSimple(outline) { outline = scanned }
        let n = wall.normal
        if outline.count >= 3 {
            let inPlus = Polygon2.contains(outline, wall.midpoint + n * 0.15)
            let inMinus = Polygon2.contains(outline, wall.midpoint - n * 0.15)
            if inPlus != inMinus { return inPlus ? -n : n }
        }
        let centre = walls.reduce(Point2.zero) { $0 + $1.raw.midpoint }
            / Double(max(walls.count, 1))
        return (wall.midpoint - centre).dot(n) >= 0 ? n : -n
    }

    public static func corners(_ room: Room) -> [Point2] {
        room.walls.flatMap { [$0.raw.start, $0.raw.end] }
    }
}
