import SceneKit
import SwiftUI
import HouseScanCore

/// Builds the 3D scene, for the screen you turn round and for the still picture of a floor.
///
/// Both come from the USDZ exporter's own output, so a picture cannot show a house that the
/// exported file does not contain.
enum ModelScene {
    nonisolated static func make(_ project: Project, paper: UIColor) throws -> SCNScene {
        let url = URL.temporaryDirectory.appendingPathComponent("preview-\(UUID()).usdz")
        defer { try? FileManager.default.removeItem(at: url) }
        try USDZExporter().usdz(for: project, includeFurniture: true)
            .write(to: url, options: .atomic)
        let scene = try SCNScene(url: url)
        dress(scene, paper: paper)
        return scene
    }

    /// Materials and light, for the screen only: the exported file carries no colours, and
    /// left bare it is white walls on a white page.
    private nonisolated static func dress(_ scene: SCNScene, paper: UIColor) {
        scene.background.contents = paper
        let colours: [String: UIColor] = [
            "structure": UIColor(white: 0.86, alpha: 1),
            "floors": UIColor(red: 0.74, green: 0.66, blue: 0.55, alpha: 1),
            "furniture": UIColor(red: 0.45, green: 0.62, blue: 0.68, alpha: 1),
        ]
        for (name, colour) in colours {
            // Every level has its own group of each name.
            for group in scene.rootNode.childNodes(passingTest: { n, _ in n.name == name }) {
                group.enumerateHierarchy { node, _ in
                    let material = SCNMaterial()
                    material.diffuse.contents = colour
                    material.lightingModel = .lambert
                    material.isDoubleSided = true
                    node.geometry?.materials = [material]
                }
            }
        }
        func light(_ type: SCNLight.LightType, _ intensity: CGFloat, _ angles: SCNVector3) {
            let node = SCNNode()
            node.light = SCNLight()
            node.light?.type = type
            node.light?.intensity = intensity
            node.eulerAngles = angles
            scene.rootNode.addChildNode(node)
        }
        // One key light off to a side, so that adjoining walls are never the same shade.
        light(.ambient, 450, SCNVector3Zero)
        light(.directional, 650, SCNVector3(-1.0, 0.6, 0))
    }

    /// Looks down into the rooms from one corner, just far enough back to see all of them.
    ///
    /// SceneKit's own choice stood on the floor and looked level, straight into a wall.
    ///
    /// - Parameter aspect: width over height of what it will be seen in.
    nonisolated static func camera(for project: Project, aspect: Double) -> SCNNode {
        let node = SCNNode()
        let camera = SCNCamera()
        // Fixed across, so that a view made taller shows more and cuts nothing off the sides.
        let half = tan(HouseScanCore.Angle.radians(20))
        camera.projectionDirection = .horizontal
        camera.fieldOfView = HouseScanCore.Angle.degrees(2 * atan(half * max(aspect, 0.3)))
        camera.automaticallyAdjustsZRange = true
        node.camera = camera

        let points = project.levels.flatMap { level in
            level.rooms.flatMap { room in
                RoomPlacer.corners(room).flatMap {
                    [PlanProjection.world($0, elevation: level.elevation),
                     PlanProjection.world($0, elevation: level.elevation + room.peakCeilingHeight)]
                }
            }
        }
        let tilt = HouseScanCore.Angle.radians(54), turn = HouseScanCore.Angle.radians(24)
        let back = SIMD3(cos(tilt) * sin(turn), sin(tilt), cos(tilt) * cos(turn))
        let right = SIMD3(cos(turn), 0, -sin(turn))
        let up = SIMD3(-sin(tilt) * sin(turn), cos(tilt), -sin(tilt) * cos(turn))
        func dot(_ a: SIMD3<Double>, _ p: Point3) -> Double { a.x * p.x + a.y * p.y + a.z * p.z }

        // For each way across the picture: the nearest place to stand, and where to centre,
        // that keeps every corner inside the edges.
        func fit(_ axis: SIMD3<Double>, _ half: Double) -> (centre: Double, distance: Double) {
            let high = points.map { dot(axis, $0) + half * dot(back, $0) }.max() ?? 1
            let low = points.map { dot(axis, $0) - half * dot(back, $0) }.min() ?? -1
            return ((high + low) / 2, (high - low) / (2 * half))
        }
        let tall = half * 0.9
        let x = fit(right, tall * max(aspect, 0.3)), y = fit(up, tall)
        let place = right * x.centre + up * y.centre + back * max(x.distance, y.distance, 1.5)
        node.position = SCNVector3(place.x, place.y, place.z)
        let ahead = place - back
        node.look(at: SCNVector3(ahead.x, ahead.y, ahead.z))
        return node
    }
}

/// Lays photographs one room at a time, whoever asks, and remembers the result.
///
/// Decoding one room's photographs takes over a hundred megabytes. Three floors drawing
/// their pictures at once would have the app killed.
actor PhotographStore {
    static let shared = PhotographStore()

    private final class Entry { let built: SurfacePhotographs.Built; init(_ b: SurfacePhotographs.Built) { built = b } }
    private let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.totalCostLimit = 160 << 20
        return cache
    }()

    /// - Parameter version: changes whenever the house is solved again.
    func panels(
        for room: Room, at index: Int, on level: Level, folder: URL, version: Int
    ) -> SurfacePhotographs.Built? {
        guard !Task.isCancelled else { return nil }
        let key = "\(folder.path)/\(room.id)/\(version)" as NSString
        if let known = cache.object(forKey: key) { return known.built }
        let built = autoreleasepool {
            SurfacePhotographs.build(room, at: index, on: level, folder: folder)
        }
        let bytes = built.panels.reduce(0) { $0 + $1.image.bytesPerRow * $1.image.height }
        cache.setObject(Entry(built), forKey: key, cost: bytes)
        return built
    }
}

/// A still picture of a floor in 3D: plain first, then with its photographs once they are laid.
struct ModelThumbnail: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let level: Level
    /// Holds off while the scanner is open, which needs the phone to itself.
    var isPaused = false
    @State private var image: UIImage?

    private struct Key: Hashable { let version: Int, dark: Bool, paused: Bool }

    private nonisolated static let size = CGSize(width: 1080, height: 600)
    private static let cache = NSCache<NSString, UIImage>()

    var body: some View {
        Theme.paper
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
                } else {
                    ProgressView()
                }
            }
            .clipped()
            .animation(.easeOut(duration: 0.25), value: image)
            .task(id: Key(version: model.solution, dark: scheme == .dark, paused: isPaused)) {
                await draw()
            }
            .accessibilityHidden(true)
    }

    private func draw() async {
        // Nothing until the rooms have been drawn together, or the first picture is of a
        // floor with gaps in it.
        guard !isPaused, model.corrected != nil else { return }
        let version = model.solution
        let folder = model.store.packageURL(for: model.project)
        let key = "\(folder.path)/\(level.id)/\(version)/\(scheme == .dark)" as NSString
        if let known = Self.cache.object(forKey: key) { image = known; return }
        var project = model.display
        project.levels = [level]
        let paper = UIColor(Theme.paper).resolvedColor(
            with: UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light))

        if let plain = await Self.picture(of: project, paper: paper, panels: []) { image = plain }
        guard SurfacePhotographs.exist(in: [level]) else {
            if let image, !Task.isCancelled { Self.cache.setObject(image, forKey: key) }
            return
        }
        var panels: [SurfacePhotographs.Panel] = []
        for (i, room) in level.rooms.enumerated() where !(room.surfaceFrames ?? []).isEmpty {
            guard let built = await PhotographStore.shared.panels(
                for: room, at: i, on: level, folder: folder, version: version
            ) else { return }
            panels += built.panels
        }
        guard !Task.isCancelled,
              let full = await Self.picture(of: project, paper: paper, panels: panels) else { return }
        image = full
        Self.cache.setObject(full, forKey: key)
    }

    private nonisolated static func picture(
        of project: Project, paper: UIColor, panels: [SurfacePhotographs.Panel]
    ) async -> UIImage? {
        await Task.detached(priority: .utility) {
            guard let scene = try? ModelScene.make(project, paper: paper) else { return nil }
            for panel in panels { scene.rootNode.addChildNode(SurfacePhotographs.node(for: panel)) }
            let eye = ModelScene.camera(for: project, aspect: size.width / size.height)
            scene.rootNode.addChildNode(eye)
            let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
            renderer.scene = scene
            renderer.pointOfView = eye
            return renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
        }.value
    }
}
