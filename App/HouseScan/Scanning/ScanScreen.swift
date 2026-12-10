import SwiftUI
import HouseScanCore
#if canImport(RoomPlan)
import RoomPlan
import ARKit
#endif

/// Scanning rooms with RoomPlan.
///
/// RoomPlan needs a LiDAR device, so on a simulator — and on any iPhone without the sensor —
/// this screen explains the requirement rather than presenting a camera that cannot work.
/// The capture itself is a thin adapter: everything RoomPlan returns is converted straight
/// into the app's own model by `CanonicalMapper`, and the raw capture is kept untouched.
///
/// One visit to this screen can take several rooms. RoomPlan has no pause, only
/// `stop(pauseARSession:)`, so "another room" ends one capture and starts the next without
/// letting go of the AR session — which is what keeps adjacent rooms in a single coordinate
/// space, and is worth more to a whole-house model than anything inside one room.
struct ScanScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: ScanRequest

    @State private var controller = ScanController()
    @State private var renameLevel = false

    var body: some View {
        NavigationStack {
            Group {
                #if canImport(RoomPlan)
                if RoomCaptureSession.isSupported {
                    scanner
                } else {
                    unsupported
                }
                #else
                unsupported
                #endif
            }
            .safeAreaInset(edge: .bottom) { controls }
            .sheet(isPresented: $controller.showingResult) {
                CapturedRoomSheet(
                    controller: controller,
                    levelName: request.levelName,
                    renameLevel: $renameLevel,
                    consent: model.settings.photoNaming,
                    consentExplanation: consentExplanation,
                    decide: { setConsent($0) }
                ) { name in
                    add(named: name)
                } again: {
                    controller.scanAnother()
                } finish: {
                    finish()
                }
                .presentationDetents([.medium, .large])
            }
            .task(id: controller.pending?.identifier) { await suggestName() }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(controller.added.isEmpty ? "Cancel" : "Done") { finish() }
                }
            }
        }
        // On the stack, not on the scanner: SwiftUI honours one presentation per view, and
        // an alert sharing a view with the captured-room sheet silently suppressed it.
        .alert(
            "Scanning stopped",
            isPresented: .init(
                get: { controller.failure != nil },
                set: { if !$0 { controller.failure = nil } }
            )
        ) {
            Button("Try again") { controller.scanAnother() }
            Button("Give up", role: .cancel) { finish() }
        } message: {
            Text(controller.failure ?? "")
        }
        // A survey is done with the phone held up and barely touched for minutes at a time,
        // so the screen must not dim: the capture is lost the moment the display sleeps.
        .task { seedFixtureCaptureIfAsked() }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    /// Said in full, once, before anything leaves. The rest of the app never touches the
    /// network, so this cannot be allowed to happen quietly.
    private var consentExplanation: String {
        let modelName = model.settings.models.modelID(for: .inventory)
        return """
            HouseScan can send a few photographs taken during each scan to \(modelName) \
            through OpenRouter, to suggest a name for the room and list what is in it.

            They are photographs of the inside of your house, and they leave this device. \
            Everything else in HouseScan works offline.

            You can change this in Settings at any time, and you can name rooms yourself \
            either way.
            """
    }

    private var title: String {
        controller.added.isEmpty
            ? "Scan \(request.levelName)"
            : "\(controller.added.count) scanned"
    }

    #if canImport(RoomPlan)
    private var scanner: some View {
        // The controls belong to the screen, not to the camera view: see `controls`.
        RoomCaptureContainer(controller: controller).ignoresSafeArea()
    }

    /// The functional layer: controls floating over the camera, so they are glass.
    ///
    /// Attached to the screen rather than to the camera view, so that a captured room is
    /// still reachable where RoomPlan does not run — which is also what lets the flow be
    /// tested without a LiDAR device.
    @ViewBuilder
    private var controls: some View {
        VStack(spacing: Theme.Space.row) {
            if controller.phase == .processing {
                HStack(spacing: Theme.Space.snug) {
                    ProgressView()
                    Text("Working out the room…")
                }
                .padding(.horizontal, Theme.Space.section)
                .padding(.vertical, Theme.Space.row)
                .glassEffect(.regular, in: .capsule)
            } else if controller.phase == .reviewing {
                // The room is captured and waiting to be named. This is a way back to it
                // rather than a disabled button: whatever stops the sheet appearing, being
                // stranded on a finished scan with no control that does anything is the
                // one outcome this screen must not have.
                Button("Review room", systemImage: "list.bullet.rectangle") {
                    controller.showingResult = true
                }
                .buttonStyle(.glassProminent)
                .tint(Theme.measured)
                .controlSize(.large)
            } else if RoomCaptureSession.isSupported {
                Button("Finish this room", systemImage: "checkmark") {
                    controller.finishRoom()
                }
                .buttonStyle(.glassProminent)
                .tint(Theme.measured)
                .controlSize(.large)
                .disabled(controller.phase != .scanning)
            }
        }
        .padding(.bottom, Theme.Space.chapter)
        .animation(.default, value: controller.phase)
    }
    #endif

    private var unsupported: some View {
        EmptyState(
            icon: "iphone.gen3.slash",
            title: "Needs a LiDAR iPhone",
            message: "Room scanning uses the LiDAR sensor on iPhone Pro models. Everything "
                + "else in HouseScan — readings, the adjustment, the exports — works on this "
                + "device, and the demonstration house is already loaded."
        )
        .padding(Theme.Space.section)
    }

    #if canImport(RoomPlan)
    /// Asks the vision model what the room is, if it is allowed to.
    private func suggestName() async {
        guard controller.pending != nil, !controller.pendingPhotos.isEmpty else { return }

        // Not asked yet, or refused: the sheet shows the request in context, next to the
        // room it would describe, rather than as a modal over a modal.
        guard model.settings.photoNaming.isAllowed else { return }

        controller.suggesting = true
        defer { controller.suggesting = false }

        let service = InventoryService(settings: model.settings)
        let snapshot = controller.pending
        let level = model.display.levels.first { $0.name == request.levelName }
        let context = InventoryPromptBuilder().context(
            floorAreaSquareMetres: nil,
            wallCount: snapshot?.walls.count ?? 0,
            doorCount: snapshot?.doors.count ?? 0,
            windowCount: snapshot?.windows.count ?? 0,
            detectedObjects: snapshot?.objects.map(\.category) ?? [],
            levelName: request.levelName,
            otherRoomsOnLevel: level?.rooms.map(\.name) ?? []
        )

        let (outcome, entries) = await service.describe(
            images: controller.pendingPhotos,
            context: context,
            roomID: nil,
            roomName: nil,
            levelID: level?.id,
            ledger: model.project.ledger
        )
        // Every call is recorded whether it worked or not: a ledger that only shows
        // successes understates what the project cost.
        if !entries.isEmpty {
            model.update { project in
                for entry in entries { project.ledger.record(entry) }
            }
        }
        switch outcome {
        case .suggestion(let result, _):
            controller.suggestion = result
        case .notAttempted(let reason):
            controller.suggestionNote = reason
        case .failed(let message):
            controller.suggestionNote = message
        }
    }

    private func setConsent(_ consent: PhotoNamingConsent) {
        model.updateSettings { $0.photoNaming = consent }
        if consent == .allowed { Task { await suggestName() } }
    }

    private func add(named name: String) {
        guard let snapshot = controller.pending else { return }
        let photos = controller.pendingPhotos
        let notes = controller.suggestion?.inventoryNotes() ?? []
        let hint = controller.suggestion?.levelHint
        let shouldRename = renameLevel
        controller.pending = nil
        controller.pendingPhotos = []

        model.update { project in
            var room = CanonicalMapper().room(from: snapshot, name: name)
            room.inventoryNotes = notes
            room.photos = Self.write(photos, forRoom: room.id, project: project,
                                     store: model.store, usedForInventory: !notes.isEmpty)
            if let index = project.levels.firstIndex(where: { $0.name == request.levelName }) {
                project.levels[index].rooms.append(room)
                if shouldRename, let kind = hint?.kind {
                    project.levels[index].name = kind.suggestedName
                }
            } else {
                var level = Level(name: request.levelName, elevation: 0, rooms: [room])
                if shouldRename, let kind = hint?.kind { level.name = kind.suggestedName }
                project.levels.append(level)
            }
        }
        controller.added.append(name)
        controller.suggestion = nil
        renameLevel = false
    }

    /// Writes the scan's photographs into the project package.
    ///
    /// Kept because the suggestion can be asked for again later, and because a survey that
    /// says "sofa, two chairs" is worth more when the photograph behind it is still there.
    private static func write(
        _ photos: [Data], forRoom id: RoomID, project: Project,
        store: DocumentStore, usedForInventory: Bool
    ) -> [RoomPhoto] {
        guard !photos.isEmpty else { return [] }
        let directory = store.capturesDirectory(for: project)
            .appendingPathComponent(id.raw.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true
        )
        var out: [RoomPhoto] = []
        for (index, data) in photos.enumerated() {
            let name = "photo-\(index + 1).jpg"
            let url = directory.appendingPathComponent(name)
            guard (try? data.write(to: url, options: .atomic)) != nil else { continue }
            out.append(RoomPhoto(
                filename: "captures/\(id.raw.uuidString)/\(name)",
                usedForInventory: usedForInventory
            ))
        }
        return out
    }
    #endif

    /// Puts a fixture room into the controller so the captured-room sheet can be tested
    /// without a LiDAR device. Reachable only through a launch argument.
    private func seedFixtureCaptureIfAsked() {
        guard LaunchOptions.current.simulateCapture, controller.pending == nil else { return }
        guard let level = SyntheticHouse.specification.first,
              let spec = level.rooms.first else { return }
        controller.didCapture(
            FixtureBuilder.snapshot(for: spec, levelName: level.name, storyIndex: 0)
        )
    }

    private func finish() {
        #if canImport(RoomPlan)
        controller.tearDown()
        #endif
        dismiss()
    }
}
