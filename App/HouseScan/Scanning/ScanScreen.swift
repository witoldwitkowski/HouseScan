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
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    let request: ScanRequest

    @State private var controller = ScanController()
    @State private var renameLevel = false
    @State private var confirmingExit = false
    @State private var showingTips = false
    @State private var mapWrittenFor: UUID?

    private var level: Level? { model.project.level(id: request.levelID) }
    private var levelName: String { level?.name ?? request.levelName }

    var body: some View {
        NavigationStack {
            Group {
                #if canImport(RoomPlan)
                if showingTips {
                    ScanTips {
                        UserDefaults.standard.set(true, forKey: Seen.scanTips)
                        showingTips = false
                        Task { await openCamera() }
                    }
                } else if controller.phase == .needsCamera {
                    cameraRefused
                } else if RoomCaptureSession.isSupported {
                    scanner
                } else {
                    unsupported
                }
                #else
                unsupported
                #endif
            }
            // No gap: the default one showed as a white line between the camera and the bar.
            .safeAreaInset(edge: .bottom, spacing: 0) { if !showingTips { controls } }
            .sheet(isPresented: $controller.showingResult) {
                CapturedRoomSheet(
                    controller: controller,
                    levelName: levelName,
                    defaultName: defaultName,
                    replacing: request.replacing != nil && controller.added.isEmpty,
                    canScanMore: canScan,
                    renameLevel: $renameLevel,
                    consent: model.settings.photoNaming,
                    consentExplanation: consentExplanation,
                    decide: { setConsent($0) }
                ) { name in
                    #if canImport(RoomPlan)
                    // A second or two at most: where the room goes is being worked out.
                    await controller.settled()
                    #endif
                    add(named: name)
                } discard: {
                    controller.pending = nil
                    model.discardDraft()
                } photograph: {
                    #if canImport(RoomPlan)
                    Task { await controller.photographMore() }
                    #endif
                } again: {
                    Task { await scanNext() }
                } finish: {
                    close()
                }
                .presentationDetents([.medium, .large])
            }
            .task(id: controller.pending?.identifier) { await suggestName() }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            // Black on a dark ceiling could not be read.
            .toolbarColorScheme(showsCamera ? .dark : nil, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // The photo round has its own way out, back to the room it belongs to.
                    if controller.phase != .photographing {
                        Button(controller.added.isEmpty ? "Cancel" : "Done") { leave() }
                    }
                }
            }
            .confirmationDialog(
                "Stop scanning this room?", isPresented: $confirmingExit,
                titleVisibility: .visible
            ) {
                Button("Stop and lose this room", role: .destructive) { close() }
                Button("Keep scanning", role: .cancel) {}
            } message: {
                Text(controller.added.isEmpty
                     ? "It has not been finished yet, so there is nothing to keep. To keep "
                       + "what you have, tap “Finish this room” instead."
                     : "The rooms you already kept are safe. This one has not been finished.")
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
            #if canImport(RoomPlan)
            Button("Try this room again") { controller.scanAnother() }
            #endif
            Button("Leave the scanner", role: .cancel) { close() }
        } message: {
            Text(controller.failure ?? "")
        }
        // A survey is done with the phone held up and barely touched for minutes at a time,
        // so the screen must not dim: the capture is lost the moment the display sleeps.
        .task { await start() }
        .onAppear {
            model.isScanning = true
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            model.isScanning = false
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: scenePhase) { _, phase in
            #if canImport(RoomPlan)
            if phase == .background { controller.interrupted() }
            if phase == .active { controller.resumed() }
            #endif
        }
    }

    // MARK: Starting and leaving

    private var canScan: Bool {
        #if canImport(RoomPlan)
        RoomCaptureSession.isSupported
        #else
        false
        #endif
    }

    private func start() async {
        controller.onCapture = { keepDraft() }
        if request.resumesDraft, let draft = model.store.loadDraft(in: model.project) {
            controller.restore(draft)
            return
        }
        if LaunchOptions.current.simulateCapture { await seedFixtureCapture(); return }
        #if canImport(RoomPlan)
        if LaunchOptions.current.scanTips
            || (canScan && !UserDefaults.standard.bool(forKey: Seen.scanTips)) {
            showingTips = true
            return
        }
        #endif
        await openCamera()
    }

    private func openCamera() async {
        #if canImport(RoomPlan)
        guard RoomCaptureSession.isSupported, controller.phase == .preparing else { return }
        await controller.begin(
            resuming: maps.first, photographsSurfaces: model.settings.photographsSurfaces
        )
        #endif
    }

    /// Earlier visits to this level that can still be picked up from.
    private var maps: [(SavedWorldMap, URL)] {
        (level?.resumableMaps ?? []).compactMap { map in
            let url = model.store.url(for: map.filename, in: model.project)
            return FileManager.default.fileExists(atPath: url.path) ? (map, url) : nil
        }
    }

    private func scanNext() async {
        #if canImport(RoomPlan)
        guard canScan else { close(); return }
        if request.resumesDraft, !controller.hasStarted {
            // A recovered room has no session behind it: this is where the visit begins.
            controller.showingResult = false
            controller.phase = .preparing
            await controller.begin(
                resuming: maps.first, photographsSurfaces: model.settings.photographsSurfaces
            )
        } else {
            // The next room is measured against this one, even if this one was discarded.
            await controller.settled()
            controller.scanAnother()
        }
        #endif
    }

    private func leave() {
        switch controller.phase {
        // A finished room is on disk already, and the house screen offers it back.
        case .preparing, .needsCamera, .locating, .reviewing, .photographing: close()
        case .scanning, .processing: canScan ? (confirmingExit = true) : close()
        }
    }

    private func close() {
        #if canImport(RoomPlan)
        controller.tearDown()
        #endif
        model.refreshDraft()
        dismiss()
    }

    private func keepDraft() {
        guard let snapshot = controller.pending else { return }
        let project = model.project
        let draft = CaptureDraft(
            header: .init(
                snapshot: snapshot, levelID: request.levelID,
                replacing: controller.added.isEmpty ? request.replacing : nil,
                // Filed under a frame of its own if it belongs to none yet.
                frameID: controller.lost ? UUID() : controller.frameID,
                frameFromMap: controller.frameFromMap, frames: controller.pendingShots.map(\.frame),
                photoCount: controller.pendingPhotos.count
            ),
            photos: controller.pendingPhotos, shots: controller.pendingShots
        )
        try? model.store.saveDraft(draft, in: project)
        model.refreshDraft()
        #if canImport(RoomPlan)
        // Written now rather than when the room is kept, so that a room recovered after a
        // crash can still be continued from.
        // A file per room, not per visit: an older map must not be replaced by one in other
        // coordinates until the room that says so has been kept.
        let id = snapshot.identifier
        guard id != mapWrittenFor else { return }
        mapWrittenFor = id
        Task {
            guard let data = await controller.worldMap() else { return }
            try? model.store.write(data, to: Self.mapPath(id), in: model.project)
        }
        #endif
    }

    private static func mapPath(_ capture: UUID) -> String { "maps/\(capture).arworldmap" }

    /// What to call the room if nobody says otherwise. Never a name already on the level:
    /// numbering used to restart on every visit, and a house collected three "Room 1"s.
    private var defaultName: String {
        if controller.added.isEmpty, let id = request.replacing,
           let room = model.project.room(id: id) { return room.name }
        let taken = Set((level?.rooms ?? []).map { $0.name.lowercased() })
        guard let snapshot = controller.pending else { return "Room" }
        let wanted = controller.suggestedName(for: snapshot, existing: level?.rooms.count ?? 0)
        guard taken.contains(wanted.lowercased()) else { return wanted }
        let stem = snapshot.sectionLabel == nil ? "Room" : wanted
        var n = 2
        while taken.contains("\(stem) \(n)".lowercased()) { n += 1 }
        return "\(stem) \(n)"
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

    private var showsCamera: Bool {
        #if canImport(RoomPlan)
        controller.hasStarted && !showingTips && controller.phase != .needsCamera
        #else
        false
        #endif
    }

    private var title: String {
        if controller.added.isEmpty, let id = request.replacing,
           let room = model.project.room(id: id) { return "Scan \(room.name) again" }
        return controller.added.isEmpty
            ? "Scan \(levelName)"
            : "\(controller.added.count) scanned"
    }

    #if canImport(RoomPlan)
    @ViewBuilder
    private var scanner: some View {
        // The controls belong to the screen, not to the camera view: see `controls`.
        switch controller.phase {
        case .preparing:
            ProgressView("Starting the camera")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .locating:
            LocatingCamera(session: controller.arSession).ignoresSafeArea()
        default:
            if !controller.hasStarted {
                // A recovered room has no camera behind it until another is scanned.
                Theme.paper.ignoresSafeArea()
            } else {
                // Stops above the bar: RoomPlan draws its small model along the bottom of
                // its own view, and anything floated there covers it.
                ZStack {
                    RoomCaptureContainer(controller: controller)
                    // On top of RoomPlan's view, not in place of it: taking that view away
                    // would end the session the next room depends on.
                    if controller.phase == .photographing {
                        PhotoRoundView(controller: controller)
                    }
                }
                .ignoresSafeArea(edges: [.top, .horizontal])
            }
        }
    }

    /// Where to stand, while the phone works out where it is.
    private var locatingCard: some View {
        VStack(alignment: .leading, spacing: Theme.Space.row) {
            HStack(spacing: Theme.Space.snug) {
                ProgressView()
                Text("Finding where you left off").font(Theme.Face.row.weight(.semibold))
            }
            Text(controller.locatingIsSlow
                 ? "Still looking. It needs to see things it saw last time, so moved furniture "
                   + "or different light can defeat it. You can carry on without it: the new "
                   + "rooms are set beside the old ones, and you line them up on the plan."
                 : "Go back to \(controller.locatingMap?.lastRoomName ?? "the last room"), hold "
                   + "the phone up and look slowly around it. New rooms will then join the "
                   + "ones you already have.")
                .font(Theme.Face.note)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if maps.count > 1 {
                    Menu("Another room") {
                        ForEach(maps, id: \.0.frameID) { map, url in
                            Button(map.lastRoomName) {
                                Task { await controller.locate(map, at: url) }
                            }
                        }
                    }
                }
                Spacer()
                Button("Scan without lining up") { controller.startFresh() }
            }
            .font(Theme.Face.row)
        }
        .padding(Theme.Space.section)
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.Radius.card))
        .padding(.horizontal, Theme.Space.section)
    }

    private var cameraRefused: some View {
        EmptyState(
            icon: "camera.fill",
            title: "HouseScan cannot use the camera",
            message: "Scanning needs it. Turn on Camera for HouseScan in Settings, then come "
                + "back here. Nothing it sees leaves your phone unless you ask for that.",
            actionTitle: "Open Settings",
            action: {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
        )
        .padding(Theme.Space.section)
    }

    /// The functional layer: controls floating over the camera, so they are glass.
    ///
    /// Attached to the screen rather than to the camera view, so that a captured room is
    /// still reachable where RoomPlan does not run — which is also what lets the flow be
    /// tested without a LiDAR device.
    @ViewBuilder
    private var controls: some View {
        VStack(spacing: Theme.Space.row) {
            if controller.phase == .locating {
                locatingCard
            } else if controller.phase == .processing {
                HStack(spacing: Theme.Space.snug) {
                    ProgressView()
                    Text("Working out the room…")
                }
                .padding(.horizontal, Theme.Space.section)
                .padding(.vertical, Theme.Space.row)
                .glassEffect(.regular, in: .capsule)
                .scanBar()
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
            } else if controller.phase == .photographing {
                VStack(spacing: Theme.Space.row) {
                    ScanHint(text: photographHint, icon: "camera.fill",
                             isUrgent: controller.holdStill)
                    Button("Done with photos", systemImage: "checkmark") {
                        controller.finishPhotographing()
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.measured)
                    .controlSize(.large)
                }
                .scanBar()
            } else if controller.phase == .scanning, RoomCaptureSession.isSupported {
                VStack(spacing: Theme.Space.row) {
                    ScanHint(text: hint, icon: hintIcon, isUrgent: controller.holdStill)
                    Button("Finish this room", systemImage: "checkmark") {
                        controller.finishRoom()
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Theme.measured)
                    .controlSize(.large)
                }
                .scanBar()
            }
        }
        .padding(.bottom, usesBar ? 0 : Theme.Space.chapter)
        .animation(.default, value: controller.phase)
    }

    private var usesBar: Bool {
        controller.phase == .scanning || controller.phase == .processing
            || controller.phase == .photographing
    }

    private var photographHint: String {
        if controller.holdStill { return "Hold still for a sharp photo" }
        let covered = controller.coverage?.fraction ?? 0
        let percent = covered.formatted(.percent.precision(.fractionLength(0)))
        if covered > 0.95 { return "\(percent) photographed. That is plenty." }
        return "\(percent) photographed. Point at the orange squares, pausing on each."
    }

    /// One thing at a time, the most pressing first.
    private var hint: String {
        if controller.holdStill { return "Hold still for a sharp photo" }
        if controller.gotIt { return "Got it. Carry on." }
        if controller.isLarge {
            return "Big scans drift. Finish here, then scan the rest as another room."
        }
        if controller.isLinedUp, controller.added.isEmpty { return "Picked up where you left off" }
        return controller.added.isEmpty
            ? "Go slowly around the walls. Tilt up to the ceiling and down to the floor."
            : "Walk into the next room and scan it the same way."
    }

    private var hintIcon: String? {
        if controller.holdStill { return "camera.fill" }
        if controller.gotIt { return "checkmark.circle.fill" }
        if controller.isLarge { return "arrow.triangle.branch" }
        return nil
    }
    #endif

    private var unsupported: some View {
        EmptyState(
            icon: "iphone.gen3.slash",
            title: "Needs a LiDAR iPhone",
            message: "Room scanning uses the LiDAR sensor on iPhone Pro models. Everything "
                + "else in HouseScan works on this device, and there is a sample house to "
                + "look around."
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
        let level = model.display.levels.first { $0.id == request.levelID }
        let context = InventoryPromptBuilder().context(
            floorAreaSquareMetres: nil,
            wallCount: snapshot?.walls.count ?? 0,
            doorCount: snapshot?.doors.count ?? 0,
            windowCount: snapshot?.windows.count ?? 0,
            detectedObjects: snapshot?.objects.map(\.category) ?? [],
            levelName: levelName,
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
        let shots = controller.pendingShots
        let frameID = controller.frameID
        let frameFromMap = controller.frameFromMap
        let hasMap = controller.hasMap
        let log = controller.log
        let notes = controller.suggestion?.inventoryNotes() ?? []
        let hint = controller.suggestion?.levelHint
        let shouldRename = renameLevel
        let replacing = controller.added.isEmpty ? request.replacing : nil
        controller.pending = nil
        controller.pendingPhotos = []
        controller.pendingShots = []

        model.update { project in
            var room = CanonicalMapper().room(from: snapshot, name: name)
            room.inventoryNotes = notes
            room.captureFrameID = frameID
            let id = replacing ?? room.id
            room.photos = Self.write(photos, forRoom: id, project: project,
                                     store: model.store, usedForInventory: !notes.isEmpty)
            room.surfaceFrames = Self.write(shots, forRoom: id, project: project,
                                            store: model.store)
            // The capture as RoomPlan gave it. Everything else can be worked out again from
            // this, and nothing can be worked out again without it.
            let raw = "captures/\(id.raw.uuidString)/capture-\(snapshot.identifier).json"
            if let data = try? JSONEncoder().encode(snapshot),
               (try? model.store.write(data, to: raw, in: project)) != nil {
                room.rawCaptureFilename = raw
            }

            if !log.isEmpty {
                try? model.store.write(
                    Data(log.joined(separator: "\n").utf8),
                    to: "captures/\(id.raw.uuidString)/scan-log.txt", in: project)
            }

            // By identity, not by name: renaming the level part-way through a visit used to
            // send the next room into a second level with the old name.
            let level = project.level(id: request.levelID)?.id
                ?? project.addLevel(named: request.levelName)
            project.place(room, on: level, replacing: replacing)
            project.planMissingMeasurements()
            // Without a map this visit cannot be picked up from, but an earlier one still can.
            let map = model.store.url(for: Self.mapPath(snapshot.identifier), in: project)
            guard let l = project.levelIndex(level) else { return }
            if hasMap || FileManager.default.fileExists(atPath: map.path) {
                project.levels[l].remember(SavedWorldMap(
                    frameID: frameID, filename: Self.mapPath(snapshot.identifier),
                    lastRoomName: name, frameFromMap: frameFromMap
                ))
            }
            if shouldRename, let kind = hint?.kind {
                project.renameLevel(level, to: kind.suggestedName)
            }
        }
        // Only once the room is safely in the saved model.
        if model.saveFailure == nil {
            model.discardDraft()
            model.store.pruneMaps(of: model.project)
            // A room scanned again leaves its old pictures behind.
            if replacing != nil { model.store.pruneCaptures(of: model.project) }
        }
        controller.added.append(name)
        controller.suggestion = nil
        renameLevel = false
    }

    private static func write(
        _ shots: [SurfaceShot], forRoom id: RoomID, project: Project, store: DocumentStore
    ) -> [SurfaceFrame] {
        shots.compactMap { shot in
            var frame = shot.frame
            frame.filename = "captures/\(id.raw.uuidString)/surface-\(frame.id).jpg"
            guard (try? store.write(shot.jpeg, to: frame.filename, in: project)) != nil
            else { return nil }
            return frame
        }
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
            // Named uniquely: scanning a room again must not write over pictures that the
            // last saved model still points at.
            let name = "photo-\(UUID().uuidString.prefix(8))-\(index + 1).jpg"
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
    private func seedFixtureCapture() async {
        guard controller.pending == nil,
              let level = SyntheticHouse.specification.first,
              let spec = level.rooms.first else { return }
        let snapshot = FixtureBuilder.snapshot(for: spec, levelName: level.name, storyIndex: 0)
        // Ray-traced "photographs" of the fixture, so laying them on its walls can be seen
        // working where there is no camera.
        let shots = await Task.detached(priority: .userInitiated) { () -> [SurfaceShot] in
            let room = CanonicalMapper().room(from: snapshot, name: spec.name)
            return SyntheticCamera.poses(in: room, count: 8).compactMap { frame in
                SyntheticCamera.photograph(frame, of: room).jpeg().map {
                    SurfaceShot(frame: frame, jpeg: $0)
                }
            }
        }.value
        controller.seed(snapshot, shots: shots)
    }
}

/// The line of advice above the Finish button.
private struct ScanHint: View {
    let text: String
    let icon: String?
    let isUrgent: Bool

    var body: some View {
        HStack(spacing: Theme.Space.snug) {
            if let icon { Image(systemName: icon).accessibilityHidden(true) }
            Text(text)
                .multilineTextAlignment(icon == nil ? .center : .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(isUrgent ? .headline : .subheadline.weight(.medium))
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, minHeight: 44)
        .accessibilityElement(children: .combine)
        .onChange(of: text) { _, new in AccessibilityNotification.Announcement(new).post() }
    }
}

private extension View {
    /// A solid strip under the camera picture. Not glass over it: see `RoomCaptureContainer`.
    /// Its height is steady so that the camera view does not resize as the advice changes.
    func scanBar() -> some View {
        self
            .frame(maxWidth: .infinity, minHeight: 120)
            .padding(.horizontal, Theme.Space.section)
            .padding(.vertical, Theme.Space.snug)
            .background { Color.black.ignoresSafeArea(edges: .bottom) }
            .environment(\.colorScheme, .dark)
    }
}
