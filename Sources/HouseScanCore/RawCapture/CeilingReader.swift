import Foundation

/// Works out a sloping ceiling from the tops of the walls under it.
///
/// RoomPlan reports no ceilings at all. What it does report is each wall's own shape: a wall
/// that runs under a slope comes back with a corner cut off, and the low wall the slope rests
/// on comes back short. The two together are the slope.
public enum CeilingReader {
    /// A stretch of one wall's top edge, in plan, with heights above the floor.
    struct Top {
        var a: Point2, b: Point2
        var heightA: Double, heightB: Double
        var wall: Segment2
        var length: Double { a.distance(to: b) }
    }

    /// The cut-off corner of a wall: which way the ceiling rises there, and how steeply.
    struct Cut {
        var low: Point2, inward: Point2
        var lowHeight: Double, highHeight: Double, rise: Double
        var wall: Segment2
    }

    /// - Returns: nil when nothing in the capture shows a slope.
    public static func ceiling(of snapshot: RawRoomSnapshot) -> CeilingSurface? {
        let tops = snapshot.walls.flatMap { tops(of: $0, floor: snapshot.floorHeight) }
        let level = tops.filter { abs($0.heightB - $0.heightA) < 0.14 * $0.length }
        let cuts = tops.compactMap(cut)
        // Without one wall showing the angle a short wall may just be a short wall, as beside
        // a staircase, and there is nothing to say how a ceiling would rise from it.
        guard !cuts.isEmpty else { return nil }

        // The height most of the walls agree on, unless a slope climbs past it.
        let common = level.max { share(of: $0, in: level) < share(of: $1, in: level) }
        let same = level.filter { abs($0.heightA - (common?.heightA ?? 0)) < 0.1 }
        let total = same.reduce(0) { $0 + $1.length }
        var top = total > 0 ? same.reduce(0) { $0 + $1.heightA * $1.length } / total : 0
        let highest = cuts.map(\.highHeight).max() ?? 0
        if highest > top + 0.1 { top = highest }

        let outlines = snapshot.walls.map(\.planSegment)
        let walls = outlines.map { Wall(raw: WallGeometry(start: $0.a, end: $0.b, height: 1)) }
        let scanned = snapshot.floorOutline
        func inwards(from s: Segment2) -> Point2 {
            RoomPlacer.outwardNormal(of: s, among: walls, scanned: scanned) * -1
        }

        var used = Set<Int>()
        var slopes: [CeilingSlope] = []
        for low in level where low.length > 0.3 && low.heightA < top - 0.15 && low.heightA > 0.6 {
            let inward = inwards(from: low.wall)
            let height = (low.heightA + low.heightB) / 2
            let facing = cuts.indices.filter { cuts[$0].inward.dot(inward) > 0.9 }
            let touching = facing.filter {
                min(cuts[$0].low.distance(to: low.a), cuts[$0].low.distance(to: low.b)) < 0.4
                    && abs(cuts[$0].lowHeight - height) < 0.2
            }
            used.formUnion(touching)
            // A roof has one pitch far more often than two.
            let from = !touching.isEmpty ? touching : !facing.isEmpty ? facing : Array(cuts.indices)
            guard !touching.isEmpty || height > 0.9 else { continue }
            let rise = from.map { cuts[$0].rise }.reduce(0, +) / Double(from.count)
            slopes.append(CeilingSlope(
                edge: fitted(Segment2(a: low.a, b: low.b), to: cuts),
                inward: inward, lowHeight: height, rise: rise))
        }

        // A slope whose low wall was not found, behind furniture as often as not, or one that
        // comes down to a wall at the same height: it runs until it meets a wall.
        for (i, cut) in cuts.enumerated() where !used.contains(i) {
            let side = inwards(from: cut.wall)
            let start = cut.low + cut.inward * 0.2
            let reach = outlines.filter { $0 != cut.wall }.compactMap { wall -> Double? in
                let s = wall.b - wall.a, d = side.cross(s)
                guard abs(d) > 1e-9 else { return nil }
                let t = (wall.a - start).cross(s) / d, u = (wall.a - start).cross(side) / d
                return t > 0.3 && u >= 0 && u <= 1 ? t : nil
            }.min()
            guard let reach else { continue }
            let covered = slopes.contains {
                $0.inward.dot(cut.inward) > 0.9
                    && ($0.height(at: cut.low + cut.inward * 0.1 + side * 0.3) ?? 9) < top
            }
            if covered { continue }
            slopes.append(CeilingSlope(
                edge: Segment2(a: cut.low - side * 0.12, b: cut.low + side * (reach + 0.12)),
                inward: cut.inward, lowHeight: cut.lowHeight, rise: cut.rise))
        }
        return slopes.isEmpty ? nil : .sloped(height: top, slopes: slopes)
    }

    private static func share(of top: Top, in all: [Top]) -> Double {
        all.filter { abs($0.heightA - top.heightA) < 0.1 }.reduce(0) { $0 + $1.length }
    }

    /// Runs a strip out through a wall that shows its slope, and stops it just short of one
    /// that does not: the side of a dormer goes all the way up. The edge is where the wall was
    /// seen, and its middle, which has to be clear of the strip, is a couple of inches further.
    private static func fitted(_ edge: Segment2, to cuts: [Cut]) -> Segment2 {
        let way = edge.direction
        func out(_ end: Point2) -> Double {
            cuts.contains { $0.low.distance(to: end) < 0.4 } ? 0.12 : -0.11
        }
        return Segment2(a: edge.a - way * out(edge.a), b: edge.b + way * out(edge.b))
    }

    private static func cut(_ top: Top) -> Cut? {
        let up = top.heightB - top.heightA
        guard top.length > 0.15 else { return nil }
        let rise = abs(up) / top.length
        // Between 15 and 75 degrees. Steeper is a step, shallower a wobble.
        guard rise > 0.27, rise < 3.7, abs(up) > 0.15 else { return nil }
        let low = up > 0 ? top.a : top.b, high = up > 0 ? top.b : top.a
        return Cut(low: low, inward: (high - low).normalized,
                   lowHeight: min(top.heightA, top.heightB),
                   highHeight: max(top.heightA, top.heightB), rise: rise, wall: top.wall)
    }

    /// A wall's top edge, piece by piece.
    static func tops(of wall: RawSurface, floor: Double) -> [Top] {
        let half = Point2(wall.dimensions.x / 2, wall.dimensions.y / 2)
        var corners = wall.polygonCorners.map { Point2($0.x, $0.y) }
        if corners.count < 5 {
            corners = [Point2(-half.x, half.y), Point2(half.x, half.y),
                       Point2(half.x, -half.y), Point2(-half.x, -half.y)]
        }
        let bottom = corners.map(\.y).min() ?? 0
        let segment = wall.planSegment
        return corners.indices.compactMap { i in
            let a = corners[i], b = corners[(i + 1) % corners.count]
            guard abs(a.x - b.x) > 0.05, max(a.y, b.y) > bottom + 0.3 else { return nil }
            func place(_ p: Point2) -> (Point2, Double) {
                let world = wall.transform.apply(Point3(p.x, p.y, 0))
                return (PlanProjection.plan(world), world.y - floor)
            }
            let (pa, ha) = place(a), (pb, hb) = place(b)
            return Top(a: pa, b: pb, heightA: ha, heightB: hb, wall: segment)
        }
    }
}

extension Room {
    /// Takes from the capture what older versions left in it: the shape of the ceiling and
    /// the outline of the floor. A ceiling that is already known is left alone.
    public mutating func readShape(from snapshot: RawRoomSnapshot) {
        let place = PlanMove(rotation: placement.rotation, translation: placement.translation)
        if ceiling == nil { ceiling = CeilingReader.ceiling(of: snapshot)?.moved(by: place) }
        scannedOutline = snapshot.floorOutline.map(place.apply)
        // Which way a wall faces was judged by a loop that may have crossed itself.
        if !Polygon2.isSimple(WallLoop.outline(of: walls.map(\.raw.segment))) {
            refreshWallNames()
        }
    }
}

extension RawRoomSnapshot {
    /// The floor as RoomPlan drew it. Empty when there is none, or more than one: a capture
    /// with two floors is two levels, which a single outline cannot say.
    var floorOutline: [Point2] {
        guard floors.count == 1 else { return [] }
        return floors[0].polygonCorners.map {
            PlanProjection.plan(floors[0].transform.apply($0))
        }
    }
}
