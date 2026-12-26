import Foundation

/// Draws a level as a scaled floor plan.
///
/// The plan is built once as a `PlanDrawing` and rendered to SVG and PDF from that, so the
/// two can never show different houses. It is drawn from the corrected model, with walls as
/// filled bodies rather than single lines, so a 4½ inch wall looks like a 4½ inch wall.
/// Dimensions are inside faces, because that is what a laser measures and what anyone
/// checking the drawing will put a tape across.
public struct FloorPlanExporter: Sendable {

    public struct Style: Sendable {
        /// Points per metre. 100 reads comfortably on a tabloid sheet for a normal house.
        public var pointsPerMetre: Double = 100
        public var margin: Double = 56
        public var titleHeight: Double = 52
        public var footerHeight: Double = 44

        public var wallFill = PlanDrawing.Colour(hex: "#2b2b2b")
        public var roomFill = PlanDrawing.Colour(hex: "#f6f4ef")
        public var openToBelowFill = PlanDrawing.Colour(hex: "#e6edf6")
        public var stairFill = PlanDrawing.Colour(hex: "#eaf0e4")
        public var furnitureStroke = PlanDrawing.Colour(hex: "#9aa0a6")
        public var dimensionColour = PlanDrawing.Colour(hex: "#8a1c1c")
        public var ceilingNoteColour = PlanDrawing.Colour(hex: "#7a5a1c")
        public var openNoteColour = PlanDrawing.Colour(hex: "#3b6ea5")
        public var windowColour = PlanDrawing.Colour(hex: "#3b6ea5")
        public var doorColour = PlanDrawing.Colour(hex: "#555555")
        public var textColour = PlanDrawing.Colour(hex: "#1a1a1a")
        public var mutedColour = PlanDrawing.Colour(hex: "#666666")

        public var roomNameSize: Double = 12
        public var noteSize: Double = 8
        public var dimensionSize: Double = 8

        public var showFurniture = true
        public var showDimensions = true
        public var showOpenings = true
        /// Note any room whose ceiling is not flat.
        public var showCeilingNotes = true
        public var showStairArrows = true

        public init() {}
    }

    public var style: Style
    public var formatter: DimensionFormatter

    public init(style: Style = Style(), formatter: DimensionFormatter = .standard) {
        self.style = style
        self.formatter = formatter
    }

    // MARK: - Page geometry

    struct Frame {
        var origin: Point2      // world point at the drawing's top-left
        var topY: Double        // world y at the top of the plot area
        var scale: Double
        var left: Double, top: Double

        func point(_ p: Point2) -> PlanDrawing.Point {
            PlanDrawing.Point(
                left + (p.x - origin.x) * scale,
                top + (topY - p.y) * scale
            )
        }
        func length(_ metres: Double) -> Double { metres * scale }
    }

    func frame(for level: Level) -> (frame: Frame, width: Double, height: Double) {
        var points = level.rooms.flatMap { room in
            room.walls.flatMap { [$0.current.start, $0.current.end] }
        }
        if points.isEmpty { points = [.zero, Point2(1, 1)] }
        // Room labels, dimension text and wall bodies all live outside the centrelines.
        let pad = ((level.rooms.flatMap { $0.walls.map(\.current.thickness) }.max() ?? 0.15) / 2) + 0.35
        let box = Polygon2.boundingBox(points)
        let scale = style.pointsPerMetre
        let plotWidth = (box.max.x - box.min.x + pad * 2) * scale
        let plotHeight = (box.max.y - box.min.y + pad * 2) * scale

        let f = Frame(
            origin: Point2(box.min.x - pad, box.min.y - pad),
            topY: box.max.y + pad,
            scale: scale,
            left: style.margin,
            top: style.margin + style.titleHeight
        )
        return (
            f,
            plotWidth + style.margin * 2,
            plotHeight + style.margin * 2 + style.titleHeight + style.footerHeight
        )
    }

    // MARK: - Drawing

    /// - Parameter includeTitleBlock: the heading, scale bar and footnote that a printed
    ///   sheet needs. Off for the on-screen plan, where the surrounding app already says
    ///   which house and which level this is, and the small print only crowds the drawing.
    public func drawing(
        for level: Level, project: Project, includeTitleBlock: Bool = true
    ) -> PlanDrawing {
        // Without the title block there is nothing to reserve room for, and leaving the
        // space in would push the plan down its own canvas and shrink it to fit the gap.
        var exporter = self
        if !includeTitleBlock {
            exporter.style.titleHeight = 0
            exporter.style.footerHeight = 0
            exporter.style.margin = 8
        }
        return exporter.render(level: level, project: project, titleBlock: includeTitleBlock)
    }

    private func render(
        level: Level, project: Project, titleBlock includeTitleBlock: Bool
    ) -> PlanDrawing {
        let (f, width, height) = frame(for: level)
        var d = PlanDrawing(width: width, height: height)

        if includeTitleBlock { title(level: level, project: project, into: &d) }
        roomBodies(level: level, frame: f, into: &d)
        wallBodies(level: level, frame: f, into: &d)
        if style.showOpenings { openings(level: level, frame: f, into: &d) }
        if style.showFurniture { furniture(level: level, frame: f, into: &d) }
        if style.showStairArrows { stairs(level: level, project: project, frame: f, into: &d) }
        labels(level: level, frame: f, into: &d)
        if style.showDimensions { dimensions(level: level, frame: f, into: &d) }
        if includeTitleBlock {
            footer(level: level, project: project, height: height, into: &d)
        }

        return d
    }

    /// A room's name, where to letter it, and how much width there is to do it in. All in
    /// the drawing's own units.
    public struct RoomLabel: Sendable, Hashable {
        public var name: String
        public var at: PlanDrawing.Point
        public var width: Double
        public var height: Double
    }

    /// The plan without its lettering, and the room names separately.
    ///
    /// For a drawing shown small. Text sized for a tabloid sheet is two points high on a
    /// phone, so the screen letters the names itself at a size that can be read.
    public func overview(
        for level: Level, project: Project
    ) -> (drawing: PlanDrawing, labels: [RoomLabel]) {
        var exporter = self
        exporter.style.titleHeight = 0
        exporter.style.footerHeight = 0
        exporter.style.margin = 8
        exporter.style.showDimensions = false
        exporter.style.showCeilingNotes = false
        exporter.style.showStairArrows = false
        var drawing = exporter.render(level: level, project: project, titleBlock: false)
        drawing.elements.removeAll { if case .text = $0 { true } else { false } }

        let f = exporter.frame(for: level).frame
        let inside = InsideDimensions(level: level)
        let labels = level.rooms.compactMap { room -> RoomLabel? in
            let outline = inside.insideOutline(room: room.id)
            guard outline.count >= 3 else { return nil }
            let anchor = Self.labelAnchor(in: outline)
            func reach(_ step: Point2) -> Double {
                var p = anchor, distance = 0.0
                while distance < 30, Polygon2.contains(outline, p) {
                    p = p + step * 0.1
                    distance += 0.1
                }
                return distance
            }
            return RoomLabel(
                name: room.name, at: f.point(anchor),
                width: f.length(2 * min(reach(Point2(1, 0)), reach(Point2(-1, 0)))),
                height: f.length(2 * min(reach(Point2(0, 1)), reach(Point2(0, -1))))
            )
        }
        return (drawing, labels)
    }

    public func svg(for level: Level, project: Project) -> String {
        SVGRenderer().render(drawing(for: level, project: project))
    }

    /// One PDF holding every level, biggest storey first so the pages are a consistent size.
    public func pdf(for project: Project) -> Data {
        let pages = project.levels.map { level in
            PDFPlanRenderer().page(drawing(for: level, project: project))
        }
        return PDFWriter(title: "\(project.name) — floor plans").data(pages: pages)
    }

    // MARK: - Pieces

    func title(level: Level, project: Project, into d: inout PlanDrawing) {
        let area = level.rooms.filter(\.hasFloorSlab)
            .reduce(0.0) { $0 + $1.floorAreaSquareMetres }
        d.text("\(project.name) — \(level.name)",
               at: PlanDrawing.Point(style.margin, 30),
               size: 17, colour: style.textColour, bold: true)

        let roomCount = level.rooms.count
        var parts = [
            "\(roomCount) room\(roomCount == 1 ? "" : "s")",
            formatter.area(squareMetres: area),
            "floor at \(formatter.bothCompact(level.elevation))",
        ]
        if level.rooms.contains(where: { !$0.ceilingSurface.isFlat }) {
            parts.append("sloped ceilings noted per room")
        }
        d.text(parts.joined(separator: "  ·  "),
               at: PlanDrawing.Point(style.margin, 46),
               size: 9, colour: style.mutedColour)
    }

    func roomBodies(level: Level, frame f: Frame, into d: inout PlanDrawing) {
        let inside = InsideDimensions(level: level)
        for room in level.rooms {
            let outline = inside.insideOutline(room: room.id)
            guard outline.count >= 3 else { continue }
            let fill: PlanDrawing.Colour
            if room.isOpenToBelow { fill = style.openToBelowFill }
            else if room.category == .stairwell { fill = style.stairFill }
            else { fill = style.roomFill }
            d.polygon(outline.map(f.point), fill: fill)
        }
    }

    /// Walls as solid bodies, each at its full thickness. A wall shared by two rooms is one
    /// body, drawn once.
    func wallBodies(level: Level, frame f: Frame, into d: inout PlanDrawing) {
        var drawn = Set<String>()
        for room in level.rooms {
            for wall in room.walls {
                let g = wall.current
                let key = MeshBuilder.centrelineKey(g)
                guard !drawn.contains(key) else { continue }
                drawn.insert(key)
                let n = g.normal * (g.thickness / 2)
                d.polygon(
                    [g.start + n, g.end + n, g.end - n, g.start - n].map(f.point),
                    fill: style.wallFill
                )
            }
        }
    }

    /// Doors get a leaf and a swing arc, windows a thin line, plain openings just a gap.
    func openings(level: Level, frame f: Frame, into d: inout PlanDrawing) {
        for room in level.rooms {
            let outline = room.floorOutline
            for opening in room.openings {
                guard let wall = room.wall(id: opening.hostWallID) else { continue }
                let g = wall.current
                guard g.length > 1e-6 else { continue }
                let dir = g.direction
                let n = g.normal * (g.thickness / 2 + 0.002)
                let loDistance = max(0, opening.offsetFromWallStart - opening.width / 2)
                let hiDistance = min(g.length, opening.offsetFromWallStart + opening.width / 2)
                guard hiDistance > loDistance else { continue }
                let lo = g.start + dir * loDistance
                let hi = g.start + dir * hiDistance

                // Cut the wall body away across the opening.
                let fill = room.isOpenToBelow ? style.openToBelowFill : style.roomFill
                d.polygon([lo + n, hi + n, hi - n, lo - n].map(f.point), fill: fill)

                switch opening.kind {
                case .window:
                    d.line(from: f.point(lo), to: f.point(hi),
                           stroke: style.windowColour, lineWidth: 1.6)

                case .door:
                    // Into the room, whichever side that is.
                    var into = g.normal
                    if !outline.isEmpty {
                        let anchor = Self.labelAnchor(in: outline)
                        if into.dot(anchor - g.midpoint) < 0 { into = -into }
                    }
                    let hingeAtStart = opening.swing?.hingeAtStart ?? true
                    let hinge = hingeAtStart ? lo : hi
                    let leafEnd = hinge + into * opening.width
                    d.line(from: f.point(hinge), to: f.point(leafEnd),
                           stroke: style.doorColour, lineWidth: 1.1)

                    // The arc runs from the open leaf back to the shut position.
                    let hingePoint = f.point(hinge)
                    let openPoint = f.point(leafEnd)
                    let shutPoint = f.point(hingeAtStart ? hi : lo)
                    let startDegrees = atan2(openPoint.y - hingePoint.y,
                                             openPoint.x - hingePoint.x) * 180 / .pi
                    var endDegrees = atan2(shutPoint.y - hingePoint.y,
                                           shutPoint.x - hingePoint.x) * 180 / .pi
                    // Take the short way round, so the arc covers the quadrant it should.
                    while endDegrees - startDegrees > 180 { endDegrees -= 360 }
                    while endDegrees - startDegrees < -180 { endDegrees += 360 }
                    d.add(.arc(
                        centre: hingePoint, radius: f.length(opening.width),
                        startDegrees: startDegrees, endDegrees: endDegrees,
                        stroke: style.doorColour, lineWidth: 0.7, dash: [3, 2]
                    ))

                case .opening:
                    break // the gap alone reads as an opening
                }
            }
        }
    }

    func furniture(level: Level, frame f: Frame, into d: inout PlanDrawing) {
        for room in level.rooms {
            for item in room.furniture {
                let halfW = item.dimensions.x / 2, halfD = item.dimensions.z / 2
                let c = cos(item.rotation), s = sin(item.rotation)
                let corners = [
                    Point2(-halfW, -halfD), Point2(halfW, -halfD),
                    Point2(halfW, halfD), Point2(-halfW, halfD),
                ].map { p in
                    Point2(item.center.x + p.x * c - p.y * s,
                           item.center.y + p.x * s + p.y * c)
                }
                d.polygon(corners.map(f.point), stroke: style.furnitureStroke,
                          lineWidth: 0.8, dash: [4, 2])
            }
        }
    }

    func labels(level: Level, frame f: Frame, into d: inout PlanDrawing) {
        let inside = InsideDimensions(level: level)
        for room in level.rooms {
            let outline = inside.insideOutline(room: room.id)
            guard outline.count >= 3 else { continue }
            let anchor = f.point(Self.labelAnchor(in: outline))

            d.text(room.name, at: anchor, size: style.roomNameSize,
                   colour: style.textColour, bold: true, anchor: .middle)
            d.text(formatter.area(squareMetres: Polygon2.area(outline)),
                   at: PlanDrawing.Point(anchor.x, anchor.y + 12),
                   size: style.noteSize, colour: style.mutedColour, anchor: .middle)

            var line = anchor.y + 23
            if style.showCeilingNotes, !room.ceilingSurface.isFlat {
                d.text(room.ceilingSurface.describe(formatter),
                       at: PlanDrawing.Point(anchor.x, line),
                       size: style.noteSize, colour: style.ceilingNoteColour, anchor: .middle)
                line += 10
            } else if style.showCeilingNotes {
                d.text("Ceiling \(formatter.bothCompact(room.ceilingHeight))",
                       at: PlanDrawing.Point(anchor.x, line),
                       size: style.noteSize, colour: style.mutedColour, anchor: .middle)
                line += 10
            }
            if room.isOpenToBelow {
                d.text("OPEN TO BELOW", at: PlanDrawing.Point(anchor.x, line),
                       size: style.noteSize, colour: style.openNoteColour, anchor: .middle)
            }
        }
    }

    /// A point inside the room to hang the label on.
    ///
    /// The centroid is wrong for an L-shaped room, where it can land in the notch — outside
    /// the room. When that happens the middle of the widest span that *is* inside is used,
    /// which puts the label somewhere a reader would expect to find it.
    public static func labelAnchor(in outline: [Point2]) -> Point2 {
        let centroid = Polygon2.centroid(outline)
        if Polygon2.contains(outline, centroid) { return centroid }

        let box = Polygon2.boundingBox(outline)
        var best: (point: Point2, span: Double) = (centroid, -1)
        let rows = 24, steps = 60
        for i in 0..<rows {
            let y = box.min.y + (box.max.y - box.min.y) * (Double(i) + 0.5) / Double(rows)
            var runStart: Double?
            var previousInside = false
            for j in 0...steps {
                let x = box.min.x + (box.max.x - box.min.x) * Double(j) / Double(steps)
                let inside = Polygon2.contains(outline, Point2(x, y))
                if inside, !previousInside { runStart = x }
                if !inside, previousInside, let start = runStart {
                    if x - start > best.span { best = (Point2((start + x) / 2, y), x - start) }
                }
                previousInside = inside
            }
            if previousInside, let start = runStart, box.max.x - start > best.span {
                best = (Point2((start + box.max.x) / 2, y), box.max.x - start)
            }
        }
        return best.span > 0 ? best.point : centroid
    }

    /// Inside dimensions on every wall, in both units.
    func dimensions(level: Level, frame f: Frame, into d: inout PlanDrawing) {
        let inside = InsideDimensions(level: level)
        var drawn = Set<String>()

        for room in level.rooms {
            let outline = inside.insideOutline(room: room.id)
            let anchor = outline.count >= 3 ? Self.labelAnchor(in: outline) : nil
            for wall in room.walls {
                guard let length = inside.insideLength(wall: wall.id, room: room.id),
                      length > 0.3 else { continue }
                let g = wall.current
                // A shared wall has a different inside length in each room, so both are
                // worth drawing; the key keeps a wall from being dimensioned twice for the
                // same room.
                let key = "\(MeshBuilder.centrelineKey(g))|\(room.id)"
                guard !drawn.contains(key) else { continue }
                drawn.insert(key)

                var into = g.normal
                if let anchor, into.dot(anchor - g.midpoint) < 0 { into = -into }
                let mid = g.midpoint + into * (g.thickness / 2 + 0.13)
                let p = f.point(mid)

                let degrees = atan2(g.direction.y, g.direction.x) * 180 / .pi
                // SVG y grows downwards, so the on-page angle is the negative of the plan
                // angle. Keep the text the right way up either way.
                var rotation = -degrees
                if rotation > 90 { rotation -= 180 }
                if rotation < -90 { rotation += 180 }

                d.text(formatter.bothCompact(length), at: p,
                       size: style.dimensionSize, colour: style.dimensionColour,
                       anchor: .middle, rotationDegrees: rotation)
            }
        }
    }

    /// Stair arrows, so the plan shows where the storeys join and which way is up.
    func stairs(level: Level, project: Project, frame f: Frame, into d: inout PlanDrawing) {
        for connection in project.verticalConnections(touching: level.id)
        where connection.kind == .stair {
            let isLower = connection.lowerLevel == level.id
            let roomID = isLower ? connection.lowerRoom : connection.upperRoom
            guard let room = level.rooms.first(where: { $0.id == roomID }) else { continue }
            let outline = room.floorOutline
            guard outline.count >= 3 else { continue }

            let box = Polygon2.boundingBox(outline)
            let centre = Self.labelAnchor(in: outline)
            let vertical = (box.max.y - box.min.y) >= (box.max.x - box.min.x)
            let half = (vertical ? box.max.y - box.min.y : box.max.x - box.min.x) / 2 - 0.2
            guard half > 0.1 else { continue }
            let high = vertical ? Point2(centre.x, centre.y + half) : Point2(centre.x + half, centre.y)
            let low = vertical ? Point2(centre.x, centre.y - half) : Point2(centre.x - half, centre.y)

            // The arrow points the way you climb: up from the lower storey, down from the
            // upper one.
            let tail = f.point(isLower ? low : high)
            let tip = f.point(isLower ? high : low)
            d.line(from: tail, to: tip, stroke: style.doorColour, lineWidth: 1.1)

            // Arrowhead.
            let angle = atan2(tip.y - tail.y, tip.x - tail.x)
            let size = 6.0
            d.polygon([
                tip,
                PlanDrawing.Point(tip.x - size * cos(angle - 0.4), tip.y - size * sin(angle - 0.4)),
                PlanDrawing.Point(tip.x - size * cos(angle + 0.4), tip.y - size * sin(angle + 0.4)),
            ], fill: style.doorColour)

            // Set near the tail and pushed to one side, so it does not land on top of the
            // room's own name, which sits at the middle.
            let risers = connection.riserCount.map { " · \($0) risers" } ?? ""
            let along = 0.18
            let base = PlanDrawing.Point(
                tail.x + (tip.x - tail.x) * along,
                tail.y + (tip.y - tail.y) * along
            )
            let sideways = 9.0
            d.text((isLower ? "UP" : "DN") + risers,
                   at: PlanDrawing.Point(
                       base.x - sideways * sin(angle), base.y + sideways * cos(angle)
                   ),
                   size: style.noteSize, colour: style.doorColour, anchor: .middle,
                   rotationDegrees: vertical ? -90 : 0)
        }
    }

    func footer(level: Level, project: Project, height: Double, into d: inout PlanDrawing) {
        let y = height - style.margin + 4
        let metre = style.pointsPerMetre
        let x = style.margin

        // A two-metre scale bar, alternating filled and open.
        d.polygon([
            PlanDrawing.Point(x, y), PlanDrawing.Point(x + metre, y),
            PlanDrawing.Point(x + metre, y + 5), PlanDrawing.Point(x, y + 5),
        ], fill: style.wallFill)
        d.polygon([
            PlanDrawing.Point(x + metre, y), PlanDrawing.Point(x + metre * 2, y),
            PlanDrawing.Point(x + metre * 2, y + 5), PlanDrawing.Point(x + metre, y + 5),
        ], stroke: style.wallFill, lineWidth: 0.7)
        d.text("0", at: PlanDrawing.Point(x, y + 16), size: 8, colour: style.mutedColour)
        d.text("1 m", at: PlanDrawing.Point(x + metre, y + 16), size: 8,
               colour: style.mutedColour, anchor: .middle)
        d.text("2 m (6′ 6¾″)", at: PlanDrawing.Point(x + metre * 2, y + 16), size: 8,
               colour: style.mutedColour, anchor: .middle)

        // What the drawing is and is not, so nobody builds from it unwarned.
        let measured = level.rooms.flatMap(\.measurements).filter(\.isUsable).count
        d.text("""
        Dimensions are inside faces, from the corrected model. \(measured) laser \
        reading\(measured == 1 ? "" : "s") applied. \(AppInfo.name) — not a surveyed drawing.
        """, at: PlanDrawing.Point(d.width - style.margin, y + 16),
             size: 8, colour: style.mutedColour, anchor: .end)
    }
}
