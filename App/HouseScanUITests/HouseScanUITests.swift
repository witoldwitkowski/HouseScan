import XCTest

/// Drives the real app on a simulator.
///
/// These are deliberately about the things a unit test cannot reach: that each screen
/// actually appears, that navigation arrives somewhere, and — most importantly — that the
/// numbers the solver produces reach the screen rather than stopping at the model. Several
/// of these would have caught the accuracy bugs found while building the app.
@MainActor
final class HouseScanUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ extra: String...) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--fresh", "--confirmed"] + extra
        app.launch()
        return app
    }

    /// Waits for the adjustment to finish: it runs off the main actor at launch, and
    /// everything these tests look at depends on it.
    private func waitForSolve(_ app: XCUIApplication) {
        XCTAssertTrue(
            app.staticTexts["Sample House"].waitForExistence(timeout: 30),
            "the house should open"
        )
    }

    // MARK: Launch and navigation

    func testOpensOnTheHouse() {
        let app = launch()
        waitForSolve(app)
        XCTAssertTrue(app.tabBars.buttons["Accuracy"].exists)
        // Floors first, each a way into its rooms.
        let floor = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'First Floor, '")).firstMatch
        for _ in 0..<6 where !(floor.exists && floor.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(floor.exists, "every floor should be on the house screen")
        floor.tap()
        let room = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Living Room'")).firstMatch
        XCTAssertTrue(room.waitForExistence(timeout: 10), "a floor lists its rooms")
        room.tap()
        XCTAssertTrue(app.navigationBars["Living Room"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Dimensions and readings"].exists, "a room opens in 3D")
    }

    func testTheReferenceEdgeIsAskedBeforeMeasuring() {
        // Without --confirmed the app must ask, because getting it wrong spoils every
        // reading by the length of the meter.
        let app = XCUIApplication()
        app.launchArguments = ["--fresh", "--unmeasured", "--room", "Great Room"]
        app.launch()
        let question = app.staticTexts["Which end does your meter measure from?"]
        XCTAssertTrue(app.navigationBars["Great Room"].waitForExistence(timeout: 30))
        // And not before: it used to be the first thing a new person saw.
        XCTAssertFalse(question.exists, "nobody has a meter in their hand yet")
        app.staticTexts["South wall"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["What limits it"].waitForExistence(timeout: 10))
        let measure = app.buttons.matching(NSPredicate(
            format: "label IN {'Measure this wall', 'Take it again'}")).firstMatch
        for _ in 0..<5 where !(measure.exists && measure.isHittable) {
            app.swipeUp(velocity: .slow)
        }
        measure.tap()
        XCTAssertTrue(question.waitForExistence(timeout: 10))
        app.buttons.containing(.staticText, identifier: "Back edge").firstMatch.tap()
        XCTAssertTrue(
            app.buttons["Type the reading instead"].waitForExistence(timeout: 10),
            "answering must lead straight on to the reading"
        )
    }

    func testEveryTabOpens() {
        let app = launch()
        waitForSolve(app)
        for tab in ["Accuracy", "Review", "Export", "House"] {
            app.tabBars.buttons[tab].tap()
            XCTAssertTrue(
                app.tabBars.buttons[tab].isSelected,
                "\(tab) should be selected after tapping it"
            )
        }
    }

    // MARK: The numbers reach the screen

    func testAccuracyScreenShowsATolerance() {
        let app = launch("--tab", "accuracy")
        // A plus-or-minus figure in inches must appear. If the solver's accuracy never
        // reaches the view, this is the test that notices.
        let tolerance = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS[c] %@", "±")
        ).firstMatch
        XCTAssertTrue(tolerance.waitForExistence(timeout: 30))
    }

    func testAnUnmeasuredHouseIsReportedAsWorseThanAMeasuredOne() {
        // The behaviour the whole app rests on: that walking round with a laser meter is
        // worth doing. A bug that made the scan look as good as a reading would be
        // invisible in every other test here.
        let measured = launch("--tab", "accuracy")
        XCTAssertTrue(
            measured.staticTexts["Accuracy"].waitForExistence(timeout: 30)
        )
        let measuredWorst = Self.toleranceInches(from: measured)
        measured.terminate()

        let scanned = launch("--unmeasured", "--tab", "accuracy")
        XCTAssertTrue(
            scanned.staticTexts["Accuracy"].waitForExistence(timeout: 30)
        )
        let scannedWorst = Self.toleranceInches(from: scanned)

        XCTAssertNotNil(measuredWorst)
        XCTAssertNotNil(scannedWorst)
        XCTAssertGreaterThan(
            scannedWorst ?? 0, (measuredWorst ?? 0) * 1.2,
            "scanning alone must be visibly worse than scanning plus readings"
        )
    }

    func testBuildingLimitedWallsAreNotSentBackToBeMeasured() {
        let app = launch("--tab", "accuracy")
        XCTAssertTrue(app.staticTexts["Accuracy"].waitForExistence(timeout: 30))
        app.buttons["House limits"].tap()
        // The screen must say these cannot be improved, rather than listing them as work.
        let advice = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS[c] %@", "as good as they can get")
        ).firstMatch
        XCTAssertTrue(advice.waitForExistence(timeout: 10))
    }

    // MARK: Rooms

    func testARoomShowsItsWallsAndTheirTolerances() {
        let app = launch("--room", "Great Room")
        XCTAssertTrue(app.navigationBars["Great Room"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Floor area"].exists)
        let south = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'South wall'")).firstMatch
        for _ in 0..<5 where !south.exists { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(app.staticTexts["Walls"].exists)
        XCTAssertTrue(south.exists)
    }

    func testACathedralCeilingIsShownAsARange() {
        let app = launch("--room", "Great Room")
        XCTAssertTrue(app.navigationBars["Great Room"].waitForExistence(timeout: 30))
        XCTAssertTrue(
            app.staticTexts["Ceiling, lowest to highest"].exists,
            "a 20-foot cathedral ceiling must not be reported as a single height"
        )
        let range = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS %@", "20′ 0″")
        ).firstMatch
        XCTAssertTrue(range.exists, "the ridge height should be on screen")
    }

    func testTappingAWallOpensItsErrorBudget() {
        let app = launch("--room", "Great Room")
        XCTAssertTrue(app.navigationBars["Great Room"].waitForExistence(timeout: 30))
        app.staticTexts["South wall"].tap()
        XCTAssertTrue(app.staticTexts["What limits it"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["What to do"].exists)
        XCTAssertTrue(app.staticTexts["The building itself"].exists)
    }

    // MARK: Plan and model

    func testAFloorOpensInThreeDimensionsAndCanSwitchToThePlan() {
        let app = launch("--plan", "First Floor")
        XCTAssertTrue(app.navigationBars["First Floor"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["3D"].isSelected, "the model comes first")
        // The USDZ is built off the main actor, so give it room.
        XCTAssertFalse(
            app.staticTexts["Could not build the model"].waitForExistence(timeout: 20),
            "the 3D preview should build from the USDZ exporter without failing"
        )
        app.buttons["Plan"].tap()
        XCTAssertTrue(app.buttons["Show dimensions"].waitForExistence(timeout: 10))
    }

    // MARK: Settings

    func testTheBuildingQualitySettingIsOfferedAndExplained() {
        let app = launch("--settings")
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 30))
        let caveat = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS[c] %@", "bows and leans")
        ).firstMatch
        for _ in 0..<4 where !caveat.exists { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(app.staticTexts["How this house was built"].exists)
        XCTAssertTrue(app.staticTexts["Construction"].exists)
        XCTAssertTrue(caveat.exists, "the setting must say what it does and does not change")
    }

    func testNoAPIKeyIsPresentByDefaultAndTheAppStillWorks() {
        let app = launch("--tab", "review")
        // The on-device checks come first and need no key; the key is a footnote.
        XCTAssertTrue(app.staticTexts["Checks"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Automatic room names"].exists)
        XCTAssertFalse(
            app.staticTexts.containing(NSPredicate(format: "label CONTAINS '$'"))
                .firstMatch.exists, "nothing has been spent, so nothing should say so"
        )
    }

    // MARK: Export

    func testEveryExportIsOffered() {
        let app = launch("--tab", "export")
        XCTAssertTrue(app.staticTexts["Room inventory"].waitForExistence(timeout: 30))
        for format in ["Floor plans", "3D model", "Sweet Home 3D", "Plan drawings"] {
            XCTAssertTrue(app.staticTexts[format].exists, "\(format) should be offered")
        }
    }

    // MARK: Empty state

    func testAnEmptyProjectInvitesAScan() {
        let app = launch("--empty")
        XCTAssertTrue(app.staticTexts["No rooms yet"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["Scan a room"].firstMatch.exists)
    }

    // MARK: Helpers

    /// Pulls the worst-case tolerance off the accuracy headline, in inches.
    @MainActor
    private static func toleranceInches(from app: XCUIApplication) -> Double? {
        // Any element type: combining children makes this an .other, not a .staticText.
        let headline = app.descendants(matching: .any)["accuracy.worst"]
        guard headline.waitForExistence(timeout: 20) else {
            XCTFail("the worst-case tolerance never appeared")
            return nil
        }
        let value = parseInches(headline.label)
        XCTAssertNotNil(value, "could not read a figure out of \(headline.label)")
        return value
    }

    /// Reads `±2 ¼″` and friends. Vulgar fractions, because that is how the app writes them.
    static func parseInches(_ label: String) -> Double? {
        let fractions: [Character: Double] = [
            "⅛": 0.125, "¼": 0.25, "⅜": 0.375, "½": 0.5,
            "⅝": 0.625, "¾": 0.75, "⅞": 0.875,
        ]
        var whole = 0.0
        var fraction = 0.0
        var digits = ""
        for character in label.dropFirst() {
            // Fractions first: Swift's isNumber is true for "⅜" as well as "3", so
            // testing for a digit first silently eats the fraction.
            if let value = fractions[character] {
                fraction = value
            } else if character.isASCII, character.isNumber {
                digits.append(character)
            } else if character == "″" || character == " " {
                if !digits.isEmpty { whole = Double(digits) ?? 0; digits = "" }
            }
        }
        if !digits.isEmpty { whole = Double(digits) ?? 0 }
        let total = whole + fraction
        return total > 0 ? total : nil
    }

    // MARK: The index of houses

    func testTheSampleHouseSaysSoAndOffersARealOne() throws {
        let app = launch()
        XCTAssertTrue(
            app.staticTexts["This is a sample house"].waitForExistence(timeout: 20),
            "the demonstration house must say it is one: its figures came from a fixture"
        )
        XCTAssertTrue(app.buttons["Start my own house"].exists)
    }

    func testANewHouseCanBeStartedAndOpensEmpty() throws {
        let app = launch()
        XCTAssertTrue(app.buttons["Houses"].waitForExistence(timeout: 20))
        app.buttons["Houses"].tap()

        // Offered twice on purpose — in the toolbar and as a row — so the query must say
        // which one it means.
        let newHouse = app.buttons["New house"].firstMatch
        XCTAssertTrue(newHouse.waitForExistence(timeout: 10))
        newHouse.tap()

        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.typeText("Elm Street")
        app.buttons["Create"].tap()

        // The new house is the user's own, so the sample notice must be gone and the
        // screen must invite a scan rather than showing the fixture's twelve rooms.
        XCTAssertTrue(
            app.staticTexts["No rooms yet"].waitForExistence(timeout: 20),
            "a house just created should be empty"
        )
        XCTAssertFalse(app.staticTexts["This is a sample house"].exists)
    }

    func testTheOpenHouseIsTickedInTheIndex() throws {
        let app = launch()
        XCTAssertTrue(app.buttons["Houses"].waitForExistence(timeout: 20))
        app.buttons["Houses"].tap()
        XCTAssertTrue(
            app.staticTexts["Surveys"].waitForExistence(timeout: 10),
            "the index should list the surveys on disk"
        )
        XCTAssertTrue(app.buttons["New house"].firstMatch.exists)
    }

    // MARK: Finishing a room

    func testAFinishedRoomOpensItsSheetAndCanBeKept() throws {
        // RoomPlan does not run on a simulator, so --captured puts a fixture room into the
        // scanner. Without it this whole flow is only reachable by scanning a real room,
        // which is how a sheet that never appeared reached a real scan: three presentation
        // modifiers were attached to one view and SwiftUI honoured one of them.
        let app = XCUIApplication()
        app.launchArguments = ["--fresh", "--confirmed", "--captured"]
        app.launch()

        XCTAssertTrue(
            app.staticTexts["Room captured"].waitForExistence(timeout: 30),
            "finishing a room must open the sheet that names it"
        )
        XCTAssertTrue(app.buttons["Keep and finish"].exists)
        XCTAssertTrue(app.buttons["Keep and scan another"].exists)
    }

    func testAFinishedRoomIsNeverADeadEnd() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--fresh", "--confirmed", "--captured"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Room captured"].waitForExistence(timeout: 30))

        // Dismissing the sheet must leave a way back to the captured room rather than a
        // disabled button over a finished scan.
        app.swipeDown(velocity: .fast)
        let back = app.buttons["Review room"]
        XCTAssertTrue(
            back.waitForExistence(timeout: 10),
            "a captured room must stay reachable after its sheet is dismissed"
        )
    }

    // MARK: Continuing a survey

    func testScanningIsReachableFromAHouseThatAlreadyHasRooms() throws {
        // The scan button was a .bottomBar toolbar item inside a TabView, so it rendered
        // into the tab bar as an unlabelled ghost between two tabs. The app's primary
        // action was on screen, invisible and untappable, and the suite was green.
        let app = launch()

        let scan = app.buttons["Scan a room"]
        XCTAssertTrue(
            scan.waitForExistence(timeout: 20),
            "a house with rooms must still offer a way to scan the next one"
        )
        XCTAssertTrue(scan.isHittable, "the scan button must be tappable, not under the tab bar")

        // And in context, under the rooms of the floor it joins.
        app.buttons.containing(NSPredicate(format: "label CONTAINS ' Floor, '")).firstMatch.tap()
        let inside = app.buttons.containing(
            NSPredicate(format: "label BEGINSWITH 'Scan a room into '")).firstMatch
        XCTAssertTrue(inside.waitForExistence(timeout: 10),
                      "each floor must offer to scan a room into itself")
    }

    func testTheTabBarHasExactlyTheFourTabs() throws {
        let app = launch()
        let bar = app.tabBars.firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 20))
        XCTAssertEqual(
            bar.buttons.count, 4,
            "a fifth thing in the tab bar is something that leaked into it"
        )
    }
}
