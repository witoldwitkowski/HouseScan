import Foundation

/// How strongly each kind of information pulls on the solution, as a standard deviation
/// in metres. Smaller means trusted more.
public struct SolverWeights: Sendable {
    /// Laser readings: the DLR130K is specified at about ±1.5 mm; ±3 mm is a safe sigma.
    public var laserSigma: Double
    /// RoomPlan geometry, held lightly so measurements win.
    public var captureSigma: Double
    /// Capture geometry for a wall with incomplete edges.
    public var incompleteCaptureSigma: Double
    /// Soft constraint keeping near-square corners square. A sigma in metres: how far the
    /// far end of a wall may sit out of square before the nudge is felt. Deliberately
    /// looser than the capture anchor, so a genuinely skewed room stays skewed and a laser
    /// diagonal always wins.
    public var squarenessSigma: Double
    /// Soft constraint keeping near-parallel walls parallel, in metres.
    public var parallelSigma: Double
    /// Soft constraint keeping shared walls at the measured thickness apart.
    public var sharedWallSigma: Double
    /// How far a real wall departs from the straight line the model draws between its
    /// corners: bow along its length, lean out of plumb, and thickness that varies.
    ///
    /// This is **not** measurement error. A tape and a laser can both be perfectly right and
    /// still disagree, because a stud wall bows a quarter of an inch over sixteen feet and
    /// leans a little off plumb, so a reading taken at the skirting and one taken at head
    /// height are measuring genuinely different distances. Modelling walls as straight
    /// vertical planes means that difference has nowhere to go, and without this term the
    /// solver blames the person holding the meter.
    ///
    /// A quarter of an inch is ordinary for competent stud-and-plasterboard work. Raise it
    /// for an old house with lath and plaster, lower it for new concrete.
    public var constructionSigma: Double
    /// The building model these weights came from, carried through so the reporting and the
    /// adjustment cannot end up describing different houses.
    public var constructionModel: ConstructionErrorModel
    /// Corners within this angle of 90° are nudged square.
    public var squarenessThreshold: Double
    /// Walls within this angle of parallel are nudged parallel.
    public var parallelThreshold: Double

    public init(
        laserSigma: Double = 0.003,
        captureSigma: Double = 0.05,
        incompleteCaptureSigma: Double = 0.15,
        squarenessSigma: Double = 0.20,
        parallelSigma: Double = 0.25,
        sharedWallSigma: Double = 0.01,
        constructionSigma: Double = 0.006, // about a quarter of an inch
        constructionModel: ConstructionErrorModel = .typical,
        squarenessThreshold: Double = Angle.radians(12),
        parallelThreshold: Double = Angle.radians(8)
    ) {
        self.laserSigma = laserSigma
        self.captureSigma = captureSigma
        self.incompleteCaptureSigma = incompleteCaptureSigma
        self.squarenessSigma = squarenessSigma
        self.parallelSigma = parallelSigma
        self.sharedWallSigma = sharedWallSigma
        self.constructionSigma = constructionSigma
        self.constructionModel = constructionModel
        self.squarenessThreshold = squarenessThreshold
        self.parallelThreshold = parallelThreshold
    }

    public static let `default` = SolverWeights()
}

/// What the correction changed, for the report shown after a solve.
public struct WallDelta: Sendable, Identifiable {
    public var id: WallID { wallID }
    public var wallID: WallID
    public var roomID: RoomID
    public var wallLabel: String
    public var roomName: String
    public var rawLength: Double
    public var correctedLength: Double
    public var thicknessChanged: Bool
    public var heightChanged: Bool
    /// `true` when a laser reading constrained this wall directly.
    public var wasMeasured: Bool

    public var lengthDelta: Double { correctedLength - rawLength }
}

/// A reading the solve could not reconcile with the others.
public struct MeasurementConflict: Sendable, Identifiable {
    public var id: MeasurementID { measurementID }
    public var measurementID: MeasurementID
    public var roomID: RoomID
    /// Measured minus modelled, metres.
    public var residual: Double
    public var explanation: String
}

public struct CorrectionReport: Sendable {
    public var levelID: LevelID
    public var iterations: Int
    public var converged: Bool
    /// Root-mean-square residual over the laser readings, metres.
    public var measurementRMS: Double
    /// Largest absolute laser residual, metres.
    public var worstResidual: Double
    public var wallDeltas: [WallDelta]
    public var conflicts: [MeasurementConflict]
    public var appliedMeasurementIDs: [MeasurementID]
    public var notes: [String]

    /// How well each wall's inside length is actually known.
    public var accuracy: [WallAccuracy] = []

    /// Whether every wall is known to within an inch, at 95% confidence.
    ///
    /// This is an accuracy claim, not a goodness-of-fit one. `worstResidual` only says the
    /// readings agree with each other; a room measured once agrees with itself perfectly and
    /// is still only as good as that single reading. This asks the different question of how
    /// far each dimension could be out.
    public var meetsAccuracyTarget: Bool {
        guard !accuracy.isEmpty else { return false }
        return accuracy.allSatisfy { $0.confidenceInterval95 <= Length.fromInches(1) + 1e-9 }
    }

    /// The worst 95% interval over every wall. Nil when nothing could be assessed.
    public var worstConfidenceInterval95: Double? {
        accuracy.map(\.confidenceInterval95).max()
    }

    /// Walls that are not known to within an inch, worst first.
    public var wallsOutsideTarget: [WallAccuracy] {
        accuracy.filter { $0.confidenceInterval95 > Length.fromInches(1) }
            .sorted { $0.confidenceInterval95 > $1.confidenceInterval95 }
    }

    /// The readings agree with each other to within an eighth of an inch.
    ///
    /// Kept separate from `meetsAccuracyTarget` on purpose: a tight fit to few readings is
    /// not the same thing as a well-known house.
    public var readingsAreConsistent: Bool {
        worstResidual <= Length.fromInches(1.0 / 8.0) + 1e-9
    }
}

/// How well one wall's inside length is known, and why.
///
/// The two sources of doubt are kept apart because they behave differently and because only
/// one of them is the user's to do anything about. Taking another reading shrinks
/// `fitSigma`; nothing you do with a laser shrinks `constructionSigma`, because it is the
/// house departing from the straight line the model draws, not the measurement being wrong.
public struct WallAccuracy: Sendable, Identifiable {
    public var id: WallID { wallID }
    public var wallID: WallID
    public var roomID: RoomID
    public var wallLabel: String
    public var roomName: String
    /// Inside length as the corrected model has it, in metres.
    public var length: Double
    /// Standard deviation from the fit: how much the readings and the scan actually pin this
    /// wall down. Propagated from the solve's own covariance, so a wall with a laser reading
    /// at each end comes out far tighter than one carried along by the scan.
    public var fitSigma: Double
    /// Standard deviation from the house itself: bow, lean, uneven thickness.
    public var constructionSigma: Double
    /// Whether any laser reading bears on this wall.
    public var hasLaserReading: Bool
    /// The four sources broken out: phone scan, laser, building, and what the fit leaves.
    public var budget: ErrorBudget

    public init(
        wallID: WallID, roomID: RoomID, wallLabel: String, roomName: String,
        length: Double, fitSigma: Double, constructionSigma: Double, hasLaserReading: Bool,
        budget: ErrorBudget = ErrorBudget()
    ) {
        self.wallID = wallID
        self.roomID = roomID
        self.wallLabel = wallLabel
        self.roomName = roomName
        self.length = length
        self.fitSigma = fitSigma
        self.constructionSigma = constructionSigma
        self.hasLaserReading = hasLaserReading
        self.budget = budget.total > 0
            ? budget
            : ErrorBudget(construction: constructionSigma, fit: fitSigma)
    }

    /// Every source added in quadrature: they are independent.
    public var totalSigma: Double { budget.total }

    /// Half-width of the 95% interval, which is what "plus or minus" should mean.
    public var confidenceInterval95: Double { 1.96 * totalSigma }

    /// Which source of doubt dominates — and so what, if anything, would help.
    public var limitedBy: AccuracyLimit {
        switch budget.dominant {
        case .construction:
            // Only call it construction-limited if it clearly is; a near-tie helps nobody.
            let measurement = (budget.lidar * budget.lidar + budget.laser * budget.laser
                               + budget.fit * budget.fit).squareRoot()
            return budget.construction > measurement * 1.5 ? .construction : .both
        case .lidar, .laser, .fit:
            return budget.construction > 0
                && budget.construction * 1.5 > (budget.total * budget.total
                    - budget.construction * budget.construction).squareRoot()
                ? .both : .measurement
        }
    }

    /// What, if anything, would improve this wall.
    public var advice: String { budget.dominant.advice }

    public enum AccuracyLimit: String, Sendable {
        /// More or better readings would tighten this.
        case measurement
        /// The house itself is the limit; more readings will not help.
        case construction
        case both

        public var advice: String {
            switch self {
            case .measurement: "Another reading on this wall would tighten it."
            case .construction: "Already at the limit of how straight the wall is; more readings will not help."
            case .both: "Both the readings and the wall itself are limiting this."
            }
        }
    }

    public func describe(_ formatter: DimensionFormatter = .standard) -> String {
        "\(roomName) \(wallLabel): \(formatter.both(length)) ± \(formatter.tolerance(confidenceInterval95))"
    }
}

/// Weighted least-squares adjustment of a level's wall endpoints.
///
/// Corrections are non-destructive: the solver only ever writes `Wall.corrected`, leaving
/// `Wall.raw` untouched, so a solve can be re-run after excluding a reading.
public struct CorrectionSolver: Sendable {
    public var weights: SolverWeights
    public var maxIterations: Int
    /// Convergence threshold on the largest node movement in an iteration, metres.
    public var stepTolerance: Double

    public init(
        weights: SolverWeights = .default,
        maxIterations: Int = 60,
        stepTolerance: Double = 1e-7
    ) {
        self.weights = weights
        self.maxIterations = maxIterations
        self.stepTolerance = stepTolerance
    }

    /// How many times the inside-corner offsets are recomputed and the solve repeated.
    static let maximumOffsetPasses = 5
    /// When the offsets move less than this between passes, they have settled. A tenth of a
    /// millimetre is far below what the measurements can resolve.
    static let offsetTolerance = 1e-4

    /// Current geometry of every wall, keyed by id.
    static func geometryMap(_ rooms: [Room]) -> [WallID: WallGeometry] {
        var map: [WallID: WallGeometry] = [:]
        for room in rooms {
            for wall in room.walls { map[wall.id] = wall.current }
        }
        return map
    }

    // MARK: - Entry point

    /// Corrects every room on `level`, using the level's measurements and the project's links.
    /// Returns the corrected level and a report. The input is never mutated.
    public func correct(
        level: Level,
        links: [InterRoomLink] = []
    ) -> (level: Level, report: CorrectionReport) {
        var level = level
        var notes: [String] = []

        // 1. Scalars first. Thickness feeds the inside-corner offsets the position solve
        //    depends on, so it has to be settled before the graph is built.
        let thicknessResult = applyThicknessMeasurements(to: &level, links: links)
        notes.append(contentsOf: thicknessResult)
        notes.append(contentsOf: applyCeilingHeights(to: &level))
        notes.append(contentsOf: applyOpeningDimensions(to: &level))

        // 2. Positions.
        let graph = CornerGraph(rooms: level.rooms.map { Self.roomUsingRawForPositions($0) })
        let insideOffsets = InsideCornerOffsets(graph: graph, rooms: level.rooms)
        var constraints = buildConstraints(level: level, graph: graph, insideOffsets: insideOffsets, links: links)

        guard !graph.nodes.isEmpty else {
            return (level, CorrectionReport(
                levelID: level.id, iterations: 0, converged: true,
                measurementRMS: 0, worstResidual: 0, wallDeltas: [], conflicts: [],
                appliedMeasurementIDs: [], notes: notes + ["No walls to correct."]
            ))
        }

        // The inside-corner offsets depend on the angle between the walls at each corner,
        // and the solve changes those angles. Solving once with the offsets frozen at the
        // scanned geometry leaves a bias of up to an inch in rooms that are not
        // rectangular. So the two are brought to a fixed point together: solve, recompute
        // the offsets from the result, solve again. Two or three passes is normally enough,
        // because the offsets move by far less than the geometry does.
        var offsets = insideOffsets
        var solve = runGaussNewton(graph: graph, constraints: constraints)
        var offsetPasses = 1

        if !graph.nodes.isEmpty {
            for _ in 1..<Self.maximumOffsetPasses {
                var trial = level
                writeBack(state: solve.state, graph: graph, level: &trial)
                let refreshed = InsideCornerOffsets(
                    graph: graph, rooms: trial.rooms,
                    geometry: Self.geometryMap(trial.rooms),
                    nodePositions: Self.nodePositions(state: solve.state, graph: graph)
                )
                let change = refreshed.maximumChange(from: offsets)
                offsets = refreshed
                constraints = buildConstraints(
                    level: level, graph: graph, insideOffsets: offsets, links: links
                )
                solve = runGaussNewton(graph: graph, constraints: constraints)
                offsetPasses += 1
                if change < Self.offsetTolerance { break }
            }
        }

        notes.append("""
        Solved \(graph.unknownCount) unknowns against \(constraints.count) constraints \
        over \(offsetPasses) offset pass\(offsetPasses == 1 ? "" : "es").
        """)

        // 3. Write corrected geometry back, keeping raw intact.
        let before = level.rooms
        writeBack(state: solve.state, graph: graph, level: &level)

        // 4. Openings keep their relative position along each wall.
        rescaleOpenings(in: &level, before: before)

        // 5. Report.
        let (rms, worst, residualsByID) = measurementResiduals(
            constraints: constraints, state: solve.state
        )
        let conflicts = detectConflicts(
            residualsByID: residualsByID,
            level: level,
            captureInsideValues: captureInsideValues(constraints: constraints, graph: graph)
        )
        var report = CorrectionReport(
            levelID: level.id,
            iterations: solve.iterations,
            converged: solve.converged,
            measurementRMS: rms,
            worstResidual: worst,
            wallDeltas: wallDeltas(before: before, after: level.rooms, constraints: constraints),
            conflicts: conflicts,
            appliedMeasurementIDs: Array(residualsByID.keys),
            notes: notes,
            accuracy: wallAccuracies(
                level: level, graph: graph, constraints: constraints, state: solve.state
            )
        )

        // 6. Stamp residuals onto the measurements and mark them applied.
        markMeasurements(in: &level, residualsByID: residualsByID, conflicts: conflicts)
        report.wallDeltas = wallDeltas(before: before, after: level.rooms, constraints: constraints)
        return (level, report)
    }

    /// Positions are always solved from the raw capture, so re-running after excluding a
    /// reading gives the same answer as solving it that way the first time.
    static func roomUsingRawForPositions(_ room: Room) -> Room {
        var r = room
        r.walls = room.walls.map { wall in
            var w = wall
            w.corrected = nil
            return w
        }
        return r
    }

    // MARK: - Scalar measurements

    func applyThicknessMeasurements(to level: inout Level, links: [InterRoomLink]) -> [String] {
        var notes: [String] = []
        var byWall: [WallID: [Double]] = [:]

        for room in level.rooms {
            for m in room.measurements where m.isUsable {
                if case .wallThickness(let wallID, _) = m.target, let v = m.confirmedValue {
                    byWall[wallID, default: []].append(v)
                }
            }
        }
        // A measured shared-wall thickness applies to the wall on each side.
        for link in links {
            guard let t = link.measuredThickness else { continue }
            byWall[link.wallA, default: []].append(t)
            byWall[link.wallB, default: []].append(t)
        }

        for ri in level.rooms.indices {
            for wi in level.rooms[ri].walls.indices {
                let wall = level.rooms[ri].walls[wi]
                guard let values = byWall[wall.id], !values.isEmpty else { continue }
                let mean = values.reduce(0, +) / Double(values.count)
                var g = wall.corrected ?? wall.raw
                g.thickness = mean
                level.rooms[ri].walls[wi].corrected = g
                notes.append("\(level.rooms[ri].name): \(wall.label) thickness set to \(DimensionFormatter.standard.bothCompact(mean)) from measurement.")
            }
        }
        return notes
    }

    /// Applies ceiling readings, building a sloped ceiling when the readings describe one.
    ///
    /// A single reading sets a flat ceiling. A ridge reading alongside it means the ceiling
    /// is not flat, and the room's existing shape decides which kind: a room with a clear
    /// long axis gets a gable along that axis, which is what a cathedral ceiling almost
    /// always is, and anything else gets a hip falling away from the centre.
    func applyCeilingHeights(to level: inout Level) -> [String] {
        var notes: [String] = []
        let fmt = DimensionFormatter.standard

        for ri in level.rooms.indices {
            let usable = level.rooms[ri].measurements.filter(\.isUsable)

            let eaveReadings = usable.compactMap { m -> Double? in
                if case .ceilingHeight = m.target { return m.confirmedValue }
                return nil
            }
            let ridgeReadings = usable.compactMap { m -> Double? in
                if case .ridgeHeight = m.target { return m.confirmedValue }
                return nil
            }
            guard !eaveReadings.isEmpty || !ridgeReadings.isEmpty else { continue }

            let room = level.rooms[ri]
            let existing = room.ceilingSurface
            var eave = eaveReadings.isEmpty
                ? existing.eaveHeight
                : eaveReadings.reduce(0, +) / Double(eaveReadings.count)
            // Under a mostly flat ceiling "the ceiling height" is as likely to be the flat
            // part as the low walls. Whichever it is closer to is the one that was measured.
            if case .sloped(let top, _) = existing, !eaveReadings.isEmpty, ridgeReadings.isEmpty,
               abs(eave - top) < abs(eave - existing.eaveHeight) {
                eave = existing.eaveHeight + (eave - top)
            }

            // With no ridge reading, a ceiling already known to slope keeps its slope: the
            // whole surface shifts so the eaves match what was measured. Reading one height
            // in a cathedral room must not flatten its ceiling — that would throw away the
            // most distinctive thing about the room on the strength of a measurement that
            // says nothing about the ridge.
            let ridge: Double
            if !ridgeReadings.isEmpty {
                ridge = ridgeReadings.reduce(0, +) / Double(ridgeReadings.count)
            } else if !existing.isFlat {
                ridge = existing.peakHeight + (eave - existing.eaveHeight)
            } else {
                ridge = eave
            }

            if ridge - eave > 0.02 {
                // An existing shape is kept and re-levelled; only an unknown one is guessed.
                let surface = Self.reshape(existing, for: room, eave: eave, ridge: ridge)
                level.rooms[ri].ceiling = surface
                notes.append("""
                \(room.name): \(surface.describe(fmt)). \
                The walls under it follow the slope.
                """)
            } else {
                level.rooms[ri].ceiling = .flat(height: eave)
                notes.append("\(room.name): ceiling height set to \(fmt.bothCompact(eave)).")
            }

            // Wall heights are set to the tallest point each wall reaches, so a gable wall
            // is as tall as the ridge where it meets it.
            let ceiling = level.rooms[ri].ceilingSurface
            for wi in level.rooms[ri].walls.indices {
                var g = level.rooms[ri].walls[wi].corrected ?? level.rooms[ri].walls[wi].raw
                g.height = ceiling.profile(along: g.segment).map(\.height).max() ?? eave
                level.rooms[ri].walls[wi].corrected = g
            }
        }
        return notes
    }

    /// Keeps a ceiling's known shape and moves it to new eave and ridge heights, or picks a
    /// shape when none is known.
    static func reshape(
        _ existing: CeilingSurface, for room: Room, eave: Double, ridge: Double
    ) -> CeilingSurface {
        switch existing {
        case .shed(let low, let high, let edge):
            // Keep which way it falls.
            return low <= high
                ? .shed(lowHeight: eave, highHeight: ridge, lowEdge: edge)
                : .shed(lowHeight: ridge, highHeight: eave, lowEdge: edge)
        case .gabled(_, _, let line, let halfSpan):
            return .gabled(ridgeHeight: ridge, eaveHeight: eave, ridge: line, halfSpan: halfSpan)
        case .hipped(_, _, let inset, let centre):
            return .hipped(ridgeHeight: ridge, eaveHeight: eave, flatInset: inset, centre: centre)
        case .sloped(_, let slopes):
            let lift = eave - existing.eaveHeight
            return .sloped(height: ridge, slopes: slopes.map { slope in
                var slope = slope
                slope.lowHeight += lift
                return slope
            })
        case .flat:
            return slopedCeiling(for: room, eave: eave, ridge: ridge)
        }
    }

    /// Chooses the ceiling shape that fits the room, given an eave and a ridge height.
    static func slopedCeiling(for room: Room, eave: Double, ridge: Double) -> CeilingSurface {
        let outline = room.floorOutline
        guard outline.count >= 3 else {
            return .gabled(
                ridgeHeight: ridge, eaveHeight: eave,
                ridge: Segment2(a: .zero, b: Point2(1, 0)), halfSpan: 1
            )
        }
        let centroid = Polygon2.centroid(outline)
        let box = Polygon2.boundingBox(outline)
        let width = box.max.x - box.min.x
        let depth = box.max.y - box.min.y

        // A room clearly longer one way carries its ridge along that axis, which is how a
        // cathedral ceiling is framed.
        let elongation = max(width, depth) / max(min(width, depth), 1e-6)
        if elongation > 1.15 {
            let alongX = width >= depth
            let halfLength = (alongX ? width : depth) / 2
            let ridgeLine = alongX
                ? Segment2(a: Point2(centroid.x - halfLength, centroid.y),
                           b: Point2(centroid.x + halfLength, centroid.y))
                : Segment2(a: Point2(centroid.x, centroid.y - halfLength),
                           b: Point2(centroid.x, centroid.y + halfLength))
            let halfSpan = (alongX ? depth : width) / 2
            return .gabled(
                ridgeHeight: ridge, eaveHeight: eave,
                ridge: ridgeLine, halfSpan: max(halfSpan, 1e-3)
            )
        }

        // A roughly square room gets a hip falling away from the middle on every side.
        return .hipped(
            ridgeHeight: ridge, eaveHeight: eave,
            flatInset: max(min(width, depth) / 6, 1e-3), centre: centroid
        )
    }

    func applyOpeningDimensions(to level: inout Level) -> [String] {
        var notes: [String] = []
        for ri in level.rooms.indices {
            let usable = level.rooms[ri].measurements.filter(\.isUsable)
            for m in usable {
                guard case .openingDimension(let openingID, let dim) = m.target,
                      let v = m.confirmedValue,
                      let oi = level.rooms[ri].openings.firstIndex(where: { $0.id == openingID })
                else { continue }
                switch dim {
                case .width: level.rooms[ri].openings[oi].width = v
                case .height: level.rooms[ri].openings[oi].height = v
                case .sill: level.rooms[ri].openings[oi].sill = v
                }
                level.rooms[ri].openings[oi].userConfirmed = true
                notes.append("\(level.rooms[ri].name): \(level.rooms[ri].openings[oi].kind.displayName) \(dim.rawValue) set to \(DimensionFormatter.standard.bothCompact(v)).")
            }
        }
        return notes
    }

    // MARK: - Constraints

    /// One scalar residual in the least-squares problem.
    struct Constraint: Sendable {
        enum Kind: Sendable {
            /// Distance between two inside-corner points must equal `target`.
            case distance(a: Int, offsetA: Point2, b: Int, offsetB: Point2, target: Double)
            /// Node must stay near `target`, one residual per axis.
            case anchor(node: Int, target: Point2, axis: Int)
            /// Unit directions of two walls must be perpendicular. `scale` turns the
            /// dimensionless product into metres so the sigma is comparable with the others.
            case perpendicular(a1: Int, a2: Int, b1: Int, b2: Int, scale: Double)
            /// Unit directions of two walls must be parallel.
            case parallel(a1: Int, a2: Int, b1: Int, b2: Int, scale: Double)
            /// Signed perpendicular distance from `node` to the line through `l1,l2`
            /// equals `target`. Used to bring the two sides of a shared wall onto one
            /// centreline, where the target is zero.
            case offsetFromLine(node: Int, l1: Int, l2: Int, target: Double)
        }
        var kind: Kind
        var sigma: Double
        /// Set when this constraint came from a laser reading.
        var measurementID: MeasurementID?
        var roomID: RoomID?
        var wallID: WallID?

        var weight: Double { 1.0 / sigma }
    }

    func buildConstraints(
        level: Level,
        graph: CornerGraph,
        insideOffsets: InsideCornerOffsets,
        links: [InterRoomLink]
    ) -> [Constraint] {
        var constraints: [Constraint] = []

        // --- Laser readings: heavily weighted ---
        for room in level.rooms {
            for m in room.measurements where m.isUsable {
                guard let value = m.confirmedValue else { continue }
                switch m.target {
                case .wallLength(let wallID):
                    guard let n = graph.nodes(of: wallID) else { continue }
                    constraints.append(Constraint(
                        kind: .distance(
                            a: n.start, offsetA: insideOffsets.offset(room: room.id, node: n.start),
                            b: n.end, offsetB: insideOffsets.offset(room: room.id, node: n.end),
                            target: value
                        ),
                        sigma: weights.laserSigma,
                        measurementID: m.id, roomID: room.id, wallID: wallID
                    ))
                case .diagonal(let from, let to), .pointToPoint(let from, let to):
                    guard let a = resolveNode(from, graph: graph, room: room),
                          let b = resolveNode(to, graph: graph, room: room), a != b else { continue }
                    constraints.append(Constraint(
                        kind: .distance(
                            a: a, offsetA: insideOffsets.offset(room: room.id, node: a),
                            b: b, offsetB: insideOffsets.offset(room: room.id, node: b),
                            target: value
                        ),
                        sigma: weights.laserSigma,
                        measurementID: m.id, roomID: room.id, wallID: nil
                    ))
                case .ceilingHeight, .ridgeHeight, .ceilingHeightAt,
                     .wallThickness, .openingDimension:
                    continue // handled as scalars before the position solve
                }
            }
        }

        // --- Capture geometry: light anchors that keep unmeasured walls where they were ---
        for node in graph.nodes {
            let sigma: Double = {
                let anyIncomplete = node.incident.contains { inc in
                    guard let room = graph.wallRoom[inc.wall],
                          let r = level.rooms.first(where: { $0.id == room }),
                          let w = r.wall(id: inc.wall) else { return false }
                    return !w.incompleteEdges.isEmpty || w.captureConfidence == .low
                }
                let base = anyIncomplete ? weights.incompleteCaptureSigma : weights.captureSigma
                // A confident wall holds its position a little more firmly.
                let scale = node.incident.compactMap { inc -> Double? in
                    guard let room = graph.wallRoom[inc.wall],
                          let r = level.rooms.first(where: { $0.id == room }),
                          let w = r.wall(id: inc.wall) else { return nil }
                    return w.captureConfidence.weightScale
                }.max() ?? 0.5
                return base / max(scale, 0.1)
            }()
            for axis in 0..<2 {
                constraints.append(Constraint(
                    kind: .anchor(node: node.index, target: node.position, axis: axis),
                    sigma: sigma, measurementID: nil, roomID: nil, wallID: nil
                ))
            }
        }

        // --- Soft shape constraints: squareness and parallelism ---
        for room in level.rooms {
            let walls = room.walls
            for i in walls.indices {
                for j in walls.indices where j > i {
                    guard let ni = graph.nodes(of: walls[i].id),
                          let nj = graph.nodes(of: walls[j].id) else { continue }
                    let si = walls[i].raw.segment, sj = walls[j].raw.segment
                    let angle = si.lineAngle(to: sj)
                    let sharesNode = Set([ni.start, ni.end]).intersection([nj.start, nj.end]).isEmpty == false

                    // Scale by the shorter wall, so the nudge is a displacement in metres
                    // at the far end rather than a dimensionless angle.
                    let scale = min(si.length, sj.length)
                    if sharesNode, abs(angle - .pi / 2) < weights.squarenessThreshold {
                        constraints.append(Constraint(
                            kind: .perpendicular(a1: ni.start, a2: ni.end, b1: nj.start, b2: nj.end, scale: scale),
                            sigma: weights.squarenessSigma, measurementID: nil, roomID: room.id, wallID: nil
                        ))
                    } else if angle < weights.parallelThreshold {
                        constraints.append(Constraint(
                            kind: .parallel(a1: ni.start, a2: ni.end, b1: nj.start, b2: nj.end, scale: scale),
                            sigma: weights.parallelSigma, measurementID: nil, roomID: room.id, wallID: nil
                        ))
                    }
                }
            }
        }

        // --- Shared walls resolve to one centreline ---
        //
        // A wall between two rooms is one physical wall, so both rooms' wall records are
        // driven onto a single centreline; each room's interior face is then placed half a
        // thickness to its own side by the inside-corner offsets. The corner graph already
        // merges endpoints that are within its snap tolerance, which covers ordinary stud
        // walls; these constraints handle walls thicker than that tolerance.
        for link in links where link.kind == .sharedWall {
            guard let na = graph.nodes(of: link.wallA),
                  let nb = graph.nodes(of: link.wallB),
                  na.start != nb.start || na.end != nb.end else { continue }
            for node in [nb.start, nb.end] where node != na.start && node != na.end {
                constraints.append(Constraint(
                    kind: .offsetFromLine(node: node, l1: na.start, l2: na.end, target: 0),
                    sigma: weights.sharedWallSigma, measurementID: nil, roomID: nil, wallID: link.wallB
                ))
            }
        }

        return constraints
    }

    func resolveNode(_ ref: FeatureRef, graph: CornerGraph, room: Room) -> Int? {
        switch ref {
        case .wallStart(let w): graph.nodes(of: w)?.start
        case .wallEnd(let w): graph.nodes(of: w)?.end
        case .wallMidpoint(let w): graph.nodes(of: w)?.start
        case .roomCorner(_, let index):
            Self.nodeNearest(to: room.floorOutline, index: index, graph: graph)
        case .openingCentre(let o), .openingEdge(let o, _):
            room.opening(id: o).flatMap { graph.nodes(of: $0.hostWallID)?.start }
        }
    }

    static func nodeNearest(to outline: [Point2], index: Int, graph: CornerGraph) -> Int? {
        guard !outline.isEmpty, index >= 0, index < outline.count else { return nil }
        let p = outline[index]
        return graph.nodes.min { $0.position.distance(to: p) < $1.position.distance(to: p) }?.index
    }

    // MARK: - Gauss-Newton with Levenberg-Marquardt damping

    struct SolveResult: Sendable {
        var state: [Double]
        var iterations: Int
        var converged: Bool
    }

    /// The normal matrix JᵀWJ at a given state.
    ///
    /// With `weight = 1/sigma`, this is the Fisher information, so its inverse is the
    /// covariance of the fitted node positions. The solve already forms it every iteration
    /// and throws it away; this rebuilds it once at the answer so the uncertainty can be
    /// reported rather than merely implied.
    func normalMatrix(constraints: [Constraint], state: [Double]) -> [[Double]] {
        let n = state.count
        var jtj = [[Double]](repeating: [Double](repeating: 0, count: n), count: n)
        for c in constraints {
            let (_, grad) = evaluate(c, state: state)
            let w = c.weight
            for (i, gi) in grad where gi != 0 {
                for (j, gj) in grad where gj != 0 {
                    jtj[i][j] += w * gi * w * gj
                }
            }
        }
        return jtj
    }

    /// How well each wall's inside length is known, after the fit.
    ///
    /// The length is a function of two node positions, so its variance is `gᵀ Σ g` with `g`
    /// its gradient and `Σ` the parameter covariance — the standard propagation. The
    /// construction term is then added in quadrature, because the covariance only describes
    /// how well the *model* is pinned down, and the model is straight walls: it knows
    /// nothing about a wall that bows.
    func wallAccuracies(
        level: Level, graph: CornerGraph, constraints: [Constraint], state: [Double]
    ) -> [WallAccuracy] {
        let analysis = MeasurementErrorAnalysis(construction: weights.constructionModel)
        let covariance = LinearAlgebra.invertSPD(normalMatrix(constraints: constraints, state: state))
        let inside = InsideDimensions(level: level)
        var out: [WallAccuracy] = []

        for room in level.rooms {
            let measuredWalls = Set(
                room.measurements.filter(\.isUsable).compactMap(\.target.primaryWallID)
            )
            for wall in room.walls {
                guard let nodes = graph.nodes(of: wall.id),
                      let length = inside.insideLength(wall: wall.id, room: room.id)
                else { continue }

                var fitSigma = weights.captureSigma
                if let covariance {
                    let ax = nodes.start * 2, ay = ax + 1
                    let bx = nodes.end * 2, by = bx + 1
                    guard by < state.count else { continue }
                    let dx = state[bx] - state[ax]
                    let dy = state[by] - state[ay]
                    let d = (dx * dx + dy * dy).squareRoot()
                    if d > 1e-9 {
                        // d|b-a| / d(state), four non-zero entries.
                        let g: [(Int, Double)] = [
                            (ax, -dx / d), (ay, -dy / d), (bx, dx / d), (by, dy / d),
                        ]
                        var variance = 0.0
                        for (i, gi) in g {
                            for (j, gj) in g {
                                variance += gi * covariance[i][j] * gj
                            }
                        }
                        // Numerical noise can make this very slightly negative.
                        fitSigma = max(variance, 0).squareRoot()
                    }
                }

                let measured = measuredWalls.contains(wall.id)
                let budget = analysis.budget(
                    wallLength: length,
                    wallHeight: wall.current.height,
                    hasLaserReading: measured,
                    captureConfidence: wall.captureConfidence,
                    fitSigma: fitSigma
                )
                out.append(WallAccuracy(
                    wallID: wall.id, roomID: room.id,
                    wallLabel: wall.label, roomName: room.name,
                    length: length,
                    fitSigma: fitSigma,
                    constructionSigma: budget.construction,
                    hasLaserReading: measured,
                    budget: budget
                ))
            }
        }
        return out
    }

    func runGaussNewton(graph: CornerGraph, constraints: [Constraint]) -> SolveResult {
        var state = graph.stateVector
        let n = state.count
        var lambda = 1e-6
        var converged = false
        var iterations = 0

        var currentCost = cost(constraints: constraints, state: state)

        for iter in 1...max(maxIterations, 1) {
            iterations = iter
            // Normal equations: (JᵀWJ + λI) δ = -JᵀWr
            var jtj = [[Double]](repeating: [Double](repeating: 0, count: n), count: n)
            var jtr = [Double](repeating: 0, count: n)

            for c in constraints {
                let (residual, grad) = evaluate(c, state: state)
                let w = c.weight
                let wr = w * residual
                for (i, gi) in grad where gi != 0 {
                    jtr[i] += w * gi * wr
                    for (j, gj) in grad where gj != 0 {
                        jtj[i][j] += w * gi * w * gj
                    }
                }
            }

            var step: [Double]?
            var attempts = 0
            var smallest = Double.infinity
            while attempts < 12 {
                var damped = jtj
                for i in 0..<n { damped[i][i] += lambda * max(jtj[i][i], 1e-9) + 1e-12 }
                let rhs = jtr.map { -$0 }
                if let s = LinearAlgebra.solveSPD(damped, rhs) ?? LinearAlgebra.solveLU(damped, rhs) {
                    // The first try is the least damped: how far there was left to go.
                    if attempts == 0 { smallest = s.map(abs).max() ?? 0 }
                    var candidate = state
                    for i in 0..<n { candidate[i] += s[i] }
                    let candidateCost = cost(constraints: constraints, state: candidate)
                    if candidateCost <= currentCost {
                        step = s
                        state = candidate
                        currentCost = candidateCost
                        lambda = max(lambda * 0.3, 1e-12)
                        break
                    }
                }
                lambda *= 10
                attempts += 1
            }

            guard let step else {
                // No downhill step. Within a hundredth of a millimetre of the bottom that is
                // rounding in the sums, and the answer has been reached.
                converged = smallest < 1e-5
                break
            }
            let maxMove = step.map(abs).max() ?? 0
            if maxMove < stepTolerance {
                converged = true
                break
            }
        }

        return SolveResult(state: state, iterations: iterations, converged: converged)
    }

    func cost(constraints: [Constraint], state: [Double]) -> Double {
        var total = 0.0
        for c in constraints {
            let (r, _) = evaluate(c, state: state)
            let wr = c.weight * r
            total += wr * wr
        }
        return total
    }

    /// Residual and its gradient with respect to the state, as sparse `(index, d/dx)` pairs.
    func evaluate(_ c: Constraint, state: [Double]) -> (residual: Double, gradient: [(Int, Double)]) {
        func pos(_ node: Int) -> Point2 { Point2(state[node * 2], state[node * 2 + 1]) }

        switch c.kind {
        case .distance(let a, let offA, let b, let offB, let target):
            let pa = pos(a) + offA
            let pb = pos(b) + offB
            let d = pb - pa
            let len = d.length
            guard len > 1e-9 else { return (-target, []) }
            let u = d / len
            // ∂len/∂pb = u, ∂len/∂pa = -u
            return (len - target, [
                (a * 2, -u.x), (a * 2 + 1, -u.y),
                (b * 2, u.x), (b * 2 + 1, u.y),
            ])

        case .anchor(let node, let target, let axis):
            let p = pos(node)
            let value = axis == 0 ? p.x : p.y
            let want = axis == 0 ? target.x : target.y
            return (value - want, [(node * 2 + axis, 1.0)])

        case .perpendicular(let a1, let a2, let b1, let b2, let scale):
            return directionProduct(a1, a2, b1, b2, scale: scale, state: state, useCross: false)

        case .parallel(let a1, let a2, let b1, let b2, let scale):
            return directionProduct(a1, a2, b1, b2, scale: scale, state: state, useCross: true)

        case .offsetFromLine(let node, let l1, let l2, let target):
            let p = pos(node), a = pos(l1), b = pos(l2)
            let ab = b - a
            let len = ab.length
            guard len > 1e-9 else { return (0, []) }
            let nrm = ab.perpendicular / len
            // Signed, so the residual stays smooth through zero.
            let signed = (p - a).dot(nrm)
            // Treat only the node as free; the reference line is held by its own constraints.
            return (signed - target, [
                (node * 2, nrm.x), (node * 2 + 1, nrm.y),
            ])
        }
    }

    /// Shared gradient for the perpendicular/parallel soft constraints.
    ///
    /// The residual is the dot (or cross) product of the two unit direction vectors,
    /// differentiated numerically: these constraints are few and only guide the shape, so
    /// the extra accuracy of an analytic derivative is not worth the complexity.
    func directionProduct(
        _ a1: Int, _ a2: Int, _ b1: Int, _ b2: Int,
        scale: Double, state: [Double], useCross: Bool
    ) -> (Double, [(Int, Double)]) {
        func value(_ s: [Double]) -> Double {
            let pa1 = Point2(s[a1 * 2], s[a1 * 2 + 1])
            let pa2 = Point2(s[a2 * 2], s[a2 * 2 + 1])
            let pb1 = Point2(s[b1 * 2], s[b1 * 2 + 1])
            let pb2 = Point2(s[b2 * 2], s[b2 * 2 + 1])
            let da = (pa2 - pa1).normalized
            let db = (pb2 - pb1).normalized
            return (useCross ? da.cross(db) : da.dot(db)) * scale
        }
        let base = value(state)
        let h = 1e-6
        var gradient: [(Int, Double)] = []
        for idx in Set([a1 * 2, a1 * 2 + 1, a2 * 2, a2 * 2 + 1, b1 * 2, b1 * 2 + 1, b2 * 2, b2 * 2 + 1]) {
            var bumped = state
            bumped[idx] += h
            gradient.append((idx, (value(bumped) - base) / h))
        }
        return (base, gradient)
    }

    // MARK: - Write back

    /// Node positions as the state vector now has them, keyed by node index.
    static func nodePositions(state: [Double], graph: CornerGraph) -> [Int: Point2] {
        var positions: [Int: Point2] = [:]
        for node in graph.nodes {
            let i = node.index * 2
            guard i + 1 < state.count else { continue }
            positions[node.index] = Point2(state[i], state[i + 1])
        }
        return positions
    }

    func writeBack(state: [Double], graph: CornerGraph, level: inout Level) {
        for ri in level.rooms.indices {
            for wi in level.rooms[ri].walls.indices {
                let wall = level.rooms[ri].walls[wi]
                guard let n = graph.nodes(of: wall.id) else { continue }
                // Thickness and height may already have been set by the scalar passes.
                var g = wall.corrected ?? wall.raw
                g.start = Point2(state[n.start * 2], state[n.start * 2 + 1])
                g.end = Point2(state[n.end * 2], state[n.end * 2 + 1])
                level.rooms[ri].walls[wi].corrected = g
            }
        }
    }

    /// Openings hold their position as a fraction of the wall, so a wall that grew by an
    /// inch moves its door by the same proportion rather than leaving it stranded.
    func rescaleOpenings(in level: inout Level, before: [Room]) {
        for ri in level.rooms.indices {
            let old = before.first { $0.id == level.rooms[ri].id }
            for oi in level.rooms[ri].openings.indices {
                let opening = level.rooms[ri].openings[oi]
                guard let oldWall = old?.wall(id: opening.hostWallID),
                      let newWall = level.rooms[ri].wall(id: opening.hostWallID) else { continue }
                let oldLength = oldWall.current.length
                let newLength = newWall.current.length
                guard oldLength > 1e-9 else { continue }
                let fraction = opening.offsetFromWallStart / oldLength
                level.rooms[ri].openings[oi].offsetFromWallStart = fraction * newLength
            }
        }
    }

    // MARK: - Residuals and conflicts

    func measurementResiduals(
        constraints: [Constraint], state: [Double]
    ) -> (rms: Double, worst: Double, byID: [MeasurementID: Double]) {
        var byID: [MeasurementID: Double] = [:]
        var squares: [Double] = []
        for c in constraints {
            guard let id = c.measurementID else { continue }
            let (r, _) = evaluate(c, state: state)
            // Residual reported as measured minus modelled, the direction a user expects.
            byID[id] = -r
            squares.append(r * r)
        }
        guard !squares.isEmpty else { return (0, 0, byID) }
        let rms = (squares.reduce(0, +) / Double(squares.count)).squareRoot()
        let worst = squares.map { $0.squareRoot() }.max() ?? 0
        return (rms, worst, byID)
    }

    /// Flags a reading that cannot be reconciled, so it is reported rather than quietly
    /// absorbed into the surrounding walls.
    ///
    /// Two independent checks run, because they catch different failures:
    ///
    /// 1. **Contradiction.** The adjustment could not satisfy the reading: its residual is
    ///    larger than the meter's precision. This is the classic least-squares outlier and
    ///    needs the readings to be over-determined — four walls and two diagonals, say.
    ///
    /// 2. **Implausible against the capture.** Four wall lengths and one diagonal exactly
    ///    determine a quadrilateral, so a single wrong reading there leaves no residual at
    ///    all: the room simply reshapes to fit. Redundancy alone cannot catch it. What can
    ///    is that RoomPlan is normally within a couple of inches, so a reading that demands
    ///    a much larger change than that is far more likely to be a mis-measurement — the
    ///    wrong target, feet read as metres, or the wrong reference edge — than a real
    ///    house being that far out.
    ///
    /// A reading in an exactly-determined room that is wrong by only an inch or two is not
    /// detectable by either check, and the app does not pretend otherwise: the review
    /// screen asks for a second diagonal when it wants certainty.
    /// Readings of the same target that disagree by more than the wall can plausibly be.
    ///
    /// The residual test cannot catch this. Two readings of one wall an inch apart are
    /// averaged by the adjustment, leaving each half an inch out — under the threshold,
    /// so neither is flagged, while the wall is now half an inch wrong and nobody is told.
    /// Comparing the readings against each other asks the right question directly.
    ///
    /// The yardstick is the spread expected of two honest readings of the same real wall:
    /// meter precision and the wall's own bow, combined, then doubled for the difference of
    /// two of them. Anything inside that is the house, not a mistake.
    func duplicateReadingConflicts(
        level: Level, seen: inout Set<MeasurementID>
    ) -> [MeasurementConflict] {
        let fmt = DimensionFormatter.standard
        let singleSigma = (
            weights.laserSigma * weights.laserSigma
            + weights.constructionSigma * weights.constructionSigma
        ).squareRoot()
        // The difference of two independent readings has sqrt(2) times the spread.
        let threshold = 2 * singleSigma * 2.0.squareRoot()

        var conflicts: [MeasurementConflict] = []
        for room in level.rooms {
            var byTarget: [String: [Measurement]] = [:]
            for m in room.measurements where m.isUsable && m.confirmedValue != nil {
                byTarget[m.target.identityKey, default: []].append(m)
            }
            for (_, group) in byTarget where group.count > 1 {
                let values = group.compactMap(\.confirmedValue)
                guard let low = values.min(), let high = values.max() else { continue }
                let spread = high - low
                guard spread > threshold else { continue }

                // Report the outlier: the one furthest from the middle of the group.
                let middle = values.reduce(0, +) / Double(values.count)
                guard let outlier = group.max(by: {
                    abs(($0.confirmedValue ?? 0) - middle) < abs(($1.confirmedValue ?? 0) - middle)
                }) else { continue }
                seen.insert(outlier.id)

                conflicts.append(MeasurementConflict(
                    measurementID: outlier.id,
                    roomID: room.id,
                    residual: (outlier.confirmedValue ?? 0) - middle,
                    explanation: """
                    \(group.count) readings of the same measurement in \(room.name) disagree \
                    by \(fmt.tolerance(spread)), which contradicts what a wall \
                    does on its own: bow and meter precision together account for about \
                    \(fmt.tolerance(threshold)). One of them was taken against \
                    a different target, or with a different reference edge. Check \
                    \(outlier.instruction.lowercased()) and retake the odd one out.
                    """
                ))
            }
        }
        return conflicts
    }

    func detectConflicts(
        residualsByID: [MeasurementID: Double],
        level: Level,
        captureInsideValues: [MeasurementID: Double]
    ) -> [MeasurementConflict] {
        var conflicts: [MeasurementConflict] = []
        var seen = Set<MeasurementID>()
        let fmt = DimensionFormatter.standard
        let eighth = Length.fromInches(1.0 / 8.0)

        func room(for id: MeasurementID) -> (Room, Measurement)? {
            for r in level.rooms {
                if let m = r.measurements.first(where: { $0.id == id }) { return (r, m) }
            }
            return nil
        }

        // A reading is only "contradictory" once it is further out than the house itself
        // plausibly is. A wall that bows a quarter of an inch makes two perfectly good
        // readings disagree by more than an eighth, and calling that a mis-measurement
        // sends the user back to re-measure something that was right the first time.
        let buildTolerance = 2 * (
            weights.laserSigma * weights.laserSigma
            + weights.constructionSigma * weights.constructionSigma
        ).squareRoot()
        let contradictionThreshold = max(eighth, buildTolerance)

        // --- 1. Readings the adjustment could not satisfy ---
        for (id, residual) in residualsByID where abs(residual) > contradictionThreshold {
            guard let (r, m) = room(for: id) else { continue }
            seen.insert(id)
            conflicts.append(MeasurementConflict(
                measurementID: id,
                roomID: r.id,
                residual: residual,
                explanation: """
                The adjustment could not satisfy this reading: it is still out by \
                \(fmt.signedInches(residual)), which is more than the meter's precision and \
                more than the wall is likely to bow. Two things do this. Either the reading \
                is wrong — check the target (\(m.instruction)), the reference-edge setting, \
                and whether the screen was in feet rather than metres. Or \(r.name) is not \
                the shape the model assumes: a bowed wall, a room out of square, or a \
                corner that is not where the scan put it. If the reading is right, accept \
                it and the adjustment will use it.
                """
            ))
        }

        // --- 2. Readings that demand an implausible change to the capture ---
        for (id, captureValue) in captureInsideValues {
            guard !seen.contains(id), let (r, m) = room(for: id),
                  let reading = m.confirmedValue else { continue }
            let deviation = reading - captureValue
            guard abs(deviation) > Self.plausibleCaptureError else { continue }
            seen.insert(id)
            conflicts.append(MeasurementConflict(
                measurementID: id,
                roomID: r.id,
                residual: deviation,
                explanation: """
                This reading is \(fmt.signedInches(deviation)) from what the scan of \
                \(r.name) shows, which is more than the scan is normally wrong by and far \
                more than the wall could bow. It is held back rather than applied, because \
                at this size it would drag the whole room with it. Either the reading is \
                wrong — check that the meter was aimed at \(m.instruction.lowercased()) \
                check whether the screen was in feet rather than metres, and check the \
                reference-edge setting — or the room is not the shape the scan made it, \
                which happens where a wall was missed or a cupboard was taken for one. If \
                the reading is right, accept it and the adjustment will use it.
                """
            ))
        }

        // --- Two readings of the same thing that disagree ---
        conflicts.append(contentsOf: duplicateReadingConflicts(level: level, seen: &seen))

        // --- Repeated readings of one scalar that disagree ---
        conflicts.append(contentsOf: scalarConflicts(level: level))

        return conflicts.sorted { abs($0.residual) > abs($1.residual) }
    }

    /// How far a RoomPlan capture may plausibly be out on a single distance before a
    /// disagreeing reading is more likely to be the mistake. RoomPlan is specified at a few
    /// per cent; four inches is generous for one span.
    static let plausibleCaptureError = Length.fromInches(4.0)

    /// Repeated readings of a ceiling height, thickness or opening size that do not agree.
    func scalarConflicts(level: Level) -> [MeasurementConflict] {
        var conflicts: [MeasurementConflict] = []
        let tolerance = Length.fromInches(0.25)
        let fmt = DimensionFormatter.standard

        for room in level.rooms {
            var groups: [String: [Measurement]] = [:]
            for m in room.measurements where m.isUsable {
                switch m.target {
                case .ceilingHeight, .ridgeHeight, .ceilingHeightAt,
                     .wallThickness, .openingDimension:
                    groups[Self.scalarKey(m.target), default: []].append(m)
                default: break
                }
            }
            for (_, group) in groups where group.count > 1 {
                let values = group.compactMap(\.confirmedValue)
                guard let lo = values.min(), let hi = values.max(), hi - lo > tolerance else { continue }
                let mean = values.reduce(0, +) / Double(values.count)
                for m in group {
                    guard let v = m.confirmedValue, abs(v - mean) > tolerance / 2 else { continue }
                    conflicts.append(MeasurementConflict(
                        measurementID: m.id,
                        roomID: room.id,
                        residual: v - mean,
                        explanation: """
                        Readings for this target in \(room.name) disagree by \
                        \(fmt.signedInches(hi - lo)). This one is \(fmt.signedInches(v - mean)) \
                        from their average, so it is flagged as a likely mis-measurement. \
                        Retake it or exclude it.
                        """
                    ))
                }
            }
        }
        return conflicts
    }

    static func scalarKey(_ target: MeasurementTarget) -> String {
        switch target {
        case .ceilingHeight(let r): "ceiling/\(r)"
        case .ridgeHeight(let r): "ridge/\(r)"
        case .ceilingHeightAt(let r, let f): "ceilingAt/\(r)/\(f)"
        case .wallThickness(let w, _): "thickness/\(w)"
        case .openingDimension(let o, let d): "opening/\(o)/\(d.rawValue)"
        default: "other"
        }
    }

    /// What each distance reading would be if the capture were taken at face value.
    /// Used by the plausibility check above.
    func captureInsideValues(constraints: [Constraint], graph: CornerGraph) -> [MeasurementID: Double] {
        let raw = graph.stateVector
        var out: [MeasurementID: Double] = [:]
        for c in constraints {
            guard let id = c.measurementID,
                  case .distance(let a, let oa, let b, let ob, _) = c.kind else { continue }
            var probe = c
            probe.kind = .distance(a: a, offsetA: oa, b: b, offsetB: ob, target: 0)
            let (value, _) = evaluate(probe, state: raw)
            out[id] = value
        }
        return out
    }

    func markMeasurements(
        in level: inout Level,
        residualsByID: [MeasurementID: Double],
        conflicts: [MeasurementConflict]
    ) {
        let conflicted = Set(conflicts.map(\.measurementID))
        for ri in level.rooms.indices {
            for mi in level.rooms[ri].measurements.indices {
                let m = level.rooms[ri].measurements[mi]
                if let residual = residualsByID[m.id] {
                    level.rooms[ri].measurements[mi].residual = residual
                    level.rooms[ri].measurements[mi].status = .applied
                    level.rooms[ri].measurements[mi].conflictNote = conflicted.contains(m.id)
                        ? conflicts.first { $0.measurementID == m.id }?.explanation
                        : nil
                } else if m.isUsable {
                    // Scalar measurements are applied directly rather than through the solve.
                    level.rooms[ri].measurements[mi].status = .applied
                    level.rooms[ri].measurements[mi].residual = 0
                }
            }
        }
    }

    func wallDeltas(before: [Room], after: [Room], constraints: [Constraint]) -> [WallDelta] {
        let measuredWalls = Set(constraints.compactMap { $0.measurementID != nil ? $0.wallID : nil })
        var deltas: [WallDelta] = []
        for room in after {
            guard let old = before.first(where: { $0.id == room.id }) else { continue }
            for wall in room.walls {
                guard let oldWall = old.wall(id: wall.id) else { continue }
                deltas.append(WallDelta(
                    wallID: wall.id,
                    roomID: room.id,
                    wallLabel: wall.label,
                    roomName: room.name,
                    rawLength: wall.raw.length,
                    correctedLength: wall.current.length,
                    thicknessChanged: abs(wall.current.thickness - oldWall.raw.thickness) > 1e-6,
                    heightChanged: abs(wall.current.height - oldWall.raw.height) > 1e-6,
                    wasMeasured: measuredWalls.contains(wall.id)
                ))
            }
        }
        return deltas.sorted { abs($0.lengthDelta) > abs($1.lengthDelta) }
    }
}
