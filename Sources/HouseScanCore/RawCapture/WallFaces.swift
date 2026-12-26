import Foundation

extension RawRoomSnapshot {
    /// Whether the walls were reported as bare faces. RoomPlan gives every wall a thickness
    /// of nought and draws it along the side the camera saw, not down the middle.
    var wallsAreFaces: Bool {
        !walls.isEmpty && walls.allSatisfy { $0.dimensions.z <= 0.01 }
    }
}

extension Room {
    /// Moves walls recorded along their visible face back to the middle of the wall, which
    /// is what the model stores.
    ///
    /// Taking the face for the middle made every room a wall's thickness too small, and left
    /// two rooms' records of one wall nowhere they could agree.
    mutating func centreWalls() {
        guard wallsCentred != true else { return }
        wallsCentred = true
        let old = walls.map(\.raw.segment)
        let moved = walls.map { wall in
            let out = RoomPlacer.outwardNormal(of: wall.raw.segment, in: self)
                * (wall.raw.thickness / 2)
            return Segment2(a: wall.raw.start + out, b: wall.raw.end + out)
        }
        /// Where a wall's end goes: on to meet the wall it formed a corner with.
        /// A corner belongs to the nearer end only, or a stub would close up on itself.
        func end(_ i: Int, _ was: Point2, _ now: Point2, other: Point2) -> Point2 {
            let corner = old.indices.filter { j in
                j != i && old[j].lineAngle(to: old[i]) > Angle.radians(15)
            }.compactMap { j -> (Int, Double)? in
                let near = [old[j].a, old[j].b].min { $0.distance(to: was) < $1.distance(to: was) }!
                let away = near.distance(to: was)
                return away < near.distance(to: other) ? (j, away) : nil
            }.min { $0.1 < $1.1 }
            guard let corner, corner.1 < 0.3,
                  let meet = moved[i].lineIntersection(with: moved[corner.0]),
                  meet.distance(to: was) < 0.5 else { return now }
            return meet
        }
        for i in walls.indices {
            var new = Segment2(a: end(i, old[i].a, moved[i].a, other: old[i].b),
                               b: end(i, old[i].b, moved[i].b, other: old[i].a))
            // A stub shorter than the wall is thick can come out back to front.
            if (new.b - new.a).dot(old[i].direction) < 0.02 { new = moved[i] }
            for o in openings.indices where openings[o].hostWallID == walls[i].id {
                let centre = old[i].a + old[i].direction * openings[o].offsetFromWallStart
                openings[o].offsetFromWallStart = (centre - new.a).dot(new.direction)
            }
            walls[i].raw.start = new.a
            walls[i].raw.end = new.b
            walls[i].corrected = nil
        }
        scannedOutline = scannedOutline.map { Polygon2.offset($0, by: halfWall) }
    }

    /// Half the thickness of the room's walls, averaged along their length.
    var halfWall: Double {
        let length = walls.reduce(0) { $0 + $1.current.length }
        guard length > 0 else { return 0 }
        return walls.reduce(0) { $0 + $1.current.length * $1.current.thickness } / length / 2
    }

    /// The floor between the walls' inside faces.
    public var insideFloorOutline: [Point2] {
        let whole = floorOutline
        let inside = Polygon2.offset(whole, by: -halfWall)
        return Polygon2.isSimple(inside) ? inside : whole
    }

    /// Brings a room kept by an earlier version up to date from its own capture.
    public mutating func bringUpToDate(from snapshot: RawRoomSnapshot) {
        let faces = snapshot.wallsAreFaces && wallsCentred != true
        // Read afresh with the walls: where a slope stops depends on where they are.
        if faces, case .sloped = ceiling { ceiling = nil }
        if scannedOutline == nil || ceiling == nil { readShape(from: snapshot) }
        if faces { centreWalls() }
    }
}

extension Polygon2 {
    /// Every side moved outwards, or inwards when negative, meeting at the new corners.
    static func offset(_ points: [Point2], by distance: Double) -> [Point2] {
        guard points.count >= 3, distance != 0 else { return points }
        let ring = counterClockwise(points)
        return ring.indices.map { i in
            let p = ring[i]
            let into = (p - ring[(i + ring.count - 1) % ring.count]).normalized
            let away = (ring[(i + 1) % ring.count] - p).normalized
            // Going anticlockwise, outside is on the right.
            let n1 = Point2(into.y, -into.x), n2 = Point2(away.y, -away.x)
            let share = 1 + n1.dot(n2)
            // A hairpin would throw its corner far out.
            guard share > 0.2 else { return p + n1 * distance }
            return p + (n1 + n2) * (distance / share)
        }
    }
}
