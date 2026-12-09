import Foundation

// MARK: - Request and response wire types

public struct ChatMessage: Codable, Sendable {
    public var role: String
    /// Either plain text or a list of content parts, when images are attached.
    public var content: Content

    public enum Content: Codable, Sendable {
        case text(String)
        case parts([Part])

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .text(let s): try c.encode(s)
            case .parts(let p): try c.encode(p)
            }
        }
        public init(from decoder: any Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let s = try? c.decode(String.self) { self = .text(s); return }
            self = .parts(try c.decode([Part].self))
        }
    }

    public struct Part: Codable, Sendable {
        public var type: String
        public var text: String?
        public var imageURL: ImageURL?

        enum CodingKeys: String, CodingKey {
            case type, text
            case imageURL = "image_url"
        }

        public static func text(_ s: String) -> Part { Part(type: "text", text: s) }

        /// An image as a data URL. OpenRouter accepts base64 data URLs for vision models.
        public static func image(jpegData: Data) -> Part {
            Part(
                type: "image_url",
                imageURL: ImageURL(url: "data:image/jpeg;base64,\(jpegData.base64EncodedString())")
            )
        }
        public static func image(pngData: Data) -> Part {
            Part(
                type: "image_url",
                imageURL: ImageURL(url: "data:image/png;base64,\(pngData.base64EncodedString())")
            )
        }
    }

    public struct ImageURL: Codable, Sendable {
        public var url: String
        public init(url: String) { self.url = url }
    }

    public static func system(_ text: String) -> ChatMessage {
        ChatMessage(role: "system", content: .text(text))
    }
    public static func user(_ text: String) -> ChatMessage {
        ChatMessage(role: "user", content: .text(text))
    }
    public static func user(parts: [Part]) -> ChatMessage {
        ChatMessage(role: "user", content: .parts(parts))
    }
}

/// A JSON schema the model must answer against.
public struct ResponseFormat: Codable, Sendable {
    public var type: String
    public var jsonSchema: JSONSchemaWrapper?

    enum CodingKeys: String, CodingKey {
        case type
        case jsonSchema = "json_schema"
    }

    public struct JSONSchemaWrapper: Codable, Sendable {
        public var name: String
        public var strict: Bool
        public var schema: JSONValue
    }

    public static func jsonSchema(name: String, schema: JSONValue, strict: Bool = true) -> ResponseFormat {
        ResponseFormat(
            type: "json_schema",
            jsonSchema: JSONSchemaWrapper(name: name, strict: strict, schema: schema)
        )
    }

    /// Fallback for a model that takes `response_format` but not a full schema.
    public static let jsonObject = ResponseFormat(type: "json_object", jsonSchema: nil)
}

public struct ChatRequest: Codable, Sendable {
    public var model: String
    public var messages: [ChatMessage]
    public var maxTokens: Int?
    public var temperature: Double?
    public var responseFormat: ResponseFormat?
    /// Asks OpenRouter to report the exact cost in the response.
    public var usage: UsageRequest?
    /// Caps how much a reasoning model may think before answering.
    ///
    /// Measured against the real review prompt: DeepSeek v4.1-flash spent all 8192 tokens
    /// reasoning and returned an empty message with `finish_reason: length`. Capping the
    /// reasoning budget and raising `max_tokens` made every candidate answer correctly.
    public var reasoning: ReasoningRequest?

    public struct ReasoningRequest: Codable, Sendable {
        public var maxTokens: Int?
        public var effort: String?
        public var enabled: Bool?

        enum CodingKeys: String, CodingKey {
            case effort, enabled
            case maxTokens = "max_tokens"
        }

        public init(maxTokens: Int? = nil, effort: String? = nil, enabled: Bool? = nil) {
            self.maxTokens = maxTokens
            self.effort = effort
            self.enabled = enabled
        }

        /// The budget the review uses: enough to be useful, not enough to starve the answer.
        public static let capped = ReasoningRequest(maxTokens: 2000)
    }

    public struct UsageRequest: Codable, Sendable {
        public var include: Bool
        public init(include: Bool = true) { self.include = include }
    }

    enum CodingKeys: String, CodingKey {
        case model, messages, temperature, usage, reasoning
        case maxTokens = "max_tokens"
        case responseFormat = "response_format"
    }

    public init(
        model: String,
        messages: [ChatMessage],
        maxTokens: Int? = 4096,
        temperature: Double? = 0.2,
        responseFormat: ResponseFormat? = nil,
        usage: UsageRequest? = UsageRequest(),
        reasoning: ReasoningRequest? = nil
    ) {
        self.model = model
        self.messages = messages
        self.maxTokens = maxTokens
        self.temperature = temperature
        self.responseFormat = responseFormat
        self.usage = usage
        self.reasoning = reasoning
    }
}

public struct ChatResponse: Codable, Sendable {
    public var id: String?
    public var model: String?
    public var choices: [Choice]?
    public var usage: Usage?
    public var error: APIError?

    public struct Choice: Codable, Sendable {
        public var message: Message?
        public var finishReason: String?
        enum CodingKeys: String, CodingKey {
            case message
            case finishReason = "finish_reason"
        }
        public struct Message: Codable, Sendable {
            public var role: String?
            public var content: String?
            public var reasoning: String?
        }
    }

    /// OpenRouter reports the exact dollar cost here when `usage.include` was set.
    public struct Usage: Codable, Sendable {
        public var promptTokens: Int?
        public var completionTokens: Int?
        public var totalTokens: Int?
        public var cost: Double?
        public var completionTokensDetails: CompletionDetails?

        public struct CompletionDetails: Codable, Sendable {
            public var reasoningTokens: Int?
            enum CodingKeys: String, CodingKey {
                case reasoningTokens = "reasoning_tokens"
            }
        }

        enum CodingKeys: String, CodingKey {
            case cost
            case promptTokens = "prompt_tokens"
            case completionTokens = "completion_tokens"
            case totalTokens = "total_tokens"
            case completionTokensDetails = "completion_tokens_details"
        }
    }

    public struct APIError: Codable, Sendable {
        public var message: String?
        public var code: JSONValue?
    }

    public var text: String? { choices?.first?.message?.content }

    public var finishReason: String? { choices?.first?.finishReason }

    /// The model ran out of room before it answered. On a reasoning model this means the
    /// thinking consumed the whole budget, and the fix is more room, not a reworded prompt.
    public var ranOutOfTokens: Bool {
        finishReason == "length" && (text?.isEmpty ?? true)
    }
}

// MARK: - Errors

public enum OpenRouterError: LocalizedError, Sendable {
    case missingAPIKey
    case http(status: Int, body: String)
    case api(message: String)
    case emptyResponse
    case invalidJSON(detail: String, raw: String)
    case budgetExceeded(spent: Double, limit: Double)
    case ranOutOfTokens(model: String, limit: Int)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            "No OpenRouter API key. Add one in Settings."
        case .http(let status, let body):
            "OpenRouter returned HTTP \(status). \(body.prefix(300))"
        case .api(let message):
            "OpenRouter reported an error: \(message)"
        case .emptyResponse:
            "OpenRouter returned no content."
        case .invalidJSON(let detail, _):
            "The model's reply was not valid against the schema: \(detail)"
        case .budgetExceeded(let spent, let limit):
            String(format: "This project has spent $%.2f of its $%.2f budget.", spent, limit)
        case .ranOutOfTokens(let model, let limit):
            """
            \(model) used its whole \(limit)-token budget thinking and never answered. \
            Raise the limit, or choose a model that does less reasoning.
            """
        }
    }
}

// MARK: - Client

/// Talks to OpenRouter. Holds no key of its own: the key is fetched per call, so it can live
/// in the Keychain and never be copied into a long-lived object or a log.
public struct OpenRouterClient: Sendable {
    public typealias KeyProvider = @Sendable () async throws -> String?

    public let baseURL: URL
    public let session: URLSession
    private let keyProvider: KeyProvider
    /// Sent so usage shows up attributed in the OpenRouter dashboard.
    public let appTitle: String

    public init(
        baseURL: URL = URL(string: "https://openrouter.ai/api/v1")!,
        session: URLSession = .shared,
        appTitle: String = AppInfo.name,
        keyProvider: @escaping KeyProvider
    ) {
        self.baseURL = baseURL
        self.session = session
        self.appTitle = appTitle
        self.keyProvider = keyProvider
    }

    func authorizedRequest(path: String, method: String = "GET") async throws -> URLRequest {
        guard let key = try await keyProvider(), !key.isEmpty else {
            throw OpenRouterError.missingAPIKey
        }
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = method
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Identifies the app to OpenRouter. Deliberately carries no personal detail.
        request.setValue(appTitle, forHTTPHeaderField: "X-Title")
        request.timeoutInterval = 120
        return request
    }

    // MARK: - Models

    /// The live model catalogue. The caller caches it for offline use.
    public func listModels() async throws -> ModelCatalogue {
        let request = try await authorizedRequest(path: "models")
        let (data, response) = try await session.data(for: request)
        try Self.checkHTTP(response, data: data)
        let list = try JSONDecoder().decode(OpenRouterModelList.self, from: data)
        return ModelCatalogue(models: list.data)
    }

    // MARK: - Completions

    /// Sends a chat request and returns the decoded response.
    public func complete(_ body: ChatRequest) async throws -> ChatResponse {
        var request = try await authorizedRequest(path: "chat/completions", method: "POST")
        let encoder = JSONEncoder()
        request.httpBody = try encoder.encode(body)
        let (data, response) = try await session.data(for: request)
        try Self.checkHTTP(response, data: data)
        let decoded = try JSONDecoder().decode(ChatResponse.self, from: data)
        if let message = decoded.error?.message {
            throw OpenRouterError.api(message: message)
        }
        return decoded
    }

    /// Sends a request and decodes the reply into `T`, retrying once when the first reply
    /// does not validate. The prompt's requirement: strict JSON, validated, one retry.
    ///
    /// - Returns: the value, both responses' ledger entries, and whether a retry was needed.
    public func completeStructured<T: Decodable & Sendable>(
        _ body: ChatRequest,
        as type: T.Type,
        task: LLMTask,
        roomID: RoomID? = nil,
        roomName: String? = nil,
        levelID: LevelID? = nil,
        catalogue: ModelCatalogue? = nil
    ) async throws -> (value: T, entries: [CostLedgerEntry], retried: Bool) {
        var entries: [CostLedgerEntry] = []

        var ranOutOfTokens = false

        func attempt(_ request: ChatRequest) async throws -> (T?, String, CostLedgerEntry) {
            let response = try await complete(request)
            var entry = Self.ledgerEntry(
                from: response, model: request.model, task: task,
                roomID: roomID, roomName: roomName, levelID: levelID, catalogue: catalogue
            )
            if response.ranOutOfTokens {
                ranOutOfTokens = true
                entry.succeeded = false
                entry.note = "Ran out of tokens while reasoning, before answering"
            }
            guard let text = response.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return (nil, "", entry)
            }
            let cleaned = Self.extractJSON(from: text)
            guard let data = cleaned.data(using: .utf8) else { return (nil, text, entry) }
            let decoder = JSONDecoder()
            return ((try? decoder.decode(type, from: data)), text, entry)
        }

        let (first, firstText, firstEntry) = try await attempt(body)
        entries.append(firstEntry)
        if let first { return (first, entries, false) }

        // Retry once. When the model simply ran out of room, give it more room and cap its
        // reasoning rather than repeating a prompt that was never the problem.
        var retryBody = body
        if ranOutOfTokens {
            retryBody.maxTokens = max((body.maxTokens ?? 8192) * 2, 16000)
            retryBody.reasoning = .capped
        } else {
            retryBody.messages.append(ChatMessage(role: "assistant", content: .text(firstText)))
            retryBody.messages.append(.user("""
            That reply did not validate against the required JSON schema. Reply again with \
            nothing but a single JSON object matching the schema exactly. No prose, no \
            markdown fences, no trailing commas. Every required field must be present.
            """))
            retryBody.temperature = 0
        }

        let (second, secondText, secondEntry) = try await attempt(retryBody)
        var retryEntry = secondEntry
        retryEntry.note = "Retry after a schema validation failure"
        entries.append(retryEntry)
        guard let second else {
            if ranOutOfTokens, secondText.isEmpty {
                throw OpenRouterError.ranOutOfTokens(
                    model: body.model, limit: retryBody.maxTokens ?? 0
                )
            }
            throw OpenRouterError.invalidJSON(
                detail: "the model did not return schema-valid JSON after one retry",
                raw: String(secondText.prefix(2000))
            )
        }
        return (second, entries, true)
    }

    // MARK: - Helpers

    static func checkHTTP(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            throw OpenRouterError.http(
                status: http.statusCode,
                body: String(data: data, encoding: .utf8) ?? ""
            )
        }
    }

    /// Pulls the JSON object out of a reply that may be wrapped in prose or a code fence.
    public static func extractJSON(from text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip a markdown fence.
        if s.hasPrefix("```") {
            if let firstNewline = s.firstIndex(of: "\n") {
                s = String(s[s.index(after: firstNewline)...])
            }
            if let fence = s.range(of: "```", options: .backwards) {
                s = String(s[s.startIndex..<fence.lowerBound])
            }
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Take the outermost braces.
        guard let start = s.firstIndex(of: "{"), let end = s.lastIndex(of: "}"), start < end else {
            return s
        }
        return String(s[start...end])
    }

    /// Builds a ledger entry, preferring OpenRouter's reported cost and falling back to
    /// token count times the listed price, marked as an estimate.
    public static func ledgerEntry(
        from response: ChatResponse,
        model: String,
        task: LLMTask,
        roomID: RoomID?,
        roomName: String?,
        levelID: LevelID?,
        catalogue: ModelCatalogue?
    ) -> CostLedgerEntry {
        let promptTokens = response.usage?.promptTokens ?? 0
        let completionTokens = response.usage?.completionTokens ?? 0
        let reasoningTokens = response.usage?.completionTokensDetails?.reasoningTokens ?? 0

        let cost: Double
        let basis: CostBasis
        if let reported = response.usage?.cost {
            cost = reported
            basis = .reported
        } else if let m = catalogue?.model(id: model),
                  let inPrice = m.promptPricePerMillionTokens,
                  let outPrice = m.completionPricePerMillionTokens {
            cost = (Double(promptTokens) * inPrice + Double(completionTokens) * outPrice) / 1_000_000
            basis = .estimated
        } else {
            cost = 0
            basis = .estimated
        }

        return CostLedgerEntry(
            task: task,
            modelID: model,
            roomID: roomID,
            roomName: roomName,
            levelID: levelID,
            promptTokens: promptTokens,
            completionTokens: completionTokens,
            reasoningTokens: reasoningTokens,
            costUSD: cost,
            basis: basis,
            generationID: response.id,
            succeeded: response.text?.isEmpty == false,
            note: basis == .estimated ? "Cost estimated from the listed price" : nil
        )
    }
}

/// The app's name, in one place so renaming is a single edit.
public enum AppInfo {
    public static let name = "HouseScan"
    public static let bundleIdentifier = "com.witoldwitkowski.housescan"
}
