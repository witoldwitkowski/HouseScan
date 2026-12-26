import Foundation

// Keeping rooms in one coordinate frame while ARKit moves its zero.
//
// RoomPlan can shift the AR session's origin when a second capture starts. Tracking is not
// lost — the phone still knows where it is — but every number after the shift is measured
// from somewhere else. Two rooms either side of a doorway were saved 5.5 m apart that way,
// and marked as lined up. So the shift is measured and undone, never assumed to be nothing.

extension Mat4 {
    public static func * (a: Mat4, b: Mat4) -> Mat4 {
        var out = Mat4.identity
        for c in 0..<4 {
            for r in 0..<4 {
                out[c, r] = (0..<4).reduce(0) { $0 + a[$1, r] * b[c, $1] }
            }
        }
        return out
    }

    public func apply(_ p: Point3) -> Point3 {
        xAxis * p.x + yAxis * p.y + zAxis * p.z + translation
    }

    /// The inverse, for a transform that only turns and slides.
    public var rigidInverse: Mat4 {
        var out = Mat4.identity
        for c in 0..<3 { for r in 0..<3 { out[c, r] = self[r, c] } }
        let t = out.xAxis * translation.x + out.yAxis * translation.y + out.zAxis * translation.z
        out[3, 0] = -t.x; out[3, 1] = -t.y; out[3, 2] = -t.z
        return out
    }

    /// The same relation, as far as anything near `here` could tell.
    public func isNearly(_ other: Mat4, at here: Point3) -> Bool {
        FrameContinuity.isSame(self, other, here)
    }

    /// Only the turn about the vertical and the slide. Both frames know which way is up from
    /// gravity, so any tilt between them is noise, and over ten metres noise moves walls.
    ///
    /// `pivot` is the point, in the source frame, that is kept exactly where it was sent.
    public func levelled(about pivot: Point3 = Point3(0, 0, 0)) -> Mat4 {
        var out = Mat4.surface(centre: Point3(0, 0, 0), yaw: yawAroundVertical)
        let t = apply(pivot) - out.apply(pivot)
        out[3, 0] = t.x; out[3, 1] = t.y; out[3, 2] = t.z
        return out
    }
}

/// The turn and slide between two sets of matched points, ignoring the ones that disagree.
public struct RigidFit: Sendable {
    public var transform: Mat4
    /// How many matched points agree with it, and what share of all of them that is.
    public var agreeing: Int
    public var share: Double

    /// Points further than this from where the fit sends them do not count as agreeing.
    static let tolerance = 0.15

    public var isTrustworthy: Bool { agreeing >= 40 && share >= 0.5 }

    /// Fits `target ≈ transform · source`.
    public static func between(
        _ source: [UInt64: Point3], _ target: [UInt64: Point3]
    ) -> RigidFit? {
        // Sorted, so the same scan always gives the same answer.
        let shared = source.keys.filter { target[$0] != nil }.sorted()
        guard shared.count >= 8 else { return nil }
        // A map of a floor holds a hundred thousand points; two thousand settle it as well.
        let every = max(shared.count / 2000, 1)
        let pairs = stride(from: 0, to: shared.count, by: every).compactMap { i in
            source[shared[i]].flatMap { a in target[shared[i]].map { (a, $0) } }
        }

        var best: (transform: Mat4, count: Int)?
        // Two far-apart matches give a candidate; the most agreed-with candidate wins.
        let n = pairs.count
        for trial in 0..<120 {
            let a = pairs[(trial &* 7919) % n], b = pairs[(trial &* 104_729 &+ n / 2) % n]
            let from = PlanProjection.plan(b.0 - a.0), to = PlanProjection.plan(b.1 - a.1)
            guard from.length > 0.5, abs(from.length - to.length) < 0.2 else { continue }
            let candidate = solve([a, b])
            let count = pairs.reduce(0) { $0 + (agrees($1, candidate) ? 1 : 0) }
            if count > (best?.count ?? 0) { best = (candidate, count) }
        }
        guard var transform = best?.transform else { return nil }
        for _ in 0..<3 {
            let inliers = pairs.filter { agrees($0, transform) }
            guard inliers.count >= 2 else { break }
            transform = solve(inliers)
        }
        let agreeing = pairs.filter { agrees($0, transform) }.count
        return RigidFit(transform: transform, agreeing: agreeing,
                        share: Double(agreeing) / Double(n))
    }

    private static func agrees(_ pair: (Point3, Point3), _ t: Mat4) -> Bool {
        let d = t.apply(pair.0) - pair.1
        return d.x * d.x + d.y * d.y + d.z * d.z < tolerance * tolerance
    }

    private static func solve(_ pairs: [(Point3, Point3)]) -> Mat4 {
        let k = 1 / Double(pairs.count)
        let a = pairs.reduce(Point3(0, 0, 0)) { $0 + $1.0 } * k
        let b = pairs.reduce(Point3(0, 0, 0)) { $0 + $1.1 } * k
        var dot = 0.0, cross = 0.0
        for (p, q) in pairs {
            let u = PlanProjection.plan(p - a), v = PlanProjection.plan(q - b)
            dot += u.dot(v)
            cross += u.cross(v)
        }
        var out = Mat4.surface(centre: Point3(0, 0, 0), yaw: atan2(cross, dot))
        let t = b - out.apply(a)
        out[3, 0] = t.x; out[3, 1] = t.y; out[3, 2] = t.z
        return out
    }
}

/// Decides how the session's coordinates relate to the visit's, from whatever is known.
public enum FrameContinuity: Sendable, Equatable {
    /// Coordinates from the session go through this to join the earlier rooms.
    case known(Mat4)
    /// Nothing vouches for it. The room must not be called lined up.
    case unknown

    /// - Parameters:
    ///   - previous: the relation while the last room was scanned.
    ///   - marker: what an anchor left at the end of the last room implies now.
    ///   - points: what features seen in both rooms' maps imply.
    ///   - jumped: the camera moved further between two looks than anybody can walk.
    ///   - here: where the phone is, in session coordinates.
    public static func resolve(
        previous: Mat4, marker: Mat4?, points: RigidFit?, jumped: Bool, here: Point3
    ) -> FrameContinuity {
        // The points are measurements of the house itself, so they outrank everything.
        if let points, points.isTrustworthy {
            return .known(settled(points.transform, previous, here))
        }
        if let marker {
            let moved = !isSame(marker, previous, here)
            // A marker that sat still while the camera leapt was not carried along by the
            // shift, and knows nothing.
            if moved || !jumped { return .known(settled(marker, previous, here)) }
        }
        return jumped || marker == nil ? .unknown : .known(previous)
    }

    /// Small disagreements are ARKit tidying up its own drift, not a new origin, and
    /// swapping one for the other would only add noise.
    static func isSame(_ a: Mat4, _ b: Mat4, _ here: Point3) -> Bool {
        let d = a.apply(here) - b.apply(here)
        let turn = Angle.normalize(a.yawAroundVertical - b.yawAroundVertical)
        return (d.x * d.x + d.y * d.y + d.z * d.z).squareRoot() < 0.25
            && abs(turn) < Angle.radians(2)
    }

    private static func settled(_ new: Mat4, _ previous: Mat4, _ here: Point3) -> Mat4 {
        isSame(new, previous, here) ? previous : new.levelled(about: here)
    }
}

/// Notices the camera being in two places at once.
public struct JumpWatch: Sendable {
    private var last: (position: Point3, time: Double)?
    public private(set) var jumped = false

    public init() {}

    public mutating func look(at position: Point3, time: Double) {
        defer { last = (position, time) }
        guard let last, time > last.time else { return }
        // Nobody scans at a run; the allowance on top is ARKit correcting its own drift.
        if position.distance(to: last.position) > 1 + 3 * (time - last.time) { jumped = true }
    }

    /// Forgets the verdict but not where the camera was, which is what the next look needs.
    public mutating func clear() { jumped = false }
}

extension RawRoomSnapshot {
    /// The same capture in other coordinates.
    public func moved(by move: Mat4) -> RawRoomSnapshot {
        guard move != .identity else { return self }
        var out = self
        func shift(_ list: inout [RawSurface]) {
            for i in list.indices { list[i].transform = move * list[i].transform }
        }
        shift(&out.walls); shift(&out.doors); shift(&out.windows)
        shift(&out.openings); shift(&out.floors)
        for i in out.objects.indices { out.objects[i].transform = move * out.objects[i].transform }
        return out
    }
}
