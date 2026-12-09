import Testing
import Foundation
@testable import HouseScanCore

@Suite("ZIP writing")
struct ZipWriterTests {
    @Test("A stored archive has the right signatures and sizes")
    func structure() {
        let data = ZipWriter.standard.archive([
            ZipWriter.Entry(path: "a.txt", text: "hello"),
            ZipWriter.Entry(path: "dir/b.txt", text: "world!"),
        ])
        // Local header, then end-of-central-directory at the tail.
        #expect(Array(data.prefix(4)) == [0x50, 0x4b, 0x03, 0x04])
        #expect(Array(data.suffix(22).prefix(4)) == [0x50, 0x4b, 0x05, 0x06])
        // Two entries recorded.
        let count = Int(data[data.count - 12]) | (Int(data[data.count - 11]) << 8)
        #expect(count == 2)
    }

    @Test("USDZ alignment puts every entry's data on a 64-byte boundary")
    func alignment() {
        // Names of varying length, which is what makes alignment non-trivial.
        let entries = (0..<6).map {
            ZipWriter.Entry(path: String(repeating: "n", count: $0 * 7 + 1) + ".usda",
                            text: String(repeating: "x", count: 100 + $0))
        }
        let data = ZipWriter.usdz.archive(entries)

        // Walk the local headers and check each data offset.
        var offset = 0
        for _ in entries {
            #expect(Array(data[offset..<(offset + 4)]) == [0x50, 0x4b, 0x03, 0x04])
            let nameLength = Int(data[offset + 26]) | (Int(data[offset + 27]) << 8)
            let extraLength = Int(data[offset + 28]) | (Int(data[offset + 29]) << 8)
            let compressed = Int(data[offset + 18]) | (Int(data[offset + 19]) << 8)
                | (Int(data[offset + 20]) << 16) | (Int(data[offset + 21]) << 24)
            let dataOffset = offset + 30 + nameLength + extraLength
            #expect(dataOffset % 64 == 0, "entry data must start on a 64-byte boundary, was \(dataOffset)")
            offset = dataOffset + compressed
        }
    }

    @Test("CRC-32 matches the known value for a standard string")
    func crc() {
        // The canonical CRC-32 check value.
        #expect(ZipWriter.crc32(Data("123456789".utf8)) == 0xCBF4_3926)
        #expect(ZipWriter.crc32(Data()) == 0)
    }

    @Test("The archive is byte-identical between runs")
    func deterministic() {
        let entries = [ZipWriter.Entry(path: "a.usda", text: "content")]
        #expect(ZipWriter.usdz.archive(entries) == ZipWriter.usdz.archive(entries))
    }

    @Test("The system unzip tool reads what we write")
    func readableBySystemUnzip() throws {
        let data = ZipWriter.standard.archive([
            ZipWriter.Entry(path: "Home.xml", text: "<home/>"),
            ZipWriter.Entry(path: "nested/thing.txt", text: "ok"),
        ])
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zip-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let archive = dir.appendingPathComponent("t.zip")
        try data.write(to: archive)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-o", "-q", archive.path, "-d", dir.path]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "unzip rejected the archive")

        let home = try String(contentsOf: dir.appendingPathComponent("Home.xml"), encoding: .utf8)
        #expect(home == "<home/>")
        let nested = try String(contentsOf: dir.appendingPathComponent("nested/thing.txt"), encoding: .utf8)
        #expect(nested == "ok")
    }
}

@Suite("Mesh building")
struct MeshBuilderTests {
    func correctedProject() -> Project {
        var project = FixtureMeasurements.addMeasurements(
            to: FixtureBuilder.project(.captured), truth: FixtureBuilder.project(.truth)
        )
        let solver = CorrectionSolver()
        for i in project.levels.indices {
            project.levels[i] = solver.correct(level: project.levels[i], links: project.links).level
        }
        return project
    }

    @Test("A wall with a door is split into panels around it")
    func doorIsCut() {
        let builder = MeshBuilder()
        let g = WallGeometry(start: Point2(0, 0), end: Point2(4, 0), height: 2.4, thickness: 0.1)
        let door = Opening(kind: .door, hostWallID: ID(), offsetFromWallStart: 2.0,
                           width: 0.9, height: 2.0, sill: 0)

        var solid = Mesh(name: "solid")
        builder.addWall(g, openings: [], elevation: 0, ceiling: .flat(height: g.height), to: &solid)
        var cut = Mesh(name: "cut")
        builder.addWall(g, openings: [door], elevation: 0, ceiling: .flat(height: g.height), to: &cut)

        // Under a flat ceiling each panel is a plain box: 6 faces.
        #expect(solid.faces.count == 6, "an uncut wall is one panel")
        // Before the door, above the door, after the door: three panels.
        #expect(cut.faces.count == 18, "a door should leave three panels")
        // The door opening really is empty: no geometry spans it at handle height.
        let handleHeight = 1.0
        let spanning = cut.positions.filter {
            abs($0.y - handleHeight) < 0.9 && abs($0.x - 2.0) < 0.3
        }
        #expect(spanning.isEmpty, "the doorway should be clear")
    }

    @Test("A window leaves a sill below and a head above")
    func windowIsCut() {
        let builder = MeshBuilder()
        let g = WallGeometry(start: Point2(0, 0), end: Point2(4, 0), height: 2.4, thickness: 0.1)
        let window = Opening(kind: .window, hostWallID: ID(), offsetFromWallStart: 2.0,
                             width: 1.2, height: 1.2, sill: 0.9)
        var mesh = Mesh(name: "w")
        builder.addWall(g, openings: [window], elevation: 0, ceiling: .flat(height: g.height), to: &mesh)
        // Before, sill, head, after: four panels.
        #expect(mesh.faces.count == 24)
    }

    @Test("Overlapping openings do not produce negative-width panels")
    func overlappingOpenings() {
        let builder = MeshBuilder()
        let g = WallGeometry(start: Point2(0, 0), end: Point2(4, 0), height: 2.4, thickness: 0.1)
        let wallID = WallID()
        let a = Opening(kind: .door, hostWallID: wallID, offsetFromWallStart: 2.0, width: 1.0, height: 2.0)
        let b = Opening(kind: .door, hostWallID: wallID, offsetFromWallStart: 2.2, width: 1.0, height: 2.0)
        var mesh = Mesh(name: "x")
        builder.addWall(g, openings: [a, b], elevation: 0, ceiling: .flat(height: g.height), to: &mesh)
        #expect(!mesh.isEmpty)
        for p in mesh.positions {
            #expect(p.x.isFinite && p.y.isFinite && p.z.isFinite)
        }
    }

    @Test("A shared wall is built once, not twice")
    func sharedWallBuiltOnce() {
        let project = correctedProject()
        let level = project.levels[1]
        let groups = MeshBuilder().groups(for: level)
        let structure = groups.first { $0.name == "Structure" }!
        let totalWallRecords = level.rooms.flatMap(\.walls).count
        #expect(structure.meshes.count < totalWallRecords,
                "shared walls should collapse: \(structure.meshes.count) meshes from \(totalWallRecords) records")
    }

    @Test("Furniture is a separate group that can be left out")
    func furnitureToggle() {
        let project = correctedProject()
        let level = project.levels[1]

        let withFurniture = MeshBuilder(includeFurniture: true).groups(for: level)
        #expect(withFurniture.contains { $0.name == "Furniture" })

        let without = MeshBuilder(includeFurniture: false).groups(for: level)
        #expect(!without.contains { $0.name == "Furniture" })
        // The structure is unaffected either way.
        let a = withFurniture.first { $0.name == "Structure" }!.meshes.count
        let b = without.first { $0.name == "Structure" }!.meshes.count
        #expect(a == b)
    }

    @Test("Names are safe for USD, SVG and XML")
    func slugs() {
        #expect(MeshBuilder.slug("Living Room") == "living_room")
        #expect(MeshBuilder.slug("Primary Bedroom / Suite") == "primary_bedroom_suite")
        #expect(MeshBuilder.slug("2nd Floor") == "n2nd_floor", "must not begin with a digit")
        #expect(MeshBuilder.slug("!!!") == "item")
        #expect(MeshBuilder.slug("") == "item")
    }
}

@Suite("USDZ export")
struct USDZExportTests {
    func correctedProject() -> Project {
        var project = FixtureMeasurements.addMeasurements(
            to: FixtureBuilder.project(.captured), truth: FixtureBuilder.project(.truth)
        )
        let solver = CorrectionSolver()
        for i in project.levels.indices {
            project.levels[i] = solver.correct(level: project.levels[i], links: project.links).level
        }
        return project
    }

    @Test("The USDA header declares metres and Y-up")
    func header() {
        let text = USDZExporter().usda(for: correctedProject(), includeFurniture: true)
        #expect(text.hasPrefix("#usda 1.0"))
        #expect(text.contains("metersPerUnit = 1.0000"))
        #expect(text.contains("upAxis = \"Y\""))
        #expect(text.contains("defaultPrim = \"test_house\""))
    }

    @Test("Every level and group appears, with furniture named separately")
    func structure() {
        let text = USDZExporter().usda(for: correctedProject(), includeFurniture: true)
        for level in ["basement", "first_floor", "second_floor"] {
            #expect(text.contains("def Xform \"\(level)\""), "missing level \(level)")
        }
        #expect(text.contains("def Scope \"structure\""))
        #expect(text.contains("def Scope \"floors\""))
        #expect(text.contains("def Scope \"furniture\""))
    }

    @Test("Furniture can be left out entirely")
    func furnitureToggle() {
        let project = correctedProject()
        let with = USDZExporter().usda(for: project, includeFurniture: true)
        let without = USDZExporter().usda(for: project, includeFurniture: false)
        #expect(with.contains("def Scope \"furniture\""))
        #expect(!without.contains("def Scope \"furniture\""))
        #expect(without.count < with.count)
    }

    @Test("Face index counts match the face vertex counts")
    func meshConsistency() {
        let project = correctedProject()
        let groups = MeshBuilder().groups(for: project.levels[1])
        for group in groups {
            for mesh in group.meshes {
                let declared = mesh.faces.reduce(0) { $0 + $1.count }
                let actual = mesh.faces.flatMap { $0 }.count
                #expect(declared == actual)
                for face in mesh.faces {
                    for index in face {
                        #expect(index >= 0 && index < mesh.positions.count,
                                "index \(index) out of range in \(mesh.name)")
                    }
                }
            }
        }
    }

    @Test("The USDZ container is a valid, aligned archive holding the USDA")
    func container() throws {
        let data = USDZExporter().usdz(for: correctedProject())
        #expect(Array(data.prefix(4)) == [0x50, 0x4b, 0x03, 0x04])

        let nameLength = Int(data[26]) | (Int(data[27]) << 8)
        let extraLength = Int(data[28]) | (Int(data[29]) << 8)
        let name = String(data: data[30..<(30 + nameLength)], encoding: .utf8)
        #expect(name == "test_house.usda")
        #expect((30 + nameLength + extraLength) % 64 == 0)

        // And the system unzip tool agrees.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("usdz-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("house.usdz")
        try data.write(to: file)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-t", "-q", file.path]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "unzip could not verify the usdz")
    }

    @Test("Geometry reflects the corrected model, not the raw capture")
    func usesCorrectedGeometry() {
        let project = correctedProject()
        let truth = FixtureBuilder.project(.truth)
        let level = project.levels[1]
        let truthLevel = truth.levels[1]

        // The walls should span the true house. Furniture is excluded: a sofa legitimately
        // sits wherever it sits, so it says nothing about whether the shell is right.
        let structure = MeshBuilder().groups(for: level).first { $0.name == "Structure" }!
        let exportedMaxX = structure.meshes.flatMap { $0.positions.map(\.x) }.max()!
        let truthMaxX = truthLevel.rooms
            .flatMap { $0.walls.flatMap { [$0.raw.start.x, $0.raw.end.x] } }.max()!
        let halfThickest = level.rooms.flatMap { $0.walls.map(\.current.thickness) }.max()! / 2
        let eighth = Length.fromInches(1.0 / 8.0)

        // Absolute position gets a looser tolerance than distance, and deliberately so: a
        // laser measures how far it is from one surface to another, never where the house
        // sits in space. Every measured distance is held to an eighth of an inch (see the
        // solver tests); where the house as a whole ends up is pinned only by the scan's
        // own anchors, so it is allowed an inch. Measuring one dimension that spans the
        // whole floor would tighten this, and the review prompts ask for exactly that.
        let positionTolerance = Length.fromInches(1)

        #expect(exportedMaxX >= truthMaxX - eighth, "the house should reach its true extent")
        #expect(exportedMaxX <= truthMaxX + halfThickest + positionTolerance,
                "and no further than the outer face of its thickest wall, plus anchor drift")

        // The correction moves the house towards the truth rather than away from it.
        let correctedMaxX = level.rooms
            .flatMap { $0.walls.flatMap { [$0.current.start.x, $0.current.end.x] } }.max()!
        let capturedMaxX = level.rooms
            .flatMap { $0.walls.flatMap { [$0.raw.start.x, $0.raw.end.x] } }.max()!
        #expect(abs(truthMaxX - capturedMaxX) > eighth, "the fixture really is wrong here")
        #expect(abs(correctedMaxX - truthMaxX) < abs(capturedMaxX - truthMaxX) / 2,
                "the correction should at least halve the error in the overall span")
        #expect(abs(correctedMaxX - truthMaxX) < positionTolerance)
        }
}
