import Foundation

/// Which job an OpenRouter call was doing.
public enum LLMTask: String, Codable, Sendable, CaseIterable {
    case geometryReview
    case visionOCR
    case inventory

    public var displayName: String {
        switch self {
        case .geometryReview: "Geometry review"
        case .visionOCR: "Laser screen OCR"
        case .inventory: "Inventory description"
        }
    }

    /// Whether the task needs a model that accepts images.
    public var requiresImageInput: Bool {
        switch self {
        case .geometryReview: false
        case .visionOCR, .inventory: true
        }
    }
}

/// How the cost on a ledger entry was arrived at.
public enum CostBasis: String, Codable, Sendable {
    /// OpenRouter reported the cost (usage accounting, or the generation-stats endpoint).
    case reported
    /// Token count multiplied by the listed price. Shown to the user as an estimate.
    case estimated
    /// On-device work. Always zero.
    case onDevice
}

public struct CostLedgerEntry: Codable, Sendable, Identifiable {
    public var id: UUID
    public var timestamp: Date
    public var task: LLMTask
    /// OpenRouter model id, e.g. `deepseek/deepseek-chat`. Empty for on-device work.
    public var modelID: String
    public var roomID: RoomID?
    public var roomName: String?
    public var levelID: LevelID?
    public var promptTokens: Int
    public var completionTokens: Int
    /// Tokens the model spent reasoning, when the model reports them separately.
    public var reasoningTokens: Int
    public var costUSD: Double
    public var basis: CostBasis
    /// OpenRouter generation id, so the exact cost can be fetched later.
    public var generationID: String?
    public var succeeded: Bool
    public var note: String?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        task: LLMTask,
        modelID: String,
        roomID: RoomID? = nil,
        roomName: String? = nil,
        levelID: LevelID? = nil,
        promptTokens: Int = 0,
        completionTokens: Int = 0,
        reasoningTokens: Int = 0,
        costUSD: Double = 0,
        basis: CostBasis = .reported,
        generationID: String? = nil,
        succeeded: Bool = true,
        note: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.task = task
        self.modelID = modelID
        self.roomID = roomID
        self.roomName = roomName
        self.levelID = levelID
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.reasoningTokens = reasoningTokens
        self.costUSD = costUSD
        self.basis = basis
        self.generationID = generationID
        self.succeeded = succeeded
        self.note = note
    }

    public var totalTokens: Int { promptTokens + completionTokens }

    /// An on-device OCR attempt, logged at $0 so the LLM fallback rate is visible.
    public static func onDeviceOCR(roomID: RoomID?, roomName: String?, succeeded: Bool) -> CostLedgerEntry {
        CostLedgerEntry(
            task: .visionOCR,
            modelID: "on-device/vision",
            roomID: roomID,
            roomName: roomName,
            costUSD: 0,
            basis: .onDevice,
            succeeded: succeeded,
            note: succeeded ? "Recognized on device" : "On-device recognition failed; fell back to the vision model"
        )
    }
}

public struct CostLedger: Codable, Sendable {
    public var entries: [CostLedgerEntry]

    public init(entries: [CostLedgerEntry] = []) { self.entries = entries }

    public mutating func record(_ entry: CostLedgerEntry) { entries.append(entry) }

    public var totalUSD: Double { entries.reduce(0) { $0 + $1.costUSD } }

    /// `true` when any entry's cost is an estimate rather than reported by OpenRouter.
    public var containsEstimates: Bool { entries.contains { $0.basis == .estimated } }

    public func totalUSD(roomID: RoomID) -> Double {
        entries.filter { $0.roomID == roomID }.reduce(0) { $0 + $1.costUSD }
    }

    public func totalUSD(levelID: LevelID) -> Double {
        entries.filter { $0.levelID == levelID }.reduce(0) { $0 + $1.costUSD }
    }

    public func totalUSD(task: LLMTask) -> Double {
        entries.filter { $0.task == task }.reduce(0) { $0 + $1.costUSD }
    }

    public func entries(since: Date) -> [CostLedgerEntry] {
        entries.filter { $0.timestamp >= since }
    }

    /// How often the vision LLM was needed because on-device recognition fell short.
    public var ocrFallbackRate: Double {
        let onDevice = entries.filter { $0.basis == .onDevice && $0.task == .visionOCR }
        guard !onDevice.isEmpty else { return 0 }
        let failed = onDevice.filter { !$0.succeeded }.count
        return Double(failed) / Double(onDevice.count)
    }

    // MARK: - Budget

    public enum BudgetState: Sendable, Equatable {
        case noBudget
        case withinBudget(fraction: Double)
        /// Past 80%: the UI shows a warning.
        case warning(fraction: Double)
        /// Past 100%: the UI asks for confirmation before each further call.
        case exceeded(fraction: Double)
    }

    public func budgetState(limit: Double?) -> BudgetState {
        guard let limit, limit > 0 else { return .noBudget }
        let fraction = totalUSD / limit
        if fraction >= 1.0 { return .exceeded(fraction: fraction) }
        if fraction >= 0.8 { return .warning(fraction: fraction) }
        return .withinBudget(fraction: fraction)
    }

    // MARK: - CSV

    public func csv(dateFormatter: ISO8601DateFormatter = ISO8601DateFormatter()) -> String {
        var lines = ["timestamp,task,model,room,prompt_tokens,completion_tokens,reasoning_tokens,cost_usd,basis,generation_id,succeeded,note"]
        for e in entries.sorted(by: { $0.timestamp < $1.timestamp }) {
            let fields: [String] = [
                dateFormatter.string(from: e.timestamp),
                e.task.rawValue,
                e.modelID,
                e.roomName ?? "",
                String(e.promptTokens),
                String(e.completionTokens),
                String(e.reasoningTokens),
                String(format: "%.6f", e.costUSD),
                e.basis.rawValue,
                e.generationID ?? "",
                e.succeeded ? "yes" : "no",
                e.note ?? "",
            ]
            lines.append(fields.map(Self.escapeCSV).joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func escapeCSV(_ s: String) -> String {
        if s.contains(",") || s.contains("\"") || s.contains("\n") {
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return s
    }
}

/// Which model handles each task. Defaults come from `MODELS.md`.
public struct TaskModelSelection: Codable, Sendable {
    public var geometryReview: String
    public var visionOCR: String
    public var inventory: String

    public init(
        geometryReview: String = DefaultModels.geometryReview,
        visionOCR: String = DefaultModels.visionOCR,
        inventory: String = DefaultModels.inventory
    ) {
        self.geometryReview = geometryReview
        self.visionOCR = visionOCR
        self.inventory = inventory
    }

    public func modelID(for task: LLMTask) -> String {
        switch task {
        case .geometryReview: geometryReview
        case .visionOCR: visionOCR
        case .inventory: inventory
        }
    }

    public mutating func setModelID(_ id: String, for task: LLMTask) {
        switch task {
        case .geometryReview: geometryReview = id
        case .visionOCR: visionOCR = id
        case .inventory: inventory = id
        }
    }
}
