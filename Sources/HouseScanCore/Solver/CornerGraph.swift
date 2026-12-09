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

    public init(graph: CornerGraph, rooms: [Room]) {
        for room in rooms {
            let centroid = Self.centroid(of: room)
            var perNode: [Int: Point2] = [:]
            for node in graph.nodes {
                let roomWalls = graph.walls(ofRoom: room.id, at: node.index)
                guard !roomWalls.isEmpty else { continue }
                var offset = Point2.zero
                for wallID in roomWalls {
                    guard let g = graph.wallGeometry[wallID] else { continue }
                    // Inward normal: the side the room's interior is on.
                    var n = g.normal
                    if n.dot(centroid - g.midpoint) < 0 { n = -n }
                    offset = offset + n * (g.thickness / 2)
                }
                perNode[node.index] = offset
            }
            offsets[room.id] = perNode
        }
    }

    public func offset(room: RoomID, node: Int) -> Point2 {
        offsets[room]?[node] ?? .zero
    }

    static func centroid(of room: Room) -> Point2 {
        let outline = room.floorOutline
        if outline.count >= 3 { return Polygon2.centroid(outline) }
        let mids = room.walls.map(\.current.midpoint)
        guard !mids.isEmpty else { return .zero }
        return mids.reduce(Point2.zero, +) / Double(mids.count)
    }
}
