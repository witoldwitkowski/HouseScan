import Foundation
import Testing
@testable import HouseScanCore

/// A room under a roof: 6 by 5 m, 2.5 m high, with a 1.8 m low wall along the west side that
/// a dormer interrupts, and the ceiling rising from it at 45 degrees.
@Suite("Ceilings that slope")
struct SlopedCeilingTests {
    private let top = 2.5, low = 1.8, zero = -1.2

    private func wall(_ a: Point2, _ b: Point2, height: Double, cut: [Point3] = []) -> RawSurface {
        let d = (b - a).normalized, m = (a + b) * 0.5
        let across = PlanProjection.world(d), at = PlanProjection.world(m, elevation: zero + height / 2)
        // Across, up, and the wall's own normal: right-handed, as RoomPlan has it.
        let n = Point3(across.y * 0 - across.z * 1, 0, across.x * 1 - across.y * 0)
        return RawSurface(
            category: .wall, dimensions: Point3(a.distance(to: b), height, 0),
            transform: Mat4([across.x, 0, across.z, 0, 0, 1, 0, 0, n.x, 0, n.z, 0,
                             at.x, at.y, at.z, 1]),
            polygonCorners: cut)
    }

    /// - Parameter shows: whether RoomPlan cut the corner off the south wall.
    private func snapshot(shows: Bool = true) -> RawRoomSnapshot {
        let corner = top - low
        let cut = shows ? [
            Point3(-3, top / 2 - corner, 0), Point3(-3 + corner, top / 2, 0), Point3(3, top / 2, 0),
            Point3(3, -top / 2, 0), Point3(-3, -top / 2, 0),
        ] : []
        var s = RawRoomSnapshot(identifier: UUID())
        s.walls = [
            wall(Point2(0, 0), Point2(6, 0), height: top, cut: cut),
            wall(Point2(6, 0), Point2(6, 5), height: top),
            wall(Point2(6, 5), Point2(0, 5), height: top),
            wall(Point2(0, 5), Point2(0, 3.5), height: low),
            wall(Point2(0, 3.5), Point2(-1, 3.5), height: top),
            wall(Point2(-1, 3.5), Point2(-1, 2), height: top),
            wall(Point2(-1, 2), Point2(0, 2), height: top),
            wall(Point2(0, 2), Point2(0, 0), height: low),
        ]
        return s
    }

    private func room(shows: Bool = true) -> Room {
        CanonicalMapper().room(from: snapshot(shows: shows), name: "Loft")
    }

    @Test("Low walls and one cut corner make the slopes")
    func found() throws {
        guard case .sloped(let height, let slopes) = room().ceilingSurface else {
            Issue.record("no slope found"); return
        }
        #expect(abs(height - top) < 0.01)
        #expect(slopes.count == 2)
        #expect(slopes.allSatisfy { abs($0.rise - 1) < 0.01 && abs($0.lowHeight - low) < 0.01 })
        #expect(slopes.allSatisfy { $0.inward.x > 0.99 })
    }

    @Test("Heights follow the slope, and the dormer goes up to the flat")
    func heights() {
        let c = room().ceilingSurface
        #expect(abs(c.height(at: Point2(0.3, 1)) - 2.1) < 0.02)
        #expect(abs(c.height(at: Point2(0.3, 2.8)) - top) < 0.01)
        #expect(abs(c.height(at: Point2(-0.5, 2.8)) - top) < 0.01)
        #expect(abs(c.height(at: Point2(3, 1)) - top) < 0.01)
    }

    @Test("Short walls with nothing showing an angle are left as short walls")
    func noGuessing() { #expect(room(shows: false).ceiling == nil) }

    @Test("The ceiling is covered once, with the dormer's sides closed")
    func facets() {
        let room = room()
        let facets = room.ceilingSurface.facets(over: room.floorOutline)
        let area = facets.filter { !$0.isCheek }
            .reduce(0) { $0 + Polygon2.area($1.corners.map(\.plan)) }
        #expect(abs(area - Polygon2.area(room.floorOutline)) < 0.01)
        #expect(facets.count { $0.isCheek } == 2)
        let names = MeshBuilder().groups(for: Level(name: "Top", rooms: [room]))
            .flatMap(\.meshes).map(\.name)
        #expect(names.contains { $0.hasSuffix("_slopes") })
    }

    @Test("Turning the room turns its slopes")
    func moves() {
        var room = room()
        let move = PlanMove(rotation: 1.1, translation: Point2(4, -2))
        room.move(by: move)
        #expect(abs(room.ceilingSurface.height(at: move.apply(Point2(0.3, 1))) - 2.1) < 0.02)
    }

    @Test("One reading of the flat part lifts everything, and flattens nothing")
    func measured() throws {
        var room = room()
        room.measurements = [Measurement(
            target: .ceilingHeight(room.id), instruction: "", status: .taken, confirmedValue: 2.55)]
        var level = Level(name: "Top", rooms: [room])
        _ = CorrectionSolver().applyCeilingHeights(to: &level)
        let c = level.rooms[0].ceilingSurface
        #expect(abs(c.peakHeight - 2.55) < 0.001)
        #expect(abs(c.eaveHeight - 1.85) < 0.001)
    }

    @Test("A loop of walls that crosses itself gives way to the scanner's outline")
    func outline() {
        var room = room()
        #expect(Polygon2.isSimple(room.floorOutline))
        let bow = [Point2(0, 0), Point2(4, 4), Point2(4, 0), Point2(0, 4)]
        #expect(!Polygon2.isSimple(bow))
        // An inch out all round: near enough to trust the walls, which can be corrected.
        room.scannedOutline = Polygon2.offset(room.floorOutline, by: 0.02)
        #expect(abs(room.floorAreaSquareMetres - 31.5) < 0.1, "a sound loop is kept")
        let dormer = Polygon2.triangles(room.floorOutline).map(Polygon2.area).reduce(0, +)
        #expect(abs(dormer - Polygon2.area(room.floorOutline)) < 0.01)
        let withCloset = [Point2(0, 0), Point2(9, 0), Point2(9, 9)]
        room.scannedOutline = withCloset
        #expect(room.floorOutline == withCloset, "walls that missed part of the floor give way")
    }

    @Test("The inside outline goes round alcoves, not across them")
    func inside() {
        let room = room()
        let ring = InsideDimensions(level: Level(name: "Top", rooms: [room]))
            .insideOutline(room: room.id)
        #expect(Polygon2.isSimple(ring))
        #expect(!Polygon2.contains(ring, Point2(-0.5, 0.8)), "outside, beside the dormer")
        #expect(Polygon2.contains(ring, Point2(-0.5, 2.8)), "in the dormer")
    }

    @Test("Photographs are judged by what they could have shown")
    func coverage() {
        let room = boxRoom(arHeight: 1.3)
        #expect(PhotoCoverage(room: room, frames: []).fraction == 0)
        let some = PhotoCoverage(room: room, frames: SyntheticCamera.poses(in: room))
        #expect(some.fraction > 0.4 && some.fraction < 1)
        #expect(some.missing.contains("Ceiling"), "nobody looked up")
    }

    @Test("A dark photograph is brought up to match its neighbours")
    func exposure() throws {
        let room = boxRoom(arHeight: 1.3)
        var shots = SyntheticCamera.poses(in: room).map {
            SurfaceProjector.Photograph(frame: $0, image: SyntheticCamera.photograph($0, of: room))
        }
        for i in stride(from: 0, to: shots.count, by: 3) {
            for k in shots[i].image.rgba.indices where k % 4 != 3 {
                shots[i].image.rgba[k] = UInt8(Double(shots[i].image.rgba[k]) * 0.45)
            }
        }
        let textures = SurfaceProjector(resolution: 32).textures(for: room, photographs: shots)
        let blank = try #require(room.walls.first { room.openings(onWall: $0.id).isEmpty })
        let wall = try #require(textures.first { $0.surface == .wall(blank.id) })
        // Along a line at one height only the half-metre checks differ, by 18%.
        var row: [Double] = []
        for x in stride(from: 4, to: wall.image.width - 4, by: 2) {
            let c = wall.image[x, wall.image.height / 2]
            let isHatching = (c.r == 226 && c.g == 221) || (c.r == 176 && c.g == 170)
            if !isHatching { row.append(Double(c.g)) }
        }
        #expect(row.count > 20)
        #expect((row.min() ?? 0) > (row.max() ?? 0) * 0.68)
    }
}
