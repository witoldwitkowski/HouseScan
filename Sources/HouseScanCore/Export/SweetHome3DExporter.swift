import Foundation

/// Writes the model as a Sweet Home 3D `.sh3d` file.
///
/// A `.sh3d` is a ZIP holding `Home.xml`. The schema is Sweet Home 3D's published DTD
/// (`http://www.sweethome3d.com/SweetHome3D.dtd`), which this follows exactly, including
/// the order its content models require: furniture before walls, walls before rooms.
///
/// Two conventions the DTD does not state, confirmed against Sweet Home 3D itself rather
/// than assumed (see `SweetHome3DRoundTripTests` and `Tools/sh3d-validate`):
///
/// - Lengths are **centimetres**.
/// - The plan's y axis points **south**: Sweet Home 3D draws in screen coordinates, where y
///   grows downwards. The canonical model has y growing north, so y is negated. Getting
///   this backwards produces a house that is a perfect mirror image of the real one, which
///   is easy to miss and ruins everything built from it.
public struct SweetHome3DExporter: Sendable {

    /// Centimetres per metre.
    public static let scale = 100.0

    /// Sweet Home 3D's file-format version code.
    ///
    /// Not a product version: Sweet Home 3D 7.5 writes `7400`. Taken from a file written by
    /// the application itself rather than guessed.
    public var version: String
    /// Thickness of the slab between storeys.
    public var floorThickness: Double
    public var includeFurniture: Bool
    public var includeDimensions: Bool
    /// Write a label in each room noting a sloped ceiling, which the format cannot express.
    public var annotateSlopedCeilings: Bool

    public init(
        version: String = "7400",
        floorThickness: Double = 0.3,
        includeFurniture: Bool = true,
        includeDimensions: Bool = true,
        annotateSlopedCeilings: Bool = true
    ) {
        self.version = version
        self.floorThickness = floorThickness
        self.includeFurniture = includeFurniture
        self.includeDimensions = includeDimensions
        self.annotateSlopedCeilings = annotateSlopedCeilings
    }

    // MARK: - Coordinates

    /// Metres to centimetres.
    static func cm(_ metres: Double) -> Double { metres * scale }

    /// A plan point in Sweet Home 3D's coordinates: centimetres, y pointing south.
    static func point(_ p: Point2) -> (x: Double, y: Double) {
        (cm(p.x), -cm(p.y))
    }

    // MARK: - Home.xml

    public func homeXML(for project: Project) -> String {
        // No DOCTYPE. Sweet Home 3D writes none, and emitting one makes the file
        // unreadable: its parser then fetches the published DTD, which does not itself
        // parse — it contains a stray semicolon in `dimensionLine` and `CADATA` for `CDATA`
        // in `camera`. A file with the DOCTYPE fails to load with "The markup declarations
        // ... must be well-formed", which looks like our bug and is not.
        var out = """
        <?xml version='1.0' encoding='UTF-8'?>
        <home version='\(attribute(version))' name='\(attribute(project.name))' camera='topCamera' \
        selectedLevel='\(levelID(project.levels.first))' wallHeight='\(number(Self.cm(2.4384)))'>

        """

        // The DTD's content model for <home> fixes this order:
        //   property*, furnitureVisibleProperty*, environment?, backgroundImage?, print?,
        //   compass?, camera*, level*, furniture*, wall*, room*, polyline*, dimensionLine*,
        //   label*
        out += properties(for: project)
        // Which columns the furniture list shows. Sweet Home 3D writes these itself; without
        // them the list opens empty of everything but the name.
        for column in ["NAME", "WIDTH", "DEPTH", "HEIGHT", "X", "Y", "ELEVATION", "VISIBLE"] {
            out += "  <furnitureVisibleProperty name='\(column)'/>\n"
        }
        out += "  <environment allLevelsVisible='false' observerCameraElevationAdjusted='true'/>\n"
        out += compass(for: project)
        out += levels(for: project)
        if includeFurniture { out += furniture(for: project) }
        out += walls(for: project)
        out += rooms(for: project)
        if includeDimensions { out += dimensionLines(for: project) }
        out += labels(for: project)
        out += "</home>\n"
        return out
    }

    func properties(for project: Project) -> String {
        var out = ""
        // Provenance, so a file opened months later says where it came from and how good it
        // is. Sweet Home 3D keeps unknown properties untouched on save.
        let pairs: [(String, String)] = [
            ("\(AppInfo.name).project", project.id.shortToken(prefix: "")),
            ("\(AppInfo.name).exportedAt", ISO8601DateFormatter().string(from: Date())),
            ("\(AppInfo.name).source", "corrected model, inside faces"),
        ]
        for (name, value) in pairs {
            out += "  <property name='\(attribute(name))' value='\(attribute(value))'/>\n"
        }
        return out
    }

    func compass(for project: Project) -> String {
        // Placed clear of the plan's south-west corner.
        let points = project.allRooms.flatMap { room in
            room.walls.flatMap { [$0.current.start, $0.current.end] }
        }
        guard !points.isEmpty else { return "" }
        let box = Polygon2.boundingBox(points)
        let p = Self.point(Point2(box.min.x - 1.2, box.min.y - 1.2))
        return """
          <compass x='\(number(p.x))' y='\(number(p.y))' diameter='100' northDirection='0' visible='true'/>

        """
    }

    func levels(for project: Project) -> String {
        var out = ""
        let ordered = project.levels.sorted { $0.elevation < $1.elevation }
        for (index, level) in ordered.enumerated() {
            // A level's height is its tallest room, so a cathedral ceiling is not clipped.
            let height = level.rooms.map(\.ceilingSurface.peakHeight).max() ?? 2.4384
            out += """
              <level id='\(levelID(level))' name='\(attribute(level.name))' \
            elevation='\(number(Self.cm(level.elevation)))' \
            floorThickness='\(number(Self.cm(floorThickness)))' \
            height='\(number(Self.cm(height)))' elevationIndex='\(index)' \
            visible='true' viewable='true'/>

            """
        }
        return out
    }

    /// Walls, each written once even when two rooms share it.
    func walls(for project: Project) -> String {
        var out = ""
        for level in project.levels {
            var written = Set<String>()
            for room in level.rooms {
                for wall in room.walls {
                    let g = wall.current
                    let key = MeshBuilder.centrelineKey(g)
                    guard !written.contains(key) else { continue }
                    written.insert(key)

                    let a = Self.point(g.start), b = Self.point(g.end)
                    let surface = room.ceilingSurface
                    // Sweet Home 3D can slope a wall's top from one end to the other, which
                    // is enough for a shed ceiling and for the eave walls of a gable. A wall
                    // that crosses a ridge cannot be expressed, so it is written at the
                    // ridge height and the room carries a label saying so.
                    let profile = surface.profile(along: g.segment)
                    let heightAtStart = profile.first?.height ?? g.height
                    let heightAtEnd = profile.last?.height ?? g.height
                    let crossesRidge = profile.contains { point in
                        // Any bend at all, not only a peak: a wall cut at one corner is not
                        // one long slope either.
                        let t = point.distance / max(g.length, 1e-6)
                        let straight = heightAtStart + (heightAtEnd - heightAtStart) * t
                        return point.height > straight + 0.03
                    }

                    let height = crossesRidge
                        ? (profile.map(\.height).max() ?? g.height)
                        : heightAtStart
                    let endHeight = crossesRidge ? height : heightAtEnd

                    out += """
                      <wall id='\(wallID(wall))' level='\(levelID(level))' \
                    xStart='\(number(a.x))' yStart='\(number(a.y))' \
                    xEnd='\(number(b.x))' yEnd='\(number(b.y))' \
                    height='\(number(Self.cm(height)))'\
                    \(abs(endHeight - height) > 1e-4 ? " heightAtEnd='\(number(Self.cm(endHeight)))'" : "") \
                    thickness='\(number(Self.cm(g.thickness)))'/>

                    """
                }
            }
        }
        return out
    }

    /// Rooms as closed polygons of their inside faces.
    func rooms(for project: Project) -> String {
        var out = ""
        for level in project.levels {
            let inside = InsideDimensions(level: level)
            for room in level.rooms {
                let outline = inside.insideOutline(room: room.id)
                guard outline.count >= 3 else { continue }
                // Sweet Home 3D wants the points in order; the orientation it draws from is
                // the one the polygon is given in.
                let ring = Polygon2.counterClockwise(outline)

                out += """
                  <room id='\(roomID(room))' level='\(levelID(level))' \
                name='\(attribute(room.name))' areaVisible='true' \
                floorVisible='\(room.hasFloorSlab ? "true" : "false")' ceilingVisible='true'>

                """
                for p in ring.reversed() {
                    // Reversed because negating y flips the winding.
                    let q = Self.point(p)
                    out += "    <point x='\(number(q.x))' y='\(number(q.y))'/>\n"
                }
                out += "  </room>\n"
            }
        }
        return out
    }

    /// Doors, windows and furniture.
    ///
    /// Each door and window is written with a `catalogId` from Sweet Home 3D's own default
    /// catalogue, so it renders as a real door rather than a featureless box. If the
    /// catalogue entry is missing the piece still loads, at the right size and place.
    func furniture(for project: Project) -> String {
        var out = ""
        for level in project.levels {
            for room in level.rooms {
                for opening in room.openings {
                    guard let wall = room.wall(id: opening.hostWallID) else { continue }
                    let g = wall.current
                    guard g.length > 1e-6 else { continue }
                    let centre = g.start + g.direction * opening.offsetFromWallStart
                    let p = Self.point(centre)
                    // Sweet Home 3D measures the angle clockwise from east in its own
                    // y-down frame, which is the negative of the plan angle.
                    let angle = -atan2(g.direction.y, g.direction.x) * 180 / .pi

                    let (element, catalogId) = Self.catalogue(for: opening)
                    out += """
                      <\(element) id='\(openingID(opening))' level='\(levelID(level))' \
                    catalogId='\(attribute(catalogId))' name='\(attribute(opening.kind.displayName))' \
                    x='\(number(p.x))' y='\(number(p.y))' \
                    elevation='\(number(Self.cm(opening.sill)))' \
                    angle='\(number(angle))' \
                    width='\(number(Self.cm(opening.width)))' \
                    depth='\(number(Self.cm(g.thickness)))' \
                    height='\(number(Self.cm(opening.height)))' \
                    wallThickness='1' wallDistance='0' doorOrWindow='true'/>

                    """
                }

                guard includeFurniture else { continue }
                for item in room.furniture {
                    let p = Self.point(item.center)
                    out += """
                      <pieceOfFurniture id='\(furnitureID(item))' level='\(levelID(level))' \
                    name='\(attribute(item.category.capitalized))' \
                    x='\(number(p.x))' y='\(number(p.y))' \
                    elevation='\(number(Self.cm(item.elevation)))' \
                    angle='\(number(-item.rotation * 180 / .pi))' \
                    width='\(number(Self.cm(item.dimensions.x)))' \
                    depth='\(number(Self.cm(item.dimensions.z)))' \
                    height='\(number(Self.cm(item.dimensions.y)))' \
                    movable='true' visible='true'/>

                    """
                }
            }
        }
        return out
    }

    /// Which catalogue piece to use for an opening.
    static func catalogue(for opening: Opening) -> (element: String, catalogId: String) {
        switch opening.kind {
        case .door: ("doorOrWindow", "eTeks#door")
        case .window: ("doorOrWindow", "eTeks#window")
        // A plain opening is a doorway with no leaf.
        case .opening: ("doorOrWindow", "eTeks#doorFrame")
        }
    }

    /// Dimension lines on the inside face of every measured wall, so the numbers the laser
    /// produced are visible in Sweet Home 3D rather than only in our own plans.
    func dimensionLines(for project: Project) -> String {
        var out = ""
        for level in project.levels {
            let inside = InsideDimensions(level: level)
            for room in level.rooms {
                let measured = Set(room.measurements.filter(\.isUsable).compactMap(\.target.primaryWallID))
                for wall in room.walls where measured.contains(wall.id) {
                    guard let start = inside.insideCorner(wall: wall.id, room: room.id, atStart: true),
                          let end = inside.insideCorner(wall: wall.id, room: room.id, atStart: false)
                    else { continue }
                    let a = Self.point(start), b = Self.point(end)
                    out += """
                      <dimensionLine level='\(levelID(level))' \
                    xStart='\(number(a.x))' yStart='\(number(a.y))' \
                    xEnd='\(number(b.x))' yEnd='\(number(b.y))' offset='20'/>

                    """
                }
            }
        }
        return out
    }

    /// Labels for what the format cannot carry: sloped ceilings, and open floors.
    func labels(for project: Project) -> String {
        guard annotateSlopedCeilings else { return "" }
        var out = ""
        let formatter = DimensionFormatter.standard
        for level in project.levels {
            let inside = InsideDimensions(level: level)
            for room in level.rooms {
                var notes: [String] = []
                if !room.ceilingSurface.isFlat {
                    notes.append(room.ceilingSurface.describe(formatter))
                }
                if room.isOpenToBelow { notes.append("Open to below") }
                if room.floorIsOpen && !room.isOpenToBelow { notes.append("Floor open to below") }
                guard !notes.isEmpty else { continue }

                let outline = inside.insideOutline(room: room.id)
                guard outline.count >= 3 else { continue }
                let p = Self.point(FloorPlanExporter.labelAnchor(in: outline))
                out += """
                  <label level='\(levelID(level))' x='\(number(p.x))' y='\(number(p.y + 30))'>
                    <text>\(text(notes.joined(separator: " · ")))</text>
                  </label>

                """
            }
        }
        return out
    }

    // MARK: - The archive

    /// The finished `.sh3d`: a ZIP whose only required entry is `Home.xml`.
    public func sh3d(for project: Project) -> Data {
        ZipWriter.standard.archive([
            ZipWriter.Entry(path: "Home.xml", text: homeXML(for: project))
        ])
    }

    // MARK: - Identifiers and escaping

    // Sweet Home 3D's ids are XML IDs, so they must start with a letter and hold no spaces.
    func levelID(_ level: Level?) -> String { level.map { "level_\($0.id.shortToken(prefix: ""))" } ?? "level_0" }
    func wallID(_ wall: Wall) -> String { "wall_\(wall.id.shortToken(prefix: ""))" }
    func roomID(_ room: Room) -> String { "room_\(room.id.shortToken(prefix: ""))" }
    func openingID(_ opening: Opening) -> String { "opening_\(opening.id.shortToken(prefix: ""))" }
    func furnitureID(_ item: FurnitureItem) -> String { "furniture_\(item.id.shortToken(prefix: ""))" }

    func number(_ v: Double) -> String {
        guard v.isFinite else { return "0" }
        // Sweet Home 3D stores centimetres; three decimals is a micrometre, which is well
        // past meaningful but costs nothing and keeps round trips exact.
        let r = (v * 1000).rounded() / 1000
        if r == 0 { return "0" }
        return r == r.rounded() ? String(Int(r)) : String(format: "%.3f", r)
    }

    /// Escapes a value for a single-quoted XML attribute.
    func attribute(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
         .replacingOccurrences(of: "'", with: "&apos;")
         .replacingOccurrences(of: "\"", with: "&quot;")
    }

    func text(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
    }
}
