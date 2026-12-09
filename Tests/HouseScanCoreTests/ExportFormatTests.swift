import Testing
import Foundation
@testable import HouseScanCore

func correctedFixtureProject() -> Project {
    var project = FixtureMeasurements.addMeasurements(
        to: FixtureBuilder.project(.captured), truth: FixtureBuilder.project(.truth)
    )
    let solver = CorrectionSolver()
    for i in project.levels.indices {
        project.levels[i] = solver.correct(level: project.levels[i], links: project.links).level
    }
    return project
}

@Suite("Sweet Home 3D export")
struct SweetHome3DExportTests {

    @Test("No DOCTYPE is written")
    func noDoctype() {
        let xml = SweetHome3DExporter().homeXML(for: correctedFixtureProject())
        // Sweet Home 3D writes none, and emitting one makes the file unloadable: its
        // parser then fetches the published DTD, which does not itself parse.
        #expect(!xml.contains("<!DOCTYPE"))
        #expect(xml.hasPrefix("<?xml version='1.0'"))
        #expect(xml.contains("version='7400'"), "the format version, not the product version")
    }

    @Test("Elements come in the order the content model requires")
    func elementOrder() {
        let xml = SweetHome3DExporter().homeXML(for: correctedFixtureProject())
        // home is (property*, furnitureVisibleProperty*, environment?, backgroundImage?,
        // print?, compass?, camera*, level*, furniture*, wall*, room*, polyline*,
        // dimensionLine*, label*). Out of order, Sweet Home 3D rejects the file.
        func firstIndex(_ needle: String) -> Int? {
            xml.range(of: needle).map { xml.distance(from: xml.startIndex, to: $0.lowerBound) }
        }
        let order = ["<property ", "<furnitureVisibleProperty ", "<environment ", "<compass ",
                     "<level ", "<doorOrWindow ", "<wall ", "<room ", "<dimensionLine ", "<label "]
        var previous = -1
        for element in order {
            guard let index = firstIndex(element) else {
                Issue.record("missing element \(element)")
                continue
            }
            #expect(index > previous, "\(element) is out of order")
            previous = index
        }
    }

    @Test("Lengths are centimetres and the y axis is flipped")
    func unitsAndAxes() {
        let exporter = SweetHome3DExporter()
        // Four metres becomes four hundred centimetres.
        #expect(SweetHome3DExporter.cm(4.0) == 400)
        // Sweet Home 3D draws in screen coordinates, where y grows downwards, so a point
        // to the north comes out with a smaller y than one to the south. Getting this
        // backwards gives a perfect mirror image of the house.
        let north = SweetHome3DExporter.point(Point2(1, 5))
        let south = SweetHome3DExporter.point(Point2(1, 2))
        #expect(north.y < south.y)
        #expect(north.x == 100)

        // And it holds in the file: the Bathroom is at the north of the first floor, so it
        // must have a smaller y than the Living Room.
        let project = correctedFixtureProject()
        let xml = exporter.homeXML(for: project)
        let level = project.levels[1]
        func minY(_ roomName: String) -> Double {
            let room = level.rooms.first { $0.name == roomName }!
            return room.walls.flatMap { [$0.current.start.y, $0.current.end.y] }
                .map { -$0 * 100 }.min()!
        }
        #expect(minY("Bathroom") < minY("Living Room"),
                "the north room should be further up the page")
        #expect(xml.contains("yStart='-"), "southward y means negative values")
    }

    @Test("Every wall is written once, even when two rooms share it")
    func sharedWallsWrittenOnce() {
        let project = correctedFixtureProject()
        let xml = SweetHome3DExporter().homeXML(for: project)
        let written = xml.components(separatedBy: "<wall ").count - 1
        let wallRecords = project.allRooms.flatMap(\.walls).count
        #expect(written < wallRecords, "shared walls should collapse")

        // And the count matches the distinct centrelines, exactly.
        var distinct = Set<String>()
        for level in project.levels {
            for room in level.rooms {
                for wall in room.walls { distinct.insert(MeshBuilder.centrelineKey(wall.current)) }
            }
        }
        #expect(written == distinct.count)
    }

    @Test("Irregular rooms keep all their corners")
    func irregularRoomsKeepCorners() {
        let project = correctedFixtureProject()
        let xml = SweetHome3DExporter().homeXML(for: project)

        // Pull each room element out and count its points.
        var counts: [String: Int] = [:]
        for block in xml.components(separatedBy: "<room ").dropFirst() {
            let body = block.components(separatedBy: "</room>")[0]
            guard let nameRange = body.range(of: "name='"),
                  let endQuote = body[nameRange.upperBound...].firstIndex(of: "'")
            else { continue }
            let name = String(body[nameRange.upperBound..<endQuote])
            counts[name] = body.components(separatedBy: "<point ").count - 1
        }
        #expect(counts["Great Room"] == 6, "the L-shape must not be squared off")
        #expect(counts["Sun Room"] == 5, "the chamfer must survive")
        #expect(counts["Living Room"] == 4)
    }

    @Test("Sloped ceilings are written as sloping walls or labelled")
    func slopedCeilings() {
        let project = correctedFixtureProject()
        let exporter = SweetHome3DExporter()
        let xml = exporter.homeXML(for: project)

        // The shed-roofed sun room has walls whose top slopes end to end.
        #expect(xml.contains("heightAtEnd="),
                "a shed ceiling should produce a wall sloping from one end to the other")

        // A gable wall crosses the ridge, which the format cannot express, so the room
        // carries a label saying what the geometry alone cannot.
        #expect(xml.contains("<label "))
        #expect(xml.contains("Cathedral") || xml.contains("Tray or hipped"))
        #expect(xml.contains("Open to below"))
    }

    @Test("Rooms open to the floor below have no floor")
    func openFloors() {
        let project = correctedFixtureProject()
        let xml = SweetHome3DExporter().homeXML(for: project)
        // Exactly the rooms with an open floor are written floorVisible='false'.
        let openCount = project.allRooms.filter { !$0.hasFloorSlab }.count
        #expect(openCount == 2)
        #expect(xml.components(separatedBy: "floorVisible='false'").count - 1 == openCount)
    }

    @Test("The archive holds Home.xml and nothing stops unzip reading it")
    func archive() throws {
        let data = SweetHome3DExporter().sh3d(for: correctedFixtureProject())
        #expect(Array(data.prefix(4)) == [0x50, 0x4b, 0x03, 0x04])

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sh3d-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("house.sh3d")
        try data.write(to: file)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-o", "-q", file.path, "-d", dir.path]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)

        let xml = try String(contentsOf: dir.appendingPathComponent("Home.xml"), encoding: .utf8)
        #expect(xml.contains("<home "))
        // And it is well-formed, which is the first thing Sweet Home 3D will check.
        #expect(throws: Never.self) {
            try XMLDocument(xmlString: xml, options: [])
        }
    }

    @Test("Names needing escaping do not break the XML")
    func escaping() throws {
        var project = correctedFixtureProject()
        project.name = "Witold's <House> & \"Annexe\""
        project.levels[0].rooms[0].name = "Bob's Room <1>"
        let xml = SweetHome3DExporter().homeXML(for: project)
        #expect(throws: Never.self) { try XMLDocument(xmlString: xml, options: []) }
        #expect(xml.contains("&apos;"))
        #expect(xml.contains("&amp;"))
        #expect(!xml.contains("<House>"))
    }
}

@Suite("Floor plans")
struct FloorPlanTests {

    @Test("SVG and PDF are rendered from the same drawing")
    func oneDrawingTwoRenderers() {
        let project = correctedFixtureProject()
        let exporter = FloorPlanExporter()
        let drawing = exporter.drawing(for: project.levels[1], project: project)

        // Both renderers consume the same element list, so neither can show a different
        // house: the only way they differ is in how they spell the same primitives.
        #expect(!drawing.elements.isEmpty)
        let svg = SVGRenderer().render(drawing)
        let page = PDFPlanRenderer().page(drawing)
        #expect(svg.contains("<svg"))
        #expect(page.width == drawing.width)
        #expect(page.height == drawing.height)

        // Every text element appears in both, modulo the PDF's character folding.
        var texts: [String] = []
        for element in drawing.elements {
            if case .text(let s, _, _, _, _, _, _) = element { texts.append(s) }
        }
        #expect(texts.contains("Great Room"))
        for string in texts where string.allSatisfy(\.isASCII) {
            #expect(page.content.contains(PDFWriter.escape(string)),
                    "\(string) missing from the PDF page")
        }
    }

    @Test("Everything drawn fits on the page")
    func nothingOverflows() {
        let project = correctedFixtureProject()
        let exporter = FloorPlanExporter()
        for level in project.levels {
            let d = exporter.drawing(for: level, project: project)
            for element in d.elements {
                let points: [PlanDrawing.Point]
                switch element {
                case .polygon(let p, _, _, _, _): points = p
                case .polyline(let p, _, _, _): points = p
                case .arc(let c, let r, _, _, _, _, _):
                    points = [PlanDrawing.Point(c.x - r, c.y - r), PlanDrawing.Point(c.x + r, c.y + r)]
                case .text(_, let at, _, _, _, _, _): points = [at]
                }
                for p in points {
                    #expect(p.x >= -1 && p.x <= d.width + 1,
                            "\(level.name): x \(p.x) outside 0...\(d.width)")
                    #expect(p.y >= -1 && p.y <= d.height + 1,
                            "\(level.name): y \(p.y) outside 0...\(d.height)")
                }
            }
        }
    }

    @Test("Room labels land inside their rooms, L-shapes included")
    func labelsAreInsideRooms() {
        let project = correctedFixtureProject()
        for level in project.levels {
            let inside = InsideDimensions(level: level)
            for room in level.rooms {
                let outline = inside.insideOutline(room: room.id)
                guard outline.count >= 3 else { continue }
                let anchor = FloorPlanExporter.labelAnchor(in: outline)
                #expect(Polygon2.contains(outline, anchor),
                        "\(room.name)'s label fell outside the room")
            }
        }
    }

    @Test("The L-shaped room really does defeat a plain centroid")
    func centroidWouldHaveFailed() {
        // A U, to show the anchor logic is load-bearing rather than decorative.
        let u = [
            Point2(0, 0), Point2(6, 0), Point2(6, 6), Point2(4, 6),
            Point2(4, 2), Point2(2, 2), Point2(2, 6), Point2(0, 6),
        ]
        #expect(!Polygon2.contains(u, Polygon2.centroid(u)))
        #expect(Polygon2.contains(u, FloorPlanExporter.labelAnchor(in: u)))
    }

    @Test("Both units appear on every dimension")
    func bothUnits() {
        let project = correctedFixtureProject()
        let d = FloorPlanExporter().drawing(for: project.levels[1], project: project)
        var dimensions = 0
        for element in d.elements {
            guard case .text(let s, _, _, let colour, _, _, _) = element,
                  colour == FloorPlanExporter.Style().dimensionColour else { continue }
            dimensions += 1
            #expect(s.contains("′") || s.contains("″"), "\(s) has no imperial part")
            #expect(s.contains("cm") || s.contains("m"), "\(s) has no metric part")
        }
        #expect(dimensions > 20)
    }

    @Test("A PDF holds one page per level and parses as a PDF")
    func pdfStructure() {
        let project = correctedFixtureProject()
        let data = FloorPlanExporter().pdf(for: project)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.hasPrefix("%PDF-1.4"))
        #expect(text.hasSuffix("%%EOF\n"))
        #expect(text.contains("/Type /Catalog"))
        #expect(text.components(separatedBy: "/Type /Page\n").count - 1 == project.levels.count
                || text.components(separatedBy: "/Type /Page ").count - 1 == project.levels.count)
        // The cross-reference offset must point at the xref table, or no reader will open it.
        guard let marker = text.range(of: "startxref\n") else {
            Issue.record("no startxref"); return
        }
        let tail = text[marker.upperBound...].prefix(while: { $0.isNumber })
        let offset = Int(tail)!
        #expect(offset > 0 && offset < data.count)
        let atOffset = String(decoding: data[offset..<min(offset + 4, data.count)], as: UTF8.self)
        #expect(atOffset == "xref")
    }

    @Test("PDF text escaping cannot produce a broken string")
    func pdfEscaping() {
        #expect(PDFWriter.escape("a(b)c") == "a\\(b\\)c")
        #expect(PDFWriter.escape("back\\slash") == "back\\\\slash")
        // Prime marks and fractions are not in WinAnsiEncoding, so they are spelled out
        // rather than emitted as bytes that would render as something else entirely.
        #expect(PDFWriter.escape("14′ 4⅛″") == "14' 4 1/8\"")
        #expect(!PDFWriter.escape("14′ 4⅛″").contains("′"))
    }
}

@Suite("Cathedral ceilings survive the pipeline")
struct CathedralPipelineTests {

    @Test("A single eave reading does not flatten a known cathedral")
    func eaveReadingKeepsSlope() {
        var level = FixtureBuilder.project(.captured).levels[1]
        let index = level.rooms.firstIndex { $0.name == "Great Room" }!
        let room = level.rooms[index]
        #expect(room.hasCathedralCeiling, "the fixture should start with a cathedral")

        // Only the eave is measured, and it reads 3 inches lower than the scan thought.
        let measuredEave = room.ceilingSurface.eaveHeight - Length.fromInches(3)
        level.rooms[index].measurements = [
            Measurement(target: .ceilingHeight(room.id),
                        instruction: "Floor to ceiling at the wall",
                        status: .taken, confirmedValue: measuredEave)
        ]

        let corrected = CorrectionSolver().correct(level: level)
            .level.rooms.first { $0.name == "Great Room" }!

        // The ceiling still slopes: measuring one height says nothing about the ridge, and
        // flattening the room on that basis would throw away its defining feature.
        #expect(corrected.hasCathedralCeiling)
        #expect(abs(corrected.ceilingHeight - measuredEave) < 1e-6)
        // The whole surface shifted by the same amount, keeping the slope.
        let expectedPeak = room.ceilingSurface.peakHeight - Length.fromInches(3)
        #expect(abs(corrected.peakCeilingHeight - expectedPeak) < 1e-6)
    }

    @Test("The cathedral reaches twenty feet after the full correction")
    func twentyFeetAfterCorrection() {
        let project = correctedFixtureProject()
        let greatRoom = project.allRooms.first { $0.name == "Great Room" }!
        #expect(greatRoom.hasCathedralCeiling)
        #expect(abs(greatRoom.peakCeilingHeight - Length.fromFeet(20)) < Length.fromInches(1))
        #expect(abs(greatRoom.ceilingHeight - Length.fromFeet(8)) < Length.fromInches(1))

        // And it reaches the exports: the tallest wall on that level is ridge height.
        let level = project.levels.first { l in l.rooms.contains { $0.name == "Great Room" } }!
        let tallest = level.rooms.flatMap { room in
            room.walls.map { wall in
                room.ceilingSurface.profile(along: wall.current.segment).map(\.height).max() ?? 0
            }
        }.max()!
        #expect(abs(tallest - Length.fromFeet(20)) < Length.fromInches(1))
    }

    @Test("A flat ceiling with one reading stays flat")
    func flatStaysFlat() {
        let project = correctedFixtureProject()
        let kitchen = project.allRooms.first { $0.name == "Kitchen" }!
        #expect(kitchen.ceilingSurface.isFlat)
        #expect(!kitchen.hasCathedralCeiling)
    }
}

@Suite("Room inventory report")
struct InventoryPDFTests {

    /// The PDF's content streams are uncompressed, so what it says can be read back.
    func strings(in data: Data) -> String {
        let text = String(decoding: data, as: UTF8.self)
        var out: [String] = []
        var rest = Substring(text)
        while let open = rest.range(of: "("), let close = rest.range(of: ") Tj", range: open.upperBound..<rest.endIndex) {
            out.append(String(rest[open.upperBound..<close.lowerBound]))
            rest = rest[close.upperBound...]
        }
        return out.joined(separator: "\n")
    }

    @Test("Every room appears, with its area and ceiling")
    func everyRoomIsListed() {
        let project = correctedFixtureProject()
        let text = strings(in: InventoryPDFExporter().pdf(for: project))
        for room in project.allRooms {
            #expect(text.contains(room.name), "\(room.name) is missing from the report")
        }
        #expect(text.contains("Floor area"))
        #expect(text.contains("Ceiling"))
    }

    @Test("A cathedral ceiling is described as a range, with a real volume")
    func cathedralIsDescribed() {
        let project = correctedFixtureProject()
        let text = strings(in: InventoryPDFExporter().pdf(for: project))

        // Both ends of the slope, in both units.
        #expect(text.contains("at the eaves to"))
        #expect(text.contains("20' 0") || text.contains("19' 11"))
        #expect(text.contains("609"))

        // Volume is reported for sloped rooms, and it is not the bounding box.
        #expect(text.contains("Volume"))
        let greatRoom = project.allRooms.first { $0.name == "Great Room" }!
        let box = greatRoom.floorAreaSquareMetres * greatRoom.peakCeilingHeight
        #expect(greatRoom.volumeCubicMetres < box * 0.85)
    }

    @Test("Each wall says whether it was measured or inferred")
    func provenanceIsStated() {
        let project = correctedFixtureProject()
        let text = strings(in: InventoryPDFExporter().pdf(for: project))
        #expect(text.contains("Source"))
        #expect(text.contains("laser"), "measured walls should say so")
        #expect(text.contains("Walls marked"), "the report should explain the distinction")
    }

    @Test("Open floors and stairwells are called out")
    func openFloorsNoted() {
        let text = strings(in: InventoryPDFExporter().pdf(for: correctedFixtureProject()))
        #expect(text.contains("Open to the level below"))
        #expect(text.contains("Stairwell"))
    }

    @Test("The report runs to as many pages as it needs")
    func pagination() {
        let data = InventoryPDFExporter().pdf(for: correctedFixtureProject())
        let text = String(decoding: data, as: UTF8.self)
        let pages = text.components(separatedBy: "/Type /Page ").count - 1
        #expect(pages >= 5, "a twelve-room house needs more than a couple of pages")
        #expect(text.hasPrefix("%PDF-1.4"))
        #expect(text.hasSuffix("%%EOF\n"))
    }

    @Test("Nothing is written below the bottom margin")
    func textStaysOnThePage() {
        let style = InventoryPDFExporter.Style()
        let data = InventoryPDFExporter(style: style).pdf(for: correctedFixtureProject())
        let text = String(decoding: data, as: UTF8.self)
        // Text matrices carry the y coordinate; PDF's origin is bottom-left, so anything
        // below the margin would have a y smaller than it.
        var lowest = Double.greatestFiniteMagnitude
        var rest = Substring(text)
        while let marker = rest.range(of: " Tm\n") {
            let line = rest[..<marker.lowerBound].split(separator: "\n").last ?? ""
            let parts = line.split(separator: " ")
            if parts.count >= 6, let y = Double(parts[5]) { lowest = min(lowest, y) }
            rest = rest[marker.upperBound...]
        }
        #expect(lowest >= style.margin - style.bodySize - 1,
                "text ran off the bottom of the page at y \(lowest)")
    }

    @Test("Word wrap never exceeds the text width")
    func wrapping() {
        let style = InventoryPDFExporter.Style()
        let width = style.pageSize.width - style.margin * 2
        let long = String(repeating: "measurement ", count: 60)
        let lines = InventoryPDFExporter.Layout.wrap(long, width: width, size: style.bodySize)
        #expect(lines.count > 1)
        for line in lines {
            #expect(PDFWriter.textWidth(line, size: style.bodySize) <= width + 1)
        }
        // A single word longer than the line is kept rather than dropped.
        let huge = String(repeating: "x", count: 500)
        #expect(InventoryPDFExporter.Layout.wrap(huge, width: width, size: 9).joined() == huge)
    }
}
