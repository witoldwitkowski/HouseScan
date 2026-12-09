import Foundation

/// Turns the model's reply into app objects, dropping anything it cannot verify.
///
/// The model is treated as a source of suggestions, not of truth: an id token that does not
/// resolve is discarded rather than guessed at, a task whose shape does not match its kind
/// is dropped, and every inventory note is marked as LLM-written and left editable.
public struct ReviewResponseMapper: Sendable {

    public struct MappingResult: Sendable {
        /// Laser tasks that resolved to real elements, ready for the capture flow.
        public var measurements: [Measurement]
        /// Geometry issues, with unresolvable tokens stripped out.
        public var geometryIssues: [GeometryIssue]
        public var crossRoomIssues: [CrossRoomIssue]
        public var inventoryNotes: [InventoryNote]
        /// Tasks that had to be dropped, and why. Surfaced in the review UI so nothing
        /// disappears silently.
        public var dropped: [String]
    }

    public init() {}

    public func map(
        payload: ReviewPayload,
        room: Room,
        tokens: ElementTokenMap
    ) -> MappingResult {
        var measurements: [Measurement] = []
        var dropped: [String] = []

        for task in payload.laserTasks.sorted(by: { $0.priority < $1.priority }) {
            switch target(for: task, room: room, tokens: tokens) {
            case .success(let target):
                // Skip a task that duplicates a reading already taken.
                if room.measurements.contains(where: { $0.target == target && $0.status != .rejected }) {
                    dropped.append("Already measured: \(task.instruction)")
                    continue
                }
                measurements.append(Measurement(
                    target: target,
                    instruction: instruction(for: task, room: room),
                    status: .pending,
                    createdBy: .llm,
                    priority: task.priority
                ))
            case .failure(let problem):
                dropped.append("\(problem.reason): \(task.instruction)")
            }
        }

        // Keep only tokens that resolve, so tapping an issue always highlights something.
        let geometryIssues = payload.geometryIssues.map { issue -> GeometryIssue in
            var i = issue
            i.elementTokens = issue.elementTokens.filter { resolvesInRoom($0, tokens: tokens) }
            return i
        }
        let crossRoomIssues = payload.crossRoomIssues.map { issue -> CrossRoomIssue in
            var i = issue
            i.elementTokens = issue.elementTokens.filter { resolvesInRoom($0, tokens: tokens) }
            i.roomTokens = issue.roomTokens.filter { tokens.roomID($0) != nil }
            return i
        }

        let inventoryNotes = payload.inventoryItems.map { item in
            InventoryNote(
                category: item.category,
                description: item.description,
                brandOrModel: item.brandOrModel,
                approximateCount: max(1, item.approximateCount),
                llmGenerated: true,
                editedByUser: false
            )
        }

        let unknown = tokens.unknownTokens(
            payload.geometryIssues.flatMap(\.elementTokens)
            + payload.crossRoomIssues.flatMap(\.elementTokens)
        )
        if !unknown.isEmpty {
            dropped.append("The review named \(unknown.count) element\(unknown.count == 1 ? "" : "s") that are not in this room; they were ignored.")
        }

        return MappingResult(
            measurements: measurements,
            geometryIssues: geometryIssues,
            crossRoomIssues: crossRoomIssues,
            inventoryNotes: inventoryNotes,
            dropped: dropped
        )
    }

    func resolvesInRoom(_ token: String, tokens: ElementTokenMap) -> Bool {
        tokens.wallID(token) != nil || tokens.openingID(token) != nil
            || tokens.roomID(token) != nil || tokens.furnitureID(token) != nil
    }

    /// Why a proposed task could not be turned into a measurement.
    public struct UnresolvableTask: Error, Sendable {
        public var reason: String
    }

    /// Resolves a proposed task into a concrete target, or explains why it cannot be.
    func target(
        for task: ProposedLaserTask, room: Room, tokens: ElementTokenMap
    ) -> Result<MeasurementTarget, UnresolvableTask> {
        let wallIDs = task.elementTokens.compactMap { tokens.wallID($0) }.filter { room.wall(id: $0) != nil }
        let openingIDs = task.elementTokens.compactMap { tokens.openingID($0) }.filter { room.opening(id: $0) != nil }

        switch task.kind {
        case "wall_length":
            guard let w = wallIDs.first else { return .failure(UnresolvableTask(reason: "No wall in this room matched")) }
            return .success(.wallLength(w))

        case "ceiling_height":
            return .success(.ceilingHeight(room.id))

        case "wall_thickness":
            guard let w = wallIDs.first else { return .failure(UnresolvableTask(reason: "No wall in this room matched")) }
            // Prefer a door on that wall, since a jamb is where a thickness is measurable.
            let door = room.openings(onWall: w).first { $0.kind == .door }
            return .success(.wallThickness(w, atOpening: door?.id ?? openingIDs.first))

        case "opening_dimension":
            guard let o = openingIDs.first else { return .failure(UnresolvableTask(reason: "No opening in this room matched")) }
            return .success(.openingDimension(o, Self.dimension(from: task.instruction)))

        case "diagonal", "point_to_point":
            // A diagonal needs two distinct corners. Two walls name them unambiguously.
            guard wallIDs.count >= 2 else {
                return .failure(UnresolvableTask(reason: "A diagonal needs two walls to name its corners; the review gave \(wallIDs.count)"))
            }
            let a = wallIDs[0], b = wallIDs[1]
            guard a != b else { return .failure(UnresolvableTask(reason: "A diagonal cannot start and end on the same wall")) }
            let target: MeasurementTarget = task.kind == "diagonal"
                ? .diagonal(from: .wallStart(a), to: .wallEnd(b))
                : .pointToPoint(from: .wallStart(a), to: .wallEnd(b))
            return .success(target)

        default:
            return .failure(UnresolvableTask(reason: "Unrecognized measurement kind '\(task.kind)'"))
        }
    }

    static func dimension(from instruction: String) -> OpeningDimension {
        let lower = instruction.lowercased()
        if lower.contains("sill") { return .sill }
        if lower.contains("height") || lower.contains("tall") { return .height }
        return .width
    }

    /// Prefixes the model's instruction with the wall's own name, so the user reads
    /// "North wall — stand in the corner…" rather than a bare sentence.
    func instruction(for task: ProposedLaserTask, room: Room) -> String {
        let labels = task.elementTokens
            .compactMap { token -> String? in
                guard let wall = room.walls.first(where: { $0.id.shortToken(prefix: "w") == token.lowercased() })
                else { return nil }
                return wall.label
            }
        guard let first = labels.first else { return task.instruction }
        if task.instruction.lowercased().hasPrefix(first.lowercased()) { return task.instruction }
        return "\(first) — \(task.instruction)"
    }
}

/// Decodes a review reply, tolerating the shapes models actually return.
///
/// Models sometimes send numbers as strings, omit an optional field, or wrap the object in a
/// fence. The decoder is deliberately forgiving about those, and strict about everything that
/// affects the geometry.
public enum ReviewPayloadDecoder {
    public static func decode(_ text: String) throws -> ReviewPayload {
        let json = OpenRouterClient.extractJSON(from: text)
        guard let data = json.data(using: .utf8) else {
            throw OpenRouterError.invalidJSON(detail: "the reply was not text", raw: String(text.prefix(500)))
        }
        do {
            return try JSONDecoder().decode(ReviewPayload.self, from: data)
        } catch {
            throw OpenRouterError.invalidJSON(
                detail: String(describing: error),
                raw: String(json.prefix(2000))
            )
        }
    }
}
