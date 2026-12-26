import Foundation

/// A saved `ARWorldMap`, and which coordinate frame it belongs to.
///
/// The map itself is device-only and stays a file in the project package. What matters here
/// is the frame: a visit that relocalises against this map is working in the same
/// coordinates as every room carrying the same `captureFrameID`.
public struct SavedWorldMap: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID { frameID }
    public var frameID: UUID
    /// Relative path inside the project package.
    public var filename: String
    public var savedAt: Date
    /// The room the user was standing in, so they can be told where to go back to.
    public var lastRoomName: String
    /// Takes the map's own coordinates to the frame's. They part company when the session's
    /// origin moves between rooms. Nil in maps saved before that was noticed: no difference.
    public var frameFromMap: Mat4?

    public init(
        frameID: UUID, filename: String, savedAt: Date = Date(), lastRoomName: String,
        frameFromMap: Mat4? = nil
    ) {
        self.frameID = frameID
        self.filename = filename
        self.savedAt = savedAt
        self.lastRoomName = lastRoomName
        self.frameFromMap = frameFromMap
    }
}

extension Level {
    /// Maps that can still be resumed from, newest first: a map whose rooms have all been
    /// deleted has nothing left to line up with.
    public var resumableMaps: [SavedWorldMap] {
        (worldMaps ?? [])
            .filter { map in rooms.contains { $0.captureFrameID == map.frameID } }
            .sorted { $0.savedAt > $1.savedAt }
    }

    /// Replaces the map for a frame, or adds the first one for it.
    public mutating func remember(_ map: SavedWorldMap) {
        var maps = worldMaps ?? []
        maps.removeAll { $0.frameID == map.frameID }
        maps.append(map)
        worldMaps = maps
    }

    /// The rooms that have to move when this one does.
    public func roomsMoving(with roomID: RoomID) -> [RoomID] {
        guard let room = rooms.first(where: { $0.id == roomID }) else { return [] }
        guard let frame = room.captureFrameID else { return [roomID] }
        return rooms.filter { $0.captureFrameID == frame }.map(\.id)
    }

    /// Rooms whose position on this level is a guess.
    public var unplacedRooms: [Room] { rooms.filter { !$0.placement.confident } }
}
