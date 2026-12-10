import Foundation
import HouseScanCore

/// Writes one of each export from the synthetic house, for `samples/`.
enum SampleGenerator {

    static func correctedProject() -> (project: Project, reports: [CorrectionReport]) {
        var project = FixtureMeasurements.addMeasurements(
            to: FixtureBuilder.project(.captured),
            truth: FixtureBuilder.project(.truth)
        )
        let solver = CorrectionSolver()
        var reports: [CorrectionReport] = []
        for i in project.levels.indices {
            let result = solver.correct(level: project.levels[i], links: project.links)
            project.levels[i] = result.level
            reports.append(result.report)
        }
        return (project, reports)
    }

    /// What Sweet Home 3D should report after reading our file.
    ///
    /// Derived from the canonical model rather than typed in, so the check stays honest as
    /// the fixture changes — and it is computed independently of the exporter's own code
    /// paths, so an exporter bug cannot quietly move the expectation with it.
    static func expectations(for project: Project) -> String {
        var walls = 0
        var doorsAndWindows = 0
        var furniture = 0
        var rooms = 0
        var thinnest = Double.greatestFiniteMagnitude
        var thickest = 0.0
        var tallest = 0.0
        var totalAreaM2 = 0.0
        var points: [Point2] = []
        var perRoom: [String] = []

        for level in project.levels {
            let inside = InsideDimensions(level: level)
            var seen = Set<String>()
            for room in level.rooms {
                rooms += 1
                doorsAndWindows += room.openings.count
                furniture += room.furniture.count
                let outline = inside.insideOutline(room: room.id)
                if outline.count >= 3 {
                    let area = Polygon2.area(outline)
                    totalAreaM2 += area
                    // Java's Properties format treats a space as a key/value separator, so
                    // spaces in a room name have to be escaped.
                    let key = room.name.replacingOccurrences(of: " ", with: "\\ ")
                    perRoom.append("roomArea.\(key)=\(String(format: "%.3f", area)):0.05")
                }
                for wall in room.walls {
                    let g = wall.current
                    let key = MeshBuilder.centrelineKey(g)
                    guard !seen.contains(key) else { continue }
                    seen.insert(key)
                    walls += 1
                    thinnest = min(thinnest, g.thickness)
                    thickest = max(thickest, g.thickness)
                    tallest = max(tallest, room.ceilingSurface.profile(along: g.segment)
                        .map(\.height).max() ?? g.height)
                    points.append(g.start)
                    points.append(g.end)
                }
            }
        }
        let box = Polygon2.boundingBox(points)

        var lines = [
            "# Written by housescan-samples. Lengths in centimetres, areas in square metres.",
            "levels=\(project.levels.count)",
            "walls=\(walls)",
            "rooms=\(rooms)",
            "doorsAndWindows=\(doorsAndWindows)",
            "furniture=\(furniture)",
            "planWidthCm=\(String(format: "%.2f", (box.max.x - box.min.x) * 100)):0.5",
            "planDepthCm=\(String(format: "%.2f", (box.max.y - box.min.y) * 100)):0.5",
            "totalRoomAreaM2=\(String(format: "%.3f", totalAreaM2)):0.2",
            "tallestWallCm=\(String(format: "%.2f", tallest * 100)):0.5",
            "thinnestWallCm=\(String(format: "%.2f", thinnest * 100)):0.5",
            "thickestWallCm=\(String(format: "%.2f", thickest * 100)):0.5",
        ]
        lines.append(contentsOf: perRoom.sorted())
        return lines.joined(separator: "\n") + "\n"
    }

    static func run(outputDirectory: URL) throws {
        try FileManager.default.createDirectory(
            at: outputDirectory, withIntermediateDirectories: true
        )
        let (project, reports) = correctedProject()
        var written: [(String, Int)] = []

        func write(_ data: Data, _ name: String) throws {
            try data.write(to: outputDirectory.appendingPathComponent(name))
            written.append((name, data.count))
        }

        // 1. USDZ.
        try write(USDZExporter().usdz(for: project), "house.usdz")

        // 2. Floor plans: one SVG per level, and one PDF holding them all.
        let plan = FloorPlanExporter()
        for level in project.levels {
            let name = "plan-\(MeshBuilder.slug(level.name)).svg"
            try write(Data(plan.svg(for: level, project: project).utf8), name)
        }
        try write(plan.pdf(for: project), "floor-plans.pdf")

        // 3. Sweet Home 3D.
        try write(SweetHome3DExporter().sh3d(for: project), "house.sh3d")

        // The expectations the headless Java check asserts against, written from the same
        // model the file was written from, so the two cannot drift.
        try write(Data(expectations(for: project).utf8), "house.sh3d.expectations")

        // 4. The room inventory.
        try write(InventoryPDFExporter().pdf(for: project, reports: reports), "inventory.pdf")

        for (name, bytes) in written {
            print(String(format: "  %-28s %8d bytes", (name as NSString).utf8String!, bytes))
        }

        // A short note on what the solver did, so the samples can be judged.
        for report in reports {
            print(String(
                format: "  %-28s %d iterations, worst residual %@, %d conflicts",
                ((project.levels.first { $0.id == report.levelID }?.name ?? "?") as NSString).utf8String!,
                report.iterations,
                DimensionFormatter.standard.signedInches(report.worstResidual),
                report.conflicts.count
            ))
        }
    }
}
