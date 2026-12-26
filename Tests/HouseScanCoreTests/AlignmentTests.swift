import Foundation
import Testing
@testable import HouseScanCore

/// Two rooms scanned as RoomPlan reports them: bare faces, with the wall between them known
/// only as the gap.
@Suite("Rooms meet at their walls")
struct AlignmentTests {
    private let t = 0.1143

    private func surface(
        _ a: Point2, _ b: Point2, _ kind: RawSurfaceCategory = .wall, width: Double? = nil
    ) -> RawSurface {
        let d = (b - a).normalized, m = (a + b) * 0.5
        return RawSurface(
            category: kind,
            dimensions: Point3(width ?? a.distance(to: b), kind == .wall ? 2.4 : 2.0, 0),
            transform: Mat4.surface(
                centre: PlanProjection.world(m, elevation: kind == .wall ? 1.2 : 1.0),
                yaw: d.angle))
    }

    private func room(
        _ name: String, _ low: Point2, _ high: Point2, doorAt door: Point2? = nil
    ) -> Room {
        let c = [low, Point2(high.x, low.y), high, Point2(low.x, high.y)]
        var s = RawRoomSnapshot(identifier: UUID())
        s.walls = c.indices.map { surface(c[$0], c[($0 + 1) % 4]) }
        if let door {
            s.doors = [surface(door - Point2(0, 0.4), door + Point2(0, 0.4), .door(isOpen: true))]
        }
        return CanonicalMapper().room(from: s, name: name)
    }

    /// A 4 x 3 room, and a longer one through the wall to its east.
    private func pair(drift: PlanMove = PlanMove()) -> Project {
        let a = room("A", Point2(0, 0), Point2(4, 3), doorAt: Point2(4, 1.5))
        var b = room("B", Point2(4 + t, -1), Point2(8, 5), doorAt: Point2(4 + t, 1.5))
        b.move(by: drift)
        return Project(name: "Pair", levels: [Level(name: "One", rooms: [a, b])])
    }

    private func gap(_ level: Level) -> Double {
        let a = level.rooms[0].walls.map(\.current.segment).max { $0.midpoint.x < $1.midpoint.x }!
        let b = level.rooms[1].walls.map(\.current.segment).min { $0.midpoint.x < $1.midpoint.x }!
        return max(abs((a.a - b.a).dot(b.normal)), abs((a.b - b.a).dot(b.normal)))
    }

    @Test("A room is as big inside as the faces the scanner drew")
    func insideIsWhatWasSeen() {
        let a = room("A", Point2(0, 0), Point2(4, 3), doorAt: Point2(4, 1.5))
        #expect(abs(a.floorAreaSquareMetres - 12) < 0.001)
        let inside = InsideDimensions(level: Level(name: "One", rooms: [a]))
        let lengths = a.walls.compactMap { inside.insideLength(wall: $0.id, room: a.id) }.sorted()
        #expect(abs(lengths[0] - 3) < 0.001 && abs(lengths[3] - 4) < 0.001)
        // The door has not moved, though its wall now starts further back.
        let door = RoomPlacer.doorway(a.openings[0].id, in: a)!
        #expect(door.centre.distance(to: Point2(4 + t / 2, 1.5)) < 0.001)
    }

    @Test("A piece of wall reported twice does not cost the room its floor")
    func repeatedPiece() {
        let c = [Point2(0, 0), Point2(4, 0), Point2(4, 3), Point2(0, 3)]
        for piece in [(Point2(4, 0.18), Point2(4, 0)), (Point2(4, 0), Point2(4, 0.18))] {
            var s = RawRoomSnapshot(identifier: UUID())
            s.walls = c.indices.map { surface(c[$0], c[($0 + 1) % 4]) } + [surface(piece.0, piece.1)]
            let room = CanonicalMapper().room(from: s, name: "A")
            #expect(abs(room.floorAreaSquareMetres - 12) < 0.05)
        }
    }

    @Test("Bringing a kept room up to date is done once")
    func once() {
        var a = room("A", Point2(0, 0), Point2(4, 3))
        let was = a.walls.map(\.raw)
        a.centreWalls()
        #expect(a.walls.map(\.raw) == was)
    }

    @Test("Drift is taken out, however the room was turned or pushed", arguments: [
        PlanMove(rotation: 0.04, about: Point2(6, 2), then: Point2(-0.12, 0.10)),
        PlanMove(rotation: -0.03, about: Point2(6, 2), then: Point2(0.10, -0.15)),
        PlanMove(translation: Point2(-0.2, 0)),
    ])
    func driftGoes(drift: PlanMove) {
        let truth = pair()
        var drifted = truth
        drifted.levels[0].rooms[1].move(by: drift)
        let level = drifted.aligned().levels[0]
        for (a, b) in zip(truth.levels[0].rooms[1].walls, level.rooms[1].walls) {
            #expect(a.raw.start.distance(to: b.raw.start) < 0.01)
            #expect(a.raw.end.distance(to: b.raw.end) < 0.01)
        }
        // The scans themselves are untouched.
        #expect(gap(drifted.levels[0]) > 0.05)
    }

    @Test("The solver holds a short wall to the long one it is part of")
    func oneLine() {
        // Too little turn in one wall alone to be worth trusting, but it must still close.
        var project = pair(drift: PlanMove(rotation: 0.05, about: Point2(4, 1.5)))
        project = project.aligned()
        let solved = CorrectionSolver().correct(level: project.levels[0], links: project.links).level
        #expect(!project.links.isEmpty)
        #expect(gap(solved) < 0.01)
    }

    @Test("Rooms that are apart, or not yet lined up, are left where they are")
    func leftAlone() {
        let apart = pair(drift: PlanMove(translation: Point2(0.6, 0)))
        #expect(apart.aligned().levels[0].rooms[1].walls.map(\.raw)
                == apart.levels[0].rooms[1].walls.map(\.raw))
        var unsure = pair(drift: PlanMove(translation: Point2(-0.1, 0)))
        unsure.levels[0].rooms[1].placement.confident = false
        #expect(unsure.aligned().levels[0].rooms[1].walls.map(\.raw)
                == unsure.levels[0].rooms[1].walls.map(\.raw))
    }

    @Test("Lining up twice changes nothing more")
    func settles() {
        let once = pair(drift: PlanMove(rotation: 0.03, translation: Point2(-0.1, 0.05))).aligned()
        let twice = once.aligned()
        for (a, b) in zip(once.levels[0].rooms[1].walls, twice.levels[0].rooms[1].walls) {
            #expect(a.raw.start.distance(to: b.raw.start) < 0.002)
        }
        #expect(once.links.count == twice.links.count)
    }

    @Test("A door only one room saw is cut through both copies of the wall")
    func doorsGoThrough() {
        var project = pair()
        project.levels[0].rooms[1].openings = []
        let level = project.levels[0], b = level.rooms[1]
        let shared = b.walls.min { $0.raw.midpoint.x < $1.raw.midpoint.x }!
        let seen = level.openings(through: shared, of: b)
        #expect(seen.count == 1)
        #expect(abs((shared.raw.start + shared.raw.direction * seen[0].offsetFromWallStart).y - 1.5) < 0.01)
        // And one that both saw is one door, not two.
        let a = pair().levels[0]
        for room in a.rooms {
            for wall in room.walls { #expect(a.openings(through: wall, of: room).count <= 1) }
        }
    }
}
