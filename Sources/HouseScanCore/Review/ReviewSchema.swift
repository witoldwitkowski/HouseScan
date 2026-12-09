import Foundation

/// Default model ids, chosen from the live bake-off recorded in `MODELS.md` (9 Dec 2026).
///
/// These are starting points only: the app repopulates its pickers live from OpenRouter, so
/// a better or cheaper model can be chosen without a new build.
public enum DefaultModels {
    /// 19/20 on the synthetic laser screens at $0.000048 an image, and the only candidate
    /// that returned schema-valid JSON for the room review without needing its reasoning
    /// capped. Cheapest reliable option for all three jobs.
    public static let geometryReview = "google/gemini-2.5-flash-lite"
    public static let visionOCR = "google/gemini-2.5-flash-lite"
    public static let inventory = "google/gemini-2.5-flash-lite"

    /// Runners-up, for the pickers' "recommended" section.
    public static let geometryReviewAlternatives = ["z-ai/glm-5.3-flash", "openai/gpt-5-nano"]
    public static let visionOCRAlternatives = ["anthropic/claude-haiku-5.5", "openai/gpt-5-nano"]
    public static let inventoryAlternatives = ["anthropic/claude-haiku-5.5", "qwen/qwen3-vl-30b-a3b-instruct"]
}

public enum IssueSeverity: String, Codable, Sendable, CaseIterable, Comparable {
    case critical, major, minor, info

    public var sortOrder: Int {
        switch self {
        case .critical: 0
        case .major: 1
        case .minor: 2
        case .info: 3
        }
    }
    public static func < (a: IssueSeverity, b: IssueSeverity) -> Bool { a.sortOrder < b.sortOrder }

    public var displayName: String { rawValue.capitalized }
}

public enum GeometryIssueKind: String, Codable, Sendable, CaseIterable {
    case missingWindow
    case missingDoor
    case doubtfulWindow
    case doubtfulDoor
    case wallsDoNotClose
    case implausibleDimension
    case implausibleAngle
    case missedClosetOrAlcove
    case other
}

/// One problem the reviewing model found with a room's geometry.
public struct GeometryIssue: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var kind: GeometryIssueKind
    public var severity: IssueSeverity
    /// Plain-language description, shown in the checklist.
    public var detail: String
    /// Short tokens for the elements involved, e.g. `["w-3f2a1b9c"]`.
    public var elementTokens: [String]
    public var resolved: Bool
    public var dismissed: Bool

    public init(
        id: UUID = UUID(),
        kind: GeometryIssueKind,
        severity: IssueSeverity,
        detail: String,
        elementTokens: [String] = [],
        resolved: Bool = false,
        dismissed: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.severity = severity
        self.detail = detail
        self.elementTokens = elementTokens
        self.resolved = resolved
        self.dismissed = dismissed
    }
}

/// A measurement the model wants taken, before it has been turned into a `Measurement`.
public struct ProposedLaserTask: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    /// 1 is the most valuable reading.
    public var priority: Int
    /// One of `MeasurementTarget.kindToken`.
    public var kind: String
    /// Element tokens the reading runs between or along.
    public var elementTokens: [String]
    /// What to do, e.g. "Stand in the south-east corner and aim at the opposite corner."
    public var instruction: String
    /// Why it helps, shown when the user taps for detail.
    public var rationale: String
    /// The model's expectation, metres. Used only to flag wildly different readings.
    public var expectedMetres: Double?

    public init(
        id: UUID = UUID(),
        priority: Int,
        kind: String,
        elementTokens: [String] = [],
        instruction: String,
        rationale: String = "",
        expectedMetres: Double? = nil
    ) {
        self.id = id
        self.priority = priority
        self.kind = kind
        self.elementTokens = elementTokens
        self.instruction = instruction
        self.rationale = rationale
        self.expectedMetres = expectedMetres
    }
}

public enum CrossRoomIssueKind: String, Codable, Sendable, CaseIterable {
    case sharedWallThickness
    case doorwayMisalignment
    case levelClosure
    case overlap
    case gap
    case other
}

public struct CrossRoomIssue: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var kind: CrossRoomIssueKind
    public var severity: IssueSeverity
    public var detail: String
    /// Room tokens involved, e.g. `["r-1a2b3c4d", "r-5e6f7a8b"]`.
    public var roomTokens: [String]
    public var elementTokens: [String]
    public var resolved: Bool

    public init(
        id: UUID = UUID(),
        kind: CrossRoomIssueKind,
        severity: IssueSeverity,
        detail: String,
        roomTokens: [String] = [],
        elementTokens: [String] = [],
        resolved: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.severity = severity
        self.detail = detail
        self.roomTokens = roomTokens
        self.elementTokens = elementTokens
        self.resolved = resolved
    }
}

/// An inventory item the model read off the room photos.
public struct ProposedInventoryItem: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var category: String
    public var description: String
    public var brandOrModel: String?
    public var approximateCount: Int

    public init(
        id: UUID = UUID(),
        category: String,
        description: String,
        brandOrModel: String? = nil,
        approximateCount: Int = 1
    ) {
        self.id = id
        self.category = category
        self.description = description
        self.brandOrModel = brandOrModel
        self.approximateCount = approximateCount
    }
}

/// The whole strict-JSON payload the reviewing model must return.
public struct ReviewPayload: Codable, Sendable, Hashable {
    public var summary: String
    public var geometryIssues: [GeometryIssue]
    public var laserTasks: [ProposedLaserTask]
    public var crossRoomIssues: [CrossRoomIssue]
    public var inventoryItems: [ProposedInventoryItem]

    public init(
        summary: String = "",
        geometryIssues: [GeometryIssue] = [],
        laserTasks: [ProposedLaserTask] = [],
        crossRoomIssues: [CrossRoomIssue] = [],
        inventoryItems: [ProposedInventoryItem] = []
    ) {
        self.summary = summary
        self.geometryIssues = geometryIssues
        self.laserTasks = laserTasks
        self.crossRoomIssues = crossRoomIssues
        self.inventoryItems = inventoryItems
    }

    enum CodingKeys: String, CodingKey {
        case summary
        case geometryIssues = "geometry_issues"
        case laserTasks = "laser_tasks"
        case crossRoomIssues = "cross_room_issues"
        case inventoryItems = "inventory_items"
    }

    /// `id`, `resolved` and `dismissed` are app-side state, so the model never sends them.
    /// Decoding tolerates their absence; this makes that explicit for round-trip tests.
    public var isEmpty: Bool {
        geometryIssues.isEmpty && laserTasks.isEmpty
            && crossRoomIssues.isEmpty && inventoryItems.isEmpty
    }
}

/// A stored review, with the model and cost that produced it.
public struct RoomReview: Codable, Sendable, Identifiable {
    public var id: UUID
    public var createdAt: Date
    public var modelID: String
    public var payload: ReviewPayload
    public var costUSD: Double
    /// `true` when the first response failed validation and the retry succeeded.
    public var requiredRetry: Bool
    /// Whether photos were included in the request.
    public var includedPhotos: Bool
    public var promptTokens: Int
    public var completionTokens: Int

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        modelID: String,
        payload: ReviewPayload,
        costUSD: Double = 0,
        requiredRetry: Bool = false,
        includedPhotos: Bool = false,
        promptTokens: Int = 0,
        completionTokens: Int = 0
    ) {
        self.id = id
        self.createdAt = createdAt
        self.modelID = modelID
        self.payload = payload
        self.costUSD = costUSD
        self.requiredRetry = requiredRetry
        self.includedPhotos = includedPhotos
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
    }
}

// MARK: - Lenient decoding of model replies
//
// `id`, `resolved`, `dismissed` and `editedByUser` are the app's own state, so a model never
// sends them. Absent arrays are treated as empty, too: a model that leaves out an empty
// `inventory_items` has not really failed, and triggering a paid retry over it would be
// wasteful. Everything that affects the geometry stays required.

extension GeometryIssue {
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.kind = try c.decodeIfPresent(GeometryIssueKind.self, forKey: .kind) ?? .other
        self.severity = try c.decode(IssueSeverity.self, forKey: .severity)
        self.detail = try c.decode(String.self, forKey: .detail)
        self.elementTokens = try c.decodeIfPresent([String].self, forKey: .elementTokens) ?? []
        self.resolved = try c.decodeIfPresent(Bool.self, forKey: .resolved) ?? false
        self.dismissed = try c.decodeIfPresent(Bool.self, forKey: .dismissed) ?? false
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, severity, detail, resolved, dismissed
        case elementTokens = "element_tokens"
    }
}

extension ProposedLaserTask {
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.priority = try c.decode(Int.self, forKey: .priority)
        self.kind = try c.decode(String.self, forKey: .kind)
        self.elementTokens = try c.decodeIfPresent([String].self, forKey: .elementTokens) ?? []
        self.instruction = try c.decode(String.self, forKey: .instruction)
        self.rationale = try c.decodeIfPresent(String.self, forKey: .rationale) ?? ""
        self.expectedMetres = try c.decodeIfPresent(Double.self, forKey: .expectedMetres)
    }

    enum CodingKeys: String, CodingKey {
        case id, priority, kind, instruction, rationale
        case elementTokens = "element_tokens"
        case expectedMetres = "expected_m"
    }
}

extension CrossRoomIssue {
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.kind = try c.decodeIfPresent(CrossRoomIssueKind.self, forKey: .kind) ?? .other
        self.severity = try c.decode(IssueSeverity.self, forKey: .severity)
        self.detail = try c.decode(String.self, forKey: .detail)
        self.roomTokens = try c.decodeIfPresent([String].self, forKey: .roomTokens) ?? []
        self.elementTokens = try c.decodeIfPresent([String].self, forKey: .elementTokens) ?? []
        self.resolved = try c.decodeIfPresent(Bool.self, forKey: .resolved) ?? false
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, severity, detail, resolved
        case roomTokens = "room_tokens"
        case elementTokens = "element_tokens"
    }
}

extension ProposedInventoryItem {
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.category = try c.decode(String.self, forKey: .category)
        self.description = try c.decode(String.self, forKey: .description)
        self.brandOrModel = try c.decodeIfPresent(String.self, forKey: .brandOrModel)
        self.approximateCount = try c.decodeIfPresent(Int.self, forKey: .approximateCount) ?? 1
    }

    enum CodingKeys: String, CodingKey {
        case id, category, description
        case brandOrModel = "brand_or_model"
        case approximateCount = "approximate_count"
    }
}

extension ReviewPayload {
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        self.geometryIssues = try c.decodeIfPresent([GeometryIssue].self, forKey: .geometryIssues) ?? []
        self.laserTasks = try c.decodeIfPresent([ProposedLaserTask].self, forKey: .laserTasks) ?? []
        self.crossRoomIssues = try c.decodeIfPresent([CrossRoomIssue].self, forKey: .crossRoomIssues) ?? []
        self.inventoryItems = try c.decodeIfPresent([ProposedInventoryItem].self, forKey: .inventoryItems) ?? []
    }
}
