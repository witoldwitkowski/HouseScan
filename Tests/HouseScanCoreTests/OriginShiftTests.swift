import Foundation
import Testing
@testable import HouseScanCore

/// The figures here are the size of a real one: ARKit's origin moved 5.4 m between two rooms
/// scanned one after the other, and both were saved as if it had not.
private let shift: Mat4 = {
    var m = Mat4.surface(centre: Point3(0, 0, 0), yaw: 0.4)
    m[3, 0] = -4.22; m[3, 1] = -0.19; m[3, 2] = 3.31
    return m
}()

private func cloud(_ n: Int) -> [UInt64: Point3] {
    var seed: UInt64 = 7
    func next() -> Double {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double(seed >> 40) / Double(1 << 24)
    }
    return Dictionary(uniqueKeysWithValues: (0..<n).map {
        (UInt64($0 * 3 + 1), Point3(next() * 9 - 4, next() * 2.5 - 1.4, next() * 9 - 4))
    })
}

@Suite("Rooms stay joined when the origin moves")
struct OriginShiftTests {
    private func close(_ a: Mat4, _ b: Mat4, _ tolerance: Double = 0.02) -> Bool {
        [Point3(0, 0, 0), Point3(4, 1, -3)].allSatisfy {
            a.apply($0).distance(to: b.apply($0)) < tolerance
        }
    }

    @Test("A transform and its inverse undo each other")
    func inverse() {
        #expect(close(shift * shift.rigidInverse, .identity, 1e-9))
        #expect(close(shift.levelled(about: Point3(1, 2, 3)), shift, 1e-9))
    }

    @Test("Features seen in both rooms give the shift, though a third of them are wrong")
    func fitFromPoints() throws {
        let now = cloud(600)
        var before = now.mapValues { shift.apply($0) }
        for id in before.keys where id % 3 == 0 || id % 10 == 1 {
            before[id] = Point3(Double(id % 17) - 8, 0, Double(id % 13) - 6)
        }
        let fit = try #require(RigidFit.between(now, before))
        #expect(close(fit.transform, shift))
        #expect(fit.isTrustworthy)
    }

    @Test("Two maps of different places are not talked into matching")
    func unrelatedPoints() {
        let a = cloud(400)
        let b = a.mapValues { p in Point3(p.z * 1.7 + sin(p.x * 9) * 4, p.x, cos(p.y * 40) * 5) }
        #expect(RigidFit.between(a, b)?.isTrustworthy != true)
        #expect(RigidFit.between(a, [:]) == nil)
    }

    private func resolve(marker: Mat4?, points: RigidFit? = nil, jumped: Bool) -> FrameContinuity {
        FrameContinuity.resolve(previous: .identity, marker: marker, points: points,
                                jumped: jumped, here: Point3(1, 0, 1))
    }

    @Test("What is known decides whether a room may be called lined up")
    func evidence() {
        // The marker came along with the shift: undo it.
        if case .known(let m) = resolve(marker: shift, jumped: true) {
            #expect(close(m, shift, 1e-6))
        } else { Issue.record("a marker that moved gives the shift") }
        // Drift being tidied up is not a new origin.
        var nudge = Mat4.identity
        nudge[3, 0] = 0.08
        #expect(resolve(marker: nudge, jumped: false) == .known(.identity))
        // The camera leapt and the marker did not: nobody knows.
        #expect(resolve(marker: .identity, jumped: true) == .unknown)
        #expect(resolve(marker: nil, jumped: false) == .unknown)
        // Points outrank a marker that says something else.
        let points = RigidFit(transform: shift, agreeing: 300, share: 0.8)
        if case .known(let m) = resolve(marker: .identity, points: points, jumped: false) {
            #expect(close(m, shift, 1e-6))
        } else { Issue.record("points settle it") }
    }

    @Test("Walking is not a jump; the origin moving is")
    func jumps() {
        var watch = JumpWatch()
        for i in 0..<50 { watch.look(at: Point3(Double(i) * 0.15, 0, 0), time: Double(i) / 10) }
        #expect(!watch.jumped)
        watch.look(at: Point3(2, 0, 3), time: 5.0)
        #expect(watch.jumped)
    }

    @Test("A shifted capture, put back, lands where it was scanned")
    func capturePutBack() throws {
        let spec = try #require(SyntheticHouse.specification.first?.rooms.first)
        let truth = FixtureBuilder.snapshot(for: spec, levelName: "L", storyIndex: 0)
        let saved = truth.moved(by: shift.rigidInverse)
        let a = CanonicalMapper().room(from: truth, name: "A")
        let b = CanonicalMapper().room(from: saved.moved(by: shift), name: "A")
        for (p, q) in zip(RoomPlacer.corners(a), RoomPlacer.corners(b)) {
            #expect(p.distance(to: q) < 1e-6)
        }
    }
}

@Suite("Finding the shared doorway")
struct DoorwayMatchTests {
    /// Two rooms back to back through a door in A's south wall, and doors elsewhere to
    /// mislead.
    private func rooms() -> (Room, Room) {
        func make(_ name: String, _ corners: [Point2], _ doors: [(Int, Double, Double)],
                  window: Int) -> Room {
            let s = SyntheticHouse.RoomSpec(
                name: name, category: .bedroom, corners: corners,
                openings: doors.map {
                    .init(kind: .door, wallIndex: $0.0, position: $0.1, width: $0.2, height: 2)
                } + [.init(kind: .window, wallIndex: window, position: 0.5, width: 1,
                           height: 1, sill: 0.9)])
            return CanonicalMapper().room(
                from: FixtureBuilder.snapshot(for: s, levelName: "L", storyIndex: 0), name: name)
        }
        let a = make("A", [Point2(0, 0), Point2(6, 0), Point2(6, 4), Point2(0, 4)],
                     [(0, 0.25, 0.95), (1, 0.5, 0.75)], window: 2)
        // Shares the line y = 0 with A. Its door sits at x = 1.5, as A's does.
        let b = make("B", [Point2(0, -3), Point2(4, -3), Point2(4, 0), Point2(0, 0)],
                     [(2, 0.625, 0.95), (1, 0.5, 0.8)], window: 0)
        return (a, b)
    }

    @Test("The right doorway comes first, whatever way round the room arrives",
          arguments: [0.0, 1.2, -2.6])
    func bestFirst(turn: Double) throws {
        let (a, b) = rooms()
        var lost = b
        lost.move(by: PlanMove(rotation: turn, translation: Point2(12, 7)))
        let best = try #require(RoomPlacer.matches(placing: [lost], against: [a]).first)
        lost.move(by: best.move)
        for (p, q) in zip(RoomPlacer.corners(b), RoomPlacer.corners(lost)) {
            #expect(p.distance(to: q) < 0.02)
        }
    }

    @Test("A room whose floor is at another height is doubted, separated and then believed")
    func doubted() throws {
        let frame = UUID()
        var (a, b) = rooms()
        a.captureFrameID = frame; b.captureFrameID = frame
        a.captureFloorHeight = -1.61; b.captureFloorHeight = -1.60
        a.scannedAt = Date(timeIntervalSince1970: 0); b.scannedAt = Date(timeIntervalSince1970: 60)
        var p = Project(name: "T")
        let level = p.addLevel(named: "L")
        p.place(a, on: level)
        p.place(b, on: level)
        #expect(p.levels[0].doubtfulRooms.isEmpty)

        p.levels[0].rooms[1].captureFloorHeight = -1.38
        #expect(p.levels[0].doubtfulRooms.map(\.id) == [b.id])

        p.levels[0].remember(SavedWorldMap(frameID: frame, filename: "m", lastRoomName: "B"))
        p.separate(b.id)
        #expect(p.levels[0].roomsMoving(with: b.id) == [b.id])
        // The map was made last, so it goes with the room that was scanned last.
        #expect(p.levels[0].worldMaps?.first?.frameID == p.room(id: b.id)?.captureFrameID)
        p.moveRooms(with: b.id, by: PlanMove(translation: Point2(1, 0)), settled: true)
        #expect(p.levels[0].doubtfulRooms.isEmpty)
        #expect(p.room(id: a.id)?.walls[0].raw.start == a.walls[0].raw.start)
    }

    @Test("Two rooms on the same floor space are doubted")
    func overlapping() {
        let (a, b) = rooms()
        #expect(RoomPlacer.overlap(of: b, with: [a]) == 0)
        #expect(RoomPlacer.overlap(of: a, with: [a]) == 1)
    }
}

@Suite("Sharp photographs")
struct SharpPhotographTests {
    private func pose(_ degrees: Double, blur: Double) -> KeyframeSet.Pose {
        let a = Angle.radians(degrees)
        return .init(position: Point3(0, 0, 0), forward: Point3(cos(a), 0, sin(a)), blur: blur)
    }

    @Test("A smeared picture is refused, a soft one kept until a sharp one replaces it")
    func sharpness() {
        var set = KeyframeSet()
        #expect(set.consider(pose(0, blur: 12)) == .skip)
        #expect(set.consider(pose(0, blur: 4)) == .keep)
        #expect(set.lacksSharp(pose(2, blur: 0)))
        #expect(set.consider(pose(3, blur: 3.9)) == .skip)
        #expect(set.consider(pose(3, blur: 1)) == .replace(0))
        #expect(!set.lacksSharp(pose(2, blur: 0)))
    }

    @Test("Smear follows how fast the phone turns")
    func blur() {
        // The old limit, 0.8 radians a second, at an indoor exposure.
        let old = KeyframeSet.blur(turning: 0.8, moving: 0, exposure: 1 / 60, focalLength: 890)
        #expect(old > KeyframeSet.usable)
        let still = KeyframeSet.blur(turning: 0.03, moving: 0.05, exposure: 1 / 60, focalLength: 890)
        #expect(still < KeyframeSet.sharp)
    }

    @Test("The number of pictures follows the size of the space")
    func scales() {
        func count(steps: Int) -> Int {
            var set = KeyframeSet()
            for i in 0..<steps {
                for turn in stride(from: 0.0, to: 360, by: 30) {
                    let a = Angle.radians(turn)
                    _ = set.consider(.init(position: Point3(Double(i) * 1.5, 0, 0),
                                           forward: Point3(cos(a), 0, sin(a))))
                }
            }
            return set.poses.count
        }
        #expect(count(steps: 1) == 12)
        #expect(count(steps: 4) == 48)
    }

    @Test("Asks for a pause after a while, stops when it gets one, then keeps quiet")
    func holdStill() {
        var prompt = HoldStillPrompt()
        var asked: [Double] = [], thanked: [Double] = []
        for i in 0..<120 {
            let t = Double(i) / 10
            if prompt.update(missing: !(20...22).contains(i), time: t) { thanked.append(t) }
            if prompt.isAsking { asked.append(t) }
        }
        #expect(asked.first == 1.5)
        #expect(thanked == [2.0])
        #expect(asked.filter { $0 > 2 && $0 < 8 }.isEmpty)
        // Ignored, it gives up by itself.
        #expect((asked.last ?? 99) < 12)
    }

    @Test("A scan of a whole floor is called large; a room is not")
    func size() {
        var room = ScanSize(), floor = ScanSize()
        for i in 0..<100 { room.look(at: Point3(sin(Double(i) / 8), 0, cos(Double(i) / 8))) }
        #expect(!room.isLarge)
        for i in 0..<100 { floor.look(at: Point3(Double(i) * 0.4, 0, 0)) }
        #expect(floor.isLarge)
    }
}
