import Testing
import Foundation
@testable import HouseScanCore

@Suite("Laser screen parsing")
struct OCRTests {
    let p = LaserReadingParser.standard

    @Test("Metric readings", arguments: [
        ("4.372 m", 4.372),
        ("4.372m", 4.372),
        ("4,372 m", 4.372),
        ("12.045 m", 12.045),
        ("0.853 m", 0.853),
    ])
    func metric(input: String, expected: Double) {
        let r = p.parse(text: input)
        #expect(r != nil, "failed to parse \(input)")
        #expect(abs((r?.metres ?? 0) - expected) < 1e-9)
        #expect(r?.unit == .metres)
        #expect(r?.unitIsAmbiguous == false)
    }

    @Test("Feet-and-inches readings", arguments: [
        ("14' 4 1/8\"", 14, 4.125),
        ("14'4-1/8\"", 14, 4.125),
        ("8' 0\"", 8, 0.0),
        ("14′ 4⅛″".replacingOccurrences(of: "⅛", with: " 1/8"), 14, 4.125),
        ("6' 11 7/8\"", 6, 11.875),
    ])
    func feetInches(input: String, feet: Double, inches: Double) {
        let r = p.parse(text: input)
        #expect(r != nil, "failed to parse \(input)")
        let expected = Length.fromFeet(feet) + Length.fromInches(inches)
        #expect(abs((r?.metres ?? 0) - expected) < 1e-9, "\(input) gave \(r?.metres ?? -1)")
        #expect(r?.unit == .feetAndInches)
    }

    @Test("Decimal feet and inches with explicit units")
    func explicitUnits() {
        let ft = p.parse(text: "14.34 ft")
        #expect(ft?.unit == .feet)
        #expect(abs((ft?.metres ?? 0) - Length.fromFeet(14.34)) < 1e-9)

        let inch = p.parse(text: "172.1 in")
        #expect(inch?.unit == .inches)
        #expect(abs((inch?.metres ?? 0) - Length.fromInches(172.1)) < 1e-9)

        let cm = p.parse(text: "437.2 cm")
        #expect(abs((cm?.metres ?? 0) - 4.372) < 1e-9)
    }

    @Test("Segment-LCD glyph confusions are repaired", arguments: [
        ("4.37Z m", 4.372),
        ("B.500 m", 8.500),
        ("1O.250 m", 10.250),
        ("S.125 m", 5.125),
        ("4.3G0 m", 4.360),
        ("I.750 m", 1.750),
    ])
    func glyphRepair(input: String, expected: Double) {
        let r = p.parse(text: input)
        #expect(r != nil, "failed to parse \(input)")
        #expect(abs((r?.metres ?? 0) - expected) < 1e-9, "\(input) gave \(String(describing: r?.metres))")
    }

    @Test("A screen with no unit marking is flagged as ambiguous")
    func ambiguousUnits() {
        let r = p.parse(text: "4.372")
        #expect(r != nil)
        #expect(r?.unitIsAmbiguous == true, "the app must ask when no unit is shown")
        #expect((r?.confidence ?? 1) < 0.7, "an inferred unit should lower confidence")
        // Three decimals is the metric signature on this meter.
        #expect(r?.unit == .metres)
    }

    @Test("Unit shape inference from the number alone")
    func unitInference() {
        #expect(LaserReaderParserTestHelper.infer("4.372") == .metres)
        #expect(LaserReaderParserTestHelper.infer("172.1") == .inches)
        #expect(LaserReaderParserTestHelper.infer("14.34") == .feet)
    }

    @Test("The meter's stacked previous readings do not win over the live one")
    func multiLine() {
        // The DLR130K shows the live reading large, with earlier ones above it.
        let screen = """
        1.20
        2.45
        4.372 m
        """
        let r = p.parse(text: screen)
        #expect(abs((r?.metres ?? 0) - 4.372) < 1e-9, "should pick the line with units")
    }

    @Test("Implausible readings are rejected")
    func plausibility() {
        #expect(p.parse(text: "0.001 m") == nil, "too short to be a real target")
        #expect(p.parse(text: "412.5 m") == nil, "beyond the meter's range")
        #expect(p.parse(text: "no digits here") == nil)
        #expect(p.parse(text: "") == nil)
    }

    @Test("Recognizer confidence is folded into the reading's confidence")
    func confidenceBlend() {
        let high = p.parse(text: "4.372 m", recognizerConfidence: 1.0)
        let low = p.parse(text: "4.372 m", recognizerConfidence: 0.4)
        #expect((high?.confidence ?? 0) > (low?.confidence ?? 1))
        #expect(abs((low?.confidence ?? 0) - 0.4) < 1e-9)
    }

    @Test("Low confidence crosses the fallback threshold")
    func fallbackThreshold() {
        let settings = ProjectSettings()
        // A clear screen stays on device.
        let clean = p.parse(text: "4.372 m", recognizerConfidence: 0.95)!
        #expect(clean.confidence >= settings.ocrConfidenceThreshold)
        // A doubtful one falls back to the vision model: no unit shown, and the recognizer
        // was unsure of the glyphs.
        let murky = p.parse(text: "4.372", recognizerConfidence: 0.6)!
        #expect(murky.confidence < settings.ocrConfidenceThreshold)
    }
}

@Suite("Reference edge")
struct ReferenceEdgeTests {
    @Test("Back edge needs no correction")
    func backEdge() {
        let (v, off) = LaserReadingParser.applyReferenceEdge(
            raw: 4.372, edge: .back, bodyLength: 0.145
        )
        #expect(v == 4.372)
        #expect(off == 0)
    }

    @Test("Front edge adds the housing length")
    func frontEdge() {
        let (v, off) = LaserReadingParser.applyReferenceEdge(
            raw: 4.372, edge: .front, bodyLength: 0.145
        )
        #expect(abs(v - 4.517) < 1e-9)
        #expect(abs(off - 0.145) < 1e-9)
        // Getting this wrong is a 5.7 inch error: far more than the app's target.
        #expect(Length.inches(off) > 5.0)
    }

    @Test("The default is the back edge, as the DLR130K ships")
    func defaultSetting() {
        #expect(ProjectSettings().referenceEdge == .back)
        #expect(ProjectSettings().meterBodyLength > 0.1)
        // The one-time confirmation prompt has not been answered yet.
        #expect(Project(name: "x").referenceEdgeConfirmed == false)
    }
}

enum LaserReaderParserTestHelper {
    static func infer(_ text: String) -> MeterUnit? {
        LaserReadingParser.inferUnit(from: Double(text) ?? 0, numberText: text)
    }
}

@Suite("OCR fallback decisions")
struct OCRPipelineTests {
    let pipeline = OCRPipeline(settings: ProjectSettings())
    let parser = LaserReadingParser.standard

    @Test("A clean reading that agrees with the scan is kept on device, for free")
    func acceptsGoodReading() {
        let reading = parser.parse(text: "4.372 m", recognizerConfidence: 0.95)!
        let verdict = pipeline.verdict(for: reading, expectedMetres: 4.40)
        #expect(verdict == .acceptOnDevice(reading))
    }

    @Test("Nothing recognized falls back")
    func nothingRecognized() {
        #expect(pipeline.verdict(for: nil, expectedMetres: 4.4)
                == .useVisionModel(reason: .nothingRecognized))
    }

    @Test("Ambiguous units fall back rather than guess")
    func ambiguousUnits() {
        let reading = parser.parse(text: "4.372", recognizerConfidence: 1.0)!
        #expect(reading.unitIsAmbiguous)
        let verdict = pipeline.verdict(for: reading, expectedMetres: 4.4)
        // Low confidence from the inferred unit is caught first; either way it falls back.
        if case .useVisionModel = verdict {} else {
            Issue.record("an ambiguous unit must not be accepted silently")
        }
    }

    /// The measured failure mode: on-device recognition is confidently wrong on a
    /// seven-segment display, so confidence alone cannot be the gate.
    @Test("A confident misread is caught because it disagrees with the scan")
    func confidentMisreadCaught() {
        // Vision read 12.045 m as 02.045 m, at confidence 1.00.
        let misread = parser.parse(text: "02.045 m", recognizerConfidence: 1.0)!
        #expect(misread.confidence >= pipeline.settings.ocrConfidenceThreshold,
                "the recognizer really is this confident; that is the problem")

        let verdict = pipeline.verdict(for: misread, expectedMetres: 12.045)
        #expect(verdict == .useVisionModel(reason: .disagreesWithScan))
    }

    @Test("Without an expectation, a plausible reading is still accepted")
    func noExpectation() {
        let reading = parser.parse(text: "4.372 m", recognizerConfidence: 0.95)!
        #expect(pipeline.verdict(for: reading, expectedMetres: nil) == .acceptOnDevice(reading))
    }

    @Test("A reading within the scan's normal error is accepted")
    func withinScanError() {
        let reading = parser.parse(text: "4.372 m", recognizerConfidence: 0.95)!
        // Three inches out: well within what RoomPlan is normally wrong by.
        #expect(pipeline.verdict(for: reading, expectedMetres: 4.372 + Length.fromInches(3))
                == .acceptOnDevice(reading))
        // Six inches out: not.
        #expect(pipeline.verdict(for: reading, expectedMetres: 4.372 + Length.fromInches(6))
                == .useVisionModel(reason: .disagreesWithScan))
    }

    @Test("The vision request carries the image and asks for the schema")
    func visionRequest() throws {
        let request = pipeline.visionRequest(modelID: "m", jpegData: Data(repeating: 1, count: 64))
        #expect(request.responseFormat?.type == "json_schema")
        #expect(request.temperature == 0)
        #expect(request.reasoning?.maxTokens == 2000, "reasoning is capped so the model answers")
        guard case .parts(let parts) = request.messages[0].content else {
            Issue.record("expected parts"); return
        }
        #expect(parts.contains { $0.type == "image_url" })
        // The scan's expectation is deliberately withheld, so the model is not led.
        #expect(!(parts.first?.text?.contains("expected") ?? true))
    }

    @Test("The vision model's reply converts to a reading", arguments: [
        ("m", 4.372, 4.372),
        ("ft", 14.34, 4.3708),
        ("in", 96.5, 2.4511),
    ])
    func visionReply(unit: String, value: Double, expectedMetres: Double) throws {
        let json = #"{"value":\#(value),"unit":"\#(unit)","raw_text":"x","confident":true}"#
        let reply = try JSONDecoder().decode(VisionReadingReply.self, from: Data(json.utf8))
        let reading = reply.reading()
        #expect(reading != nil)
        #expect(abs((reading?.metres ?? 0) - expectedMetres) < 0.001)
    }

    @Test("An out-of-range reply is rejected")
    func visionReplyRejected() throws {
        let json = #"{"value":9999,"unit":"m","raw_text":"x","confident":true}"#
        let reply = try JSONDecoder().decode(VisionReadingReply.self, from: Data(json.utf8))
        #expect(reply.reading() == nil)
    }

    @Test("An unsure vision reply still asks the user to confirm")
    func unsureReply() throws {
        let json = #"{"value":4.372,"unit":"m","raw_text":"4.372","confident":false}"#
        let reply = try JSONDecoder().decode(VisionReadingReply.self, from: Data(json.utf8))
        #expect((reply.reading()?.confidence ?? 1) < 0.7)
    }
}
