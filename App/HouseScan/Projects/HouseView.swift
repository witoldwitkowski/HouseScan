import SwiftUI
import HouseScanCore

/// The house: its levels, their rooms, and what each still needs.
struct HouseView: View {
    @Environment(AppModel.self) private var model
    @Binding var showingSettings: Bool
    let showExports: () -> Void
    @AppStorage(Seen.gettingStartedHidden) private var hidesGettingStarted = false
    @AppStorage(Seen.shared) private var hasShared = false
    @AppStorage(Seen.noLaser) private var noLaser = false
    @State private var followedLaunchOptions = false
    @State private var scanTarget: ScanRequest?
    @State private var path = NavigationPath()
    @State private var showingHouses = false
    @State private var naming: LevelNaming?
    @State private var levelName = ""
    @State private var deletingLevel: Level?
    @State private var liningUp: LineUpRequest?
    @State private var showsMeasuring = false

    /// What the level-name alert is for.
    private enum LevelNaming { case adding, renaming(LevelID) }

    private struct LineUpRequest: Identifiable {
        let level: LevelID
        let room: RoomID
        var id: RoomID { room }
    }

    /// Nothing scanned, and no storeys laid out ready to scan into either.
    private var isEmpty: Bool {
        model.display.allRooms.isEmpty && model.display.levels.count <= 1
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if isEmpty, model.hasDraft {
                    DraftNotice(review: reviewDraft, discard: model.discardDraft)
                        .padding(Theme.Space.section)
                } else if isEmpty {
                    FirstRoom { startScan() }
                } else {
                    houseList
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.paper.ignoresSafeArea())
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
                    // With more than one storey, which one is the only question that
                    // matters. It used to be answered with "the first", silently.
                    if model.display.levels.count > 1, !model.display.isSample {
                        Menu("Scan a room", systemImage: "camera.viewfinder") {
                            ForEach(model.display.levels.reversed()) { level in
                                Button(level.name) { startScan(into: level) }
                            }
                        }
                    } else {
                        Button("Scan a room", systemImage: "camera.viewfinder") { startScan() }
                    }
                }
            }
            .alert(
                namingTitle,
                isPresented: .init(get: { naming != nil }, set: { if !$0 { naming = nil } })
            ) {
                TextField("Name", text: $levelName)
                Button("Cancel", role: .cancel) {}
                Button("Save") { [naming] in nameLevel(naming) }
            }
            .confirmationDialog(
                "Delete \(deletingLevel?.name ?? "floor")?",
                isPresented: .init(get: { deletingLevel != nil },
                                   set: { if !$0 { deletingLevel = nil } }),
                titleVisibility: .visible, presenting: deletingLevel
            ) { level in
                Button("Delete floor", role: .destructive) {
                    path = NavigationPath()
                    model.removeLevel(level.id)
                }
            } message: { level in
                Text(level.rooms.isEmpty
                     ? "There are no rooms on it."
                     : "Its \(level.rooms.count) room\(level.rooms.count == 1 ? "" : "s"), with "
                       + "their readings and photographs, are deleted. This cannot be undone.")
            }
            .sheet(item: $liningUp) { LineUpView(levelID: $0.level, roomID: $0.room) }
            .sheet(isPresented: $showingHouses) { HousesView() }
            .fullScreenCover(item: $scanTarget) { request in
                ScanScreen(request: request)
            }
            .task {
                // Once: this runs again every time a pushed screen is popped.
                guard !followedLaunchOptions else { return }
                followedLaunchOptions = true
                openDeepLink()
                if LaunchOptions.current.openHouses { showingHouses = true }
                if LaunchOptions.current.simulateCapture || LaunchOptions.current.scanTips {
                    // Straight into the scanner, which then seeds itself with a fixture
                    // room. The only way to reach that flow without a LiDAR device.
                    startScan()
                }
            }
        }
    }

    /// Starts a scan, making a real house first if the demonstration one is open.
    ///
    /// Scanning into the sample would attach the user's first real room to a fixture, and
    /// the sample is never written to disk — so the room would be gone by the next launch.
    private func startScan(into level: Level? = nil) {
        Task {
            if model.project.isSample { await model.newHouse(named: "My House") }
            // The level exists before the scan does, so that a visit is always into
            // something with an identity rather than into a name.
            if model.project.levels.isEmpty {
                model.update { $0.addLevel(named: "First Floor") }
            }
            guard let target = level.flatMap({ model.project.level(id: $0.id) })
                ?? model.project.levels.first(where: { $0.elevation == 0 })
                ?? model.project.levels.first else { return }
            scanTarget = ScanRequest(level: target)
        }
    }

    private func reviewDraft() {
        guard let draft = model.store.loadDraft(in: model.project) else {
            model.refreshDraft()
            return
        }
        // Its level may have been deleted since; the room is still worth keeping.
        if let level = model.project.level(id: draft.header.levelID) ?? model.project.levels.first {
            scanTarget = ScanRequest(level: level, replacing: draft.header.replacing,
                                     resumesDraft: true)
        } else {
            startScan()
        }
    }

    // MARK: Levels

    private var namingTitle: String {
        if case .renaming = naming { return "Rename floor" }
        return "New floor"
    }

    private func nameLevel(_ purpose: LevelNaming?) {
        switch purpose {
        case .adding: model.update { $0.addLevel(named: levelName) }
        case .renaming(let id): model.update { $0.renameLevel(id, to: levelName) }
        case nil: break
        }
    }

    private var addLevelMenu: some View {
        Menu {
            let names = Set(model.display.levels.map(\.name))
            ForEach(["Second Floor", "Third Floor", "Attic"].filter { !names.contains($0) },
                    id: \.self) { name in
                Button(name) { model.update { $0.addLevel(named: name) } }
            }
            if !names.contains("Basement") {
                Button("Basement") { model.update { $0.addLevel(named: "Basement", below: true) } }
            }
            Button("Another name…") { levelName = ""; naming = .adding }
        } label: {
            Label("Add a floor", systemImage: "square.3.layers.3d")
                .font(Theme.Face.row)
                .foregroundStyle(Theme.measured)
                // The whole row, not just the words: a tap in the middle did nothing.
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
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
            if model.display.isSample {
                Section {
                    SampleNotice { Task { await model.newHouse(named: "My House") } }
                }
                .listRowBackground(Theme.paper)
                .listRowSeparator(.hidden)
                .listRowInsets(.init(top: Theme.Space.row, leading: Theme.Space.section,
                                     bottom: 0, trailing: Theme.Space.section))
            }

            if model.hasDraft {
                Section {
                    DraftNotice(review: reviewDraft, discard: model.discardDraft)
                }
                .listRowBackground(Theme.paper)
                .listRowSeparator(.hidden)
            }

            // The floors, from the top of the house down, each a picture of what was scanned.
            // It is what the scanning was for, so it is the first thing on the screen and one
            // tap from being turned round.
            ForEach(model.display.levels.reversed()) { level in
                Section { floor(level) }
                    .listRowBackground(Theme.paper)
                    .listRowSeparator(.hidden)
                    .listRowInsets(.init(top: Theme.Space.snug, leading: Theme.Space.section,
                                         bottom: Theme.Space.snug, trailing: Theme.Space.section))
            }

            if model.display.levels.count(where: { !$0.rooms.isEmpty }) > 1 {
                NavigationLink(value: WholeHouse()) {
                    Label("See the whole house in 3D", systemImage: "square.3.layers.3d")
                        .font(Theme.Face.row)
                        .foregroundStyle(Theme.measured)
                }
                .bookRow()
            }

            if !toMeasure.isEmpty {
                Section { measuring }
            }

            Section {
                HouseFacts()
                    .padding(.vertical, Theme.Space.row)
            }
            .bookRow()

            if !hidesGettingStarted, GettingStarted.isNeeded(
                for: model.display, hasShared: hasShared, noLaser: noLaser
            ) {
                Section {
                    GettingStarted(scan: { startScan() }, measure: { path.append($0) },
                                   share: showExports)
                }
                    .listRowBackground(Theme.paper)
                    .listRowSeparator(.hidden)
                    .listRowInsets(.init(top: Theme.Space.snug, leading: Theme.Space.row,
                                         bottom: Theme.Space.section,
                                         trailing: Theme.Space.row))
            }

            if !model.display.isSample {
                Section { addLevelMenu.bookRow() }
            }

            if !model.display.verticalConnections.isEmpty {
                Section {
                    ForEach(model.display.verticalConnections) { connection in
                        VerticalConnectionRow(connection: connection)
                            .bookRow()
                    }
                } header: {
                    SectionHead("Between floors")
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
                LevelPlanView(
                    level: level, scan: { startScan(into: level) },
                    rename: { levelName = level.name; naming = .renaming(level.id) },
                    delete: { deletingLevel = level }
                )
            }
        }
        .navigationDestination(for: WholeHouse.self) { _ in ModelPreviewView() }
        .navigationDestination(for: RoomModelLink.self) { link in
            if let level = model.display.levels.first(where: {
                $0.rooms.contains { $0.id == link.room }
            }) {
                ModelPreviewView(level: level, room: link.room, leadsToDetails: true)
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

    private struct WholeHouse: Hashable {}

    // MARK: Floors

    private func floor(_ level: Level) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.row) {
            if level.rooms.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Space.tight) {
                    Button { path.append(level.id) } label: {
                        Text(level.name).font(Theme.Face.section)
                    }
                    Button { startScan(into: level) } label: {
                        Label("Scan a room into \(level.name)", systemImage: "plus")
                            .font(Theme.Face.row)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .foregroundStyle(Theme.measured)
                }
                .buttonStyle(.plain)
                .padding(Theme.Space.row)
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card)
                    .strokeBorder(Theme.rule, lineWidth: Theme.Weight.rule))
            } else {
                // A button, not a link: a link in a list adds its own chevron outside the card.
                Button { path.append(level.id) } label: {
                    FloorCard(level: level, isPaused: scanTarget != nil)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(level.name), \(FloorCard.summary(of: level))")
                .accessibilityHint("Opens the floor in 3D")
            }
            notices(for: level)
        }
    }

    @ViewBuilder
    private func notices(for level: Level) -> some View {
        if let room = level.unplacedRooms.first, level.rooms.count > 1 {
            // Said here and in words, because in the picture a room set down to one side
            // looks like a mistake rather than a question.
            notice("\(room.name) could not be lined up with the rest while scanning, so it is "
                   + "drawn to one side.", action: "Line it up", level: level, room: room)
        } else if !model.display.isSample, let room = level.doubtfulRooms.first {
            notice("\(room.name) may be in the wrong place. Its floor does not match the rooms "
                   + "scanned before it.", action: "Check where it goes", level: level, room: room)
        }
        if let report = model.report(for: level), !report.converged,
           level.rooms.contains(where: { $0.measurements.contains(where: \.isUsable) }) {
            Explanation("The readings on this floor do not fit together yet, so treat its "
                        + "dimensions as a guide.", tone: .attention)
        }
    }

    private func notice(_ text: String, action: String, level: Level, room: Room) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.snug) {
            Explanation(text, tone: .attention)
            Button(action) { liningUp = LineUpRequest(level: level.id, room: room.id) }
                .buttonStyle(.bordered)
                .tint(Theme.measured)
        }
    }

    // MARK: Measuring

    /// Rooms with walls a reading would improve, those with most to do first.
    private var toMeasure: [(room: Room, level: Level, walls: Int)] {
        let needing = Dictionary(grouping: model.needingReadings, by: \.roomID).mapValues(\.count)
        return model.display.levels.flatMap { level in
            level.rooms.compactMap { room in needing[room.id].map { (room, level, $0) } }
        }.sorted { $0.walls > $1.walls }
    }

    /// Folded until asked for. Measuring is worth doing and never urgent, and unfolded it
    /// used to push the house itself off the screen.
    private var measuring: some View {
        DisclosureGroup(isExpanded: $showsMeasuring) {
            ForEach(toMeasure, id: \.room.id) { item in
                NavigationLink(value: item.room.id) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.room.name).font(Theme.Face.row)
                            Text(item.level.name).font(Theme.Face.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(item.walls) wall\(item.walls == 1 ? "" : "s")")
                            .font(Theme.Face.note).dimensionFigures()
                            .foregroundStyle(.secondary)
                    }
                }
                .bookRow()
            }
        } label: {
            HStack {
                Label("What to measure", systemImage: "ruler").font(Theme.Face.section)
                Spacer()
                Text("\(toMeasure.reduce(0) { $0 + $1.walls })")
                    .dimensionFigures().foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
        .tint(Theme.measured)
        .bookRow()
    }
}

/// One floor on the house screen: its picture, its name and how much of it there is.
private struct FloorCard: View {
    let level: Level
    let isPaused: Bool

    static func summary(of level: Level) -> String {
        let area = level.rooms.filter(\.hasFloorSlab).reduce(0) { $0 + $1.floorAreaSquareMetres }
        return "\(level.rooms.count) room\(level.rooms.count == 1 ? "" : "s") · "
            + String(format: "%.0f sq ft", area * 10.7639)
    }

    var body: some View {
        VStack(spacing: 0) {
            ModelThumbnail(level: level, isPaused: isPaused)
                .aspectRatio(1.8, contentMode: .fit)
                .overlay(alignment: .topTrailing) {
                    Label("3D", systemImage: "rotate.3d")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, Theme.Space.row)
                        .padding(.vertical, 6)
                        .foregroundStyle(.white)
                        .background(Theme.measured, in: .capsule)
                        .padding(Theme.Space.row)
                }
            Rectangle().fill(Theme.rule).frame(height: Theme.Weight.rule)
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(level.name).font(Theme.Face.section)
                    Text(Self.summary(of: level))
                        .font(Theme.Face.note).dimensionFigures().foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(Theme.Space.row)
        }
        .clipShape(.rect(cornerRadius: Theme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card)
            .strokeBorder(Theme.ruleStrong, lineWidth: Theme.Weight.rule))
        .contentShape(.rect(cornerRadius: Theme.Radius.card))
    }
}

struct ScanRequest: Identifiable, Hashable {
    let id = UUID()
    let levelID: LevelID
    let levelName: String
    /// The room this scan takes the place of.
    var replacing: RoomID?
    /// Opens on a room captured earlier and never kept.
    var resumesDraft = false

    init(level: Level, replacing: RoomID? = nil, resumesDraft: Bool = false) {
        levelID = level.id
        levelName = level.name
        self.replacing = replacing
        self.resumesDraft = resumesDraft
    }
}

/// A finished scan that was never named, because the app was closed or the phone died.
private struct DraftNotice: View {
    let review: () -> Void
    let discard: () -> Void
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.snug) {
            Text("A scanned room is waiting").font(Theme.Face.section)
            Text("It was captured but never kept. Name it to add it to the house.")
                .font(Theme.Face.note)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Theme.Space.row) {
                Button("Review room", action: review).buttonStyle(.borderedProminent)
                Button("Discard", role: .destructive) { confirming = true }
                    .buttonStyle(.borderless)
            }
            .tint(Theme.measured)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .confirmationDialog("Discard this room?", isPresented: $confirming,
                            titleVisibility: .visible) {
            Button("Discard room", role: .destructive, action: discard)
        } message: {
            Text("The scan and its photographs are deleted.")
        }
    }
}

// MARK: - Summary

/// How big the house is and how well it is known, lettered in cells the way a drawing's title
/// block letters them.
private struct HouseFacts: View {
    @Environment(AppModel.self) private var model

    private var floorArea: Double {
        model.display.levels
            .flatMap(\.rooms)
            .filter(\.hasFloorSlab)
            .reduce(0) { $0 + $1.floorAreaSquareMetres }
    }

    private var roomCount: Int { model.display.levels.reduce(0) { $0 + $1.rooms.count } }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: Theme.Space.section) {
                facts
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: Theme.Space.row) { facts }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var facts: some View {
            cell("Floor area", String(format: "%.0f sq ft", floorArea * 10.7639),
                 String(format: "%.0f m²", floorArea))

            cell("Rooms", "\(roomCount)",
                 "on \(model.display.levels.count) floor"
                 + (model.display.levels.count == 1 ? "" : "s"))

            if let worst = model.worstTolerance {
                cell("Known to",
                     "±" + DimensionFormatter.standard.tolerance(worst,
                                                                 includeMetric: false),
                     "at worst", colour: toleranceColour)
            } else if model.isSolving {
                cell("Known to", "—", "working")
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
            Text("Look around to see what a finished one looks like. Nothing here is real, "
                 + "or saved.")
                .font(Theme.Face.note)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Start my own house", action: start)
                .buttonStyle(.borderedProminent)
                .tint(Theme.measured)
                .padding(.top, Theme.Space.tight)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, Theme.Space.row)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.ruleStrong).frame(height: Theme.Weight.rule)
        }
    }
}

/// An empty house. Says what is about to happen, because the next tap opens the camera.
private struct FirstRoom: View {
    let scan: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.section) {
                GuideDrawing(subject: .scanning).frame(height: 220)
                VStack(alignment: .leading, spacing: Theme.Space.row) {
                    Text("No rooms yet").font(Theme.Face.title)
                    Text("Start with an easy room: four walls and good light. Walk around it "
                         + "with your phone, and its plan appears here.")
                        .foregroundStyle(.secondary)
                    Button(action: scan) {
                        Label("Scan a room", systemImage: "camera.viewfinder")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .padding(.top, Theme.Space.snug)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Theme.Space.section)
            }
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}
