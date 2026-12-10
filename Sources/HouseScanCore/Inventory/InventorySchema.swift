import Foundation

/// What a vision model is allowed to tell us about a room.
///
/// Names and contents only. The model never sees a dimension it could contradict and never
/// returns one: every number in this app comes from the LiDAR, the laser or the adjustment,
/// and a language model's guess at a wall length would be indistinguishable on screen from a
/// measurement while being worth nothing. Keeping the two apart is the whole reason this
/// type is as narrow as it is.
public struct InventoryResult: Codable, Sendable, Equatable {
    public var room: RoomNaming
    public var furniture: [ObservedItem]
    public var levelHint: LevelHint?

    public init(room: RoomNaming, furniture: [ObservedItem] = [], levelHint: LevelHint? = nil) {
        self.room = room
        self.furniture = furniture
        self.levelHint = levelHint
    }
}

public struct RoomNaming: Codable, Sendable, Equatable {
    /// The name to offer. Always shown as a suggestion the user accepts or overrides.
    public var name: String
    public var alternatives: [String]
    public var confidence: InventoryConfidence
    /// One short clause saying what it went on, so a wrong name is obviously wrong.
    public var basis: String

    public init(
        name: String, alternatives: [String] = [],
        confidence: InventoryConfidence = .medium, basis: String = ""
    ) {
        self.name = name
        self.alternatives = alternatives
        self.confidence = confidence
        self.basis = basis
    }
}

/// Something a model saw in a photograph.
///
/// Deliberately not `FurnitureItem`, which is what the scanner *measured* — that type
/// carries a position, dimensions and a rotation, and is used to place objects in the plan
/// and the exports. This one carries no geometry at all and never will. Letting a described
/// sofa and a measured sofa share a type is how a guess ends up drawn to scale.
public struct ObservedItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "\(category)-\(label)" }
    /// One of RoomPlan's own object categories where it fits, else "other".
    public var category: String
    public var label: String
    public var count: Int
    public var confidence: InventoryConfidence

    public init(
        category: String, label: String, count: Int = 1,
        confidence: InventoryConfidence = .medium
    ) {
        self.category = category
        self.label = label
        self.count = count
        self.confidence = confidence
    }
}

public struct LevelHint: Codable, Sendable, Equatable {
    public var kind: LevelKind
    public var confidence: InventoryConfidence

    public init(kind: LevelKind, confidence: InventoryConfidence = .medium) {
        self.kind = kind
        self.confidence = confidence
    }
}

public enum LevelKind: String, Codable, Sendable, CaseIterable {
    case basement, ground, upper, attic, garage, unknown

    /// The name to offer for a whole level. Deliberately the plain words a person would use
    /// on a drawing, not the enum's spelling.
    public var suggestedName: String {
        switch self {
        case .basement: "Basement"
        case .ground: "First Floor"
        case .upper: "Second Floor"
        case .attic: "Attic"
        case .garage: "Garage"
        case .unknown: "Level"
        }
    }
}

public enum InventoryConfidence: String, Codable, Sendable, CaseIterable, Comparable {
    case high, medium, low

    public var sortOrder: Int {
        switch self { case .high: 0; case .medium: 1; case .low: 2 }
    }
    public static func < (a: Self, b: Self) -> Bool { a.sortOrder < b.sortOrder }

    /// Whether a suggestion at this confidence should be filled in for the user.
    ///
    /// A low-confidence guess is still shown, but it does not pre-fill the field: a name
    /// the user has to delete is worse than an empty box, because it invites being kept.
    public var worthPrefilling: Bool { self != .low }
}

/// RoomPlan's own object vocabulary, which the model is asked to reuse so that what it
/// reports can be set against what the scanner detected rather than living beside it.
public enum FurnitureVocabulary {
    public static let categories = [
        "storage", "refrigerator", "stove", "oven", "dishwasher", "sink", "washerDryer",
        "toilet", "bathtub", "bed", "sofa", "chair", "table", "television", "fireplace",
        "stairs", "other",
    ]
}

public extension ObservedItem {
    /// The persisted form of this item.
    ///
    /// `ObservedItem` is what came back over the wire, confidence and all; `InventoryNote`
    /// is what the survey keeps. They are separate because confidence governs whether a
    /// thing is shown or acted on, and has no meaning once a person has edited the note.
    func inventoryNote() -> InventoryNote {
        InventoryNote(
            category: category,
            description: label,
            approximateCount: count,
            llmGenerated: true
        )
    }
}

public extension InventoryResult {
    /// Notes for everything seen with enough confidence to be worth recording.
    ///
    /// Low-confidence items are dropped rather than listed with a caveat: an inventory is
    /// read as a list of what is in the room, and a maybe-sofa in that list is a wrong
    /// inventory, not a hedged one.
    func inventoryNotes() -> [InventoryNote] {
        furniture.filter { $0.confidence != .low }.map { $0.inventoryNote() }
    }
}
