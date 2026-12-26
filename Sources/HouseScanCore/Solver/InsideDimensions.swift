import Foundation

/// Inside-face dimensions of a level's rooms.
///
/// The model stores wall centrelines, but a tape or a laser measures between inside faces.
/// Every number shown to the user, sent to the reviewing model, or compared against a laser
/// reading comes from here, so the two never drift apart.
public struct InsideDimensions: Sendable {
    public let graph: CornerGraph
    public let offsets: InsideCornerOffsets
    private let rooms: [Room]

    public init(level: Level, snapTolerance: Double = 0.30) {
        let rooms = level.rooms
        self.rooms = rooms
        self.graph = CornerGraph(rooms: rooms, snapTolerance: snapTolerance)
        self.offsets = InsideCornerOffsets(graph: graph, rooms: rooms)
    }

    /// Inside-face corner point at one end of a wall, as a laser would find it.
    public func insideCorner(wall: WallID, room: RoomID, atStart: Bool) -> Point2? {
        guard let n = graph.nodes(of: wall) else { return nil }
        let node = atStart ? n.start : n.end
        return graph.nodes[node].position + offsets.offset(room: room, node: node)
    }

    /// Inside corner to inside corner along a wall: the number a laser reading should match.
    public func insideLength(wall: WallID, room: RoomID) -> Double? {
        guard let a = insideCorner(wall: wall, room: room, atStart: true),
              let b = insideCorner(wall: wall, room: room, atStart: false) else { return nil }
        return a.distance(to: b)
    }

    /// Inside corner points of a room, in outline order.
    public func insideOutline(room: RoomID) -> [Point2] {
        guard let r = rooms.first(where: { $0.id == room }) else { return [] }
        let centroid = InsideCornerOffsets.centroid(of: r)
        // Order the nodes of this room around its centroid so the ring is a proper polygon.
        var points: [(angle: Double, p: Point2)] = []
        for node in graph.nodes {
            guard !graph.walls(ofRoom: room, at: node.index).isEmpty else { continue }
            let p = node.position + offsets.offset(room: room, node: node.index)
            points.append(((p - centroid).angle, p))
        }
        let ring = points.sorted { $0.angle < $1.angle }.map(\.p)
        // Going round by angle only works where every corner can be seen from the middle.
        // Alcoves and dormers cannot, and the ring would cut across them, so there the
        // corners are taken in the order the room's own outline passes them.
        let whole = r.insideFloorOutline
        guard whole.count >= 3, !Polygon2.isFan(whole) else { return ring }
        let ordered = ring.map { ($0, Self.progress(of: $0, along: whole)) }
            .sorted { $0.1 < $1.1 }.map(\.0)
        let close = abs(Polygon2.area(ordered) - Polygon2.area(whole)) < 0.15 * Polygon2.area(whole)
        return Polygon2.isSimple(ordered) && close ? ordered : whole
    }

    /// How far round an outline the place nearest to a point is.
    private static func progress(of p: Point2, along outline: [Point2]) -> Double {
        var travelled = 0.0
        var best = (distance: Double.infinity, at: 0.0)
        for i in outline.indices {
            let side = Segment2(a: outline[i], b: outline[(i + 1) % outline.count])
            let t = side.closestParameter(to: p)
            let d = (side.a + (side.b - side.a) * t).distance(to: p)
            if d < best.distance { best = (d, travelled + t * side.length) }
            travelled += side.length
        }
        return best.at
    }

    public func insideFloorArea(room: RoomID) -> Double {
        Polygon2.area(insideOutline(room: room))
    }

    /// The longest inside diagonal, the reading that pins a room's squareness down best.
    public func longestInsideDiagonal(room: RoomID) -> (from: Point2, to: Point2, length: Double)? {
        let pts = insideOutline(room: room)
        guard pts.count >= 4 else { return nil }
        var best: (Point2, Point2, Double)?
        for i in pts.indices {
            for j in pts.indices where j > i + 1 && !(i == 0 && j == pts.count - 1) {
                let d = pts[i].distance(to: pts[j])
                if best == nil || d > best!.2 { best = (pts[i], pts[j], d) }
            }
        }
        guard let best else { return nil }
        return (best.0, best.1, best.2)
    }

    /// The two walls meeting at the corner nearest `point`, for describing a diagonal.
    public func wallsAtCorner(nearest point: Point2, room: RoomID) -> [WallID] {
        guard let node = graph.nodes
            .filter({ !graph.walls(ofRoom: room, at: $0.index).isEmpty })
            .min(by: { $0.position.distance(to: point) < $1.position.distance(to: point) })
        else { return [] }
        return graph.walls(ofRoom: room, at: node.index)
    }
}
