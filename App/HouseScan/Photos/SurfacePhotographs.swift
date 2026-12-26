import SceneKit
import HouseScanCore

/// Builds the photographed walls and floors that go over the plain 3D model.
///
/// A layer rather than a change to the model: the geometry underneath is still exactly what
/// Export hands over, so turning the photographs off shows the truth and turning them on
/// cannot alter it.
enum SurfacePhotographs {
    struct Coverage: Identifiable, Sendable {
        var id: String { "\(room)/\(surface)" }
        let room: String
        let surface: String
        let fraction: Double
    }

    struct Panel: @unchecked Sendable {
        /// Top left, top right, bottom left, bottom right, seen from inside the room.
        let corners: [SCNVector3]
        let image: CGImage
    }

    struct Built: Sendable {
        var panels: [Panel] = []
        var coverage: [Coverage] = []
    }

    /// Whether anything here could be laid on a wall at all.
    static func exist(in levels: [Level]) -> Bool {
        levels.flatMap(\.rooms).contains { !($0.surfaceFrames ?? []).isEmpty }
    }

    /// One room at a time: its photographs decoded together are tens of megabytes, and a
    /// whole house of them at once would have the app killed.
    nonisolated static func build(
        _ room: Room, at index: Int, on level: Level, folder: URL
    ) -> Built {
        // Two rooms that both saw a passage lay it in the same place, and would flicker as
        // they fought for it. Each stands a hair in front of the last.
        let clear = 0.01 + 0.002 * Double(index)
        let frames = room.surfaceFrames ?? []
        // Every picture is decoded whole, four bytes a pixel, so the more there are the
        // smaller each is taken: about 160 MB between them.
        let edge = min(960, Int((40e6 / Double(max(frames.count, 1)) / 0.75).squareRoot()))
        let photographs = frames.compactMap { frame in
            PixelImage(contentsOf: folder.appendingPathComponent(frame.filename), longestEdge: edge)
                .map { SurfaceProjector.Photograph(frame: frame, image: $0) }
        }
        var out = Built()
        for texture in SurfaceProjector().textures(for: room, photographs: photographs) {
            guard let image = texture.image.cgImage() else { continue }
            let corners: [Point3]
            switch texture.surface {
            case .wall(let id):
                guard let wall = room.wall(id: id) else { continue }
                corners = wallCorners(wall, room: room, elevation: level.elevation, clear: clear)
            case .slope(let i):
                guard case .sloped(let top, let slopes) = room.ceilingSurface,
                      slopes.indices.contains(i) else { continue }
                let slope = slopes[i], up = slope.inward * slope.run(to: top)
                // A shade into the room, clear of the plain slope.
                func place(_ p: Point2, _ height: Double) -> Point3 {
                    PlanProjection.world(p, elevation: level.elevation + height - 0.015)
                }
                corners = [
                    place(slope.edge.a + up, top), place(slope.edge.b + up, top),
                    place(slope.edge.a, slope.lowHeight), place(slope.edge.b, slope.lowHeight),
                    Point3(0, -1, 0),
                ]
            case .ceiling:
                guard let box = texture.bounds else { continue }
                let y = level.elevation + room.ceilingSurface.peakHeight - 0.01
                corners = [
                    Point2(box.min.x, box.max.y), Point2(box.max.x, box.max.y),
                    Point2(box.min.x, box.min.y), Point2(box.max.x, box.min.y),
                ].map { PlanProjection.world($0, elevation: y) } + [Point3(0, -1, 0)]
            case .floor:
                guard let box = texture.bounds else { continue }
                // A shade above the slab, or the two would fight for the same pixels.
                let y = level.elevation + clear
                corners = [
                    Point2(box.min.x, box.max.y), Point2(box.max.x, box.max.y),
                    Point2(box.min.x, box.min.y), Point2(box.max.x, box.min.y),
                ].map { PlanProjection.world($0, elevation: y) }
            }
            out.panels.append(Panel(
                corners: corners.map { SCNVector3($0.x, $0.y, $0.z) }, image: image))
            out.coverage.append(Coverage(
                room: room.name, surface: texture.name, fraction: texture.coverage))
        }
        return out
    }

    /// The inside face of a corrected wall, a shade into the room.
    private nonisolated static func wallCorners(
        _ wall: Wall, room: Room, elevation: Double, clear: Double
    ) -> [Point3] {
        let g = wall.current
        let inward = -RoomPlacer.outwardNormal(of: g.segment, in: room)
        let shift = inward * (g.thickness / 2 + clear)
        let a = g.start + shift, b = g.end + shift
        // The image runs start to end. Seen from inside, that is left to right only when
        // the inward normal is on the wall's right-hand side.
        let top = elevation + SurfaceProjector.top(of: wall, in: room)
        return [
            PlanProjection.world(a, elevation: top), PlanProjection.world(b, elevation: top),
            PlanProjection.world(a, elevation: elevation),
            PlanProjection.world(b, elevation: elevation),
        ] + [PlanProjection.world(inward)]
    }

    nonisolated static func node(for panel: Panel) -> SCNNode {
        let c = Array(panel.corners.prefix(4))
        // Wound to face into the room, so that from outside you look through to the plain
        // model rather than at a mirror image of the inside.
        let u = SIMD3<Float>(c[1]) - SIMD3<Float>(c[0])
        let v = SIMD3<Float>(c[2]) - SIMD3<Float>(c[0])
        let inward = panel.corners.count > 4 ? SIMD3<Float>(panel.corners[4]) : [0, 1, 0]
        // The normal of triangle 0, 2, 1.
        let faces = simd_dot(simd_cross(v, u), inward) > 0
        let indices: [UInt16] = faces ? [0, 2, 1, 1, 2, 3] : [0, 1, 2, 1, 3, 2]
        let geometry = SCNGeometry(
            sources: [
                SCNGeometrySource(vertices: c),
                SCNGeometrySource(textureCoordinates: [
                    CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0),
                    CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 1),
                ]),
            ],
            elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
        )
        let material = SCNMaterial()
        material.diffuse.contents = panel.image
        // Photographs already have their own light in them.
        material.lightingModel = .constant
        material.isDoubleSided = false
        geometry.materials = [material]
        return SCNNode(geometry: geometry)
    }
}
