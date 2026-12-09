import Foundation

/// Turns a `SyntheticHouse` specification into the data structures the app works with.
///
/// Everything is deterministic: identifiers are derived from names and indices, so a test
/// can name "the Kitchen's east wall" across separate builds of the fixture.
public enum FixtureBuilder {

    /// Deterministic UUID from a string, so fixtures are stable between runs.
    public static func stableUUID(_ key: String) -> UUID {
        // FNV-1a over the key, expanded to 16 bytes. Good enough for fixture identity.
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        var bytes = [UInt8]()
        var h = hash
        for _ in 0..<8 { bytes.append(UInt8(truncatingIfNeeded: h)); h >>= 8 }
        var h2 = hash &* 0x9e3779b97f4a7c15
        for _ in 0..<8 { bytes.append(UInt8(truncatingIfNeeded: h2)); h2 >>= 8 }
        // Mark it as a version-4 UUID so anything that validates the format is happy.
        bytes[6] = (bytes[6] & 0x0f) | 0x40
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        let uuid = NSUUID(uuidBytes: bytes) as UUID
        return uuid
    }

    // MARK: - Raw snapshots

    /// Builds a `RawRoomSnapshot` exactly as RoomPlan would hand one over, from a spec.
    /// `cornerDisplacements` injects the deliberate capture errors.
    public static func snapshot(
        for spec: SyntheticHouse.RoomSpec,
        levelName: String,
        storyIndex: Int,
        cornerDisplacements: [Int: Point2] = [:]
    ) -> RawRoomSnapshot {
        let corners = spec.corners.enumerated().map { idx, p in
            p + (cornerDisplacements[idx] ?? .zero)
        }
        let key = "\(levelName)/\(spec.name)"

        var walls: [RawSurface] = []
        var wallIDs: [UUID] = []
        for i in corners.indices {
            let a = corners[i]
            let b = corners[(i + 1) % corners.count]
            let mid = (a + b) * 0.5
            let dir = (b - a)
            let yaw = dir.angle
            let id = stableUUID("\(key)/wall/\(i)")
            wallIDs.append(id)
            walls.append(RawSurface(
                identifier: id,
                category: .wall,
                confidence: .high,
                completedEdges: Set(WallEdge.allCases),
                dimensions: Point3(
                    dir.length,
                    // Under a cathedral ceiling the wall runs up to the ridge, which is what
                    // RoomPlan sees: one tall surface, with the slope above it invisible.
                    wallHeight(spec, a, b),
                    spec.wallThickness
                ),
                transform: Mat4.surface(
                    centre: PlanProjection.world(mid, elevation: wallHeight(spec, a, b) / 2),
                    yaw: yaw
                ),
                story: storyIndex,
                polygonCorners: []
            ))
        }

        var doors: [RawSurface] = []
        var windows: [RawSurface] = []
        var openings: [RawSurface] = []

        for (oi, o) in spec.openings.enumerated() {
            let i = o.wallIndex % corners.count
            let a = corners[i]
            let b = corners[(i + 1) % corners.count]
            let dir = (b - a)
            let yaw = dir.angle
            let centre2 = a + dir * o.position
            let centreElevation = o.sill + o.height / 2
            let id = stableUUID("\(key)/opening/\(oi)")
            let surface = RawSurface(
                identifier: id,
                category: {
                    switch o.kind {
                    case .door: .door(isOpen: false)
                    case .window: .window
                    case .opening: .opening
                    }
                }(),
                confidence: .high,
                completedEdges: Set(WallEdge.allCases),
                dimensions: Point3(o.width, o.height, spec.wallThickness),
                transform: Mat4.surface(
                    centre: PlanProjection.world(centre2, elevation: centreElevation),
                    yaw: yaw
                ),
                story: storyIndex,
                parentIdentifier: wallIDs[i]
            )
            switch o.kind {
            case .door: doors.append(surface)
            case .window: windows.append(surface)
            case .opening: openings.append(surface)
            }
        }

        let objects = spec.furniture.enumerated().map { fi, f in
            RawObject(
                identifier: stableUUID("\(key)/object/\(fi)"),
                category: f.category,
                confidence: .medium,
                dimensions: f.dimensions,
                transform: Mat4.surface(
                    centre: PlanProjection.world(f.position, elevation: f.dimensions.y / 2),
                    yaw: f.rotation
                ),
                story: storyIndex,
                attributes: [:]
            )
        }

        // A floor surface, as RoomPlan supplies from iOS 17 on.
        let outlineCentroid = Polygon2.centroid(corners)
        let bbox = Polygon2.boundingBox(corners)
        let floor = RawSurface(
            identifier: stableUUID("\(key)/floor"),
            category: .floor,
            confidence: .high,
            dimensions: Point3(bbox.max.x - bbox.min.x, bbox.max.y - bbox.min.y, 0.01),
            transform: Mat4.surface(centre: PlanProjection.world(outlineCentroid, elevation: 0), yaw: 0),
            story: storyIndex,
            polygonCorners: corners.map { PlanProjection.world($0, elevation: 0) }
        )

        return RawRoomSnapshot(
            identifier: stableUUID(key),
            walls: walls,
            doors: doors,
            windows: windows,
            openings: openings,
            floors: [floor],
            objects: objects,
            story: storyIndex,
            sectionLabel: sectionLabel(for: spec.category),
            version: 1
        )
    }

    /// How tall a wall is, following the ceiling above it.
    static func wallHeight(_ spec: SyntheticHouse.RoomSpec, _ a: Point2, _ b: Point2) -> Double {
        guard let ceiling = spec.ceiling else { return spec.ceilingHeight }
        return ceiling.profile(along: Segment2(a: a, b: b)).map(\.height).max() ?? spec.ceilingHeight
    }

    static func sectionLabel(for category: RoomCategory) -> String? {
        switch category {
        case .livingRoom, .bedroom, .bathroom, .kitchen, .diningRoom: category.rawValue
        default: nil
        }
    }

    // MARK: - Projects

    public enum Variant: Sendable {
        /// The house exactly as specified: what a perfect scan would produce.
        case truth
        /// The house with the deliberate capture errors applied.
        case captured
    }

    /// Builds the whole project. `variant` selects the exact or the error-laden geometry.
    public static func project(_ variant: Variant, name: String = "Test House") -> Project {
        let spec = SyntheticHouse.specification
        let errors = SyntheticHouse.captureErrors
        let mapper = CanonicalMapper()

        var levels: [Level] = []
        for (li, levelSpec) in spec.enumerated() {
            var rooms: [Room] = []
            for (ri, roomSpec) in levelSpec.rooms.enumerated() {
                var displacements: [Int: Point2] = [:]
                if variant == .captured {
                    for e in errors where e.roomName == roomSpec.name {
                        displacements[e.cornerIndex, default: .zero] =
                            (displacements[e.cornerIndex] ?? .zero) + e.displacement
                    }
                }
                let snap = snapshot(
                    for: roomSpec,
                    levelName: levelSpec.name,
                    storyIndex: levelSpec.storyIndex,
                    cornerDisplacements: displacements
                )
                var room = mapper.room(
                    from: snap,
                    name: roomSpec.name,
                    placement: RoomPlacement(
                        method: ri == 0 ? .origin : .continuousSession,
                        confident: true
                    ),
                    scannedAt: Date(timeIntervalSince1970: 1_765_000_000 + Double(li * 10 + ri) * 600)
                )
                room.id = RoomID(stableUUID("\(levelSpec.name)/\(roomSpec.name)/room"))
                room.category = roomSpec.category
                room.ceiling = roomSpec.ceiling ?? .flat(height: roomSpec.ceilingHeight)
                room.floorIsOpen = roomSpec.floorIsOpen
                room.isOpenToBelow = roomSpec.isOpenToBelow
                room.rawCaptureFilename = "raw/\(roomSpec.name.replacingOccurrences(of: " ", with: "-").lowercased()).json"
                room.photos = samplePhotos(for: roomSpec)
                rooms.append(room)
            }

            var level = Level(
                id: LevelID(stableUUID("\(levelSpec.name)/level")),
                name: levelSpec.name,
                elevation: levelSpec.elevation,
                defaultCeilingHeight: levelSpec.rooms.first?.ceilingHeight ?? 2.4384,
                rooms: rooms,
                storyIndex: levelSpec.storyIndex
            )
            level.rooms = rooms
            levels.append(level)
        }

        var project = Project(
            id: HouseScanCore.ID(stableUUID("project/\(name)")),
            name: name,
            createdAt: Date(timeIntervalSince1970: 1_765_000_000),
            modifiedAt: Date(timeIntervalSince1970: 1_765_000_000),
            levels: levels
        )
        project.links = inferLinks(in: project)
        project.verticalConnections = inferVerticalConnections(in: project)
        return project
    }

    /// Links rooms that sit above each other and are open between storeys.
    ///
    /// A stairwell and the landing above it are matched by footprint overlap, which is how
    /// the app does it too when the user has not said so explicitly.
    public static func inferVerticalConnections(
        in project: Project, minimumOverlapFraction: Double = 0.5
    ) -> [VerticalConnection] {
        var connections: [VerticalConnection] = []
        let ordered = project.levels.sorted { $0.elevation < $1.elevation }

        for i in 0..<max(ordered.count - 1, 0) {
            let lower = ordered[i], upper = ordered[i + 1]
            let rise = upper.elevation - lower.elevation

            for lowerRoom in lower.rooms {
                for upperRoom in upper.rooms {
                    // Only rooms that are actually open between storeys.
                    let stairish = lowerRoom.category == .stairwell && upperRoom.category == .stairwell
                    let void = upperRoom.isOpenToBelow
                    guard stairish || void else { continue }
                    guard overlapFraction(lowerRoom, upperRoom) >= minimumOverlapFraction else { continue }

                    connections.append(VerticalConnection(
                        id: stableUUID("vertical/\(lower.name)/\(lowerRoom.name)/\(upperRoom.name)"),
                        kind: void ? .openToBelow : .stair,
                        lowerLevel: lower.id, upperLevel: upper.id,
                        lowerRoom: lowerRoom.id, upperRoom: upperRoom.id,
                        riserCount: stairish ? Int((rise / Length.fromInches(7.75)).rounded()) : nil,
                        note: void
                            ? "\(upperRoom.name) is open to \(lowerRoom.name) below."
                            : "Stair from \(lower.name) to \(upper.name)."
                    ))
                }
            }
        }
        return connections
    }

    /// How much of the smaller room's footprint lies inside the other's.
    static func overlapFraction(_ a: Room, _ b: Room) -> Double {
        let outlineA = a.floorOutline, outlineB = b.floorOutline
        guard outlineA.count >= 3, outlineB.count >= 3 else { return 0 }
        // Sampled rather than clipped: exact polygon intersection is far more machinery
        // than this needs, and a sampled estimate is ample for deciding whether one room
        // sits above another.
        let box = Polygon2.boundingBox(outlineA)
        var inside = 0, total = 0
        let steps = 20
        for i in 0..<steps {
            for j in 0..<steps {
                let p = Point2(
                    box.min.x + (box.max.x - box.min.x) * (Double(i) + 0.5) / Double(steps),
                    box.min.y + (box.max.y - box.min.y) * (Double(j) + 0.5) / Double(steps)
                )
                guard Polygon2.contains(outlineA, p) else { continue }
                total += 1
                if Polygon2.contains(outlineB, p) { inside += 1 }
            }
        }
        return total > 0 ? Double(inside) / Double(total) : 0
    }

    static func samplePhotos(for spec: SyntheticHouse.RoomSpec) -> [RoomPhoto] {
        let slug = spec.name.replacingOccurrences(of: " ", with: "-").lowercased()
        return (1...4).map { i in
            RoomPhoto(
                id: PhotoID(stableUUID("\(spec.name)/photo/\(i)")),
                filename: "photos/\(slug)-\(i).jpg",
                capturedAt: Date(timeIntervalSince1970: 1_765_000_000),
                caption: "Corner \(i)"
            )
        }
    }

    // MARK: - Links

    /// Finds shared walls and doorways between rooms on the same level.
    ///
    /// Two walls count as shared when their centrelines are nearly collinear, overlap, and
    /// sit within a wall's thickness of each other.
    public static func inferLinks(
        in project: Project,
        maxSeparation: Double = 0.4,
        minOverlap: Double = 0.5
    ) -> [InterRoomLink] {
        var links: [InterRoomLink] = []
        for level in project.levels {
            for i in level.rooms.indices {
                for j in level.rooms.indices where j > i {
                    let roomA = level.rooms[i], roomB = level.rooms[j]
                    for wa in roomA.walls {
                        for wb in roomB.walls {
                            let sa = wa.current.segment, sb = wb.current.segment
                            guard sa.lineAngle(to: sb) < Angle.radians(10) else { continue }
                            // Perpendicular separation between the centrelines.
                            let sep = max(sa.distance(to: sb.midpoint), sb.distance(to: sa.midpoint))
                            guard sep <= maxSeparation else { continue }
                            // Overlap along the shared direction.
                            let overlap = collinearOverlap(sa, sb)
                            guard overlap >= minOverlap else { continue }

                            // A doorway when both sides have a door at roughly the same spot.
                            let doorA = roomA.openings(onWall: wa.id).first { $0.kind == .door }
                            let doorB = roomB.openings(onWall: wb.id).first { $0.kind == .door }
                            let isDoorway: Bool = {
                                guard let doorA, let doorB else { return false }
                                let pa = sa.point(at: doorA.relativeOffset(wallLength: sa.length))
                                let pb = sb.point(at: doorB.relativeOffset(wallLength: sb.length))
                                return pa.distance(to: pb) < 1.0
                            }()

                            links.append(InterRoomLink(
                                id: stableUUID("link/\(roomA.name)/\(roomB.name)/\(wa.label)"),
                                kind: isDoorway ? .doorway : .sharedWall,
                                roomA: roomA.id, roomB: roomB.id,
                                wallA: wa.id, wallB: wb.id,
                                openingA: doorA?.id, openingB: doorB?.id,
                                measuredThickness: nil
                            ))
                        }
                    }
                }
            }
        }
        return links
    }

    static func collinearOverlap(_ a: Segment2, _ b: Segment2) -> Double {
        let dir = a.direction
        let origin = a.a
        func project(_ p: Point2) -> Double { (p - origin).dot(dir) }
        let a0 = min(project(a.a), project(a.b)), a1 = max(project(a.a), project(a.b))
        let b0 = min(project(b.a), project(b.b)), b1 = max(project(b.a), project(b.b))
        return max(0, min(a1, b1) - max(a0, b0))
    }
}
