import Foundation

/// Builds the prompt and strict schema for naming a room from photographs of it.
///
/// The photographs go with a short factual sketch of what the scanner already found —
/// the room's floor area, its openings, and the objects RoomPlan classified by itself. That
/// context is what stops the model inventing a kitchen from a glimpse of a worktop when the
/// scanner saw a bed. It is given as context, never as something to revise.
public struct InventoryPromptBuilder: Sendable {
    public init() {}

    public static let system = """
        You name rooms in a measured building survey, from photographs.

        You are given photographs of one room and a factual summary of what a LiDAR scanner \
        already detected in it. Reply only with JSON matching the schema.

        Rules:
        - Name the room as a surveyor would label it on a drawing: "Kitchen", "Main \
        Bedroom", "Utility". Plain words, title case, no more than three of them.
        - The summary's figures are measurements. Never contradict them, never restate them, \
        and never return a dimension of any kind.
        - List furniture you can actually see. Reuse the given category vocabulary where an \
        item fits it, and "other" where it does not.
        - Say low confidence when the photographs are dark, partial, or show a space that \
        could reasonably be two different rooms. A low-confidence honest answer is worth \
        more here than a confident guess, because the user is asked to confirm either way.
        - If the photographs show no room at all — a hand, a floor, a blur — set confidence \
        to low and name it "Room".
        """

    /// The factual sketch that travels with the photographs.
    ///
    /// Short on purpose: these are image calls, and the pictures dominate the cost. Anything
    /// the model cannot act on is money spent for nothing.
    public func context(
        floorAreaSquareMetres: Double?,
        wallCount: Int,
        doorCount: Int,
        windowCount: Int,
        detectedObjects: [String],
        levelName: String?,
        otherRoomsOnLevel: [String]
    ) -> String {
        var lines: [String] = []
        if let area = floorAreaSquareMetres, area > 0 {
            lines.append("Floor area: \(String(format: "%.1f", area)) m²")
        }
        lines.append("Walls: \(wallCount), doors: \(doorCount), windows: \(windowCount)")
        if !detectedObjects.isEmpty {
            let counted = Dictionary(grouping: detectedObjects, by: { $0 })
                .map { "\($0.key)×\($0.value.count)" }
                .sorted()
            lines.append("Scanner detected: \(counted.joined(separator: ", "))")
        } else {
            lines.append("Scanner detected: nothing it recognised")
        }
        if let levelName { lines.append("Level: \(levelName)") }
        if !otherRoomsOnLevel.isEmpty {
            // Names already used matter: a house rarely has two kitchens, and knowing the
            // others stops the model offering a name the survey already carries.
            lines.append("Rooms already named on this level: "
                         + otherRoomsOnLevel.joined(separator: ", "))
        }
        lines.append("Category vocabulary: " + FurnitureVocabulary.categories.joined(separator: ", "))
        return lines.joined(separator: "\n")
    }

    public func schema() -> JSONValue {
        .schemaObject([
            "room": .schemaObject([
                "name": .schemaString("The room's name, title case, at most three words."),
                "alternatives": .schemaArray(
                    of: .schemaString("Another plausible name."),
                    "Up to two other names, best first. Empty when the room is unambiguous."
                ),
                "confidence": .schemaString(
                    "How sure you are.", enumValues: InventoryConfidence.allCases.map(\.rawValue)
                ),
                "basis": .schemaString(
                    "One short clause naming what you went on, e.g. 'range and sink visible'."
                ),
            ], required: ["name", "alternatives", "confidence", "basis"]),
            "furniture": .schemaArray(
                of: .schemaObject([
                    "category": .schemaString(
                        "Closest category from the vocabulary.",
                        enumValues: FurnitureVocabulary.categories
                    ),
                    "label": .schemaString("What it is, in two or three words."),
                    "count": .schemaInteger("How many you can see. At least 1."),
                    "confidence": .schemaString(
                        "How sure you are.",
                        enumValues: InventoryConfidence.allCases.map(\.rawValue)
                    ),
                ], required: ["category", "label", "count", "confidence"]),
                "Furniture and fittings visible in the photographs."
            ),
            "level_hint": .schemaNullable(
                .schemaObject([
                    "kind": .schemaString(
                        "Which storey this room appears to be on.",
                        enumValues: LevelKind.allCases.map(\.rawValue)
                    ),
                    "confidence": .schemaString(
                        "How sure you are.",
                        enumValues: InventoryConfidence.allCases.map(\.rawValue)
                    ),
                ], required: ["kind", "confidence"]),
                type: "object"
            ),
        ], required: ["room", "furniture", "level_hint"])
    }
}
