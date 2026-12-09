import Testing
import Foundation
@testable import HouseScanCore

@Suite("Review prompt building")
struct ReviewPromptTests {
    let builder = ReviewPromptBuilder()

    func fixture() -> (Project, Level, Room, ElementTokenMap) {
        let project = FixtureBuilder.project(.captured)
        let level = project.levels[1]
        let room = level.rooms.first { $0.name == "Kitchen" }!
        let tokens = ElementTokenMap(rooms: project.allRooms)
        return (project, level, room, tokens)
    }

    @Test("The summary carries the room's geometry, not the raw capture")
    func summaryContents() {
        let (project, level, room, tokens) = fixture()
        let json = builder.summary(room: room, level: level, project: project, tokens: tokens)
        let o = json.objectValue!

        #expect(o["name"]?.stringValue == "Kitchen")
        #expect(o["category"]?.stringValue == "kitchen")
        #expect(o["level"]?.stringValue == "First Floor")
        #expect(o["walls"]?.arrayValue?.count == 4)
        #expect(o["openings"]?.arrayValue?.count == 3)
        #expect(o["corner_angles"]?.arrayValue?.count ?? 0 >= 4)
        #expect(o["inside_floor_area_m2"]?.doubleValue ?? 0 > 10)
        #expect(o["longest_inside_diagonal_m"]?.doubleValue ?? 0 > 4)
        // Detected furniture comes through as its own layer.
        #expect(o["detected_objects"]?.arrayValue?.count == 4)
        // Neighbours are included for the cross-room checks.
        #expect(o["neighbours"]?.arrayValue?.isEmpty == false)
    }

    @Test("Wall lengths in the payload are inside-face lengths, in both systems")
    func insideLengths() {
        let (project, level, room, tokens) = fixture()
        let json = builder.summary(room: room, level: level, project: project, tokens: tokens)
        let walls = json["walls"]!.arrayValue!
        let inside = InsideDimensions(level: level)

        for wallJSON in walls {
            let token = wallJSON["id"]!.stringValue!
            let wallID = tokens.wallID(token)!
            let expected = inside.insideLength(wall: wallID, room: room.id)!
            let reported = wallJSON["inside_length_m"]!.doubleValue!
            #expect(abs(reported - expected) < 0.001, "payload should carry the inside length")
            // The imperial string is there too, so the model reasons in the user's units.
            #expect(wallJSON["inside_length_ft_in"]!.stringValue!.contains("′"))
        }
    }

    @Test("The payload has no raw capture data and stays compact")
    func compactness() {
        let (project, level, room, tokens) = fixture()
        let json = builder.summary(room: room, level: level, project: project, tokens: tokens)
        let text = json.compact()
        #expect(!text.contains("transform"), "no raw transforms")
        #expect(!text.contains("polygonCorners"), "no raw mesh data")
        // Tokens, not UUIDs: no 36-character identifier anywhere in the payload.
        let uuidPattern = #"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"#
        #expect(text.range(of: uuidPattern, options: .regularExpression) == nil,
                "the payload should carry short tokens, not UUIDs")
        // A room summary should be a few thousand characters, not tens of thousands.
        #expect(text.count < 8000, "payload was \(text.count) characters")
    }

    @Test("Every id in the payload resolves back to a real element")
    func tokensResolve() {
        let (project, level, room, tokens) = fixture()
        let json = builder.summary(room: room, level: level, project: project, tokens: tokens)

        for wallJSON in json["walls"]!.arrayValue! {
            #expect(tokens.wallID(wallJSON["id"]!.stringValue!) != nil)
        }
        for openingJSON in json["openings"]!.arrayValue! {
            #expect(tokens.openingID(openingJSON["id"]!.stringValue!) != nil)
            // Each opening names the wall it belongs to.
            #expect(tokens.wallID(openingJSON["in_wall"]!.stringValue!) != nil)
        }
        #expect(tokens.roomID(json["id"]!.stringValue!) == room.id)
    }

    @Test("The schema is valid strict JSON Schema covering all four parts")
    func schema() throws {
        let schema = ReviewPromptBuilder.responseSchema
        let o = schema.objectValue!
        #expect(o["type"]?.stringValue == "object")
        #expect(o["additionalProperties"]?.boolValue == false)

        let props = o["properties"]!.objectValue!
        for key in ["summary", "geometry_issues", "laser_tasks", "cross_room_issues", "inventory_items"] {
            #expect(props[key] != nil, "schema is missing \(key)")
        }
        // Strict mode needs every property listed as required.
        let required = o["required"]!.arrayValue!.compactMap(\.stringValue)
        #expect(Set(required) == Set(props.keys))

        // It must serialise to real JSON.
        let data = try JSONEncoder().encode(schema)
        let reparsed = try JSONSerialization.jsonObject(with: data)
        #expect(reparsed is [String: Any])
    }

    @Test("The request attaches photos and asks for the schema")
    func requestAssembly() throws {
        let (project, level, room, tokens) = fixture()
        let photo = Data(repeating: 0xAB, count: 512)
        let request = builder.request(
            room: room, level: level, project: project, tokens: tokens,
            modelID: "test/model", photos: [photo, photo]
        )
        #expect(request.model == "test/model")
        #expect(request.messages.count == 2)
        #expect(request.responseFormat?.type == "json_schema")
        #expect(request.responseFormat?.jsonSchema?.strict == true)

        guard case .parts(let parts) = request.messages[1].content else {
            Issue.record("expected multi-part content when photos are attached")
            return
        }
        #expect(parts.filter { $0.type == "image_url" }.count == 2)
        #expect(parts.first?.text?.contains("ROOM (JSON)") == true)
        #expect(parts.contains { $0.imageURL?.url.hasPrefix("data:image/jpeg;base64,") == true })

        // The whole request must encode.
        let data = try JSONEncoder().encode(request)
        #expect(data.count > 1000)
    }

    @Test("With no photos the model is told to return an empty inventory")
    func noPhotos() {
        let (project, level, room, tokens) = fixture()
        let request = builder.request(
            room: room, level: level, project: project, tokens: tokens, modelID: "m"
        )
        guard case .parts(let parts) = request.messages[1].content else {
            Issue.record("expected parts"); return
        }
        #expect(parts.contains { $0.text?.contains("empty inventory_items") == true })
        #expect(!parts.contains { $0.type == "image_url" })
    }

    @Test("The system prompt states the accuracy target and RoomPlan's weaknesses")
    func systemPrompt() {
        let p = ReviewPromptBuilder.systemPrompt
        #expect(p.contains("one inch"))
        #expect(p.contains("DLR130K"))
        #expect(p.contains("closets"))
        #expect(p.contains("inside faces"))
        #expect(p.contains("Never invent an id"))
    }
}

@Suite("Review response mapping")
struct ReviewMappingTests {
    let mapper = ReviewResponseMapper()

    func setup() -> (Room, ElementTokenMap, [String]) {
        let project = FixtureBuilder.project(.captured)
        let room = project.levels[1].rooms.first { $0.name == "Kitchen" }!
        let tokens = ElementTokenMap(rooms: project.allRooms)
        let wallTokens = room.walls.map { tokens.token(for: $0.id) }
        return (room, tokens, wallTokens)
    }

    @Test("Laser tasks become pending measurements in priority order")
    func tasksBecomeMeasurements() {
        let (room, tokens, wallTokens) = setup()
        let payload = ReviewPayload(
            summary: "Looks reasonable.",
            laserTasks: [
                ProposedLaserTask(priority: 3, kind: "ceiling_height", elementTokens: [],
                                  instruction: "Aim straight up from the floor."),
                ProposedLaserTask(priority: 1, kind: "wall_length", elementTokens: [wallTokens[0]],
                                  instruction: "Measure corner to corner at waist height."),
                ProposedLaserTask(priority: 2, kind: "diagonal",
                                  elementTokens: [wallTokens[0], wallTokens[2]],
                                  instruction: "Aim across the room to the opposite corner."),
            ]
        )
        let result = mapper.map(payload: payload, room: room, tokens: tokens)
        #expect(result.measurements.count == 3)
        #expect(result.measurements.map(\.priority) == [1, 2, 3])
        #expect(result.measurements.allSatisfy { $0.status == .pending })
        #expect(result.measurements.allSatisfy { $0.createdBy == .llm })

        if case .wallLength(let w) = result.measurements[0].target {
            #expect(w == room.walls[0].id)
        } else {
            Issue.record("expected a wall length target")
        }
        if case .diagonal = result.measurements[1].target {} else {
            Issue.record("expected a diagonal target")
        }
        if case .ceilingHeight(let r) = result.measurements[2].target {
            #expect(r == room.id)
        } else {
            Issue.record("expected a ceiling height target")
        }
    }

    @Test("The wall's own name is put in front of the instruction")
    func instructionLabelling() {
        let (room, tokens, wallTokens) = setup()
        let payload = ReviewPayload(laserTasks: [
            ProposedLaserTask(priority: 1, kind: "wall_length", elementTokens: [wallTokens[0]],
                              instruction: "stand in the corner and aim along the wall.")
        ])
        let result = mapper.map(payload: payload, room: room, tokens: tokens)
        #expect(result.measurements.count == 1)
        #expect(result.measurements[0].instruction.hasPrefix(room.walls[0].label))
    }

    @Test("A made-up id is dropped and reported, never guessed at")
    func inventedIDsDropped() {
        let (room, tokens, _) = setup()
        let payload = ReviewPayload(
            geometryIssues: [
                GeometryIssue(kind: .missingWindow, severity: .major,
                              detail: "There may be a window here.",
                              elementTokens: ["w-deadbeef", "w-00000000"])
            ],
            laserTasks: [
                ProposedLaserTask(priority: 1, kind: "wall_length", elementTokens: ["w-deadbeef"],
                                  instruction: "Measure this wall.")
            ]
        )
        let result = mapper.map(payload: payload, room: room, tokens: tokens)
        #expect(result.measurements.isEmpty, "a task naming no real wall must be dropped")
        #expect(result.geometryIssues[0].elementTokens.isEmpty, "unresolvable tokens stripped")
        #expect(result.dropped.contains { $0.contains("No wall in this room matched") })
        #expect(result.dropped.contains { $0.contains("not in this room") })
    }

    @Test("A diagonal naming only one wall is dropped with an explanation")
    func malformedDiagonal() {
        let (room, tokens, wallTokens) = setup()
        let payload = ReviewPayload(laserTasks: [
            ProposedLaserTask(priority: 1, kind: "diagonal", elementTokens: [wallTokens[0]],
                              instruction: "Measure the diagonal."),
            ProposedLaserTask(priority: 2, kind: "diagonal",
                              elementTokens: [wallTokens[0], wallTokens[0]],
                              instruction: "Measure the diagonal again."),
            ProposedLaserTask(priority: 3, kind: "teleport", elementTokens: [],
                              instruction: "Do something unsupported."),
        ])
        let result = mapper.map(payload: payload, room: room, tokens: tokens)
        #expect(result.measurements.isEmpty)
        #expect(result.dropped.count == 3)
        #expect(result.dropped.contains { $0.contains("needs two walls") })
        #expect(result.dropped.contains { $0.contains("same wall") })
        #expect(result.dropped.contains { $0.contains("Unrecognized measurement kind") })
    }

    @Test("A task duplicating a reading already taken is skipped")
    func duplicateSkipped() {
        let project = FixtureMeasurements.addMeasurements(
            to: FixtureBuilder.project(.captured), truth: FixtureBuilder.project(.truth)
        )
        let room = project.levels[1].rooms.first { $0.name == "Kitchen" }!
        let tokens = ElementTokenMap(rooms: project.allRooms)
        let payload = ReviewPayload(laserTasks: [
            ProposedLaserTask(priority: 1, kind: "wall_length",
                              elementTokens: [tokens.token(for: room.walls[0].id)],
                              instruction: "Measure this wall.")
        ])
        let result = mapper.map(payload: payload, room: room, tokens: tokens)
        #expect(result.measurements.isEmpty)
        #expect(result.dropped.contains { $0.contains("Already measured") })
    }

    @Test("Wall-thickness tasks attach to a door jamb when there is one")
    func thicknessUsesJamb() {
        let (room, tokens, _) = setup()
        let doorWall = room.openings.first { $0.kind == .door }!.hostWallID
        let payload = ReviewPayload(laserTasks: [
            ProposedLaserTask(priority: 1, kind: "wall_thickness",
                              elementTokens: [tokens.token(for: doorWall)],
                              instruction: "Measure across the jamb.")
        ])
        let result = mapper.map(payload: payload, room: room, tokens: tokens)
        #expect(result.measurements.count == 1)
        if case .wallThickness(let w, let opening) = result.measurements[0].target {
            #expect(w == doorWall)
            #expect(opening != nil, "a door on that wall should be used as the jamb")
        } else {
            Issue.record("expected a wall thickness target")
        }
    }

    @Test("Inventory notes are marked LLM-written and left editable")
    func inventoryNotes() {
        let (room, tokens, _) = setup()
        let payload = ReviewPayload(inventoryItems: [
            ProposedInventoryItem(category: "appliance", description: "Stainless fridge-freezer",
                                  brandOrModel: "Bosch", approximateCount: 1),
            ProposedInventoryItem(category: "furniture", description: "Dining chairs",
                                  brandOrModel: nil, approximateCount: 0),
        ])
        let result = mapper.map(payload: payload, room: room, tokens: tokens)
        #expect(result.inventoryNotes.count == 2)
        #expect(result.inventoryNotes.allSatisfy { $0.llmGenerated })
        #expect(result.inventoryNotes.allSatisfy { !$0.editedByUser })
        #expect(result.inventoryNotes[0].brandOrModel == "Bosch")
        #expect(result.inventoryNotes[1].approximateCount == 1, "a count of zero is raised to one")
    }

    @Test("Token lookup tolerates quoting and case changes")
    func tokenNormalisation() {
        let (room, tokens, wallTokens) = setup()
        let messy = ["\"\(wallTokens[0].uppercased())\"", "  \(wallTokens[1])  ", "(\(wallTokens[2]))"]
        for token in messy {
            #expect(tokens.wallID(token) != nil, "should resolve \(token)")
        }
        #expect(room.walls.count == 4)
    }
}

@Suite("Review payload decoding")
struct ReviewDecodingTests {
    @Test("A clean reply decodes")
    func cleanReply() throws {
        let json = """
        {"summary":"Fine.","geometry_issues":[],"laser_tasks":[
          {"priority":1,"kind":"wall_length","element_tokens":["w-1234abcd"],
           "instruction":"Measure it.","rationale":"Biggest gain.","expected_m":4.37}],
         "cross_room_issues":[],"inventory_items":[]}
        """
        let payload = try ReviewPayloadDecoder.decode(json)
        #expect(payload.summary == "Fine.")
        #expect(payload.laserTasks.count == 1)
        #expect(payload.laserTasks[0].expectedMetres == 4.37)
        #expect(payload.geometryIssues.isEmpty)
    }

    @Test("A reply wrapped in a markdown fence or prose still decodes")
    func fencedReply() throws {
        let fenced = """
        Here is the review:
        ```json
        {"summary":"OK","geometry_issues":[],"laser_tasks":[],"cross_room_issues":[],"inventory_items":[]}
        ```
        Hope that helps.
        """
        let payload = try ReviewPayloadDecoder.decode(fenced)
        #expect(payload.summary == "OK")
        #expect(payload.isEmpty)
    }

    @Test("A null optional field decodes")
    func nullOptionals() throws {
        let json = """
        {"summary":"x","geometry_issues":[],"cross_room_issues":[],
         "laser_tasks":[{"priority":1,"kind":"diagonal","element_tokens":["w-a","w-b"],
          "instruction":"i","rationale":"r","expected_m":null}],
         "inventory_items":[{"category":"c","description":"d","brand_or_model":null,
          "approximate_count":2}]}
        """
        let payload = try ReviewPayloadDecoder.decode(json)
        #expect(payload.laserTasks[0].expectedMetres == nil)
        #expect(payload.inventoryItems[0].brandOrModel == nil)
        #expect(payload.inventoryItems[0].approximateCount == 2)
    }

    @Test("Malformed JSON raises a descriptive error")
    func malformed() throws {
        #expect(throws: OpenRouterError.self) {
            try ReviewPayloadDecoder.decode("not json at all")
        }
        // A task missing the fields that decide what to measure cannot be used.
        #expect(throws: OpenRouterError.self) {
            try ReviewPayloadDecoder.decode(#"{"laser_tasks":[{"priority":1}]}"#)
        }
        // An issue with no severity or detail is not actionable either.
        #expect(throws: OpenRouterError.self) {
            try ReviewPayloadDecoder.decode(#"{"geometry_issues":[{"kind":"missingDoor"}]}"#)
        }
    }

    @Test("An omitted empty array is treated as empty rather than failing")
    func omittedArraysTolerated() throws {
        // A model that leaves out an empty array has not really failed, and a paid retry
        // over it would be wasted.
        let payload = try ReviewPayloadDecoder.decode(#"{"summary":"Nothing wrong."}"#)
        #expect(payload.summary == "Nothing wrong.")
        #expect(payload.isEmpty)
    }

    @Test("App-side state is defaulted, since the model never sends it")
    func appStateDefaulted() throws {
        let json = #"""
        {"summary":"s","geometry_issues":[{"kind":"missingDoor","severity":"major",
          "detail":"d","element_tokens":["w-1"]}],"laser_tasks":[],
          "cross_room_issues":[],"inventory_items":[]}
        """#
        let payload = try ReviewPayloadDecoder.decode(json)
        let issue = payload.geometryIssues[0]
        #expect(issue.resolved == false)
        #expect(issue.dismissed == false)
        #expect(issue.kind == .missingDoor)
        // A fresh identifier is generated so the UI can track the row.
        #expect(payload.geometryIssues[0].id != UUID(uuid: UUID_NULL))
    }

    @Test("A payload round-trips through encode and decode")
    func roundTrip() throws {
        let original = ReviewPayload(
            summary: "Checked.",
            geometryIssues: [GeometryIssue(kind: .missedClosetOrAlcove, severity: .minor,
                                           detail: "Possible alcove.", elementTokens: ["w-1"])],
            laserTasks: [ProposedLaserTask(priority: 1, kind: "wall_length",
                                           elementTokens: ["w-1"], instruction: "go",
                                           rationale: "why", expectedMetres: 3.3)],
            crossRoomIssues: [CrossRoomIssue(kind: .doorwayMisalignment, severity: .major,
                                             detail: "Off by a bit.", roomTokens: ["r-1", "r-2"])],
            inventoryItems: [ProposedInventoryItem(category: "a", description: "b")]
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(ReviewPayload.self, from: data)
        #expect(decoded.summary == original.summary)
        #expect(decoded.geometryIssues.count == 1)
        #expect(decoded.laserTasks[0].expectedMetres == 3.3)
        #expect(decoded.crossRoomIssues[0].kind == .doorwayMisalignment)
        #expect(decoded.inventoryItems.count == 1)
    }
}
