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

    /// What is on top of the tabs, if anything.
    private enum Modal: String, Identifiable { case referenceEdge, settings; var id: String { rawValue } }

    /// The reference edge outranks settings: it gates every measurement in the project, so
    /// it is not something to be dismissed by opening something else.
    private var modal: Binding<Modal?> {
        Binding(
            get: {
                if !model.project.referenceEdgeConfirmed, !model.project.levels.isEmpty {
                    return .referenceEdge
                }
                return showingSettings ? .settings : nil
            },
            // The reference edge sheet reports itself until it is answered, so a swipe
            // brings it straight back rather than leaving SwiftUI's state disagreeing
            // with the model's.
            set: { if $0 == nil { showingSettings = false } }
        )
    }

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
        // One presentation, with the precedence stated instead of left to SwiftUI. Two
        // sheet modifiers on one view is how the captured-room sheet came to be set up
        // correctly and never appear; here it would have been settings and the reference
        // edge, and the reference edge is the one that must win — nothing measured before
        // it is answered means anything.
        .sheet(item: modal) { modal in
            switch modal {
            case .referenceEdge: ReferenceEdgeSheet()
            case .settings: SettingsView()
            }
        }
        .task {
            if LaunchOptions.current.openSettings { showingSettings = true }
        }
    }
}
