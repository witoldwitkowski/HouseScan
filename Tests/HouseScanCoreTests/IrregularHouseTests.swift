import Testing
import Foundation
@testable import HouseScanCore

/// The house is not a grid of boxes. These cover the three things that break first:
/// sloped and cathedral ceilings, rooms with insets and angled walls, and storeys joined
/// by a stair.
@Suite("Cathedral and sloped ceilings")
struct CeilingSurfaceTests {

    @Test("A flat ceiling is the same height everywhere")
    func flat() {
        let ceiling = CeilingSurface.flat(height: 2.4384)
        #expect(ceiling.height(at: Point2(0, 0)) == 2.4384)
        #expect(ceiling.height(at: Point2(50, -20)) == 2.4384)
        #expect(ceiling.isFlat)
        #expect(!ceiling.isCathedral)
        #expect(ceiling.eaveHeight == ceiling.peakHeight)
    }

    @Test("A cathedral ceiling peaks at the ridge and falls to the eaves")
    func gabled() {
        // 8 ft at the eaves, 20 ft at the ridge: the twenty-odd-foot ceiling in question.
        let ridge = Segment2(a: Point2(0, 3), b: Point2(10, 3))
        let ceiling = CeilingSurface.gabled(
            ridgeHeight: Length.fromFeet(20), eaveHeight: Length.fromFeet(8),
            ridge: ridge, halfSpan: 3
        )
        #expect(!ceiling.isFlat)
        #expect(ceiling.isCathedral)

        // On the ridge.
        #expect(abs(ceiling.height(at: Point2(5, 3)) - Length.fromFeet(20)) < 1e-9)
        // At the eaves, three metres either side.
        #expect(abs(ceiling.height(at: Point2(5, 0)) - Length.fromFeet(8)) < 1e-9)
        #expect(abs(ceiling.height(at: Point2(5, 6)) - Length.fromFeet(8)) < 1e-9)
        // Halfway down the slope, symmetric about the ridge.
        let left = ceiling.height(at: Point2(5, 1.5))
        let right = ceiling.height(at: Point2(5, 4.5))
        #expect(abs(left - right) < 1e-9)
        #expect(abs(left - Length.fromFeet(14)) < 1e-9)
        // Never below the eaves, however far out the point is.
        #expect(ceiling.height(at: Point2(5, -40)) >= Length.fromFeet(8) - 1e-9)
    }

    @Test("A shed ceiling rises evenly from its low edge")
    func shed() {
        let ceiling = CeilingSurface.shed(
            lowHeight: 2.4, highHeight: 3.4,
            lowEdge: Segment2(a: Point2(0, 0), b: Point2(4, 0))
        )
        #expect(abs(ceiling.height(at: Point2(2, 0)) - 2.4) < 1e-9)
        #expect(abs(ceiling.height(at: Point2(2, 4)) - 3.4) < 1e-9)
        #expect(abs(ceiling.height(at: Point2(2, 2)) - 2.9) < 1e-9)
        #expect(ceiling.eaveHeight == 2.4)
        #expect(ceiling.peakHeight == 3.4)
    }

    @Test("A gable wall's top rises to a peak, not a straight line")
    func gableWallProfile() {
        let ceiling = CeilingSurface.gabled(
            ridgeHeight: Length.fromFeet(20), eaveHeight: Length.fromFeet(8),
            ridge: Segment2(a: Point2(0, 3), b: Point2(10, 3)), halfSpan: 3
        )
        // A wall running across the ridge: the end wall of the great room.
        let wall = Segment2(a: Point2(0, 0), b: Point2(0, 6))
        let profile = ceiling.profile(along: wall)

        #expect(profile.count >= 3)
        #expect(abs(profile.first!.height - Length.fromFeet(8)) < 1e-6)
        #expect(abs(profile.last!.height - Length.fromFeet(8)) < 1e-6)

        // The apex is at the ridge crossing, three metres along, and is in the profile
        // exactly rather than being chorded across.
        let apex = profile.max { $0.height < $1.height }!
        #expect(abs(apex.height - Length.fromFeet(20)) < 1e-6)
        #expect(abs(apex.distance - 3.0) < 1e-6)

        // And a wall running along the ridge is the same height all the way.
        let alongRidge = Segment2(a: Point2(0, 3), b: Point2(10, 3))
        let flatTop = ceiling.profile(along: alongRidge)
        #expect(flatTop.allSatisfy { abs($0.height - Length.fromFeet(20)) < 1e-6 })
    }

    @Test("A twenty-foot ceiling survives the whole pipeline")
    func cathedralInFixture() {
        let project = FixtureBuilder.project(.truth)
        let greatRoom = project.allRooms.first { $0.name == "Great Room" }!

        #expect(greatRoom.hasCathedralCeiling)
        #expect(abs(greatRoom.peakCeilingHeight - Length.fromFeet(20)) < 1e-6)
        #expect(abs(greatRoom.ceilingHeight - Length.fromFeet(8)) < 1e-6)

        // Both units, since that is how the app has to show it.
        let described = greatRoom.ceilingSurface.describe()
        #expect(described.contains("20′"))
        #expect(described.contains("609.6 cm") || described.contains("6.1 m"))

        // The walls under it really are that tall where they meet the ridge.
        let tallest = greatRoom.walls.map(\.current.height).max()!
        #expect(abs(tallest - Length.fromFeet(20)) < 1e-6,
                "the gable walls should run up to the ridge")
        // But not every wall: the ones along the eaves stay low.
        let shortest = greatRoom.walls.map(\.current.height).min()!
        #expect(shortest < Length.fromFeet(12), "the eave walls should not be ridge height")

        // Volume follows the ceiling rather than assuming a box at the ridge.
        let boxed = greatRoom.floorAreaSquareMetres * greatRoom.peakCeilingHeight
        #expect(greatRoom.volumeCubicMetres < boxed * 0.85,
                "a cathedral is not a box at ridge height")
        #expect(greatRoom.volumeCubicMetres > greatRoom.floorAreaSquareMetres * greatRoom.ceilingHeight)
    }

    @Test("A ridge reading turns a flat ceiling into a cathedral")
    func ridgeMeasurementBuildsSlope() {
        var level = FixtureBuilder.project(.captured).levels[1]
        let roomIndex = level.rooms.firstIndex { $0.name == "Great Room" }!
        let room = level.rooms[roomIndex]

        // Start it flat, as a scan would leave it.
        level.rooms[roomIndex].ceiling = .flat(height: Length.fromFeet(8))
        level.rooms[roomIndex].measurements = [
            Measurement(target: .ceilingHeight(room.id),
                        instruction: "Floor to ceiling at the eaves",
                        status: .taken, confirmedValue: Length.fromFeet(8)),
            Measurement(target: .ridgeHeight(room.id),
                        instruction: "Floor to the highest point of the ceiling",
                        status: .taken, confirmedValue: Length.fromFeet(20)),
        ]

        let result = CorrectionSolver().correct(level: level)
        let corrected = result.level.rooms.first { $0.name == "Great Room" }!

        #expect(corrected.hasCathedralCeiling)
        #expect(abs(corrected.peakCeilingHeight - Length.fromFeet(20)) < 1e-6)
        #expect(abs(corrected.ceilingHeight - Length.fromFeet(8)) < 1e-6)
        // The note describes the slope in both units. Which shape it picks — a gable along
        // the long axis, or a hip — is a default the user can change; what matters here is
        // that it stopped being flat and kept both measured heights.
        #expect(!corrected.ceilingSurface.isFlat)
        #expect(result.report.notes.contains { $0.contains("20′") && $0.contains("8′") })
    }

    @Test("A single ceiling reading still gives a flat ceiling")
    func singleReadingStaysFlat() {
        var level = FixtureBuilder.project(.captured).levels[1]
        let roomIndex = level.rooms.firstIndex { $0.name == "Kitchen" }!
        let id = level.rooms[roomIndex].id
        level.rooms[roomIndex].measurements = [
            Measurement(target: .ceilingHeight(id), instruction: "Floor to ceiling",
                        status: .taken, confirmedValue: 2.5)
        ]
        let corrected = CorrectionSolver().correct(level: level)
            .level.rooms.first { $0.name == "Kitchen" }!
        #expect(corrected.ceilingSurface.isFlat)
        #expect(abs(corrected.ceilingHeight - 2.5) < 1e-9)
    }
}

@Suite("Rooms that are not rectangles")
struct IrregularRoomTests {

    func corrected() -> Project {
        var project = FixtureMeasurements.addMeasurements(
            to: FixtureBuilder.project(.captured), truth: FixtureBuilder.project(.truth)
        )
        let solver = CorrectionSolver()
        for i in project.levels.indices {
            project.levels[i] = solver.correct(level: project.levels[i], links: project.links).level
        }
        return project
    }

    @Test("An L-shaped room keeps its re-entrant corner")
    func lShapeOutline() {
        let room = FixtureBuilder.project(.truth).allRooms.first { $0.name == "Great Room" }!
        let outline = room.floorOutline
        #expect(outline.count == 6)

        // One interior angle above 180 degrees: that is what makes it an L.
        var reflex = 0
        for i in 0..<outline.count {
            let prev = outline[(i + outline.count - 1) % outline.count]
            let here = outline[i]
            let next = outline[(i + 1) % outline.count]
            let cross = (here - prev).cross(next - here)
            if Polygon2.signedArea(outline) > 0 ? cross < 0 : cross > 0 { reflex += 1 }
        }
        #expect(reflex == 1, "an L has exactly one re-entrant corner")

        // Its area is the rectangle minus the notch, not the bounding box.
        let box = Polygon2.boundingBox(outline)
        let boxArea = (box.max.x - box.min.x) * (box.max.y - box.min.y)
        #expect(room.floorAreaSquareMetres < boxArea * 0.95)
        #expect(abs(room.floorAreaSquareMetres - (5.5 * 6.0 - 3.0 * 2.5)) < 0.5)
    }

    @Test("A 45-degree chamfer survives the correction")
    func chamferedRoom() {
        let room = corrected().allRooms.first { $0.name == "Sun Room" }!
        #expect(room.walls.count == 5)

        // The chamfer is still at 45 degrees, not squared up by the solver.
        let outline = room.floorOutline
        var angles: [Double] = []
        for i in 0..<outline.count {
            let a = outline[i], b = outline[(i + 1) % outline.count]
            angles.append(atan2(b.y - a.y, b.x - a.x) * 180 / .pi)
        }
        // Some wall runs diagonally: neither axis-aligned nor close to it.
        let diagonal = angles.filter { angle in
            let m = abs(angle.truncatingRemainder(dividingBy: 90))
            return m > 20 && m < 70
        }
        #expect(!diagonal.isEmpty, "the chamfer should still be a diagonal wall")
        for angle in diagonal {
            let m = abs(angle.truncatingRemainder(dividingBy: 90))
            #expect(abs(m - 45) < 2.0, "the chamfer should stay at 45 degrees, was \(m)")
        }
    }

    @Test("Inside corners mitre properly at angles other than 90 degrees")
    func mitreAtAnyAngle() {
        let half = 0.05 // half a 100 mm wall

        /// Builds a corner at the origin whose interior angle is `degrees`, with one wall
        /// along the x axis, and returns the mitre the solver computes for it.
        func mitre(interiorAngle degrees: Double) -> Point2 {
            let theta = degrees * .pi / 180
            // Wall A along +x, interior above it.
            let normalA = Point2(0, 1)
            // Wall B rotated by the interior angle, normal turned into the wedge.
            let directionB = Point2(cos(theta), sin(theta))
            var normalB = directionB.perpendicular
            if normalB.dot(Point2(cos(theta / 2), sin(theta / 2))) < 0 { normalB = -normalB }
            return InsideCornerOffsets.mitre(
                faces: [(normalA, half, Point2(1, 0)), (normalB, half, directionB)],
                at: .zero
            )
        }

        // The mitre distance at an interior angle theta is half the thickness over
        // sin(theta / 2). That is the whole point: it is not a constant.
        for degrees in [60.0, 90.0, 120.0, 135.0, 150.0] {
            let expected = half / sin(degrees * .pi / 360)
            let got = mitre(interiorAngle: degrees).length
            #expect(abs(got - expected) < 1e-9,
                    "at \(degrees) degrees expected \(expected), got \(got)")
        }

        // At a square corner — and only there — the mitre equals the sum of the two
        // half-thickness normals, which is what the code used to do everywhere.
        let square = mitre(interiorAngle: 90)
        let normalSum = Point2(0, half) + Point2(half, 0)
        #expect(abs(square.length - normalSum.length) < 1e-9)

        // At the 135-degree corner a 45-degree chamfer makes, the old sum is out by more
        // than half an inch on a single corner — which is why bays never came out right.
        let chamfer = mitre(interiorAngle: 135)
        let n2 = Point2(cos(135 * .pi / 180), sin(135 * .pi / 180)).perpendicular
        let oldWay = Point2(0, half) + (n2.y < 0 ? -n2 : n2) * half
        #expect(abs(chamfer.length - oldWay.length) > Length.fromInches(0.5),
                "the sum of normals should be visibly wrong at a chamfer")

        // Sharper corners mitre further in; blunter ones mitre less.
        #expect(mitre(interiorAngle: 60).length > mitre(interiorAngle: 90).length)
        #expect(mitre(interiorAngle: 135).length < mitre(interiorAngle: 90).length)
    }

    @Test("Inward normals are right even when the centroid falls outside the room")
    func centroidOutsideRoom() {
        // A deep U: its centroid sits in the gap between the arms, outside the room.
        let u = [
            Point2(0, 0), Point2(6, 0), Point2(6, 6), Point2(4, 6),
            Point2(4, 2), Point2(2, 2), Point2(2, 6), Point2(0, 6),
        ]
        let centroid = Polygon2.centroid(u)
        #expect(!Polygon2.contains(u, centroid),
                "this fixture is only meaningful if the centroid is outside")

        // Build a room from that outline and check every wall thickens inward.
        var walls: [Wall] = []
        for i in 0..<u.count {
            walls.append(Wall(
                raw: WallGeometry(start: u[i], end: u[(i + 1) % u.count],
                                  height: 2.4, thickness: 0.1),
                label: "w\(i)"
            ))
        }
        let room = Room(name: "U", category: .unidentified, walls: walls)
        let level = Level(name: "L", elevation: 0, rooms: [room])
        let inside = InsideDimensions(level: level)

        // The inside outline must be strictly inside the centreline outline: every corner
        // of it lies within the room.
        let insideOutline = inside.insideOutline(room: room.id)
        #expect(insideOutline.count == u.count)
        for point in insideOutline {
            #expect(Polygon2.contains(u, point),
                    "inside corner \(point) fell outside the room")
        }
        // And the inside area is smaller than the centreline area, not larger.
        #expect(Polygon2.area(insideOutline) < Polygon2.area(u))
    }

    @Test("Every measured wall in the irregular house reaches the accuracy target")
    func accuracyAcrossIrregularRooms() {
        let truth = FixtureBuilder.project(.truth)
        let project = corrected()
        let eighth = Length.fromInches(0.125)
        var checked = 0

        for (li, level) in project.levels.enumerated() {
            let truthLevel = truth.levels[li]
            let inside = InsideDimensions(level: level)
            let truthInside = InsideDimensions(level: truthLevel)
            for room in level.rooms {
                guard let truthRoom = truthLevel.rooms.first(where: { $0.name == room.name })
                else { continue }
                for wall in room.walls {
                    guard let truthWall = truthRoom.walls.first(where: {
                        $0.sourceIdentifier == wall.sourceIdentifier
                    }) else { continue }
                    guard let got = inside.insideLength(wall: wall.id, room: room.id),
                          let want = truthInside.insideLength(wall: truthWall.id, room: truthRoom.id)
                    else { continue }
                    checked += 1
                    #expect(abs(got - want) <= eighth,
                            "\(room.name) \(wall.label): \(DimensionFormatter.standard.signedInches(got - want)) out")
                }
            }
        }
        #expect(checked > 40, "the check should cover the whole house, covered \(checked)")
    }
}

@Suite("Multiple storeys and stairs")
struct MultiLevelTests {

    @Test("The stairwell links the storeys it passes through")
    func stairConnections() {
        let project = FixtureBuilder.project(.truth)
        #expect(project.levels.count == 3)

        let stairs = project.verticalConnections.filter { $0.kind == .stair }
        #expect(!stairs.isEmpty, "the stairwell should link two levels")

        let stair = stairs.first!
        let lower = project.level(id: stair.lowerLevel)!
        let upper = project.level(id: stair.upperLevel)!
        #expect(upper.elevation > lower.elevation)
        #expect(project.level(id: stair.lowerLevel)?.rooms.contains { $0.id == stair.lowerRoom } == true)
        #expect(project.level(id: stair.upperLevel)?.rooms.contains { $0.id == stair.upperRoom } == true)

        // The riser count matches the floor-to-floor height it has to climb.
        let riserCount = stair.riserCount!
        let rise = upper.elevation - lower.elevation
        let riserHeight = rise / Double(riserCount)
        #expect(riserHeight > Length.fromInches(6) && riserHeight < Length.fromInches(8.25),
                "a riser should be a plausible height, was \(DimensionFormatter.standard.bothCompact(riserHeight))")
        #expect(project.stairConsistencyWarnings().isEmpty)
    }

    @Test("A wrong riser count is reported, not silently accepted")
    func stairInconsistencyIsCaught() {
        var project = FixtureBuilder.project(.truth)
        let index = project.verticalConnections.firstIndex { $0.kind == .stair }!
        project.verticalConnections[index].riserCount = 6 // far too few for a storey
        let warnings = project.stairConsistencyWarnings()
        #expect(warnings.count == 1)
        #expect(warnings[0].contains("risers"))
    }

    @Test("A double-height space is linked as open to below")
    func doubleHeightSpace() {
        let project = FixtureBuilder.project(.truth)
        let voids = project.verticalConnections.filter { $0.kind == .openToBelow }
        #expect(!voids.isEmpty, "the great room should be open to the floor above")

        let upper = project.allRooms.first { $0.id == voids[0].upperRoom }!
        #expect(upper.isOpenToBelow)
        #expect(!upper.hasFloorSlab, "a void has no floor of its own")
    }

    @Test("Open floors get no floor slab in the exports")
    func openFloorsAreNotSlabbed() {
        let project = FixtureBuilder.project(.truth)
        let second = project.levels[2]
        let floors = MeshBuilder().groups(for: second).first { $0.name == "Floors" }!

        let slabbed = second.rooms.filter(\.hasFloorSlab).count
        #expect(floors.meshes.count == slabbed)
        #expect(slabbed < second.rooms.count, "some rooms on this level are open below")

        // Specifically, nothing is drawn across the stairwell.
        #expect(!floors.meshes.contains { $0.name.contains("stair") },
                "a floor slab must not be drawn across the stair opening")
    }

    @Test("Each level keeps its own elevation in the export")
    func levelElevations() {
        let project = FixtureBuilder.project(.truth)
        let builder = MeshBuilder()
        var previousTop = -Double.infinity
        for level in project.levels.sorted(by: { $0.elevation < $1.elevation }) {
            let ys = builder.groups(for: level).flatMap { $0.meshes.flatMap { $0.positions.map(\.y) } }
            guard let low = ys.min() else { continue }
            #expect(abs(low - level.elevation) < 0.05,
                    "\(level.name) should sit at its own elevation")
            #expect(low > previousTop - 0.6, "levels should stack, not overlap wholesale")
            previousTop = low
        }
    }

    @Test("The three levels are separate and complete")
    func levelsAreDistinct() {
        let project = FixtureBuilder.project(.truth)
        let names = project.levels.map(\.name)
        #expect(Set(names).count == names.count)
        for level in project.levels {
            #expect(!level.rooms.isEmpty)
            for room in level.rooms {
                #expect(room.walls.count >= 4, "\(room.name) should be closed")
            }
        }
        // Rooms have globally unique ids across storeys, so a stacked room is not confused
        // with the one below it.
        let ids = project.allRooms.map(\.id)
        #expect(Set(ids).count == ids.count)
    }
}
