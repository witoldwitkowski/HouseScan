import Foundation

/// One model from `GET /api/v1/models`.
///
/// Only the fields the app needs are decoded, and every one is optional in practice, so a
/// new field or a missing price never breaks the picker.
public struct OpenRouterModel: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var description: String?
    public var contextLength: Int?
    public var architecture: Architecture?
    public var pricing: Pricing?
    public var supportedParameters: [String]?
    public var topProvider: TopProvider?

    public struct Architecture: Codable, Sendable, Hashable {
        public var inputModalities: [String]?
        public var outputModalities: [String]?
        public var modality: String?
        public var tokenizer: String?

        enum CodingKeys: String, CodingKey {
            case inputModalities = "input_modalities"
            case outputModalities = "output_modalities"
            case modality, tokenizer
        }
    }

    /// Prices are per token, as strings, in US dollars.
    public struct Pricing: Codable, Sendable, Hashable {
        public var prompt: String?
        public var completion: String?
        public var image: String?
        public var request: String?
    }

    public struct TopProvider: Codable, Sendable, Hashable {
        public var contextLength: Int?
        public var maxCompletionTokens: Int?
        enum CodingKeys: String, CodingKey {
            case contextLength = "context_length"
            case maxCompletionTokens = "max_completion_tokens"
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, name, description, architecture, pricing
        case contextLength = "context_length"
        case supportedParameters = "supported_parameters"
        case topProvider = "top_provider"
    }

    // MARK: - Capability

    public var supportsImageInput: Bool {
        architecture?.inputModalities?.contains("image") ?? false
    }

    /// Whether the model can be held to a JSON schema. The app needs this for the review.
    public var supportsStructuredOutputs: Bool {
        supportedParameters?.contains("structured_outputs") ?? false
    }

    public var supportsResponseFormat: Bool {
        supportedParameters?.contains("response_format") ?? false
    }

    public var supportsReasoning: Bool {
        supportedParameters?.contains("reasoning") ?? false
    }

    /// A free model, or one whose price the endpoint did not report.
    public var isFree: Bool {
        (promptPricePerMillionTokens ?? 0) == 0 && (completionPricePerMillionTokens ?? 0) == 0
    }

    public var promptPricePerMillionTokens: Double? {
        pricing?.prompt.flatMap(Double.init).map { $0 * 1_000_000 }
    }

    public var completionPricePerMillionTokens: Double? {
        pricing?.completion.flatMap(Double.init).map { $0 * 1_000_000 }
    }

    public var imagePricePerThousand: Double? {
        pricing?.image.flatMap(Double.init).map { $0 * 1000 }
    }

    /// Price label for the picker, e.g. `$0.02 in / $0.20 out per 1M tokens`.
    public var priceLabel: String {
        guard let p = promptPricePerMillionTokens, let c = completionPricePerMillionTokens else {
            return "Price unknown"
        }
        if p == 0 && c == 0 { return "Free" }
        return String(format: "$%.3f in / $%.3f out per 1M tokens", p, c)
    }

    /// A blended cost, weighting output more heavily since that is where these tasks spend.
    public var blendedPrice: Double {
        (promptPricePerMillionTokens ?? 0) + 3 * (completionPricePerMillionTokens ?? 0)
    }

    /// Whether this model can do the given task at all.
    public func supports(_ task: LLMTask) -> Bool {
        if task.requiresImageInput && !supportsImageInput { return false }
        // Every task asks for strict JSON back.
        return supportsStructuredOutputs || supportsResponseFormat
    }

    /// Variants the picker hides: batch and preview endpoints, and aliases.
    public var isPickerCandidate: Bool {
        !id.contains(":batch") && !id.contains(":free") && !id.hasPrefix("~")
    }
}

/// The models endpoint's envelope.
public struct OpenRouterModelList: Codable, Sendable {
    public var data: [OpenRouterModel]
}

/// A cached copy of the model list, so the pickers work offline.
public struct ModelCatalogue: Codable, Sendable {
    public var models: [OpenRouterModel]
    public var fetchedAt: Date

    public init(models: [OpenRouterModel], fetchedAt: Date = Date()) {
        self.models = models
        self.fetchedAt = fetchedAt
    }

    /// Models suitable for a task, cheapest first.
    public func candidates(for task: LLMTask) -> [OpenRouterModel] {
        models
            .filter { $0.isPickerCandidate && $0.supports(task) && !$0.isFree }
            .sorted { $0.blendedPrice < $1.blendedPrice }
    }

    public func model(id: String) -> OpenRouterModel? {
        models.first { $0.id == id }
    }

    public var isStale: Bool {
        Date().timeIntervalSince(fetchedAt) > 60 * 60 * 24 * 7
    }
}
