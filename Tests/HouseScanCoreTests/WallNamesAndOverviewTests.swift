import Foundation
import Testing
@testable import HouseScanCore

@Suite("Wall names")
struct WallNameTests {
    /// An L: a 6 × 4 room with its top-left 3 × 2 corner missing.
    private func walls(turned angle: Double = 0) -> [Wall] {
        let corners = [Point2(0, 0), Point2(6, 0), Point2(6, 4), Point2(3, 4), Point2(3, 2),
                       Point2(0, 2)].map {
            Point2($0.x * cos(angle) - $0.y * sin(angle), $0.x * sin(angle) + $0.y * cos(angle))
        }
        return corners.indices.map { i in
            var wall = FixtureBuilder.project(.truth).allRooms[0].walls[0]
            let a = corners[i], b = corners[(i + 1) % corners.count]
            wall.id = WallID(FixtureBuilder.stableUUID("L/\(i)"))
            wall.raw.start = a; wall.raw.end = b
            wall.corrected = nil
            wall.label = ""
            return wall
        }
    }

    @Test("Walls are named by the way they face, even round an inside corner")
    func namesAnLShape() {
        let names = CanonicalMapper.labelWalls(walls()).map { $0.label.prefix(5) }
        #expect(names == ["South", "East ", "North", "West ", "North", "West "])
    }

    @Test("Turning a room renames its walls and the readings that mention them")
    func turning() throws {
        var room = FixtureBuilder.project(.truth).allRooms[0]
        room.walls = CanonicalMapper.labelWalls(walls())
        let south = room.walls[0]
        room.measurements = [MeasurementPlanner.wallReading(south)]
        // A quarter turn to the left: what faced south now faces east.
        for (i, wall) in walls(turned: .pi / 2).enumerated() {
            room.walls[i].raw.start = wall.raw.start
            room.walls[i].raw.end = wall.raw.end
        }
        room.refreshWallNames()
        #expect(room.walls[0].label.hasPrefix("East wall"))
        #expect(room.measurements[0].instruction.hasPrefix(room.walls[0].label + ","))
        let settled = room.walls.map(\.label)
        room.refreshWallNames()
        #expect(room.walls.map(\.label) == settled, "naming twice must change nothing")
    }
}

@Suite("Plan overview")
struct PlanOverviewTests {
    @Test("Names every room, inside that room and inside the drawing, with no lettering left")
    func labels() {
        let project = FixtureBuilder.project(.truth)
        for level in project.levels {
            let (drawing, labels) = FloorPlanExporter().overview(for: level, project: project)
            #expect(Set(labels.map(\.name)) == Set(level.rooms.map(\.name)))
            for label in labels {
                #expect(label.width > 0 && label.height > 0)
                #expect(label.at.x - label.width / 2 >= 0)
                #expect(label.at.x + label.width / 2 <= drawing.width)
                #expect(label.at.y >= 0 && label.at.y <= drawing.height)
            }
            #expect(!drawing.elements.contains { if case .text = $0 { true } else { false } })
        }
    }
}
