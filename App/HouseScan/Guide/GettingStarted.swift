import SwiftUI
import HouseScanCore

/// The first survey, as four steps that tick themselves off.
///
/// Worked out from the house, not from what has been tapped, so it is right however someone
/// got here. Only the next step is written out: all four took so much of the screen that the
/// room just scanned was pushed off the bottom of it.
struct GettingStarted: View {
    @Environment(AppModel.self) private var model
    @AppStorage(Seen.shared) private var hasShared = false
    @AppStorage(Seen.noLaser) private var noLaser = false
    @AppStorage(Seen.gettingStartedHidden) private var hidden = false

    /// Whether there is anything left to start. Asked by the screen that shows this, which
    /// has to know before the view exists, so it takes what it needs instead of reading the
    /// environment.
    static func isNeeded(for house: Project, hasShared: Bool, noLaser: Bool) -> Bool {
        guard !house.isSample else { return false }
        return !hasShared || house.allRooms.count < 2 || !(noLaser || hasReading(house))
    }

    private static func hasReading(_ house: Project) -> Bool {
        house.allRooms.contains { $0.measurements.contains(where: \.isUsable) }
    }

    let scan: () -> Void
    let measure: (RoomID) -> Void
    let share: () -> Void

    private struct Step: Identifiable {
        let title: String, text: String, action: String
        let done: Bool
        let perform: () -> Void
        var id: String { title }
    }

    private var steps: [Step] {
        let rooms = model.display.allRooms
        let measured = Self.hasReading(model.display)
        let next = rooms.first { $0.measurements.contains { $0.status == .pending } }
        return [
            Step(title: "Scan your first room", text: "Pick an easy one, with four walls and "
                 + "good light.", action: "Scan a room", done: !rooms.isEmpty, perform: scan),
            Step(title: "Check a wall with your laser meter",
                 text: "One reading shows how much closer it gets. Open the room and tap a wall.",
                 action: "Choose a wall", done: measured || noLaser,
                 perform: { if let next { measure(next.id) } }),
            Step(title: "Scan the room next door",
                 text: "HouseScan finds where you left off, so the two rooms join up.",
                 action: "Scan the next room", done: rooms.count > 1, perform: scan),
            Step(title: "Share your floor plan", text: "Send a PDF, a 3D model or a room list.",
                 action: "See what you can share", done: hasShared, perform: share),
        ]
    }

    var body: some View {
        let steps = self.steps
        let current = steps.first { !$0.done }
        VStack(alignment: .leading, spacing: Theme.Space.row) {
            HStack(alignment: .firstTextBaseline) {
                Text("Getting started").font(.headline)
                Spacer()
                Text("\(steps.filter(\.done).count) of \(steps.count)")
                    .font(Theme.Face.note).foregroundStyle(.secondary).dimensionFigures()
                Button("Hide getting started", systemImage: "xmark") { hidden = true }
                    .labelStyle(.iconOnly)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 32, alignment: .trailing)
                    .contentShape(.rect)
            }
            HStack(spacing: Theme.Space.tight) {
                ForEach(steps) { step in
                    Capsule().fill(step.done ? Theme.onTarget : Theme.ink.opacity(0.15))
                }
            }
            .frame(height: 5)
            .accessibilityHidden(true)

            if let current {
                VStack(alignment: .leading, spacing: Theme.Space.tight) {
                    Text(current.title).font(.callout.weight(.semibold))
                    Text(current.text).font(.subheadline).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Theme.Space.section) { buttons(current) }
                    VStack(alignment: .leading) { buttons(current) }
                }
            }
        }
        .padding(Theme.Space.section)
        .background(Theme.sheet, in: .rect(cornerRadius: Theme.Radius.card))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.card).stroke(Theme.rule)
        }
        // More than one button in a list row: without this a tap anywhere fires them all.
        .buttonStyle(.borderless)
        .tint(Theme.measured)
        .animation(.snappy, value: steps.filter(\.done).count)
    }

    @ViewBuilder
    private func buttons(_ step: Step) -> some View {
        Button(step.action, action: step.perform).buttonStyle(.borderedProminent)
        if step.title.contains("laser") {
            Button("I don’t have one") { noLaser = true }
        }
    }
}
