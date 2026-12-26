import Foundation

/// The shape of a room's ceiling.
///
/// A single ceiling height is only right for a boxy room. A cathedral ceiling over a great
/// room can be twenty feet at the ridge and eight at the eaves, and the walls under it are
/// not rectangles — a gable wall is a pentagon. Everything downstream works from
/// `height(at:)`, so a sloped ceiling is not a special case bolted on at the end: the walls,
/// the floor plan, the volume and every export all read the same function.
///
/// Heights are measured from the room's floor, in metres.
public enum CeilingSurface: Codable, Sendable, Hashable {

    /// One height everywhere. What most rooms have.
    case flat(height: Double)

    /// A single sloping plane, as under a lean-to or a shed dormer.
    /// The height runs from `lowHeight` at `lowEdge` up to `highHeight` at the far side,
    /// measured along the perpendicular to `lowEdge`.
    case shed(lowHeight: Double, highHeight: Double, lowEdge: Segment2)

    /// Two planes meeting at a ridge: the usual cathedral ceiling.
    /// `ridge` is the ridge line in plan; the ceiling falls away from it to `eaveHeight`
    /// at `halfSpan` metres either side.
    case gabled(ridgeHeight: Double, eaveHeight: Double, ridge: Segment2, halfSpan: Double)

    /// A flat central area with the ceiling falling away on every side, as in a tray or a
    /// hipped cathedral. `flatInset` is how far in from the walls the flat part begins.
    case hipped(ridgeHeight: Double, eaveHeight: Double, flatInset: Double, centre: Point2)

    /// A flat ceiling with sloping strips along some of its walls: a room under a roof, with
    /// knee walls and dormers between them.
    case sloped(height: Double, slopes: [CeilingSlope])

    // MARK: - Height

    /// Ceiling height above the floor at a point in plan.
    public func height(at point: Point2) -> Double {
        switch self {
        case .flat(let h):
            return h

        case .shed(let low, let high, let lowEdge):
            guard lowEdge.length > 1e-9 else { return low }
            // Perpendicular distance from the low edge, signed so that one side rises.
            let n = lowEdge.normal
            let distance = abs((point - lowEdge.a).dot(n))
            // The span is unknown here, so the gradient is taken over the edge's own length,
            // which is the convention the fixtures and the UI both use.
            let span = max(lowEdge.length, 1e-6)
            let t = min(max(distance / span, 0), 1)
            return low + (high - low) * t

        case .gabled(let ridgeHeight, let eaveHeight, let ridge, let halfSpan):
            guard halfSpan > 1e-9 else { return ridgeHeight }
            let distance = ridge.distance(to: point)
            let t = min(distance / halfSpan, 1)
            return ridgeHeight - (ridgeHeight - eaveHeight) * t

        case .hipped(let ridgeHeight, let eaveHeight, let flatInset, let centre):
            let distance = point.distance(to: centre)
            guard flatInset > 1e-9 else { return ridgeHeight }
            if distance <= flatInset { return ridgeHeight }
            // Falls away linearly outside the flat area; clamped so it never goes below
            // the eave.
            let t = min((distance - flatInset) / max(flatInset, 1e-6), 1)
            return ridgeHeight - (ridgeHeight - eaveHeight) * t

        case .sloped(let height, let slopes):
            return slopes.reduce(height) { min($0, $1.height(at: point) ?? $0) }
        }
    }

    /// The lowest point of the ceiling: what a wall height reading at the eaves should match.
    /// The ceiling's shape in a few words, with no figures in it.
    ///
    /// For places that already show the heights alongside and would only repeat them.
    public var shapeDescription: String {
        switch self {
        case .flat: "Flat"
        case .shed: "Sloping one way, from the low wall up to the high one"
        case .gabled: "Gabled: two slopes meeting at a ridge"
        case .hipped: "Hipped: slopes on every side rising to a ridge"
        case .sloped(_, let slopes):
            slopes.count == 1 ? "Flat, sloping down to one low wall"
                : "Flat, sloping down to the low walls in \(slopes.count) places"
        }
    }

    public var eaveHeight: Double {
        switch self {
        case .flat(let h): h
        case .shed(let low, let high, _): min(low, high)
        case .gabled(_, let eave, _, _): eave
        case .hipped(_, let eave, _, _): eave
        case .sloped(let height, let slopes): slopes.map(\.lowHeight).reduce(height, min)
        }
    }

    /// The highest point: what a reading taken straight up under the ridge should match.
    public var peakHeight: Double {
        switch self {
        case .flat(let h): h
        case .shed(let low, let high, _): max(low, high)
        case .gabled(let ridge, _, _, _): ridge
        case .hipped(let ridge, _, _, _): ridge
        case .sloped(let height, _): height
        }
    }

    public var isFlat: Bool {
        if case .flat = self { return true }
        return abs(peakHeight - eaveHeight) < 1e-6
    }

    /// `true` when the ceiling rises far enough that the room reads as double height.
    /// Used only to describe the room in the review and the reports.
    public var isCathedral: Bool {
        peakHeight - eaveHeight > 0.6
    }

    /// A short description for reports and for the review payload.
    public func describe(_ formatter: DimensionFormatter = .standard) -> String {
        switch self {
        case .flat(let h):
            return "Flat, \(formatter.bothCompact(h))"
        case .shed(let low, let high, _):
            return "Sloped, \(formatter.bothCompact(low)) rising to \(formatter.bothCompact(high))"
        case .gabled(let ridge, let eave, _, _):
            return "Cathedral, \(formatter.bothCompact(eave)) at the eaves to \(formatter.bothCompact(ridge)) at the ridge"
        case .hipped(let ridge, let eave, _, _):
            return "Tray or hipped, \(formatter.bothCompact(eave)) at the edge to \(formatter.bothCompact(ridge))"
        case .sloped(let height, _):
            return "\(formatter.bothCompact(height)), sloping to \(formatter.bothCompact(eaveHeight)) at the low walls"
        }
    }

    /// Ceiling height sampled over a room's outline, for area-weighted volume.
    public func averageHeight(over outline: [Point2], samples: Int = 12) -> Double {
        guard outline.count >= 3 else { return (eaveHeight + peakHeight) / 2 }
        if isFlat { return eaveHeight }
        let box = Polygon2.boundingBox(outline)
        var total = 0.0
        var count = 0
        for i in 0..<samples {
            for j in 0..<samples {
                let p = Point2(
                    box.min.x + (box.max.x - box.min.x) * (Double(i) + 0.5) / Double(samples),
                    box.min.y + (box.max.y - box.min.y) * (Double(j) + 0.5) / Double(samples)
                )
                guard Polygon2.contains(outline, p) else { continue }
                total += height(at: p)
                count += 1
            }
        }
        return count > 0 ? total / Double(count) : (eaveHeight + peakHeight) / 2
    }

    /// Heights along a wall, as a polyline of `(distanceAlongWall, height)` pairs.
    ///
    /// A gable wall crosses the ridge, so its top is a peak rather than a straight line.
    /// Any point where the slope changes is included, so the wall's top edge is exact
    /// rather than a chord across the apex.
    public func profile(along wall: Segment2, samples: Int = 24) -> [(distance: Double, height: Double)] {
        let length = wall.length
        guard length > 1e-9 else { return [(0, height(at: wall.a))] }

        if isFlat {
            let h = eaveHeight
            return [(0, h), (length, h)]
        }

        var breakpoints: Set<Double> = [0, length]

        // A gable wall meets the ridge at a point: include it exactly.
        if case .gabled(_, _, let ridge, _) = self {
            if let crossing = wall.lineIntersection(with: ridge) {
                let t = wall.closestParameter(to: crossing)
                if t > 1e-6, t < 1 - 1e-6 { breakpoints.insert(t * length) }
            }
        }

        // A strip begins abruptly beside a dormer: a point either side of each edge keeps the
        // step upright.
        if case .sloped(let top, let slopes) = self {
            for slope in slopes {
                for d in slope.crossings(of: wall, top: top) {
                    for near in [d - 1e-3, d, d + 1e-3] where near > 0 && near < length {
                        breakpoints.insert(near)
                    }
                }
            }
        }

        // Sample the rest, so a curved or hipped ceiling is followed closely.
        for i in 0...samples {
            breakpoints.insert(length * Double(i) / Double(samples))
        }

        let direction = wall.direction
        return breakpoints.sorted().map { d in
            (d, height(at: wall.a + direction * d))
        }
    }
}
