import Foundation

/// A room-by-room report: dimensions, ceilings, openings, furniture and notes.
///
/// This is the document to hand to a contractor, an insurer or an estate agent, so it leads
/// with what each room measures and is explicit about where the numbers came from — which
/// walls were measured with the laser, which were left to the scan, and what the correction
/// changed. A number with no provenance is worse than no number.
public struct InventoryPDFExporter: Sendable {

    public struct Style: Sendable {
        public var pageSize: (width: Double, height: Double) = PDFWriter.PageSize.usLetter.size
        public var margin: Double = 54
        public var bodySize: Double = 9.5
        public var headingSize: Double = 13
        public var titleSize: Double = 20
        public var lineHeight: Double = 13.5
        public var rule = PlanDrawing.Colour(hex: "#cccccc")
        public var muted = PlanDrawing.Colour(hex: "#666666")
        public var text = PlanDrawing.Colour(hex: "#1a1a1a")
        public var accent = PlanDrawing.Colour(hex: "#8a1c1c")
        public init() {}
    }

    public var style: Style
    public var formatter: DimensionFormatter

    public init(style: Style = Style(), formatter: DimensionFormatter = .standard) {
        self.style = style
        self.formatter = formatter
    }

    /// Lays the report out across as many pages as it needs.
    public func pdf(
        for project: Project, reports: [CorrectionReport] = [],
        construction: ConstructionErrorModel = .typical
    ) -> Data {
        let accuracyByWall = Dictionary(
            reports.flatMap(\.accuracy).map { ($0.wallID, $0) }, uniquingKeysWith: { a, _ in a }
        )
        var layout = Layout(style: style)
        let fmt = formatter

        // --- Title page header ---
        layout.title(project.name)
        layout.subtitle("Room inventory · \(Self.dateString()) · \(AppInfo.name)")
        layout.gap(6)

        let allRooms = project.allRooms
        let totalArea = allRooms.filter(\.hasFloorSlab).reduce(0.0) { $0 + $1.floorAreaSquareMetres }
        let measured = allRooms.flatMap(\.measurements).filter(\.isUsable).count

        layout.keyValues([
            ("Levels", "\(project.levels.count)"),
            ("Rooms", "\(allRooms.count)"),
            ("Floor area", fmt.area(squareMetres: totalArea)),
            ("Laser readings applied", "\(measured)"),
            ("Doors and windows", "\(allRooms.reduce(0) { $0 + $1.openings.count })"),
            ("Furniture recorded", "\(allRooms.reduce(0) { $0 + $1.furniture.count })"),
        ])

        // Two different statements, kept apart on purpose: how well the readings agree
        // with each other, and how well the house is actually known.
        let accuracy = reports.flatMap(\.accuracy)
        if let worst = reports.map(\.worstResidual).max() {
            layout.gap(4)
            layout.body(
                "Readings agree with the model to within \(fmt.tolerance(worst)).",
                colour: style.muted
            )
        }
        if let widest = accuracy.map(\.confidenceInterval95).max() {
            let within = widest <= Length.fromInches(1)
            let tail = within ? ", inside the one-inch target." : "."
            let bound = fmt.tolerance(widest)
            layout.body(
                "Every dimension is known to within ±\(bound) (95% confidence)\(tail)",
                colour: within ? style.muted : style.accent
            )
            let limitedByBuilding = accuracy.filter { $0.limitedBy == .construction }.count
            if limitedByBuilding > 0 {
                layout.body("""
                \(limitedByBuilding) of \(accuracy.count) walls are limited by how straight \
                the wall itself is rather than by the measurements: more readings on those \
                would not improve them.
                """, colour: style.muted)
            }
            let needingWork = accuracy.filter { $0.confidenceInterval95 > Length.fromInches(1) }
            if !needingWork.isEmpty {
                layout.gap(3)
                layout.body("""
                \(needingWork.count) wall\(needingWork.count == 1 ? " is" : "s are") not yet \
                known to within an inch. \(needingWork.count == 1 ? "It needs" : "They need") \
                another reading — listed at the end.
                """, colour: style.accent)
            }
        }

        let conflicts = reports.flatMap(\.conflicts)
        if !conflicts.isEmpty {
            layout.gap(4)
            layout.body("\(conflicts.count) measurement conflict\(conflicts.count == 1 ? "" : "s") "
                        + "need attention — see the end of this report.", colour: style.accent)
        }

        // --- Each level ---
        for level in project.levels.sorted(by: { $0.elevation < $1.elevation }) {
            layout.pageBreak()
            layout.heading("\(level.name)")
            layout.subtitle(
                "Floor at \(fmt.bothCompact(level.elevation)) · "
                + "\(level.rooms.count) room\(level.rooms.count == 1 ? "" : "s")"
            )
            layout.rule()

            let inside = InsideDimensions(level: level)
            for room in level.rooms.sorted(by: { $0.name < $1.name }) {
                layout.need(90)
                layout.roomHeading(room.name, category: room.category.displayName)

                // Dimensions.
                let outline = inside.insideOutline(room: room.id)
                let area = outline.count >= 3 ? Polygon2.area(outline) : room.floorAreaSquareMetres
                var facts: [(String, String)] = [
                    ("Floor area", fmt.area(squareMetres: area)),
                    ("Ceiling", room.ceilingSurface.describe(fmt)),
                ]
                if !room.ceilingSurface.isFlat {
                    facts.append(("Volume", String(format: "%.1f m³ / %.0f cu ft",
                                                   room.volumeCubicMetres,
                                                   room.volumeCubicMetres * 35.3147)))
                }
                if let longest = inside.longestInsideDiagonal(room: room.id) {
                    facts.append(("Longest diagonal", fmt.both(longest.length)))
                }
                if room.isOpenToBelow { facts.append(("Note", "Open to the level below")) }
                else if room.floorIsOpen { facts.append(("Note", "Floor open to the level below")) }
                layout.keyValues(facts, indent: 12)

                // Walls, with where each number came from.
                let measuredWalls = Set(
                    room.measurements.filter(\.isUsable).compactMap(\.target.primaryWallID)
                )
                layout.gap(3)
                layout.tableHeader(["Wall", "Inside length", "Known to", "Height", "Source"],
                                   widths: [112, 134, 74, 108, 72], indent: 12)
                for wall in room.walls {
                    guard let length = inside.insideLength(wall: wall.id, room: room.id) else { continue }
                    let profile = room.ceilingSurface.profile(along: wall.current.segment)
                    let low = profile.map(\.height).min() ?? wall.current.height
                    let high = profile.map(\.height).max() ?? wall.current.height
                    let height = abs(high - low) < 1e-3
                        ? fmt.bothCompact(high)
                        : "\(fmt.bothCompact(low))–\(fmt.bothCompact(high))"
                    let known = accuracyByWall[wall.id]
                        .map { "±\(fmt.tolerance($0.confidenceInterval95, includeMetric: false))" } ?? "—"
                    layout.tableRow(
                        [wall.label, fmt.both(length), known, height,
                         measuredWalls.contains(wall.id) ? "laser" : "scan"],
                        widths: [112, 134, 74, 108, 72], indent: 12,
                        emphasise: measuredWalls.contains(wall.id)
                    )
                }

                // Openings.
                if !room.openings.isEmpty {
                    layout.gap(3)
                    layout.tableHeader(["Opening", "Width", "Height", "Sill"],
                                       widths: [150, 150, 110, 90], indent: 12)
                    for opening in room.openings.sorted(by: { $0.kind.displayName < $1.kind.displayName }) {
                        layout.tableRow([
                            opening.kind.displayName,
                            fmt.both(opening.width),
                            fmt.both(opening.height),
                            opening.sill > 1e-3 ? fmt.bothCompact(opening.sill) : "—",
                        ], widths: [150, 150, 110, 90], indent: 12)
                    }
                }

                // Furniture and fittings.
                if !room.furniture.isEmpty {
                    layout.gap(3)
                    layout.label("Furniture and fittings", indent: 12)
                    for item in room.furniture.sorted(by: { $0.category < $1.category }) {
                        layout.body(
                            "· \(item.category.capitalized) — "
                            + "\(fmt.bothCompact(item.dimensions.x)) wide, "
                            + "\(fmt.bothCompact(item.dimensions.z)) deep, "
                            + "\(fmt.bothCompact(item.dimensions.y)) high",
                            indent: 18, colour: style.muted
                        )
                    }
                }

                // Notes the review or the user added.
                if !room.inventoryNotes.isEmpty {
                    layout.gap(3)
                    layout.label("Fixtures and notes", indent: 12)
                    for note in room.inventoryNotes.sorted(by: { $0.category < $1.category }) {
                        var line = "· \(note.category): \(note.description)"
                        if let brand = note.brandOrModel { line += " (\(brand))" }
                        if note.approximateCount > 1 { line += " ×\(note.approximateCount)" }
                        // Say plainly which of these a model wrote rather than a person.
                        if note.llmGenerated && !note.editedByUser { line += " [suggested]" }
                        layout.body(line, indent: 18, colour: style.muted)
                    }
                }

                layout.gap(8)
                layout.rule()
            }
        }

        // --- Conflicts, last, so they are not buried ---
        if !conflicts.isEmpty {
            layout.pageBreak()
            layout.heading("Measurements that disagree")
            layout.body("""
            Each of these is a reading that does not fit the rest of the model. Re-measure \
            before trusting the room it belongs to.
            """, colour: style.muted)
            layout.rule()
            for conflict in conflicts {
                layout.need(40)
                let room = project.allRooms.first { $0.id == conflict.roomID }
                layout.body(
                    "\(room?.name ?? "Unknown room") — off by \(fmt.signedInches(conflict.residual))",
                    colour: style.text
                )
                layout.body(conflict.explanation, indent: 12, colour: style.muted)
                layout.gap(5)
            }
        }

        // --- Walls that are not yet good enough ---
        let needingWork = accuracy
            .filter { $0.confidenceInterval95 > Length.fromInches(1) }
            .sorted { $0.confidenceInterval95 > $1.confidenceInterval95 }
        if !needingWork.isEmpty {
            layout.pageBreak()
            layout.heading("Walls that need another reading")
            layout.body("""
            These are not yet known to within an inch. For each one the limit is the \
            measurement rather than the building, so a laser reading would fix it.
            """, colour: style.muted)
            layout.rule()
            layout.tableHeader(["Wall", "Length", "Known to", "Limited by"],
                               widths: [190, 140, 90, 80], indent: 0)
            for wall in needingWork {
                layout.tableRow([
                    "\(wall.roomName) — \(wall.wallLabel)",
                    fmt.both(wall.length),
                    "±\(fmt.tolerance(wall.confidenceInterval95, includeMetric: false))",
                    wall.limitedBy.rawValue,
                ], widths: [190, 140, 90, 80], indent: 0)
            }
        }

        // --- What this document is ---
        layout.pageBreak()
        layout.heading("About these numbers")
        layout.rule()
        layout.body("""
        Lengths are inside faces: wall surface to wall surface, which is what a laser \
        measures and what a tape across the room will show. Walls are stored as centrelines, \
        so a dimension here is shorter than the centreline figure by half a wall thickness at \
        each end.
        """)
        layout.gap(4)
        layout.body("""
        Walls marked "laser" were measured directly and are the ones to rely on. Walls marked \
        "scan" come from the phone's LiDAR capture, adjusted by the correction solver to fit \
        the readings around them; expect them to be good to an inch or two rather than an \
        eighth of an inch.
        """)
        layout.gap(4)
        layout.body("""
        Sloped and cathedral ceilings are given as a range from eaves to ridge, and the volume \
        follows the real ceiling rather than assuming a box.
        """)
        layout.gap(6)
        layout.label("What \"known to\" means")
        layout.body("""
        Three separate things limit a dimension. They are kept apart rather than confused, \
        because only two of them can be improved and the advice differs completely.
        """)
        layout.gap(3)
        layout.body("""
        The phone's LiDAR measures by timing a pulse of light, so its error grows with \
        distance and with how obliquely the beam strikes a surface. Worse, it does not \
        measure corners at all: it fits planes and intersects them, and an intersection is \
        less certain than either plane — badly so where walls meet at anything other than a \
        right angle. This is why the chamfered and inset rooms here carry wider figures, and \
        why the scan alone cannot reach an inch.
        """)
        layout.gap(3)
        layout.body("""
        The laser meter is about ten times better and barely cares about distance, which is \
        why it is worth carrying. Its real limit is aiming: a beam a couple of degrees off \
        square measures the hypotenuse and reads long, never short, by a few millimetres at \
        room distances. That is a bias, so taking the reading again does not average it out.
        """)
        layout.gap(3)
        layout.body("""
        The building is the floor under both. A stud wall bows about a quarter of an inch \
        over ten feet, leans off plumb, and varies in thickness. No instrument reduces any \
        of this. A wall marked "limited by construction" is already as well known as it can \
        be, and measuring it again is wasted effort.
        """)
        layout.gap(4)
        layout.body("""
        Because the model draws walls as straight vertical planes, it cannot represent a bow \
        or a lean; those show up instead as the tolerance on each dimension. Treat a figure \
        here as the distance between the wall faces near where the reading was taken, give or \
        take the stated amount — not as a guarantee that the wall is that distance away \
        everywhere along its length. This is not a surveyed drawing.
        """)
        layout.gap(4)
        let limit = construction.longestWallMeeting(Length.fromInches(1))
        layout.body("""
        One consequence is worth stating plainly: on a wall longer than about \
        \(fmt.feetInches(limit)), bow alone passes an inch, so no number of readings will \
        pin its length to an inch as a single figure. Walls that long are listed above with \
        their real tolerance rather than a flattering one.
        """)

        return PDFWriter(title: "\(project.name) — room inventory").data(pages: layout.finish())
    }

    static func dateString() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMMM yyyy"
        formatter.locale = Locale(identifier: "en_GB")
        return formatter.string(from: Date())
    }

    // MARK: - Layout

    /// Flows text down a page and starts a new one when it runs out of room.
    struct Layout {
        let style: Style
        var pages: [PDFWriter.Page] = []
        var content = PDFWriter.Content()
        var y: Double

        init(style: Style) {
            self.style = style
            y = style.margin
            content.fill((1, 1, 1))
            content.polygon([(0, 0), (style.pageSize.width, 0),
                             (style.pageSize.width, style.pageSize.height),
                             (0, style.pageSize.height)], fill: true, stroke: false)
        }

        var bottom: Double { style.pageSize.height - style.margin }
        /// PDF's origin is bottom-left; this layout counts down from the top.
        func flip(_ top: Double) -> Double { style.pageSize.height - top }

        mutating func need(_ space: Double) {
            if y + space > bottom { pageBreak() }
        }

        mutating func pageBreak() {
            guard y > style.margin else { return }
            pages.append(PDFWriter.Page(width: style.pageSize.width,
                                        height: style.pageSize.height,
                                        content: content.operators))
            content = PDFWriter.Content()
            content.fill((1, 1, 1))
            content.polygon([(0, 0), (style.pageSize.width, 0),
                             (style.pageSize.width, style.pageSize.height),
                             (0, style.pageSize.height)], fill: true, stroke: false)
            y = style.margin
        }

        mutating func finish() -> [PDFWriter.Page] {
            pageBreak()
            return pages
        }

        mutating func gap(_ amount: Double) { y += amount }

        mutating func title(_ s: String) {
            need(30)
            content.fill((style.text.r, style.text.g, style.text.b))
            y += style.titleSize
            content.text(s, x: style.margin, y: flip(y), size: style.titleSize, bold: true)
            y += 6
        }

        mutating func heading(_ s: String) {
            need(28)
            content.fill((style.text.r, style.text.g, style.text.b))
            y += style.headingSize
            content.text(s, x: style.margin, y: flip(y), size: style.headingSize, bold: true)
            y += 4
        }

        mutating func roomHeading(_ name: String, category: String) {
            need(26)
            y += style.bodySize + 2
            content.fill((style.text.r, style.text.g, style.text.b))
            content.text(name, x: style.margin, y: flip(y), size: style.bodySize + 1.5, bold: true)
            let width = PDFWriter.textWidth(name, size: style.bodySize + 1.5, bold: true)
            content.fill((style.muted.r, style.muted.g, style.muted.b))
            content.text(category, x: style.margin + width + 8, y: flip(y), size: style.bodySize - 1)
            y += 4
        }

        mutating func subtitle(_ s: String) {
            need(16)
            y += style.bodySize
            content.fill((style.muted.r, style.muted.g, style.muted.b))
            content.text(s, x: style.margin, y: flip(y), size: style.bodySize)
            y += 3
        }

        mutating func label(_ s: String, indent: Double = 0) {
            need(16)
            y += style.bodySize
            content.fill((style.muted.r, style.muted.g, style.muted.b))
            content.text(s, x: style.margin + indent, y: flip(y), size: style.bodySize - 0.5, bold: true)
            y += 2
        }

        /// Body text, wrapped to the page width.
        mutating func body(_ s: String, indent: Double = 0, colour: PlanDrawing.Colour? = nil) {
            let c = colour ?? style.text
            let width = style.pageSize.width - style.margin * 2 - indent
            for line in Self.wrap(s, width: width, size: style.bodySize) {
                need(style.lineHeight)
                y += style.bodySize
                content.fill((c.r, c.g, c.b))
                content.text(line, x: style.margin + indent, y: flip(y), size: style.bodySize)
                y += style.lineHeight - style.bodySize
            }
        }

        mutating func keyValues(_ pairs: [(String, String)], indent: Double = 0) {
            for (key, value) in pairs {
                need(style.lineHeight)
                y += style.bodySize
                content.fill((style.muted.r, style.muted.g, style.muted.b))
                content.text(key, x: style.margin + indent, y: flip(y), size: style.bodySize)
                content.fill((style.text.r, style.text.g, style.text.b))
                content.text(value, x: style.margin + indent + 150, y: flip(y), size: style.bodySize)
                y += style.lineHeight - style.bodySize
            }
        }

        mutating func tableHeader(_ cells: [String], widths: [Double], indent: Double) {
            need(style.lineHeight * 2)
            y += style.bodySize
            content.fill((style.muted.r, style.muted.g, style.muted.b))
            var x = style.margin + indent
            for (cell, width) in zip(cells, widths) {
                content.text(cell, x: x, y: flip(y), size: style.bodySize - 1, bold: true)
                x += width
            }
            y += 3
            rule(indent: indent)
        }

        mutating func tableRow(
            _ cells: [String], widths: [Double], indent: Double, emphasise: Bool = false
        ) {
            need(style.lineHeight)
            y += style.bodySize
            var x = style.margin + indent
            for (index, pair) in zip(cells, widths).enumerated() {
                let colour = (emphasise && index == 1) ? style.text : (index == 0 ? style.text : style.muted)
                content.fill((colour.r, colour.g, colour.b))
                content.text(pair.0, x: x, y: flip(y), size: style.bodySize - 0.5,
                             bold: emphasise && index == 1)
                x += pair.1
            }
            y += style.lineHeight - style.bodySize
        }

        mutating func rule(indent: Double = 0) {
            need(6)
            y += 3
            content.stroke((style.rule.r, style.rule.g, style.rule.b))
            content.lineWidth(0.5)
            content.dash([])
            content.line(from: (style.margin + indent, flip(y)),
                         to: (style.pageSize.width - style.margin, flip(y)))
            y += 5
        }

        /// Greedy word wrap against the approximate Helvetica metrics.
        static func wrap(_ s: String, width: Double, size: Double) -> [String] {
            var lines: [String] = []
            for paragraph in s.components(separatedBy: "\n") {
                var line = ""
                for word in paragraph.split(separator: " ", omittingEmptySubsequences: true) {
                    let candidate = line.isEmpty ? String(word) : line + " " + word
                    if PDFWriter.textWidth(candidate, size: size) > width, !line.isEmpty {
                        lines.append(line)
                        line = String(word)
                    } else {
                        line = candidate
                    }
                }
                if !line.isEmpty { lines.append(line) }
            }
            return lines.isEmpty ? [""] : lines
        }
    }
}
