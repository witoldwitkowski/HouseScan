import Foundation

/// Decides which laser readings a room is worth, and writes the instruction for each.
///
/// Runs on the device with no model behind it. Until this existed only the sample house had
/// readings to take: a really scanned room arrived with none, and nothing offered to add
/// one, so the correction this app is built around could not be reached.
public enum MeasurementPlanner {
    /// Below this a wall is a chimney breast or a door reveal, not worth a reading.
    static let shortestWall = 0.6

    /// Readings for a room with none, most useful first.
    public static func plan(for room: Room, on level: Level) -> [Measurement] {
        var out: [Measurement] = []
        // Longest first: that is where the phone is worst and the meter helps most.
        // `priority` sorts high to low in the room's list.
        var priority = 100
        for wall in room.walls.sorted(by: { $0.current.length > $1.current.length })
        where wall.current.length >= shortestWall {
            out.append(wallReading(wall, priority: priority))
            priority -= 1
        }
        out.append(Measurement(
            target: .ceilingHeight(room.id),
            instruction: "Put the meter flat on the floor and aim straight up at the ceiling.",
            priority: priority
        ))
        priority -= 1
        if let diagonal = diagonal(for: room, on: level, priority: priority) {
            out.append(diagonal)
        }
        return out
    }

    public static func wallReading(_ wall: Wall, priority: Int = 100) -> Measurement {
        Measurement(
            target: .wallLength(wall.id),
            instruction: "\(wall.label), inside corner to inside corner, at about waist height.",
            priority: priority
        )
    }

    static func diagonal(for room: Room, on level: Level, priority: Int) -> Measurement? {
        guard room.walls.count >= 4 else { return nil }
        let inside = InsideDimensions(level: level)
        guard let longest = inside.longestInsideDiagonal(room: room.id),
              let from = corner(nearest: longest.from, room: room, inside: inside),
              let to = corner(nearest: longest.to, room: room, inside: inside),
              from.wall.id != to.wall.id else { return nil }
        return Measurement(
            target: .diagonal(from: from.ref, to: to.ref),
            instruction: "From the \(from.wall.label.lowercased())’s corner, aim across the "
                + "room at the opposite corner, by the \(to.wall.label.lowercased()).",
            priority: priority
        )
    }

    private static func corner(
        nearest point: Point2, room: Room, inside: InsideDimensions
    ) -> (wall: Wall, ref: FeatureRef)? {
        var best: (wall: Wall, ref: FeatureRef, distance: Double)?
        for wall in room.walls {
            for atStart in [true, false] {
                guard let p = inside.insideCorner(wall: wall.id, room: room.id, atStart: atStart)
                else { continue }
                let d = p.distance(to: point)
                if best == nil || d < best!.distance {
                    best = (wall, atStart ? .wallStart(wall.id) : .wallEnd(wall.id), d)
                }
            }
        }
        return best.map { ($0.wall, $0.ref) }
    }

    /// What the scan says a reading should come to, measured the way a meter measures it:
    /// between inside faces. Comparing with the centreline instead reads a whole wall
    /// thickness out, which is enough to call every good reading suspicious.
    public static func expected(
        for target: MeasurementTarget, room: Room, on level: Level
    ) -> Double? {
        let inside = InsideDimensions(level: level)
        func point(_ ref: FeatureRef) -> Point2? {
            switch ref {
            case .wallStart(let w): inside.insideCorner(wall: w, room: room.id, atStart: true)
            case .wallEnd(let w): inside.insideCorner(wall: w, room: room.id, atStart: false)
            default: nil
            }
        }
        switch target {
        case .wallLength(let w): return inside.insideLength(wall: w, room: room.id)
        case .ceilingHeight: return room.ceilingHeight
        case .ridgeHeight: return room.peakCeilingHeight
        case .diagonal(let a, let b), .pointToPoint(let a, let b):
            guard let p = point(a), let q = point(b) else { return nil }
            return p.distance(to: q)
        case .openingDimension(let o, let dimension):
            guard let opening = room.opening(id: o) else { return nil }
            return switch dimension {
            case .width: opening.width
            case .height: opening.height
            case .sill: opening.sill
            }
        case .wallThickness(let w, _): return room.wall(id: w)?.current.thickness
        case .ceilingHeightAt: return nil
        }
    }
}

extension Project {
    /// Gives readings to every room that has none. Returns whether anything was added.
    @discardableResult
    public mutating func planMissingMeasurements() -> Bool {
        var added = false
        for l in levels.indices {
            for r in levels[l].rooms.indices
            where levels[l].rooms[r].measurements.isEmpty && !levels[l].rooms[r].walls.isEmpty {
                levels[l].rooms[r].measurements = MeasurementPlanner.plan(
                    for: levels[l].rooms[r], on: levels[l]
                )
                added = true
            }
        }
        return added
    }
}
