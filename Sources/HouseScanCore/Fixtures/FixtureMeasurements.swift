import Foundation

/// Generates the laser readings a user would take, with values from the exact house.
///
/// This is what makes the accuracy target testable without a device: readings are derived
/// from the truth fixture and attached to the error-laden captured fixture, so a correction
/// run has to recover the real geometry to pass.
public enum FixtureMeasurements {

    /// A reading plan for one room.
    public struct Plan: Sendable {
        /// Take a reading on every wall.
        public var allWallLengths: Bool
        /// Add the longest diagonal.
        public var diagonal: Bool
        /// Add the ceiling height.
        public var ceilingHeight: Bool
        /// Add a wall-thickness reading at a door jamb on each shared wall.
        public var sharedWallThickness: Bool

        public init(
            allWallLengths: Bool = true,
            diagonal: Bool = true,
            ceilingHeight: Bool = true,
            sharedWallThickness: Bool = true
        ) {
            self.allWallLengths = allWallLengths
            self.diagonal = diagonal
            self.ceilingHeight = ceilingHeight
            self.sharedWallThickness = sharedWallThickness
        }

        public static let full = Plan()
        /// What the reviewing model usually asks for: a few high-value readings only.
        public static let sparse = Plan(allWallLengths: true, diagonal: true, ceilingHeight: true, sharedWallThickness: false)
    }

    /// Attaches readings to `captured`, taking every value from `truth`.
    ///
    /// Walls are matched between the two by their capture source identifier, since the
    /// canonical identifiers are generated fresh on each import.
    public static func addMeasurements(
        to captured: Project,
        truth: Project,
        plan: Plan = .full,
        levelFilter: ((Level) -> Bool)? = nil,
        roomFilter: ((Room) -> Bool)? = nil
    ) -> Project {
        var project = captured

        for li in project.levels.indices {
            let level = project.levels[li]
            if let levelFilter, !levelFilter(level) { continue }
            guard let truthLevel = truth.levels.first(where: { $0.name == level.name }) else { continue }

            let truthInside = InsideDimensions(level: truthLevel)

            for ri in project.levels[li].rooms.indices {
                let room = project.levels[li].rooms[ri]
                if let roomFilter, !roomFilter(room) { continue }
                guard let truthRoom = truthLevel.rooms.first(where: { $0.name == room.name }) else { continue }

                var measurements: [Measurement] = []
                var priority = 1

                if plan.allWallLengths {
                    for wall in room.walls {
                        guard let truthWall = truthRoom.walls.first(where: {
                            $0.sourceIdentifier == wall.sourceIdentifier
                        }),
                        let length = truthInside.insideLength(wall: truthWall.id, room: truthRoom.id)
                        else { continue }
                        measurements.append(Measurement(
                            id: MeasurementID(FixtureBuilder.stableUUID("\(room.name)/m/wall/\(wall.label)")),
                            target: .wallLength(wall.id),
                            instruction: "\(wall.label), inside corner to inside corner, at about waist height.",
                            status: .taken,
                            createdBy: .llm,
                            createdAt: Date(timeIntervalSince1970: 1_765_100_000),
                            priority: priority,
                            ocrValue: length,
                            ocrConfidence: 0.93,
                            ocrSource: .onDeviceVision,
                            ocrUnit: .metres,
                            confirmedValue: length,
                            referenceEdgeAtCapture: .back
                        ))
                        priority += 1
                    }
                }

                if plan.diagonal,
                   let diag = truthInside.longestInsideDiagonal(room: truthRoom.id) {
                    // Describe the diagonal by the walls at each end.
                    let fromWalls = truthInside.wallsAtCorner(nearest: diag.from, room: truthRoom.id)
                    let toWalls = truthInside.wallsAtCorner(nearest: diag.to, room: truthRoom.id)
                    if let fw = fromWalls.first, let tw = toWalls.first,
                       let capturedFrom = matchWall(fw, truthRoom: truthRoom, room: room),
                       let capturedTo = matchWall(tw, truthRoom: truthRoom, room: room),
                       capturedFrom != capturedTo {
                        measurements.append(Measurement(
                            id: MeasurementID(FixtureBuilder.stableUUID("\(room.name)/m/diagonal")),
                            target: .diagonal(from: .wallStart(capturedFrom), to: .wallEnd(capturedTo)),
                            instruction: "Stand in one corner and aim at the opposite corner, across the room.",
                            status: .taken,
                            createdBy: .llm,
                            createdAt: Date(timeIntervalSince1970: 1_765_100_000),
                            priority: priority,
                            confirmedValue: diagonalValue(
                                truthInside: truthInside, room: truthRoom,
                                fromWall: fw, toWall: tw
                            ) ?? diag.length,
                            referenceEdgeAtCapture: .back
                        ))
                        priority += 1
                    }
                }

                if plan.ceilingHeight {
                    // The eave height: what a meter on the floor reads at the room's edge.
                    let height = truthRoom.ceilingSurface.eaveHeight

                    // A sloped ceiling needs a second reading, under the highest point.
                    // Without it the eave reading alone cannot describe the ceiling, which
                    // is exactly the task the review is meant to raise.
                    if !truthRoom.ceilingSurface.isFlat {
                        measurements.append(Measurement(
                            id: MeasurementID(FixtureBuilder.stableUUID("\(room.name)/m/ridge")),
                            target: .ridgeHeight(room.id),
                            instruction: """
                            Stand under the highest point of the ceiling, put the meter flat \
                            on the floor and aim straight up.
                            """,
                            status: .taken,
                            createdBy: .llm,
                            createdAt: Date(timeIntervalSince1970: 0),
                            confirmedValue: truthRoom.ceilingSurface.peakHeight
                        ))
                    }
                    measurements.append(Measurement(
                        id: MeasurementID(FixtureBuilder.stableUUID("\(room.name)/m/ceiling")),
                        target: .ceilingHeight(room.id),
                        instruction: "Place the meter flat on the floor and aim straight up at the ceiling.",
                        status: .taken,
                        createdBy: .llm,
                        createdAt: Date(timeIntervalSince1970: 1_765_100_000),
                        priority: priority,
                        confirmedValue: height,
                        referenceEdgeAtCapture: .back
                    ))
                    priority += 1
                }

                if plan.sharedWallThickness {
                    for link in project.links where link.roomA == room.id || link.roomB == room.id {
                        let wallID = link.roomA == room.id ? link.wallA : link.wallB
                        guard let wall = room.wall(id: wallID),
                              let truthWall = truthRoom.walls.first(where: {
                                  $0.sourceIdentifier == wall.sourceIdentifier
                              }) else { continue }
                        let door = room.openings(onWall: wallID).first { $0.kind == .door }
                        measurements.append(Measurement(
                            id: MeasurementID(FixtureBuilder.stableUUID("\(room.name)/m/thickness/\(wall.label)")),
                            target: .wallThickness(wallID, atOpening: door?.id),
                            instruction: door != nil
                                ? "Measure across the door jamb on the \(wall.label.lowercased()) to get the wall thickness."
                                : "Measure the thickness of the \(wall.label.lowercased()) at an exposed edge.",
                            status: .taken,
                            createdBy: .llm,
                            createdAt: Date(timeIntervalSince1970: 1_765_100_000),
                            priority: priority,
                            confirmedValue: truthWall.current.thickness,
                            referenceEdgeAtCapture: .back
                        ))
                        priority += 1
                    }
                }

                project.levels[li].rooms[ri].measurements = measurements
            }
        }
        return project
    }

    static func matchWall(_ truthWallID: WallID, truthRoom: Room, room: Room) -> WallID? {
        guard let truthWall = truthRoom.wall(id: truthWallID) else { return nil }
        return room.walls.first { $0.sourceIdentifier == truthWall.sourceIdentifier }?.id
    }

    /// The true distance between the two corners a `.diagonal` target resolves to, so the
    /// generated reading matches exactly what the solver will compare against.
    static func diagonalValue(
        truthInside: InsideDimensions, room: Room, fromWall: WallID, toWall: WallID
    ) -> Double? {
        guard let a = truthInside.insideCorner(wall: fromWall, room: room.id, atStart: true),
              let b = truthInside.insideCorner(wall: toWall, room: room.id, atStart: false)
        else { return nil }
        return a.distance(to: b)
    }

    /// Adds a reading that is deliberately wrong, to prove conflicts are reported rather
    /// than quietly absorbed.
    public static func corrupt(
        _ project: Project, levelName: String, roomName: String, by error: Double
    ) -> Project {
        var project = project
        guard let li = project.levels.firstIndex(where: { $0.name == levelName }),
              let ri = project.levels[li].rooms.firstIndex(where: { $0.name == roomName }),
              let mi = project.levels[li].rooms[ri].measurements.firstIndex(where: {
                  if case .wallLength = $0.target { return true } else { return false }
              })
        else { return project }
        let current = project.levels[li].rooms[ri].measurements[mi].confirmedValue ?? 0
        project.levels[li].rooms[ri].measurements[mi].confirmedValue = current + error
        return project
    }
}
