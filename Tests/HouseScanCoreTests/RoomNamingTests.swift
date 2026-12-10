import Foundation
import Testing
@testable import HouseScanCore

@Suite("Naming a freshly scanned room")
struct RoomNamingTests {
    private func snapshot(label: String?) -> RawRoomSnapshot {
        RawRoomSnapshot(
            identifier: UUID(), walls: [], doors: [], windows: [], openings: [],
            floors: [], objects: [], story: 0, sectionLabel: label
        )
    }

    @Test("RoomPlan's own label is used when it has one")
    func usesTheLabel() {
        #expect(snapshot(label: "kitchen").suggestedRoomName(existing: 3) == "Kitchen")
    }

    @Test("A split section reads as words, not as an identifier")
    func tidiesUnderscores() {
        #expect(snapshot(label: "living_room").suggestedRoomName(existing: 0) == "Living Room")
    }

    @Test("Numbering falls back to the count when RoomPlan offers nothing")
    func fallsBackToNumbering() {
        #expect(snapshot(label: nil).suggestedRoomName(existing: 6) == "Room 7")
        #expect(snapshot(label: "").suggestedRoomName(existing: 0) == "Room 1")
        // Whitespace is not a name: a label of spaces must not produce a room called " ".
        #expect(snapshot(label: "   ").suggestedRoomName(existing: 1) == "Room 2")
    }

    @Test("camel case section labels become readable names")
    func camelCaseLabelsAreSplit() {
        // RoomPlan hands back "livingRoom", not "Living Room". A real scan put
        // "LivingRoom" at the top of the sheet.
        #expect(snapshot(label: "livingRoom").suggestedRoomName(existing: 0) == "Living Room")
        #expect(snapshot(label: "diningRoom").suggestedRoomName(existing: 0) == "Dining Room")
        #expect(snapshot(label: "kitchen").suggestedRoomName(existing: 0) == "Kitchen")
        #expect(snapshot(label: "bathroom").suggestedRoomName(existing: 0) == "Bathroom")
    }
}
