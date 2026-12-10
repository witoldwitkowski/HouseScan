import SwiftUI
import HouseScanCore

/// How well this house is actually known, and what — if anything — to do about it.
///
/// The screen the rest of the app exists to fill in. It answers three questions in order:
/// how good is it, what should I go and measure, and what can I stop worrying about.
struct AccuracyView: View {
    @Environment(AppModel.self) private var model
    @State private var scope: Scope?

    enum Scope: String, CaseIterable, Identifiable {
        case needsWork = "To measure"
        case building = "Building limited"
        case all = "Every wall"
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

                    SectionHead("Where the doubt comes from")
                        .padding(.horizontal, Theme.Space.section)
                    SourcesExplainer()
                        .padding(.horizontal, Theme.Space.section)
                        .padding(.vertical, Theme.Space.row)
                }
                .padding(.bottom, Theme.Space.chapter)
            }
            .background(Theme.paper.ignoresSafeArea())
            .navigationDestination(for: WallID.self) { id in
                if let wall = model.accuracy(forWall: id) {
                    WallDetailView(accuracy: wall)
                }
            }
            // Inline, not large: the readout below is this screen's title in every sense,
            // and a large nav title above it spends a third of the screen saying the same
            // thing twice.
            .navigationTitle("Accuracy")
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
                Explanation(
                    "Every dimension in this house is within that of the truth, "
                    + "19 times out of 20. Your target is "
                    + DimensionFormatter.standard.tolerance(model.target) + "."
                )
            } else {
                Text("Nothing measured yet")
                    .font(.title3.weight(.medium))
            }

            if !model.needingReadings.isEmpty {
                Divider()
                Label {
                    Text("\(model.needingReadings.count) wall"
                         + "\(model.needingReadings.count == 1 ? "" : "s") would improve "
                         + "with another laser reading.")
                        .font(.footnote)
                } icon: {
                    Image(systemName: "ruler")
                        .foregroundStyle(Theme.needsWork)
                }
            }
            if !model.limitedByBuilding.isEmpty {
                Label {
                    Text("\(model.limitedByBuilding.count) "
                         + "\(model.limitedByBuilding.count == 1 ? "is" : "are") as good as "
                         + "they can get. The wall itself is the limit, not the measuring.")
                        .font(.footnote)
                } icon: {
                    Image(systemName: "building.2")
                        .foregroundStyle(Theme.building)
                }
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
                    icon: scope == .needsWork ? "checkmark.circle" : "building.2",
                    title: scope == .needsWork ? "Nothing left to measure"
                                               : "No walls are building-limited",
                    message: scope == .needsWork
                        ? "Every wall that a reading could improve has one."
                        : "Every wall here is still limited by its measurements rather than "
                          + "by how it was built."
                )
            } else {
                ForEach(shown) { wall in
                    NavigationLink(value: wall.wallID) {
                        HStack(spacing: Theme.Space.snug) {
                            WallRow(accuracy: wall, target: model.target, showsRoom: true)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, Theme.Space.section)
                    .padding(.vertical, Theme.Space.row)

                    rule(Theme.rule)
                }

                ErrorBudgetKey()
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

    private var meetsTarget: Bool { accuracy.confidenceInterval95 <= model.target }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: Theme.Space.row) {
                    DimensionLabel(metres: accuracy.length, style: .hero)
                    HStack(spacing: Theme.Space.snug) {
                        ToleranceLabel(metres: accuracy.confidenceInterval95,
                                       meetsTarget: meetsTarget)
                        Text("· 95% confidence")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ErrorBudgetBar(budget: accuracy.budget, target: model.target, height: 14)
                    ErrorBudgetKey()
                }
                .padding(.vertical, Theme.Space.tight)
            } header: {
                Text("\(accuracy.roomName) · \(accuracy.wallLabel)")
            }

            Section("What limits it") {
                ForEach(contributions, id: \.source) { item in
                    HStack(spacing: Theme.Space.row) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Theme.sourceColour(item.source))
                            .frame(width: 4, height: 28)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.source.displayName)
                                .font(.subheadline)
                            Text("\(Int((item.share * 100).rounded()))% of the doubt")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("±" + DimensionFormatter.standard
                            .tolerance(1.96 * item.sigma, includeMetric: false))
                            .font(.subheadline)
                            .dimensionFigures()
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                Explanation(accuracy.budget.dominant.advice,
                            tone: meetsTarget ? .neutral : .attention)
            } header: {
                Text("What to do")
            }

            Section("Details") {
                FactRow("Reading taken", accuracy.hasLaserReading ? "Yes" : "No, scan only")
                FactRow("Limited by", accuracy.limitedBy.rawValue.capitalized)
                FactRow("Lean, floor to ceiling",
                        "±" + DimensionFormatter.standard.tolerance(
                            model.settings.construction.plumbRange(wallHeight: 2.4384) / 2))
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

/// The three sources, explained once, where someone would go looking.
private struct SourcesExplainer: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.section) {
            source(
                .lidar, "The phone",
                "LiDAR times a pulse of light, so its error grows with distance and with "
                + "how obliquely the beam hits a surface. It never measures a corner "
                + "directly: it fits flat planes and intersects them, and an intersection "
                + "is less certain than either plane — much less at anything but a right "
                + "angle. Scanning alone cannot reach an inch, which is why this app asks "
                + "for laser readings."
            )
            source(
                .laser, "The meter",
                "About ten times better than the phone, and it barely cares about "
                + "distance. Its real limit is your aim: a beam a couple of degrees off "
                + "square measures the diagonal and reads long, never short. Taking the "
                + "reading again will not average that out — bracing against the wall will."
            )
            source(
                .construction, "The house",
                "A stud wall bows about a quarter inch over ten feet, leans a little off "
                + "plumb, and varies in thickness. No instrument reduces any of this. "
                + model.settings.construction.describe(wallLength: Length.fromFeet(16))
            )

            Divider()

            Explanation(
                "A wall longer than about "
                + DimensionFormatter.standard.feetInches(
                    model.settings.construction.longestWallMeeting(model.target))
                + " bows more than your target all by itself, so no number of readings "
                + "will pin it down to a single figure that tight. Those walls are listed "
                + "under Building limited, with their real tolerance."
            )
        }
        .padding(.vertical, Theme.Space.snug)
    }

    private func source(
        _ kind: ErrorBudget.Source, _ title: String, _ body: String
    ) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.tight) {
            HStack(spacing: Theme.Space.snug) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Theme.sourceColour(kind))
                    .frame(width: 12, height: 12)
                Text(title).font(.subheadline.weight(.semibold))
            }
            Explanation(body)
        }
    }
}
