import Foundation

/// Works out, for each wall, how much each source of error contributes.
///
/// This is where the three models meet the actual house. A wall's budget depends on its
/// length, its height, whether it was measured or only scanned, how far the phone was from
/// it, how confident RoomPlan was, and how far the room sits from where the scan started.
public struct MeasurementErrorAnalysis: Sendable {
    public var lidar: LiDARErrorModel
    public var laser: LaserErrorModel
    public var construction: ConstructionErrorModel

    public init(
        lidar: LiDARErrorModel = LiDARErrorModel(),
        laser: LaserErrorModel = LaserErrorModel(),
        construction: ConstructionErrorModel = .typical
    ) {
        self.lidar = lidar
        self.laser = laser
        self.construction = construction
    }

    /// The error budget for one wall's inside length.
    ///
    /// `fitSigma` comes from the adjustment's covariance and is the authoritative statement
    /// of how well *measurement* pins this wall down: it already folds in the scan, every
    /// laser reading that bears on the wall, and — importantly — the information the wall
    /// inherits through shared geometry from rooms either side of it. A wall with no reading
    /// of its own can still be well determined because the room next door was measured, and
    /// the covariance knows that even though a "does this wall have a reading" test does not.
    ///
    /// So the instrument terms here *decompose* the fit rather than adding to it. The
    /// nominal LiDAR and laser figures say how the measurement uncertainty is apportioned
    /// between the two instruments; the fit's magnitude says how large it is in total.
    /// Construction is genuinely separate and is added on top, because the covariance knows
    /// nothing about whether the wall is straight.
    public func budget(
        wallLength: Double,
        wallHeight: Double,
        hasLaserReading: Bool,
        captureConfidence: CaptureConfidence,
        scanRange: Double? = nil,
        cornerAngles: (start: Double, end: Double) = (.pi / 2, .pi / 2),
        fitSigma: Double
    ) -> ErrorBudget {
        let range = scanRange ?? LiDARErrorModel.typicalScanRange(roomDiagonal: wallLength)

        // What each instrument would contribute on its own. Used only for their ratio: the
        // scan still orients a measured wall, so its share never falls to zero.
        let nominalLidar = lidar.wallLengthSigma(
            range: range, confidence: captureConfidence,
            startAngle: cornerAngles.start, endAngle: cornerAngles.end
        ) * (hasLaserReading ? 0.1 : 1.0)
        let nominalLaser = hasLaserReading ? laser.sigma(range: wallLength) : 0

        let nominalVariance = nominalLidar * nominalLidar + nominalLaser * nominalLaser
        let measured = max(fitSigma, 0)

        let lidarTerm: Double
        let laserTerm: Double
        if nominalVariance > 0 {
            let lidarShare = (nominalLidar * nominalLidar) / nominalVariance
            lidarTerm = measured * lidarShare.squareRoot()
            laserTerm = measured * (1 - lidarShare).squareRoot()
        } else {
            lidarTerm = measured
            laserTerm = 0
        }

        return ErrorBudget(
            lidar: lidarTerm,
            laser: laserTerm,
            construction: construction.sigma(wallLength: wallLength, wallHeight: wallHeight),
            fit: 0 // fully attributed to the instruments above
        )
    }

    /// The extra uncertainty in placing one room relative to the rest of the house.
    ///
    /// Invisible inside a single room and decisive across a whole house: each room can be
    /// internally excellent while sitting two centimetres from where it belongs relative to
    /// a room at the other end of the building.
    public func placementBudget(
        pathFromOrigin: Double, relocalised: Bool, method: PlacementMethod
    ) -> ErrorBudget {
        var sigma = lidar.relocalisationSigma(pathLength: pathFromOrigin, relocalised: relocalised)
        switch method {
        case .origin:
            // The first room defines the frame, so it has no placement error by definition.
            return ErrorBudget()
        case .continuousSession:
            break // the drift figure already describes this
        case .worldMapRelocalization:
            sigma *= 0.6
        case .manualAlignment:
            // Lining two rooms up by hand on a shared doorway is fair for position but poor
            // for rotation, and a small rotation error becomes a large position error at the
            // far end of a room.
            sigma = (sigma * sigma + 0.030 * 0.030).squareRoot()
        }
        return ErrorBudget(lidar: sigma)
    }

    /// Whether a dimension meets a stated target, at 95% confidence.
    public func meets(_ target: Double, budget: ErrorBudget) -> Bool {
        budget.confidenceInterval95 <= target + 1e-9
    }

    /// What the user should do next about this wall, if anything.
    public func advice(for budget: ErrorBudget, target: Double = Length.fromInches(1)) -> String? {
        guard budget.confidenceInterval95 > target else { return nil }
        return budget.dominant.advice
    }

    /// Solver weights derived from the error models, so the adjustment and the reporting
    /// cannot disagree about how good anything is.
    public func solverWeights(
        laserRange: Double = 4.0, typicalWallLength: Double = 4.0
    ) -> SolverWeights {
        // The length of a scanned wall, not the position of its plane: the solver is
        // constraining distances between corners, and a corner is where two fitted planes
        // intersect. Using the plane figure here made the adjustment trust the scan about
        // twice as much as it deserves, and a house with no readings at all came out
        // looking nearly as good as one fully measured.
        let range = LiDARErrorModel.typicalScanRange(roomDiagonal: typicalWallLength)
        return SolverWeights(
            laserSigma: laser.sigma(range: laserRange),
            captureSigma: lidar.wallLengthSigma(range: range),
            incompleteCaptureSigma: lidar.wallLengthSigma(range: range, confidence: .low),
            constructionSigma: construction.sigma(wallLength: typicalWallLength),
            constructionModel: construction,
            squarenessThreshold: Angle.radians(12),
            parallelThreshold: Angle.radians(8)
        )
    }
}
