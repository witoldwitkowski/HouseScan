import SwiftUI
import HouseScanCore

/// The app's four places.
///
/// A tab bar rather than a stack of pushes, because these are four standing questions a
/// person returns to while walking around a house — what is the house, how good is it, what
/// have I spent, and what do I take away — not four steps in a sequence.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: Destination = Self.initialDestination
    @State private var showingSettings = false

    enum Destination: Hashable { case house, accuracy, review, export }

    /// Lets a screenshot run or a UI test open straight onto a tab.
    private static var initialDestination: Destination {
        switch LaunchOptions.current.tab {
        case .house: .house
        case .accuracy: .accuracy
        case .review: .review
        case .export: .export
        }
    }

    var body: some View {
        TabView(selection: $selection) {
            Tab("House", systemImage: "house", value: Destination.house) {
                HouseView(showingSettings: $showingSettings)
            }
            Tab("Accuracy", systemImage: "scope", value: Destination.accuracy) {
                AccuracyView()
            }
            Tab("Review", systemImage: "checkmark.seal", value: Destination.review) {
                ReviewView()
            }
            Tab("Export", systemImage: "square.and.arrow.up", value: Destination.export) {
                ExportView()
            }
        }
        .tint(Theme.measured)
        .sheet(isPresented: $showingSettings) { SettingsView() }
        .task {
            if LaunchOptions.current.openSettings { showingSettings = true }
        }
        .sheet(isPresented: .init(
            get: { !model.project.referenceEdgeConfirmed && !model.project.levels.isEmpty },
            set: { _ in }
        )) {
            ReferenceEdgeSheet()
        }
    }
}
