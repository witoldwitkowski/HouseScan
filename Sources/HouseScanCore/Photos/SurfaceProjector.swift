import Foundation

/// An RGBA image in memory, eight bits a channel, top row first.
public struct PixelImage: Sendable {
    public var width: Int, height: Int
    public var rgba: [UInt8]

    public init(width: Int, height: Int, rgba: [UInt8]) {
        precondition(rgba.count == width * height * 4, "RGBA needs four bytes a pixel")
        self.width = width
        self.height = height
        self.rgba = rgba
    }

    public init(width: Int, height: Int) {
        self.init(width: width, height: height, rgba: Array(repeating: 0, count: width * height * 4))
    }

    public subscript(x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        get {
            let i = (y * width + x) * 4
            return (rgba[i], rgba[i + 1], rgba[i + 2], rgba[i + 3])
        }
        set {
            let i = (y * width + x) * 4
            rgba[i] = newValue.r
            rgba[i + 1] = newValue.g
            rgba[i + 2] = newValue.b
            rgba[i + 3] = newValue.a
        }
    }
}

/// One surface of a room with its photographs laid on it.
public struct SurfaceTexture: Sendable, Identifiable {
    public enum Surface: Hashable, Sendable {
        case wall(WallID), floor, ceiling
        /// A sloping strip of ceiling, by its place in the ceiling's list.
        case slope(Int)
    }

    public var id: Surface { surface }
    public var surface: Surface
    public var name: String
    /// Row 0 is the top of a wall or slope, or the north edge of a floor or ceiling.
    public var image: PixelImage
    /// How much of what could be photographed was, 0 to 1.
    public var coverage: Double
    /// For a floor or ceiling, the plan rectangle the image covers.
    public var bounds: (min: Point2, max: Point2)?
}

/// Lays a scan's photographs back onto the surfaces they were taken of.
///
/// **This is expected to be imperfect, and it does not hide it.** Anything standing in front
/// of a wall that RoomPlan did not recognise as furniture is painted flat onto it. Where no
/// photograph saw a surface it is hatched, the way a drawing marks what was not surveyed,
/// rather than filled in with a plausible colour. Behind furniture, where no photograph
/// could have seen, it is left clear.
///
/// Seams between photographs are dealt with twice. The camera sets its exposure afresh all
/// the time, so each photograph is first brought to the brightness and tint of the others it
/// overlaps (`Balance`). Then the broad colour of a spot is mixed from every photograph that
/// shows it while its detail comes from the best one alone: mixing the detail as well would
/// show everything twice, a few centimetres apart.
///
/// Nothing here feeds back into a dimension.
public struct SurfaceProjector: Sendable {
    /// Texels along one metre.
    public var resolution: Double
    /// No side of a texture is larger than this.
    public var maximumSide: Int

    public init(resolution: Double = 96, maximumSide: Int = 768) {
        self.resolution = resolution
        self.maximumSide = maximumSide
    }

    public struct Photograph: Sendable {
        public var frame: SurfaceFrame
        public var image: PixelImage
        public init(frame: SurfaceFrame, image: PixelImage) {
            self.frame = frame
            self.image = image
        }
    }

    public func textures(for room: Room, photographs: [Photograph]) -> [SurfaceTexture] {
        guard !photographs.isEmpty else { return [] }
        let scene = Scene(room: room, frames: photographs.map(\.frame))
        let faces = Self.faces(of: room, in: scene)
        let pictures = photographs.map(Picture.init)
        let balance = Balance(faces: faces, scene: scene, pictures: pictures)
        return faces.map { paint($0, scene: scene, pictures: pictures, balance: balance) }
    }

    /// How tall the picture of a wall is: to the ridge under a slope, else to the ceiling.
    public static func top(of wall: Wall, in room: Room) -> Double {
        let ceiling = room.ceilingSurface
        guard !ceiling.isFlat else { return ceiling.eaveHeight }
        return ceiling.profile(along: wall.raw.segment).map(\.height).max() ?? wall.raw.height
    }

    // MARK: Painting

    /// Paints in blocks: the best photographs are ranked once per block, then each texel
    /// takes the first that shows it. Choosing per texel instead makes neighbouring texels
    /// flicker between photographs along every border where two score alike.
    private func paint(
        _ face: Face, scene: Scene, pictures: [Picture], balance: Balance
    ) -> SurfaceTexture {
        let (width, height) = (face.width, face.height)
        let scale = min(resolution, Double(maximumSide) / max(width, height))
        let w = max(Int((width * scale).rounded()), 2), h = max(Int((height * scale).rounded()), 2)
        var image = PixelImage(width: w, height: h)
        let block = 12
        var wanted = 0, seen = 0

        for by in stride(from: 0, to: h, by: block) {
            for bx in stride(from: 0, to: w, by: block) {
                let mx = min(bx + block / 2, w - 1), my = min(by + block / 2, h - 1)
                let centre = face.spot((Double(mx) + 0.5) / Double(w), (Double(my) + 0.5) / Double(h))
                var ranked = centre.map { scene.ranked(for: $0, on: face, gains: balance.loudest) }
                for y in by..<min(by + block, h) {
                    for x in bx..<min(bx + block, w) {
                        guard let s = face.spot((Double(x) + 0.5) / Double(w),
                                                (Double(y) + 0.5) / Double(h)) else { continue }
                        // The block's centre was off the surface but this texel is on it.
                        if ranked == nil {
                            ranked = scene.ranked(for: s, on: face, gains: balance.loudest)
                        }
                        if !s.optional { wanted += 1 }
                        if let c = Self.colour(of: s, from: ranked ?? [], scene: scene,
                                               pictures: pictures, balance: balance) {
                            image[x, y] = (c.0, c.1, c.2, 255)
                            if !s.optional { seen += 1 }
                        } else if !s.optional {
                            // Hatching: a stripe every sixteen texels, on drafting paper.
                            let ink = (x + y) % 16 < 3
                            image[x, y] = ink ? (176, 170, 156, 255) : (226, 221, 208, 255)
                        }
                    }
                }
            }
        }
        return SurfaceTexture(
            surface: face.surface, name: face.name, image: image,
            // Nothing that could have been photographed is not a gap.
            coverage: wanted == 0 ? 1 : Double(seen) / Double(wanted), bounds: face.bounds
        )
    }

    private static func colour(
        of spot: Spot, from ranked: [(index: Int, score: Double)], scene: Scene,
        pictures: [Picture], balance: Balance
    ) -> (UInt8, UInt8, UInt8)? {
        let world = scene.world(spot)
        var detail = SIMD3<Double>.zero, broad = SIMD3<Double>.zero
        var total = 0.0, used = 0
        for (i, score) in ranked {
            guard let p = scene.cameras[i].frame.project(world) else { continue }
            let picture = pictures[i], gain = balance.gains[i]
            let (x, y) = (p.x * picture.scale.x, p.y * picture.scale.y)
            if spot.isGlass {
                // As it was taken. A picture exposed for the view is dark indoors, and turned
                // up to match the room it would burn the view out.
                let c = picture.sharp(x, y)
                return (UInt8(c.x), UInt8(c.y), UInt8(c.z))
            }
            let soft = picture.broad(x, y) * gain
            if used == 0 { detail = picture.sharp(x, y) * gain - soft }
            // Fades out towards the edge of the photograph, so that none of them has one.
            let weight = pow(score, 1.5) * scene.cameras[i].frame.margin(p) + 1e-9
            broad += soft * weight
            total += weight
            used += 1
            if used == 5 { break }
        }
        guard used > 0 else { return nil }
        let c = broad / total + detail
        return (level(c.x), level(c.y), level(c.z))
    }

    /// Rounds the top off, so that something brightened past white keeps some shape.
    private static func level(_ v: Double) -> UInt8 {
        guard v > 215 else { return UInt8(max(v, 0)) }
        return UInt8(215 + 40 * (1 - exp(-(v - 215) / 40)))
    }
}

/// A photograph ready to be sampled, with a small soft copy of itself.
private struct Picture: Sendable {
    let image: PixelImage
    /// From the frame's pixels to this image's, which may have been loaded smaller.
    let scale: Point2
    private let small: [SIMD3<Double>]
    private let columns: Int, rows: Int
    private static let cell = 24

    init(_ photograph: SurfaceProjector.Photograph) {
        image = photograph.image
        scale = Point2(Double(image.width) / Double(photograph.frame.width),
                       Double(image.height) / Double(photograph.frame.height))
        columns = max(image.width / Self.cell, 1)
        rows = max(image.height / Self.cell, 1)
        var small: [SIMD3<Double>] = []
        small.reserveCapacity(columns * rows)
        for r in 0..<rows {
            for c in 0..<columns {
                var sum = SIMD3<Double>.zero, n = 0.0
                for y in stride(from: r * Self.cell, to: min((r + 1) * Self.cell, image.height), by: 3) {
                    for x in stride(from: c * Self.cell, to: min((c + 1) * Self.cell, image.width), by: 3) {
                        let p = image[x, y]
                        sum += SIMD3(Double(p.r), Double(p.g), Double(p.b))
                        n += 1
                    }
                }
                small.append(sum / max(n, 1))
            }
        }
        self.small = small
    }

    func sharp(_ x: Double, _ y: Double) -> SIMD3<Double> {
        let c = image[min(max(Int(x), 0), image.width - 1), min(max(Int(y), 0), image.height - 1)]
        return SIMD3(Double(c.r), Double(c.g), Double(c.b))
    }

    /// The colour thereabouts, with nothing smaller than a hand in it.
    func broad(_ x: Double, _ y: Double) -> SIMD3<Double> {
        let u = min(max(x / Double(Self.cell) - 0.5, 0), Double(columns - 1))
        let v = min(max(y / Double(Self.cell) - 0.5, 0), Double(rows - 1))
        let c = min(Int(u), max(columns - 2, 0)), r = min(Int(v), max(rows - 2, 0))
        let fu = u - Double(c), fv = v - Double(r)
        let c1 = min(c + 1, columns - 1), r1 = min(r + 1, rows - 1)
        let top = small[r * columns + c] * (1 - fu) + small[r * columns + c1] * fu
        let low = small[r1 * columns + c] * (1 - fu) + small[r1 * columns + c1] * fu
        return top * (1 - fv) + low * fv
    }
}

/// Brings photographs taken at different exposures to one brightness and tint.
///
/// Each gets a gain per channel, chosen so that photographs of the same spot agree as nearly
/// as possible. Spots where they disagree wildly are probably not the same thing at all, one
/// of them having something in the way, and count for less each time round.
private struct Balance: Sendable {
    private(set) var gains: [SIMD3<Double>]
    /// The largest of each photograph's gains: how far its noise has been turned up too.
    var loudest: [Double] { gains.map { $0.max() } }

    init(faces: [Face], scene: SurfaceProjector.Scene, pictures: [Picture]) {
        struct Pair { var i, j: Int; var difference: SIMD3<Double> }
        var pairs: [Pair] = []
        for face in faces {
            for patch in face.patches(every: 0.4) {
                let world = scene.world(patch.spot)
                let looks = scene.ranked(for: patch.spot, on: face).lazy
                    .compactMap { ranked -> (Int, SIMD3<Double>)? in
                        let i = ranked.index
                        guard let p = scene.cameras[i].frame.project(world) else { return nil }
                        let c = pictures[i].broad(p.x * pictures[i].scale.x, p.y * pictures[i].scale.y)
                        // Burnt out or black says nothing about the exposure.
                        guard c.max() < 245, c.min() > 6 else { return nil }
                        return (i, SIMD3(log(c.x), log(c.y), log(c.z)))
                    }
                    .prefix(8)
                let list = Array(looks)
                for a in list.indices {
                    for b in list.indices where b > a {
                        pairs.append(Pair(i: list[a].0, j: list[b].0, difference: list[b].1 - list[a].1))
                    }
                }
            }
        }
        // Solves for log gains g with g_i - g_j = difference, by relaxation.
        var g = [SIMD3<Double>](repeating: .zero, count: pictures.count)
        for _ in 0..<60 {
            var sum = [SIMD3<Double>](repeating: .zero, count: g.count)
            var weight = [SIMD3<Double>](repeating: .init(repeating: 1e-6), count: g.count)
            for pair in pairs {
                let r = (g[pair.i] - g[pair.j] - pair.difference) / 0.25
                let w = 1 / (1 + r * r)
                sum[pair.i] += (g[pair.j] + pair.difference) * w
                sum[pair.j] += (g[pair.i] - pair.difference) * w
                weight[pair.i] += w
                weight[pair.j] += w
            }
            for i in g.indices { g[i] = g[i] * 0.3 + (sum[i] / (weight[i] * 1.02)) * 0.7 }
        }
        gains = g.map { g in
            // Brightness freely, tint a little: in a very dark picture the tint is mostly noise.
            let overall = min(max(g.sum() / 3, -1.4), 1.4)
            let tint = (g - g.sum() / 3)
                .clamped(lowerBound: .init(repeating: -0.25), upperBound: .init(repeating: 0.25))
            return SIMD3(exp(overall + tint.x), exp(overall + tint.y), exp(overall + tint.z))
        }
    }
}
