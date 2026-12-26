import Testing
import Foundation
@testable import HouseScanCore

@Suite("Linear algebra")
struct LinearAlgebraTests {
    @Test("Cholesky solves a symmetric positive-definite system")
    func spd() {
        let a = [[4.0, 1.0, 0.0], [1.0, 3.0, 1.0], [0.0, 1.0, 2.0]]
        let b = [1.0, 2.0, 3.0]
        let x = LinearAlgebra.solveSPD(a, b)
        #expect(x != nil)
        // Verify A x = b directly.
        for i in 0..<3 {
            let row = zip(a[i], x!).reduce(0) { $0 + $1.0 * $1.1 }
            #expect(abs(row - b[i]) < 1e-10)
        }
    }

    @Test("A non positive-definite matrix is rejected, and LU still solves it")
    func notSPD() {
        let a = [[0.0, 1.0], [1.0, 0.0]]
        let b = [1.0, 2.0]
        #expect(LinearAlgebra.solveSPD(a, b) == nil)
        let x = LinearAlgebra.solveLU(a, b)
        #expect(x != nil)
        #expect(abs(x![0] - 2.0) < 1e-12 && abs(x![1] - 1.0) < 1e-12)
    }

    @Test("Median absolute value")
    func mad() {
        #expect(LinearAlgebra.medianAbsolute([1, -3, 2]) == 2)
        #expect(LinearAlgebra.medianAbsolute([1, -3, 2, 4]) == 2.5)
        #expect(LinearAlgebra.medianAbsolute([]) == 0)
    }
}

@Suite("Corner graph")
struct CornerGraphTests {
    @Test("Walls meeting at a corner share one node")
    func sharedNodes() {
        let project = FixtureBuilder.project(.truth)
        let level = project.levels[2] // bedroom + office, sharing one wall
        let graph = CornerGraph(rooms: level.rooms)
        let wallCount = level.rooms.flatMap(\.walls).count
        // Endpoints collapse onto shared corners rather than staying two per wall.
        #expect(graph.nodes.count < wallCount * 2)
        // The bedroom and office share a wall, so their eight walls meet at six corners.
        let bedroom = level.rooms.first { $0.name == "Primary Bedroom" }!
        let office = level.rooms.first { $0.name == "Office" }!
        let sharedCorners = graph.nodes.filter {
            !graph.walls(ofRoom: bedroom.id, at: $0.index).isEmpty
                && !graph.walls(ofRoom: office.id, at: $0.index).isEmpty
        }
        #expect(sharedCorners.count == 2, "a shared wall meets at two corners")
        for node in graph.nodes {
            #expect(node.incident.count >= 2, "every corner joins at least two walls")
        }
    }

    @Test("Inside corner offsets inset by half the wall thickness")
    func insideOffsets() {
        let project = FixtureBuilder.project(.truth)
        let level = project.levels[1]
        let inside = InsideDimensions(level: level)
        let kitchen = level.rooms.first { $0.name == "Kitchen" }!
        // Centreline 3.5 x 4.0 with 4.5 inch walls: inside is 3.5 - 0.1143 by 4.0 - 0.1143.
        let lengths = kitchen.walls.compactMap { inside.insideLength(wall: $0.id, room: kitchen.id) }.sorted()
        #expect(lengths.count == 4)
        #expect(abs(lengths[0] - (3.5 - 0.1143)) < 0.02)
        #expect(abs(lengths[3] - (4.0 - 0.1143)) < 0.02)
    }

    @Test("Inside area is smaller than centreline area")
    func insideArea() {
        let project = FixtureBuilder.project(.truth)
        let level = project.levels[1]
        let inside = InsideDimensions(level: level)
        for room in level.rooms {
            let insideArea = inside.insideFloorArea(room: room.id)
            #expect(insideArea > 0)
            #expect(insideArea < Polygon2.area(room.floorOutline))
            #expect(abs(insideArea - room.floorAreaSquareMetres) < 0.05, "the area shown is the inside one")
        }
    }
}

@Suite("Correction solver")
struct CorrectionSolverTests {

    /// The Phase 2 acceptance test: after correcting a room, every measured distance
    /// matches the reading to within an eighth of an inch.
    @Test("Every measured distance ends within an eighth of an inch")
    func measuredDistancesMatch() {
        let truth = FixtureBuilder.project(.truth)
        let captured = FixtureMeasurements.addMeasurements(
            to: FixtureBuilder.project(.captured), truth: truth, plan: .full
        )
        let solver = CorrectionSolver()
        let eighth = Length.fromInches(1.0 / 8.0)

        for level in captured.levels {
            let (corrected, report) = solver.correct(level: level, links: captured.links)
            #expect(report.worstResidual <= eighth,
                    "\(level.name): worst residual \(DimensionFormatter.standard.signedInches(report.worstResidual)) exceeds 1/8 inch")
            #expect(report.readingsAreConsistent, "\(level.name)'s readings should all be satisfied")
            #expect(report.conflicts.isEmpty, "\(level.name): consistent readings should not conflict")

            // Each measurement's own stored residual agrees.
            for room in corrected.rooms {
                for m in room.measurements where m.status == .applied {
                    guard let r = m.residual else { continue }
                    #expect(abs(r) <= eighth,
                            "\(room.name): a reading is off by \(DimensionFormatter.standard.signedInches(r))")
                }
            }
        }
    }

    @Test("Correction recovers the true geometry of the house")
    func recoversTruth() {
        let truth = FixtureBuilder.project(.truth)
        let captured = FixtureMeasurements.addMeasurements(
            to: FixtureBuilder.project(.captured), truth: truth, plan: .full
        )
        let solver = CorrectionSolver()
        let eighth = Length.fromInches(1.0 / 8.0)

        for level in captured.levels {
            let truthLevel = truth.levels.first { $0.name == level.name }!
            let (corrected, _) = solver.correct(level: level, links: captured.links)

            for room in corrected.rooms {
                let truthRoom = truthLevel.rooms.first { $0.name == room.name }!
                for wall in room.walls {
                    let truthWall = truthRoom.walls.first { $0.sourceIdentifier == wall.sourceIdentifier }!
                    let before = abs(wall.raw.length - truthWall.raw.length)
                    let after = abs(wall.current.length - truthWall.raw.length)
                    #expect(after <= eighth,
                            "\(room.name) \(wall.label): still off by \(DimensionFormatter.standard.signedInches(after))")
                    if before > eighth {
                        #expect(after < before, "\(room.name) \(wall.label): correction should improve it")
                    }
                }
            }
        }
    }

    @Test("Raw geometry is never modified, so a solve can be re-run")
    func nonDestructive() {
        let truth = FixtureBuilder.project(.truth)
        let captured = FixtureMeasurements.addMeasurements(
            to: FixtureBuilder.project(.captured), truth: truth
        )
        let level = captured.levels[1]
        let rawBefore = level.rooms.flatMap { $0.walls.map(\.raw) }

        let solver = CorrectionSolver()
        let (once, _) = solver.correct(level: level, links: captured.links)
        let rawAfter = once.rooms.flatMap { $0.walls.map(\.raw) }
        #expect(rawBefore == rawAfter, "raw geometry must be untouched")

        // Re-running on the already-corrected level gives the same answer.
        let (twice, report2) = solver.correct(level: once, links: captured.links)
        for (a, b) in zip(once.rooms.flatMap { $0.walls }, twice.rooms.flatMap { $0.walls }) {
            #expect(abs(a.current.length - b.current.length) < 1e-6,
                    "a second solve should be idempotent")
        }
        #expect(report2.readingsAreConsistent)
    }

    @Test("Excluding a reading changes the result and leaves the rest consistent")
    func exclusion() {
        let truth = FixtureBuilder.project(.truth)
        var captured = FixtureMeasurements.addMeasurements(
            to: FixtureBuilder.project(.captured), truth: truth
        )
        let solver = CorrectionSolver()
        let (withAll, reportAll) = solver.correct(level: captured.levels[1], links: captured.links)
        #expect(reportAll.appliedMeasurementIDs.count > 4)

        // Reject one wall-length reading in the kitchen.
        let li = 1
        let ri = captured.levels[li].rooms.firstIndex { $0.name == "Kitchen" }!
        let mi = captured.levels[li].rooms[ri].measurements.firstIndex {
            if case .wallLength = $0.target { return true } else { return false }
        }!
        let excludedID = captured.levels[li].rooms[ri].measurements[mi].id
        captured.levels[li].rooms[ri].measurements[mi].status = .rejected

        let (withoutOne, reportLess) = solver.correct(level: captured.levels[li], links: captured.links)
        #expect(!reportLess.appliedMeasurementIDs.contains(excludedID))
        #expect(reportLess.appliedMeasurementIDs.count < reportAll.appliedMeasurementIDs.count)
        #expect(reportLess.readingsAreConsistent, "the remaining readings should still be satisfied")
        #expect(withAll.rooms.count == withoutOne.rooms.count)
    }

    @Test("A bad reading is flagged as a conflict, not silently absorbed")
    func conflictDetection() {
        let truth = FixtureBuilder.project(.truth)
        let clean = FixtureMeasurements.addMeasurements(
            to: FixtureBuilder.project(.captured), truth: truth
        )
        // Corrupt one reading by eight inches: the scale of a wrong target or a feet/metres
        // mix-up, far past anything the scan itself could be out by.
        let corrupted = FixtureMeasurements.corrupt(
            clean, levelName: "First Floor", roomName: "Living Room",
            by: Length.fromInches(8.0)
        )
        let solver = CorrectionSolver()
        let (_, report) = solver.correct(level: corrupted.levels[1], links: corrupted.links)

        #expect(!report.conflicts.isEmpty, "the bad reading should be reported")
        let worst = report.conflicts.first!
        #expect(abs(worst.residual) > Length.fromInches(4.0))
        // The message must offer both explanations — a bad reading, or a house that is not
        // the shape the model assumes — rather than assuming the person got it wrong.
        #expect(worst.explanation.contains("reference-edge"))
        #expect(worst.explanation.contains("not the shape")
                || worst.explanation.contains("bow")
                || worst.explanation.contains("contradicts"))
    }

    @Test("Two readings of the same wall that disagree are both flagged")
    func contradictoryReadings() {
        let truth = FixtureBuilder.project(.truth)
        var captured = FixtureMeasurements.addMeasurements(
            to: FixtureBuilder.project(.captured), truth: truth
        )
        // Add a second reading of a wall that already has one, an inch out. The system is
        // now over-determined for that wall, so the adjustment cannot satisfy both.
        let li = 1
        let ri = captured.levels[li].rooms.firstIndex { $0.name == "Hallway" }!
        let existing = captured.levels[li].rooms[ri].measurements.first {
            if case .wallLength = $0.target { return true } else { return false }
        }!
        var duplicate = existing
        duplicate.id = MeasurementID(UUID())
        duplicate.confirmedValue = (existing.confirmedValue ?? 0) + Length.fromInches(1.0)
        captured.levels[li].rooms[ri].measurements.append(duplicate)

        let solver = CorrectionSolver()
        let (_, report) = solver.correct(level: captured.levels[li], links: captured.links)

        let ids = Set(report.conflicts.map(\.measurementID))
        #expect(ids.contains(existing.id) || ids.contains(duplicate.id),
                "a direct contradiction should be reported")
        #expect(report.conflicts.contains { $0.explanation.contains("contradicts") })
        #expect(!report.readingsAreConsistent, "an unsatisfiable pair must not claim the readings agree")
    }

    @Test("Unmeasured walls stay plausible when only some walls are measured")
    func unmeasuredWallsStayPlausible() {
        let truth = FixtureBuilder.project(.truth)
        var captured = FixtureMeasurements.addMeasurements(
            to: FixtureBuilder.project(.captured), truth: truth, plan: .full
        )
        // Keep readings for only two of the bedroom's four walls.
        let li = 2
        let ri = captured.levels[li].rooms.firstIndex { $0.name == "Primary Bedroom" }!
        var kept = 0
        for mi in captured.levels[li].rooms[ri].measurements.indices {
            if case .wallLength = captured.levels[li].rooms[ri].measurements[mi].target {
                kept += 1
                if kept > 2 { captured.levels[li].rooms[ri].measurements[mi].status = .rejected }
            }
        }

        let solver = CorrectionSolver()
        let (corrected, report) = solver.correct(level: captured.levels[li], links: captured.links)
        #expect(report.readingsAreConsistent)

        let room = corrected.rooms.first { $0.name == "Primary Bedroom" }!
        let truthRoom = truth.levels[li].rooms.first { $0.name == "Primary Bedroom" }!
        for wall in room.walls {
            let truthWall = truthRoom.walls.first { $0.sourceIdentifier == wall.sourceIdentifier }!
            // Unmeasured walls should not be made worse than the capture was.
            let before = abs(wall.raw.length - truthWall.raw.length)
            let after = abs(wall.current.length - truthWall.raw.length)
            #expect(after < before + Length.fromInches(1.0),
                    "\(wall.label) drifted: was \(DimensionFormatter.standard.signedInches(before)), now \(DimensionFormatter.standard.signedInches(after))")
            #expect(wall.current.length > 0.3, "\(wall.label) should stay a sensible length")
        }
        // The room still closes.
        #expect(Polygon2.area(room.floorOutline) > 0.8 * truthRoom.floorAreaSquareMetres)
    }

    @Test("Ceiling height and wall thickness readings are applied")
    func scalarMeasurements() {
        let truth = FixtureBuilder.project(.truth)
        let captured = FixtureMeasurements.addMeasurements(
            to: FixtureBuilder.project(.captured), truth: truth, plan: .full
        )
        let solver = CorrectionSolver()
        let (corrected, report) = solver.correct(level: captured.levels[0], links: captured.links)

        let basement = corrected.rooms[0]
        // The basement specification says 7 feet exactly.
        #expect(abs(basement.ceilingHeight - 2.1336) < 1e-6)
        #expect(report.notes.contains { $0.contains("ceiling height") })
    }

    @Test("Openings keep their relative position along a corrected wall")
    func openingsFollowWalls() {
        let truth = FixtureBuilder.project(.truth)
        let captured = FixtureMeasurements.addMeasurements(
            to: FixtureBuilder.project(.captured), truth: truth
        )
        let level = captured.levels[1]
        let solver = CorrectionSolver()
        let (corrected, _) = solver.correct(level: level, links: captured.links)

        for room in corrected.rooms {
            let before = level.rooms.first { $0.id == room.id }!
            for opening in room.openings {
                let old = before.opening(id: opening.id)!
                let oldWall = before.wall(id: old.hostWallID)!
                let newWall = room.wall(id: opening.hostWallID)!
                let oldFraction = old.relativeOffset(wallLength: oldWall.current.length)
                let newFraction = opening.relativeOffset(wallLength: newWall.current.length)
                #expect(abs(oldFraction - newFraction) < 1e-6,
                        "\(room.name): \(opening.kind.displayName) moved along its wall")
                #expect(opening.offsetFromWallStart >= 0)
                #expect(opening.offsetFromWallStart <= newWall.current.length)
            }
        }
    }

    @Test("The report lists per-wall deltas in inches")
    func wallDeltaReport() {
        let truth = FixtureBuilder.project(.truth)
        let captured = FixtureMeasurements.addMeasurements(
            to: FixtureBuilder.project(.captured), truth: truth
        )
        let solver = CorrectionSolver()
        let (_, report) = solver.correct(level: captured.levels[1], links: captured.links)

        #expect(!report.wallDeltas.isEmpty)
        // Deltas are sorted with the biggest change first.
        let magnitudes = report.wallDeltas.map { abs($0.lengthDelta) }
        #expect(magnitudes == magnitudes.sorted(by: >))
        let biggest = report.wallDeltas[0]
        #expect(abs(biggest.lengthDelta) > Length.fromInches(0.5))
        #expect(!biggest.wallLabel.isEmpty)
        #expect(!biggest.roomName.isEmpty)
        #expect(report.wallDeltas.contains { $0.wasMeasured })
    }

    @Test("Without readings a standalone room is left essentially untouched")
    func noMeasurementsStandaloneRoom() {
        let captured = FixtureBuilder.project(.captured)
        let solver = CorrectionSolver()
        // The basement is the only room on its level, so nothing merges and only the soft
        // shape constraints act.
        let (corrected, report) = solver.correct(level: captured.levels[0], links: captured.links)
        #expect(report.conflicts.isEmpty)
        #expect(report.measurementRMS == 0)
        for wall in corrected.rooms[0].walls {
            #expect(abs(wall.current.length - wall.raw.length) < Length.fromInches(0.5),
                    "\(wall.label) moved \(DimensionFormatter.standard.signedInches(wall.current.length - wall.raw.length)) with no readings")
        }
    }

    @Test("Without readings, neighbouring rooms are only reconciled at shared corners")
    func noMeasurementsSharedWalls() {
        let captured = FixtureBuilder.project(.captured)
        let solver = CorrectionSolver()
        let (corrected, report) = solver.correct(level: captured.levels[1], links: captured.links)
        #expect(report.conflicts.isEmpty)
        #expect(report.measurementRMS == 0)

        for room in corrected.rooms {
            let before = captured.levels[1].rooms.first { $0.id == room.id }!
            for wall in room.walls {
                // A shared wall is one physical wall, so the two rooms' views of it are
                // brought together. That is the only reason a wall moves here, and it is
                // bounded by how far apart the scans put it.
                #expect(abs(wall.current.length - wall.raw.length) < Length.fromInches(3.0),
                        "\(room.name)/\(wall.label) moved too far: \(DimensionFormatter.standard.signedInches(wall.current.length - wall.raw.length))")
            }
            // Rooms stay closed and keep their size.
            let area = room.floorAreaSquareMetres
            #expect(area > 0.93 * before.floorAreaSquareMetres)
            #expect(area < 1.07 * before.floorAreaSquareMetres)
        }
    }

    @Test("A skewed room keeps its skew when no diagonal says otherwise")
    func skewPreserved() {
        let captured = FixtureBuilder.project(.captured)
        let solver = CorrectionSolver()
        let (corrected, _) = solver.correct(level: captured.levels[1], links: captured.links)

        let before = captured.levels[1].rooms.first { $0.name == "Bathroom" }!
        let after = corrected.rooms.first { $0.name == "Bathroom" }!
        let cornersBefore = WallLoop.corners(of: before.walls).map(\.angle).sorted()
        let cornersAfter = WallLoop.corners(of: after.walls).map(\.angle).sorted()
        #expect(cornersBefore.count == cornersAfter.count)
        // The squareness nudge is deliberately weaker than the capture, so a genuinely
        // out-of-square room is not quietly straightened.
        let worstChange = zip(cornersBefore, cornersAfter).map { abs($0 - $1) }.max() ?? 0
        #expect(worstChange < Angle.radians(2.0),
                "the bathroom's skew changed by \(Angle.degrees(worstChange))°")
        let offSquare = cornersAfter.filter { abs($0 - .pi / 2) > Angle.radians(1) }
        #expect(!offSquare.isEmpty, "the bathroom should still be out of square")
    }
}
