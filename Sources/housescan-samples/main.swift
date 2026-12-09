import Foundation
import HouseScanCore

/// A small command-line tool used during development.
///
/// - `samples <dir>` generates every export from the synthetic house, so the formats can be
///   opened and checked by hand.
/// - `laser-fixtures <dir>` renders the synthetic laser-meter screens.
/// - `vision-ocr <imageDir> <outDir>` runs Apple's on-device text recognition over them and
///   reports accuracy, which is what the LLM fallback threshold is set from.
@main
struct Tool {
    static func main() async throws {
        let args = Array(CommandLine.arguments.dropFirst())
        let command = args.first ?? "help"

        switch command {
        case "samples":
            let dir = URL(fileURLWithPath: args.count > 1 ? args[1] : "samples")
            try SampleGenerator.run(outputDirectory: dir)

        case "accuracy":
            AccuracyDiagnostics.run()

        case "laser-fixtures":
            let dir = URL(fileURLWithPath: args.count > 1 ? args[1] : "test-assets/laser")
            renderLaserFixtures(into: dir)

        case "vision-ocr":
            let imageDir = URL(fileURLWithPath: args.count > 1 ? args[1] : "test-assets/laser")
            let outDir = URL(fileURLWithPath: args.count > 2 ? args[2] : ".")
            runVisionOCR(imageDirectory: imageDir, outputDirectory: outDir)

        case "review-request":
            // Writes the exact review request the app would send, so candidate models can
            // be tried against the real prompt and schema rather than a stand-in.
            let roomName = args.count > 1 ? args[1] : "Kitchen"
            let out = URL(fileURLWithPath: args.count > 2 ? args[2] : "review-request.json")
            writeReviewRequest(roomName: roomName, to: out)

        default:
            print("""
            housescan-samples — development helper

              samples <dir>                  generate every export from the synthetic house
              laser-fixtures <dir>           render synthetic laser-meter screens
              vision-ocr <imageDir> <outDir> measure on-device recognition on those screens
              review-request <room> <file>   write the review request for a fixture room
              accuracy                       per-wall error budget for the fixture house
            """)
        }
    }

    static func writeReviewRequest(roomName: String, to url: URL) {
        let project = FixtureBuilder.project(.captured)
        guard let level = project.levels.first(where: { $0.rooms.contains { $0.name == roomName } }),
              let room = level.rooms.first(where: { $0.name == roomName }) else {
            print("No room named \(roomName) in the fixture.")
            return
        }
        let tokens = ElementTokenMap(rooms: project.allRooms)
        let request = ReviewPromptBuilder().request(
            room: room, level: level, project: project, tokens: tokens,
            modelID: "PLACEHOLDER"
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(request) else {
            print("Could not encode the request.")
            return
        }
        try? data.write(to: url)

        // Also write the token map, so a reply can be checked for invented ids.
        var map: [String: String] = [:]
        for wall in room.walls { map[tokens.token(for: wall.id)] = "wall: \(wall.label)" }
        for opening in room.openings {
            map[tokens.token(for: opening.id)] = "opening: \(opening.kind.displayName)"
        }
        map[tokens.token(for: room.id)] = "room: \(room.name)"
        let mapURL = url.deletingPathExtension().appendingPathExtension("tokens.json")
        if let mapData = try? JSONEncoder().encode(map) { try? mapData.write(to: mapURL) }

        print("Wrote \(url.path) (\(data.count) bytes) and \(mapURL.path)")
    }

    static func renderLaserFixtures(into directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let renderer = LaserLCDRenderer()
        var written = 0
        for testCase in LaserLCDRenderer.testSet {
            guard let image = renderer.render(testCase) else {
                print("  failed to render \(testCase.name)")
                continue
            }
            let url = directory.appendingPathComponent("\(testCase.name).png")
            if renderer.writePNG(image, to: url) { written += 1 }
        }
        print("Rendered \(written) laser screens into \(directory.path)")
    }

    static func runVisionOCR(imageDirectory: URL, outputDirectory: URL) {
        try? FileManager.default.createDirectory(at: imageDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let harness = VisionOCRHarness()
        let outcomes = harness.run(
            cases: LaserLCDRenderer.testSet,
            renderer: LaserLCDRenderer(),
            imageDirectory: imageDirectory
        )

        print("=== On-device Vision text recognition ===")
        print(VisionOCRHarness.summary(outcomes))
        print()
        print(VisionOCRHarness.markdownTable(outcomes))

        let csvURL = outputDirectory.appendingPathComponent("vision-ocr-results.csv")
        try? VisionOCRHarness.csv(outcomes).write(to: csvURL, atomically: true, encoding: .utf8)
        let mdURL = outputDirectory.appendingPathComponent("vision-ocr-table.md")
        try? (VisionOCRHarness.summary(outcomes) + "\n\n" + VisionOCRHarness.markdownTable(outcomes) + "\n")
            .write(to: mdURL, atomically: true, encoding: .utf8)
        print("\nWrote \(csvURL.path) and \(mdURL.path)")
    }
}
