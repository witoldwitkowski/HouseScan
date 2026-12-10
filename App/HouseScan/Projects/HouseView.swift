import SwiftUI
import HouseScanCore

/// The house: its levels, their rooms, and what each still needs.
struct HouseView: View {
    @Environment(AppModel.self) private var model
    @Binding var showingSettings: Bool
    @State private var scanTarget: ScanRequest?
    @State private var path = NavigationPath()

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
                        action: { scanTarget = ScanRequest(levelName: "First Floor") }
                    )
                } else {
                    houseList
                }
            }
            .navigationTitle(model.display.name)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") { showingSettings = true }
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("Scan a room", systemImage: "camera.viewfinder") {
                        scanTarget = ScanRequest(
                            levelName: model.display.levels.first?.name ?? "First Floor"
                        )
                    }
                }
            }
            .fullScreenCover(item: $scanTarget) { request in
                ScanScreen(request: request)
            }
            .task { openDeepLink() }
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
            Section {
                HouseSummaryCard()
            }
            .listRowBackground(Color.clear)
            .listRowInsets(.init(top: 0, leading: Theme.Space.section,
                                 bottom: Theme.Space.row, trailing: Theme.Space.section))

            ForEach(model.display.levels) { level in
                Section {
                    NavigationLink(value: level.id) {
                        LevelPlanThumbnail(level: level)
                    }
                    .listRowInsets(.init(top: Theme.Space.snug,
                                         leading: Theme.Space.row,
                                         bottom: Theme.Space.snug,
                                         trailing: Theme.Space.row))

                    ForEach(level.rooms) { room in
                        NavigationLink(value: room.id) {
                            RoomSummaryRow(room: room, level: level)
                        }
                    }
                } header: {
                    LevelHeader(level: level)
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
                Section("Between levels") {
                    ForEach(model.display.verticalConnections) { connection in
                        VerticalConnectionRow(connection: connection)
                    }
                }
            }
        }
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
        HStack {
            Text(level.name)
            Spacer()
            // Relative to the first floor, which is where a survey's datum belongs.
            Text(level.elevation == 0
                 ? "datum"
                 : DimensionFormatter.standard.prose(abs(level.elevation))
                   + (level.elevation < 0 ? " below" : " above"))
                .dimensionFigures()
                .foregroundStyle(.tertiary)
        }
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
                    .font(.body)
                HStack(spacing: Theme.Space.snug) {
                    Text(String(format: "%.0f sq ft", room.floorAreaSquareMetres * 10.7639))
                        .dimensionFigures()
                    Text("· \(room.walls.count) walls")
                    if room.hasCathedralCeiling {
                        Text("· cathedral")
                            .foregroundStyle(Theme.building)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: Theme.Space.snug)

            if needing > 0 {
                StatusChip(text: "\(needing) to measure", colour: Theme.needsWork)
            } else if !walls.isEmpty {
                StatusChip(text: "complete", colour: Theme.onTarget)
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
