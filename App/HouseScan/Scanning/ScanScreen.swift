import SwiftUI
import HouseScanCore
#if canImport(RoomPlan)
import RoomPlan
import ARKit
#endif

/// Scanning a room with RoomPlan.
///
/// RoomPlan needs a LiDAR device, so on a simulator — and on any iPhone without the sensor —
/// this screen explains the requirement rather than presenting a camera that cannot work.
/// The capture itself is a thin adapter: everything RoomPlan returns is converted straight
/// into the app's own model by `CanonicalMapper`, and the raw capture is kept untouched.
struct ScanScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: ScanRequest

    var body: some View {
        NavigationStack {
            Group {
                #if canImport(RoomPlan)
                if RoomCaptureSession.isSupported {
                    RoomCaptureContainer(levelName: request.levelName) { snapshot in
                        add(snapshot)
                    }
                    .ignoresSafeArea()
                } else {
                    unsupported
                }
                #else
                unsupported
                #endif
            }
            .navigationTitle("Scan \(request.levelName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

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

    private func add(_ snapshot: RawRoomSnapshot) {
        model.update { project in
            let name = "Room \(project.levels.flatMap(\.rooms).count + 1)"
            let room = CanonicalMapper().room(from: snapshot, name: name)
            if let index = project.levels.firstIndex(where: { $0.name == request.levelName }) {
                project.levels[index].rooms.append(room)
            } else {
                project.levels.append(
                    Level(name: request.levelName, elevation: 0, rooms: [room])
                )
            }
        }
        dismiss()
    }
}

#if canImport(RoomPlan)
/// Hosts `RoomCaptureView` and reports the finished room.
///
/// The session is kept running across rooms by the coordinator rather than torn down each
/// time, so ARKit's world origin — and with it the relationship between adjacent rooms —
/// survives walking through a doorway. That continuity is worth more to a whole-house model
/// than anything inside a single room.
struct RoomCaptureContainer: UIViewRepresentable {
    let levelName: String
    let onFinish: (RawRoomSnapshot) -> Void

    func makeCoordinator() -> RoomCaptureCoordinator {
        RoomCaptureCoordinator(onFinish: onFinish)
    }

    func makeUIView(context: Context) -> RoomCaptureView {
        let view = RoomCaptureView(frame: .zero)
        view.captureSession.delegate = context.coordinator
        view.delegate = context.coordinator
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
    nonisolated(unsafe) let onFinish: (RawRoomSnapshot) -> Void
    init(onFinish: @escaping (RawRoomSnapshot) -> Void) {
        self.onFinish = onFinish
        super.init()
    }

    /// Required by `NSCoding`, which `RoomCaptureViewDelegate` inherits. A delegate is
    /// never archived, so this cannot be reached.
    nonisolated required init?(coder: NSCoder) { nil }
    nonisolated func encode(with coder: NSCoder) {}

    nonisolated func captureView(
        shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?
    ) -> Bool { error == nil }

    /// RoomPlan calls this on an arbitrary queue, so the `CapturedRoom` is copied into a
    /// `Sendable` snapshot here and only the snapshot crosses back to the main actor.
    nonisolated func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
        guard error == nil else { return }
        let snapshot = RoomPlanAdapter.snapshot(from: processedResult)
        let finish = onFinish
        Task { @MainActor in finish(snapshot) }
    }
}
#endif
