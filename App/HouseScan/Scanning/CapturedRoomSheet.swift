import SwiftUI
import HouseScanCore

#if canImport(RoomPlan)
/// What the scanner found, before it is kept.
///
/// Shown every time rather than only when something looks wrong, because the moment to
/// notice a room came out with three walls is while you are still standing in it.
///
/// A suggested name is offered here, never applied behind the user's back. The field is
/// pre-filled only when the model was reasonably sure; a low-confidence guess is shown as
/// something to tap, because a wrong name already in the box invites being kept.
struct CapturedRoomSheet: View {
    @Bindable var controller: ScanController
    let levelName: String
    @Binding var renameLevel: Bool
    let consent: PhotoNamingConsent
    let consentExplanation: String
    let decide: (PhotoNamingConsent) -> Void
    let keep: (String) -> Void
    let again: () -> Void
    let finish: () -> Void

    @State private var name = ""
    @State private var prefilled = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.section) {
                    if let snapshot = controller.pending {
                        TextField("Room name", text: $name)
                            .font(Theme.Face.title)
                            .submitLabel(.done)
                            .textInputAutocapitalization(.words)

                        Rectangle().fill(Theme.ruleStrong).frame(height: Theme.Weight.rule)

                        suggestionSection

                        tally(for: snapshot)

                        if snapshot.walls.count < 3 {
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
            .safeAreaInset(edge: .bottom) { actions }
            .task(id: controller.pending?.identifier) { setInitialName() }
            .task(id: controller.suggestion?.room.name) { applySuggestion() }
        }
        .tint(Theme.measured)
    }

    // MARK: The suggestion

    @ViewBuilder
    private var suggestionSection: some View {
        if consent == .notAsked, !controller.pendingPhotos.isEmpty {
            // Asked here rather than as an alert during the scan: in context, beside the
            // room it would name, and without a second modal over this one — which is what
            // stopped this sheet appearing at all.
            VStack(alignment: .leading, spacing: Theme.Space.row) {
                Text("Name this room from its photographs?")
                    .font(Theme.Face.section)
                Text(consentExplanation)
                    .font(Theme.Face.note)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Theme.Space.row) {
                    Button("Send photographs") { decide(.allowed) }
                        .buttonStyle(.bordered)
                        .tint(Theme.measured)
                    Button("Not now") { decide(.declined) }
                        .buttonStyle(.borderless)
                }
            }
        } else if controller.suggesting {
            HStack(spacing: Theme.Space.snug) {
                ProgressView()
                Text("Looking at the photographs…")
                    .font(Theme.Face.note).foregroundStyle(.secondary)
            }
        } else if let suggestion = controller.suggestion {
            VStack(alignment: .leading, spacing: Theme.Space.row) {
                if !suggestion.room.basis.isEmpty {
                    // What it went on, so a wrong name is obviously wrong rather than just
                    // unexplained. "range and sink visible" is checkable; a bare name is not.
                    Text(suggestion.room.basis)
                        .font(Theme.Face.note).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !suggestion.room.alternatives.isEmpty {
                    HStack(spacing: Theme.Space.snug) {
                        ForEach(suggestion.room.alternatives, id: \.self) { alternative in
                            Button(alternative) { name = alternative }
                                .font(Theme.Face.caption)
                                .buttonStyle(.bordered)
                        }
                    }
                }
                if !suggestion.furniture.isEmpty {
                    SectionHead("Seen in the room")
                    ForEach(suggestion.furniture) { item in
                        HStack {
                            Text(item.label).font(Theme.Face.row)
                            if item.count > 1 {
                                Text("×\(item.count)")
                                    .font(Theme.Face.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if item.confidence == .low {
                                Text("unsure")
                                    .font(Theme.Face.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if let hint = suggestion.levelHint, hint.kind.suggestedName != levelName {
                    Toggle(isOn: $renameLevel) {
                        Text("Also rename this level to \(hint.kind.suggestedName)")
                            .font(Theme.Face.note)
                    }
                    .tint(Theme.measured)
                }
            }
        } else if let note = controller.suggestionNote {
            // Why there is no suggestion, rather than an empty space that looks broken.
            Text(note)
                .font(Theme.Face.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var actions: some View {
        VStack(spacing: Theme.Space.snug) {
            Button("Keep and scan another") { keep(trimmed); again() }
                .buttonStyle(.glassProminent)
                .tint(Theme.measured)
                .controlSize(.large)
                .frame(maxWidth: .infinity)

            Button("Keep and finish") { keep(trimmed); finish() }
                .buttonStyle(.glass)
                .controlSize(.large)
                .frame(maxWidth: .infinity)
        }
        .padding(Theme.Space.section)
    }

    // MARK: Naming

    private var trimmed: String {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? "Room \(controller.added.count + 1)" : value
    }

    private func setInitialName() {
        guard let snapshot = controller.pending, name.isEmpty else { return }
        name = controller.suggestedName(for: snapshot, existing: controller.added.count)
        prefilled = false
    }

    /// Replaces the scanner's own guess with the model's, once and only once.
    ///
    /// Only when the model was reasonably sure, and never over something the user has
    /// already typed: a suggestion arriving a second late must not take the keyboard's work
    /// away from under them.
    private func applySuggestion() {
        guard !prefilled,
              let suggestion = controller.suggestion,
              suggestion.room.confidence.worthPrefilling,
              let snapshot = controller.pending
        else { return }
        let untouched = controller.suggestedName(
            for: snapshot, existing: controller.added.count
        )
        guard name == untouched || name.isEmpty else { return }
        name = suggestion.room.name
        prefilled = true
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
