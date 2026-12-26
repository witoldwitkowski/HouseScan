import SwiftUI
import UIKit
import HouseScanCore
import AVFoundation
#if canImport(RoomPlan)
import RoomPlan
import ARKit
#endif

/// Drives one visit to the scanner, across however many rooms it takes.
///
/// RoomPlan offers no pause. `stop(pauseARSession: false)` ends a capture while leaving the
/// AR session running, so the next `run` picks up in the same coordinate space — that is
/// what "scan another room" does here, and why walking through a doorway does not cost the
/// relationship between the two rooms.
///
/// Across visits the same thing is done with a saved `ARWorldMap`: the visit starts in
/// `.locating` until the phone recognises where it is, and only then does RoomPlan run, on
/// the same AR session. The session therefore belongs to this controller, not to RoomPlan.
@MainActor
@Observable
final class ScanController {
    enum Phase: Equatable {
        case preparing
        /// The camera was refused, and only Settings can change that.
        case needsCamera
        /// Working out where the phone is in the house, from an earlier visit's map.
        case locating
        case scanning, processing, reviewing
        /// The room is captured, and more photographs of it are being taken.
        case photographing
    }

    var phase: Phase = .preparing
    /// The room just captured, waiting to be named and kept.
    var pending: RawRoomSnapshot?
    /// Names of the rooms kept on this visit.
    var added: [String] = []
    var failure: String?
    var showingResult = false
    /// The camera has been started on this visit.
    private(set) var hasStarted = false
    /// Something RoomPlan complained about while still producing a room.
    var captureNote: String?

    /// The coordinate frame this visit is working in. Rooms sharing one are lined up.
    private(set) var frameID = UUID()
    /// This visit picked up from an earlier one, rather than starting somewhere new.
    private(set) var isLinedUp = false
    /// Takes the saved map's coordinates to this visit's frame.
    private(set) var frameFromMap: Mat4?
    /// Pause, please: something here has no sharp photograph yet.
    private(set) var holdStill = false
    /// The pause was used. Shown briefly, so that stopping feels worthwhile.
    private(set) var gotIt = false
    /// What the captured room's photographs show and what they miss. Nil until worked out.
    private(set) var coverage: PhotoCoverage?
    /// The scan has grown to where another would be more accurate.
    private(set) var isLarge = false
    /// What happened during the scan that is worth having when one comes out wrong. Kept
    /// with the room, on the device.
    private(set) var log: [String] = []

    /// The map being looked for.
    private(set) var locatingMap: SavedWorldMap?
    /// Looking has gone on long enough that it may not work.
    private(set) var locatingIsSlow = false

    /// Photographs taken during the capture just finished, for naming the room.
    let sampler = FrameSampler()
    /// What the vision model made of them. Nil until it answers, or for good if it is not
    /// asked — no key, no consent, no network.
    var suggestion: InventoryResult?
    var suggesting = false
    /// Why no suggestion was made, when that is worth saying rather than hiding.
    var suggestionNote: String?
    /// Photographs kept with the room, written into the package when it is saved.
    var pendingPhotos: [Data] = []
    /// Photographs with poses, for the walls.
    var pendingShots: [SurfaceShot] = []

    /// Called the moment a room exists, so it can be put on disk before it is named.
    @ObservationIgnored var onCapture: (() -> Void)?

    /// Puts back a room that was captured on an earlier visit and never kept.
    func restore(_ draft: CaptureDraft) {
        pending = draft.header.snapshot
        frameID = draft.header.frameID
        frameFromMap = draft.header.frameFromMap
        pendingPhotos = draft.photos
        pendingShots = draft.shots
        phase = .reviewing
        showingResult = true
        Task { await judgePhotographs() }
    }

    /// Hands over a room with no scanner involved, for the simulator.
    func seed(_ snapshot: RawRoomSnapshot, shots: [SurfaceShot]) {
        pendingShots = shots
        pending = snapshot
        phase = .reviewing
        showingResult = true
        onCapture?()
        Task { await judgePhotographs() }
    }

    /// Works out what the photographs show. A fraction of a second, off the main thread.
    private func judgePhotographs(with extra: [SurfaceFrame] = []) async {
        guard let snapshot = pending else { return }
        let frames = pendingShots.map(\.frame) + extra
        let judged = await Task.detached(priority: .userInitiated) {
            PhotoCoverage(room: CanonicalMapper().room(from: snapshot, name: ""), frames: frames)
        }.value
        guard pending?.identifier == snapshot.identifier else { return }
        coverage = judged
    }

    #if canImport(RoomPlan)
    @ObservationIgnored let arSession = ARSession()
    /// Held so the buttons can stop and restart it. Owned by the view that creates it.
    @ObservationIgnored weak var session: RoomCaptureSession?
    @ObservationIgnored private let recorder = SurfaceRecorder()
    @ObservationIgnored private var photographsSurfaces = true
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private var lastError: Error?
    /// The map as it stood when the last room was finished. Taken then because the session
    /// may already be shut down by the time the room is named.
    @ObservationIgnored private var settling: Task<Data?, Never>?

    // Keeping one frame across rooms: see `FrameContinuity`.
    /// Session coordinates go through this to join the rooms before.
    @ObservationIgnored private var frameFromWorld = Mat4.identity
    /// An anchor left behind, and where it is in the visit's frame.
    @ObservationIgnored private var marker: (id: UUID, inFrame: Mat4)?
    /// Features of the last map, in the visit's frame.
    @ObservationIgnored private var framePoints: [UInt64: Point3] = [:]
    /// Something has already been scanned in this frame, so there is something to match.
    @ObservationIgnored private var hasPrevious = false
    @ObservationIgnored private var jump = JumpWatch()
    @ObservationIgnored private var size = ScanSize()
    @ObservationIgnored private var relation = Mat4.identity
    /// The last room's place has been worked out, or given up on.
    @ObservationIgnored private var isSettled = true
    /// A map of the last room exists, so a later visit can pick up from it.
    @ObservationIgnored private(set) var hasMap = false
    /// This room could not be joined to the ones before it.
    @ObservationIgnored private(set) var lost = false
    /// Read off at the moment the room was finished, before RoomPlan does anything more.
    @ObservationIgnored private var ending: Ending?

    private struct Ending {
        var here: Mat4
        var markerSays: Mat4?
        var jumped: Bool
        var shots: [SurfaceShot]
        /// Left where the room ended, to be found again from the next.
        var marker: UUID
    }

    // MARK: Starting

    /// Opens the camera and either starts scanning or starts looking for `map`.
    func begin(resuming map: (SavedWorldMap, URL)?, photographsSurfaces: Bool) async {
        self.photographsSurfaces = photographsSurfaces
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            phase = .needsCamera
            return
        }
        hasStarted = true
        if let map { await locate(map.0, at: map.1) } else { startFresh() }
    }

    /// Looks for the place a saved map was made.
    func locate(_ map: SavedWorldMap, at url: URL) async {
        locatingMap = map
        locatingIsSlow = false
        phase = .locating
        guard let world = await Self.loadMap(url) else {
            // An unreadable map is not the user's problem to solve; the room will be set
            // beside the others and can be lined up by hand.
            startFresh()
            return
        }
        guard phase == .locating, locatingMap == map else { return }
        let configuration = ARWorldTrackingConfiguration()
        configuration.initialWorldMap = world.map
        arSession.run(configuration, options: [.resetTracking, .removeExistingAnchors])

        watching?.cancel()
        watching = Task { [weak self] in
            let began = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled, self.phase == .locating else { return }
                // `.normal` only comes after a match: until then ARKit reports
                // `.limited(.relocalizing)`. The first second is skipped because the state
                // can still be left over from before `run`.
                if Date().timeIntervalSince(began) > 1,
                   let frame = self.arSession.currentFrame,
                   case .normal = frame.camera.trackingState {
                    self.frameID = map.frameID
                    self.isLinedUp = true
                    let toFrame = map.frameFromMap ?? .identity
                    self.frameFromWorld = toFrame
                    self.framePoints = world.points.mapValues { toFrame.apply($0) }
                    self.hasPrevious = true
                    self.jump = JumpWatch()
                    self.leaveMarker(at: frame.camera.transform)
                    self.note("recognised \(map.lastRoomName)")
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    self.startScanning()
                    return
                }
                self.locatingIsSlow = Date().timeIntervalSince(began) > 20
            }
        }
    }

    /// Scans in a coordinate frame of its own.
    func startFresh() {
        watching?.cancel()
        locatingMap = nil
        isLinedUp = false
        frameID = UUID()
        frameFromWorld = .identity
        framePoints = [:]
        marker = nil
        hasPrevious = false
        jump = JumpWatch()
        // Out of relocalising, if it was: RoomPlan would otherwise inherit a session that
        // is still searching and report that tracking had failed.
        arSession.run(ARWorldTrackingConfiguration(),
                      options: [.resetTracking, .removeExistingAnchors])
        startScanning()
    }

    /// The capture view appears in this phase and runs RoomPlan on `arSession`.
    private func startScanning() {
        phase = .scanning
        ending = nil
        holdStill = false
        isLarge = false
        size = ScanSize()
        watching?.cancel()
        watching = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, !Task.isCancelled else { return }
                // Between rooms too: that is when the origin moves.
                self.lookWhereWeAre()
                guard self.phase == .scanning else { continue }
                let orientation = UIDevice.current.orientation
                self.sampler.consider(self.arSession, orientation: orientation)
                guard self.photographsSurfaces else { continue }
                if await self.recorder.consider(self.arSession, orientation: orientation) {
                    self.thankForStillness()
                }
                let wants = self.recorder.wantsStillness
                if self.holdStill != wants { self.holdStill = wants }
            }
        }
    }

    private func lookWhereWeAre() {
        guard let frame = arSession.currentFrame else { return }
        let here = RoomPlanAdapter.matrix(frame.camera.transform).translation
        let before = jump.jumped
        jump.look(at: here, time: frame.timestamp)
        if jump.jumped, !before { note("the origin moved: camera now at \(Self.text(here))") }
        guard phase == .scanning else { return }
        size.look(at: here)
        if size.isLarge, !isLarge {
            isLarge = true
            note("large: \(Int(size.walked)) m walked")
        }
    }

    private func thankForStillness() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        gotIt = true
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            self?.gotIt = false
        }
    }

    private func note(_ line: String) {
        log.append("\(Date().formatted(.iso8601)) \(line)")
    }

    private static func text(_ p: Point3) -> String {
        String(format: "(%.2f, %.2f, %.2f)", p.x, p.y, p.z)
    }

    // MARK: One room

    func finishRoom() {
        guard phase == .scanning else { return }
        noteEnding()
        phase = .processing
        // The AR session stays up: it is the only thing holding adjacent rooms in one
        // coordinate space, and tearing it down between rooms would make each room an
        // island that the adjustment then has to guess the position of.
        session?.stop(pauseARSession: false)
        expectResult(within: 45)
    }

    /// The app is leaving the screen, which ends the camera. Finishing keeps what there is;
    /// carrying on would lose it.
    func interrupted() {
        guard phase == .scanning else { return }
        captureNote = "The scan was cut short when HouseScan left the screen. This is what "
            + "it had by then."
        finishRoom()
    }

    /// Back on screen. The clock ran while the app was suspended, so the wait starts over.
    func resumed() {
        if phase == .processing, pending == nil, failure == nil { expectResult(within: 20) }
    }

    func scanAnother() {
        failure = nil
        pending = nil
        suggestion = nil
        suggestionNote = nil
        captureNote = nil
        coverage = nil
        log = []
        hasMap = false
        lastError = nil
        pendingPhotos = []
        pendingShots = []
        sampler.reset()
        recorder.reset()
        showingResult = false
        startScanning()
        session?.run(configuration: Self.configuration)
    }

    static var configuration: RoomCaptureSession.Configuration {
        var configuration = RoomCaptureSession.Configuration()
        configuration.isCoachingEnabled = true
        return configuration
    }

    func tearDown() {
        watching?.cancel()
        deadline?.cancel()
        session?.stop(pauseARSession: true)
        arSession.pause()
    }

    func didCapture(_ snapshot: RawRoomSnapshot) {
        // A result can straggle in after the user has given up on it and begun again.
        guard phase == .processing || failure != nil else { return }
        deadline?.cancel()
        failure = nil
        if let lastError { captureNote = Self.explain(lastError) }
        lastError = nil
        // Taken before the recorders are reset for the next room: these are the photographs
        // of the room just captured, and nothing else will have a claim on them.
        noteEnding()
        pendingPhotos = sampler.frames
        let ending = self.ending
        sampler.reset()
        recorder.releaseAnchors(from: arSession)
        recorder.reset()
        note("captured \(snapshot.walls.count) walls, \(ending?.shots.count ?? 0) photographs, "
             + "\(Int(size.walked)) m walked, camera \(Self.camera)")
        // Straight away on what the marker says, so the room is on disk; then again once the
        // map has been read, which knows better.
        file(snapshot, ending, points: nil, isNew: true)
        phase = .reviewing
        showingResult = true
        onCapture?()

        let session = arSession
        isSettled = false
        settling = Task { [weak self] in
            let map = await Self.captureMap(from: session)
            guard let self, !self.isSettled else { return nil }
            // The origin may have moved once more between the finish and the map.
            var mapFromRoom = Mat4.identity
            if let ending, let there = map?.anchors[ending.marker] {
                let shift = there * ending.here.rigidInverse
                if !shift.isNearly(.identity, at: ending.here.translation) { mapFromRoom = shift }
            }
            if self.hasPrevious, let map {
                let points = self.framePoints
                var fit = await Task.detached { RigidFit.between(map.points, points) }.value
                if let found = fit { fit?.transform = found.transform * mapFromRoom }
                guard !self.isSettled else { return nil }
                self.note("map: \(map.points.count) points, \(fit?.agreeing ?? 0) agree "
                          + "(\(Int((fit?.share ?? 0) * 100))%)")
                self.file(snapshot, ending, points: fit)
            }
            self.moveOn(from: ending, map: map, mapFromRoom: mapFromRoom)
            self.hasMap = map?.data != nil
            self.isSettled = true
            self.onCapture?()
            await self.judgePhotographs()
            return map?.data
        }
    }

    /// Which cameras ARKit would offer, for the record. On every iPhone so far it is the
    /// main one alone: the ultra-wide is used for tracking and cannot be asked for.
    private static var camera: String {
        Set(ARWorldTrackingConfiguration.supportedVideoFormats.map {
            $0.captureDeviceType.rawValue.replacingOccurrences(of: "AVCaptureDeviceTypeBuiltIn", with: "")
        }).sorted().joined(separator: "+")
    }

    // MARK: More photographs

    /// Whether the camera is still up and knows where it is relative to the room.
    var canPhotographMore: Bool {
        photographsSurfaces && hasStarted && pending != nil && !pendingShots.isEmpty && failure == nil
    }

    /// Goes back to the camera for what the photographs missed.
    ///
    /// RoomPlan is finished with the room; only the AR session is still running, and that is
    /// all a photograph needs.
    func photographMore() async {
        await settled()
        guard phase == .reviewing, canPhotographMore else { return }
        showingResult = false
        phase = .photographing
        recorder.reset(capacity: 48)
        if coverage == nil { await judgePhotographs() }
        watching?.cancel()
        watching = Task { [weak self] in
            var ticks = 0, judged = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, !Task.isCancelled else { return }
                self.lookWhereWeAre()
                guard self.phase == .photographing else { continue }
                if await self.recorder.consider(
                    self.arSession, orientation: UIDevice.current.orientation) {
                    self.thankForStillness()
                }
                let wants = self.recorder.wantsStillness
                if self.holdStill != wants { self.holdStill = wants }
                ticks += 1
                let now = self.recorder.shots.count
                if ticks % 5 == 0, now != judged {
                    judged = now
                    let before = self.coverage?.fraction ?? 0
                    await self.judgePhotographs(with: self.newShots().map(\.frame))
                    if (self.coverage?.fraction ?? 0) > before {
                        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                    }
                }
            }
        }
    }

    /// Back to the captured room, with the new photographs added to it.
    func finishPhotographing() {
        guard phase == .photographing else { return }
        let new = newShots()
        note("\(new.count) more photographs, now \(Int((coverage?.fraction ?? 0) * 100))% covered")
        pendingShots += new
        recorder.releaseAnchors(from: arSession)
        recorder.reset()
        holdStill = false
        phase = .reviewing
        showingResult = true
        onCapture?()
        Task { await judgePhotographs() }
    }

    /// From the session's coordinates now to the room's, by way of the anchor left where the
    /// room was finished. The origin is known to move just then.
    var roomFromWorld: Mat4? {
        guard let marker, let frame = arSession.currentFrame,
              let anchor = frame.anchors.first(where: { $0.identifier == marker.id })
        else { return nil }
        return marker.inFrame * RoomPlanAdapter.matrix(anchor.transform).rigidInverse
    }

    private func newShots() -> [SurfaceShot] {
        // Without the anchor there is no telling where they were taken from, and a photograph
        // laid in the wrong place is worse than a gap.
        guard let move = roomFromWorld else { return [] }
        return recorder.settledShots(in: arSession).map { shot in
            var shot = shot
            shot.frame.transform = move * shot.frame.transform
            return shot
        }
    }

    // MARK: One frame across rooms

    /// Reads off everything that may change once RoomPlan starts processing.
    private func noteEnding() {
        guard ending == nil, let frame = arSession.currentFrame else { return }
        let here = RoomPlanAdapter.matrix(frame.camera.transform)
        let says = marker.flatMap { marker in
            frame.anchors.first { $0.identifier == marker.id }.map {
                marker.inFrame * RoomPlanAdapter.matrix($0.transform).rigidInverse
            }
        }
        let next = ARAnchor(name: "HouseScan marker", transform: frame.camera.transform)
        arSession.add(anchor: next)
        ending = Ending(here: here, markerSays: says, jumped: jump.jumped,
                        shots: recorder.settledShots(in: arSession), marker: next.identifier)
        jump.clear()
        holdStill = false
    }

    private func leaveMarker(at transform: simd_float4x4) {
        let anchor = ARAnchor(name: "HouseScan marker", transform: transform)
        arSession.add(anchor: anchor)
        marker = (anchor.identifier, frameFromWorld * RoomPlanAdapter.matrix(transform))
    }

    /// Puts the captured room into the visit's frame, or admits that it cannot.
    private func file(
        _ snapshot: RawRoomSnapshot, _ ending: Ending?, points: RigidFit?, isNew: Bool = false
    ) {
        var move = frameFromWorld
        if hasPrevious {
            let answer = FrameContinuity.resolve(
                previous: frameFromWorld, marker: ending?.markerSays, points: points,
                jumped: ending?.jumped ?? true, here: ending?.here.translation ?? Point3(0, 0, 0)
            )
            switch answer {
            case .known(let relation):
                move = relation
                lost = false
                note("joined to the rooms before; shift \(Self.text(relation.translation))")
            case .unknown:
                move = .identity
                lost = true
                note("could not be joined to the rooms before")
            }
        }
        relation = move
        // Settling can finish after the room was thrown away, which must not bring it back.
        guard isNew || pending?.identifier == snapshot.identifier else { return }
        pending = snapshot.moved(by: move)
        pendingShots = (ending?.shots ?? []).map { shot in
            var shot = shot
            shot.frame.transform = move * shot.frame.transform
            return shot
        }
    }

    /// Makes this room the one the next is measured against.
    private func moveOn(from ending: Ending?, map: CapturedMap?, mapFromRoom: Mat4) {
        if lost {
            // A frame of its own. The house screen then asks where it goes, which is the
            // honest answer; filing it with the others is how rooms ended up metres away.
            frameID = UUID()
            isLinedUp = false
            lost = false
        }
        frameFromWorld = relation
        let fromMap = relation * mapFromRoom.rigidInverse
        frameFromMap = fromMap
        if let map { framePoints = map.points.mapValues { fromMap.apply($0) } }
        if let ending { marker = (ending.marker, relation * ending.here) }
        hasPrevious = true
    }

    /// Waits until the room's place is as well known as it is going to be.
    ///
    /// ARKit does not promise to answer. After a while the room is kept on what the marker
    /// said, and the late answer is ignored.
    func settled() async {
        let deadline = Date().addingTimeInterval(12)
        while !isSettled, Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        guard !isSettled else { return }
        note("no map came")
        moveOn(from: ending, map: nil, mapFromRoom: .identity)
        isSettled = true
    }

    /// RoomPlan ended the capture itself. It usually still delivers a room, so the reason is
    /// held back and shown with it; only silence turns it into a failure.
    func didEnd(with error: Error) {
        guard phase == .scanning || phase == .processing else { return }
        noteEnding()
        lastError = error
        phase = .processing
        expectResult(within: 8)
    }

    func didFail(_ error: Error) {
        guard pending == nil else { return }
        deadline?.cancel()
        lastError = nil
        phase = .processing
        failure = Self.explain(error)
    }

    /// Nothing in RoomPlan promises an answer, and a spinner with no end is a dead end.
    private func expectResult(within seconds: Double) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled, self.phase == .processing, self.pending == nil
            else { return }
            self.didFail(self.lastError ?? NoAnswer())
        }
    }

    // MARK: World maps

    /// The map to save with the room just kept.
    func worldMap() async -> Data? { await settling?.value }

    private struct CapturedMap: Sendable {
        var data: Data?
        var points: [UInt64: Point3]
        var anchors: [UUID: Mat4]
    }

    private static func captureMap(from session: ARSession) async -> CapturedMap? {
        await withCheckedContinuation { continuation in
            session.getCurrentWorldMap { map, _ in
                // Taken apart in here: the map is not `Sendable`, these are.
                continuation.resume(returning: map.map { map in
                    CapturedMap(
                        data: try? NSKeyedArchiver.archivedData(
                            withRootObject: map, requiringSecureCoding: true),
                        points: points(of: map),
                        anchors: Dictionary(
                            map.anchors.map {
                                ($0.identifier, RoomPlanAdapter.matrix($0.transform))
                            }, uniquingKeysWith: { a, _ in a })
                    )
                })
            }
        }
    }

    private nonisolated static func points(of map: ARWorldMap) -> [UInt64: Point3] {
        let cloud = map.rawFeaturePoints
        return Dictionary(
            zip(cloud.identifiers, cloud.points).map {
                ($0, Point3(Double($1.x), Double($1.y), Double($1.z)))
            }, uniquingKeysWith: { a, _ in a })
    }

    private struct LoadedMap: @unchecked Sendable {
        let map: ARWorldMap
        let points: [UInt64: Point3]
    }

    private static func loadMap(_ url: URL) async -> LoadedMap? {
        await Task.detached(priority: .userInitiated) { () -> LoadedMap? in
            guard let data = try? Data(contentsOf: url),
                  let map = try? NSKeyedUnarchiver.unarchivedObject(
                      ofClass: ARWorldMap.self, from: data)
            else { return nil }
            return LoadedMap(map: map, points: points(of: map))
        }.value
    }

    /// Says what went wrong in the user's terms, and what to do about it.
    ///
    /// Every one of these used to be discarded silently, which is why a room that RoomPlan
    /// could not work out simply never appeared.
    static func explain(_ error: Error) -> String {
        guard let capture = error as? RoomCaptureSession.CaptureError else {
            return error.localizedDescription
        }
        switch capture {
        case .exceedSceneSizeLimit:
            return "This scan has grown too large for one session. Keep what you have, then "
                + "start another scan for the rest of the floor."
        case .worldTrackingFailure:
            return "The phone lost track of where it is. This usually means the light is "
                + "low or the walls are blank. Turn a light on, or scan a wall with "
                + "something on it, and try again."
        case .deviceTooHot:
            return "The phone is too warm to keep scanning. Let it cool for a few minutes — "
                + "the rooms you have already kept are safe."
        case .invalidARConfiguration:
            return "This device cannot run the scanner in its current state. Closing and "
                + "reopening HouseScan usually clears it."
        case .deviceNotSupported:
            return "Room scanning needs the LiDAR sensor on an iPhone Pro."
        case .internalError:
            return "The scanner stopped unexpectedly. Try the room again."
        @unknown default:
            return error.localizedDescription
        }
    }
    #endif

    /// A name to offer for a freshly captured room. The rule itself lives in the core
    /// package, where it is tested.
    func suggestedName(for snapshot: RawRoomSnapshot, existing: Int) -> String {
        snapshot.suggestedRoomName(existing: existing)
    }
}

#if canImport(RoomPlan)
/// Hosts `RoomCaptureView` and hands its session to the controller.
struct RoomCaptureContainer: UIViewRepresentable {
    let controller: ScanController

    func makeCoordinator() -> RoomCaptureCoordinator {
        RoomCaptureCoordinator(controller: controller)
    }

    func makeUIView(context: Context) -> RoomCaptureView {
        let view = RoomCaptureView(frame: .zero, arSession: controller.arSession)
        view.captureSession.delegate = context.coordinator
        view.delegate = context.coordinator
        controller.session = view.captureSession
        view.captureSession.run(configuration: ScanController.configuration)
        return view
    }

    func updateUIView(_ view: RoomCaptureView, context: Context) {}
}

/// `RoomCaptureViewDelegate` inherits `NSCoding`, and a nested type cannot satisfy it: its
/// Objective-C runtime name is not stable. Declared at file scope for that reason alone.
@MainActor
final class RoomCaptureCoordinator: NSObject, RoomCaptureViewDelegate,
                                    RoomCaptureSessionDelegate {
    let controller: ScanController

    init(controller: ScanController) {
        self.controller = controller
        super.init()
    }

    /// Required by `NSCoding`, which `RoomCaptureViewDelegate` inherits. A delegate is
    /// never archived, so this cannot be reached.
    nonisolated required init?(coder: NSCoder) { nil }
    nonisolated func encode(with coder: NSCoder) {}

    /// Always true: RoomPlan should process what it has even when it also reports a
    /// problem, because a room with three good walls is worth more than nothing, and the
    /// error is shown either way rather than thrown away.
    nonisolated func captureView(
        shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?
    ) -> Bool { true }

    /// RoomPlan calls this on an arbitrary queue, so the `CapturedRoom` is copied into a
    /// `Sendable` snapshot here and only the snapshot crosses back to the main actor.
    nonisolated func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
        let snapshot = RoomPlanAdapter.snapshot(from: processedResult)
        let controller = self.controller
        Task { @MainActor in
            // A room with nothing in it is a failure however RoomPlan reported it: saying
            // "captured" over an empty model would be the most misleading thing here.
            if snapshot.walls.isEmpty {
                controller.didFail(
                    error ?? ScanController.NoSurfaces()
                )
            } else {
                controller.didCapture(snapshot)
            }
        }
    }

    nonisolated func captureSession(
        _ session: RoomCaptureSession, didEndWith data: CapturedRoomData, error: Error?
    ) {
        guard let error else { return }
        let controller = self.controller
        Task { @MainActor in controller.didEnd(with: error) }
    }
}

/// The camera with nothing over it, for finding the place an earlier visit stopped.
struct LocatingCamera: UIViewRepresentable {
    let session: ARSession

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView(frame: .zero)
        view.session = session
        return view
    }

    func updateUIView(_ view: ARSCNView, context: Context) {}

    static func dismantleUIView(_ view: ARSCNView, coordinator: ()) {
        // The session outlives this view and must not be paused along with it.
        view.session = ARSession()
    }
}

extension ScanController {
    struct NoAnswer: LocalizedError {
        var errorDescription: String? {
            "The scanner did not come back with a room. Nothing you kept before this is "
            + "affected. Try the room again, a little more slowly."
        }
    }

    /// RoomPlan finished but found no walls — the usual outcome in a space too small or too
    /// cluttered for it to fit planes to.
    struct NoSurfaces: LocalizedError {
        var errorDescription: String? {
            "No walls were found. RoomPlan needs to see a few feet of each wall from a step "
            + "or two back, so cupboards and very small bathrooms often defeat it. Measure "
            + "the room with the laser instead — at that size it is the more accurate of "
            + "the two anyway."
        }
    }
}
#endif
