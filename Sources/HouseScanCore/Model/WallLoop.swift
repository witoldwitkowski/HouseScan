import Foundation

/// Turns an unordered set of walls into a closed floor outline.
///
/// RoomPlan gives walls in no particular order, so the outline is recovered by walking
/// from each wall to whichever unused endpoint lies nearest.
public enum WallLoop {
    /// Ordered corner points of the room's floor outline, from the walls' current geometry.
    public static func outline(of walls: [Wall], snapTolerance: Double = 0.35) -> [Point2] {
        let segments = walls.map(\.current.segment)
        return outline(of: segments, snapTolerance: snapTolerance)
    }

    public static func outline(of all: [Segment2], snapTolerance: Double = 0.35) -> [Point2] {
        // A scan sometimes reports a piece of a wall over again, lying on the whole of it.
        // Going round by way of the piece turns the loop back on itself.
        let whole = all.filter { piece in
            !all.contains { other in
                other.length > piece.length + 0.05
                    && other.distance(to: piece.a) < 0.05 && other.distance(to: piece.b) < 0.05
            }
        }
        let segments = whole.count >= 3 ? whole : all
        guard segments.count >= 3 else {
            return segments.flatMap { [$0.a, $0.b] }
        }
        var remaining = Array(segments.indices)
        // Start from the wall whose start point is furthest south-west, for a stable outline.
        let startIdx = remaining.min { a, b in
            let pa = segments[a].a, pb = segments[b].a
            return (pa.x + pa.y) < (pb.x + pb.y)
        }!
        remaining.removeAll { $0 == startIdx }

        var ordered: [Segment2] = [segments[startIdx]]
        var cursor = segments[startIdx].b

        while !remaining.isEmpty {
            var best: (idx: Int, flipped: Bool, dist: Double)?
            for idx in remaining {
                let seg = segments[idx]
                let dA = cursor.distance(to: seg.a)
                let dB = cursor.distance(to: seg.b)
                let candidate = dA <= dB ? (idx, false, dA) : (idx, true, dB)
                if best == nil || candidate.2 < best!.dist {
                    best = (candidate.0, candidate.1, candidate.2)
                }
            }
            guard let pick = best else { break }
            remaining.removeAll { $0 == pick.idx }
            var seg = segments[pick.idx]
            if pick.flipped { seg = Segment2(a: seg.b, b: seg.a) }
            ordered.append(seg)
            cursor = seg.b
        }

        // Collect corner points: the join between consecutive walls.
        var corners: [Point2] = []
        for i in ordered.indices {
            let current = ordered[i]
            let next = ordered[(i + 1) % ordered.count]
            // Prefer the true intersection of the two wall lines; it is the real corner.
            if let x = current.lineIntersection(with: next),
               x.distance(to: current.b) < snapTolerance {
                corners.append(x)
            } else {
                corners.append(current.b)
            }
        }
        return Polygon2.counterClockwise(dedupe(corners))
    }

    static func dedupe(_ pts: [Point2], tolerance: Double = 1e-4) -> [Point2] {
        var out: [Point2] = []
        for p in pts {
            if let last = out.last, last.distance(to: p) < tolerance { continue }
            out.append(p)
        }
        if out.count > 1, let f = out.first, let l = out.last, f.distance(to: l) < tolerance {
            out.removeLast()
        }
        return out
    }

    /// Pairs of walls that meet at a corner, with the angle between them in radians.
    public static func corners(of walls: [Wall], snapTolerance: Double = 0.35) -> [(a: WallID, b: WallID, angle: Double, at: Point2)] {
        var result: [(a: WallID, b: WallID, angle: Double, at: Point2)] = []
        for i in walls.indices {
            for j in walls.indices where j > i {
                let wi = walls[i].current.segment
                let wj = walls[j].current.segment
                // Find the closest pair of endpoints.
                let pairs: [(Point2, Point2)] = [(wi.a, wj.a), (wi.a, wj.b), (wi.b, wj.a), (wi.b, wj.b)]
                guard let closest = pairs.min(by: { $0.0.distance(to: $0.1) < $1.0.distance(to: $1.1) }),
                      closest.0.distance(to: closest.1) < snapTolerance else { continue }
                let angle = wi.lineAngle(to: wj)
                result.append((walls[i].id, walls[j].id, angle, (closest.0 + closest.1) * 0.5))
            }
        }
        return result
    }
}
