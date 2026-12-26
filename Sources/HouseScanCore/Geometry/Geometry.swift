import Foundation

/// A 2-D point/vector in the level's floor plane (metres). X is east, Y is north.
public struct Point2: Hashable, Codable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }

    public static let zero = Point2(0, 0)

    public static func + (a: Point2, b: Point2) -> Point2 { Point2(a.x + b.x, a.y + b.y) }
    public static func - (a: Point2, b: Point2) -> Point2 { Point2(a.x - b.x, a.y - b.y) }
    public static func * (a: Point2, s: Double) -> Point2 { Point2(a.x * s, a.y * s) }
    public static func * (s: Double, a: Point2) -> Point2 { a * s }
    public static func / (a: Point2, s: Double) -> Point2 { Point2(a.x / s, a.y / s) }
    public static prefix func - (a: Point2) -> Point2 { Point2(-a.x, -a.y) }

    public var length: Double { (x * x + y * y).squareRoot() }
    public var lengthSquared: Double { x * x + y * y }

    public func distance(to other: Point2) -> Double { (self - other).length }

    public var normalized: Point2 {
        let l = length
        return l < 1e-12 ? .zero : self / l
    }

    public func dot(_ other: Point2) -> Double { x * other.x + y * other.y }
    /// 2-D cross product (z component of the 3-D cross product).
    public func cross(_ other: Point2) -> Double { x * other.y - y * other.x }

    /// Rotated 90° counter-clockwise.
    public var perpendicular: Point2 { Point2(-y, x) }

    /// Angle in radians from the +X axis, in (-π, π].
    public var angle: Double { atan2(y, x) }
}

/// A 3-D point (metres). Y is up, matching ARKit/RoomPlan convention at the capture layer.
public struct Point3: Hashable, Codable, Sendable {
    public var x: Double
    public var y: Double
    public var z: Double
    public init(x: Double, y: Double, z: Double) { self.x = x; self.y = y; self.z = z }
    public init(_ x: Double, _ y: Double, _ z: Double) { self.x = x; self.y = y; self.z = z }
    public static let zero = Point3(0, 0, 0)

    public static func + (a: Point3, b: Point3) -> Point3 { Point3(a.x + b.x, a.y + b.y, a.z + b.z) }
    public static func - (a: Point3, b: Point3) -> Point3 { Point3(a.x - b.x, a.y - b.y, a.z - b.z) }
    public static func * (a: Point3, s: Double) -> Point3 { Point3(a.x * s, a.y * s, a.z * s) }

    public var length: Double { (x * x + y * y + z * z).squareRoot() }
    public func distance(to other: Point3) -> Double { (self - other).length }
}

/// A 2-D line segment, used for walls in plan view.
public struct Segment2: Hashable, Codable, Sendable {
    public var a: Point2
    public var b: Point2
    public init(a: Point2, b: Point2) { self.a = a; self.b = b }

    public var length: Double { a.distance(to: b) }
    public var direction: Point2 { (b - a).normalized }
    public var midpoint: Point2 { (a + b) * 0.5 }
    public var normal: Point2 { direction.perpendicular }

    /// Parameter `t` in [0,1] along the segment for the closest point to `p`.
    public func closestParameter(to p: Point2) -> Double {
        let ab = b - a
        let denom = ab.lengthSquared
        if denom < 1e-18 { return 0 }
        return min(max((p - a).dot(ab) / denom, 0), 1)
    }

    public func closestPoint(to p: Point2) -> Point2 {
        a + (b - a) * closestParameter(to: p)
    }

    public func distance(to p: Point2) -> Double { closestPoint(to: p).distance(to: p) }

    public func point(at t: Double) -> Point2 { a + (b - a) * t }

    /// Signed angle between this segment's direction and another's, in radians.
    public func angle(to other: Segment2) -> Double {
        let d1 = direction, d2 = other.direction
        return atan2(d1.cross(d2), d1.dot(d2))
    }

    /// Smallest angle between the two lines (ignoring direction), in radians, in [0, π/2].
    public func lineAngle(to other: Segment2) -> Double {
        var a = abs(angle(to: other))
        if a > .pi / 2 { a = .pi - a }
        return a
    }

    /// Infinite-line intersection. Nil when near-parallel.
    public func lineIntersection(with other: Segment2, tolerance: Double = 1e-9) -> Point2? {
        let r = b - a
        let s = other.b - other.a
        let denom = r.cross(s)
        if abs(denom) < tolerance { return nil }
        let t = (other.a - a).cross(s) / denom
        return a + r * t
    }
}

public enum Polygon2 {
    /// Shoelace area; positive when the ring is counter-clockwise.
    public static func signedArea(_ pts: [Point2]) -> Double {
        guard pts.count >= 3 else { return 0 }
        var sum = 0.0
        for i in 0..<pts.count {
            let p = pts[i], q = pts[(i + 1) % pts.count]
            sum += p.cross(q)
        }
        return sum / 2
    }

    public static func area(_ pts: [Point2]) -> Double { abs(signedArea(pts)) }

    public static func centroid(_ pts: [Point2]) -> Point2 {
        guard !pts.isEmpty else { return .zero }
        let a = signedArea(pts)
        if abs(a) < 1e-12 {
            // Degenerate: fall back to the mean of the vertices.
            let s = pts.reduce(Point2.zero, +)
            return s / Double(pts.count)
        }
        var cx = 0.0, cy = 0.0
        for i in 0..<pts.count {
            let p = pts[i], q = pts[(i + 1) % pts.count]
            let f = p.cross(q)
            cx += (p.x + q.x) * f
            cy += (p.y + q.y) * f
        }
        return Point2(cx / (6 * a), cy / (6 * a))
    }

    public static func perimeter(_ pts: [Point2]) -> Double {
        guard pts.count >= 2 else { return 0 }
        var total = 0.0
        for i in 0..<pts.count {
            total += pts[i].distance(to: pts[(i + 1) % pts.count])
        }
        return total
    }

    public static func contains(_ pts: [Point2], _ p: Point2) -> Bool {
        guard pts.count >= 3 else { return false }
        var inside = false
        var j = pts.count - 1
        for i in 0..<pts.count {
            let pi = pts[i], pj = pts[j]
            if (pi.y > p.y) != (pj.y > p.y) {
                let t = (p.y - pi.y) / (pj.y - pi.y)
                if p.x < pi.x + t * (pj.x - pi.x) { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    /// Ensures counter-clockwise winding.
    public static func counterClockwise(_ pts: [Point2]) -> [Point2] {
        signedArea(pts) < 0 ? pts.reversed() : pts
    }

    public static func boundingBox(_ pts: [Point2]) -> (min: Point2, max: Point2) {
        guard let first = pts.first else { return (.zero, .zero) }
        var lo = first, hi = first
        for p in pts {
            lo.x = min(lo.x, p.x); lo.y = min(lo.y, p.y)
            hi.x = max(hi.x, p.x); hi.y = max(hi.y, p.y)
        }
        return (lo, hi)
    }
}

public enum Angle {
    public static func degrees(_ radians: Double) -> Double { radians * 180 / .pi }
    public static func radians(_ degrees: Double) -> Double { degrees * .pi / 180 }
    /// Wraps to (-π, π].
    public static func normalize(_ radians: Double) -> Double {
        var a = radians.remainder(dividingBy: 2 * .pi)
        if a <= -.pi { a += 2 * .pi }
        if a > .pi { a -= 2 * .pi }
        return a
    }
}

extension Polygon2 {
    /// Whether no two sides cross.
    public static func isSimple(_ pts: [Point2]) -> Bool {
        let n = pts.count
        guard n > 3 else { return n == 3 }
        for i in 0..<n {
            for j in (i + 1)..<n where j != i + 1 && (j + 1) % n != i {
                let p = pts[i], r = pts[(i + 1) % n] - p
                let q = pts[j], s = pts[(j + 1) % n] - q
                let d = r.cross(s)
                guard abs(d) > 1e-12 else { continue }
                let t = (q - p).cross(s) / d, u = (q - p).cross(r) / d
                if t > 1e-6, t < 1 - 1e-6, u > 1e-6, u < 1 - 1e-6 { return false }
            }
        }
        return true
    }

    /// Whether every corner can be seen from the middle.
    public static func isFan(_ pts: [Point2]) -> Bool {
        let ring = counterClockwise(pts), middle = centroid(ring)
        return ring.indices.allSatisfy { i in
            (ring[i] - middle).cross(ring[(i + 1) % ring.count] - middle) > -1e-9
        }
    }

    /// Cuts a polygon into triangles by clipping ears. A fan from the middle, which is what
    /// this replaces, spills outside any room that is not convex.
    public static func triangles(_ pts: [Point2]) -> [[Point2]] {
        var ring = counterClockwise(pts)
        var out: [[Point2]] = []
        while ring.count > 3 {
            let n = ring.count
            let ear = (0..<n).first { i in
                let a = ring[(i + n - 1) % n], b = ring[i], c = ring[(i + 1) % n]
                guard (b - a).cross(c - b) > 1e-12 else { return false }
                return !ring.contains { p in
                    guard p != a, p != b, p != c else { return false }
                    return (b - a).cross(p - a) >= 0 && (c - b).cross(p - b) >= 0
                        && (a - c).cross(p - c) >= 0
                }
            }
            // A ring that crosses itself can run out of ears; drop a corner rather than loop.
            let i = ear ?? 0
            if ear != nil { out.append([ring[(i + n - 1) % n], ring[i], ring[(i + 1) % n]]) }
            ring.remove(at: i)
        }
        if ring.count == 3 { out.append(ring) }
        return out
    }

    /// The part of a convex polygon on the side of a line that `normal` points to.
    public static func clip(_ pts: [Point2], at point: Point2, normal: Point2) -> [Point2] {
        var out: [Point2] = []
        for i in pts.indices {
            let a = pts[i], b = pts[(i + 1) % pts.count]
            let da = (a - point).dot(normal), db = (b - point).dot(normal)
            if da >= 0 { out.append(a) }
            if (da > 0 && db < 0) || (da < 0 && db > 0) { out.append(a + (b - a) * (da / (da - db))) }
        }
        return out
    }
}
