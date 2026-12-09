import Foundation

/// Short, stable tokens for the elements named in an LLM payload, and the way back.
///
/// The model never sees a raw UUID: it sees `w-3f2a1b9c`, which costs a fraction of the
/// tokens and is far less likely to be mangled. Every token the model returns is resolved
/// back through this map, and anything unrecognized is dropped rather than guessed at.
public struct ElementTokenMap: Sendable {
    public private(set) var walls: [String: WallID] = [:]
    public private(set) var openings: [String: OpeningID] = [:]
    public private(set) var rooms: [String: RoomID] = [:]
    public private(set) var furniture: [String: FurnitureID] = [:]

    private var wallTokens: [WallID: String] = [:]
    private var openingTokens: [OpeningID: String] = [:]
    private var roomTokens: [RoomID: String] = [:]
    private var furnitureTokens: [FurnitureID: String] = [:]

    public init() {}

    /// Registers every element of a room, and its neighbours when supplied.
    public init(rooms roomList: [Room]) {
        self.init()
        for room in roomList { register(room) }
    }

    public mutating func register(_ room: Room) {
        let rt = room.id.shortToken(prefix: "r")
        rooms[rt] = room.id
        roomTokens[room.id] = rt
        for wall in room.walls {
            let t = wall.id.shortToken(prefix: "w")
            walls[t] = wall.id
            wallTokens[wall.id] = t
        }
        for opening in room.openings {
            let t = opening.id.shortToken(prefix: "o")
            openings[t] = opening.id
            openingTokens[opening.id] = t
        }
        for item in room.furniture {
            let t = item.id.shortToken(prefix: "f")
            furniture[t] = item.id
            furnitureTokens[item.id] = t
        }
    }

    public func token(for id: WallID) -> String { wallTokens[id] ?? id.shortToken(prefix: "w") }
    public func token(for id: OpeningID) -> String { openingTokens[id] ?? id.shortToken(prefix: "o") }
    public func token(for id: RoomID) -> String { roomTokens[id] ?? id.shortToken(prefix: "r") }
    public func token(for id: FurnitureID) -> String { furnitureTokens[id] ?? id.shortToken(prefix: "f") }

    public func wallID(_ token: String) -> WallID? { walls[normalize(token)] }
    public func openingID(_ token: String) -> OpeningID? { openings[normalize(token)] }
    public func roomID(_ token: String) -> RoomID? { rooms[normalize(token)] }
    public func furnitureID(_ token: String) -> FurnitureID? { furniture[normalize(token)] }

    /// Models sometimes wrap a token in quotes or change its case. Normalise before lookup.
    func normalize(_ token: String) -> String {
        token
            .trimmingCharacters(in: CharacterSet(charactersIn: " \"'`[](),."))
            .lowercased()
    }

    /// Tokens that match nothing in this map, so a caller can report them rather than guess.
    public func unknownTokens(_ tokens: [String]) -> [String] {
        tokens.filter {
            let n = normalize($0)
            return walls[n] == nil && openings[n] == nil && rooms[n] == nil && furniture[n] == nil
        }
    }
}
