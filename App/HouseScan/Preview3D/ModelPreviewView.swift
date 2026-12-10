import SwiftUI
import SceneKit
import HouseScanCore

/// The house in three dimensions.
///
/// Built by handing the USDZ exporter's output straight to SceneKit, so what you turn
/// around on screen is byte-for-byte what the Export tab hands to someone else. A separate
/// on-screen geometry builder would be a second thing to keep in step, and the first time
/// it drifted the preview would start lying.
struct ModelPreviewView: View {
    @Environment(AppModel.self) private var model
    var level: Level?

    @State private var scene: SCNScene?
    @State private var showsFurniture = true
    @State private var failure: String?

    var body: some View {
        ZStack {
            if let scene {
                SceneView(
                    scene: scene,
                    options: [.allowsCameraControl, .autoenablesDefaultLighting]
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
        .navigationTitle(level?.name ?? "3D model")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Toggle(isOn: $showsFurniture) {
                    Label("Furniture", systemImage: "sofa")
                }
                .toggleStyle(.button)
            }
        }
        .task(id: showsFurniture) { await build() }
    }

    private func build() async {
        let project = projectToShow
        let furniture = showsFurniture
        do {
            let url = try await Task.detached(priority: .userInitiated) { () -> URL in
                let data = USDZExporter().usdz(for: project, includeFurniture: furniture)
                let url = URL.temporaryDirectory
                    .appendingPathComponent("preview-\(furniture).usdz")
                try data.write(to: url, options: .atomic)
                return url
            }.value
            scene = try SCNScene(url: url)
            scene?.background.contents = UIColor.systemBackground
        } catch {
            failure = error.localizedDescription
        }
    }

    /// One level, or the whole house.
    private var projectToShow: Project {
        guard let level else { return model.display }
        var trimmed = model.display
        trimmed.levels = [level]
        return trimmed
    }
}
