import SwiftUI
import HouseScanCore

/// Everything the user can change, grouped by what it affects.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var apiKey: String = ""
    @State private var keyStatus: KeyStatus = .unknown
    @State private var showingKeyField = false
    @State private var checking = false
    @State private var keyCheck: String?

    enum KeyStatus { case unknown, present, absent }

    var body: some View {
        NavigationStack {
            Form {
                helpSection
                meterSection
                unitsSection
                buildingSection
                modelsSection
                aboutSection
            }
            // A Form, because these are settings and the system's own grouping is what
            // anyone expects here — but on the app's paper rather than the system grey,
            // so it belongs to the same book as everything else.
            .scrollContentBackground(.hidden)
            .background(Theme.paper.ignoresSafeArea())
            .tint(Theme.measured)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { refreshKeyStatus() }
        }
    }

    // MARK: Help

    private var helpSection: some View {
        Section("Help") {
            NavigationLink { HelpTopics() } label: {
                Label("How to use HouseScan", systemImage: "questionmark.circle")
            }
            Button("Show the tour again", systemImage: "play.circle") {
                dismiss()
                withAnimation { model.isShowingTour = true }
            }
        }
    }

    // MARK: Building

    /// The setting that most changes what the app tells you, and the one it cannot work out
    /// for itself. No instrument can tell a well-built wall from a badly built one.
    private var buildingSection: some View {
        Section {
            Picker("Construction", selection: constructionBinding) {
                ForEach(ConstructionErrorModel.allPresets, id: \.name) { preset in
                    Text(preset.name).tag(preset.model)
                }
            }
            if let detail = ConstructionErrorModel.allPresets
                .first(where: { $0.model == model.settings.construction })?.detail {
                Explanation(detail)
            }
            Explanation(
                model.settings.construction.describe(wallLength: Length.fromFeet(16))
            )
        } header: {
            Text("How this house was built")
        } footer: {
            Explanation(
                "Every wall bows and leans a little, and more so in an older house. This "
                + "changes how sure HouseScan says it is. It never changes a dimension."
            )
        }
    }

    private var constructionBinding: Binding<ConstructionErrorModel> {
        Binding(
            get: { model.settings.construction },
            set: { value in model.updateSettings { $0.construction = value } }
        )
    }

    // MARK: Meter

    private var meterSection: some View {
        Section {
            Picker("Measure from", selection: referenceEdgeBinding) {
                Text("Back of the meter").tag(ReferenceEdge.back)
                Text("Front of the meter").tag(ReferenceEdge.front)
            }
            FactRow("Meter body length",
                    DimensionFormatter.standard.prose(model.settings.meterBodyLength))
        } header: {
            Text("Laser meter")
        } footer: {
            Explanation(
                "Get this wrong and every reading is out by the whole length of the meter — "
                + DimensionFormatter.standard.prose(model.settings.meterBodyLength)
                + ". It is the largest single mistake you can make, and the easiest."
            )
        }
    }

    private var referenceEdgeBinding: Binding<ReferenceEdge> {
        Binding(
            get: { model.settings.referenceEdge },
            set: { value in model.updateSettings { $0.referenceEdge = value } }
        )
    }

    // MARK: Units

    private var unitsSection: some View {
        // There was a units picker here that nothing read. Every length is shown both ways.
        Section("Accuracy") {
            Picker("Accuracy target", selection: targetBinding) {
                Text("½ inch").tag(Length.fromInches(0.5))
                Text("1 inch").tag(Length.fromInches(1))
                Text("2 inches").tag(Length.fromInches(2))
            }
        }
    }

    /// Off unless explicitly allowed, so a project that was never asked stays offline.
    private var photoNamingBinding: Binding<Bool> {
        Binding(
            get: { model.settings.photoNaming.isAllowed },
            set: { allowed in
                model.updateSettings { $0.photoNaming = allowed ? .allowed : .declined }
            }
        )
    }

    private var surfacesBinding: Binding<Bool> {
        Binding(
            get: { model.settings.photographsSurfaces },
            set: { value in model.updateSettings { $0.photographsSurfaces = value } }
        )
    }

    private var targetBinding: Binding<Double> {
        Binding(
            get: { model.settings.accuracyTarget },
            set: { value in model.updateSettings { $0.accuracyTarget = value } }
        )
    }

    // MARK: Models and key

    // Two sections, so this needs to be a builder: a computed property returning
    // `some View` takes exactly one.
    @ViewBuilder
    private var modelsSection: some View {
        Section {
            Toggle("Photograph the walls", isOn: surfacesBinding)
                .tint(Theme.measured)
            Text("Takes up to 20 photographs during each scan and lays them on the walls and "
                 + "floor in 3D. It is approximate, and can be switched off there too. They "
                 + "stay on this device, in the house’s folder, and never affect a dimension.")
                .font(Theme.Face.caption)
                .foregroundStyle(.secondary)
            Toggle("Name rooms from photographs", isOn: photoNamingBinding)
                .tint(Theme.measured)
            Text("Sends a few photographs from each scan to "
                 + "\(model.settings.models.modelID(for: .inventory)) to suggest a room "
                 + "name and list what is in it. Photographs of the inside of your house "
                 + "leave the device only while this is on. Everything else in HouseScan "
                 + "works offline.")
                .font(Theme.Face.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("Photographs")
        }

        Section {
            HStack {
                Text("OpenRouter key")
                Spacer()
                switch keyStatus {
                case .present:
                    StatusChip(text: "stored", colour: Theme.onTarget)
                case .absent:
                    StatusChip(text: "not set", colour: Theme.needsWork)
                case .unknown:
                    ProgressView()
                }
            }
            if showingKeyField {
                SecureField("sk-or-…", text: $apiKey)
                    .textContentType(.password)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                HStack {
                    Button("Save key") { saveKey() }
                        .disabled(apiKey.isEmpty)
                    Spacer()
                    Button("Cancel") { showingKeyField = false; apiKey = "" }
                }
            } else {
                Button(keyStatus == .present ? "Replace key" : "Add key") {
                    showingKeyField = true
                }
                if keyStatus == .present {
                    // A key that is merely *stored* tells you nothing. The one time it
                    // matters is in a room with the phone held up, which is the worst
                    // moment to discover it was pasted wrong.
                    Button(checking ? "Checking…" : "Check key") { checkKey() }
                        .disabled(checking)
                    Button("Remove key", role: .destructive) {
                        try? Keychain.deleteAPIKey()
                        keyCheck = nil
                        refreshKeyStatus()
                    }
                }
            }

            if let keyCheck {
                Text(keyCheck)
                    .font(Theme.Face.note)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let budget = model.settings.budgetUSD {
                FactRow("Spending cap", String(format: "$%.2f", budget))
            }
            FactRow("Spent so far", String(format: "$%.4f", model.ledger.totalUSD))
        } header: {
            Text("Naming rooms")
        } footer: {
            Explanation(
                "Your key is kept in the device keychain and is never written into a "
                + "project, an export or a log. HouseScan works entirely offline without "
                + "one — it is only used to suggest room names."
            )
        }
    }

    private var aboutSection: some View {
        Section("About") {
            FactRow("Projects stored in",
                    model.store.isUsingCloud ? "iCloud Drive" : "On this device")
            FactRow("Rooms", "\(model.display.levels.reduce(0) { $0 + $1.rooms.count })")
            FactRow("Readings applied", "\(appliedReadings)")
        }
    }

    private var appliedReadings: Int {
        model.reports.reduce(0) { $0 + $1.appliedMeasurementIDs.count }
    }

    private func refreshKeyStatus() {
        keyStatus = (try? Keychain.apiKey()) != nil ? .present : .absent
    }

    private func saveKey() {
        try? Keychain.setAPIKey(apiKey)
        apiKey = ""
        showingKeyField = false
        keyCheck = nil
        refreshKeyStatus()
    }

    /// Asks OpenRouter for the model list: the cheapest call that proves the key works.
    private func checkKey() {
        checking = true
        keyCheck = nil
        Task {
            let client = OpenRouterClient { try? Keychain.apiKey() }
            do {
                let catalogue = try await client.listModels()
                keyCheck = "The key works. \(catalogue.models.count) models available."
            } catch {
                keyCheck = InventoryService.explain(error)
            }
            checking = false
        }
    }
}

/// Asked once, because getting it wrong spoils every reading by the length of the meter.
///
/// Fills the measuring sheet until it is answered; the reading follows straight on.
struct ReferenceEdgeQuestion: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.section) {
                Text("Which end does your meter measure from?")
                    .font(Theme.Face.title)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Theme.Space.section)

                // The diagram is a drawing, so it is given a drawing's sheet and ruled off
                // from the prose above and below it, the way a figure in a manual is.
                VStack(spacing: 0) {
                    Rectangle().fill(Theme.rule).frame(height: Theme.Weight.hairline)
                    MeterEdgeDiagram(edge: .back)
                        .frame(height: 104)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, Theme.Space.section)
                        .padding(.vertical, Theme.Space.section)
                        .background(Theme.vellum)
                    Rectangle().fill(Theme.rule).frame(height: Theme.Weight.hairline)
                }

                Explanation(
                    "Most measure from the back. If you are not sure, look for a small picture "
                    + "of the meter on its screen, with an arrow at one end. Getting this "
                    + "wrong makes every reading out by the length of the meter, about "
                    + DimensionFormatter.standard.prose(model.settings.meterBodyLength) + "."
                )
                .padding(.horizontal, Theme.Space.section)

                VStack(spacing: Theme.Space.row) {
                    Button { confirm(.back) } label: {
                        edgeOption("Back edge",
                                   "The usual setting. Press the back of the meter against "
                                   + "the wall.")
                    }
                    .buttonStyle(.glassProminent)

                    Button { confirm(.front) } label: {
                        edgeOption("Front edge", "Measures from the nose of the meter.")
                    }
                    .buttonStyle(.glass)
                }
                .padding(.horizontal, Theme.Space.section)
                .padding(.top, Theme.Space.snug)

                Explanation("You can change this later in Settings.")
                    .padding(.horizontal, Theme.Space.section)
            }
            .padding(.vertical, Theme.Space.row)
        }
        .background(Theme.paper.ignoresSafeArea())
        .tint(Theme.measured)
    }

    private func edgeOption(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.headline)
            Text(detail).font(Theme.Face.note).lineLimit(nil)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Theme.Space.snug)
        .padding(.horizontal, Theme.Space.tight)
    }

    private func confirm(_ edge: ReferenceEdge) {
        model.update { project in
            project.settings.referenceEdge = edge
            project.referenceEdgeConfirmed = true
        }
    }
}

/// The meter against a wall, with the edge it measures from marked.
///
/// A drawing rather than a paragraph, because this is a question about a physical object and
/// the wrong answer spoils every reading in the survey.
struct MeterEdgeDiagram: View {
    let edge: ReferenceEdge

    var body: some View {
        Canvas { context, size in
            let midY = size.height / 2
            // Inset so the captions above and below have room and never clip.
            let wallX: CGFloat = 34
            let bodyStart = wallX + 6
            let bodyWidth = min(size.width * 0.26, 110)
            let bodyHeight: CGFloat = 26

            // The wall the meter is pressed against.
            context.fill(
                Path(CGRect(x: wallX - 14, y: midY - 30, width: 14, height: 60)),
                with: .color(Color.secondary.opacity(0.35))
            )

            // The meter body.
            let body = CGRect(x: bodyStart, y: midY - bodyHeight / 2,
                              width: bodyWidth, height: bodyHeight)
            context.fill(
                Path(roundedRect: body, cornerRadius: 5),
                with: .color(Theme.ink.opacity(0.85))
            )

            // The beam, out to the far wall.
            var beam = Path()
            beam.move(to: CGPoint(x: body.maxX, y: midY))
            beam.addLine(to: CGPoint(x: size.width - 10, y: midY))
            context.stroke(
                beam, with: .color(Theme.needsWork),
                style: StrokeStyle(lineWidth: 2, dash: [5, 4])
            )

            // The edge that counts, marked where it actually is.
            let markX = edge == .back ? body.minX : body.maxX
            var mark = Path()
            mark.move(to: CGPoint(x: markX, y: midY - 22))
            mark.addLine(to: CGPoint(x: markX, y: midY + 22))
            context.stroke(mark, with: .color(Theme.measured),
                           style: StrokeStyle(lineWidth: 3, lineCap: .round))

            // Anchored to whichever side has room, so the caption never runs off the
            // edge of the drawing.
            let leading = edge == .back
            context.draw(
                Text("measures from here")
                    .font(.caption2)
                    .foregroundStyle(Theme.measured),
                at: CGPoint(x: markX + (leading ? 6 : -6), y: midY + 32),
                anchor: leading ? .leading : .trailing
            )
            context.draw(
                Text("wall").font(.caption2).foregroundStyle(.secondary),
                at: CGPoint(x: wallX / 2, y: midY - 42), anchor: .center
            )
        }
        .accessibilityLabel(
            edge == .back
                ? "Diagram: the meter measures from its back edge, against the wall."
                : "Diagram: the meter measures from its front edge."
        )
    }
}
