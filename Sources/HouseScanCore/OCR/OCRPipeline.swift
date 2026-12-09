import Foundation

/// Decides whether an on-device reading can be trusted, or whether the vision model is
/// needed.
///
/// The obvious rule — trust the on-device recognizer when its confidence is high — was
/// measured and does not work. On synthetic Bosch DLR130K screens, Apple's text recognition
/// read 8 of 20 correctly, and reported a confidence of **1.00 on the failures as well as
/// the successes**: it read `172.1 in` as `972.9 in` and `12.045 m` as `02.045 m` with no
/// hesitation at all. Confidence carries almost no signal here, because the recognizer is
/// trained on typefaces and a seven-segment LCD is not one. The full numbers are in
/// `MODELS.md`.
///
/// So the gate is plausibility instead. The scan already tells us roughly how long the wall
/// is, and RoomPlan is normally within a couple of inches. A reading that disagrees with the
/// scan by much more than that is either a mis-read or a mis-aimed meter, and in both cases
/// the right move is to spend a twentieth of a cent on the vision model rather than put a
/// wrong number into the geometry.
public struct OCRPipeline: Sendable {

    public enum Verdict: Sendable, Equatable {
        /// The on-device reading can be shown to the user for confirmation. Costs nothing.
        case acceptOnDevice(LaserReading)
        /// Ask the vision model, and say why.
        case useVisionModel(reason: FallbackReason)
    }

    public enum FallbackReason: String, Sendable, Equatable {
        case nothingRecognized
        case didNotParse
        case lowConfidence
        case unitsAmbiguous
        /// The reading disagrees with the scan by more than the scan could plausibly be out.
        case disagreesWithScan

        public var explanation: String {
            switch self {
            case .nothingRecognized: "Nothing was recognized on the screen."
            case .didNotParse: "The text on the screen did not read as a measurement."
            case .lowConfidence: "On-device recognition was not confident."
            case .unitsAmbiguous: "The units on the screen were not clear."
            case .disagreesWithScan:
                "The reading is much further from the scan than the scan is normally wrong by."
            }
        }
    }

    public var settings: ProjectSettings
    /// How far a reading may sit from the scan's own figure before it is doubted.
    public var plausibleDisagreement: Double

    public init(settings: ProjectSettings, plausibleDisagreement: Double = Length.fromInches(4.0)) {
        self.settings = settings
        self.plausibleDisagreement = plausibleDisagreement
    }

    /// - Parameters:
    ///   - reading: what on-device recognition produced, if anything.
    ///   - expectedMetres: what the current model says this target measures, when known.
    public func verdict(for reading: LaserReading?, expectedMetres: Double?) -> Verdict {
        guard let reading else {
            return .useVisionModel(reason: .nothingRecognized)
        }
        if reading.confidence < settings.ocrConfidenceThreshold {
            return .useVisionModel(reason: .lowConfidence)
        }
        if reading.unitIsAmbiguous {
            return .useVisionModel(reason: .unitsAmbiguous)
        }
        if let expected = expectedMetres,
           abs(reading.metres - expected) > plausibleDisagreement {
            return .useVisionModel(reason: .disagreesWithScan)
        }
        return .acceptOnDevice(reading)
    }

    /// The prompt sent to the vision model. Telling it what the scan expects would bias it
    /// towards agreeing, so the expectation is deliberately withheld.
    public static let visionPrompt = """
    This is a photograph of a Bosch DLR130K laser distance meter's screen. It is a \
    seven-segment LCD, so unlit segments stay faintly visible and digits can look alike: \
    check carefully whether each digit is an 8 or a 0, a 1 or a 7, a 5 or a 6.

    Read the single large measurement currently displayed. Ignore any smaller previous \
    readings above it. Report the units exactly as the screen shows them.

    Reply with only this JSON object and nothing else:
    {"value": <the number exactly as shown>, "unit": "m" | "ft" | "in", "raw_text": "<the \
    characters you can see>", "confident": <true or false>}
    """

    /// The schema the vision model's reply is held to.
    public static var visionSchema: JSONValue {
        .schemaObject([
            "value": .schemaNumber("The number shown on the screen, exactly as displayed."),
            "unit": .schemaString("The units shown.", enumValues: ["m", "ft", "in"]),
            "raw_text": .schemaString("The characters visible on the screen."),
            "confident": .schemaBool("Whether the digits could be read without guessing."),
        ])
    }

    /// Builds the request for the vision model.
    public func visionRequest(modelID: String, jpegData: Data) -> ChatRequest {
        ChatRequest(
            model: modelID,
            messages: [.user(parts: [
                .text(Self.visionPrompt),
                .image(jpegData: jpegData),
            ])],
            maxTokens: 2000,
            temperature: 0,
            responseFormat: .jsonSchema(name: "laser_reading", schema: Self.visionSchema),
            reasoning: .capped
        )
    }
}

/// The vision model's reply.
public struct VisionReadingReply: Codable, Sendable {
    public var value: Double
    public var unit: String
    public var rawText: String?
    public var confident: Bool?

    enum CodingKeys: String, CodingKey {
        case value, unit, confident
        case rawText = "raw_text"
    }

    public var meterUnit: MeterUnit {
        switch unit.lowercased() {
        case "ft", "feet", "foot": .feet
        case "in", "inch", "inches": .inches
        default: .metres
        }
    }

    /// Converts the reply into a reading, rejecting anything outside the meter's range.
    public func reading(parser: LaserReadingParser = .standard) -> LaserReading? {
        let metres = meterUnit.toMetres(value)
        guard metres >= parser.minimumMetres, metres <= parser.maximumMetres else { return nil }
        return LaserReading(
            metres: metres,
            unit: meterUnit,
            matchedText: rawText ?? String(value),
            confidence: (confident ?? true) ? 0.95 : 0.6,
            unitIsAmbiguous: false
        )
    }
}
