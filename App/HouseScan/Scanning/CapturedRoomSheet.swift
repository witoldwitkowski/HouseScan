import SwiftUI
import HouseScanCore

#if canImport(RoomPlan)
/// What the scanner found, before it is kept.
///
/// Shown every time rather than only when something looks wrong, because the moment to
/// notice a room came out with three walls is while you are still standing in it.
struct CapturedRoomSheet: View {
    @Bindable var controller: ScanController
    let keep: (String) -> Void
    let again: () -> Void
    let finish: () -> Void

    @State private var name = ""
    @FocusState private var naming: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.section) {
                    if let snapshot = controller.pending {
                        TextField("Room name", text: $name)
                            .font(Theme.Face.title)
                            .focused($naming)
                            .submitLabel(.done)
                            .textInputAutocapitalization(.words)

                        Rectangle().fill(Theme.ruleStrong)
                            .frame(height: Theme.Weight.rule)

                        tally(for: snapshot)

                        if snapshot.walls.count < 3 {
                            // Said here rather than after the fact: a three-walled room will
                            // solve, but its area and its tolerances will both be wrong, and
                            // rescanning costs a minute now against a return visit later.
                            Text("Only \(snapshot.walls.count) walls were found. A room "
                                 + "usually needs four. Scanning it again from further back "
                                 + "often picks up the rest.")
                                .font(Theme.Face.note)
                                .foregroundStyle(Theme.needsWork)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(Theme.Space.section)
            }
            .background(Theme.paper.ignoresSafeArea())
            .navigationTitle("Room captured")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Discard", role: .destructive) {
                        controller.pending = nil
                        again()
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: Theme.Space.snug) {
                    Button("Keep and scan another") {
                        keep(trimmed)
                        again()
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.measured)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)

                    Button("Keep and finish") {
                        keep(trimmed)
                        finish()
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
                }
                .padding(Theme.Space.section)
            }
            .task {
                if let snapshot = controller.pending, name.isEmpty {
                    name = controller.suggestedName(
                        for: snapshot, existing: controller.added.count
                    )
                }
            }
        }
        .tint(Theme.measured)
    }

    private var trimmed: String {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? "Room \(controller.added.count + 1)" : value
    }

    private func tally(for snapshot: RawRoomSnapshot) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.row) {
            row("Walls", snapshot.walls.count)
            row("Doors", snapshot.doors.count)
            row("Windows", snapshot.windows.count)
            row("Openings", snapshot.openings.count)
        }
    }

    private func row(_ label: String, _ count: Int) -> some View {
        HStack {
            Text(label).font(Theme.Face.row)
            Spacer()
            Text("\(count)").font(Theme.Face.figure)
                .foregroundStyle(count == 0 ? .secondary : .primary)
        }
    }
}
#endif
