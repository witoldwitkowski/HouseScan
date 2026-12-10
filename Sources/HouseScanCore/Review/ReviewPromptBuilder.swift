import Foundation

/// Builds the compact room summary and the strict schema sent to the reviewing model.
///
/// The raw capture is never sent: it is tens of thousands of tokens of transforms and mesh
/// data the model cannot use. What goes instead is the canonical room reduced to the numbers
/// a person would need to spot a problem — wall lengths and angles at the inside faces,
/// openings with their positions, what the neighbours look like, and what has already been
/// measured.
public struct ReviewPromptBuilder: Sendable {
    public var formatter: DimensionFormatter

    public init(formatter: DimensionFormatter = .standard) {
        self.formatter = formatter
    }

    // MARK: - System prompt

    public static let systemPrompt = """
    You are reviewing a LiDAR room scan for a homeowner who is building an accurate 3D model \
    of their house. They scan each room with Apple's RoomPlan on an iPhone, then correct it \
    with a handheld laser distance meter (a Bosch DLR130K, accurate to about 1.5 mm). Their \
    target is plus or minus one inch over the whole house.

    RoomPlan is reliable on overall shape but has known weaknesses. It misses closets and \
    alcoves, merges a doorway with an adjacent opening, puts windows at the wrong height, \
    loses walls behind kitchen units and wardrobes, and is typically one to three inches out \
    on any single wall length. Angles that should be square often read a degree or two off.

    Your job has four parts.

    1. GEOMETRY ISSUES. Find what looks wrong or missing. Judge dimensions against what is \
    normal for the room type: a bathroom under 1.2 m across, a bedroom with no door, a wall \
    whose length disagrees with the opposite wall by more than a couple of inches, a corner \
    far from square in a room that is otherwise rectangular, or a room whose walls do not \
    enclose it. Give each issue a severity.

    2. LASER TASKS. List the measurements that would most improve accuracy, best first. Be \
    sparing: prefer a handful of high-value readings over a long list. A good set for a \
    rectangular room is the full length of each wall, one diagonal, the ceiling height, and \
    the wall thickness at a door jamb on any wall shared with another room. Add a second \
    diagonal only when the room's squareness is genuinely in doubt, because with four wall \
    lengths and one diagonal a four-cornered room is exactly determined and a single bad \
    reading cannot be detected. For each task, say in plain words where to stand and what to \
    aim at, as you would tell someone standing in the room. All readings are taken between \
    inside faces.

    3. CROSS-ROOM CONSISTENCY. Using the neighbouring rooms given to you, check that shared \
    walls have a consistent thickness, that a doorway lines up on both sides, and that the \
    rooms on the level fit together without overlapping or leaving a gap.

    4. INVENTORY NOTES. If photographs are provided, describe the notable contents for \
    insurance: category, brand and model when they are legible, and an approximate count. \
    Describe only what you can actually see. Do not invent brands.

    Rules you must follow:
    - Refer to elements only by the exact id tokens given to you, such as w-3f2a1b9c.
    - Never invent an id. If you cannot name the element, describe it in the detail instead.
    - All lengths you return are in metres.
    - Reply with a single JSON object matching the schema. No prose, no markdown fences.
    - If you find nothing wrong, return empty arrays rather than inventing issues.
    """

    // MARK: - Room summary

    /// The compact JSON summary of one room.
    public func summary(
        room: Room,
        level: Level,
        project: Project,
        tokens: ElementTokenMap,
        includeNeighbours: Bool = true
    ) -> JSONValue {
        let inside = InsideDimensions(level: level)

        var walls: [JSONValue] = []
        for wall in room.walls {
            let g = wall.current
            let insideLength = inside.insideLength(wall: wall.id, room: room.id) ?? g.length
            var o: [String: JSONValue] = [
                "id": .string(tokens.token(for: wall.id)),
                "label": .string(wall.label),
                "inside_length_m": .number(round3(insideLength)),
                "inside_length_ft_in": .string(formatter.feetInches(insideLength)),
                "height_m": .number(round3(g.height)),
                "thickness_m": .number(round3(g.thickness)),
                "scan_confidence": .string(wall.captureConfidence.rawValue),
                "is_corrected": .bool(wall.isCorrected),
            ]
            if !wall.incompleteEdges.isEmpty {
                o["edges_not_fully_scanned"] = .array(
                    wall.incompleteEdges.map { .string($0.rawValue) }.sorted { lhs, rhs in
                        (lhs.stringValue ?? "") < (rhs.stringValue ?? "")
                    }
                )
            }
            walls.append(.object(o))
        }

        // Corner angles, which is where squareness problems show up.
        let corners = WallLoop.corners(of: room.walls).map { corner -> JSONValue in
            .object([
                "between": .array([
                    .string(tokens.token(for: corner.a)),
                    .string(tokens.token(for: corner.b)),
                ]),
                "angle_degrees": .number(round1(Angle.degrees(corner.angle))),
            ])
        }

        let openings = room.openings.map { opening -> JSONValue in
            let hostLength = room.wall(id: opening.hostWallID)?.current.length ?? 0
            return .object([
                "id": .string(tokens.token(for: opening.id)),
                "kind": .string(opening.kind.rawValue),
                "in_wall": .string(tokens.token(for: opening.hostWallID)),
                "offset_along_wall_m": .number(round3(opening.offsetFromWallStart)),
                "fraction_along_wall": .number(round2(opening.relativeOffset(wallLength: hostLength))),
                "width_m": .number(round3(opening.width)),
                "height_m": .number(round3(opening.height)),
                "sill_height_m": .number(round3(opening.sill)),
                "scan_confidence": .string(opening.captureConfidence.rawValue),
                "confirmed_by_user": .bool(opening.userConfirmed),
            ])
        }

        let furniture = room.furniture.map { item -> JSONValue in
            .object([
                "id": .string(tokens.token(for: item.id)),
                "category": .string(item.category),
                "width_m": .number(round2(item.dimensions.x)),
                "height_m": .number(round2(item.dimensions.y)),
                "depth_m": .number(round2(item.dimensions.z)),
            ])
        }

        let measurements = room.measurements.map { m -> JSONValue in
            var o: [String: JSONValue] = [
                "target_kind": .string(m.target.kindToken),
                "status": .string(m.status.rawValue),
                "instruction": .string(m.instruction),
            ]
            if let wallID = m.target.primaryWallID {
                o["wall"] = .string(tokens.token(for: wallID))
            }
            if let openingID = m.target.primaryOpeningID {
                o["opening"] = .string(tokens.token(for: openingID))
            }
            if let v = m.confirmedValue { o["measured_m"] = .number(round3(v)) }
            if let r = m.residual { o["residual_m"] = .number(round3(r)) }
            return .object(o)
        }

        var root: [String: JSONValue] = [
            "id": .string(tokens.token(for: room.id)),
            "name": .string(room.name),
            "category": .string(room.category.rawValue),
            "level": .string(level.name),
            "inside_floor_area_m2": .number(round2(inside.insideFloorArea(room: room.id))),
            "ceiling_height_m": .number(round3(room.ceilingHeight)),
            "walls": .array(walls),
            "corner_angles": .array(corners),
            "openings": .array(openings),
            "measurements": .array(measurements),
            "photo_count": .number(Double(room.photos.count)),
        ]
        if !furniture.isEmpty {
            root["detected_objects"] = .array(furniture)
        }
        if let diag = inside.longestInsideDiagonal(room: room.id) {
            root["longest_inside_diagonal_m"] = .number(round3(diag.length))
        }

        if includeNeighbours {
            let neighbours = project.neighbours(of: room.id)
            if !neighbours.isEmpty {
                root["neighbours"] = .array(neighbours.map { neighbour in
                    neighbourSummary(neighbour, of: room, project: project, level: level, tokens: tokens)
                })
            }
        }

        return .object(root)
    }

    /// A neighbour is summarised more briefly: enough for the cross-room checks, no more.
    func neighbourSummary(
        _ neighbour: Room, of room: Room, project: Project, level: Level, tokens: ElementTokenMap
    ) -> JSONValue {
        var tokens = tokens
        tokens.register(neighbour)
        let links = project.links.filter {
            ($0.roomA == room.id && $0.roomB == neighbour.id) ||
            ($0.roomB == room.id && $0.roomA == neighbour.id)
        }
        let shared = links.map { link -> JSONValue in
            let mine = link.roomA == room.id ? link.wallA : link.wallB
            let theirs = link.roomA == room.id ? link.wallB : link.wallA
            var o: [String: JSONValue] = [
                "kind": .string(link.kind.rawValue),
                "my_wall": .string(tokens.token(for: mine)),
                "their_wall": .string(tokens.token(for: theirs)),
            ]
            if let t = link.measuredThickness {
                o["measured_thickness_m"] = .number(round3(t))
            } else {
                o["measured_thickness_m"] = .null
            }
            return .object(o)
        }

        let inside = InsideDimensions(level: level)
        return .object([
            "id": .string(tokens.token(for: neighbour.id)),
            "name": .string(neighbour.name),
            "category": .string(neighbour.category.rawValue),
            "inside_floor_area_m2": .number(round2(inside.insideFloorArea(room: neighbour.id))),
            "ceiling_height_m": .number(round3(neighbour.ceilingHeight)),
            "wall_count": .number(Double(neighbour.walls.count)),
            "connections": .array(shared),
        ])
    }

    // MARK: - Schema

    /// The strict JSON schema the response is validated against.
    public static var responseSchema: JSONValue {
        let geometryIssue = JSONValue.schemaObject([
            "kind": .schemaString(
                "The kind of problem.",
                enumValues: GeometryIssueKind.allCases.map(\.rawValue)
            ),
            "severity": .schemaString(
                "How much it matters.",
                enumValues: IssueSeverity.allCases.map(\.rawValue)
            ),
            "detail": .schemaString("One or two plain sentences describing the problem and what to check."),
            "element_tokens": .schemaArray(
                of: .schemaString("An id token given in the input, such as w-3f2a1b9c."),
                "The elements this issue concerns. Empty if it is about the room as a whole."
            ),
        ])

        let laserTask = JSONValue.schemaObject([
            "priority": .schemaInteger("1 is the most valuable reading to take."),
            "kind": .schemaString(
                "What is being measured.",
                enumValues: ["wall_length", "diagonal", "ceiling_height", "wall_thickness", "opening_dimension", "point_to_point"]
            ),
            "element_tokens": .schemaArray(
                of: .schemaString("An id token given in the input."),
                "The elements the reading runs along or between. One token for a wall length or ceiling height, two for a diagonal."
            ),
            "instruction": .schemaString("Where to stand and what to aim at, in plain words, as you would tell someone standing in the room."),
            "rationale": .schemaString("Why this reading improves accuracy."),
            "expected_m": .schemaNullable(
                .schemaNumber("What the scan suggests the reading should be, in metres, or null."),
                type: "number"
            ),
        ])

        let crossRoomIssue = JSONValue.schemaObject([
            "kind": .schemaString(
                "The kind of inconsistency.",
                enumValues: CrossRoomIssueKind.allCases.map(\.rawValue)
            ),
            "severity": .schemaString(
                "How much it matters.",
                enumValues: IssueSeverity.allCases.map(\.rawValue)
            ),
            "detail": .schemaString("One or two plain sentences."),
            "room_tokens": .schemaArray(of: .schemaString("A room id token."), "The rooms involved."),
            "element_tokens": .schemaArray(of: .schemaString("A wall or opening id token."), "The elements involved."),
        ])

        let inventoryItem = JSONValue.schemaObject([
            "category": .schemaString("A short category, such as furniture, appliance or electronics."),
            "description": .schemaString("What the item is, as you would describe it to an insurer."),
            "brand_or_model": .schemaNullable(
                .schemaString("The brand or model if it is legible in a photo, otherwise null."),
                type: "string"
            ),
            "approximate_count": .schemaInteger("How many of this item are visible."),
        ])

        return .schemaObject([
            "summary": .schemaString("Two or three sentences on the state of this scan."),
            "geometry_issues": .schemaArray(of: geometryIssue, "Problems with this room's geometry. Empty if there are none."),
            "laser_tasks": .schemaArray(of: laserTask, "Measurements to take, best first."),
            "cross_room_issues": .schemaArray(of: crossRoomIssue, "Inconsistencies with neighbouring rooms. Empty if there are none."),
            "inventory_items": .schemaArray(of: inventoryItem, "Notable contents from the photographs. Empty if no photographs were provided."),
        ])
    }

    // MARK: - Request assembly

    /// Builds the full request. `photos` are already downscaled JPEG data.
    public func request(
        room: Room,
        level: Level,
        project: Project,
        tokens: ElementTokenMap,
        modelID: String,
        photos: [Data] = [],
        supportsStructuredOutputs: Bool = true,
        capReasoning: Bool = true
    ) -> ChatRequest {
        let payload = summary(room: room, level: level, project: project, tokens: tokens)

        var parts: [ChatMessage.Part] = [
            .text("""
            Review this room scan.

            ROOM (JSON):
            \(payload.prettyPrinted())
            """)
        ]

        if photos.isEmpty {
            parts.append(.text("No photographs were provided, so return an empty inventory_items array."))
        } else {
            parts.append(.text("""
            \(photos.count) photograph\(photos.count == 1 ? "" : "s") of this room follow\(photos.count == 1 ? "s" : ""). \
            Use them for the inventory notes, and also to check for doors, windows, closets or \
            alcoves the scan may have missed.
            """))
            for photo in photos {
                parts.append(.image(jpegData: photo))
            }
        }

        return ChatRequest(
            model: modelID,
            messages: [
                .system(Self.systemPrompt),
                .user(parts: parts),
            ],
            // Measured: a reasoning model can spend 8000 tokens thinking about a room and
            // never answer. The budget is generous and the reasoning is capped, which made
            // every candidate model answer correctly in testing.
            maxTokens: 16000,
            temperature: 0.2,
            responseFormat: supportsStructuredOutputs
                ? .jsonSchema(name: "room_review", schema: Self.responseSchema)
                : .jsonObject,
            reasoning: capReasoning ? .capped : nil
        )
    }

    // MARK: - Rounding
    //
    // The payload is rounded on the way out. Millimetre precision is all the model can use,
    // and it keeps the token count down.

    func round1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
    func round2(_ v: Double) -> Double { (v * 100).rounded() / 100 }
    func round3(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
}
