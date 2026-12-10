import SwiftUI
import UIKit
import HouseScanCore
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
@MainActor
@Observable
final class ScanController {
    enum Phase: Equatable { case scanning, processing, reviewing }

    var phase: Phase = .scanning
    /// The room just captured, waiting to be named and kept.
    var pending: RawRoomSnapshot?
    /// Names of the rooms kept on this visit.
    var added: [String] = []
    var failure: String?
    var showingResult = false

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

    #if canImport(RoomPlan)
    /// Held so the buttons can stop and restart it. Owned by the view that creates it.
    weak var session: RoomCaptureSession?
    /// The AR session underneath RoomPlan, kept so frames can be sampled from it.
    ///
    /// Stored from the main actor when the view is made, rather than taken from the
    /// delegate callback: `RoomCaptureSession` is not `Sendable`, so the one that arrives
    /// on RoomPlan's own queue cannot cross back here.
    weak var arSession: ARSession?

    /// Takes a photograph if the sampler wants one. Cheap enough to call on every update.
    func sampleFrame() {
        guard phase == .scanning, let arSession else { return }
        sampler.consider(arSession, orientation: UIDevice.current.orientation)
    }

    func finishRoom() {
        guard phase == .scanning else { return }
        phase = .processing
        // The AR session stays up: it is the only thing holding adjacent rooms in one
        // coordinate space, and tearing it down between rooms would make each room an
        // island that the adjustment then has to guess the position of.
        session?.stop(pauseARSession: false)
    }

    func scanAnother() {
        failure = nil
        pending = nil
        suggestion = nil
        suggestionNote = nil
        pendingPhotos = []
        sampler.reset()
        showingResult = false
        phase = .scanning
        var configuration = RoomCaptureSession.Configuration()
        configuration.isCoachingEnabled = true
        session?.run(configuration: configuration)
    }

    func tearDown() {
        session?.stop(pauseARSession: true)
    }

    func didCapture(_ snapshot: RawRoomSnapshot) {
        pending = snapshot
        // Taken before the sampler is reset for the next room: these are the photographs of
        // the room just captured, and nothing else will have a claim on them.
        pendingPhotos = sampler.frames
        sampler.reset()
        phase = .reviewing
        showingResult = true
    }

    func didFail(_ error: Error) {
        phase = .scanning
        failure = Self.explain(error)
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
        let view = RoomCaptureView(frame: .zero)
        view.captureSession.delegate = context.coordinator
        view.delegate = context.coordinator
        controller.session = view.captureSession
        controller.arSession = view.captureSession.arSession
        var configuration = RoomCaptureSession.Configuration()
        configuration.isCoachingEnabled = true
        view.captureSession.run(configuration: configuration)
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

    /// Called continuously while scanning, which makes it the natural place to take a
    /// photograph: no timer to manage, and the frames arrive spread across the whole room
    /// rather than bunched at one wall.
    nonisolated func captureSession(
        _ session: RoomCaptureSession, didUpdate room: CapturedRoom
    ) {
        let controller = self.controller
        Task { @MainActor in controller.sampleFrame() }
    }

    nonisolated func captureSession(
        _ session: RoomCaptureSession, didEndWith data: CapturedRoomData, error: Error?
    ) {
        guard let error else { return }
        let controller = self.controller
        Task { @MainActor in controller.didFail(error) }
    }
}

extension ScanController {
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
