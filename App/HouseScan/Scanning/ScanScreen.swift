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
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(controller.added.isEmpty ? "Cancel" : "Done") { finish() }
                }
            }
        }
        // A survey is done with the phone held up and barely touched for minutes at a time,
        // so the screen must not dim: the capture is lost the moment the display sleeps.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private var title: String {
        controller.added.isEmpty
            ? "Scan \(request.levelName)"
            : "\(controller.added.count) scanned"
    }

    #if canImport(RoomPlan)
    private var scanner: some View {
        ZStack(alignment: .bottom) {
            RoomCaptureContainer(controller: controller).ignoresSafeArea()
            controls
        }
        .sheet(isPresented: $controller.showingResult) {
            CapturedRoomSheet(controller: controller) { name in
                add(named: name)
            } again: {
                controller.scanAnother()
            } finish: {
                finish()
            }
            .presentationDetents([.medium])
        }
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
    }

    /// The functional layer: controls floating over the camera, so they are glass.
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
            } else {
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
    private func add(named name: String) {
        guard let snapshot = controller.pending else { return }
        controller.pending = nil
        model.update { project in
            let room = CanonicalMapper().room(from: snapshot, name: name)
            if let index = project.levels.firstIndex(where: { $0.name == request.levelName }) {
                project.levels[index].rooms.append(room)
            } else {
                project.levels.append(
                    Level(name: request.levelName, elevation: 0, rooms: [room])
                )
            }
        }
        controller.added.append(name)
    }
    #endif

    private func finish() {
        #if canImport(RoomPlan)
        controller.tearDown()
        #endif
        dismiss()
    }
}
