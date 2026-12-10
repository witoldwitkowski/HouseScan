import Foundation

/// Where the uncertainty in a dimension comes from, and how much each source contributes.
///
/// Four things limit how well a distance in this house is known, and they behave so
/// differently that collapsing them into one number throws away the only information that
/// tells you what to do next:
///
/// - **LiDAR**, the phone's time-of-flight sensor. Grows with range and with how obliquely
///   the beam strikes the surface, and the world drifts as you walk.
/// - **Laser**, the hand-held meter. Small and nearly constant, but with a one-sided bias
///   when the beam is not square to the target.
/// - **Construction**, the building itself. A wall bows, leans and varies in thickness, so
///   the single straight plane the model draws is an idealisation of something that is not
///   straight. No instrument reduces this.
/// - **Fit**, what the least-squares adjustment leaves over once every reading is reconciled.
///
/// They are independent, so they combine in quadrature. Keeping them apart is what lets the
/// app say "measure this wall again" rather than "this wall is a bit uncertain", and what
/// stops it telling you to re-measure something that is already as good as the house.
public struct ErrorBudget: Sendable, Hashable {
    /// Standard deviation contributed by the phone's depth sensing, in metres.
    public var lidar: Double
    /// Standard deviation contributed by the laser meter, in metres.
    public var laser: Double
    /// Standard deviation contributed by how the building was actually built, in metres.
    public var construction: Double
    /// Standard deviation left by the adjustment, in metres.
    public var fit: Double

    public init(lidar: Double = 0, laser: Double = 0, construction: Double = 0, fit: Double = 0) {
        self.lidar = lidar
        self.laser = laser
        self.construction = construction
        self.fit = fit
    }

    /// All four in quadrature.
    public var total: Double {
        (lidar * lidar + laser * laser + construction * construction + fit * fit).squareRoot()
    }

    /// Half-width of the 95% interval: what "plus or minus" should mean.
    public var confidenceInterval95: Double { 1.96 * total }

    /// The largest single contributor, which is the one worth attacking.
    public var dominant: Source {
        let pairs: [(Source, Double)] = [
            (.lidar, lidar), (.laser, laser), (.construction, construction), (.fit, fit),
        ]
        return pairs.max { $0.1 < $1.1 }?.0 ?? .construction
    }

    /// Whether the dominant source is one more measuring could improve.
    public var isImprovableByMeasuring: Bool {
        switch dominant {
        case .lidar, .fit: true
        case .laser: false   // already at the meter's precision
        case .construction: false
        }
    }

    public enum Source: String, Sendable, CaseIterable {
        case lidar, laser, construction, fit

        public var displayName: String {
            switch self {
            case .lidar: "Phone scan"
            case .laser: "Laser meter"
            case .construction: "The building itself"
            case .fit: "Fitting the readings together"
            }
        }

        /// What, if anything, the user can do about it.
        public var advice: String {
            switch self {
            case .lidar:
                "A laser reading on this wall would replace the scan and tighten it sharply."
            case .laser:
                "Already at the meter's precision. Repeat readings would help only slightly."
            case .construction:
                "This is the wall itself — its bow and lean. No further measuring will improve it."
            case .fit:
                "The readings around this wall disagree slightly. Another reading would settle it."
            }
        }
    }

    public static func + (a: ErrorBudget, b: ErrorBudget) -> ErrorBudget {
        ErrorBudget(
            lidar: (a.lidar * a.lidar + b.lidar * b.lidar).squareRoot(),
            laser: (a.laser * a.laser + b.laser * b.laser).squareRoot(),
            construction: (a.construction * a.construction + b.construction * b.construction).squareRoot(),
            fit: (a.fit * a.fit + b.fit * b.fit).squareRoot()
        )
    }
}

// MARK: - LiDAR

/// The phone's time-of-flight depth sensor, as it behaves in a real room.
///
/// Apple's LiDAR Scanner is a direct time-of-flight array with a working range of roughly
/// 0.2 to 5 metres. Its error is not one number:
///
/// - It **grows with range**. Published measurements of the sensor put it near a centimetre
///   at a metre and two to three centimetres at five, which fits a constant term plus a term
///   growing with the square of range.
/// - It **grows with obliquity**. A beam striking a wall at a glancing angle spreads its
///   footprint over a larger patch and the returned distance is an average across it, so the
///   error scales roughly as `1 / cos(incidence)`.
/// - **RoomPlan averages it away, partly.** A wall plane is fitted to many thousands of
///   samples, so the random part falls roughly as the square root of the sample count. What
///   survives is the systematic part: the sensor's own bias, and the plane fit being pulled
///   by furniture and skirting.
/// - **The world drifts.** ARKit's origin wanders as you walk, typically on the order of a
///   centimetre per metre of path. Two rooms scanned ten metres apart in one session are
///   placed relative to each other with that error, which is why a whole-house scan is far
///   less certain than any single room within it.
public struct LiDARErrorModel: Sendable, Hashable {
    /// Depth noise on a single sample at one metre, head-on, in metres.
    public var baseNoise: Double
    /// Coefficient of the range-squared growth term, per metre squared.
    public var rangeCoefficient: Double
    /// How much of the random error survives RoomPlan's plane fitting.
    ///
    /// Not zero: averaging removes noise but not bias, and the plane is pulled by skirting,
    /// pictures and furniture that are not the wall.
    public var planeFitRetention: Double
    /// Systematic error that no amount of averaging removes, in metres.
    public var systematicBias: Double
    /// Positional drift of ARKit's world origin, per metre of path walked.
    public var driftPerMetre: Double
    /// Extra error when a surface is dark, glossy or glazed, as a multiplier.
    public var difficultSurfaceFactor: Double

    public init(
        baseNoise: Double = 0.010,
        rangeCoefficient: Double = 0.0008,
        planeFitRetention: Double = 0.25,
        systematicBias: Double = 0.008,
        driftPerMetre: Double = 0.010,
        difficultSurfaceFactor: Double = 1.8
    ) {
        self.baseNoise = baseNoise
        self.rangeCoefficient = rangeCoefficient
        self.planeFitRetention = planeFitRetention
        self.systematicBias = systematicBias
        self.driftPerMetre = driftPerMetre
        self.difficultSurfaceFactor = difficultSurfaceFactor
    }

    /// Error on one depth sample at a given range and incidence angle.
    ///
    /// `incidence` is the angle between the beam and the surface normal: zero is head-on.
    public func sampleSigma(range: Double, incidence: Double = 0, difficultSurface: Bool = false) -> Double {
        let r = max(range, 0.2)
        let noise = baseNoise + rangeCoefficient * r * r
        // Clamped: past about 80 degrees the sensor returns nothing useful rather than
        // something infinitely bad, so the model should not go to infinity either.
        let obliquity = 1 / max(cos(min(abs(incidence), Angle.radians(80))), 0.17)
        let surface = difficultSurface ? difficultSurfaceFactor : 1
        return noise * obliquity * surface
    }

    /// Error on a wall plane as RoomPlan reports it, after fitting.
    public func wallPlaneSigma(
        range: Double, incidence: Double = 0,
        confidence: CaptureConfidence = .high,
        difficultSurface: Bool = false
    ) -> Double {
        let random = sampleSigma(range: range, incidence: incidence, difficultSurface: difficultSurface)
            * planeFitRetention
        let combined = (random * random + systematicBias * systematicBias).squareRoot()
        return combined * Self.confidenceFactor(confidence)
    }

    /// Error in a *corner*, where two fitted wall planes intersect.
    ///
    /// Markedly worse than either plane. Two planes each uncertain by sigma meet at a point
    /// whose uncertainty is roughly `sigma·sqrt(2)/sin(angle)`: at a right angle that is
    /// about 1.4 times the plane error, and at the shallow angles of a chamfered or skewed
    /// room it blows up. This is why RoomPlan's room *dimensions* are so much worse than its
    /// wall *planes*, and why a 45-degree corner is the hardest thing in a house to scan.
    public func cornerSigma(
        planeSigma: Double, interiorAngle: Double = .pi / 2
    ) -> Double {
        // Clamped at 15 degrees: past that the intersection is so ill-conditioned that
        // RoomPlan has usually given up and guessed rather than returning something
        // arbitrarily bad.
        let sine = max(abs(sin(interiorAngle)), sin(Angle.radians(15)))
        return planeSigma * 2.0.squareRoot() / sine
    }

    /// Error in a wall's *length* as RoomPlan reports it.
    ///
    /// Both ends are corners, and both are uncertain, so this is what should be compared
    /// against a laser reading — not the plane error, which flatters the scan by describing
    /// only how well it knows where the wall's face is, not where the wall stops.
    public func wallLengthSigma(
        range: Double,
        incidence: Double = 0,
        confidence: CaptureConfidence = .high,
        startAngle: Double = .pi / 2,
        endAngle: Double = .pi / 2,
        difficultSurface: Bool = false
    ) -> Double {
        let plane = wallPlaneSigma(
            range: range, incidence: incidence,
            confidence: confidence, difficultSurface: difficultSurface
        )
        let a = cornerSigma(planeSigma: plane, interiorAngle: startAngle)
        let b = cornerSigma(planeSigma: plane, interiorAngle: endAngle)
        // The two corners share the wall's own plane, so their errors along the wall are
        // largely independent even though their errors across it are not.
        return (a * a + b * b).squareRoot()
    }

    /// RoomPlan's own verdict on a surface, turned into a multiplier.
    ///
    /// A wall it marks low-confidence is usually one it only glimpsed, or inferred from two
    /// edges, so it deserves markedly less trust than the geometry alone suggests.
    public static func confidenceFactor(_ confidence: CaptureConfidence) -> Double {
        switch confidence {
        case .high: 1.0
        case .medium: 1.8
        case .low: 3.5
        }
    }

    /// Error in placing one room relative to another, given the path walked between them.
    ///
    /// This is the error that matters for a whole house and is invisible within a single
    /// room: each room can be internally excellent while sitting a couple of centimetres
    /// from where it belongs relative to the room three doors away.
    public func relocalisationSigma(pathLength: Double, relocalised: Bool = false) -> Double {
        // Drift accumulates as a random walk, so it grows with the square root of path
        // length rather than linearly.
        let drift = driftPerMetre * max(pathLength, 0).squareRoot() * 3.16 // sqrt(10) normalisation
        // Relocalising against a saved world map re-pins the origin and removes most of it,
        // but leaves the registration error of the match itself.
        return relocalised ? (drift * 0.35 + 0.004) : drift
    }

    /// A sensible default distance from phone to wall while scanning a room of this size.
    ///
    /// RoomPlan is used by walking the perimeter, so the typical standoff is a couple of
    /// metres rather than the room's full width.
    public static func typicalScanRange(roomDiagonal: Double) -> Double {
        min(max(roomDiagonal / 3, 1.0), 4.5)
    }
}

// MARK: - Laser

/// A hand-held laser distance meter, as it behaves in a real hand.
///
/// The published accuracy is the easy part. What actually limits a reading is usually the
/// person holding it:
///
/// - **Off-axis aiming is one-sided.** A beam that is not square to the target measures the
///   hypotenuse, so it reads *long*, never short, by `d·(1/cos α − 1)`. At four metres, two
///   degrees off is about 2.5 mm. This is a bias, not noise, and averaging repeated readings
///   will not remove it.
/// - **The reference edge** is a whole body length — 145 mm on the DLR130K — if it is set
///   wrong, which is why the app confirms it once and records it with every reading.
/// - **Dark, glossy and glazed surfaces** scatter less light back, widening the spread and
///   sometimes defeating the meter entirely.
public struct LaserErrorModel: Sendable, Hashable {
    /// The meter's specified accuracy under favourable conditions, in metres.
    /// The Bosch DLR130K is specified at ±1.5 mm.
    public var specifiedAccuracy: Double
    /// Additional error proportional to range, per metre.
    public var perMetre: Double
    /// Typical aiming error, in radians, when the user is bracing against a wall.
    public var typicalAimingError: Double
    /// Multiplier for a dark, glossy or glazed target.
    public var difficultTargetFactor: Double
    /// Length of the meter body, for reference-edge arithmetic.
    public var bodyLength: Double

    public init(
        specifiedAccuracy: Double = 0.0015,
        perMetre: Double = 0.0001,
        typicalAimingError: Double = Angle.radians(1.5),
        difficultTargetFactor: Double = 2.5,
        bodyLength: Double = 0.145
    ) {
        self.specifiedAccuracy = specifiedAccuracy
        self.perMetre = perMetre
        self.typicalAimingError = typicalAimingError
        self.difficultTargetFactor = difficultTargetFactor
        self.bodyLength = bodyLength
    }

    /// Random spread on a single reading.
    public func randomSigma(range: Double, difficultTarget: Bool = false) -> Double {
        let base = specifiedAccuracy + perMetre * max(range, 0)
        return base * (difficultTarget ? difficultTargetFactor : 1)
    }

    /// The one-sided error from not aiming square, which always reads long.
    ///
    /// Returned as a magnitude; it is a bias, so the caller adds it rather than combining it
    /// in quadrature with the random part.
    public func cosineBias(range: Double, offAxis: Double? = nil) -> Double {
        let alpha = abs(offAxis ?? typicalAimingError)
        guard alpha > 0 else { return 0 }
        return range * (1 / cos(min(alpha, Angle.radians(45))) - 1)
    }

    /// Everything the meter contributes to one reading.
    ///
    /// The cosine bias is folded in as a third of its magnitude, because the user is as
    /// likely to be nearly square as badly off and the figure above is a worst case for
    /// ordinary handheld use. It is never subtracted: a mis-aimed meter cannot read short.
    public func sigma(range: Double, difficultTarget: Bool = false, offAxis: Double? = nil) -> Double {
        let random = randomSigma(range: range, difficultTarget: difficultTarget)
        let bias = cosineBias(range: range, offAxis: offAxis) / 3
        return (random * random + bias * bias).squareRoot()
    }

    /// Error if the reference edge is set to the wrong end of the meter.
    ///
    /// Not part of the budget: it is a blunder, not a tolerance. Exposed so the app can say
    /// how large the mistake would be when it asks the user to confirm the setting.
    public var referenceEdgeBlunder: Double { bodyLength }
}

// MARK: - Construction

/// How far a real building departs from the straight, square, plumb idealisation the model
/// draws.
///
/// None of this is measurement error, and no instrument reduces any of it. A wall is built
/// from timber that is not perfectly straight, fixed to a floor that is not perfectly level,
/// and covered in a board that is not perfectly flat. The usual trade tolerance is quoted
/// per unit length — a quarter of an inch in ten feet is a common specification for wall
/// flatness — so these are rates, not constants, and a long wall is genuinely less
/// well-described by a single number than a short one.
public struct ConstructionErrorModel: Sendable, Hashable, Codable {
    /// Bow along a wall's length, as a fraction of that length.
    ///
    /// A quarter of an inch in ten feet is 1/480.
    public var bowPerUnitLength: Double
    /// Lean out of plumb, as a fraction of wall height. Decides how much a dimension taken at
    /// the floor differs from the same dimension at the ceiling.
    public var plumbPerUnitHeight: Double
    /// Variation in a wall's thickness along its length, in metres.
    public var thicknessVariation: Double
    /// How far a nominally square corner departs from a right angle, in radians.
    public var squarenessTolerance: Double
    /// Departure of a floor from level, as a fraction of span.
    public var floorLevelPerUnitSpan: Double
    /// A floor on the smallest meaningful construction error, in metres, so a very short
    /// wall is not credited with implausible perfection.
    public var minimumSigma: Double

    public init(
        bowPerUnitLength: Double = 1.0 / 480.0,
        plumbPerUnitHeight: Double = 1.0 / 480.0,
        thicknessVariation: Double = 0.003,
        squarenessTolerance: Double = Angle.radians(0.4),
        floorLevelPerUnitSpan: Double = 1.0 / 480.0,
        minimumSigma: Double = 0.002
    ) {
        self.bowPerUnitLength = bowPerUnitLength
        self.plumbPerUnitHeight = plumbPerUnitHeight
        self.thicknessVariation = thicknessVariation
        self.squarenessTolerance = squarenessTolerance
        self.floorLevelPerUnitSpan = floorLevelPerUnitSpan
        self.minimumSigma = minimumSigma
    }

    // MARK: Presets

    /// Modern work built to a specification and inspected.
    public static let newConstruction = ConstructionErrorModel(
        bowPerUnitLength: 1.0 / 720.0,
        plumbPerUnitHeight: 1.0 / 720.0,
        thicknessVariation: 0.0015,
        squarenessTolerance: Angle.radians(0.2),
        floorLevelPerUnitSpan: 1.0 / 720.0,
        minimumSigma: 0.0015
    )

    /// Ordinary stud-and-plasterboard housing in reasonable condition. The default.
    public static let typical = ConstructionErrorModel()

    /// An older house: lath and plaster, settled framing, floors that have moved.
    public static let olderHome = ConstructionErrorModel(
        bowPerUnitLength: 1.0 / 240.0,
        plumbPerUnitHeight: 1.0 / 240.0,
        thicknessVariation: 0.008,
        squarenessTolerance: Angle.radians(1.0),
        floorLevelPerUnitSpan: 1.0 / 240.0,
        minimumSigma: 0.004
    )

    /// Visibly poor work, or a building that has moved a great deal: rubble walls, additions
    /// butted onto older fabric, obvious settlement.
    public static let poor = ConstructionErrorModel(
        bowPerUnitLength: 1.0 / 120.0,
        plumbPerUnitHeight: 1.0 / 120.0,
        thicknessVariation: 0.015,
        squarenessTolerance: Angle.radians(2.0),
        floorLevelPerUnitSpan: 1.0 / 120.0,
        minimumSigma: 0.006
    )

    public static let allPresets: [(name: String, detail: String, model: ConstructionErrorModel)] = [
        ("New construction", "Built to a modern specification and inspected", .newConstruction),
        ("Typical", "Ordinary stud and plasterboard in good order", .typical),
        ("Older home", "Lath and plaster, settled framing, floors that have moved", .olderHome),
        ("Poor or heavily altered", "Rubble walls, additions, visible settlement", .poor),
    ]

    /// The preset this matches, if any, for showing the current setting back to the user.
    public var presetName: String? {
        Self.allPresets.first { $0.model == self }?.name
    }

    // MARK: Contributions

    /// How much a wall of this length departs from the straight line between its corners.
    public func bowSigma(wallLength: Double) -> Double {
        max(abs(wallLength) * bowPerUnitLength, minimumSigma)
    }

    /// How much a dimension changes between floor and ceiling because the walls lean.
    ///
    /// Both walls bounding a dimension can lean, and independently, so the two combine.
    public func plumbSigma(wallHeight: Double, wallsInvolved: Int = 2) -> Double {
        let perWall = abs(wallHeight) * plumbPerUnitHeight
        return perWall * Double(max(wallsInvolved, 1)).squareRoot()
    }

    /// How much a dimension varies between floor and ceiling because the walls lean.
    ///
    /// Reported on its own rather than folded into the tolerance below, because it is a
    /// different kind of statement. The tolerance says how well the dimension is known *at
    /// the height it was measured*; this says how much a different height would differ. A
    /// cathedral room with a six-metre wall can be known to a quarter inch at waist height
    /// and still be an inch wider at the ridge, and quoting one number for both would be
    /// either pessimistic at the bottom or wrong at the top.
    public func plumbRange(wallHeight: Double, endWalls: Int = 2) -> Double {
        plumbSigma(wallHeight: wallHeight, wallsInvolved: endWalls) * 2
    }

    /// Everything the building contributes to one horizontal dimension, at the height it
    /// was measured.
    ///
    /// - The **bow** term dominates, and grows with length: a long wall is genuinely less
    ///   well described by a single number than a short one.
    /// - The **thickness** term enters because an inside dimension runs between two wall
    ///   faces, each half a thickness from its centreline; if the thickness varies, so does
    ///   the inside dimension.
    /// - The **plumb** term appears only in proportion to how unsure we are of the height
    ///   the reading was taken at. A reading pins the dimension at its own height, so the
    ///   full floor-to-ceiling lean belongs in `plumbRange`, not here.
    public func sigma(
        wallLength: Double,
        wallHeight: Double = 2.4384,
        endWalls: Int = 2,
        measurementHeightUncertainty: Double = 0.3
    ) -> Double {
        let bow = bowSigma(wallLength: wallLength)
        let heightSpan = min(abs(measurementHeightUncertainty), abs(wallHeight))
        let plumb = plumbSigma(wallHeight: heightSpan, wallsInvolved: endWalls)
        // Half a thickness at each end, and the two ends are independent.
        let thickness = thicknessVariation / 2 * Double(max(endWalls, 1)).squareRoot()
        return (bow * bow + plumb * plumb + thickness * thickness).squareRoot()
    }

    /// The longest wall whose length can still be known to a given tolerance.
    ///
    /// Past this, bow alone exceeds the target and no instrument can recover it. Worth
    /// stating plainly: it is the honest limit of what the app can promise.
    public func longestWallMeeting(_ tolerance: Double) -> Double {
        // 1.96 sigma must fit inside the tolerance, and bow is the term that grows.
        (tolerance / 1.96) / max(bowPerUnitLength, 1e-9)
    }

    /// How far out of square a corner may be, expressed as a displacement at the far end of
    /// a wall of the given length.
    public func squarenessSigma(wallLength: Double) -> Double {
        abs(wallLength) * tan(squarenessTolerance)
    }

    /// How far a floor may be from level across a span.
    public func floorLevelSigma(span: Double) -> Double {
        abs(span) * floorLevelPerUnitSpan
    }

    /// A plain-language account of what this setting means on a wall of a given length.
    public func describe(wallLength: Double, formatter: DimensionFormatter = .standard) -> String {
        let bow = bowSigma(wallLength: wallLength)
        return """
        On a \(formatter.feetInches(wallLength)) wall this allows about \
        \(formatter.tolerance(bow)) of bow, and corners up to \
        \(String(format: "%.1f", squarenessTolerance * 180 / .pi))° out of square.
        """
    }
}
