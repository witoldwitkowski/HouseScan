import SwiftUI
import HouseScanCore

/// The house: its levels, their rooms, and what each still needs.
struct HouseView: View {
    @Environment(AppModel.self) private var model
    @Binding var showingSettings: Bool
    @State private var scanTarget: ScanRequest?
    @State private var path = NavigationPath()
    @State private var showingHouses = false

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if model.display.levels.isEmpty {
                    EmptyState(
                        icon: "square.3.layers.3d",
                        title: "No rooms yet",
                        message: "Scan your first room and HouseScan will start building the "
                            + "model. You can add laser readings afterwards to tighten it.",
                        actionTitle: "Scan a room",
                        action: { startScan() }
                    )
                } else {
                    houseList
                }
            }
            .navigationTitle(model.display.name)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Houses", systemImage: "books.vertical") { showingHouses = true }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") { showingSettings = true }
                }
                // Not .bottomBar: inside a TabView that is where the tab bar already is,
                // and this button rendered into it as a ghost between two tabs — present,
                // unlabelled and untappable. The one action the whole app exists for was
                // the one you could not find.
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Scan a room", systemImage: "camera.viewfinder") { startScan() }
                }
            }
            .sheet(isPresented: $showingHouses) { HousesView() }
            .fullScreenCover(item: $scanTarget) { request in
                ScanScreen(request: request)
            }
            .task {
                openDeepLink()
                if LaunchOptions.current.openHouses { showingHouses = true }
                if LaunchOptions.current.simulateCapture {
                    // Straight into the scanner, which then seeds itself with a fixture
                    // room. The only way to reach that flow without a LiDAR device.
                    scanTarget = ScanRequest(
                        levelName: model.display.levels.first?.name ?? "First Floor"
                    )
                }
            }
        }
    }

    /// Starts a scan, making a real house first if the demonstration one is open.
    ///
    /// Scanning into the sample would attach the user's first real room to a fixture, and
    /// the sample is never written to disk — so the room would be gone by the next launch.
    private func startScan(into levelName: String? = nil) {
        if model.display.isSample {
            Task {
                let house = await model.newHouse(named: "My House")
                scanTarget = ScanRequest(levelName: house.levels.first?.name ?? "First Floor")
            }
        } else {
            scanTarget = ScanRequest(
                levelName: levelName
                    ?? model.display.levels.first?.name
                    ?? "First Floor"
            )
        }
    }

    /// Pushes straight to a room or a plan when the launch arguments ask for it.
    private func openDeepLink() {
        let options = LaunchOptions.current
        if let name = options.roomName,
           let room = model.display.levels.flatMap(\.rooms).first(where: {
               $0.name.lowercased() == name.lowercased()
           }) {
            path.append(room.id)
        } else if let name = options.openPlanForLevel,
                  let level = model.display.levels.first(where: {
                      $0.name.lowercased().hasPrefix(name.lowercased())
                  }) {
            path.append(level.id)
        }
    }

    private var houseList: some View {
        List {
            // The hero is the drawing. A house is a thing you look at the shape of, and a
            // measured plan is the most characteristic artefact this whole app exists to
            // produce — so it opens the screen at full width, on trace paper, rather than
            // sitting below a card of statistics.
            if model.display.isSample {
                Section {
                    SampleNotice { Task { await model.newHouse(named: "My House") } }
                }
                .listRowBackground(Theme.paper)
                .listRowSeparator(.hidden)
                .listRowInsets(.init(top: Theme.Space.row, leading: Theme.Space.section,
                                     bottom: 0, trailing: Theme.Space.section))
            }

            Section {
                HouseHero()
            }
            .listRowBackground(Theme.paper)
            .listRowSeparator(.hidden)
            .listRowInsets(.init(top: 0, leading: 0, bottom: 0, trailing: 0))

            ForEach(model.display.levels) { level in
                Section {
                    ForEach(level.rooms) { room in
                        NavigationLink(value: room.id) {
                            RoomSummaryRow(room: room, level: level)
                        }
                        .bookRow()
                    }
                    // A survey is never finished after one room, so the way to add the next
                    // one sits where the last one landed, and says which level it joins.
                    Button {
                        startScan(into: level.name)
                    } label: {
                        Label("Scan a room into \(level.name)", systemImage: "plus")
                            .font(Theme.Face.row)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.measured)
                    .bookRow()
                } header: {
                    LevelHeader(level: level)
                        .listRowInsets(.init(top: 0, leading: Theme.Space.section,
                                             bottom: 0, trailing: Theme.Space.section))
                } footer: {
                    if let report = model.report(for: level), !report.converged {
                        Explanation(
                            "The adjustment for this level did not settle. Its dimensions "
                            + "are provisional.",
                            tone: .attention
                        )
                    }
                }
            }

            if !model.display.verticalConnections.isEmpty {
                Section {
                    ForEach(model.display.verticalConnections) { connection in
                        VerticalConnectionRow(connection: connection)
                            .bookRow()
                    }
                } header: {
                    SectionHead("Between levels")
                        .listRowInsets(.init(top: 0, leading: Theme.Space.section,
                                             bottom: 0, trailing: Theme.Space.section))
                }
            }
        }
        .listStyle(.plain)
        .listSectionSpacing(0)
        .fieldBook()
        .navigationDestination(for: LevelID.self) { id in
            if let level = model.display.levels.first(where: { $0.id == id }) {
                LevelPlanView(level: level)
            }
        }
        .navigationDestination(for: RoomID.self) { id in
            if let found = model.display.levels
                .lazy.compactMap({ level in
                    level.rooms.first { $0.id == id }.map { (level, $0) }
                }).first {
                RoomView(room: found.1, level: found.0)
            }
        }
    }
}

struct ScanRequest: Identifiable, Hashable {
    var id: String { levelName }
    let levelName: String
}

// MARK: - Summary

/// The headline answer: how big is it, and how well is it known.
/// The house, as the set of drawings it is.
///
/// A house is a thing you know the shape of, so the screen opens on the shape: the levels
/// as a set of plans you page through on trace paper, the way you would turn over the
/// sheets. Underneath, the three facts that qualify them, lettered in cells the way a
/// drawing's title block letters them. Everything below is a way into the detail.
private struct HouseHero: View {
    @Environment(AppModel.self) private var model
    @State private var shown: LevelID?

    private var floorArea: Double {
        model.display.levels
            .flatMap(\.rooms)
            .filter(\.hasFloorSlab)
            .reduce(0) { $0 + $1.floorAreaSquareMetres }
    }

    private var roomCount: Int { model.display.levels.reduce(0) { $0 + $1.rooms.count } }

    var body: some View {
        VStack(spacing: 0) {
            if !model.display.levels.isEmpty {
                TabView(selection: $shown) {
                    ForEach(model.display.levels) { level in
                        NavigationLink(value: level.id) {
                            sheet(for: level)
                        }
                        .buttonStyle(.plain)
                        .tag(Optional(level.id))
                    }
                }
                // No page dots: the sheet is lettered instead, the way a drawing set
                // numbers its sheets, and the dots landed on top of that lettering.
                .tabViewStyle(.page(indexDisplayMode: .never))
                .frame(height: 262)
                .background(Theme.vellum)
                .onAppear {
                    // Open on the datum, which is the storey a house is identified by.
                    shown = shown
                        ?? (model.display.levels.first { $0.elevation == 0 }
                            ?? model.display.levels.first)?.id
                }
            }

            Rectangle().fill(Theme.ruleStrong).frame(height: Theme.Weight.rule)

            titleBlock
                .padding(.horizontal, Theme.Space.section)
                .padding(.vertical, Theme.Space.row)
        }
    }

    private func sheetNumber(of level: Level) -> Int? {
        model.display.levels.firstIndex { $0.id == level.id }.map { $0 + 1 }
    }

    /// One sheet in the set: the drawing, with its level lettered under it.
    private func sheet(for level: Level) -> some View {
        VStack(spacing: Theme.Space.tight) {
            PlanCanvas(
                drawing: FloorPlanExporter().drawing(
                    for: level, project: model.display, includeTitleBlock: false
                ),
                padding: 14
            )
            .frame(maxHeight: .infinity)

            HStack(spacing: Theme.Space.snug) {
                Text(level.name)
                if model.display.levels.count > 1, let n = sheetNumber(of: level) {
                    Text("·")
                    Text("sheet \(n) of \(model.display.levels.count)")
                        .dimensionFigures()
                }
            }
            .font(Theme.Face.caption)
            // Fixed, not `.secondary`: this sits on the drawing's own light sheet, which
            // stays light in the dark, so a system foreground would disappear on it.
            .foregroundStyle(Theme.vellumInk.opacity(0.65))
            .padding(.bottom, Theme.Space.row)
        }
    }

    /// Laid out the way a drawing's title block is: facts in cells, divided by rules.
    private var titleBlock: some View {
        HStack(alignment: .top, spacing: Theme.Space.section) {
            cell("Floor area", String(format: "%.0f sq ft", floorArea * 10.7639),
                 String(format: "%.0f m²", floorArea))

            Rectangle().fill(Theme.rule).frame(width: Theme.Weight.hairline, height: 34)

            cell("Rooms", "\(roomCount)",
                 "on \(model.display.levels.count) level"
                 + (model.display.levels.count == 1 ? "" : "s"))

            Rectangle().fill(Theme.rule).frame(width: Theme.Weight.hairline, height: 34)

            if let worst = model.worstTolerance {
                cell("Known to",
                     "±" + DimensionFormatter.standard.tolerance(worst,
                                                                 includeMetric: false),
                     "at worst", colour: toleranceColour)
            } else if model.isSolving {
                cell("Known to", "—", "working")
            }

            Spacer(minLength: 0)
        }
    }

    /// Orange only when there is something to do about it. See `AccuracyView`.
    private var toleranceColour: Color {
        if model.meetsTarget { return .primary }
        return model.needingReadings.isEmpty ? Theme.building : Theme.needsWork
    }

    private func cell(
        _ label: String, _ value: String, _ note: String, colour: Color = .primary
    ) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(Theme.Face.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(Theme.Face.figure)
                .dimensionFigures()
                .foregroundStyle(colour)
            Text(note)
                .font(Theme.Face.caption)
                .dimensionFigures()
                .foregroundStyle(.secondary)
        }
    }
}

private struct HouseSummaryCard: View {
    @Environment(AppModel.self) private var model

    private var floorArea: Double {
        model.display.levels
            .flatMap(\.rooms)
            .filter(\.hasFloorSlab)
            .reduce(0) { $0 + $1.floorAreaSquareMetres }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.row) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(areaText)
                        .font(.system(size: 30, weight: .medium))
                        .dimensionFigures()
                    Text("\(roomCount) rooms across \(model.display.levels.count) levels")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if model.isSolving {
                    ProgressView()
                }
            }

            Divider()

            if let worst = model.worstTolerance {
                VStack(alignment: .leading, spacing: Theme.Space.snug) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Known to")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        ToleranceLabel(metres: worst, meetsTarget: model.meetsTarget)
                        Text("at worst")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Explanation(statusSentence)
                }
            }
        }
        .padding(Theme.Space.section)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.card)
                .fill(.background.secondary)
        )
    }

    private var roomCount: Int { model.display.levels.reduce(0) { $0 + $1.rooms.count } }

    private var areaText: String {
        let sqft = floorArea * 10.7639
        return String(format: "%.0f sq ft · %.0f m²", sqft, floorArea)
    }

    private var statusSentence: String {
        let needing = model.needingReadings.count
        let building = model.limitedByBuilding.count
        if needing == 0 && building == 0 {
            return "Every dimension is inside your one-inch target."
        }
        var parts: [String] = []
        if needing > 0 {
            parts.append("\(needing) wall\(needing == 1 ? "" : "s") would improve with "
                         + "another reading")
        }
        if building > 0 {
            parts.append("\(building) \(building == 1 ? "is" : "are") limited by how the "
                         + "house was built, not by the measurements")
        }
        return parts.joined(separator: "; ") + "."
    }
}

private struct LevelHeader: View {
    @Environment(AppModel.self) private var model
    let level: Level

    var body: some View {
        // Relative to the first floor, which is where a survey's datum belongs.
        SectionHead(
            level.name,
            trailing: level.elevation == 0
                ? "datum"
                : DimensionFormatter.standard.prose(abs(level.elevation))
                  + (level.elevation < 0 ? " below" : " above")
        )
    }
}

/// One room in the list. Shows the one thing that matters: is it finished.
private struct RoomSummaryRow: View {
    @Environment(AppModel.self) private var model
    let room: Room
    let level: Level

    private var walls: [WallAccuracy] { model.accuracy(forRoom: room) }
    private var needing: Int {
        walls.filter { $0.confidenceInterval95 > model.target
                       && $0.limitedBy != .construction }.count
    }

    var body: some View {
        HStack(spacing: Theme.Space.row) {
            VStack(alignment: .leading, spacing: 3) {
                Text(room.name)
                    .font(Theme.Face.row)
                HStack(spacing: Theme.Space.snug) {
                    Text(String(format: "%.0f sq ft", room.floorAreaSquareMetres * 10.7639))
                        .dimensionFigures()
                    Text("· \(room.walls.count) walls")
                    if room.hasCathedralCeiling {
                        Text("· cathedral")
                            .foregroundStyle(Theme.building)
                    }
                }
                .font(Theme.Face.caption)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: Theme.Space.snug)

            // Colour goes to what needs doing. A finished room gets a tick and nothing
            // else: a bright chip on every completed room would put the loudest thing on
            // the screen next to the one state that asks nothing of you.
            if needing > 0 {
                StatusChip(text: "\(needing) to measure", colour: Theme.needsWork)
            } else if !walls.isEmpty {
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.onTarget.opacity(0.75))
                    .accessibilityLabel("complete")
            }
        }
        .padding(.vertical, 2)
    }
}

private struct VerticalConnectionRow: View {
    let connection: VerticalConnection

    var body: some View {
        HStack {
            Image(systemName: icon)
                .foregroundStyle(Theme.measured)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(connection.note ?? connection.kind.rawValue)
                    .font(.subheadline)
                if let risers = connection.riserCount, let rise = connection.impliedRise {
                    Text("\(risers) risers · rises "
                         + DimensionFormatter.standard.bothCompact(rise))
                        .font(.caption)
                        .dimensionFigures()
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
    }

    private var icon: String {
        switch connection.kind {
        case .stair: "stairs"
        case .openToBelow: "square.split.bottomrightquarter"
        case .hatch: "door.left.hand.closed"
        }
    }
}

/// Says plainly that the house on screen is a fixture.
///
/// Framed as a note rather than a warning: nothing is wrong, and the demonstration house is
/// doing a useful job. It is lettered in the control colour rather than the survey orange,
/// because orange in this app means only "measuring this would help" and this asks for
/// something else entirely.
private struct SampleNotice: View {
    let start: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.snug) {
            Text("This is a sample house")
                .font(Theme.Face.section)
                .foregroundStyle(.primary)
            Text("Invented rooms with invented readings, so you can see what a finished "
                 + "survey looks like. Nothing here is saved.")
                .font(Theme.Face.note)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Start my own house", action: start)
                .font(Theme.Face.row.weight(.medium))
                .foregroundStyle(Theme.measured)
                .padding(.top, Theme.Space.tight)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, Theme.Space.row)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.ruleStrong).frame(height: Theme.Weight.rule)
        }
    }
}
