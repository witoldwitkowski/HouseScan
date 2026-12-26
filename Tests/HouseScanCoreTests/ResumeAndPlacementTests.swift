import Foundation
import Testing
@testable import HouseScanCore

/// A plain rectangular room with one door on its south wall and a window opposite.
func boxRoom(
    _ name: String = "Box", width: Double = 4, depth: Double = 3,
    at origin: Point2 = .zero, frame: UUID? = nil, arHeight: Double = 0
) -> Room {
    let s = SyntheticHouse.RoomSpec(
        name: name, category: .bedroom,
        corners: [origin, origin + Point2(width, 0), origin + Point2(width, depth),
                  origin + Point2(0, depth)],
        openings: [
            .init(kind: .door, wallIndex: 0, position: 0.3, width: 0.8, height: 2.0),
            .init(kind: .window, wallIndex: 2, position: 0.5, width: 1.0, height: 1.0, sill: 0.9),
        ]
    )
    var snapshot = FixtureBuilder.snapshot(for: s, levelName: name, storyIndex: 0)
    func lower(_ list: inout [RawSurface]) {
        for i in list.indices { list[i].transform[3, 1] -= arHeight }
    }
    lower(&snapshot.walls); lower(&snapshot.doors); lower(&snapshot.windows)
    var room = CanonicalMapper().room(from: snapshot, name: name)
    room.captureFrameID = frame
    return room
}

@Suite("Heights from a real capture")
struct FloorHeightTests {
    @Test("A window keeps its sill when ARKit's zero is at chest height")
    func sillSurvives() throws {
        let room = boxRoom(arHeight: 1.3)
        let window = try #require(room.openings.first { $0.kind == .window })
        #expect(abs(window.sill - 0.9) < 1e-6)
        let door = try #require(room.openings.first { $0.kind == .door })
        #expect(abs(door.sill) < 1e-6)
        #expect(abs((room.captureFloorHeight ?? 0) + 1.3) < 1e-6)
    }
}

@Suite("Putting rooms from separate visits together")
struct PlacementTests {
    private func project(with rooms: [Room]) -> (Project, LevelID) {
        let level = Level(name: "First Floor", rooms: rooms)
        return (Project(name: "T", levels: [level]), level.id)
    }

    @Test("A second visit that did not line up is set beside the first, not on top of it")
    func besideNotOnTop() {
        var (p, level) = project(with: [])
        p.place(boxRoom("A", frame: UUID()), on: level)
        p.place(boxRoom("B", frame: UUID()), on: level)
        let a = Polygon2.boundingBox(RoomPlacer.corners(p.levels[0].rooms[0]))
        let b = Polygon2.boundingBox(RoomPlacer.corners(p.levels[0].rooms[1]))
        #expect(b.min.x - a.max.x > 0.5)
        #expect(p.levels[0].rooms[0].placement.confident)
        #expect(!p.levels[0].rooms[1].placement.confident)
    }

    @Test("A room from a frame already on the level lands where it was scanned")
    func sameFrameStaysPut() {
        let frame = UUID()
        var (p, level) = project(with: [])
        p.place(boxRoom("A", frame: frame), on: level)
        p.place(boxRoom("B", at: Point2(4, 0), frame: frame), on: level)
        #expect(p.levels[0].rooms[1].walls.map(\.raw.start.x).min().map { abs($0 - 4) < 1e-9 } == true)
        #expect(p.levels[0].rooms[1].placement.confident)
    }

    @Test("A resumed room follows neighbours that were moved by hand since")
    func resumedRoomFollowsItsFrame() {
        let frame = UUID()
        var (p, level) = project(with: [])
        p.place(boxRoom("A", frame: frame), on: level)
        let move = PlanMove(rotation: .pi / 2, about: Point2(2, 1), then: Point2(5, 5))
        p.moveRooms(with: p.levels[0].rooms[0].id, by: move, settled: true)
        p.place(boxRoom("B", at: Point2(4, 0), frame: frame), on: level)
        let expected = move.apply(Point2(4, 0))
        let nearest = RoomPlacer.corners(p.levels[0].rooms[1]).map { $0.distance(to: expected) }.min()
        #expect((nearest ?? 1) < 1e-9)
    }

    @Test("Moving one room moves everything captured with it, and nothing else")
    func movesTogether() {
        let frame = UUID()
        let a = boxRoom("A", frame: frame), b = boxRoom("B", at: Point2(4, 0), frame: frame)
        let c = boxRoom("C", at: Point2(20, 0), frame: UUID())
        var (p, _) = project(with: [a, b, c])
        p.moveRooms(with: a.id, by: PlanMove(translation: Point2(1, 2)), settled: true)
        #expect(p.room(id: b.id)?.walls[0].raw.start == b.walls[0].raw.start + Point2(1, 2))
        #expect(p.room(id: c.id)?.walls[0].raw.start == c.walls[0].raw.start)
    }

    @Test("Matching a doorway puts the rooms back to back", arguments: [0.0, 0.7, 2.4, -1.9])
    func doorway(turn: Double) throws {
        let anchor = boxRoom("A", frame: UUID())
        var room = boxRoom("B", frame: UUID())
        room.move(by: PlanMove(rotation: turn, translation: Point2(9, -4)))
        let da = try #require(anchor.openings.first { $0.kind == .door })
        let db = try #require(room.openings.first { $0.kind == .door })
        let move = try #require(RoomPlacer.match(opening: db.id, of: room, to: da.id, of: anchor))
        room.move(by: move)
        let a = try #require(RoomPlacer.doorway(da.id, in: anchor))
        let b = try #require(RoomPlacer.doorway(db.id, in: room))
        #expect(a.centre.distance(to: b.centre) < 1e-9)
        #expect(a.outward.dot(b.outward) < -0.999999)
        // Back to back, so the rooms do not overlap.
        let outline = WallLoop.outline(of: anchor.walls.map(\.raw.segment))
        let centre = Polygon2.centroid(WallLoop.outline(of: room.walls.map(\.raw.segment)))
        #expect(!Polygon2.contains(outline, centre))
    }

    @Test("Placement undoes itself, which is what photographs rely on")
    func placementInverts() {
        var room = boxRoom()
        let before = room.walls[0].raw.start
        room.move(by: PlanMove(rotation: 1.1, translation: Point2(3, 4)))
        room.move(by: PlanMove(rotation: -0.4, about: Point2(7, 7), then: Point2(-1, 0)))
        #expect(room.placement.invert(room.walls[0].raw.start).distance(to: before) < 1e-9)
    }

    @Test("Scanning a room again keeps its identity and its place")
    func rescan() {
        let old = boxRoom("Bed", at: Point2(10, 10), frame: UUID())
        let other = boxRoom("Hall", at: Point2(14, 10), frame: old.captureFrameID)
        var (p, level) = project(with: [old, other])
        p.place(boxRoom("Bed", width: 4.1, frame: UUID()), on: level, replacing: old.id)
        #expect(p.levels[0].rooms.count == 2)
        let new = p.room(id: old.id)
        #expect(new != nil)
        let box = Polygon2.boundingBox(RoomPlacer.corners(new ?? old))
        #expect(((box.min + box.max) * 0.5).distance(to: Point2(12, 11.5)) < 1e-9)
    }

    @Test("Only a map whose rooms still exist can be resumed from")
    func resumableMaps() {
        let frame = UUID()
        var level = Level(name: "L", rooms: [boxRoom(frame: frame)])
        level.remember(SavedWorldMap(frameID: UUID(), filename: "gone", lastRoomName: "X"))
        level.remember(SavedWorldMap(frameID: frame, filename: "old", lastRoomName: "X"))
        level.remember(SavedWorldMap(frameID: frame, filename: "new", lastRoomName: "Y"))
        #expect(level.resumableMaps.map(\.filename) == ["new"])
    }
}

@Suite("Editing the structure of a survey")
struct ProjectEditingTests {
    @Test("Levels are added above and below, in order, with names that do not collide")
    func levels() {
        var p = Project(name: "T")
        p.addLevel(named: "First Floor")
        p.addLevel(named: "Second Floor")
        p.addLevel(named: "Basement", below: true)
        p.addLevel(named: "second floor")
        #expect(p.levels.map(\.name) == ["Basement", "First Floor", "Second Floor", "second floor 2"])
        #expect(p.levels[0].elevation < 0 && p.levels[1].elevation == 0)
    }

    @Test("Deleting a room leaves nothing pointing at it")
    func removeRoom() throws {
        var p = FixtureBuilder.project(.captured)
        let link = try #require(p.links.first)
        let stair = try #require(p.verticalConnections.first)
        p.removeRoom(link.roomA)
        p.removeRoom(stair.lowerRoom)
        #expect(!p.links.contains { $0.roomA == link.roomA || $0.roomB == link.roomA })
        #expect(!p.verticalConnections.contains { $0.lowerRoom == stair.lowerRoom })
        // And the adjustment still runs on what is left.
        for level in p.levels { _ = CorrectionSolver().correct(level: level, links: p.links) }
    }

    @Test("Deleting a level takes its rooms, links and stairs with it")
    func removeLevel() {
        var p = FixtureBuilder.project(.captured)
        let gone = p.levels[1]
        p.removeLevel(gone.id)
        let ids = Set(gone.rooms.map(\.id))
        #expect(!p.links.contains { ids.contains($0.roomA) || ids.contains($0.roomB) })
        #expect(!p.verticalConnections.contains { $0.lowerLevel == gone.id || $0.upperLevel == gone.id })
    }

    @Test("A room scanned into the wrong level can be moved")
    func moveRoom() {
        var p = Project(name: "T")
        let one = p.addLevel(named: "One"), two = p.addLevel(named: "Two")
        let a = boxRoom("A", frame: UUID()), b = boxRoom("B", frame: UUID())
        p.place(a, on: one); p.place(b, on: two)
        p.moveRoom(a.id, to: two)
        #expect(p.levels.map(\.rooms.count) == [0, 2])
        #expect(p.room(id: a.id)?.placement.confident == false)
    }

    @Test("A project saved before any of this still opens")
    func oldFilesOpen() throws {
        var json = try #require(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(FixtureBuilder.project(.captured))) as? [String: Any])
        var settings = json["settings"] as? [String: Any]
        settings?["photographsSurfaces"] = nil
        json["settings"] = settings
        json["levels"] = (json["levels"] as? [[String: Any]])?.map { level in
            var level = level
            level["worldMaps"] = nil
            level["rooms"] = (level["rooms"] as? [[String: Any]])?.map { room in
                var room = room
                for key in ["captureFrameID", "captureFloorHeight", "surfaceFrames"] { room[key] = nil }
                return room
            }
            return level
        }
        let back = try JSONDecoder().decode(
            Project.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(back.allRooms.count == 12)
        #expect(back.settings.photographsSurfaces)
    }
}

@Suite("Readings for a room that was really scanned")
struct MeasurementPlannerTests {
    @Test("A new room is given readings, longest wall first")
    func plans() {
        let room = boxRoom()
        let plan = MeasurementPlanner.plan(for: room, on: Level(name: "L", rooms: [room]))
        #expect(plan.count == 6, "four walls, a ceiling and a diagonal")
        #expect(plan.allSatisfy { $0.status == .pending })
        #expect(plan.first?.priority == plan.map(\.priority).max())
    }

    @Test("Taking every planned reading corrects the scan and disagrees with nothing")
    func planIsSolvable() throws {
        // Every target is answered from the true room and applied to a stretched copy: if a
        // diagonal named the wrong corner, the readings would contradict one another.
        let truth = boxRoom()
        var scanned = boxRoom()
        for i in scanned.walls.indices {
            scanned.walls[i].id = truth.walls[i].id
            scanned.walls[i].raw.start = scanned.walls[i].raw.start * 1.015
            scanned.walls[i].raw.end = scanned.walls[i].raw.end * 1.015
        }
        scanned.id = truth.id
        var level = Level(name: "L", rooms: [scanned])
        level.rooms[0].measurements = MeasurementPlanner.plan(for: scanned, on: level).map { m in
            var m = m
            m.confirmedValue = MeasurementPlanner.expected(
                for: m.target, room: truth, on: Level(name: "L", rooms: [truth]))
            m.status = .taken
            return m
        }
        #expect(level.rooms[0].measurements.allSatisfy { $0.confirmedValue != nil })
        let (solved, report) = CorrectionSolver().correct(level: level)
        #expect(report.conflicts.isEmpty)
        for wall in truth.walls {
            let now = try #require(solved.rooms[0].wall(id: wall.id))
            #expect(abs(now.current.length - wall.raw.length) < 0.004)
        }
    }

    @Test("A perfect reading is not reported as a wall thickness out")
    func expectedIsInsideFaces() throws {
        let room = boxRoom()
        let wall = try #require(room.walls.max { $0.raw.length < $1.raw.length })
        let expected = try #require(MeasurementPlanner.expected(
            for: .wallLength(wall.id), room: room, on: Level(name: "L", rooms: [room])))
        #expect(abs(expected - (4 - 0.1143)) < 0.001)
    }

    @Test("Rooms that already have readings are left alone")
    func fillsOnlyGaps() {
        var p = Project(name: "T", levels: [Level(name: "L", rooms: [boxRoom()])])
        let added = p.planMissingMeasurements()
        #expect(added)
        let ids = p.allRooms[0].measurements.map(\.id)
        let again = p.planMissingMeasurements()
        #expect(!again)
        #expect(p.allRooms[0].measurements.map(\.id) == ids)
    }
}
