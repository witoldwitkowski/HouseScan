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
    /// Offered in the field, and used if it is left blank.
    let defaultName: String
    /// This scan takes the place of a room already in the house.
    let replacing: Bool
    /// False where there is no scanner to go back to, as with a recovered room on a phone
    /// without LiDAR.
    let canScanMore: Bool
    @Binding var renameLevel: Bool
    let consent: PhotoNamingConsent
    let consentExplanation: String
    let decide: (PhotoNamingConsent) -> Void
    let keep: (String) async -> Void
    let discard: () -> Void
    let photograph: () -> Void
    let again: () -> Void
    let finish: () -> Void

    @State private var name = ""
    @State private var prefilled = false
    @State private var confirmingDiscard = false
    @State private var isKeeping = false
    /// Settled when the room arrives, so it does not change under the user as they keep it.
    @State private var offered = ""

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

                        // A room that came out wrong is obvious drawn, and easy to miss in
                        // a list of counts.
                        RoomSketch(room: CanonicalMapper().room(from: snapshot, name: ""))
                            .frame(height: 150)
                            .clipShape(.rect(cornerRadius: Theme.Radius.card))

                        suggestionSection

                        tally(for: snapshot)

                        photographSection

                        if replacing {
                            Explanation("Replaces the earlier scan of this room, and any "
                                        + "readings taken against it.")
                        }

                        if let note = controller.captureNote {
                            Explanation(note, tone: .attention)
                        }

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
                    Button("Discard", role: .destructive) { confirmingDiscard = true }
                }
            }
            .safeAreaInset(edge: .bottom) { actions }
            .confirmationDialog(
                "Discard this room?", isPresented: $confirmingDiscard,
                titleVisibility: .visible
            ) {
                Button(canScanMore ? "Discard and scan it again" : "Discard",
                       role: .destructive) {
                    discard()
                    again()
                }
                Button("Keep it", role: .cancel) {}
            } message: {
                Text("The scan and its photographs are deleted.")
            }
            .task(id: controller.pending?.identifier) { setInitialName() }
            .task(id: controller.suggestion?.room.name) { applySuggestion() }
        }
        .tint(Theme.measured)
    }

    // MARK: Photographs

    /// Said now, because this is the last moment anything can be done about it.
    @ViewBuilder
    private var photographSection: some View {
        if let coverage = controller.coverage, !controller.pendingShots.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Space.row) {
                HStack {
                    Text("Photographed").font(Theme.Face.row)
                    Spacer()
                    Text(coverage.fraction, format: .percent.precision(.fractionLength(0)))
                        .font(Theme.Face.figure).dimensionFigures()
                        .foregroundStyle(coverage.fraction < 0.7 ? Theme.needsWork : .primary)
                }
                .accessibilityElement(children: .combine)
                if coverage.fraction < 0.95 {
                    Explanation(gaps(in: coverage))
                    if controller.canPhotographMore {
                        Button("Photograph the gaps", systemImage: "camera", action: photograph)
                            .buttonStyle(.bordered)
                            .tint(Theme.measured)
                    }
                }
            }
        }
    }

    private func gaps(in coverage: PhotoCoverage) -> String {
        let missing = coverage.missing
        guard let worst = missing.first else {
            return "Small gaps are left. They show as hatching in the 3D model."
        }
        let rest = missing.count - 1
        return "Mostly missing: \(worst.lowercasedFirst)"
            + (rest == 0 ? "" : rest == 1 ? " and one other surface" : " and \(rest) other surfaces")
            + ". Gaps show as hatching in the 3D model."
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
            if canScanMore || LaunchOptions.current.simulateCapture {
                Button("Keep and scan another") { keep(then: again) }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.measured)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
            }

            Button("Keep and finish") { keep(then: finish) }
                .buttonStyle(.glass)
                .controlSize(.large)
                .frame(maxWidth: .infinity)
        }
        .padding(Theme.Space.section)
        .disabled(isKeeping)
    }

    private func keep(then next: @escaping () -> Void) {
        guard !isKeeping else { return }
        isKeeping = true
        Task {
            await keep(trimmed)
            next()
            isKeeping = false
        }
    }

    // MARK: Naming

    private var trimmed: String {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? offered : value
    }

    private func setInitialName() {
        guard controller.pending != nil, name.isEmpty else { return }
        offered = defaultName
        name = defaultName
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
              controller.pending != nil,
              // A room being scanned again already has the name its owner gave it.
              !replacing
        else { return }
        guard name == offered || name.isEmpty else { return }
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

private extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
#endif
