import Testing
import Foundation
@testable import HouseScanCore

// MARK: - LiDAR

@Suite("LiDAR time-of-flight error")
struct LiDARErrorTests {
    let model = LiDARErrorModel()

    @Test("Depth error grows with range")
    func growsWithRange() {
        // The published behaviour of the sensor: about a centimetre at a metre, a few
        // centimetres at the far end of its useful range. A model that returned one number
        // for every distance would flatter a five-metre wall and slander a one-metre one.
        let near = model.sampleSigma(range: 1.0)
        let mid = model.sampleSigma(range: 3.0)
        let far = model.sampleSigma(range: 5.0)

        #expect(near < mid)
        #expect(mid < far)
        #expect(near > 0.005 && near < 0.015, "about a centimetre at a metre, got \(near)")
        #expect(far > 0.020 && far < 0.040, "a few centimetres at five metres, got \(far)")
    }

    @Test("Growth is faster than linear")
    func superLinear() {
        // Time-of-flight error is dominated by photon statistics, which worsen with the
        // square of distance. Doubling the range should cost more than doubling the error
        // would suggest if it grew linearly from zero.
        let r1 = model.sampleSigma(range: 1.0)
        let r2 = model.sampleSigma(range: 2.0)
        let r4 = model.sampleSigma(range: 4.0)
        #expect((r4 - r2) > (r2 - r1), "error should accelerate, not grow in a straight line")
    }

    @Test("A glancing beam is worse than a square one")
    func obliquity() {
        let headOn = model.sampleSigma(range: 3.0, incidence: 0)
        let oblique = model.sampleSigma(range: 3.0, incidence: Angle.radians(60))
        let grazing = model.sampleSigma(range: 3.0, incidence: Angle.radians(80))

        #expect(oblique > headOn * 1.8, "60 degrees should roughly double it")
        #expect(grazing > oblique)
        // And it must not run away to infinity: past about 80 degrees the sensor returns
        // nothing rather than something infinitely bad.
        #expect(model.sampleSigma(range: 3.0, incidence: Angle.radians(89)).isFinite)
        #expect(model.sampleSigma(range: 3.0, incidence: Angle.radians(89)) < headOn * 10)
    }

    @Test("Plane fitting helps, but does not make the error vanish")
    func planeFitting() {
        let sample = model.sampleSigma(range: 3.0)
        let plane = model.wallPlaneSigma(range: 3.0)

        #expect(plane < sample, "averaging thousands of samples must help")
        #expect(plane > 0.004, """
        but it cannot help without limit: the sensor's bias survives averaging, and the \
        fitted plane is pulled by skirting, pictures and furniture that are not the wall
        """)
    }

    @Test("RoomPlan's own low confidence is taken seriously")
    func confidence() {
        let high = model.wallPlaneSigma(range: 3.0, confidence: .high)
        let medium = model.wallPlaneSigma(range: 3.0, confidence: .medium)
        let low = model.wallPlaneSigma(range: 3.0, confidence: .low)

        #expect(medium > high)
        #expect(low > medium * 1.5, "a wall RoomPlan only glimpsed deserves much less trust")
    }

    @Test("A corner is much worse than either wall that forms it")
    func cornersAmplify() {
        // RoomPlan does not measure corners; it intersects two fitted planes. The
        // intersection is worse than either input, which is why the scan can know exactly
        // where a wall's face is while being quite unsure where the wall stops.
        let plane = model.wallPlaneSigma(range: 3.0)
        let square = model.cornerSigma(planeSigma: plane, interiorAngle: Angle.radians(90))
        #expect(square > plane * 1.3)
        #expect(square < plane * 1.6, "a right angle is the best case: about sqrt(2)")
    }

    @Test("A shallow corner is the hardest thing in a house to scan")
    func shallowCorners() {
        let plane = model.wallPlaneSigma(range: 3.0)
        let square = model.cornerSigma(planeSigma: plane, interiorAngle: Angle.radians(90))
        let chamfer = model.cornerSigma(planeSigma: plane, interiorAngle: Angle.radians(135))
        let shallow = model.cornerSigma(planeSigma: plane, interiorAngle: Angle.radians(160))

        #expect(chamfer > square, "a 45-degree chamfer is worse than a square corner")
        #expect(shallow > chamfer, "and a nearly-flat join is worse still")
        // But it must stay finite: past about 15 degrees of separation RoomPlan has given
        // up and guessed, rather than returning something arbitrarily bad.
        #expect(model.cornerSigma(planeSigma: plane, interiorAngle: Angle.radians(179)).isFinite)
        #expect(model.cornerSigma(planeSigma: plane, interiorAngle: Angle.radians(179))
                < plane * 10)
    }

    @Test("A wall's length is less certain than its plane")
    func lengthVersusPlane() {
        let plane = model.wallPlaneSigma(range: 3.0)
        let length = model.wallLengthSigma(range: 3.0)
        #expect(length > plane * 1.8, """
        both ends are uncertain corners, so comparing a laser reading against the plane         error would flatter the scan badly
        """)
        // The resulting figure should be in the range published evaluations of RoomPlan
        // actually report for room dimensions: a couple of centimetres, not a millimetre.
        #expect(length > 0.015 && length < 0.060, "got \(length) m")
    }

    @Test("An irregular room is genuinely harder than a rectangular one")
    func irregularRoomsAreHarder() {
        let square = model.wallLengthSigma(
            range: 3.0, startAngle: Angle.radians(90), endAngle: Angle.radians(90)
        )
        let chamfered = model.wallLengthSigma(
            range: 3.0, startAngle: Angle.radians(135), endAngle: Angle.radians(90)
        )
        #expect(chamfered > square, """
        the chamfered and inset rooms in this house are not just awkward to draw, they are         measurably less certain, and the report should say so
        """)
    }

    @Test("Dark and glossy surfaces are harder")
    func difficultSurfaces() {
        let matte = model.sampleSigma(range: 3.0, difficultSurface: false)
        let gloss = model.sampleSigma(range: 3.0, difficultSurface: true)
        #expect(gloss > matte * 1.5)
    }

    @Test("Walking the house accumulates drift, and relocalising removes most of it")
    func drift() {
        // This is the error that is invisible in one room and decisive across a house.
        let shortWalk = model.relocalisationSigma(pathLength: 2)
        let longWalk = model.relocalisationSigma(pathLength: 30)

        #expect(longWalk > shortWalk)
        #expect(longWalk > 0.010, "thirty metres of walking must cost more than a centimetre")

        // As a random walk it grows with the square root of path, not linearly: ten times
        // the walk is about three times the error, not ten.
        let ratio = model.relocalisationSigma(pathLength: 30)
            / model.relocalisationSigma(pathLength: 3)
        #expect(ratio > 2.5 && ratio < 4.0, "square-root growth, got a ratio of \(ratio)")

        let relocalised = model.relocalisationSigma(pathLength: 30, relocalised: true)
        #expect(relocalised < longWalk * 0.5, "a saved world map should re-pin the origin")
        #expect(relocalised > 0, "but the match itself is not perfect")
    }

    @Test("The first room has no placement error, because it defines the frame")
    func originIsFree() {
        let analysis = MeasurementErrorAnalysis()
        let origin = analysis.placementBudget(
            pathFromOrigin: 20, relocalised: false, method: .origin
        )
        #expect(origin.total == 0)
    }

    @Test("Placing a room by hand is worse than any automatic method")
    func placementMethods() {
        let analysis = MeasurementErrorAnalysis()
        let continuous = analysis.placementBudget(
            pathFromOrigin: 15, relocalised: false, method: .continuousSession
        ).total
        let worldMap = analysis.placementBudget(
            pathFromOrigin: 15, relocalised: true, method: .worldMapRelocalization
        ).total
        let byHand = analysis.placementBudget(
            pathFromOrigin: 15, relocalised: false, method: .manualAlignment
        ).total

        #expect(worldMap < continuous)
        #expect(byHand > continuous, "lining two rooms up by eye is the worst option")
    }
}

// MARK: - Laser

@Suite("Laser meter error")
struct LaserErrorTests {
    let model = LaserErrorModel()

    @Test("A good reading is close to the meter's published figure")
    func specification() {
        // The DLR130K is specified at plus or minus 1.5 mm.
        let close = model.randomSigma(range: 1.0)
        #expect(close > 0.001 && close < 0.003, "got \(close)")
    }

    @Test("Range barely matters, unlike the phone")
    func rangeIsNearlyIrrelevant() {
        let near = model.randomSigma(range: 1.0)
        let far = model.randomSigma(range: 30.0)
        #expect(far > near)
        #expect(far < near * 4, """
        a laser meter is nearly range-independent over a house, which is exactly why it is \
        worth carrying one alongside the phone
        """)
    }

    @Test("Aiming off-square always reads long, never short")
    func cosineErrorIsOneSided() {
        // The beam measures the hypotenuse. There is no way to be off-axis and read short,
        // so this is a bias, and repeating the reading will not average it away.
        for degrees in [0.5, 1.0, 2.0, 5.0] {
            let bias = model.cosineBias(range: 4.0, offAxis: Angle.radians(degrees))
            #expect(bias > 0, "\(degrees) degrees off should read long")
        }
        #expect(model.cosineBias(range: 4.0, offAxis: 0) == 0)
    }

    @Test("The cosine error is small when square and grows fast when not")
    func cosineMagnitude() {
        // At 4 m, 2 degrees off is about 2.4 mm — comparable to the meter's own accuracy,
        // which is the point: past a couple of degrees the user, not the instrument, is the
        // limiting factor.
        let twoDegrees = model.cosineBias(range: 4.0, offAxis: Angle.radians(2))
        #expect(twoDegrees > 0.002 && twoDegrees < 0.004, "got \(twoDegrees)")

        let fiveDegrees = model.cosineBias(range: 4.0, offAxis: Angle.radians(5))
        #expect(fiveDegrees > twoDegrees * 4, "it grows quadratically for small angles")

        // It scales with distance, so the same sloppiness costs more across a long room.
        #expect(model.cosineBias(range: 8.0, offAxis: Angle.radians(2))
                > model.cosineBias(range: 4.0, offAxis: Angle.radians(2)) * 1.9)
    }

    @Test("A dark or glazed target widens the spread")
    func difficultTarget() {
        #expect(model.randomSigma(range: 4, difficultTarget: true)
                > model.randomSigma(range: 4) * 2)
    }

    @Test("The reference edge is a blunder, not a tolerance")
    func referenceEdge() {
        // Getting it wrong is 145 mm — two orders of magnitude past every other term here,
        // which is why the app confirms the setting rather than trying to absorb it.
        #expect(model.referenceEdgeBlunder > 0.14)
        #expect(model.referenceEdgeBlunder > model.sigma(range: 4) * 50)
    }

    @Test("The laser beats the phone at every range")
    func laserBeatsPhone() {
        let lidar = LiDARErrorModel()
        for range in [1.0, 2.0, 3.0, 4.0] {
            #expect(model.sigma(range: range) < lidar.wallPlaneSigma(range: range),
                    "at \(range) m a reading should still be worth taking")
        }
    }
}

// MARK: - Construction

@Suite("Construction error: the building itself")
struct ConstructionErrorTests {
    @Test("A longer wall bows more, in proportion")
    func bowScalesWithLength() {
        let model = ConstructionErrorModel.typical
        let short = model.bowSigma(wallLength: 2.0)
        let long = model.bowSigma(wallLength: 8.0)

        #expect(long > short * 3.5, "bow is a rate, not a constant")
        // The usual trade specification is a quarter inch in ten feet.
        let tenFeet = Length.fromFeet(10)
        let quarterInch = Length.fromInches(0.25)
        #expect(abs(model.bowSigma(wallLength: tenFeet) - quarterInch) < Length.fromInches(0.02),
                "the default should land on the common flatness tolerance")
    }

    @Test("A very short wall is not credited with perfection")
    func minimumFloor() {
        let model = ConstructionErrorModel.typical
        #expect(model.bowSigma(wallLength: 0.1) >= model.minimumSigma)
        #expect(model.sigma(wallLength: 0.05) > 0)
    }

    @Test("Out of plumb means a dimension differs between floor and ceiling")
    func plumb() {
        let model = ConstructionErrorModel.typical
        let standard = model.plumbSigma(wallHeight: Length.fromFeet(8))
        let cathedral = model.plumbSigma(wallHeight: Length.fromFeet(20))

        #expect(cathedral > standard * 2, """
        a twenty-foot wall leans further off plumb at the top than an eight-foot one, so a \
        cathedral room is genuinely harder to pin down than a normal one
        """)
        // Two walls bound a dimension, and they lean independently.
        #expect(model.plumbSigma(wallHeight: 2.4, wallsInvolved: 2)
                > model.plumbSigma(wallHeight: 2.4, wallsInvolved: 1))
    }

    @Test("The presets are ordered, and an old house is markedly worse than a new one")
    func presetsOrdered() {
        let length = Length.fromFeet(16)
        let new = ConstructionErrorModel.newConstruction.sigma(wallLength: length)
        let typical = ConstructionErrorModel.typical.sigma(wallLength: length)
        let older = ConstructionErrorModel.olderHome.sigma(wallLength: length)
        let poor = ConstructionErrorModel.poor.sigma(wallLength: length)

        #expect(new < typical)
        #expect(typical < older)
        #expect(older < poor)
        #expect(poor > new * 4, "the range across presets must be worth choosing between")
    }

    @Test("On a sixteen-foot wall, typical construction is about a third of an inch")
    func realisticMagnitude() {
        // A sanity check against the trade figures rather than against the code: sixteen
        // feet at a quarter inch per ten gives four tenths of an inch of bow, and the other
        // terms add a little.
        let sigma = ConstructionErrorModel.typical.sigma(wallLength: Length.fromFeet(16))
        #expect(sigma > Length.fromInches(0.2), "got \(sigma) m")
        #expect(sigma < Length.fromInches(0.6), "got \(sigma) m")
    }

    @Test("Out-of-square grows with how far you are from the corner")
    func squareness() {
        let model = ConstructionErrorModel.olderHome
        #expect(model.squarenessSigma(wallLength: 6) > model.squarenessSigma(wallLength: 2))
        // A degree out of square over four metres is seven centimetres at the far end,
        // which is why a skewed room must be left skewed rather than tidied up.
        #expect(model.squarenessSigma(wallLength: 4) > 0.05)
    }

    @Test("No amount of measuring reduces construction error")
    func notReducibleByMeasuring() {
        // The property that distinguishes it from everything else in the budget, stated as
        // a test so it cannot quietly stop being true.
        let analysis = MeasurementErrorAnalysis(construction: .olderHome)
        let length = Length.fromFeet(16)

        let scanned = analysis.budget(
            wallLength: length, wallHeight: 2.4384, hasLaserReading: false,
            captureConfidence: .high, fitSigma: 0.02
        )
        let measured = analysis.budget(
            wallLength: length, wallHeight: 2.4384, hasLaserReading: true,
            captureConfidence: .high, fitSigma: 0.002
        )

        #expect(measured.total < scanned.total, "a reading must help overall")
        #expect(abs(measured.construction - scanned.construction) < 1e-12,
                "but the building's own contribution is identical either way")
    }

    @Test("The presets round-trip through Codable, since they are a user setting")
    func codable() throws {
        let original = ConstructionErrorModel.olderHome
        let data = try JSONEncoder().encode(original)
        let back = try JSONDecoder().decode(ConstructionErrorModel.self, from: data)
        #expect(back == original)
        #expect(back.presetName == "Older home")
    }
}

// MARK: - The three together

@Suite("The three sources combined")
struct ErrorBudgetTests {
    @Test("Sources combine in quadrature, not by adding")
    func quadrature() {
        let budget = ErrorBudget(lidar: 0.003, laser: 0.004, construction: 0, fit: 0)
        #expect(abs(budget.total - 0.005) < 1e-9, "3-4-5: independent errors add in squares")
        #expect(budget.total < 0.003 + 0.004, "adding them outright would overstate the doubt")
    }

    @Test("The dominant source is identified, and it decides the advice")
    func dominance() {
        let scanLimited = ErrorBudget(lidar: 0.02, laser: 0, construction: 0.005, fit: 0.002)
        #expect(scanLimited.dominant == .lidar)
        #expect(scanLimited.isImprovableByMeasuring)
        #expect(scanLimited.dominant.advice.contains("laser"))

        let buildingLimited = ErrorBudget(lidar: 0.001, laser: 0.002, construction: 0.008)
        #expect(buildingLimited.dominant == .construction)
        #expect(!buildingLimited.isImprovableByMeasuring)
        #expect(buildingLimited.dominant.advice.lowercased().contains("no further measuring"))
    }

    @Test("A scanned wall is limited by the phone; a measured one by the building")
    func theWholePoint() {
        // This is the single most important behaviour in the whole error model. Before a
        // reading, the phone dominates and measuring helps enormously. After one, the
        // building dominates and measuring again is wasted effort. The app's advice depends
        // entirely on getting this crossover in the right place.
        let analysis = MeasurementErrorAnalysis(construction: .typical)
        let length = Length.fromFeet(14)

        let scanned = analysis.budget(
            wallLength: length, wallHeight: 2.4384, hasLaserReading: false,
            captureConfidence: .high, fitSigma: 0.015
        )
        let measured = analysis.budget(
            wallLength: length, wallHeight: 2.4384, hasLaserReading: true,
            captureConfidence: .high, fitSigma: 0.003
        )

        #expect(scanned.dominant == .lidar, "before a reading, the phone is the problem")
        #expect(measured.dominant == .construction, "after one, the house is")
        #expect(scanned.isImprovableByMeasuring)
        #expect(!measured.isImprovableByMeasuring)
    }

    @Test("Scanning alone does not reach an inch; one reading does")
    func theAccuracyTarget() {
        let analysis = MeasurementErrorAnalysis()
        let inch = Length.fromInches(1)
        let length = Length.fromFeet(14)

        let scanned = analysis.budget(
            wallLength: length, wallHeight: 2.4384, hasLaserReading: false,
            captureConfidence: .high, fitSigma: 0.015
        )
        let measured = analysis.budget(
            wallLength: length, wallHeight: 2.4384, hasLaserReading: true,
            captureConfidence: .high, fitSigma: 0.003
        )

        #expect(!analysis.meets(inch, budget: scanned), """
        RoomPlan on its own cannot deliver one inch — which is the entire reason this app \
        asks for laser readings at all
        """)
        #expect(analysis.meets(inch, budget: measured), "one reading should get there")
    }

    @Test("An old house cannot reach an inch even when perfectly measured")
    func honestAboutOldHouses() {
        // An uncomfortable result that the app must not hide. On a long wall in a house
        // with 1-in-240 tolerances, the building alone exceeds half an inch of sigma, so
        // the 95% interval passes an inch however carefully it is measured.
        let analysis = MeasurementErrorAnalysis(construction: .poor)
        let longWall = Length.fromFeet(24)
        let budget = analysis.budget(
            wallLength: longWall, wallHeight: 2.4384, hasLaserReading: true,
            captureConfidence: .high, fitSigma: 0.002
        )
        #expect(!analysis.meets(Length.fromInches(1), budget: budget))
        #expect(budget.dominant == .construction)
        #expect(analysis.advice(for: budget)?.contains("No further measuring") == true,
                "and it must say so rather than sending the user back to re-measure")
    }

    @Test("Advice is withheld when a wall is already good enough")
    func noAdviceWhenFine() {
        let analysis = MeasurementErrorAnalysis()
        let good = analysis.budget(
            wallLength: 3, wallHeight: 2.4384, hasLaserReading: true,
            captureConfidence: .high, fitSigma: 0.002
        )
        #expect(analysis.advice(for: good) == nil)
    }

    @Test("Solver weights come from the error models, so the two cannot disagree")
    func weightsAreDerived() {
        let typical = MeasurementErrorAnalysis(construction: .typical).solverWeights()
        let old = MeasurementErrorAnalysis(construction: .olderHome).solverWeights()

        #expect(old.constructionSigma > typical.constructionSigma)
        #expect(typical.laserSigma < typical.captureSigma, "the meter must outrank the phone")
        #expect(typical.incompleteCaptureSigma > typical.captureSigma)
        #expect(old.constructionModel == .olderHome, "the model travels with the weights")
    }

    @Test("Every source is reported, even when one dominates")
    func allFourVisible() {
        let analysis = MeasurementErrorAnalysis()
        let budget = analysis.budget(
            wallLength: 4, wallHeight: 2.4384, hasLaserReading: true,
            captureConfidence: .medium, fitSigma: 0.004
        )
        #expect(budget.lidar > 0, "the scan still orients the wall even when measured")
        #expect(budget.laser > 0)
        #expect(budget.construction > 0)
        #expect(ErrorBudget.Source.allCases.count == 4)
        for source in ErrorBudget.Source.allCases {
            #expect(!source.displayName.isEmpty)
            #expect(!source.advice.isEmpty)
        }
    }
}

@Suite("Scanning alone versus scanning plus readings")
struct ScanVersusMeasuredTests {
    /// Solves the fixture twice: as scanned, and with every reading applied.
    private func solve(measured: Bool) -> [WallAccuracy] {
        let truth = FixtureBuilder.project(.truth)
        var project = FixtureBuilder.project(.captured)
        if measured {
            project = FixtureMeasurements.addMeasurements(to: project, truth: truth)
        }
        let solver = CorrectionSolver(
            weights: MeasurementErrorAnalysis().solverWeights()
        )
        return project.levels.flatMap {
            solver.correct(level: $0, links: project.links).report.accuracy
        }
    }

    @Test("Readings make a large, visible difference, not a token one")
    func readingsMatter() {
        // If the adjustment trusts the scan too much, a fully measured house looks barely
        // better than an unmeasured one — and the app's whole premise, that it is worth
        // walking round with a laser meter, quietly stops being true. This is the test that
        // keeps that honest.
        let scanned = solve(measured: false)
        let measured = solve(measured: true)

        let scannedWorst = scanned.map(\.confidenceInterval95).max()!
        let measuredWorst = measured.map(\.confidenceInterval95).max()!
        #expect(measuredWorst < scannedWorst)

        let scannedTypical = scanned.map(\.confidenceInterval95).sorted()[scanned.count / 2]
        let measuredTypical = measured.map(\.confidenceInterval95).sorted()[measured.count / 2]
        #expect(scannedTypical > measuredTypical * 1.8, """
        a typical wall should be at least nearly twice as uncertain before it is measured; \
        got \\(scannedTypical) scanned against \\(measuredTypical) measured
        """)
    }

    @Test("Scanning alone misses the one-inch target on most walls")
    func scanningAloneIsNotEnough() {
        let scanned = solve(measured: false)
        let inch = Length.fromInches(1)
        let outside = scanned.filter { $0.confidenceInterval95 > inch }
        #expect(Double(outside.count) > Double(scanned.count) * 0.5, """
        RoomPlan on its own cannot deliver an inch across a house — \\(outside.count) of \
        \\(scanned.count) walls outside is too few to be plausible
        """)
        #expect(scanned.allSatisfy { !$0.hasLaserReading })
    }

    @Test("Measuring moves walls from measurement-limited to building-limited")
    func theCrossover() {
        let scanned = solve(measured: false)
        let measured = solve(measured: true)

        let scannedBuildingLimited = scanned.filter { $0.limitedBy == .construction }.count
        let measuredBuildingLimited = measured.filter { $0.limitedBy == .construction }.count
        #expect(measuredBuildingLimited > scannedBuildingLimited * 2, """
        before measuring, the phone should be the limit nearly everywhere; after, the \
        building should be
        """)
    }
}
