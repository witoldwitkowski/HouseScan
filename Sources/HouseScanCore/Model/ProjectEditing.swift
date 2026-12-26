import Foundation

/// The structural edits a person makes to a survey: levels, names, moves and removals.
///
/// Kept here rather than in the views because every one of them can leave a dangling
/// reference — a link to a deleted room, a stair to a level that is gone — and that is worth
/// testing on a Mac.
extension Project {
    public func levelIndex(_ id: LevelID) -> Int? { levels.firstIndex { $0.id == id } }

    /// A level name nothing else is using.
    public func availableLevelName(_ wanted: String, excluding: LevelID? = nil) -> String {
        let trimmed = wanted.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "Level \(levels.count + 1)" : trimmed
        let taken = Set(levels.filter { $0.id != excluding }.map { $0.name.lowercased() })
        guard taken.contains(base.lowercased()) else { return base }
        var n = 2
        while taken.contains("\(base) \(n)".lowercased()) { n += 1 }
        return "\(base) \(n)"
    }

    /// Adds a storey above the highest one or below the lowest.
    @discardableResult
    public mutating func addLevel(named name: String, below: Bool = false) -> LevelID {
        // Eight feet of room and a foot of floor: the ordinary figure, there to keep the
        // storeys apart in 3D until somebody measures the real one.
        let storey = Length.fromFeet(9)
        let elevation: Double
        if levels.isEmpty {
            elevation = 0
        } else if below {
            elevation = (levels.map(\.elevation).min() ?? 0) - storey
        } else {
            elevation = (levels.map(\.elevation).max() ?? 0) + storey
        }
        let level = Level(name: availableLevelName(name), elevation: elevation)
        levels.append(level)
        levels.sort { $0.elevation < $1.elevation }
        modifiedAt = Date()
        return level.id
    }

    public mutating func renameLevel(_ id: LevelID, to name: String) {
        guard let i = levelIndex(id),
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        levels[i].name = availableLevelName(name, excluding: id)
        modifiedAt = Date()
    }

    public mutating func removeLevel(_ id: LevelID) {
        guard let level = level(id: id) else { return }
        for room in level.rooms { removeRoom(room.id) }
        verticalConnections.removeAll { $0.lowerLevel == id || $0.upperLevel == id }
        levels.removeAll { $0.id == id }
        modifiedAt = Date()
    }

    public mutating func removeRoom(_ id: RoomID) {
        for i in levels.indices { levels[i].rooms.removeAll { $0.id == id } }
        links.removeAll { $0.roomA == id || $0.roomB == id }
        verticalConnections.removeAll { $0.lowerRoom == id || $0.upperRoom == id }
        modifiedAt = Date()
    }

    /// Edits one room in place, wherever it is.
    public mutating func editRoom(_ id: RoomID, _ change: (inout Room) -> Void) {
        for l in levels.indices {
            if let r = levels[l].rooms.firstIndex(where: { $0.id == id }) {
                change(&levels[l].rooms[r])
                modifiedAt = Date()
                return
            }
        }
    }

    /// Moves a room to another storey, for when it was scanned into the wrong one.
    public mutating func moveRoom(_ id: RoomID, to levelID: LevelID) {
        guard let from = levelContaining(roomID: id), from.id != levelID,
              var room = room(id: id), let target = levelIndex(levelID) else { return }
        removeRoom(id)
        // Its position was relative to rooms it has just left.
        if !levels[target].rooms.isEmpty,
           !levels[target].rooms.contains(where: {
               room.captureFrameID != nil && $0.captureFrameID == room.captureFrameID
           }) {
            room.move(by: RoomPlacer.beside([room], existing: levels[target].rooms))
            room.placement.confident = false
        }
        levels[target].rooms.append(room)
    }

    /// Moves a room, and every room captured along with it.
    public mutating func moveRooms(with id: RoomID, by move: PlanMove, settled: Bool) {
        guard let level = levelContaining(roomID: id), let l = levelIndex(level.id) else { return }
        let moving = Set(level.roomsMoving(with: id))
        for r in levels[l].rooms.indices where moving.contains(levels[l].rooms[r].id) {
            levels[l].rooms[r].move(by: move)
            levels[l].rooms[r].placement.method = .manualAlignment
            levels[l].rooms[r].placement.confident = settled
        }
        modifiedAt = Date()
    }

    /// Puts a freshly captured room on its level.
    ///
    /// - A room from a frame the level already knows takes that frame's placement, so a
    ///   relocalised visit joins up even after its neighbours were moved by hand.
    /// - Any other room is set down beside what is there and marked as needing lining up.
    /// - With `replacing`, the new capture takes over the old room's identity.
    public mutating func place(
        _ captured: Room, on levelID: LevelID, replacing old: RoomID? = nil
    ) {
        guard let l = levelIndex(levelID) else { return }
        var room = captured
        let previous = old.flatMap { self.room(id: $0) }
        let others = levels[l].rooms.filter { $0.id != old }

        if let sibling = levels[l].rooms.first(where: {
            room.captureFrameID != nil && $0.captureFrameID == room.captureFrameID
        }) {
            let p = sibling.placement
            room.move(by: PlanMove(rotation: p.rotation, translation: p.translation))
            room.placement.method = .continuousSession
            room.placement.confident = p.confident
        } else if let previous, !previous.walls.isEmpty {
            // Same room, unrelated coordinates: centre it where the old one stood. The
            // turn is unknown, so it still has to be checked by eye unless it is alone.
            let a = Polygon2.boundingBox(RoomPlacer.corners(previous))
            let b = Polygon2.boundingBox(RoomPlacer.corners(room))
            room.move(by: PlanMove(translation: (a.min + a.max) * 0.5 - (b.min + b.max) * 0.5))
            room.placement.method = .manualAlignment
            room.placement.confident = others.isEmpty
        } else if !others.isEmpty {
            room.move(by: RoomPlacer.beside([room], existing: others))
            room.placement.method = .manualAlignment
            room.placement.confident = false
        }

        if let old, let r = levels[l].rooms.firstIndex(where: { $0.id == old }) {
            room.id = old
            // Links name walls that no longer exist.
            links.removeAll { $0.roomA == old || $0.roomB == old }
            levels[l].rooms[r] = room
        } else {
            levels[l].rooms.append(room)
        }
        modifiedAt = Date()
    }
}

extension Room {
    /// Names the walls afresh from the way they face now, and carries the new names into the
    /// readings that mention them.
    ///
    /// Needed whenever a room is turned to join its neighbours, and for houses scanned while
    /// rooms that are not rectangles were being named wrongly.
    public mutating func refreshWallNames() {
        let old = walls
        walls = CanonicalMapper.labelWalls(walls.map { wall in
            var unnamed = wall
            unnamed.label = ""
            return unnamed
        }, scanned: scannedOutline)
        let renamed = Dictionary(
            zip(old, walls).filter { !$0.label.isEmpty && $0.label != $1.label }
                .map { ($0.label.lowercased(), $1.label) },
            uniquingKeysWith: { a, _ in a }
        )
        guard !renamed.isEmpty else { return }
        for i in measurements.indices {
            measurements[i].instruction = Self.replacing(renamed, in: measurements[i].instruction)
        }
    }

    /// All at once, because two walls may swap names: one after the other would give both
    /// the same one.
    private static func replacing(_ names: [String: String], in text: String) -> String {
        guard let pattern = try? Regex("(?i)\\b(?:north|south|east|west|interior) wall(?: \\d+)?")
        else { return text }
        return text.replacing(pattern) { match in
            let found = String(text[match.range])
            guard let new = names[found.lowercased()] else { return found }
            return found.first?.isUppercase == true ? new : new.lowercased()
        }
    }
}

extension Project {
    public mutating func refreshWallNames() {
        for l in levels.indices {
            for r in levels[l].rooms.indices { levels[l].rooms[r].refreshWallNames() }
        }
    }
}
