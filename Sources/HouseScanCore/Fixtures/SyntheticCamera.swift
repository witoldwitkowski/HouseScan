import Foundation

/// Photographs of a synthetic room, so laying pictures on walls can be tested where there is
/// neither a camera nor a room.
///
/// Every surface is painted with a pattern that depends only on where on it you are, so a
/// test can ask not just "is there a picture on the wall" but "is it the right part of the
/// right picture, the right way round".
public enum SyntheticCamera {
    /// What a wall is painted at a point: a hue per wall, checked every half metre, and
    /// darker towards the floor so an upside-down picture is caught.
    public static func wallColour(
        index: Int, along: Double, height: Double
    ) -> (r: UInt8, g: UInt8, b: UInt8) {
        let base: [(Double, Double, Double)] = [
            (0.80, 0.72, 0.60), (0.55, 0.68, 0.74), (0.72, 0.58, 0.54), (0.62, 0.72, 0.56),
        ]
        let c = base[index % base.count]
        let check = (Int(floor(along / 0.5)) + Int(floor(height / 0.5))) % 2 == 0 ? 1.0 : 0.82
        let shade = check * (0.7 + 0.3 * min(max(height / 2.5, 0), 1))
        return (UInt8(c.0 * shade * 255), UInt8(c.1 * shade * 255), UInt8(c.2 * shade * 255))
    }

    /// A ring of poses from the middle of the room, level and then tilted down.
    public static func poses(in room: Room, count: Int = 10) -> [SurfaceFrame] {
        let centre = Polygon2.centroid(WallLoop.outline(of: room.walls.map(\.raw.segment)))
        let raw = room.placement.invert(centre)
        let floor = room.captureFloorHeight ?? 0
        let width = 480, height = 360
        return (0..<count * 2).map { i in
            let yaw = Double(i % count) / Double(count) * 2 * .pi
            let pitch = i < count ? 0.0 : -0.6
            // Looking along `yaw` in plan, tipped by `pitch`.
            let forward = Point3(cos(yaw) * cos(pitch), sin(pitch), -sin(yaw) * cos(pitch))
            let right = Point3(sin(yaw), 0, cos(yaw))
            let up = Point3(
                right.y * forward.z - right.z * forward.y,
                right.z * forward.x - right.x * forward.z,
                right.x * forward.y - right.y * forward.x
            )
            return SurfaceFrame(
                filename: "synthetic-\(i).jpg",
                transform: Mat4([
                    right.x, right.y, right.z, 0,
                    up.x, up.y, up.z, 0,
                    -forward.x, -forward.y, -forward.z, 0,
                    raw.x, floor + 1.4, -raw.y, 1,
                ]),
                fx: 340, fy: 340, cx: 240, cy: 180, width: width, height: height,
                uprightOrientation: 1
            )
        }
    }

    /// Ray-casts one photograph of the room as scanned.
    public static func photograph(_ frame: SurfaceFrame, of room: Room) -> PixelImage {
        var image = PixelImage(width: frame.width, height: frame.height)
        let floor = room.captureFloorHeight ?? 0
        let origin = room.placement.apply(PlanProjection.plan(frame.position))
        let eye = frame.position.y - floor
        let right = frame.transform.xAxis, up = frame.transform.yAxis, forward = frame.forward
        // The near face, which is what a camera sees: half a thickness in from the middle.
        let walls = room.walls.map { wall in
            var g = wall.raw
            let inward = RoomPlacer.outwardNormal(of: g.segment, in: room) * (-g.thickness / 2)
            g.start = g.start + inward
            g.end = g.end + inward
            return (g, room.openings(onWall: wall.id))
        }

        for y in 0..<frame.height {
            for x in 0..<frame.width {
                let dx = (Double(x) + 0.5 - frame.cx) / frame.fx
                let dy = -(Double(y) + 0.5 - frame.cy) / frame.fy
                let ray = forward + right * dx + up * dy
                let plan = PlanMove.rotate(PlanProjection.plan(ray), by: room.placement.rotation)
                var nearest = Double.infinity
                var colour: (r: UInt8, g: UInt8, b: UInt8) = (238, 236, 230)
                if ray.y < -1e-6 {
                    nearest = -eye / ray.y
                    let hit = origin + plan * nearest
                    let plank = Int(floor_(hit.y / 0.18)) % 2 == 0
                    colour = plank ? (158, 118, 82) : (142, 104, 72)
                }
                for (i, (g, openings)) in walls.enumerated() {
                    let s = g.end - g.start
                    let denominator = plan.cross(s)
                    guard abs(denominator) > 1e-9 else { continue }
                    let t = (g.start - origin).cross(s) / denominator
                    let u = (g.start - origin).cross(plan) / denominator
                    guard t > 0.01, t < nearest, u >= 0, u <= 1 else { continue }
                    let height = eye + ray.y * t
                    guard height >= 0, height <= g.height else { continue }
                    nearest = t
                    let along = u * g.length
                    colour = wallColour(index: i, along: along, height: height)
                    for o in openings where abs(along - o.offsetFromWallStart) < o.width / 2
                        && height > o.sill && height < o.sill + o.height {
                        colour = o.kind == .window ? (196, 222, 236) : (112, 74, 48)
                    }
                }
                image[x, y] = (colour.r, colour.g, colour.b, 255)
            }
        }
        return image
    }

    private static func floor_(_ v: Double) -> Double { v.rounded(.down) }
}
