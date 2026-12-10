import Foundation

/// Turns the model's JSON into an `InventoryResult`, refusing anything it cannot vouch for.
///
/// Written defensively on purpose. A schema is a request, not a guarantee: models return
/// extra keys, missing keys, counts of zero, names forty words long and, under load, prose
/// wrapped around the JSON. None of that should reach a survey, and none of it should throw
/// away the parts that did arrive intact.
public struct InventoryResponseMapper: Sendable {
    public init() {}

    public enum MappingError: Error, Equatable {
        case noJSON
        case notAnObject
        case noRoomName
    }

    /// The longest a suggested room name may be before it is clearly not a name.
    static let maximumNameWords = 4
    static let maximumNameCharacters = 40
    static let maximumFurnitureItems = 40

    public func result(from text: String) throws -> InventoryResult {
        let json = OpenRouterClient.extractJSON(from: text)
        guard !json.isEmpty,
              let decoded = try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        else { throw MappingError.noJSON }
        guard let root = decoded.objectValue else { throw MappingError.notAnObject }
        return try result(from: root)
    }

    public func result(from root: [String: JSONValue]) throws -> InventoryResult {
        guard let roomObject = root["room"]?.objectValue,
              let rawName = roomObject["name"]?.stringValue
        else { throw MappingError.noRoomName }

        let name = Self.tidyName(rawName)
        guard !name.isEmpty else { throw MappingError.noRoomName }

        let alternatives = (roomObject["alternatives"]?.arrayValue ?? [])
            .compactMap(\.stringValue)
            .map(Self.tidyName)
            .filter { !$0.isEmpty && $0.caseInsensitiveCompare(name) != .orderedSame }
            .prefix(2)

        let room = RoomNaming(
            name: name,
            alternatives: Array(alternatives),
            confidence: Self.confidence(roomObject["confidence"]?.stringValue),
            basis: (roomObject["basis"]?.stringValue ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        )

        let furniture = (root["furniture"]?.arrayValue ?? [])
            .compactMap(Self.furniture)
            .prefix(Self.maximumFurnitureItems)

        var hint: LevelHint?
        if let hintObject = root["level_hint"]?.objectValue,
           let kind = hintObject["kind"]?.stringValue.flatMap(LevelKind.init(rawValue:)),
           kind != .unknown,
           // Only when the room itself was recognised. Measured against the live model, a
           // featureless grey square came back as "Room, low confidence" — correctly — and
           // in the same breath as "upper floor, high confidence". A model that cannot say
           // what room it is in cannot know what storey it is on, and a level is renamed
           // across every drawing in the set, so the guess is dropped rather than offered.
           room.confidence != .low {
            hint = LevelHint(
                kind: kind, confidence: Self.confidence(hintObject["confidence"]?.stringValue)
            )
        }

        return InventoryResult(room: room, furniture: Array(furniture), levelHint: hint)
    }

    // MARK: Tidying

    /// Trims a name to something that fits on a drawing.
    ///
    /// Quotation marks and trailing full stops are stripped because models add them, and a
    /// room called `"Kitchen".` would be carried into the exports, the plan and the title
    /// block exactly as written.
    static func tidyName(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`.,;:"))
        value = value.replacingOccurrences(of: "\n", with: " ")
        while value.contains("  ") { value = value.replacingOccurrences(of: "  ", with: " ") }
        value = value.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return "" }
        let words = value.split(separator: " ")
        if words.count > maximumNameWords { return "" }
        if value.count > maximumNameCharacters { return "" }
        return value
    }

    static func confidence(_ raw: String?) -> InventoryConfidence {
        guard let raw else { return .low }
        return InventoryConfidence(rawValue: raw.lowercased()) ?? .low
    }

    static func furniture(_ value: JSONValue) -> ObservedItem? {
        guard let object = value.objectValue,
              let label = object["label"]?.stringValue?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              !label.isEmpty
        else { return nil }

        let rawCategory = object["category"]?.stringValue ?? "other"
        // An unknown category is kept as "other" rather than dropped: the label is the part
        // a person reads, and losing a sofa because the model spelled the category oddly
        // would be a worse outcome than filing it under "other".
        let category = FurnitureVocabulary.categories.contains(rawCategory) ? rawCategory : "other"

        // Models return counts as 0, as "2", and occasionally as 2.0. All three mean
        // at least one item, because the item was listed at all.
        let rawCount = object["count"]?.doubleValue
            ?? object["count"]?.stringValue.flatMap(Double.init)
            ?? 1
        let count = max(1, min(99, Int(rawCount.rounded())))

        return ObservedItem(
            category: category,
            label: label,
            count: count,
            confidence: confidence(object["confidence"]?.stringValue)
        )
    }
}
