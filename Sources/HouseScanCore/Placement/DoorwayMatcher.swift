import Foundation

/// A way of hanging one group of rooms on another by a doorway both saw.
public struct DoorwayMatch: Sendable, Identifiable {
    public var id: String { "\(opening)\(target)" }
    /// The doorway of the rooms being moved, and the one it is taken to be.
    public var opening: OpeningID, room: RoomID
    public var target: OpeningID, anchor: RoomID
    public var move: PlanMove
    /// Lower is more believable.
    public var cost: Double
}

extension RoomPlacer {
    /// Every doorway pairing, most believable first.
    ///
    /// Nearly every door in a house is the same size, so size alone settles little. What
    /// does is that two rooms cannot occupy the same floor, and that a window cannot look
    /// into the next room.
    ///
    /// - Parameter keepsHeading: the rooms came from one session, whose origin may have
    ///   slid but which kept its compass; pairings that need a turn are then doubtful.
    public static func matches(
        placing moving: [Room], against fixed: [Room], keepsHeading: Bool = false
    ) -> [DoorwayMatch] {
        let floors = fixed.map { WallLoop.outline(of: $0.walls.map(\.raw.segment)) }
            .filter { $0.count >= 3 }
        let samples = moving.flatMap(floorSamples)
        let theirs = fixed.flatMap { room in doorways(of: room).map { (room, $0) } }
        var out: [DoorwayMatch] = []

        for room in moving {
            for mine in doorways(of: room) {
                for (anchor, other) in theirs {
                    guard let move = match(opening: mine.id, of: room, to: other.id, of: anchor)
                    else { continue }
                    var cost = abs(mine.width - other.width) / 0.15
                        + abs(mine.height - other.height) / 0.3
                    let inside = samples.filter { p in
                        let q = move.apply(p)
                        return floors.contains { Polygon2.contains($0, q) }
                    }.count
                    cost += 25 * Double(inside) / Double(max(samples.count, 1))
                    cost += openingsCost(moving, move, except: mine.id, floors, theirs)
                    if keepsHeading {
                        cost += min(abs(Angle.normalize(move.rotation)) / Angle.radians(10), 4)
                    }
                    out.append(DoorwayMatch(opening: mine.id, room: room.id, target: other.id,
                                            anchor: anchor.id, move: move, cost: cost))
                }
            }
        }
        return out.sorted { $0.cost < $1.cost }
    }

    private static func doorways(of room: Room) -> [Opening] {
        room.openings.filter { $0.kind != .window }
    }

    /// Agreement and contradiction from the other openings, once moved.
    private static func openingsCost(
        _ moving: [Room], _ move: PlanMove, except: OpeningID,
        _ floors: [[Point2]], _ theirs: [(Room, Opening)]
    ) -> Double {
        var cost = 0.0
        for room in moving {
            for opening in room.openings where opening.id != except {
                guard let d = doorway(opening.id, in: room) else { continue }
                let centre = move.apply(d.centre)
                let outward = PlanMove.rotate(d.outward, by: move.rotation)
                if opening.kind == .window {
                    let beyond = centre + outward * 0.6
                    if floors.contains(where: { Polygon2.contains($0, beyond) }) { cost += 3 }
                } else if theirs.contains(where: { pair in
                    guard let t = doorway(pair.1.id, in: pair.0) else { return false }
                    return t.centre.distance(to: centre) < 0.4 && t.outward.dot(outward) < -0.8
                }) {
                    // A second doorway falling into place is hard to do by accident.
                    cost -= 3
                }
            }
        }
        return cost
    }

    /// Points spread over a room's floor, a little in from its walls so that rooms which
    /// merely share a wall do not count as overlapping.
    static func floorSamples(_ room: Room) -> [Point2] {
        let outline = WallLoop.outline(of: room.walls.map(\.raw.segment))
        guard outline.count >= 3 else { return [] }
        let box = Polygon2.boundingBox(outline)
        let step = max(max(box.max.x - box.min.x, box.max.y - box.min.y) / 16, 0.1)
        let edge = 0.25
        var out: [Point2] = []
        for x in stride(from: box.min.x + step / 2, to: box.max.x, by: step) {
            for y in stride(from: box.min.y + step / 2, to: box.max.y, by: step) {
                let p = Point2(x, y)
                let around = [p, p + Point2(edge, 0), p - Point2(edge, 0),
                              p + Point2(0, edge), p - Point2(0, edge)]
                if around.allSatisfy({ Polygon2.contains(outline, $0) }) { out.append(p) }
            }
        }
        return out
    }

    /// How much of `room`'s floor lies inside the others, 0 to 1.
    public static func overlap(of room: Room, with others: [Room]) -> Double {
        let samples = floorSamples(room)
        guard !samples.isEmpty else { return 0 }
        let floors = others.map { WallLoop.outline(of: $0.walls.map(\.raw.segment)) }
            .filter { $0.count >= 3 }
        return Double(samples.filter { p in floors.contains { Polygon2.contains($0, p) } }.count)
            / Double(samples.count)
    }
}

extension Level {
    /// Rooms said to be lined up with an earlier one from the same visit, whose own
    /// measurements say otherwise: a floor at another height, or the same floor twice.
    ///
    /// A sunken room is caught by this too. It is asked about once and then believed.
    public var doubtfulRooms: [Room] {
        rooms.indices.compactMap { i in
            let room = rooms[i]
            guard let frame = room.captureFrameID, room.placement.confident,
                  room.placement.method == .continuousSession else { return nil }
            let earlier = rooms[..<i].filter { $0.captureFrameID == frame }
            guard !earlier.isEmpty else { return nil }
            let nearest = earlier.compactMap { other in
                room.captureFloorHeight.flatMap { a in
                    other.captureFloorHeight.map { abs(a - $0) }
                }
            }.min() ?? 0
            return nearest > 0.12 || RoomPlacer.overlap(of: room, with: earlier) > 0.15
                ? room : nil
        }
    }
}

extension Project {
    /// Takes a room out of the frame it was wrongly filed under, so that it can be moved on
    /// its own. Rooms scanned after it were measured from the same shifted origin, so they
    /// go with it.
    public mutating func separate(_ id: RoomID) {
        guard let level = levelContaining(roomID: id), let l = levelIndex(level.id),
              let r = level.rooms.firstIndex(where: { $0.id == id }),
              let old = level.rooms[r].captureFrameID else { return }
        let new = UUID()
        let since = level.rooms[r].scannedAt ?? .distantFuture
        let floor = level.rooms[r].captureFloorHeight ?? 0
        var names: Set<String> = []
        for i in level.rooms.indices where level.rooms[i].captureFrameID == old {
            let other = level.rooms[i]
            let follows = i > r && (other.scannedAt ?? .distantPast) >= since
                && abs((other.captureFloorHeight ?? .infinity) - floor) < 0.12
            guard i == r || follows else { continue }
            levels[l].rooms[i].captureFrameID = new
            names.insert(other.name)
        }
        // The map was saved after the last room, so it is in that room's coordinates.
        if var maps = levels[l].worldMaps {
            for m in maps.indices where maps[m].frameID == old && names.contains(maps[m].lastRoomName) {
                maps[m].frameID = new
            }
            levels[l].worldMaps = maps
        }
        modifiedAt = Date()
    }
}
