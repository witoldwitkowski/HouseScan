import SwiftUI
import SceneKit
import HouseScanCore

/// The house in three dimensions.
///
/// Built by handing the USDZ exporter's output straight to SceneKit, so what you turn
/// around on screen is byte-for-byte what the Export tab hands to someone else. A separate
/// on-screen geometry builder would be a second thing to keep in step, and the first time
/// it drifted the preview would start lying.
///
/// The scan's photographs can be laid over it. They are a layer with its own switch, because
/// they are the least reliable thing in the app and the model underneath is the most.
struct ModelPreviewView: View {
    @Environment(AppModel.self) private var model
    var level: Level?
    /// Only this room, when set.
    var room: RoomID?
    /// Offers the way on to the room's figures. Not when that is where you came from.
    var leadsToDetails = false
    /// Where to go once the room is deleted, or has moved to the floor given.
    var leave: (LevelID?) -> Void = { _ in }

    @State private var action: RoomAction?

    @State private var aspect = 0.6
    @State private var scene: SCNScene?
    @State private var camera: SCNNode?
    @State private var showsFurniture = true
    @AppStorage("showsSurfacePhotographs") private var showsPhotographs = true
    @State private var failure: String?
    @State private var photographs: SCNNode?
    @State private var laying = PhotographProgress()
    @State private var showingCoverage = false

    private var hasPhotographs: Bool {
        SurfacePhotographs.exist(in: projectToShow.levels)
    }

    var body: some View {
        ZStack {
            if let scene {
                SceneView(
                    scene: scene,
                    pointOfView: camera,
                    options: [.allowsCameraControl]
                )
                .ignoresSafeArea(edges: .bottom)
            } else if let failure {
                EmptyState(
                    icon: "cube.transparent",
                    title: "Could not build the model",
                    message: failure
                )
            } else {
                ProgressView("Building the model")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: Theme.Space.snug) {
                if showsPhotographs, scene != nil {
                    PhotographStatus(laying: laying, hasPhotographs: hasPhotographs) {
                        showingCoverage = true
                    }
                }
                if let room, leadsToDetails {
                    NavigationLink(value: room) {
                        Label("Dimensions and readings", systemImage: "ruler")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .padding(.horizontal, Theme.Space.section)
                }
            }
            .padding(.vertical, Theme.Space.row)
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Toggle(isOn: $showsPhotographs) {
                    Label("Photographs on walls", systemImage: "photo.on.rectangle.angled")
                }
                .toggleStyle(.button)
                Toggle(isOn: $showsFurniture) {
                    Label("Furniture", systemImage: "sofa")
                }
                .toggleStyle(.button)
            }
            if leadsToDetails, let level, let shown = roomShown {
                ToolbarItem(placement: .topBarTrailing) {
                    RoomMenu(room: shown, level: level, action: $action) { leave($0) }
                }
            }
        }
        .background {
            // Its own view, so it does not compete with the coverage sheet below.
            if let level, let shown = roomShown {
                Color.clear.roomActions($action, room: shown, level: level) { leave(nil) }
            }
        }
        // All of it from the start: the camera is placed to suit this shape.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: Double.self) { $0.size.width / max($0.size.height, 1) } action: {
            aspect = $0
        }
        // Again when a room is added or a reading moves a wall.
        .task(id: model.solution) { await build() }
        // Hidden rather than rebuilt, so the view you had turned to is not thrown away.
        .onChange(of: showsFurniture) { showFurniture() }
        .onChange(of: showsPhotographs) { photographs?.isHidden = !showsPhotographs }
        .sheet(isPresented: $showingCoverage) { CoverageSheet(coverage: laying.coverage) }
    }

    private var roomShown: Room? { room.flatMap { model.display.room(id: $0) } }

    private var title: String {
        if let roomShown { return roomShown.name }
        return level?.name ?? "3D model"
    }

    /// On every floor: each has its own group, and only the first used to be switched.
    private func showFurniture() {
        for group in scene?.rootNode.childNodes(passingTest: { n, _ in n.name == "furniture" })
            ?? [] { group.isHidden = !showsFurniture }
    }

    private func build() async {
        // The rooms are drawn together by the solver, so there is nothing to show before it.
        guard model.corrected != nil else { await model.solve(); return }
        let project = projectToShow
        let paper = UIColor(Theme.paper)
        do {
            let built = try await Task.detached(priority: .userInitiated) {
                Loaded(scene: try ModelScene.make(project, paper: paper))
            }.value.scene
            guard !Task.isCancelled else { return }
            let eye = ModelScene.camera(for: project, aspect: aspect)
            built.rootNode.addChildNode(eye)
            camera = eye
            scene = built
            showFurniture()
        } catch {
            failure = error.localizedDescription
            return
        }
        await layPhotographs()
    }

    /// Made on one thread and handed over whole.
    private struct Loaded: @unchecked Sendable { let scene: SCNScene }

    private func layPhotographs() async {
        laying.coverage = []
        laying.step = nil
        guard hasPhotographs else { return }
        let layer = SCNNode()
        layer.isHidden = !showsPhotographs
        photographs = layer
        scene?.rootNode.addChildNode(layer)

        let folder = model.store.packageURL(for: model.project)
        let version = model.solution
        let work = projectToShow.levels.flatMap { level in
            level.rooms.map { room in
                // Its place on the whole floor, even when it is shown alone.
                (level, room, model.display.level(id: level.id)?.rooms
                    .firstIndex { $0.id == room.id } ?? 0)
            }
        }.filter { !($0.1.surfaceFrames ?? []).isEmpty }
        for (i, (level, room, index)) in work.enumerated() {
            laying.step = work.count == 1 ? "Laying photographs on the walls"
                : "Laying photographs on the walls, room \(i + 1) of \(work.count)"
            guard let built = await PhotographStore.shared.panels(
                for: room, at: index, on: level, folder: folder, version: version
            ), !Task.isCancelled else { return }
            for panel in built.panels { layer.addChildNode(SurfacePhotographs.node(for: panel)) }
            laying.coverage += built.coverage
        }
        laying.step = nil
    }

    /// One room, one level, or the whole house.
    private var projectToShow: Project {
        guard let level else { return model.display }
        var trimmed = model.display
        var shown = level
        if let room { shown.rooms = shown.rooms.filter { $0.id == room } }
        trimmed.levels = [shown]
        return trimmed
    }
}

/// How far the photographs have got.
///
/// An object, read only by the note that shows it. As state of the page it redrew the whole
/// page with each room laid, toolbar included, and a menu open at the time lost its place:
/// "Move to another floor" was tapped and its list of floors never opened.
@MainActor @Observable
private final class PhotographProgress {
    var step: String?
    var coverage: [SurfacePhotographs.Coverage] = []

    var average: Double {
        coverage.isEmpty ? 0
            : coverage.reduce(0) { $0 + $1.fraction } / Double(coverage.count)
    }
}

/// Says how much of what is on screen is really photographed, and what to do about it.
private struct PhotographStatus: View {
    let laying: PhotographProgress
    let hasPhotographs: Bool
    let showCoverage: () -> Void

    var body: some View {
        Group {
            if let step = laying.step {
                Label { Text(step) } icon: { ProgressView() }
            } else if !hasPhotographs {
                Text("No photographs to lay here. Scan a room with “Photograph the walls” on "
                     + "in Settings to see them.")
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Button(action: showCoverage) {
                    Label("Photographs cover "
                          + laying.average.formatted(.percent.precision(.fractionLength(0))),
                          systemImage: "info.circle")
                }
            }
        }
        .font(Theme.Face.note)
        .padding(.horizontal, Theme.Space.section)
        .padding(.vertical, Theme.Space.row)
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.Radius.card))
        .padding(.horizontal, Theme.Space.row)
    }
}

/// What the photographs caught and what they missed, surface by surface.
private struct CoverageSheet: View {
    @Environment(\.dismiss) private var dismiss
    let coverage: [SurfacePhotographs.Coverage]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Explanation(
                        "The pictures are laid on each surface from where the phone was when it "
                        + "took them. Hatching marks what no photograph showed. Smears "
                        + "and things in front of a wall painted flat onto it are "
                        + "normal. None of it affects a dimension."
                    )
                    .bookRow()
                    ForEach(coverage.sorted { $0.fraction < $1.fraction }) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.surface).font(Theme.Face.row)
                                Text(item.room).font(Theme.Face.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(item.fraction, format: .percent.precision(.fractionLength(0)))
                                .font(Theme.Face.figure).dimensionFigures()
                                .foregroundStyle(item.fraction < 0.5 ? Theme.needsWork : .primary)
                        }
                        .bookRow()
                    }
                }
            }
            .listStyle(.plain)
            .fieldBook()
            .navigationTitle("Photograph coverage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .tint(Theme.measured)
        .presentationDetents([.medium, .large])
    }
}
