import Foundation

/// One photograph from a scan, with exactly where the camera was when it was taken.
///
/// The pose is what separates this from `RoomPhoto`. A picture alone can be looked at; a
/// picture with a pose and a lens can be laid back onto the wall it shows.
public struct SurfaceFrame: Codable, Sendable, Identifiable {
    public var id: UUID
    /// Relative path inside the project package.
    public var filename: String
    /// Camera to world, in the capture's own AR coordinates. The camera looks down −Z with
    /// +Y up, and the image is stored as the sensor delivered it, never rotated.
    public var transform: Mat4
    /// Focal lengths and principal point, in pixels of the image *as stored*.
    public var fx: Double, fy: Double, cx: Double, cy: Double
    public var width: Int, height: Int
    /// EXIF orientation that turns the stored image the right way up for a person.
    public var uprightOrientation: Int

    public init(
        id: UUID = UUID(), filename: String, transform: Mat4,
        fx: Double, fy: Double, cx: Double, cy: Double,
        width: Int, height: Int, uprightOrientation: Int = 6
    ) {
        self.id = id
        self.filename = filename
        self.transform = transform
        self.fx = fx
        self.fy = fy
        self.cx = cx
        self.cy = cy
        self.width = width
        self.height = height
        self.uprightOrientation = uprightOrientation
    }

    public var position: Point3 { transform.translation }
    /// The way the camera is looking, in world space.
    public var forward: Point3 { transform.zAxis * -1 }

    /// Where a world point lands in the image, or nil when it is behind the camera or out
    /// of frame.
    ///
    /// - Parameter margin: how far outside still counts, as a fraction of the frame.
    public func project(_ p: Point3, margin: Double = 0) -> (x: Double, y: Double)? {
        let d = p - position
        let right = transform.xAxis, up = transform.yAxis, back = transform.zAxis
        let depth = -(d.x * back.x + d.y * back.y + d.z * back.z)
        guard depth > 0.05 else { return nil }
        let x = fx * (d.x * right.x + d.y * right.y + d.z * right.z) / depth + cx
        let y = fy * -(d.x * up.x + d.y * up.y + d.z * up.z) / depth + cy
        let mx = margin * Double(width), my = margin * Double(height)
        guard x >= -mx, y >= -my, x <= Double(width - 1) + mx, y <= Double(height - 1) + my
        else { return nil }
        return (x, y)
    }

    /// 0 at the edge of the frame rising to 1 well inside it.
    func margin(_ p: (x: Double, y: Double)) -> Double {
        let edge = min(p.x, p.y, Double(width) - p.x, Double(height) - p.y)
        let t = min(max(edge / (0.2 * Double(min(width, height))), 0), 1)
        return t * t * (3 - 2 * t)
    }
}

/// Chooses which moments of a scan to photograph.
///
/// A phone being walked round a room offers sixty frames a second and a few dozen are
/// wanted, so the rule is novelty: a frame is kept when the camera has gone somewhere, or
/// turned to see something, that no kept frame covers. That makes the number of pictures
/// follow the size of the space. A sharper look at the same thing replaces a softer one.
public struct KeyframeSet: Sendable {
    public struct Pose: Sendable {
        public var position: Point3
        public var forward: Point3
        /// How far the picture smears during its exposure, in pixels.
        public var blur: Double
        public init(position: Point3, forward: Point3, blur: Double = 0) {
            self.position = position
            self.forward = forward
            self.blur = blur
        }
    }

    public enum Decision: Sendable, Equatable { case skip, keep, replace(Int) }

    /// Smear nobody would notice, and smear not worth keeping at all.
    public static let sharp = 2.0, usable = 5.0

    public private(set) var poses: [Pose] = []
    public let capacity: Int
    /// Two frames this far apart, in combined move-and-turn terms, are different pictures.
    let novelty = 0.75

    /// A large bedroom under a roof took 37 at a novelty of 1, and showed under half its
    /// floor. The limit is there for the memory it takes to lay the pictures on the walls.
    public init(capacity: Int = 96) { self.capacity = max(capacity, 2) }

    /// One unit is 0.7 m of walking or 22 degrees of turning.
    static func difference(_ a: Pose, _ b: Pose) -> Double {
        let dot = a.forward.x * b.forward.x + a.forward.y * b.forward.y + a.forward.z * b.forward.z
        let angle = Angle.degrees(acos(min(max(dot, -1), 1)))
        return a.position.distance(to: b.position) / 0.7 + angle / 22
    }

    /// Smear in pixels, from how the phone is moving. A wall is taken to be two metres off.
    public static func blur(
        turning: Double, moving: Double, exposure: Double, focalLength: Double
    ) -> Double {
        (turning + moving / 2) * exposure * focalLength
    }

    /// Whether this view has no sharp picture yet.
    public func lacksSharp(_ pose: Pose) -> Bool {
        !poses.contains { $0.blur <= Self.sharp && Self.difference($0, pose) < novelty }
    }

    /// Decides, and records the pose when it is taken.
    public mutating func consider(_ pose: Pose) -> Decision {
        guard pose.blur <= Self.usable else { return .skip }
        let ranked = poses.indices.map { ($0, Self.difference(poses[$0], pose)) }
        let nearest = ranked.min { $0.1 < $1.1 }
        if let (i, distance) = nearest, distance < novelty {
            guard poses[i].blur > Self.sharp, pose.blur < poses[i].blur * 0.6 else { return .skip }
            poses[i] = pose
            return .replace(i)
        }
        if poses.count < capacity {
            poses.append(pose)
            return .keep
        }
        // Whichever kept frame has the closest neighbour is the one least missed.
        var victim = 0, closest = Double.infinity
        for i in poses.indices {
            for j in poses.indices where j != i {
                let d = Self.difference(poses[i], poses[j])
                if d < closest { closest = d; victim = i }
            }
        }
        guard (nearest?.1 ?? .infinity) > closest else { return .skip }
        poses[victim] = pose
        return .replace(victim)
    }
}

/// Decides when to ask for a pause.
///
/// Most pictures are taken without asking, whenever the phone happens to be steady. This
/// speaks up only when something has gone by for a while with no sharp picture of it, and
/// then leaves off: a scanner that keeps telling you to stop is worse than a soft picture.
public struct HoldStillPrompt: Sendable {
    /// Seconds of missing something before asking; how long to ask; quiet afterwards.
    let patience = 1.5, duration = 3.0, rest = 6.0
    private var missingSince: Double?
    private var askedAt: Double?
    private var quietUntil = 0.0

    public private(set) var isAsking = false

    public init() {}

    /// - Parameter missing: the camera is on something with no sharp picture.
    /// - Returns: true at the moment a request is satisfied.
    @discardableResult
    public mutating func update(missing: Bool, time: Double) -> Bool {
        guard missing else {
            let satisfied = isAsking
            missingSince = nil
            if isAsking { stop(at: time) }
            return satisfied
        }
        if isAsking {
            if let askedAt, time - askedAt > duration { stop(at: time) }
            return false
        }
        guard time >= quietUntil else { return false }
        let since = missingSince ?? time
        missingSince = since
        if time - since >= patience {
            isAsking = true
            askedAt = time
        }
        return false
    }

    private mutating func stop(at time: Double) {
        isAsking = false
        askedAt = nil
        missingSince = nil
        quietUntil = time + rest
    }
}

/// How big a scan has become, to say when it is better finished and continued as another.
///
/// Errors grow with the distance walked: outlines in a scan of a whole floor were up to
/// 25 cm off, while the single room scanned next lined up closely. The number of walls says
/// nothing by itself. A bedroom under a roof has 23, was called too large after 11 metres,
/// and came out well.
public struct ScanSize: Sendable {
    public private(set) var walked = 0.0
    private var last: Point3?

    public init() {}

    public mutating func look(at position: Point3) {
        guard let last else { self.last = position; return }
        let step = position.distance(to: last)
        // Hand tremor is not walking, and an origin shift is not either.
        guard step > 0.25 else { return }
        if step < 1.5 { walked += step }
        self.last = position
    }

    public var isLarge: Bool { walked >= 35 }
}
