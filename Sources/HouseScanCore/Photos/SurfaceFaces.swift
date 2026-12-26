import Foundation

/// A point on a surface, in the level's plan and metres above the floor.
struct Spot: Sendable {
    var plan: Point2
    var height: Double
    /// Left clear, not hatched, when no photograph shows it.
    var optional: Bool
    /// Seen through, so its brightness belongs to the day outside and not to the room.
    var isGlass = false
}

/// One flat surface to be photographed: a wall, the floor, or a piece of the ceiling.
struct Face: Sendable {
    var surface: SurfaceTexture.Surface
    var name: String
    /// Metres, along the texture's own axes.
    var width: Double, height: Double
    /// Square to the surface.
    var normal: (plan: Point2, up: Double)
    /// The wall itself, which does not stand in front of itself.
    var wall: Segment2?
    var bounds: (min: Point2, max: Point2)?
    /// From across and down the texture, 0 to 1, to the place it shows. Nil off the surface.
    var spot: @Sendable (Double, Double) -> Spot?

    struct Patch: Sendable {
        var spot: Spot
        /// Its middle and size on the texture, 0 to 1.
        var u: Double, v: Double
        var size: Point2
    }

    /// The surface divided into squares, leaving out any whose middle is off it.
    func patches(every step: Double) -> [Patch] {
        let columns = max(Int((width / step).rounded()), 1), rows = max(Int((height / step).rounded()), 1)
        return (0..<rows).flatMap { r in
            (0..<columns).compactMap { c in
                let u = (Double(c) + 0.5) / Double(columns), v = (Double(r) + 0.5) / Double(rows)
                return spot(u, v).map {
                    Patch(spot: $0, u: u, v: v, size: Point2(width / Double(columns), height / Double(rows)))
                }
            }
        }
    }
}

extension SurfaceProjector {
    static func faces(of room: Room, in scene: Scene) -> [Face] {
        let ceiling = room.ceilingSurface
        var faces = room.walls.compactMap { wall(of: room, $0, in: scene) }
        var asScanned = room
        for i in asScanned.walls.indices { asScanned.walls[i].corrected = nil }
        let outline = asScanned.insideFloorOutline
        guard outline.count >= 3 else { return faces }

        if room.hasFloorSlab {
            faces += level(.floor, "Floor", outline: outline, normal: 1) { plan in
                Spot(plan: plan, height: 0,
                     optional: scene.isFilled(plan, height: 0.3) || scene.isFilled(plan, height: 0.05))
            }
        }
        // Vaulted shapes are left to the plain model: they are guesses from two readings, too
        // rough to lay a photograph on.
        let top = ceiling.peakHeight
        switch ceiling {
        case .flat, .sloped:
            faces += level(.ceiling, "Ceiling", outline: outline, normal: -1) { plan in
                ceiling.height(at: plan) < top - 0.01 ? nil
                    : Spot(plan: plan, height: top, optional: false)
            }
        case .shed, .gabled, .hipped: break
        }
        if case .sloped(_, let slopes) = ceiling {
            for (i, slope) in slopes.enumerated() {
                let run = slope.run(to: top), rise = top - slope.lowHeight
                let length = (run * run + rise * rise).squareRoot()
                guard length > 0.05, slope.edge.length > 0.05 else { continue }
                faces.append(Face(
                    surface: .slope(i),
                    name: slopes.count == 1 ? "Sloping ceiling" : "Sloping ceiling \(i + 1)",
                    width: slope.edge.length, height: length,
                    normal: (slope.inward * (rise / length), -run / length), wall: nil
                ) { u, v in
                    let plan = slope.edge.a + slope.edge.direction * (u * slope.edge.length)
                        + slope.inward * ((1 - v) * run)
                    return Spot(plan: plan, height: slope.lowHeight + (1 - v) * rise, optional: false)
                })
            }
        }
        return faces
    }

    private static func wall(of room: Room, _ wall: Wall, in scene: Scene) -> Face? {
        // The raw plane, not the corrected one: that is where the camera saw the wall. The
        // picture is stretched over the corrected wall afterwards, an inch or so.
        let g = wall.raw
        guard g.length > 0.05, g.height > 0.05 else { return nil }
        let ceiling = room.ceilingSurface
        let openings = room.openings(onWall: wall.id)
        let top = top(of: wall, in: room)
        let inward = RoomPlacer.outwardNormal(of: g.segment, in: room) * -1
        // The camera saw the near face, half a wall's thickness in from the middle.
        let face = g.start + inward * (g.thickness / 2)
        // Raw walls carry the scanned height; a corrected flat ceiling may sit slightly
        // differently, so heights are taken as a fraction of the wall.
        return Face(
            surface: .wall(wall.id), name: wall.label, width: g.length, height: top,
            normal: (inward, 0), wall: g.segment
        ) { u, v in
            let along = u * g.length, up = (1 - v) * top
            let plan = face + g.direction * along
            if !ceiling.isFlat, up > ceiling.height(at: plan) { return nil }
            var optional = scene.isFilled(plan + inward * 0.2, height: up)
            var glass = false
            for o in openings where abs(along - o.offsetFromWallStart) < o.width / 2
                && up > o.sill && up < o.sill + o.height {
                if o.kind == .opening { return nil }
                // A door or window keeps its photograph, but is left as a hole rather than
                // hatched when there is none.
                optional = true
                glass = o.kind == .window
            }
            return Spot(plan: plan, height: up, optional: optional, isGlass: glass)
        }
    }

    private static func level(
        _ surface: SurfaceTexture.Surface, _ name: String, outline: [Point2], normal: Double,
        spot: @escaping @Sendable (Point2) -> Spot?
    ) -> [Face] {
        let box = Polygon2.boundingBox(outline)
        let size = box.max - box.min
        guard size.x > 0.05, size.y > 0.05 else { return [] }
        return [Face(
            surface: surface, name: name, width: size.x, height: size.y,
            normal: (.zero, normal), wall: nil, bounds: box
        ) { u, v in
            let plan = Point2(box.min.x + u * size.x, box.max.y - v * size.y)
            return Polygon2.contains(outline, plan) ? spot(plan) : nil
        }]
    }

    /// The cameras and everything that can get in their way, in the level's plan.
    struct Scene: Sendable {
        struct Camera: Sendable {
            var frame: SurfaceFrame
            var plan: Point2
            var height: Double
        }
        struct Box: Sendable { var centre: Point2; var yaw: Double; var half: Point2; var low, high: Double }

        let cameras: [Camera]
        let walls: [Segment2]
        let boxes: [Box]
        let placement: RoomPlacement
        let floor: Double

        init(room: Room, frames: [SurfaceFrame]) {
            placement = room.placement
            let floor = room.captureFloorHeight ?? 0
            self.floor = floor
            cameras = frames.map {
                Camera(frame: $0, plan: room.placement.apply(PlanProjection.plan($0.position)),
                       height: $0.position.y - floor)
            }
            walls = room.walls.map(\.raw.segment)
            // Something as thin as a television hangs on the wall and is part of its picture.
            boxes = room.furniture.filter { min($0.dimensions.x, $0.dimensions.z) > 0.2 }.map {
                Box(centre: $0.center, yaw: $0.rotation,
                    half: Point2($0.dimensions.x / 2, $0.dimensions.z / 2),
                    low: $0.elevation, high: $0.elevation + $0.dimensions.y)
            }
        }

        func world(_ spot: Spot) -> Point3 {
            PlanProjection.world(placement.invert(spot.plan), elevation: spot.height + floor)
        }

        /// Whether a piece of furniture occupies a place.
        func isFilled(_ plan: Point2, height: Double) -> Bool {
            boxes.contains { box in
                let p = PlanMove.rotate(plan - box.centre, by: -box.yaw)
                return abs(p.x) < box.half.x && abs(p.y) < box.half.y
                    && height > box.low - 0.05 && height < box.high
            }
        }

        /// Cameras that see a spot, best first: close, and looking at it squarely.
        ///
        /// - Parameter gains: how far each picture has been brightened. A dark one turned up
        ///   is grainy, and gives way to one that was light to begin with.
        func ranked(
            for spot: Spot, on face: Face, gains: [Double]? = nil
        ) -> [(index: Int, score: Double)] {
            let world = world(spot)
            var scored: [(index: Int, score: Double)] = []
            for (i, camera) in cameras.enumerated() {
                let to = spot.plan - camera.plan
                let rise = spot.height - camera.height
                let distance = (to.lengthSquared + rise * rise).squareRoot()
                guard distance > 0.2 else { continue }
                let facing = abs(to.dot(face.normal.plan) + rise * face.normal.up) / distance
                // Shallower than about ten degrees, a photograph is only a smear.
                guard facing > 0.17, let p = camera.frame.project(world, margin: 0.25),
                      !isBlocked(from: camera, to: spot, wall: face.wall)
                else { continue }
                let near = max(distance, 0.8)
                scored.append((i, facing / (near * near) * (0.2 + camera.frame.margin(p))
                               / max(gains?[i] ?? 1, 1)))
            }
            return scored.sorted { $0.score > $1.score }
        }

        /// Whether any photograph shows a spot well enough to use.
        func isSeen(_ spot: Spot, on face: Face) -> Bool {
            let world = world(spot)
            return ranked(for: spot, on: face).contains {
                cameras[$0.index].frame.project(world) != nil
            }
        }

        private func isBlocked(from camera: Camera, to spot: Spot, wall: Segment2?) -> Bool {
            let sight = Segment2(a: camera.plan, b: spot.plan)
            for other in walls where other != wall {
                let r = sight.b - sight.a, s = other.b - other.a
                let denominator = r.cross(s)
                guard abs(denominator) > 1e-9 else { continue }
                let t = (other.a - sight.a).cross(s) / denominator
                let u = (other.a - sight.a).cross(r) / denominator
                if t > 0.01, t < 0.97, u >= 0, u <= 1 { return true }
            }
            return boxes.contains { blocks($0, from: camera, to: spot) }
        }

        /// Slab test in the box's own axes.
        private func blocks(_ box: Box, from camera: Camera, to spot: Spot) -> Bool {
            let a = PlanMove.rotate(camera.plan - box.centre, by: -box.yaw)
            let b = PlanMove.rotate(spot.plan - box.centre, by: -box.yaw)
            var near = 0.0, far = 0.98
            for (p, q, lo, hi) in [
                (a.x, b.x, -box.half.x, box.half.x),
                (a.y, b.y, -box.half.y, box.half.y),
                (camera.height, spot.height, box.low, box.high),
            ] {
                let d = q - p
                if abs(d) < 1e-9 {
                    if p < lo || p > hi { return false }
                    continue
                }
                let t0 = (lo - p) / d, t1 = (hi - p) / d
                near = max(near, min(t0, t1))
                far = min(far, max(t0, t1))
                if near >= far { return false }
            }
            return true
        }
    }
}
