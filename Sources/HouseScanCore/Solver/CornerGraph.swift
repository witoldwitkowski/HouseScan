import Foundation

/// Walls that meet at a corner share one node, so a correction can never pull a corner apart.
///
/// Each node carries the plan position of a corner; the solver's unknowns are the node
/// positions, two per node.
public struct CornerGraph: Sendable {
    public struct Node: Sendable {
        public var index: Int
        public var position: Point2
        /// Walls that end at this node, and whether it is their start (`true`) or end.
        public var incident: [(wall: WallID, isStart: Bool)]
    }

    public private(set) var nodes: [Node]
    /// Node index for each wall's start and end.
    public private(set) var wallNodes: [WallID: (start: Int, end: Int)]
    /// The room each wall belongs to, for inside-corner offsets.
    public private(set) var wallRoom: [WallID: RoomID]
    public private(set) var wallGeometry: [WallID: WallGeometry]

    /// Builds the graph by clustering endpoints that lie within `snapTolerance` of each other.
    public init(rooms: [Room], snapTolerance: Double = 0.30) {
        var nodes: [Node] = []
        var wallNodes: [WallID: (start: Int, end: Int)] = [:]
        var wallRoom: [WallID: RoomID] = [:]
        var wallGeometry: [WallID: WallGeometry] = [:]

        func nodeIndex(for p: Point2) -> Int {
            for node in nodes where node.position.distance(to: p) <= snapTolerance {
                return node.index
            }
            let idx = nodes.count
            nodes.append(Node(index: idx, position: p, incident: []))
            return idx
        }

        for room in rooms {
            for wall in room.walls {
                let g = wall.current
                wallRoom[wall.id] = room.id
                wallGeometry[wall.id] = g
                let s = nodeIndex(for: g.start)
                let e = nodeIndex(for: g.end)
                wallNodes[wall.id] = (s, e)
                nodes[s].incident.append((wall.id, true))
                nodes[e].incident.append((wall.id, false))
            }
        }

        // Re-centre each node on the mean of the endpoints that snapped to it.
        for i in nodes.indices {
            var sum = Point2.zero
            var count = 0
            for inc in nodes[i].incident {
                guard let g = wallGeometry[inc.wall] else { continue }
                sum = sum + (inc.isStart ? g.start : g.end)
                count += 1
            }
            if count > 0 { nodes[i].position = sum / Double(count) }
        }

        self.nodes = nodes
        self.wallNodes = wallNodes
        self.wallRoom = wallRoom
        self.wallGeometry = wallGeometry
    }

    public var unknownCount: Int { nodes.count * 2 }

    /// Current node positions as a flat vector, the solver's state.
    public var stateVector: [Double] {
        nodes.flatMap { [$0.position.x, $0.position.y] }
    }

    public func position(_ index: Int, in state: [Double]) -> Point2 {
        Point2(state[index * 2], state[index * 2 + 1])
    }

    /// Nodes of a wall, or nil when the wall is not in the graph.
    public func nodes(of wall: WallID) -> (start: Int, end: Int)? { wallNodes[wall] }

    /// Walls of `room` that touch `node`.
    public func walls(ofRoom room: RoomID, at node: Int) -> [WallID] {
        nodes[node].incident.compactMap { inc in
            wallRoom[inc.wall] == room ? inc.wall : nil
        }
    }
}

/// Where the inside face corner of a room sits relative to its centreline node.
///
/// A laser reading runs between inside faces, while the model stores centrelines. On a
/// 4.5 inch wall that is 4.5 inches over the length of a wall, which matters a great deal
/// at the accuracy this app aims for, so the offset is modelled rather than ignored.
public struct InsideCornerOffsets: Sendable {
    /// Offset vector per (room, node) pair.
    public private(set) var offsets: [RoomID: [Int: Point2]] = [:]

    /// Inside-corner offsets for a level.
    ///
    /// `nodePositions` and `geometry` let the offsets be recomputed part-way through a
    /// solve, keeping the graph's topology but using the geometry as it now stands. The
    /// mitre at a corner depends on the angle between the walls, and the solve changes that
    /// angle, so freezing the offsets at the scanned geometry leaves a bias behind.
    public init(
        graph: CornerGraph,
        rooms: [Room],
        geometry: [WallID: WallGeometry]? = nil,
        nodePositions: [Int: Point2]? = nil
    ) {
        func geom(_ id: WallID) -> WallGeometry? {
            geometry?[id] ?? graph.wallGeometry[id]
        }
        func nodePosition(_ node: CornerGraph.Node) -> Point2 {
            nodePositions?[node.index] ?? node.position
        }
        for room in rooms {
            // Which way is "into the room" is decided by the room's outline, not by its
            // centroid. In an L-shaped room the centroid can sit in the notch — outside the
            // room altogether — and every normal on the far side of the L then points the
            // wrong way, which silently inverts the wall thickness on those walls.
            let outline: [Point2] = {
                if geometry != nil {
                    let points = room.walls.compactMap { geom($0.id) }.flatMap { [$0.start, $0.end] }
                    if points.count >= 6 {
                        let ordered = WallLoop.outline(of: room.walls.compactMap { geom($0.id)?.segment })
                        if ordered.count >= 3 { return ordered }
                    }
                }
                return room.floorOutline
            }()
            let centroid = outline.count >= 3 ? Polygon2.centroid(outline) : Self.centroid(of: room)

            /// Points `n` into the room. Tested against the outline where there is one, so
            /// that re-entrant corners and chamfers come out right; the centroid is only a
            /// fallback for a room whose outline could not be closed.
            func inward(_ n: Point2, at midpoint: Point2) -> Point2 {
                guard outline.count >= 3 else {
                    return n.dot(centroid - midpoint) < 0 ? -n : n
                }
                let probe = 1e-3
                let forward = Polygon2.contains(outline, midpoint + n * probe)
                let backward = Polygon2.contains(outline, midpoint - n * probe)
                if forward != backward { return forward ? n : -n }
                // Both or neither: the midpoint is on a corner or the outline is degenerate.
                return n.dot(centroid - midpoint) < 0 ? -n : n
            }

            var perNode: [Int: Point2] = [:]
            for node in graph.nodes {
                let roomWalls = graph.walls(ofRoom: room.id, at: node.index)
                guard !roomWalls.isEmpty else { continue }

                // Each wall's inside face: the centreline pushed half a thickness towards
                // the room's interior.
                let faces: [(normal: Point2, offset: Double, point: Point2)] = roomWalls.compactMap { wallID in
                    guard let g = geom(wallID) else { return nil }
                    return (inward(g.normal, at: g.midpoint), g.thickness / 2, g.midpoint)
                }
                guard !faces.isEmpty else { continue }

                perNode[node.index] = Self.mitre(faces: faces, at: nodePosition(node))
            }
            offsets[room.id] = perNode
        }
    }

    /// Where the inside faces of the walls at a corner actually meet.
    ///
    /// Adding each wall's inward normal times half its thickness is right only at a square
    /// corner. At the 45-degree chamfer of a bay, or any other angle, the inside corner is
    /// a mitre: the intersection of the two offset faces, which sits further in as the
    /// angle gets sharper. Getting this wrong puts a quarter of an inch into every reading
    /// taken in a room that is not a rectangle, which on its own eats a quarter of the
    /// accuracy budget.
    static func mitre(
        faces: [(normal: Point2, offset: Double, point: Point2)], at node: Point2
    ) -> Point2 {
        guard faces.count >= 2 else {
            // A single wall: straight in by half its thickness.
            return faces.first.map { $0.normal * $0.offset } ?? .zero
        }

        // Pick the two faces that differ most in direction: they define the corner.
        var best: (a: Int, b: Int, cross: Double) = (0, 1, 0)
        for i in 0..<faces.count {
            for j in (i + 1)..<faces.count {
                let cross = abs(faces[i].normal.cross(faces[j].normal))
                if cross > best.cross { best = (i, j, cross) }
            }
        }
        let a = faces[best.a], b = faces[best.b]

        // Near-parallel faces have no usable intersection — two walls carrying straight on
        // through a corner node, for instance. Averaging is the right answer there.
        guard best.cross > 1e-6 else {
            let mean = faces.reduce(Point2.zero) { $0 + $1.normal * $1.offset } / Double(faces.count)
            return mean
        }

        // Solve the two face equations, in coordinates relative to the node:
        //   (p - (pointA - node)) · nA = offsetA, and likewise for B.
        let ca = a.normal.dot(a.point - node) + a.offset
        let cb = b.normal.dot(b.point - node) + b.offset
        let det = a.normal.x * b.normal.y - a.normal.y * b.normal.x
        guard abs(det) > 1e-9 else {
            return a.normal * a.offset + b.normal * b.offset
        }
        let x = (ca * b.normal.y - cb * a.normal.y) / det
        let y = (a.normal.x * cb - b.normal.x * ca) / det
        let solution = Point2(x, y)

        // A very sharp corner mitres a long way in; cap it so a near-degenerate corner in a
        // bad scan cannot throw the inside dimensions wildly off.
        let cap = faces.map { $0.offset }.max()! * 8
        if solution.length > cap {
            return solution.normalized * cap
        }
        return solution
    }

    public func offset(room: RoomID, node: Int) -> Point2 {
        offsets[room]?[node] ?? .zero
    }

    /// Orders a loose bag of wall endpoints into a ring, for a centroid that means something.
    static func ring(_ points: [Point2]) -> [Point2] {
        guard points.count > 2 else { return points }
        let mean = points.reduce(Point2.zero, +) / Double(points.count)
        return points.sorted {
            atan2($0.y - mean.y, $0.x - mean.x) < atan2($1.y - mean.y, $1.x - mean.x)
        }
    }

    /// The largest difference between two offset sets, for deciding when they have settled.
    public func maximumChange(from other: InsideCornerOffsets) -> Double {
        var worst = 0.0
        for (room, nodes) in offsets {
            for (node, value) in nodes {
                let previous = other.offsets[room]?[node] ?? .zero
                worst = max(worst, (value - previous).length)
            }
        }
        return worst
    }

    static func centroid(of room: Room) -> Point2 {
        let outline = room.floorOutline
        if outline.count >= 3 { return Polygon2.centroid(outline) }
        let mids = room.walls.map(\.current.midpoint)
        guard !mids.isEmpty else { return .zero }
        return mids.reduce(Point2.zero, +) / Double(mids.count)
    }
}
