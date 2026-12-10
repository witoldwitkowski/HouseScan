import Foundation
import Testing
@testable import HouseScanCore

@Suite("Reading what a vision model says about a room")
struct InventoryResponseTests {
    private let mapper = InventoryResponseMapper()

    private func json(
        name: String = "Kitchen", alternatives: String = "[]",
        confidence: String = "high", furniture: String = "[]",
        hint: String = "null"
    ) -> String {
        """
        {"room":{"name":"\(name)","alternatives":\(alternatives),
        "confidence":"\(confidence)","basis":"range and sink visible"},
        "furniture":\(furniture),"level_hint":\(hint)}
        """
    }

    @Test("A well-formed reply maps straight through")
    func happyPath() throws {
        let result = try mapper.result(from: json())
        #expect(result.room.name == "Kitchen")
        #expect(result.room.confidence == .high)
        #expect(result.room.basis == "range and sink visible")
        #expect(result.levelHint == nil)
    }

    @Test("JSON wrapped in a markdown fence or in prose is still read")
    func unwrapsJSON() throws {
        let fenced = "Here you go:\n```json\n\(json())\n```\nHope that helps."
        #expect(try mapper.result(from: fenced).room.name == "Kitchen")
    }

    @Test("A reply with no JSON in it is refused rather than guessed at")
    func refusesProse() {
        #expect(throws: InventoryResponseMapper.MappingError.self) {
            try mapper.result(from: "I can't tell what room this is, sorry.")
        }
    }

    @Test("A name must be a name")
    func tidiesNames() throws {
        // Models add quotation marks and full stops, and those would be carried into the
        // plan, the title block and every export exactly as written.
        #expect(try mapper.result(from: json(name: "\\\"Kitchen\\\".")).room.name == "Kitchen")

        // A sentence is not a room name. Rejecting it leaves the user's own default in
        // place, which is better than a label no drawing could carry.
        let sentence = "This appears to be a kitchen with modern appliances throughout"
        #expect(throws: InventoryResponseMapper.MappingError.self) {
            try mapper.result(from: json(name: sentence))
        }
    }

    @Test("An alternative that repeats the name is dropped")
    func dedupesAlternatives() throws {
        let result = try mapper.result(
            from: json(alternatives: #"["kitchen","Galley Kitchen","Scullery","Pantry"]"#)
        )
        // "kitchen" differs only in case, and at most two alternatives are kept.
        #expect(result.room.alternatives == ["Galley Kitchen", "Scullery"])
    }

    @Test("An unknown category is filed under other, not thrown away")
    func keepsUnknownCategories() throws {
        let furniture = #"[{"category":"chaise_longue","label":"Chaise longue","count":1,"confidence":"medium"}]"#
        let result = try mapper.result(from: json(furniture: furniture))
        #expect(result.furniture.count == 1)
        #expect(result.furniture[0].category == "other")
        #expect(result.furniture[0].label == "Chaise longue")
    }

    @Test("A count of zero means one, because the item was listed at all")
    func clampsCounts() throws {
        let furniture = #"[{"category":"chair","label":"Dining chair","count":0,"confidence":"low"},"#
            + #"{"category":"sofa","label":"Sofa","count":"2","confidence":"high"}]"#
        let result = try mapper.result(from: json(furniture: furniture))
        #expect(result.furniture[0].count == 1)
        #expect(result.furniture[1].count == 2)
    }

    @Test("An item with no label is dropped, since the label is what a person reads")
    func dropsUnlabelled() throws {
        let furniture = #"[{"category":"chair","label":"  ","count":1,"confidence":"high"}]"#
        #expect(try mapper.result(from: json(furniture: furniture)).furniture.isEmpty)
    }

    @Test("An unknown or missing confidence is treated as low, never as high")
    func defaultsConfidenceDown() throws {
        #expect(try mapper.result(from: json(confidence: "very sure")).room.confidence == .low)
    }

    @Test("A low-confidence name is offered but does not fill the field in")
    func lowConfidenceDoesNotPrefill() {
        #expect(InventoryConfidence.low.worthPrefilling == false)
        #expect(InventoryConfidence.medium.worthPrefilling)
        #expect(InventoryConfidence.high.worthPrefilling)
    }

    @Test("A level hint of unknown is no hint at all")
    func dropsUnknownLevelHint() throws {
        let unknown = #"{"kind":"unknown","confidence":"low"}"#
        #expect(try mapper.result(from: json(hint: unknown)).levelHint == nil)

        let basement = #"{"kind":"basement","confidence":"high"}"#
        let result = try mapper.result(from: json(hint: basement))
        #expect(result.levelHint?.kind == .basement)
        #expect(result.levelHint?.kind.suggestedName == "Basement")
    }

    @Test("A level hint is ignored when the model could not even name the room")
    func dropsLevelHintWhenRoomIsUnrecognised() throws {
        // Measured against the live model: a featureless grey image produced
        // {"name":"Room","confidence":"low"} together with {"kind":"upper","confidence":
        // "high"}. Renaming a level touches every drawing in the set, so a hint that
        // arrives alongside "I cannot tell what this room is" is worth nothing.
        let confidentHint = #"{"kind":"upper","confidence":"high"}"#
        let unsure = try mapper.result(from: json(confidence: "low", hint: confidentHint))
        #expect(unsure.levelHint == nil)

        let sure = try mapper.result(from: json(confidence: "high", hint: confidentHint))
        #expect(sure.levelHint?.kind == .upper)
    }
}
