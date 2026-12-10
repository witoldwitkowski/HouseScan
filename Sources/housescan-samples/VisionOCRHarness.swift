import Foundation
import CoreGraphics
import HouseScanCore
#if canImport(Vision)
import Vision
#endif

/// Runs Apple's on-device text recognition over the synthetic laser screens.
///
/// This is what sets the fallback threshold on evidence rather than on a guess: if on-device
/// recognition handles a clean screen and fails on a blurred one, the app should only pay for
/// the vision model when confidence is low.
struct VisionOCRHarness {

    struct Outcome: Sendable {
        var caseName: String
        var variation: String
        var expectedMetres: Double
        var recognizedText: String
        var recognizerConfidence: Double
        var parsedMetres: Double?
        var parseConfidence: Double?
        var unitAmbiguous: Bool

        /// Correct within a millimetre, which is far tighter than the app needs but
        /// distinguishes a real read from a lucky one.
        var isCorrect: Bool {
            guard let parsed = parsedMetres else { return false }
            return abs(parsed - expectedMetres) < 0.001
        }
    }

    #if canImport(Vision)
    /// Recognizes text in one image. Returns the joined lines and the mean confidence.
    func recognize(_ image: CGImage) throws -> (text: String, confidence: Double) {
        let request = VNRecognizeTextRequest()
        // `accurate` is the right setting for a static photo of a screen; speed is not the
        // constraint here, and the app does the same.
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false // digits, not words
        request.recognitionLanguages = ["en-US"]

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])

        guard let observations = request.results, !observations.isEmpty else {
            return ("", 0)
        }
        var lines: [String] = []
        var confidences: [Double] = []
        for observation in observations {
            guard let candidate = observation.topCandidates(1).first else { continue }
            lines.append(candidate.string)
            confidences.append(Double(candidate.confidence))
        }
        let mean = confidences.isEmpty ? 0 : confidences.reduce(0, +) / Double(confidences.count)
        return (lines.joined(separator: "\n"), mean)
    }
    #endif

    func run(cases: [LaserLCDRenderer.Case], renderer: LaserLCDRenderer, imageDirectory: URL) -> [Outcome] {
        var outcomes: [Outcome] = []
        let parser = LaserReadingParser.standard

        for testCase in cases {
            guard let image = renderer.render(testCase) else { continue }
            renderer.writePNG(image, to: imageDirectory.appendingPathComponent("\(testCase.name).png"))

            #if canImport(Vision)
            let recognized: (text: String, confidence: Double)
            if let r = try? recognize(image) { recognized = r } else { recognized = ("", 0) }
            let reading = parser.parse(
                text: recognized.text,
                recognizerConfidence: recognized.confidence
            )
            outcomes.append(Outcome(
                caseName: testCase.name,
                variation: testCase.variation.rawValue,
                expectedMetres: testCase.metres,
                recognizedText: recognized.text.replacingOccurrences(of: "\n", with: " | "),
                recognizerConfidence: recognized.confidence,
                parsedMetres: reading?.metres,
                parseConfidence: reading?.confidence,
                unitAmbiguous: reading?.unitIsAmbiguous ?? false
            ))
            #else
            outcomes.append(Outcome(
                caseName: testCase.name, variation: testCase.variation.rawValue,
                expectedMetres: testCase.metres, recognizedText: "Vision unavailable",
                recognizerConfidence: 0, parsedMetres: nil, parseConfidence: nil,
                unitAmbiguous: false
            ))
            #endif
        }
        return outcomes
    }

    /// A markdown table of the results, for `MODELS.md`.
    static func markdownTable(_ outcomes: [Outcome]) -> String {
        var lines = [
            "| Screen | Variation | Expected | Recognized text | Vision conf. | Parsed | Correct |",
            "| --- | --- | --- | --- | --- | --- | --- |",
        ]
        let fmt = DimensionFormatter.standard
        for o in outcomes {
            let parsed = o.parsedMetres.map { fmt.metres($0) } ?? "—"
            lines.append("| `\(o.caseName)` | \(o.variation) | \(fmt.metres(o.expectedMetres)) | `\(o.recognizedText.prefix(40))` | \(String(format: "%.2f", o.recognizerConfidence)) | \(parsed) | \(o.isCorrect ? "yes" : "**no**") |")
        }
        return lines.joined(separator: "\n")
    }

    static func summary(_ outcomes: [Outcome]) -> String {
        let total = outcomes.count
        let correct = outcomes.filter(\.isCorrect).count
        var byVariation: [String: (correct: Int, total: Int)] = [:]
        for o in outcomes {
            var entry = byVariation[o.variation] ?? (0, 0)
            entry.total += 1
            if o.isCorrect { entry.correct += 1 }
            byVariation[o.variation] = entry
        }
        var lines = ["Overall: \(correct)/\(total) correct (\(percent(correct, total)))."]
        for key in byVariation.keys.sorted() {
            let e = byVariation[key]!
            lines.append("- \(key): \(e.correct)/\(e.total) (\(percent(e.correct, e.total)))")
        }
        // The threshold question: does confidence separate the successes from the failures?
        let correctConfidences = outcomes.filter(\.isCorrect).compactMap(\.parseConfidence)
        let wrongConfidences = outcomes.filter { !$0.isCorrect }.compactMap(\.parseConfidence)
        if !correctConfidences.isEmpty {
            lines.append(String(
                format: "- Mean parse confidence when correct: %.2f (lowest %.2f)",
                correctConfidences.reduce(0, +) / Double(correctConfidences.count),
                correctConfidences.min() ?? 0
            ))
        }
        if !wrongConfidences.isEmpty {
            lines.append(String(
                format: "- Mean parse confidence when wrong: %.2f (highest %.2f)",
                wrongConfidences.reduce(0, +) / Double(wrongConfidences.count),
                wrongConfidences.max() ?? 0
            ))
        }
        return lines.joined(separator: "\n")
    }

    static func percent(_ a: Int, _ b: Int) -> String {
        b == 0 ? "n/a" : String(format: "%.0f%%", 100 * Double(a) / Double(b))
    }

    /// CSV, so the numbers can be re-checked without re-running the harness.
    static func csv(_ outcomes: [Outcome]) -> String {
        var lines = ["case,variation,expected_m,recognized_text,vision_confidence,parsed_m,parse_confidence,unit_ambiguous,correct"]
        for o in outcomes {
            let fields = [
                o.caseName, o.variation, String(format: "%.4f", o.expectedMetres),
                o.recognizedText, String(format: "%.3f", o.recognizerConfidence),
                o.parsedMetres.map { String(format: "%.4f", $0) } ?? "",
                o.parseConfidence.map { String(format: "%.3f", $0) } ?? "",
                o.unitAmbiguous ? "yes" : "no",
                o.isCorrect ? "yes" : "no",
            ]
            lines.append(fields.map { f in
                f.contains(",") || f.contains("\"") ? "\"\(f.replacingOccurrences(of: "\"", with: "\"\""))\"" : f
            }.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
