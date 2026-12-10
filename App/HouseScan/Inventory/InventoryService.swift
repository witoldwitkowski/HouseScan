import Foundation
import HouseScanCore

/// Asks a vision model what a room is, from photographs taken during the scan.
///
/// Everything about this is optional and failable by design. No key, no network, no budget
/// left, a refusal, a timeout — every one of them ends with the user typing a name, which is
/// what they would have done anyway. Nothing here is allowed to block keeping a room.
@MainActor
struct InventoryService {
    enum Outcome: Sendable {
        case suggestion(InventoryResult, cost: Double)
        /// Nothing was asked: no key, consent not given, or the budget is spent.
        case notAttempted(reason: String)
        case failed(String)
    }

    var settings: ProjectSettings
    var catalogue: ModelCatalogue?

    /// What the photographs are sent with, and what comes back.
    func describe(
        images: [Data],
        context: String,
        roomID: RoomID?,
        roomName: String?,
        levelID: LevelID?,
        ledger: CostLedger
    ) async -> (Outcome, [CostLedgerEntry]) {
        guard !images.isEmpty else {
            return (.notAttempted(reason: "no photographs were taken during the scan"), [])
        }
        guard let key = try? Keychain.apiKey(), !key.isEmpty else {
            return (.notAttempted(reason: "no OpenRouter key is set in Settings"), [])
        }
        if case .exceeded = ledger.budgetState(limit: settings.budgetUSD) {
            return (.notAttempted(reason: "the spending limit for this project is reached"), [])
        }

        let builder = InventoryPromptBuilder()
        var parts: [ChatMessage.Part] = [.text(context)]
        for image in images { parts.append(.image(jpegData: image)) }

        let request = ChatRequest(
            model: settings.models.modelID(for: .inventory),
            messages: [
                .system(InventoryPromptBuilder.system),
                .user(parts: parts),
            ],
            maxTokens: 1500,
            temperature: 0,
            responseFormat: .jsonSchema(name: "room_inventory", schema: builder.schema()),
            usage: .init(include: true)
        )

        // The key is read once, here, and handed over as a closure the client calls.
        // It is never stored on the service and never written to the project.
        let client = OpenRouterClient { key }
        do {
            let (value, entries, _) = try await client.completeStructured(
                request, as: JSONValue.self, task: .inventory,
                roomID: roomID, roomName: roomName, levelID: levelID, catalogue: catalogue
            )
            guard let root = value.objectValue else {
                return (.failed("the model's reply was not an object"), entries)
            }
            let result = try InventoryResponseMapper().result(from: root)
            let cost = entries.reduce(0) { $0 + $1.costUSD }
            return (.suggestion(result, cost: cost), entries)
        } catch {
            return (.failed(Self.explain(error)), [])
        }
    }

    static func explain(_ error: Error) -> String {
        if let routerError = error as? OpenRouterError {
            // A raw body helps nobody standing in a room with a phone held up. 401 has
            // exactly one cause worth saying out loud, and exactly one place to fix it.
            if case .http(let status, _) = routerError, status == 401 {
                return "OpenRouter rejected the key. Check it in Settings — "
                    + "the scan and its measurements are unaffected."
            }
            if case .http(let status, _) = routerError, status == 402 {
                return "The OpenRouter account is out of credit. "
                    + "The scan and its measurements are unaffected."
            }
            return routerError.localizedDescription
        }
        if (error as? URLError)?.code == .notConnectedToInternet {
            return "No network. Names can be suggested later from the room's photographs."
        }
        return error.localizedDescription
    }
}
