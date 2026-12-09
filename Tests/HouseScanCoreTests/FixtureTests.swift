import Testing
import Foundation
@testable import HouseScanCore

@Suite("Synthetic house fixture")
struct FixtureTests {
    @Test("The truth fixture has the house the specification describes")
    func structure() {
        let project = FixtureBuilder.project(.truth)
        #expect(project.levels.count == 3)
        #expect(project.levels.map(\.name) == ["Basement", "First Floor", "Second Floor"])
        #expect(project.allRooms.count == 12)

        let first = project.levels[1]
        #expect(first.rooms.map(\.name) == [
            "Living Room", "Kitchen", "Hallway", "Bathroom",
            "Great Room", "Sun Room", "Stairwell",
        ])
        for room in project.allRooms {
            #expect(room.walls.count >= 4, "\(room.name) should be a closed room")
            // Every room but the open upper void has a way in.
            if !room.isOpenToBelow {
                #expect(!room.openings.isEmpty, "\(room.name) should have at least one opening")
            }
        }

        // The house is not a grid of boxes.
        let greatRoom = project.allRooms.first { $0.name == "Great Room" }!
        #expect(greatRoom.walls.count == 6, "the great room is L-shaped")
        let sunRoom = project.allRooms.first { $0.name == "Sun Room" }!
        #expect(sunRoom.walls.count == 5, "the sun room has a chamfered corner")
    }

    @Test("Every opening is attached to a wall of its own room")
    func openingHosts() {
        let project = FixtureBuilder.project(.truth)
        for room in project.allRooms {
            for opening in room.openings {
                #expect(room.wall(id: opening.hostWallID) != nil,
                        "\(room.name): \(opening.kind.displayName) has no host wall")
                let wall = room.wall(id: opening.hostWallID)!
                #expect(opening.offsetFromWallStart >= -0.01)
                #expect(opening.offsetFromWallStart <= wall.current.length + 0.01)
            }
        }
    }

    @Test("Truth geometry matches the specified centreline dimensions")
    func trueDimensions() {
        let project = FixtureBuilder.project(.truth)
        let living = project.allRooms.first { $0.name == "Living Room" }!
        let lengths = living.walls.map(\.current.length).sorted()
        // 5.0 x 4.0 centreline rectangle.
        #expect(abs(lengths[0] - 4.0) < 1e-9)
        #expect(abs(lengths[1] - 4.0) < 1e-9)
        #expect(abs(lengths[2] - 5.0) < 1e-9)
        #expect(abs(lengths[3] - 5.0) < 1e-9)
    }

    @Test("The captured fixture is wrong by one to three inches")
    func capturedErrors() {
        let truth = FixtureBuilder.project(.truth)
        let captured = FixtureBuilder.project(.captured)

        var maxError = 0.0
        var errorCount = 0
        for level in captured.levels {
            let truthLevel = truth.levels.first { $0.name == level.name }!
            for room in level.rooms {
                let truthRoom = truthLevel.rooms.first { $0.name == room.name }!
                for wall in room.walls {
                    let truthWall = truthRoom.walls.first { $0.sourceIdentifier == wall.sourceIdentifier }!
                    let error = abs(wall.raw.length - truthWall.raw.length)
                    if error > 1e-6 { errorCount += 1 }
                    maxError = max(maxError, error)
                }
            }
        }
        #expect(errorCount >= 10, "several walls should be wrong")
        #expect(maxError > Length.fromInches(1.0), "errors should reach an inch")
        #expect(maxError < Length.fromInches(3.5), "errors should stay in the one-to-three-inch band")
    }

    @Test("Shared walls between neighbouring rooms are found")
    func links() {
        let project = FixtureBuilder.project(.truth)
        #expect(!project.links.isEmpty)
        let living = project.allRooms.first { $0.name == "Living Room" }!
        let kitchen = project.allRooms.first { $0.name == "Kitchen" }!
        let shared = project.links.first {
            ($0.roomA == living.id && $0.roomB == kitchen.id) ||
            ($0.roomA == kitchen.id && $0.roomB == living.id)
        }
        #expect(shared != nil, "the living room and kitchen share a wall")
        #expect(project.neighbours(of: living.id).count >= 2)
    }

    @Test("Fixtures are deterministic across builds")
    func deterministic() {
        let a = FixtureBuilder.project(.captured)
        let b = FixtureBuilder.project(.captured)
        #expect(a.id == b.id)
        for (ra, rb) in zip(a.allRooms, b.allRooms) {
            #expect(ra.id == rb.id)
            #expect(ra.walls.map(\.sourceIdentifier) == rb.walls.map(\.sourceIdentifier))
            for (wa, wb) in zip(ra.walls, rb.walls) {
                #expect(abs(wa.raw.length - wb.raw.length) < 1e-15)
            }
        }
    }

    @Test("The bathroom is out of square, as specified")
    func skewedRoom() {
        let project = FixtureBuilder.project(.truth)
        let bathroom = project.allRooms.first { $0.name == "Bathroom" }!
        let corners = WallLoop.corners(of: bathroom.walls)
        let offSquare = corners.filter { abs($0.angle - .pi / 2) > Angle.radians(1) }
        #expect(!offSquare.isEmpty, "the bathroom should have at least one corner off square")
    }

    @Test("Raw snapshots round-trip through JSON")
    func snapshotCodable() throws {
        let spec = SyntheticHouse.specification[1].rooms[0]
        let snap = FixtureBuilder.snapshot(for: spec, levelName: "First Floor", storyIndex: 0)
        let data = try JSONEncoder().encode(snap)
        let decoded = try JSONDecoder().decode(RawRoomSnapshot.self, from: data)
        #expect(decoded.identifier == snap.identifier)
        #expect(decoded.walls.count == snap.walls.count)
        #expect(decoded.doors.count == snap.doors.count)
        #expect(decoded.windows.count == snap.windows.count)
        #expect(decoded.objects.count == snap.objects.count)
        #expect(abs(decoded.walls[0].dimensions.x - snap.walls[0].dimensions.x) < 1e-12)
    }

    @Test("The whole project round-trips through JSON")
    func projectCodable() throws {
        let project = FixtureBuilder.project(.captured)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(project)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(Project.self, from: data)
        #expect(decoded.id == project.id)
        #expect(decoded.allRooms.count == project.allRooms.count)
        #expect(decoded.links.count == project.links.count)
    }
}
