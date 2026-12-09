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
        squarenessThreshold: Double = Angle.radians(12),
        parallelThreshold: Double = Angle.radians(8)
    ) {
        self.laserSigma = laserSigma
        self.captureSigma = captureSigma
        self.incompleteCaptureSigma = incompleteCaptureSigma
        self.squarenessSigma = squarenessSigma
        self.parallelSigma = parallelSigma
        self.sharedWallSigma = sharedWallSigma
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

    /// Every measured distance agrees to within an eighth of an inch.
    public var meetsAccuracyTarget: Bool {
        worstResidual <= Length.fromInches(1.0 / 8.0) + 1e-9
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
            notes: notes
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
                notes.append("\(level.rooms[ri].name): \(wall.label) thickness set to \(LengthFormatter.standard.bothCompact(mean)) from measurement.")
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
        let fmt = LengthFormatter.standard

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
            let eave = eaveReadings.isEmpty
                ? existing.eaveHeight
                : eaveReadings.reduce(0, +) / Double(eaveReadings.count)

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
                notes.append("\(level.rooms[ri].name): \(level.rooms[ri].openings[oi].kind.displayName) \(dim.rawValue) set to \(LengthFormatter.standard.bothCompact(v)).")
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
            while attempts < 12 {
                var damped = jtj
                for i in 0..<n { damped[i][i] += lambda * max(jtj[i][i], 1e-9) + 1e-12 }
                let rhs = jtr.map { -$0 }
                if let s = LinearAlgebra.solveSPD(damped, rhs) ?? LinearAlgebra.solveLU(damped, rhs) {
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

            guard let step else { break } // no downhill step available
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
    func detectConflicts(
        residualsByID: [MeasurementID: Double],
        level: Level,
        captureInsideValues: [MeasurementID: Double]
    ) -> [MeasurementConflict] {
        var conflicts: [MeasurementConflict] = []
        var seen = Set<MeasurementID>()
        let fmt = LengthFormatter.standard
        let eighth = Length.fromInches(1.0 / 8.0)

        func room(for id: MeasurementID) -> (Room, Measurement)? {
            for r in level.rooms {
                if let m = r.measurements.first(where: { $0.id == id }) { return (r, m) }
            }
            return nil
        }

        // --- 1. Readings the adjustment could not satisfy ---
        for (id, residual) in residualsByID where abs(residual) > eighth {
            guard let (r, m) = room(for: id) else { continue }
            seen.insert(id)
            conflicts.append(MeasurementConflict(
                measurementID: id,
                roomID: r.id,
                residual: residual,
                explanation: """
                The adjustment could not satisfy this reading: it is still out by \
                \(fmt.signedInches(residual)), which is past the meter's precision. It \
                contradicts the other readings in \(r.name), so it is flagged as a likely \
                mis-measurement rather than absorbed. Check the target \
                (\(m.instruction)) and the reference-edge setting, then retake or exclude it.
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
                \(r.name) shows, which is more than the scan is normally wrong by. It is \
                flagged as a likely mis-measurement rather than applied: check that the \
                meter was aimed at \(m.instruction.lowercased()) check whether the screen \
                was in feet rather than metres, and check the reference-edge setting. If the \
                reading is right, accept it and the adjustment will use it.
                """
            ))
        }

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
        let fmt = LengthFormatter.standard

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
