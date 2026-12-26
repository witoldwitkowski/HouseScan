import Foundation
import Testing
@testable import HouseScanCore

@Suite("Photographs laid on the walls")
struct SurfacePhotoTests {
    private func shots(of room: Room) -> [SurfaceProjector.Photograph] {
        SyntheticCamera.poses(in: room).map {
            .init(frame: $0, image: SyntheticCamera.photograph($0, of: room))
        }
    }

    /// Fraction of a wall's photographed texels showing the paint that belongs exactly there.
    private func agreement(_ texture: SurfaceTexture, wall index: Int, room: Room) -> Double {
        let wall = room.walls[index]
        let top = SurfaceProjector.top(of: wall, in: room)
        var right = 0, total = 0
        for y in stride(from: 4, to: texture.image.height, by: 7) {
            for x in stride(from: 4, to: texture.image.width, by: 7) {
                let c = texture.image[x, y]
                let along = (Double(x) + 0.5) / Double(texture.image.width) * wall.raw.length
                let height = (1 - (Double(y) + 0.5) / Double(texture.image.height)) * top
                let inOpening = room.openings(onWall: wall.id).contains {
                    abs(along - $0.offsetFromWallStart) < $0.width / 2 + 0.05
                        && height > $0.sill - 0.05 && height < $0.sill + $0.height + 0.05
                }
                let hatch = (c.r == 226 && c.g == 221) || (c.r == 176 && c.g == 170)
                if inOpening || hatch || c.a == 0 { continue }
                total += 1
                let want = SyntheticCamera.wallColour(index: index, along: along, height: height)
                if abs(Int(c.r) - Int(want.r)) < 12, abs(Int(c.g) - Int(want.g)) < 12,
                   abs(Int(c.b) - Int(want.b)) < 12 { right += 1 }
            }
        }
        return total == 0 ? 0 : Double(right) / Double(total)
    }

    @Test("Each wall gets its own picture, the right way round and up")
    func correctPlace() throws {
        let room = boxRoom(arHeight: 1.3)
        let textures = SurfaceProjector(resolution: 48).textures(for: room, photographs: shots(of: room))
        #expect(textures.count == 6, "four walls, a floor and a ceiling")
        for (i, wall) in room.walls.enumerated() {
            let t = try #require(textures.first { $0.surface == .wall(wall.id) })
            #expect(t.coverage > 0.5)
            #expect(agreement(t, wall: i, room: room) > 0.9)
        }
    }

    @Test("Pictures stay on their walls after the room is moved and turned")
    func survivesMoving() throws {
        var room = boxRoom(arHeight: 1.3)
        let photographs = shots(of: room)
        room.move(by: PlanMove(rotation: 1.2, translation: Point2(6, -3)))
        let textures = SurfaceProjector(resolution: 48).textures(for: room, photographs: photographs)
        for (i, wall) in room.walls.enumerated() {
            let t = try #require(textures.first { $0.surface == .wall(wall.id) })
            #expect(agreement(t, wall: i, room: room) > 0.9)
        }
    }

    @Test("A wall nobody photographed says so")
    func honestAboutGaps() throws {
        let room = boxRoom()
        let one = Array(shots(of: room).prefix(1))
        let textures = SurfaceProjector(resolution: 32).textures(for: room, photographs: one)
        let coverage = textures.map(\.coverage)
        #expect(coverage.contains { $0 == 0 })
        #expect(coverage.contains { $0 > 0.2 })
    }

    @Test("No photographs means no textures, rather than blank ones")
    func nothingToShow() {
        #expect(SurfaceProjector().textures(for: boxRoom(), photographs: []).isEmpty)
    }

    @Test("Known furniture is not painted onto the wall behind it")
    func furnitureHidesTheWall() throws {
        var room = boxRoom()
        let photographs = shots(of: room)
        let clear = SurfaceProjector(resolution: 32).textures(for: room, photographs: photographs)
        // A wardrobe standing right along the first wall.
        let g = room.walls[0].raw
        let into = RoomPlacer.outwardNormal(of: g.segment, in: room) * -0.4
        room.furniture = [FurnitureItem(
            category: "storage", center: g.midpoint + into,
            dimensions: Point3(g.length * 0.6, 2.2, 0.5), rotation: g.direction.angle)]
        let hidden = SurfaceProjector(resolution: 32).textures(for: room, photographs: photographs)
        let id = SurfaceTexture.Surface.wall(room.walls[0].id)
        func painted(_ textures: [SurfaceTexture]) throws -> Double {
            let image = try #require(textures.first { $0.surface == id }?.image)
            let clear = stride(from: 3, to: image.rgba.count, by: 4).count { image.rgba[$0] == 0 }
            return 1 - Double(clear) / Double(image.width * image.height)
        }
        #expect(try painted(hidden) < painted(clear) - 0.2)
    }

    @Test("Standing still takes one photograph; a full set makes room for a new wall")
    func keyframes() {
        func pose(_ degrees: Double, x: Double = 0) -> KeyframeSet.Pose {
            let a = Angle.radians(degrees)
            return .init(position: Point3(x, 0, 0), forward: Point3(cos(a), 0, sin(a)))
        }
        var set = KeyframeSet(capacity: 4)
        let decisions = [0.0, 3, 24, 48, 72].map { set.consider(pose($0)) }
        #expect(decisions == [.keep, .skip, .keep, .keep, .keep])
        let late = set.consider(pose(200))
        if case .replace = late {} else {
            Issue.record("a view of an unseen wall must displace a redundant one")
        }
        #expect(set.poses.count == 4)
    }
}
