import XCTest

/// Whole journeys, start to finish, the way a person surveying a house makes them.
///
/// `--captured` stands in for the camera: each visit to the scanner hands over a fixture
/// room with synthetic photographs, so everything either side of RoomPlan is the real thing.
@MainActor
final class WalkthroughTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func launch(_ arguments: String...) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        return app
    }

    private func picture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func see(_ element: XCUIElement, _ why: String, timeout: TimeInterval = 15) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), why)
    }

    private func text(_ app: XCUIApplication, containing s: String) -> XCUIElement {
        app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", s)).firstMatch
    }

    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication, tries: Int = 8) {
        for _ in 0..<tries where !(element.exists && element.isHittable) {
            app.swipeUp(velocity: .slow)
        }
    }

    /// How many clearly different colours fill the middle of the screen.
    private static func colours(in app: XCUIApplication) -> Int {
        guard let image = XCUIScreen.main.screenshot().image.cgImage else { return 0 }
        let side = 60
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let middle = CGRect(x: image.width / 5, y: image.height * 3 / 10,
                            width: image.width * 3 / 5, height: image.height * 4 / 10)
        guard let cropped = image.cropping(to: middle), let context = CGContext(
            data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return 0 }
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: side, height: side))
        return Set(stride(from: 0, to: pixels.count, by: 4).map {
            Int(pixels[$0] / 24) << 16 | Int(pixels[$0 + 1] / 24) << 8 | Int(pixels[$0 + 2] / 24)
        }).count
    }

    /// A house with one kept room, back on the house screen.
    private func houseWithOneRoom(named name: String = "Den") -> XCUIApplication {
        let app = launch("--fresh", "--confirmed", "--captured")
        see(app.staticTexts["Room captured"], "the scanner should hand over a room", timeout: 40)
        let field = app.textFields.firstMatch
        field.tap()
        field.press(forDuration: 1.0)
        if app.menuItems["Select All"].waitForExistence(timeout: 2) {
            app.menuItems["Select All"].tap()
        }
        field.typeText(name + "\n")
        app.buttons["Keep and finish"].tap()
        XCTAssertTrue(app.staticTexts["Room captured"].waitForNonExistence(timeout: 10))
        see(floor(app), "its floor should be pictured on the house screen")
        return app
    }

    private func floor(_ app: XCUIApplication, _ name: String = "First Floor") -> XCUIElement {
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", name + ", ")).firstMatch
    }

    /// Floor, then room, which opens in 3D.
    private func openRoom(_ name: String, in app: XCUIApplication) {
        floor(app).tap()
        let row = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        see(row, "the floor should list its rooms")
        row.tap()
        see(app.buttons["Dimensions and readings"], "the room opens in 3D, with a way to its figures")
    }

    func testARealRoomCanBeMeasuredRenamedAndDeleted() {
        let app = houseWithOneRoom()
        picture("house-after-first-room")
        // The short way to what needs doing: unfold the list, tap the room.
        let measure = app.staticTexts["What to measure"]
        scrollTo(measure, in: app)
        XCTAssertFalse(app.staticTexts["Den"].exists, "the list stays folded until asked for")
        measure.tap()
        see(app.staticTexts["Den"], "unfolded, it names the room")
        picture("what-to-measure")
        app.staticTexts["Den"].tap()

        // The point of the app, and unreachable for any real room before.
        see(app.staticTexts["Still to measure"], "a scanned room must be given readings to take")
        picture("room-with-readings-to-take")
        app.buttons.containing(NSPredicate(format: "label CONTAINS 'inside corner'")).firstMatch.tap()
        app.buttons["Type the reading instead"].tap()
        let field = app.textFields.firstMatch
        see(field, "a reading can be typed")
        field.tap()
        field.typeText("banana")
        see(text(app, containing: "does not read as a length"), "nonsense must be explained")
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6) + "7.9 m")
        picture("typing-a-reading")
        app.buttons["Save"].tap()
        see(app.staticTexts["Readings"], "a taken reading must stay visible, to be corrected")

        app.buttons["Room actions"].tap()
        app.buttons["Rename"].tap()
        let name = app.alerts.textFields.firstMatch
        see(name, "rename should ask for a name")
        name.typeText(" two")
        app.alerts.buttons["Rename"].tap()
        see(app.navigationBars["Den two"], "the new name should be shown")

        app.buttons["Room actions"].tap()
        app.buttons["Delete room"].tap()
        see(text(app, containing: "cannot be undone"), "deleting must ask first")
        app.buttons["Delete room"].firstMatch.tap()
        see(app.staticTexts["No rooms yet"], "an emptied house should invite a scan again")
    }

    func testPhotographsAreShownOnTheWallsAndCanBeTurnedOff() {
        let app = houseWithOneRoom()
        openRoom("Den", in: app)
        let coverage = app.buttons.containing(
            NSPredicate(format: "label BEGINSWITH 'Photographs cover'")).firstMatch
        see(coverage, "the 3D view should say how much was photographed", timeout: 40)
        sleep(1)
        picture("3d-with-photographs")
        // The 3D view once drew an empty page for months with every test green, because the
        // only thing asserted was that no error appeared. So look at it.
        XCTAssertGreaterThan(Self.colours(in: app), 12, "the room should actually be drawn")
        let toggle = app.descendants(matching: .any)["Photographs on walls"].firstMatch
        toggle.tap()
        XCTAssertTrue(coverage.waitForNonExistence(timeout: 5))
        sleep(1)
        picture("3d-without-photographs")
        toggle.tap()
        see(coverage, "and back on")
        coverage.tap()
        see(app.navigationBars["Photograph coverage"], "coverage should be broken down")
        picture("photograph-coverage")
    }

    func testARoomFinishedButNeverKeptSurvivesTheAppDying() {
        var app = launch("--fresh", "--confirmed", "--captured")
        see(app.staticTexts["Room captured"], "a room is captured", timeout: 40)
        app.terminate()

        app = launch("--confirmed")
        see(app.staticTexts["A scanned room is waiting"], "it must be offered back")
        picture("draft-offered-back")
        app.buttons["Review room"].tap()
        see(app.staticTexts["Room captured"], "and open where it was left")
        app.buttons["Keep and finish"].tap()
        see(floor(app), "and be kept")
        XCTAssertFalse(app.staticTexts["A scanned room is waiting"].exists)
    }

    func testASecondVisitIsSetApartAndCanBeLinedUp() {
        let app = houseWithOneRoom()
        sleep(3)
        picture("house-with-a-floor")
        floor(app).tap()
        let scan = app.buttons["Scan a room into First Floor"]
        see(scan, "a floor offers to scan the next room into itself")
        scan.tap()
        see(app.staticTexts["Room captured"], "the second visit captures a room", timeout: 40)
        app.buttons["Keep and finish"].tap()

        let lineUp = app.buttons["Line it up"]
        see(scan, "back at the floor")
        app.navigationBars.buttons.firstMatch.tap()
        scrollTo(lineUp, in: app)
        picture("second-visit-not-lined-up")
        lineUp.tap()
        // Only once a match is showing does the menu say "Choose" and not "Join".
        see(app.buttons["Choose a doorway"], "it opens already joined at its best guess")
        picture("line-up-before")
        app.buttons["Choose a doorway"].tap()
        app.buttons.containing(NSPredicate(format: "label CONTAINS '→'")).firstMatch.tap()
        sleep(1)
        picture("line-up-after")
        app.buttons["Done"].tap()
        XCTAssertTrue(lineUp.waitForNonExistence(timeout: 10), "settled rooms stop asking")
    }

    func testAHouseCanHaveMoreThanOneLevel() {
        let app = houseWithOneRoom()
        let add = app.buttons["Add a floor"]
        scrollTo(add, in: app)
        add.tap()
        see(app.buttons["Second Floor"], "the usual storeys should be offered")
        app.buttons["Second Floor"].tap()
        let scan = app.buttons["Scan a room into Second Floor"]
        scrollTo(scan, in: app)
        see(scan, "the new level must accept rooms")
        picture("two-levels")
        scan.tap()
        see(app.navigationBars["Scan Second Floor"], "and scan into itself, not the first")
    }

    func testAwkwardHouseNamesAndDeletingTheOpenHouse() {
        var app = launch("--fresh", "--confirmed")
        see(app.buttons["Houses"], "the index is reachable", timeout: 30)
        app.buttons["Houses"].tap()
        app.buttons["New house"].firstMatch.tap()
        let field = app.textFields.firstMatch
        see(field, "a name is asked for")
        field.typeText("12/14 Elm")
        app.buttons["Create"].tap()
        see(app.staticTexts["No rooms yet"], "it opens empty")
        app.terminate()

        // A slash used to file the house where nothing would ever find it.
        app = launch("--confirmed")
        see(app.staticTexts["12/14 Elm"], "it must still be there next time", timeout: 30)
        app.buttons["Houses"].tap()
        let row = app.buttons.containing(NSPredicate(format: "label CONTAINS '12/14 Elm'")).firstMatch
        see(row, "and be in the index")
        row.swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        see(text(app, containing: "cannot be undone"), "deleting must ask first")
        app.buttons["Delete"].firstMatch.tap()
        see(app.staticTexts["Sample House"], "deleting the last house falls back to the sample")
    }

    func testDiscardingACapturedRoomAsksFirst() {
        let app = launch("--fresh", "--confirmed", "--captured")
        see(app.staticTexts["Room captured"], "a room is captured", timeout: 40)
        app.navigationBars["Room captured"].buttons["Discard"].tap()
        see(app.staticTexts["Discard this room?"], "one stray tap must not lose a room")
    }

    /// The first minute with the app: the tour, then a house of one's own.
    func testTheTourLeadsIntoAnEmptyHouse() {
        let app = launch("--fresh", "--confirmed", "--tour")
        see(text(app, containing: "walking through it"), "the tour opens first", timeout: 40)
        XCTAssertFalse(app.tabBars.firstMatch.exists, "and has the screen to itself")
        for page in 1...3 {
            app.buttons["Continue"].tap()
            see(app.descendants(matching: .any)["Page \(page + 1) of 4"], "page \(page + 1)")
            picture("tour-\(page + 1)")
        }
        see(text(app, containing: "12-foot wall"), "the last page shows what a laser is worth")
        app.buttons["Start my house"].tap()
        see(app.staticTexts["No rooms yet"], "and it ends in a house of your own")
        XCTAssertTrue(app.buttons["Scan a room"].firstMatch.exists)
    }

    func testTheTourCanBeSkippedAndSeenAgain() {
        let app = launch("--fresh", "--confirmed", "--tour")
        see(app.buttons["Skip"], "the tour can be skipped", timeout: 40)
        app.buttons["Skip"].tap()
        see(app.staticTexts["This is a sample house"], "straight to the sample")
        app.buttons["Settings"].tap()
        see(app.staticTexts["How to use HouseScan"], "help is the first thing in Settings")
        app.staticTexts["How to use HouseScan"].tap()
        see(app.staticTexts["Taking a laser reading"], "every article is listed")
        app.staticTexts["Taking a laser reading"].tap()
        see(text(app, containing: "Hold the meter flat"), "an article opens")
        picture("help-laser")
        app.navigationBars.buttons.firstMatch.tap()
        see(app.staticTexts["Which file to send"], "back to the list of articles")
        app.navigationBars.buttons.firstMatch.tap()
        see(app.buttons["Show the tour again"], "and back to Settings")
        picture("settings")
        app.buttons["Show the tour again"].tap()
        see(text(app, containing: "walking through it"), "the tour plays again")
    }

    /// The checklist follows the house, explains only the next step, and can be put away.
    func testGettingStartedFollowsTheHouse() {
        let app = houseWithOneRoom()
        scrollTo(app.buttons["Choose a wall"], in: app)
        see(app.staticTexts["Getting started"], "a new house has its checklist")
        XCTAssertTrue(app.staticTexts["1 of 4"].exists, "scanning the room ticked the first step")
        picture("checklist")
        app.buttons["Choose a wall"].tap()
        see(app.navigationBars["Den"], "the laser step opens the room to measure")
        picture("room-to-measure")
        app.navigationBars.buttons.firstMatch.tap()
        see(app.buttons["I don’t have one"], "back to the list")
        app.buttons["I don’t have one"].tap()
        see(app.staticTexts["2 of 4"], "no meter is a fine answer")
        app.buttons["Hide getting started"].tap()
        XCTAssertTrue(app.staticTexts["Getting started"].waitForNonExistence(timeout: 5))
    }
}
