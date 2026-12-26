import Foundation

/// Closes the few inches of drift between rooms scanned one after another.
///
/// Tracking wanders as the phone is carried from room to room, so a room arrives turned a
/// degree or two and a hand's breadth out. The walls and doorways it shares with its
/// neighbours say by how much. Each room is moved bodily; its own shape is left to the solver.
public enum RoomAligner {
    /// Two rooms' records of one wall.
    struct Pair {
        var moving: Wall, fixed: Wall
        /// Turn that makes them parallel, and slide along `normal` that brings them together.
        var turn: Double
        var normal: Point2, slide: Double
        var middle: Point2
        var overlap: Double
    }

    /// Further than this is not drift, and is left for a person to line up.
    static let furthest = 0.5, mostTurn = Angle.radians(5)

    /// The move that lines a room up with others already in place, or nil if nothing shows it.
    public static func move(_ room: Room, onto others: [Room]) -> PlanMove? {
        var current = room
        var turned = 0.0
        guard !pairs(room, others).isEmpty else { return nil }
        for _ in 0..<4 {
            let found = pairs(current, others)
            guard !found.isEmpty else { break }
            let total = found.reduce(0) { $0 + $1.overlap }
            let turn = total < 0.8 ? 0 : median(found.map { ($0.turn, $0.overlap * $0.overlap) })
            let pivot = found.reduce(Point2.zero) { $0 + $1.middle * $1.overlap } / total
            current.move(by: PlanMove(rotation: turn, about: pivot))
            turned += turn
            current.move(by: PlanMove(translation: slide(current, others)))
        }
        guard abs(turned) <= mostTurn else { return nil }

        let rotation = Angle.normalize(current.placement.rotation - room.placement.rotation)
        let move = PlanMove(
            rotation: rotation,
            translation: current.placement.translation
                - PlanMove.rotate(room.placement.translation, by: rotation))
        let corners = RoomPlacer.corners(room)
        let middle = corners.reduce(Point2.zero, +) / Double(max(corners.count, 1))
        guard move.apply(middle).distance(to: middle) <= furthest,
              RoomPlacer.overlap(of: current, with: others)
                  <= RoomPlacer.overlap(of: room, with: others) + 0.05
        else { return nil }
        return move
    }

    static func pairs(_ room: Room, _ others: [Room]) -> [Pair] {
        others.flatMap { other in
            room.walls.flatMap { mine -> [Pair] in
                let a = mine.raw.segment
                guard a.length > 0.4 else { return [] }
                let out = RoomPlacer.outwardNormal(of: a, in: room)
                return other.walls.compactMap { theirs in
                    let b = theirs.raw.segment
                    guard b.length > 0.4, a.lineAngle(to: b) < Angle.radians(6) else { return nil }
                    let s = (b.a - a.a).dot(a.direction), e = (b.b - a.a).dot(a.direction)
                    let from = max(min(s, e), 0), to = min(max(s, e), a.length)
                    guard to - from > 0.4 else { return nil }
                    let middle = a.a + a.direction * ((from + to) / 2)
                    let there = b.a + b.direction * (middle - b.a).dot(b.direction)
                    let slide = (there - middle).dot(out)
                    let back = RoomPlacer.outwardNormal(of: b, in: other).dot(out) < 0
                    // Two rooms cannot be inside each other, so an overlap is always drift.
                    // A gap may be a chimney or a pipe chase, so less of one is believed.
                    guard slide > (back ? -0.4 : -0.3), slide < (back ? 0.2 : 0.3) else { return nil }
                    var turn = a.angle(to: b)
                    if turn > .pi / 2 { turn -= .pi } else if turn < -.pi / 2 { turn += .pi }
                    return Pair(moving: mine, fixed: theirs, turn: turn, normal: out,
                                slide: slide, middle: middle, overlap: to - from)
                }
            }
        }
    }

    /// The slide most of the evidence agrees on, each way separately: one wall that belongs
    /// to something else must not drag the room by a share of its error.
    private static func slide(_ room: Room, _ others: [Room]) -> Point2 {
        var votes = pairs(room, others).map { (way: $0.normal, by: $0.slide, weight: $0.overlap) }
        votes += doorways(room, others)
        guard let base = votes.max(by: { $0.weight < $1.weight })?.way else { return .zero }
        var out = Point2.zero
        for axis in [base, base.perpendicular] {
            let along = votes.compactMap { vote -> (by: Double, weight: Double)? in
                let d = vote.way.dot(axis)
                return abs(d) > 0.9 ? (vote.by * (d < 0 ? -1 : 1), vote.weight) : nil
            }
            func near(_ x: Double) -> [(by: Double, weight: Double)] {
                along.filter { abs($0.by - x) < 0.05 }
            }
            func weight(_ v: [(by: Double, weight: Double)]) -> Double { v.reduce(0) { $0 + $1.weight } }
            guard let best = along.max(by: { a, b in
                let wa = weight(near(a.by)), wb = weight(near(b.by))
                return wa == wb ? abs(a.by) > abs(b.by) : wa < wb
            }) else { continue }
            let agreed = near(best.by)
            out = out + axis * (agreed.reduce(0) { $0 + $1.by * $1.weight } / weight(agreed))
        }
        return out
    }

    /// A doorway both rooms saw says where they meet along the wall, which the wall cannot.
    private static func doorways(
        _ room: Room, _ others: [Room]
    ) -> [(way: Point2, by: Double, weight: Double)] {
        room.openings.filter { $0.kind != .window }.compactMap { mine in
            guard let a = RoomPlacer.doorway(mine.id, in: room) else { return nil }
            let seen = others.flatMap { other in
                other.openings.filter { $0.kind != .window && abs($0.width - mine.width) < 0.25 }
                    .compactMap { RoomPlacer.doorway($0.id, in: other) }
            }.filter { abs($0.outward.dot(a.outward)) > 0.95 && $0.centre.distance(to: a.centre) < 0.45 }
            guard let b = seen.min(by: {
                $0.centre.distance(to: a.centre) < $1.centre.distance(to: a.centre)
            }) else { return nil }
            let way = a.outward.perpendicular
            return (way, (b.centre - a.centre).dot(way), 1)
        }
    }

    private static func median(_ values: [(Double, Double)]) -> Double {
        let sorted = values.sorted { $0.0 < $1.0 }
        let half = sorted.reduce(0) { $0 + $1.1 } / 2
        var sum = 0.0
        for (value, weight) in sorted {
            sum += weight
            if sum >= half { return value }
        }
        return 0
    }
}

extension Level {
    /// The level with each room moved to meet the ones before it.
    func aligned() -> Level {
        var out = self
        for i in out.rooms.indices.dropFirst() where out.rooms[i].placement.confident {
            let before = out.rooms[..<i].filter(\.placement.confident)
            guard let move = RoomAligner.move(out.rooms[i], onto: before) else { continue }
            let names = out.rooms[i].walls.map(\.label)
            out.rooms[i].move(by: move)
            // A degree's turn must not swap "North wall 2" and "North wall 3".
            for w in names.indices { out.rooms[i].walls[w].label = names[w] }
        }
        return out
    }

    /// Walls two rooms both recorded, for the solver to hold to one line.
    func sharedWalls() -> [InterRoomLink] {
        rooms.indices.flatMap { i in
            rooms[..<i].flatMap { other in
                RoomAligner.pairs(rooms[i], [other])
                    .filter { abs($0.slide) < 0.12 && abs($0.turn) < Angle.radians(4) }
                    .map { pair in
                        // The shorter is held to the longer: its line is the better known.
                        let mine = pair.moving.raw.length > pair.fixed.raw.length
                        return InterRoomLink(
                            kind: .sharedWall,
                            roomA: mine ? rooms[i].id : other.id, roomB: mine ? other.id : rooms[i].id,
                            wallA: mine ? pair.moving.id : pair.fixed.id,
                            wallB: mine ? pair.fixed.id : pair.moving.id)
                    }
            }
        }
    }

    /// The openings in a wall, with those only the room on its other side recorded.
    ///
    /// Both rooms keep a copy of the wall between them. A door cut in one copy and not the
    /// other is a door bricked up from behind.
    public func openings(through wall: Wall, of room: Room) -> [Opening] {
        var out = room.openings(onWall: wall.id)
        let g = wall.current
        for other in rooms where other.id != room.id {
            for opening in other.openings {
                guard let host = other.wall(id: opening.hostWallID)?.current,
                      host.segment.lineAngle(to: g.segment) < Angle.radians(3) else { continue }
                let from = host.start + host.direction * opening.offsetFromWallStart - g.start
                let along = from.dot(g.direction)
                guard abs(from.dot(g.normal)) < 0.06, along > 0, along < g.length,
                      !out.contains(where: {
                          abs($0.offsetFromWallStart - along) < ($0.width + opening.width) / 2
                      }) else { continue }
                var seen = opening
                seen.hostWallID = wall.id
                seen.offsetFromWallStart = along
                out.append(seen)
            }
        }
        return out
    }
}

extension Project {
    /// The house with its rooms drawn together, ready to be solved.
    ///
    /// Worked out each time and never stored, so the scans stay as they were taken, and
    /// lining a room up again by hand starts from where it really was.
    public func aligned() -> Project {
        var out = self
        out.levels = levels.map { $0.aligned() }
        let known = Set(links.flatMap { [$0.wallA, $0.wallB] })
        out.links += out.levels.flatMap { $0.sharedWalls() }
            .filter { !(known.contains($0.wallA) && known.contains($0.wallB)) }
        return out
    }
}
