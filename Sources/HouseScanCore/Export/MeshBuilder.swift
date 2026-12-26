import Foundation

/// A triangle-and-quad mesh in USD's coordinate convention: Y up, metres.
public struct Mesh: Sendable {
    public var name: String
    public var positions: [Point3]
    /// Each face is a list of indices into `positions`.
    public var faces: [[Int]]

    public init(name: String, positions: [Point3] = [], faces: [[Int]] = []) {
        self.name = name
        self.positions = positions
        self.faces = faces
    }

    public var isEmpty: Bool { faces.isEmpty }

    /// Appends another mesh's geometry, shifting its indices.
    public mutating func append(_ other: Mesh) {
        let offset = positions.count
        positions.append(contentsOf: other.positions)
        faces.append(contentsOf: other.faces.map { $0.map { $0 + offset } })
    }

    /// Adds an axis-aligned-in-local-space box, given its centre, size and rotation about
    /// the vertical axis.
    public mutating func addBox(centre: Point3, size: Point3, yaw: Double = 0) {
        let hx = size.x / 2, hy = size.y / 2, hz = size.z / 2
        let c = cos(yaw), s = sin(yaw)
        let base = positions.count
        for (dx, dy, dz) in [
            (-hx, -hy, -hz), (hx, -hy, -hz), (hx, -hy, hz), (-hx, -hy, hz),
            (-hx, hy, -hz), (hx, hy, -hz), (hx, hy, hz), (-hx, hy, hz),
        ] {
            // Rotate about Y (the vertical).
            let rx = dx * c + dz * s
            let rz = -dx * s + dz * c
            positions.append(Point3(centre.x + rx, centre.y + dy, centre.z + rz))
        }
        faces.append(contentsOf: [
            [base + 0, base + 1, base + 2, base + 3], // bottom
            [base + 7, base + 6, base + 5, base + 4], // top
            [base + 0, base + 4, base + 5, base + 1], // -Z
            [base + 1, base + 5, base + 6, base + 2], // +X
            [base + 2, base + 6, base + 7, base + 3], // +Z
            [base + 3, base + 7, base + 4, base + 0], // -X
        ])
    }

    /// Adds a wall panel whose top edge slopes, so a gable wall is a true pentagon rather
    /// than a box clipped to the tallest point.
    ///
    /// `topProfile` is `(distanceAlongWall, heightAboveFloor)`, ordered along the wall.
    public mutating func addSlopedPanel(
        start: Point2, direction: Point2, from: Double, to: Double,
        bottom: Double, topProfile: [(distance: Double, height: Double)],
        thickness: Double, floorElevation: Double
    ) {
        guard to - from > 1e-4, !topProfile.isEmpty else { return }
        let normal = direction.perpendicular * (thickness / 2)

        // Points across the panel, including every breakpoint inside it.
        var stations = topProfile.filter { $0.distance > from + 1e-6 && $0.distance < to - 1e-6 }
        func heightAt(_ d: Double) -> Double {
            guard let first = topProfile.first else { return bottom }
            if d <= first.distance { return first.height }
            guard let last = topProfile.last else { return bottom }
            if d >= last.distance { return last.height }
            for i in 1..<topProfile.count where topProfile[i].distance >= d {
                let a = topProfile[i - 1], b = topProfile[i]
                let span = b.distance - a.distance
                guard span > 1e-9 else { return b.height }
                let t = (d - a.distance) / span
                return a.height + (b.height - a.height) * t
            }
            return last.height
        }
        stations.insert((from, heightAt(from)), at: 0)
        stations.append((to, heightAt(to)))

        // Build the two faces, each a polygon: along the bottom then back along the top.
        let base = positions.count
        let count = stations.count
        for side in [-1.0, 1.0] {
            let offset = normal * side
            for station in stations {
                let p = start + direction * station.distance + offset
                positions.append(PlanProjection.world(p, elevation: floorElevation + bottom))
            }
            for station in stations {
                let p = start + direction * station.distance + offset
                positions.append(PlanProjection.world(
                    p, elevation: floorElevation + max(station.height, bottom)
                ))
            }
        }
        // Index helpers: side 0 is -normal, side 1 is +normal.
        func bottomIndex(_ side: Int, _ i: Int) -> Int { base + side * count * 2 + i }
        func topIndex(_ side: Int, _ i: Int) -> Int { base + side * count * 2 + count + i }

        // Two end caps.
        faces.append([bottomIndex(0, 0), bottomIndex(1, 0), topIndex(1, 0), topIndex(0, 0)])
        let last = count - 1
        faces.append([bottomIndex(1, last), bottomIndex(0, last), topIndex(0, last), topIndex(1, last)])

        for i in 0..<(count - 1) {
            // Outer faces.
            faces.append([bottomIndex(0, i), topIndex(0, i), topIndex(0, i + 1), bottomIndex(0, i + 1)])
            faces.append([bottomIndex(1, i + 1), topIndex(1, i + 1), topIndex(1, i), bottomIndex(1, i)])
            // Top and bottom.
            faces.append([topIndex(0, i), topIndex(1, i), topIndex(1, i + 1), topIndex(0, i + 1)])
            faces.append([bottomIndex(0, i + 1), bottomIndex(1, i + 1), bottomIndex(1, i), bottomIndex(0, i)])
        }
    }

    /// Adds a flat horizontal polygon at a given height, as a triangle fan from its centroid.
    public mutating func addHorizontalPolygon(_ points: [Point2], elevation: Double, faceUp: Bool) {
        guard points.count >= 3 else { return }
        let ring = Polygon2.counterClockwise(points)
        let centroid = Polygon2.centroid(ring)
        // A fan only stays inside a room whose every corner can be seen from its middle.
        guard Polygon2.isFan(ring) else {
            for triangle in Polygon2.triangles(ring) {
                let base = positions.count
                positions += triangle.map { PlanProjection.world($0, elevation: elevation) }
                faces.append(faceUp ? [base, base + 1, base + 2] : [base, base + 2, base + 1])
            }
            return
        }
        let base = positions.count
        positions.append(PlanProjection.world(centroid, elevation: elevation))
        for p in ring {
            positions.append(PlanProjection.world(p, elevation: elevation))
        }
        for i in 0..<ring.count {
            let a = base + 1 + i
            let b = base + 1 + (i + 1) % ring.count
            faces.append(faceUp ? [base, a, b] : [base, b, a])
        }
    }
}

/// A named group of meshes, so furniture can be toggled as one thing in every viewer.
public struct MeshGroup: Sendable {
    public var name: String
    public var meshes: [Mesh]
    public init(name: String, meshes: [Mesh] = []) {
        self.name = name
        self.meshes = meshes
    }
    public var isEmpty: Bool { meshes.allSatisfy(\.isEmpty) }
}

/// Turns the corrected canonical model into geometry.
///
/// Walls are cut around their openings by splitting each wall into solid panels — the piece
/// before the opening, the piece above it, the piece below it, the piece after it — rather
/// than by boolean subtraction. For rectangular openings in a straight wall the result is
/// identical, and it cannot produce the degenerate geometry a boolean operation can.
public struct MeshBuilder: Sendable {
    /// Doors are cut right through; a window leaves a sill below and a head above.
    public var cutOpenings: Bool
    public var includeFloors: Bool
    public var includeCeilings: Bool
    public var includeFurniture: Bool

    public init(
        cutOpenings: Bool = true,
        includeFloors: Bool = true,
        includeCeilings: Bool = false,
        includeFurniture: Bool = true
    ) {
        self.cutOpenings = cutOpenings
        self.includeFloors = includeFloors
        self.includeCeilings = includeCeilings
        self.includeFurniture = includeFurniture
    }

    /// Builds the geometry for one level, as named groups.
    public func groups(for level: Level) -> [MeshGroup] {
        var structure = MeshGroup(name: "Structure")
        var floors = MeshGroup(name: "Floors")
        var ceilings = MeshGroup(name: "Ceilings")
        var furniture = MeshGroup(name: "Furniture")

        // A shared wall appears in both rooms; build it once.
        var builtWalls = Set<String>()

        for room in level.rooms {
            let slug = Self.slug(room.name)
            for wall in room.walls {
                let g = wall.current
                // Identify the physical wall by its centreline, so the two rooms' records of
                // a shared wall do not produce two overlapping slabs.
                let key = Self.centrelineKey(g)
                guard !builtWalls.contains(key) else { continue }
                builtWalls.insert(key)

                let openings = cutOpenings ? level.openings(through: wall, of: room) : []
                var mesh = Mesh(name: "\(slug)_\(Self.slug(wall.label))")
                addWall(
                    g, openings: openings, elevation: level.elevation,
                    ceiling: room.ceilingSurface, to: &mesh
                )
                if !mesh.isEmpty { structure.meshes.append(mesh) }
            }

            if includeFloors, room.hasFloorSlab {
                var floor = Mesh(name: "\(slug)_floor")
                floor.addHorizontalPolygon(
                    InsideDimensions(level: level).insideOutline(room: room.id),
                    elevation: level.elevation,
                    faceUp: true
                )
                if !floor.isEmpty { floors.meshes.append(floor) }
            }

            // The sloping parts are always built: they are as much wall as ceiling, and
            // without them the low walls end in mid-air.
            if case .sloped = room.ceilingSurface {
                var slopes = Mesh(name: "\(slug)_slopes")
                for facet in room.ceilingSurface.facets(over: room.floorOutline)
                where facet.slope != nil || includeCeilings {
                    slopes.addSheet(facet.corners, floorElevation: level.elevation)
                }
                if !slopes.isEmpty { structure.meshes.append(slopes) }
            } else if includeCeilings {
                var ceiling = Mesh(name: "\(slug)_ceiling")
                let outline = InsideDimensions(level: level).insideOutline(room: room.id)
                let surface = room.ceilingSurface
                if surface.isFlat {
                    ceiling.addHorizontalPolygon(
                        outline, elevation: level.elevation + surface.eaveHeight, faceUp: false
                    )
                } else {
                    // A sloped ceiling is a fan whose heights follow the surface, so a
                    // cathedral reads correctly in a viewer instead of being capped flat.
                    ceiling.addSlopedFan(
                        outline, surface: surface, floorElevation: level.elevation
                    )
                }
                if !ceiling.isEmpty { ceilings.meshes.append(ceiling) }
            }

            if includeFurniture {
                for item in room.furniture {
                    var mesh = Mesh(name: "\(slug)_\(Self.slug(item.category))_\(item.id.raw.uuidString.prefix(4))")
                    mesh.addBox(
                        centre: PlanProjection.world(
                            item.center,
                            elevation: level.elevation + item.elevation + item.dimensions.y / 2
                        ),
                        size: item.dimensions,
                        yaw: item.rotation
                    )
                    furniture.meshes.append(mesh)
                }
            }
        }

        return [structure, floors, ceilings, furniture].filter { !$0.isEmpty }
    }

    /// Adds a wall, split into panels around its openings, with its top following the
    /// ceiling. Under a cathedral ceiling the top is a slope or a peak, not a straight line.
    func addWall(
        _ g: WallGeometry, openings: [Opening], elevation: Double,
        ceiling: CeilingSurface, to mesh: inout Mesh
    ) {
        let length = g.length
        guard length > 1e-6 else { return }
        let dir = g.direction

        // The top edge of this wall, as the ceiling dictates. For a flat ceiling this is
        // two points and the panels come out as plain boxes.
        var profile = ceiling.profile(along: g.segment)
        if profile.isEmpty { profile = [(0, g.height), (length, g.height)] }

        func panel(from: Double, to: Double, bottom: Double, top: Double?) {
            guard to - from > 1e-4 else { return }
            let effective: [(distance: Double, height: Double)]
            if let top {
                // A fixed-height panel: below a window, or above a door.
                effective = [(from, top), (to, top)]
            } else {
                effective = profile
            }
            mesh.addSlopedPanel(
                start: g.start, direction: dir, from: from, to: to,
                bottom: bottom, topProfile: effective,
                thickness: g.thickness, floorElevation: elevation
            )
        }

        let spans = openings.compactMap { opening -> (lo: Double, hi: Double, sill: Double, head: Double)? in
            let halfWidth = opening.width / 2
            let lo = max(0, opening.offsetFromWallStart - halfWidth)
            let hi = min(length, opening.offsetFromWallStart + halfWidth)
            guard hi > lo else { return nil }
            return (lo, hi, opening.sill, opening.sill + opening.height)
        }.sorted { $0.lo < $1.lo }

        var cursor = 0.0
        for span in spans {
            guard span.lo >= cursor - 1e-6 else { continue }
            // The solid stretch before the opening, full height.
            panel(from: cursor, to: span.lo, bottom: 0, top: nil)
            // The sill wall below a window. A door reaches the floor, so there is none.
            if span.sill > 1e-4 {
                panel(from: span.lo, to: span.hi, bottom: 0, top: span.sill)
            }
            // The head above the opening, running up to the ceiling. Skipped when the
            // opening reaches the ceiling, as a full-height doorway does.
            let ceilingAtOpening = profile
                .filter { $0.distance >= span.lo - 1e-6 && $0.distance <= span.hi + 1e-6 }
                .map(\.height).min() ?? g.height
            if span.head < ceilingAtOpening - 1e-4 {
                mesh.addSlopedPanel(
                    start: g.start, direction: dir, from: span.lo, to: span.hi,
                    bottom: span.head, topProfile: profile,
                    thickness: g.thickness, floorElevation: elevation
                )
            }
            cursor = max(cursor, span.hi)
        }
        panel(from: cursor, to: length, bottom: 0, top: nil)
    }

    public static func centrelineKey(_ g: WallGeometry) -> String {
        // Round to the nearest millimetre and order the endpoints, so the same wall seen
        // from either room produces the same key.
        func k(_ p: Point2) -> String {
            String(format: "%.3f,%.3f", p.x, p.y)
        }
        let a = k(g.start), b = k(g.end)
        return a < b ? "\(a)|\(b)" : "\(b)|\(a)"
    }

    /// A name safe for USD prims, SVG ids and XML attributes.
    public static func slug(_ s: String) -> String {
        let allowed = s.lowercased().map { ch -> Character in
            // ASCII only: a USD prim name is [A-Za-z_][A-Za-z0-9_]*, and `isLetter` and
            // `isNumber` both accept far more than that. A room called "Bedroom ½" would
            // otherwise produce a prim name no USD reader will take.
            ch.isASCII && (ch.isLetter || ch.isNumber) ? ch : "_"
        }
        var out = String(allowed)
        while out.contains("__") { out = out.replacingOccurrences(of: "__", with: "_") }
        out = out.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        if out.isEmpty { out = "item" }
        // USD prim names cannot begin with a digit.
        if let first = out.first, first.isNumber || first == "_" { out = "n" + out }
        return out
    }
}

extension Mesh {
    /// A thin sheet that can be seen from both sides.
    mutating func addSheet(_ corners: [(plan: Point2, height: Double)], floorElevation: Double) {
        guard corners.count >= 3 else { return }
        for lift in [0.0, 0.02] {
            let base = positions.count
            positions += corners.map {
                PlanProjection.world($0.plan, elevation: floorElevation + $0.height + lift)
            }
            let ring = corners.indices.map { base + $0 }
            faces.append(lift == 0 ? ring.reversed() : ring)
        }
    }

    /// A ceiling that follows a sloped surface, as a fan from the room's centre.
    ///
    /// The centre vertex is lifted to the surface's own height there, so a cathedral's apex
    /// is a real apex rather than a flat lid.
    public mutating func addSlopedFan(
        _ outline: [Point2], surface: CeilingSurface, floorElevation: Double
    ) {
        guard outline.count >= 3 else { return }
        let ring = Polygon2.counterClockwise(outline)
        let centroid = Polygon2.centroid(ring)
        let base = positions.count

        positions.append(PlanProjection.world(
            centroid, elevation: floorElevation + surface.height(at: centroid)
        ))
        // Subdivide each edge so the slope is followed rather than chorded across.
        var ringPoints: [Point2] = []
        for i in 0..<ring.count {
            let a = ring[i], b = ring[(i + 1) % ring.count]
            let steps = max(1, Int((a.distance(to: b) / 0.5).rounded()))
            for s in 0..<steps {
                ringPoints.append(a + (b - a) * (Double(s) / Double(steps)))
            }
        }
        for p in ringPoints {
            positions.append(PlanProjection.world(
                p, elevation: floorElevation + surface.height(at: p)
            ))
        }
        for i in 0..<ringPoints.count {
            let a = base + 1 + i
            let b = base + 1 + (i + 1) % ringPoints.count
            faces.append([base, b, a]) // faces down into the room
        }
    }
}
