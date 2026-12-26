import Foundation
import HouseScanCore

/// Arguments that open the app on a particular screen.
///
/// Used by the screenshot runs and the UI tests. They can only arrive through
/// `xcrun simctl launch` or `XCUIApplication.launchArguments`, never from a user, a URL or a
/// file, so there is nothing here that a stranger could trigger.
struct LaunchOptions: Sendable {
    var tab: Tab = .house
    var roomName: String?
    var openSettings = false
    var openHouses = false
    /// Opens the scanner straight onto a captured room, built from a fixture.
    ///
    /// RoomPlan does not run on a simulator, so without this the whole captured-room flow
    /// — the sheet, the naming, the consent — can only be exercised by hand on a phone.
    /// Two faults in that screen reached a real scan because of it.
    var simulateCapture = false
    var openPlanForLevel: String?
    var confirmReferenceEdge = false
    var stripMeasurements = false
    var emptyProject = false
    /// Ignores anything already saved, so a screenshot or a test starts from a known house.
    var fresh = false
    var construction: ConstructionErrorModel?

    /// Shows the tour, or the scan tips, whether or not they have been seen.
    var tour = false
    var scanTips = false
    /// Anything else on the command line means a test or a screenshot is driving, and wants
    /// the screen it asked for and not an introduction.
    var suppressesGuides = false

    enum Tab: String { case house, accuracy, review, export }

    static let current = LaunchOptions(ProcessInfo.processInfo.arguments)

    init() {}

    init(_ arguments: [String]) {
        func value(after flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag),
                  index + 1 < arguments.count,
                  !arguments[index + 1].hasPrefix("--")
            else { return nil }
            return arguments[index + 1]
        }

        tour = arguments.contains("--tour")
        scanTips = arguments.contains("--scan-tips")
        suppressesGuides = arguments.dropFirst().contains { $0.hasPrefix("--") }
        tab = value(after: "--tab").flatMap(Tab.init(rawValue:)) ?? .house
        roomName = value(after: "--room")
        openPlanForLevel = value(after: "--plan")
        openSettings = arguments.contains("--settings")
        openHouses = arguments.contains("--houses")
        simulateCapture = arguments.contains("--captured")
        confirmReferenceEdge = arguments.contains("--confirmed")
        stripMeasurements = arguments.contains("--unmeasured")
        emptyProject = arguments.contains("--empty")
        fresh = arguments.contains("--fresh")
        construction = value(after: "--construction").flatMap { name in
            ConstructionErrorModel.allPresets
                .first { $0.name.lowercased().hasPrefix(name.lowercased()) }?.model
        }
    }

    var isDriven: Bool {
        tab != .house || roomName != nil || openSettings || openPlanForLevel != nil
    }
}
