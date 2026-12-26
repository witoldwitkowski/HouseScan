import XCTest

/// Presses the buttons, and checks that each one did what it says.
///
/// Every screen had a test that it opened. What nothing checked was the page you are left on
/// afterwards, and that is where "Delete room" went wrong.
@MainActor
class ButtonTestCase: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    // MARK: Helpers

    func launch(_ arguments: String...) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        return app
    }

    func picture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func see(_ element: XCUIElement, _ why: String, timeout: TimeInterval = 15) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), why)
    }

    func gone(_ element: XCUIElement, _ why: String) {
        XCTAssertTrue(element.waitForNonExistence(timeout: 10), why)
    }

    func button(_ app: XCUIApplication, containing s: String) -> XCUIElement {
        app.buttons.containing(NSPredicate(format: "label CONTAINS %@", s)).firstMatch
    }

    func floor(_ app: XCUIApplication, _ name: String = "First Floor") -> XCUIElement {
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", name + ", ")).firstMatch
    }

    func scrollTo(_ element: XCUIElement, in app: XCUIApplication, tries: Int = 10) {
        for _ in 0..<tries where !(element.exists && element.isHittable) {
            app.swipeUp(velocity: .slow)
        }
        see(element, "\(element) should be somewhere down the page", timeout: 2)
    }

    func back(_ app: XCUIApplication) { app.navigationBars.buttons.firstMatch.tap() }

    /// Keeps the captured room under the name it is offered. Typing one is tested elsewhere,
    /// and the keyboard there can leave XCTest waiting minutes for the app to go idle.
    func keep(_ name: String, in app: XCUIApplication) {
        see(app.staticTexts["Room captured"], "the scanner should hand over a room", timeout: 40)
        XCTAssertEqual(app.textFields.firstMatch.value as? String, name)
        app.buttons["Keep and finish"].tap()
        gone(app.staticTexts["Room captured"], "keeping closes the scanner")
    }

    /// One floor, open, with a Room 1 and a Room 2 on it.
    func floorWithTwoRooms() -> XCUIApplication {
        let app = launch("--fresh", "--confirmed", "--captured")
        keep("Room 1", in: app)
        see(floor(app), "the floor should be on the house screen")
        floor(app).tap()
        app.buttons["Scan a room into First Floor"].tap()
        keep("Room 2", in: app)
        see(button(app, containing: "Room 2"), "back on the floor, with both rooms listed")
        return app
    }

    func roomMenu(_ item: String, in app: XCUIApplication) {
        see(app.buttons["Room actions"], "a room has its menu")
        app.buttons["Room actions"].tap()
        see(app.buttons[item], "the menu should offer “\(item)”")
        app.buttons[item].tap()
    }
}

final class RoomButtonTests: ButtonTestCase {
    func testDeletingARoomLeavesYouOnItsFloor() {
        let app = floorWithTwoRooms()
        // From its figures, by way of 3D: the way that ended on a blank page.
        button(app, containing: "Room 2").tap()
        see(app.buttons["Dimensions and readings"], "a room opens in 3D")
        app.buttons["Dimensions and readings"].tap()
        roomMenu("Delete room", in: app)
        see(app.alerts["Delete Room 2?"], "it asks first")
        app.alerts.buttons["Cancel"].tap()
        see(app.navigationBars["Room 2"], "Cancel keeps the room")

        roomMenu("Delete room", in: app)
        app.alerts.buttons["Delete room"].tap()
        see(app.navigationBars["First Floor"], "and leaves you on the floor it was on")
        gone(button(app, containing: "Room 2"), "without the room")
        XCTAssertTrue(button(app, containing: "Room 1").exists, "and with the other one")
        picture("floor-after-delete")

        // Straight from 3D, and the last one, which leaves no floor worth showing.
        button(app, containing: "Room 1").tap()
        roomMenu("Delete room", in: app)
        see(app.alerts["Delete Room 1?"], "the 3D view has the same menu")
        app.alerts.buttons["Delete room"].tap()
        see(app.staticTexts["No rooms yet"], "an emptied house invites a scan")
    }

    func testARoomCanBeRenamedLinedUpAndScannedAgain() {
        let app = floorWithTwoRooms()
        button(app, containing: "Room 2").tap()
        roomMenu("Rename", in: app)
        see(app.alerts.textFields.firstMatch, "a name is asked for")
        app.alerts.textFields.firstMatch.typeText(" two")
        app.alerts.buttons["Rename"].tap()
        see(app.navigationBars["Room 2 two"], "and shown")

        roomMenu("Line up with other rooms", in: app)
        see(app.navigationBars["Line up"], "lining up opens")
        for turn in ["Quarter turn left", "Slightly left", "Slightly right", "Quarter turn right"] {
            app.buttons[turn].tap()
        }
        app.buttons["Cancel"].tap()
        gone(app.navigationBars["Line up"], "Cancel closes it")

        roomMenu("Scan again", in: app)
        see(app.staticTexts["Room captured"], "the scanner opens", timeout: 40)
        app.buttons["Keep and finish"].tap()
        see(app.navigationBars["Room 2 two"], "and the room keeps its name and its page")
    }

    func testMovingARoomGoesWithIt() {
        let app = floorWithTwoRooms()
        back(app)
        scrollTo(app.buttons["Add a floor"], in: app)
        app.buttons["Add a floor"].tap()
        app.buttons["Another name…"].tap()
        see(app.alerts.textFields.firstMatch, "any other name can be typed")
        app.alerts.textFields.firstMatch.typeText("Loft")
        app.alerts.buttons["Save"].tap()
        see(app.buttons["Scan a room into Loft"], "the floor is added")
        for _ in 0..<6 where !floor(app).isHittable { app.swipeDown() }
        floor(app).tap()
        button(app, containing: "Room 2").tap()
        roomMenu("Move to another floor", in: app)
        see(app.buttons["Loft"], "the other floors are offered")
        app.buttons["Loft"].tap()
        see(app.navigationBars["Loft"], "you follow the room")
        see(button(app, containing: "Room 2"), "and it is there")
    }

    func testAReadingCanBeRetakenAndRemoved() {
        let app = launch("--fresh", "--confirmed", "--room", "Great Room")
        see(app.navigationBars["Great Room"], "the room opens", timeout: 30)
        let heading = app.staticTexts["Tap a reading to take it again. Touch and hold to remove it."]
        scrollTo(heading, in: app, tries: 14)
        let readings = app.buttons.matching(NSPredicate(format: "label CONTAINS 'wall' AND label CONTAINS ' m ('"))
        let count = readings.count
        let last = readings.element(boundBy: count - 1)
        let label = last.label
        last.press(forDuration: 1.2)
        see(app.buttons["Remove reading"], "touch and hold offers to remove it")
        sleep(1)
        app.buttons["Remove reading"].tap()
        gone(app.buttons[label], "and it goes from the list, not only from the data")
        for _ in 0..<14 where !app.staticTexts["Still to measure"].isHittable {
            app.swipeDown(velocity: .fast)
        }
        let again = button(app, containing: "Measure: ")
        see(again, "it is asked for again")
        again.tap()
        see(app.buttons["Type the reading instead"], "and can be taken again")
        app.buttons["Cancel"].tap()
        gone(app.buttons["Type the reading instead"], "or not")
    }
}

final class HouseButtonTests: ButtonTestCase {
    func testAFloorCanBeRenamedFoldedAndDeleted() {
        let app = floorWithTwoRooms()
        app.buttons["Floor actions"].tap()
        app.buttons["Rename floor"].tap()
        see(app.alerts.textFields.firstMatch, "a name is asked for")
        app.alerts.textFields.firstMatch.typeText(" B")
        app.alerts.buttons["Save"].tap()
        see(app.navigationBars["First Floor B"], "the page takes the new name")

        app.buttons["Plan"].tap()
        see(app.buttons["Show dimensions"], "the plan opens")
        app.buttons["Show dimensions"].tap()
        XCTAssertTrue(app.buttons["Fit"].isEnabled, "having gone in, there is a way out")
        app.buttons["Fit"].tap()
        see(app.buttons["Show dimensions"], "and it goes back")

        app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Rooms'")).firstMatch.tap()
        gone(button(app, containing: "Room 2"), "the list folds away")
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Rooms'")).firstMatch.tap()
        see(button(app, containing: "Room 2"), "and back")

        app.buttons["Floor actions"].tap()
        app.buttons["Delete floor"].tap()
        see(app.alerts["Delete First Floor B?"], "it asks first")
        app.alerts.buttons["Cancel"].tap()
        see(app.navigationBars["First Floor B"], "Cancel keeps it")
        app.buttons["Floor actions"].tap()
        app.buttons["Delete floor"].tap()
        app.alerts.buttons["Delete floor"].tap()
        see(app.staticTexts["No rooms yet"], "and it goes, back to the house")
    }

    func testScanningFromASampleFloorDoesNotStrandYou() {
        let app = launch("--fresh", "--confirmed")
        see(app.staticTexts["This is a sample house"], "the sample opens", timeout: 30)
        for _ in 0..<6 where !(floor(app).exists && floor(app).isHittable) {
            app.swipeUp(velocity: .slow)
        }
        floor(app).tap()
        see(app.buttons["Scan a room into First Floor"], "the floor offers a scan")
        app.buttons["Scan a room into First Floor"].tap()
        see(app.buttons["Cancel"], "the scanner opens")
        app.buttons["Cancel"].tap()
        see(app.staticTexts["No rooms yet"], "and closing it leaves a house of your own")
    }

    // MARK: The house

    func testTheWholeHouseOpensIn3D() {
        let app = launch("--fresh", "--confirmed")
        see(app.staticTexts["This is a sample house"], "the sample opens", timeout: 30)
        let whole = app.staticTexts["See the whole house in 3D"]
        scrollTo(whole, in: app)
        whole.tap()
        see(app.navigationBars["3D model"], "it opens")
        gone(app.staticTexts["Building the model"], "and is built")
        sleep(1)
        picture("whole-house-furnished")
        app.descendants(matching: .any)["Furniture"].firstMatch.tap()
        sleep(1)
        picture("whole-house-bare")
    }

    func testHousesCanBeRenamedSwitchedAndNamed() {
        let app = launch("--fresh", "--confirmed")
        see(app.buttons["Houses"], "the index is reachable", timeout: 30)
        app.buttons["Houses"].tap()
        app.buttons["New house"].firstMatch.tap()
        app.alerts.textFields.firstMatch.typeText("Abandoned")
        app.alerts.buttons["Cancel"].tap()
        app.buttons["New house"].firstMatch.tap()
        app.alerts.textFields.firstMatch.typeText("Button One")
        app.alerts.buttons["Create"].tap()
        see(app.navigationBars["Button One"], "without the name given up on")

        app.buttons["Houses"].tap()
        app.buttons["Rename this house"].tap()
        app.alerts.textFields.firstMatch.typeText(" B")
        app.alerts.buttons["Rename"].tap()
        see(button(app, containing: "Button One B"), "the list takes the new name")
        app.buttons["New house"].firstMatch.tap()
        app.alerts.textFields.firstMatch.typeText("Button Two")
        app.alerts.buttons["Create"].tap()
        see(app.navigationBars["Button Two"], "a second house opens")

        app.buttons["Houses"].tap()
        button(app, containing: "Button One B").tap()
        see(app.navigationBars["Button One B"], "tapping a house opens it")

        app.buttons["Houses"].tap()
        for name in ["Button One B", "Button Two"] {
            let row = button(app, containing: name)
            row.swipeLeft()
            app.buttons["Delete"].firstMatch.tap()
            see(app.alerts.firstMatch, "it asks first")
            app.alerts.buttons["Cancel"].tap()
            see(row, "Cancel keeps \(name)")
            row.swipeLeft()
            app.buttons["Delete"].firstMatch.tap()
            app.alerts.buttons["Delete"].tap()
            gone(row, "\(name) goes")
        }
        app.buttons["Done"].tap()
        gone(app.navigationBars["Houses"], "Done closes the list")
    }

    func testAWaitingRoomCanBeDiscarded() {
        var app = launch("--fresh", "--confirmed", "--captured")
        see(app.staticTexts["Room captured"], "a room is captured", timeout: 40)
        app.terminate()
        app = launch("--confirmed")
        see(app.staticTexts["A scanned room is waiting"], "it is offered back")
        app.buttons["Discard"].tap()
        see(app.alerts["Discard this room?"], "it asks first")
        app.alerts.buttons["Discard room"].tap()
        gone(app.staticTexts["A scanned room is waiting"], "and it goes")
    }
}

final class TabButtonTests: ButtonTestCase {
    func testEveryExportOpensTheShareSheet() {
        let app = launch("--fresh", "--confirmed", "--tab", "export")
        for name in ["Floor plans", "Room inventory", "3D model", "Sweet Home 3D", "Plan drawings"] {
            let row = button(app, containing: name)
            see(row, "\(name) is offered", timeout: 30)
            scrollTo(row, in: app)
            XCTAssertTrue(row.isEnabled)
            row.tap()
            let sheet = app.otherElements["ActivityListView"].firstMatch
            see(sheet, "\(name) should open the share sheet", timeout: 40)
            let close = app.buttons["header.closeButton"].firstMatch
            see(close, "with a way to close it")
            // Its own process, so XCTest does not wait for it to finish arriving.
            sleep(2)
            close.tap()
            gone(sheet, "and it closes")
        }
    }

    func testTheAccuracyButtons() {
        let app = launch("--fresh", "--confirmed", "--tab", "accuracy")
        see(app.segmentedControls.firstMatch, "the lists can be switched", timeout: 30)
        let scopes = app.segmentedControls.firstMatch.buttons
        for i in 0..<scopes.count {
            scopes.element(boundBy: i).tap()
            XCTAssertTrue(scopes.element(boundBy: i).isSelected)
        }
        app.buttons["What the ± means"].tap()
        see(app.buttons["Done"], "help opens")
        app.buttons["Done"].tap()
        gone(app.buttons["Done"], "and closes")

        button(app, containing: "wall").tap()
        see(app.staticTexts["What limits it"], "a wall opens")
        let take = app.buttons.matching(NSPredicate(
            format: "label IN {'Measure this wall', 'Take it again'}")).firstMatch
        scrollTo(take, in: app)
        take.tap()
        see(app.buttons["How to measure"], "measuring opens")
        app.buttons["How to measure"].tap()
        see(app.buttons["Done"], "with its help")
        app.buttons["Done"].tap()
        app.buttons["Type the reading instead"].tap()
        app.textFields.firstMatch.tap()
        app.textFields.firstMatch.typeText("4 m")
        app.buttons["Save"].tap()
        let remove = app.buttons["Remove this reading"]
        scrollTo(remove, in: app)
        remove.tap()
        gone(remove, "a reading can be taken back")
        see(app.buttons["Measure this wall"], "and the wall asks for one again")
    }

    func testTheSettingsStick() {
        let app = launch("--fresh", "--confirmed", "--settings")
        see(app.navigationBars["Settings"], "settings open", timeout: 30)
        for name in ["Photograph the walls", "Name rooms from photographs"] {
            let toggle = app.switches[name].firstMatch
            scrollTo(toggle, in: app)
            let before = toggle.value as? String
            toggle.switches.firstMatch.tap()
            let changed = NSPredicate(format: "value != %@", before ?? "")
            wait(for: [expectation(for: changed, evaluatedWith: toggle)], timeout: 5)
        }
        let add = app.buttons["Add key"]
        scrollTo(add, in: app)
        add.tap()
        see(app.secureTextFields.firstMatch, "a key is asked for")
        XCTAssertFalse(app.buttons["Save key"].isEnabled, "nothing to save yet")
        app.buttons["Cancel"].tap()
        gone(app.secureTextFields.firstMatch, "Cancel puts it away")
        app.buttons["Done"].tap()
        gone(app.navigationBars["Settings"], "Done closes settings")
    }

    func testPhotographsOpenAndClose() {
        let app = launch("--fresh", "--confirmed", "--captured")
        keep("Room 1", in: app)
        floor(app).tap()
        button(app, containing: "Room 1").tap()
        app.buttons["Dimensions and readings"].tap()
        let first = button(app, containing: "Photograph 1 of")
        scrollTo(first, in: app)
        first.tap()
        see(app.navigationBars["Photographs"], "a photograph opens")
        app.buttons["Done"].tap()
        gone(app.navigationBars["Photographs"], "and closes")
        let link = app.staticTexts["See this room in 3D"]
        for _ in 0..<4 where !link.isHittable { app.swipeDown(velocity: .slow) }
        link.tap()
        XCTAssertTrue(app.buttons["Dimensions and readings"].waitForNonExistence(timeout: 5),
                      "no way round in a circle")
    }
}
