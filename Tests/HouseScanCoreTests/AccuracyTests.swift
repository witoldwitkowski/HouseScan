import Testing
import Foundation
@testable import HouseScanCore

/// Measurement error and construction error are different things, and the difference is
/// what decides whether taking another reading would help. These cover both, and the line
/// between them.
@Suite("Measurement error and construction error")
struct AccuracyTests {

    func solved(_ mutate: (inout Project) -> Void = { _ in }) -> (Project, [CorrectionReport]) {
        var project = FixtureMeasurements.addMeasurements(
            to: FixtureBuilder.project(.captured), truth: FixtureBuilder.project(.truth)
        )
        mutate(&project)
        let solver = CorrectionSolver()
        var reports: [CorrectionReport] = []
        for i in project.levels.indices {
            let result = solver.correct(level: project.levels[i], links: project.links)
            project.levels[i] = result.level
            reports.append(result.report)
        }
        return (project, reports)
    }

    @Test("Every wall is given an uncertainty, split into its two causes")
    func bothSourcesAreReported() {
        let (_, reports) = solved()
        let accuracy = reports.flatMap(\.accuracy)
        #expect(accuracy.count > 40)

        for wall in accuracy {
            #expect(wall.fitSigma > 0, "\(wall.roomName) \(wall.wallLabel) has no fit sigma")
            #expect(wall.constructionSigma > 0)
            // All four sources, added in quadrature: independent causes.
            let b = wall.budget
            let expected = (b.lidar * b.lidar + b.laser * b.laser
                            + b.construction * b.construction + b.fit * b.fit).squareRoot()
            #expect(abs(wall.totalSigma - expected) < 1e-12)
            #expect(abs(wall.confidenceInterval95 - 1.96 * wall.totalSigma) < 1e-12)
            // The phone and the building are always present; the meter only where used.
            #expect(b.lidar > 0, "the scan oriented every wall, even the measured ones")
            #expect(b.construction > 0, "no wall is perfectly built")
            #expect(wall.totalSigma >= b.construction)
        }
    }

    @Test("A fully measured house is limited by the building, not by the meter")
    func measuredHouseIsConstructionLimited() {
        let (_, reports) = solved()
        let accuracy = reports.flatMap(\.accuracy)
        // The fixture measures every wall, so the readings are no longer what limits it.
        #expect(accuracy.allSatisfy { $0.hasLaserReading })
        #expect(accuracy.allSatisfy { $0.limitedBy != .measurement },
                "with every wall measured, no wall should be waiting on a reading")
        let constructionLimited = accuracy.filter { $0.limitedBy == .construction }
        #expect(constructionLimited.count > accuracy.count / 2,
                "and most should be squarely limited by the building")
        #expect(constructionLimited[0].limitedBy.advice.contains("will not help"))

        // The building's contribution outweighs every instrument on every wall.
        for wall in accuracy {
            let instruments = (wall.budget.lidar * wall.budget.lidar
                               + wall.budget.laser * wall.budget.laser
                               + wall.budget.fit * wall.budget.fit).squareRoot()
            #expect(wall.budget.construction > instruments,
                    "\(wall.roomName) \(wall.wallLabel): the house should be the limit here")
        }
    }

    @Test("A wall long enough to bow past an inch is reported as such, not hidden")
    func longWallsCannotMeetAnInchAndSayItPlainly() {
        // The uncomfortable consequence of modelling bow honestly. At the common trade
        // tolerance of a quarter inch in ten feet, a twenty-seven-foot wall bows about
        // two-thirds of an inch all by itself, so no instrument can pin its length to an
        // inch as a single number. The app must say this rather than quietly rounding it
        // away or blaming the measurements.
        let (_, reports) = solved()
        let accuracy = reports.flatMap(\.accuracy)

        let outside = accuracy.filter { $0.confidenceInterval95 > Length.fromInches(1) }
        #expect(!outside.isEmpty, "a house with 27-foot walls should have some")
        #expect(outside.allSatisfy { $0.limitedBy == .construction },
                "and every one should be blamed on the building, not on the user")
        #expect(outside.allSatisfy { $0.length > Length.fromFeet(20) },
                "only genuinely long walls, not short ones")

        // The shortest wall outside the target tells us where the honest limit sits, and
        // the model should be able to state that limit directly.
        let limit = ConstructionErrorModel.typical.longestWallMeeting(Length.fromInches(1))
        #expect(limit > Length.fromFeet(18) && limit < Length.fromFeet(23),
                "about twenty feet for an ordinary house, got \(limit) m")
        #expect(accuracy.filter { $0.length < limit * 0.9 }
            .allSatisfy { $0.confidenceInterval95 <= Length.fromInches(1) },
                "everything comfortably inside that limit must meet the target")

        // A better-built house moves the limit out; a worse one pulls it in.
        #expect(ConstructionErrorModel.newConstruction.longestWallMeeting(Length.fromInches(1))
                > limit)
        #expect(ConstructionErrorModel.poor.longestWallMeeting(Length.fromInches(1)) < limit)
    }

    @Test("Lean is reported separately from the tolerance, not folded into it")
    func plumbIsItsOwnStatement() {
        // A reading pins a dimension at the height it was taken. How much the dimension
        // changes between floor and ceiling is a different question, and a cathedral room
        // is where the difference bites: it can be known to a quarter inch at waist height
        // and still be an inch wider at the ridge.
        let model = ConstructionErrorModel.typical
        let normal = model.plumbRange(wallHeight: Length.fromFeet(8))
        let cathedral = model.plumbRange(wallHeight: Length.fromFeet(20))

        #expect(cathedral > normal * 2)
        #expect(cathedral > Length.fromInches(1), "a 20-foot wall can lean more than an inch")

        // But the in-plane tolerance barely moves, because the reading fixes the height.
        let shortRoom = model.sigma(wallLength: 5, wallHeight: Length.fromFeet(8))
        let tallRoom = model.sigma(wallLength: 5, wallHeight: Length.fromFeet(20))
        #expect(abs(tallRoom - shortRoom) < Length.fromInches(0.05),
                "height should not inflate the horizontal tolerance once a reading fixes it")
    }

    @Test("Removing readings widens exactly the walls that lost them")
    func uncertaintyRespondsToMissingReadings() {
        let baseline = solved().1[1].accuracy
        let sparse = solved { project in
            let index = project.levels[1].rooms.firstIndex { $0.name == "Kitchen" }!
            project.levels[1].rooms[index].measurements = []
        }.1[1].accuracy

        func find(_ list: [WallAccuracy], _ room: String, _ label: String) -> WallAccuracy? {
            list.first { $0.roomName == room && $0.wallLabel == label }
        }

        // The kitchen's own walls get markedly less certain.
        let before = find(baseline, "Kitchen", "South wall")!
        let after = find(sparse, "Kitchen", "South wall")!
        #expect(after.fitSigma > before.fitSigma * 3,
                "an unmeasured wall should be far less certain")
        #expect(after.limitedBy == .measurement,
                "and the limit should now be the measurement, not the building")
        #expect(after.confidenceInterval95 > Length.fromInches(1))

        // The living room kept its readings, so it barely moves. It is not completely
        // untouched — the solve is global and the two rooms share a wall — but the loss
        // lands overwhelmingly where the readings were taken away.
        let livingBefore = find(baseline, "Living Room", "South wall")!
        let livingAfter = find(sparse, "Living Room", "South wall")!
        let livingLoss = livingAfter.fitSigma - livingBefore.fitSigma
        let kitchenLoss = after.fitSigma - before.fitSigma
        #expect(livingLoss < kitchenLoss / 10,
                "the room that kept its readings should barely degrade")
        #expect(livingAfter.limitedBy == .construction)
    }

    @Test("Certainty flows through a shared wall from the room that was measured")
    func sharedWallsInheritCertainty() {
        let sparse = solved { project in
            let index = project.levels[1].rooms.firstIndex { $0.name == "Kitchen" }!
            project.levels[1].rooms[index].measurements = []
        }.1[1].accuracy

        // The kitchen's west wall is the one it shares with the measured living room. Even
        // with no reading of its own it stays tight, because the geometry either side of it
        // is pinned down. A wall at the far end of the kitchen does not.
        let shared = sparse.first { $0.roomName == "Kitchen" && $0.wallLabel == "West wall" }!
        let far = sparse.first { $0.roomName == "Kitchen" && $0.wallLabel == "South wall" }!
        #expect(!shared.hasLaserReading)
        #expect(shared.fitSigma < far.fitSigma / 3,
                "a shared wall should inherit certainty from the measured room next door")
        #expect(shared.limitedBy != .measurement,
                "it should not be sent back for a reading it does not need")
    }

    @Test("The accuracy claim and the goodness of fit are different questions")
    func fitIsNotAccuracy() {
        // A room measured once agrees with itself perfectly and is still barely known.
        var level = FixtureBuilder.project(.captured).levels[1]
        let index = level.rooms.firstIndex { $0.name == "Kitchen" }!
        for i in level.rooms.indices where i != index {
            level.rooms[i].measurements = []
        }
        level.rooms[index].measurements = Array(level.rooms[index].measurements.prefix(1))

        let report = CorrectionSolver().correct(level: level)
        // Nothing contradicts anything, so the fit is perfect...
        #expect(report.report.readingsAreConsistent)
        // ...but most of the house is not known to an inch, and the report says so.
        #expect(!report.report.meetsAccuracyTarget)
        #expect(!report.report.wallsOutsideTarget.isEmpty)
    }

    @Test("Construction tolerance sets a floor no amount of measuring can beat")
    func constructionIsAFloor() {
        let weights = SolverWeights()
        // Even a wall pinned perfectly by the fit is only known as well as the wall is
        // straight. Measuring harder cannot make a bowed wall straight.
        let perfect = WallAccuracy(
            wallID: ID(), roomID: ID(), wallLabel: "W", roomName: "R",
            length: 4, fitSigma: 0, constructionSigma: weights.constructionSigma,
            hasLaserReading: true
        )
        #expect(perfect.totalSigma == weights.constructionSigma)
        #expect(perfect.limitedBy == .construction)
        #expect(perfect.confidenceInterval95 > Length.fromInches(0.4))

        // And the default is a plausible figure for stud-and-plasterboard work.
        #expect(weights.constructionSigma > Length.fromInches(0.1))
        #expect(weights.constructionSigma < Length.fromInches(0.5))
    }

    @Test("A disagreement the size of a bowed wall is not called a mis-measurement")
    func constructionIsNotBlamedOnTheUser() {
        // Two readings of the same wall differing by a shade over an eighth of an inch is
        // what a real wall does. The old threshold flagged that as user error.
        var level = FixtureBuilder.project(.captured).levels[1]
        let index = level.rooms.firstIndex { $0.name == "Living Room" }!
        let room = level.rooms[index]
        let wall = room.walls[0]
        let inside = InsideDimensions(level: level)
        let length = inside.insideLength(wall: wall.id, room: room.id)!

        func reading(_ offset: Double, _ tag: String) -> HouseScanCore.Measurement {
            Measurement(
                id: MeasurementID(FixtureBuilder.stableUUID("bow/\(tag)")),
                target: .wallLength(wall.id),
                instruction: "Inside face to inside face along \(wall.label)",
                status: .taken, confirmedValue: length + offset
            )
        }
        // A sixth of an inch apart: ordinary bow, not a mistake.
        level.rooms[index].measurements = [
            reading(0, "a"), reading(Length.fromInches(0.17), "b"),
        ]
        let tolerated = CorrectionSolver().correct(level: level).report
        #expect(tolerated.conflicts.isEmpty,
                "a disagreement the size of a wall's bow should be absorbed, not blamed")

        // Three inches apart is not bow; that is a bad reading and must be flagged.
        level.rooms[index].measurements = [
            reading(0, "a"), reading(Length.fromInches(3), "c"),
        ]
        let flagged = CorrectionSolver().correct(level: level).report
        #expect(!flagged.conflicts.isEmpty)
    }

    @Test("The conflict message offers the building as an explanation too")
    func conflictWordingIsFair() {
        let (_, reports) = solved { project in
            let index = project.levels[1].rooms.firstIndex { $0.name == "Living Room" }!
            let room = project.levels[1].rooms[index]
            let wall = room.walls[0]
            project.levels[1].rooms[index].measurements.append(Measurement(
                id: MeasurementID(FixtureBuilder.stableUUID("bad")),
                target: .wallLength(wall.id),
                instruction: "Inside face to inside face",
                status: .taken,
                confirmedValue: wall.current.length + Length.fromInches(5)
            ))
        }
        let conflicts = reports.flatMap(\.conflicts)
        #expect(!conflicts.isEmpty)
        let text = conflicts.map(\.explanation).joined()
        // It must not assume the person got it wrong.
        #expect(text.contains("bow") || text.contains("not the shape"))
        #expect(text.contains("reference-edge"))
    }

    @Test("A looser building tolerance widens everything and forgives more")
    func toleranceIsConfigurable() {
        // An old house with lath and plaster moves more than new work.
        // The real knob is the building model, which the app exposes as a preset.
        let old = MeasurementErrorAnalysis(construction: .poor).solverWeights()
        let new = MeasurementErrorAnalysis(construction: .newConstruction).solverWeights()

        var level = FixtureBuilder.project(.captured).levels[1]
        level = FixtureMeasurements.addMeasurements(
            to: Project(name: "p", levels: [level]),
            truth: FixtureBuilder.project(.truth)
        ).levels[0]

        let oldReport = CorrectionSolver(weights: old).correct(level: level).report
        let newReport = CorrectionSolver(weights: new).correct(level: level).report

        #expect(oldReport.worstConfidenceInterval95! > newReport.worstConfidenceInterval95!)
        // The geometry itself is unchanged: this term describes doubt, it does not move walls.
        #expect(oldReport.accuracy.count == newReport.accuracy.count)
        for (a, b) in zip(oldReport.accuracy.sorted { $0.wallLabel < $1.wallLabel },
                          newReport.accuracy.sorted { $0.wallLabel < $1.wallLabel }) {
            #expect(abs(a.length - b.length) < 1e-9)
        }
    }

    @Test("The description reads as a dimension with a tolerance")
    func description() {
        let wall = WallAccuracy(
            wallID: ID(), roomID: ID(), wallLabel: "North wall", roomName: "Kitchen",
            length: 4.3688, fitSigma: 0.003, constructionSigma: 0.006, hasLaserReading: true
        )
        let text = wall.describe()
        #expect(text.hasPrefix("Kitchen North wall: "))
        #expect(text.contains("±"))
        #expect(text.contains("″"))
    }
}

@Suite("Tolerance formatting")
struct ToleranceFormatTests {
    @Test("A tolerance under an inch has no leading zero")
    func noLeadingZero() {
        let f = DimensionFormatter.standard
        // "±0 ½″" reads as nonsense; "±½″" is what a drawing would say.
        #expect(f.tolerance(Length.fromInches(0.5), includeMetric: false) == "½″")
        #expect(f.tolerance(Length.fromInches(0.125), includeMetric: false) == "⅛″")
        #expect(f.tolerance(Length.fromInches(1.5), includeMetric: false) == "1 ½″")
        #expect(f.tolerance(Length.fromInches(2), includeMetric: false) == "2″")
        // Below the smallest fraction it rounds to zero rather than vanishing.
        #expect(f.tolerance(0.0001, includeMetric: false) == "0″")
    }

    @Test("Millimetres come alongside, since a small tolerance reads better that way")
    func metricAlongside() {
        let f = DimensionFormatter.standard
        let text = f.tolerance(Length.fromInches(0.5))
        #expect(text.contains("½″"))
        #expect(text.contains("13 mm"))
    }

    @Test("A tolerance is never signed")
    func unsigned() {
        let f = DimensionFormatter.standard
        #expect(f.tolerance(-Length.fromInches(0.5)) == f.tolerance(Length.fromInches(0.5)))
        #expect(!f.tolerance(Length.fromInches(0.5)).contains("+"))
        #expect(!f.tolerance(Length.fromInches(0.5)).contains("-"))
    }
}
