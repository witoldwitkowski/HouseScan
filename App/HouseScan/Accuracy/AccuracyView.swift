import SwiftUI
import HouseScanCore

/// How well this house is actually known, and what — if anything — to do about it.
///
/// The screen the rest of the app exists to fill in. It answers three questions in order:
/// how good is it, what should I go and measure, and what can I stop worrying about.
struct AccuracyView: View {
    @Environment(AppModel.self) private var model
    @State private var scope: Scope?
    @State private var showingHelp = false

    enum Scope: String, CaseIterable, Identifiable {
        case needsWork = "To measure"
        case building = "House limits"
        case all = "All walls"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            // A scroll view, not a List: this screen uses no list behaviour — no
            // selection, no swipe actions, no editing — and a List insists on drawing its
            // own surface under each section, which is the one thing a field book must
            // not have. Owning the rules outright is less code than fighting for them.
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    headline
                        .padding(.horizontal, Theme.Space.section)
                        .padding(.bottom, Theme.Space.section)

                    Picker("Show", selection: Binding(
                        get: { scope ?? defaultScope },
                        set: { scope = $0 }
                    )) {
                        ForEach(Scope.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, Theme.Space.section)
                    .padding(.bottom, Theme.Space.row)

                    rule(Theme.ruleStrong)

                    walls

                    if !model.conflicts.isEmpty {
                        SectionHead("Readings that disagree")
                            .padding(.horizontal, Theme.Space.section)
                        ForEach(model.conflicts) { conflict in
                            ConflictRow(conflict: conflict)
                                .padding(.horizontal, Theme.Space.section)
                                .padding(.vertical, Theme.Space.row)
                            rule(Theme.rule)
                        }
                    }
                }
                .padding(.bottom, Theme.Space.chapter)
            }
            .background(Theme.paper.ignoresSafeArea())
            .navigationDestination(for: WallID.self) { id in
                if let wall = model.accuracy(forWall: id) {
                    WallDetailView(accuracy: wall)
                } else {
                    GoneView(what: "wall")
                }
            }
            // Inline, not large: the readout below is this screen's title in every sense,
            // and a large nav title above it spends a third of the screen saying the same
            // thing twice.
            .navigationTitle("Accuracy")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("What the ± means", systemImage: "questionmark") { showingHelp = true }
                }
            }
            .sheet(isPresented: $showingHelp) { HelpSheet(topic: .accuracy) }
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    // MARK: Headline

    /// Orange means "there is something to do about this".
    ///
    /// Missing the target is not by itself a reason for it: if every wall over target is
    /// held there by the building, there is no work to send anyone on, and colouring the
    /// figure orange would contradict the sentence directly underneath it.
    private var headlineColour: Color {
        if model.meetsTarget { return .primary }
        return model.needingReadings.isEmpty ? Theme.building : Theme.needsWork
    }

    private var headline: some View {
        VStack(alignment: .leading, spacing: Theme.Space.row) {
            if let worst = model.worstTolerance {
                HStack(alignment: .lastTextBaseline, spacing: Theme.Space.snug) {
                    Text("±" + DimensionFormatter.standard
                        .tolerance(worst, includeMetric: false))
                        .font(Theme.Face.readout)
                        .dimensionFigures()
                        .foregroundStyle(headlineColour)
                    Text("at worst")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 4)
                }
                // Read as one phrase, and named so a UI test can find this figure among
                // the many on screen rather than guessing from rendered glyphs.
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("accuracy.worst")
                Explanation("That is your least certain wall. The rest are closer. Your target is "
                            + DimensionFormatter.standard.tolerance(model.target) + ".")
            } else {
                Text("Scan a room to see how sure its walls are")
                    .font(.title3.weight(.medium))
            }

            if !model.accuracy.isEmpty {
                WallStateBar(counts: model.wallStates).padding(.top, Theme.Space.snug)
            }
        }
        .padding(.vertical, Theme.Space.tight)
    }

    // MARK: Walls

    /// Opens on whichever list has something in it. Landing on an empty "To measure" in a
    /// finished house tells the user nothing; landing on the walls the building limits tells
    /// them why the house is not perfect.
    private var defaultScope: Scope {
        if !model.needingReadings.isEmpty { return .needsWork }
        if !model.limitedByBuilding.isEmpty { return .building }
        return .all
    }

    private var shown: [WallAccuracy] {
        switch scope ?? defaultScope {
        case .needsWork: model.needingReadings
        case .building: model.limitedByBuilding
        case .all: model.accuracy.sorted { $0.confidenceInterval95 > $1.confidenceInterval95 }
        }
    }

    @ViewBuilder
    private var walls: some View {
        Group {
            if shown.isEmpty {
                EmptyState(
                    icon: "checkmark.circle",
                    title: model.accuracy.isEmpty ? "No walls yet"
                        : scope == .building ? "No walls here" : "Nothing left to measure",
                    message: model.accuracy.isEmpty ? "They are listed here once you scan a room."
                        : scope == .building
                        ? "No wall is held back by how the house was built."
                        : "Every wall a reading could improve has one."
                )
            } else {
                if (scope ?? defaultScope) == .building {
                    Explanation("These are as good as they can get. The walls bow or lean more "
                                + "than your target, so measuring again will not help.")
                        .padding(.horizontal, Theme.Space.section)
                        .padding(.vertical, Theme.Space.row)
                }
                ForEach(shown) { wall in
                    NavigationLink(value: wall.wallID) {
                        HStack(spacing: Theme.Space.snug) {
                            WallRow(accuracy: wall, target: model.target,
                                    scale: model.toleranceScale, showsRoom: true)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, Theme.Space.section)
                    .padding(.vertical, Theme.Space.row)

                    rule(Theme.rule)
                }

                ToleranceKey(target: model.target)
                    .padding(.horizontal, Theme.Space.section)
                    .padding(.vertical, Theme.Space.row)
            }
        }
    }

    /// A drawn rule, inset the way a ruled page is.
    private func rule(_ colour: Color) -> some View {
        Rectangle()
            .fill(colour)
            .frame(height: Theme.Weight.rule)
            .padding(.horizontal, Theme.Space.section)
    }
}

// MARK: - One wall in full

/// Everything known about one wall's uncertainty, and the one thing to do about it.
struct WallDetailView: View {
    @Environment(AppModel.self) private var model
    let accuracy: WallAccuracy
    @State private var measuring: HouseScanCore.Measurement?

    private var meetsTarget: Bool { accuracy.confidenceInterval95 <= model.target }

    private var room: Room? { model.display.room(id: accuracy.roomID) }

    /// The reading for this wall's length: taken, asked for, or — for a wall too short to
    /// have been asked about — made up on the spot, so that any wall can be measured.
    private var reading: HouseScanCore.Measurement? {
        guard let room, let wall = room.wall(id: accuracy.wallID) else { return nil }
        let mine = room.measurements.filter { $0.target == .wallLength(wall.id) }
        return mine.first(where: \.isUsable) ?? mine.first
            ?? MeasurementPlanner.wallReading(wall)
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: Theme.Space.row) {
                    if let room {
                        RoomSketch(room: room, target: .wallLength(accuracy.wallID))
                            .frame(height: 170)
                            .clipShape(.rect(cornerRadius: Theme.Radius.card))
                    }
                    DimensionLabel(metres: accuracy.length, style: .hero)
                    HStack(spacing: Theme.Space.snug) {
                        ToleranceLabel(metres: accuracy.confidenceInterval95,
                                       meetsTarget: meetsTarget)
                        Text("· right 19 times out of 20")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ToleranceMeter(
                        tolerance: accuracy.confidenceInterval95, target: model.target,
                        scale: model.toleranceScale,
                        colour: WallState(accuracy, target: model.target).colour, height: 12
                    )
                    ToleranceKey(target: model.target)
                }
                .padding(.vertical, Theme.Space.tight)
            } header: {
                Text("\(accuracy.roomName) · \(accuracy.wallLabel)")
            }

            Section("What limits it") {
                ForEach(contributions, id: \.source) { item in
                    // Ranked bars on one baseline, one colour: the job is to see which is
                    // biggest. As three hues end to end, two of them could not be told apart.
                    VStack(alignment: .leading, spacing: Theme.Space.tight) {
                        HStack {
                            Text(item.source.displayName)
                            Spacer()
                            Text("\(Int((item.share * 100).rounded()))%")
                                .dimensionFigures().fontWeight(.medium)
                        }
                        .font(.subheadline)
                        GeometryReader { geo in
                            Capsule().fill(Theme.measured)
                                .frame(width: max(geo.size.width * item.share, 3))
                        }
                        .frame(height: 6)
                    }
                    .padding(.vertical, 2)
                }
            }

            Section {
                Explanation(accuracy.budget.dominant.advice,
                            tone: meetsTarget ? .neutral : .attention)
            } header: {
                Text("What to do")
            }

            if let reading, let room {
                Section("Reading") {
                    if let value = reading.confirmedValue {
                        FactRow("The meter said", DimensionFormatter.standard.bothCompact(value))
                    }
                    Button(reading.isUsable ? "Take it again" : "Measure this wall",
                           systemImage: "scope") { measuring = reading }
                    if reading.isUsable {
                        Button("Remove this reading", systemImage: "trash", role: .destructive) {
                            model.clearReading(reading.id, inRoom: room.id)
                        }
                    }
                }
            }
        }
        .fieldBook()
        .sheet(item: $measuring) { measurement in
            if let room, let level = model.display.levelContaining(roomID: room.id) {
                MeasureFlowView(measurement: measurement, room: room, level: level)
            }
        }
        .navigationTitle(accuracy.wallLabel)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var contributions: [(source: ErrorBudget.Source, sigma: Double, share: Double)] {
        let b = accuracy.budget
        let pairs: [(ErrorBudget.Source, Double)] = [
            (.lidar, b.lidar), (.laser, b.laser), (.construction, b.construction), (.fit, b.fit),
        ].filter { $0.1 > 0 }
        let totalVariance = max(pairs.reduce(0) { $0 + $1.1 * $1.1 }, 1e-12)
        return pairs
            .map { ($0.0, $0.1, ($0.1 * $0.1) / totalVariance) }
            .sorted { $0.2 > $1.2 }
    }
}

// MARK: - Supporting rows

private struct ConflictRow: View {
    let conflict: MeasurementConflict

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.tight) {
            HStack {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(Theme.needsWork)
                Text("Off by " + DimensionFormatter.standard.signedInches(conflict.residual))
                    .font(.subheadline.weight(.medium))
                    .dimensionFigures()
            }
            Explanation(conflict.explanation)
        }
        .padding(.vertical, 2)
    }
}
