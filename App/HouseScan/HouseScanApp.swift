import SwiftUI
import HouseScanCore

/// The app's name, in one place. The target's `INFOPLIST_KEY_CFBundleDisplayName` in
/// `project.yml` is the same string, and nothing else in the app spells it out.
enum AppInfo {
    static let name = "HouseScan"
    static let tagline = "Know your house to the inch — and know how well you know it"
}

@main
struct HouseScanApp: App {
    @State private var launcher = Launcher()

    var body: some Scene {
        WindowGroup {
            Group {
                if let model = launcher.model {
                    RootView().environment(model)
                } else {
                    LaunchPlaceholder()
                }
            }
            .task { await launcher.start() }
        }
    }
}

/// Opens the most recent project, or starts a new one.
///
/// Reading from disk is the first thing that happens, so it is kept off the main actor and
/// behind a placeholder rather than blocking the first frame.
@MainActor
@Observable
final class Launcher {
    var model: AppModel?

    func start() async {
        guard model == nil else { return }
        let store = DocumentStore()

        // A demonstration house, so the app has something to show on a simulator and in
        // screenshots. On a device with no saved projects it is still the right first
        // screen: an empty app would teach the user nothing about what it does.
        var project: Project
        if let newest = store.existingPackages().first,
           let loaded = try? store.load(from: newest) {
            project = loaded
        } else if ProcessInfo.processInfo.arguments.contains("--empty") {
            project = Project(name: "My House", levels: [])
        } else {
            project = FixtureMeasurements.addMeasurements(
                to: FixtureBuilder.project(.captured),
                truth: FixtureBuilder.project(.truth)
            )
            project.name = "Test House"
        }

        // Screenshot and UI-test support. Never reached in ordinary use: these arguments
        // can only be supplied by `xcrun simctl launch` or an XCTest.
        if ProcessInfo.processInfo.arguments.contains("--confirmed") {
            project.referenceEdgeConfirmed = true
        }
        if let index = ProcessInfo.processInfo.arguments.firstIndex(of: "--construction"),
           index + 1 < ProcessInfo.processInfo.arguments.count {
            let name = ProcessInfo.processInfo.arguments[index + 1]
            if let preset = ConstructionErrorModel.allPresets
                .first(where: { $0.name.lowercased().hasPrefix(name.lowercased()) }) {
                project.settings.construction = preset.model
            }
        }

        if ProcessInfo.processInfo.arguments.contains("--unmeasured") {
            for l in project.levels.indices {
                for r in project.levels[l].rooms.indices {
                    project.levels[l].rooms[r].measurements.removeAll {
                        $0.status != .pending
                    }
                }
            }
        }

        let model = AppModel(project: project, store: store)
        self.model = model
        await model.solve()
    }
}

/// Shown for the instant before the project opens.
struct LaunchPlaceholder: View {
    var body: some View {
        VStack(spacing: Theme.Space.row) {
            Image(systemName: "ruler")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(Theme.measured)
            Text(AppInfo.name).font(.title2.weight(.semibold))
            ProgressView().padding(.top, Theme.Space.snug)
        }
    }
}
