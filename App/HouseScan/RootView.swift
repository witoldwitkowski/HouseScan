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
        // In place of the tabs, not over them: a presentation would have to compete with the
        // sheets and covers the screens underneath raise for themselves.
        if model.isShowingTour {
            WelcomeTour().transition(.opacity)
        } else {
            tabs.transition(.opacity)
        }
    }

    private var tabs: some View {
        TabView(selection: $selection) {
            Tab("House", systemImage: "house", value: Destination.house) {
                HouseView(showingSettings: $showingSettings) { selection = .export }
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
        .safeAreaInset(edge: .top, spacing: 0) {
            if let failure = model.saveFailure { SaveFailureBanner(reason: failure) }
        }
        .sheet(isPresented: $showingSettings) { SettingsView() }
        .task {
            if LaunchOptions.current.openSettings { showingSettings = true }
        }
    }
}

/// Stays until a save works. An alert would be dismissed and forgotten, and every room
/// scanned after it would be lost as well.
private struct SaveFailureBanner: View {
    @Environment(AppModel.self) private var model
    let reason: String

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.row) {
            VStack(alignment: .leading, spacing: 2) {
                Text("This survey is not being saved").font(Theme.Face.section)
                Text(reason).font(Theme.Face.note)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button("Try again") { model.save() }
                .buttonStyle(.bordered)
        }
        .foregroundStyle(.white)
        .tint(.white)
        .padding(Theme.Space.row)
        .background(Theme.needsWork)
        .accessibilityElement(children: .contain)
    }
}
