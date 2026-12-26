import Foundation

/// One sloping strip of ceiling, rising from the top of a low wall until it meets the flat.
public struct CeilingSlope: Codable, Sendable, Hashable {
    /// The low edge in plan, along the wall it rests on.
    public var edge: Segment2
    /// Across the strip, from the low wall into the room. Unit length.
    public var inward: Point2
    public var lowHeight: Double
    /// Height gained per metre into the room: 1 is a 45 degree slope.
    public var rise: Double

    public init(edge: Segment2, inward: Point2, lowHeight: Double, rise: Double) {
        self.edge = edge
        self.inward = inward
        self.lowHeight = lowHeight
        self.rise = rise
    }

    /// How far into the room it reaches before meeting a flat ceiling at `top`.
    public func run(to top: Double) -> Double { max(top - lowHeight, 0) / max(rise, 1e-6) }

    /// The slope's height over a point, or nil beside or behind it.
    public func height(at point: Point2) -> Double? {
        let from = point - edge.a
        let along = from.dot(edge.direction), across = from.dot(inward)
        // Behind by a wall's thickness is still the wall it rests on.
        guard along >= 0, along <= edge.length, across >= -0.2 else { return nil }
        return lowHeight + max(across, 0) * rise
    }

    /// Where a wall crosses the strip's outline, as distances along the wall.
    func crossings(of wall: Segment2, top: Double) -> [Double] {
        let from = wall.a - edge.a, way = wall.direction
        return [
            (from.dot(edge.direction), way.dot(edge.direction), 0),
            (from.dot(edge.direction), way.dot(edge.direction), edge.length),
            (from.dot(inward), way.dot(inward), 0),
            (from.dot(inward), way.dot(inward), run(to: top)),
        ].compactMap { start, speed, target in
            abs(speed) < 1e-6 ? nil : (target - start) / speed
        }
    }

    func moved(by move: PlanMove) -> CeilingSlope {
        CeilingSlope(edge: move.apply(edge), inward: PlanMove.rotate(inward, by: move.rotation),
                     lowHeight: lowHeight, rise: rise)
    }
}

/// A flat piece of a ceiling, with the height of each corner above the floor.
public struct CeilingFacet: Sendable {
    public var corners: [(plan: Point2, height: Double)]
    /// Which slope it belongs to; nil for the level part.
    public var slope: Int?
    /// An upright triangle closing the side of a slope, where a dormer cuts into it.
    public var isCheek = false
}

extension CeilingSurface {
    /// The ceiling over a room in convex pieces. Only for flat and `.sloped` ceilings.
    public func facets(over outline: [Point2]) -> [CeilingFacet] {
        let top = peakHeight
        var slopes: [CeilingSlope] = []
        if case .sloped(_, let s) = self { slopes = s }

        var pieces: [(shape: [Point2], slope: Int?)] = Polygon2.triangles(outline)
            .map { ($0, nil) }
        for (i, slope) in slopes.enumerated() {
            let along = slope.edge.direction
            // Each side of the strip as a half plane: points with (p - at) · normal >= 0.
            let sides = [
                (slope.edge.a, along), (slope.edge.b, along * -1),
                (slope.edge.a - slope.inward * 0.2, slope.inward),
                (slope.edge.a + slope.inward * slope.run(to: top), slope.inward * -1),
            ]
            pieces = pieces.flatMap { piece -> [(shape: [Point2], slope: Int?)] in
                guard piece.slope == nil else { return [piece] }
                var out: [(shape: [Point2], slope: Int?)] = []
                var rest = piece.shape
                for (at, normal) in sides {
                    let cut = Polygon2.clip(rest, at: at, normal: normal * -1)
                    if Polygon2.area(cut) > 1e-5 { out.append((cut, nil)) }
                    rest = Polygon2.clip(rest, at: at, normal: normal)
                }
                if Polygon2.area(rest) > 1e-5 { out.append((rest, i)) }
                return out
            }
        }
        var facets = pieces.map { piece in
            CeilingFacet(corners: piece.shape.map { p in
                guard let i = piece.slope else { return (p, top) }
                let across = max((p - slopes[i].edge.a).dot(slopes[i].inward), 0)
                return (p, min(slopes[i].lowHeight + across * slopes[i].rise, top))
            }, slope: piece.slope)
        }

        for (i, slope) in slopes.enumerated() {
            let run = slope.run(to: top)
            for (end, out) in [(slope.edge.a, slope.edge.direction * -1),
                               (slope.edge.b, slope.edge.direction)] {
                let beside = end + out * 0.25 + slope.inward * (run / 2)
                guard Polygon2.contains(outline, beside),
                      height(at: beside) > slope.lowHeight + run / 2 * slope.rise + 0.05
                else { continue }
                facets.append(CeilingFacet(corners: [
                    (end, slope.lowHeight), (end + slope.inward * run, top), (end, top),
                ], slope: i, isCheek: true))
            }
        }
        return facets
    }
}
