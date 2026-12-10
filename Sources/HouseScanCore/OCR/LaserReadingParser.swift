import Foundation

/// A value read off the laser meter's screen.
public struct LaserReading: Sendable, Equatable {
    /// The value converted to metres.
    public var metres: Double
    /// The units the screen was showing.
    public var unit: MeterUnit
    /// The numeric text the value came from, after glyph repair.
    public var matchedText: String
    /// 0–1. Combines the recognizer's own confidence with how cleanly the text parsed.
    public var confidence: Double
    /// `true` when the units could not be determined from the screen, so the app must ask.
    public var unitIsAmbiguous: Bool
    /// Other plausible readings, when confusable segment glyphs allow more than one.
    public var alternatives: [Double]

    public init(
        metres: Double,
        unit: MeterUnit,
        matchedText: String,
        confidence: Double,
        unitIsAmbiguous: Bool = false,
        alternatives: [Double] = []
    ) {
        self.metres = metres
        self.unit = unit
        self.matchedText = matchedText
        self.confidence = confidence
        self.unitIsAmbiguous = unitIsAmbiguous
        self.alternatives = alternatives
    }
}

/// Reads a Bosch DLR130K screen from recognized text.
///
/// Two things make this harder than parsing a number. The display is a segment LCD, so text
/// recognition confuses digits with letters in a predictable way (`8`/`B`, `0`/`O`/`D`,
/// `1`/`I`, `5`/`S`, `6`/`G`, `2`/`Z`, `7`/`T`). And the meter shows a stack of lines — the
/// current reading plus previous ones — so the right line has to be picked out rather than
/// the first number found.
public struct LaserReadingParser: Sendable {

    /// Plausible range for a reading indoors, in metres. The DLR130K reaches 40 m.
    public var minimumMetres: Double
    public var maximumMetres: Double

    public init(minimumMetres: Double = 0.05, maximumMetres: Double = 40.0) {
        self.minimumMetres = minimumMetres
        self.maximumMetres = maximumMetres
    }

    public static let standard = LaserReadingParser()

    /// Segment-LCD confusions, applied only inside a numeric context.
    static let glyphRepairs: [Character: Character] = [
        "O": "0", "o": "0", "D": "0", "Q": "0",
        "I": "1", "l": "1", "i": "1", "|": "1",
        "Z": "2", "z": "2",
        "S": "5", "s": "5",
        "G": "6", "b": "6",
        "T": "7", "?": "7",
        "B": "8",
        "g": "9", "q": "9",
    ]

    /// Repairs confusable glyphs in a token that is mostly digits.
    public static func repairGlyphs(_ token: String) -> String {
        // `isNumber` is true for "½" and "²" as well as "5"; a seven-segment display
        // shows ASCII digits and nothing else, so anything else is a misread glyph and
        // must not count towards a token looking like a reading.
        let digitish = token.filter(\.isASCIIDigit).count
        let letterish = token.filter { $0.isLetter }.count
        // Only repair when the token already looks like a number with a few stray letters.
        guard digitish > 0, letterish <= max(1, digitish) else { return token }
        return String(token.map { glyphRepairs[$0] ?? $0 })
    }

    // MARK: - Parsing

    /// Parses recognized text into a reading.
    ///
    /// - Parameters:
    ///   - text: everything the recognizer returned, newline-separated.
    ///   - recognizerConfidence: the recognizer's own confidence, 0–1.
    ///   - expectedUnit: the project's current unit setting, used only to resolve a screen
    ///     with no unit marking. Never overrides a unit that is actually visible.
    public func parse(
        text: String,
        recognizerConfidence: Double = 1.0,
        expectedUnit: MeterUnit? = nil
    ) -> LaserReading? {
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }

        var best: (reading: LaserReading, score: Double)?

        for (index, line) in lines.enumerated() {
            guard let candidate = parseLine(line, expectedUnit: expectedUnit) else { continue }
            // The main reading is the largest digits on the screen, which recognition returns
            // as the line with the most numeric content; earlier lines win ties, since the
            // meter puts the live reading at the top of the stack it reports.
            let digits = line.filter(\.isASCIIDigit).count
            var score = Double(digits) * 10 - Double(index)
            // Prefer a line whose units are explicit.
            if !candidate.unitIsAmbiguous { score += 25 }
            if best == nil || score > best!.score {
                best = (candidate, score)
            }
        }

        guard var reading = best?.reading else { return nil }
        // Fold the recognizer's confidence together with the parse quality.
        reading.confidence = (reading.confidence * recognizerConfidence).clamped(to: 0...1)
        return reading
    }

    /// Parses a single line of the display.
    public func parseLine(_ raw: String, expectedUnit: MeterUnit? = nil) -> LaserReading? {
        let line = raw.replacingOccurrences(of: "\u{2032}", with: "'")   // ′
            .replacingOccurrences(of: "\u{2033}", with: "\"")            // ″
            .replacingOccurrences(of: "\u{2019}", with: "'")             // ’
            .replacingOccurrences(of: "\u{201D}", with: "\"")            // ”

        // --- Feet and inches, e.g. 14' 4 1/8" or 14'4-1/8" ---
        if let r = parseFeetInches(line) { return r }

        // --- A plain number with an optional unit ---
        guard let (numberText, value) = firstNumber(in: line) else { return nil }

        var unit: MeterUnit
        var ambiguous = false

        // The unit marking may be glued to the digits ("4.372m"), separated ("4.372 m"), or
        // absent. Longer markings are tested first so "cm" is never read as "m".
        switch Self.unitMarking(in: line) {
        case .some(.millimetres):
            // The meter does not show millimetres, but a segment display's "m" is sometimes
            // recognized as "mm". Convert and flag it.
            return finish(value: value / 1000, unit: .metres, text: numberText, ambiguous: true)
        case .some(.centimetres):
            return finish(value: value / 100, unit: .metres, text: numberText, ambiguous: false)
        case .some(.metres):
            unit = .metres
        case .some(.feet):
            unit = .feet
        case .some(.inches):
            unit = .inches
        case nil:
            // No unit on the screen. Infer from the shape of the number, and say so.
            unit = Self.inferUnit(from: value, numberText: numberText) ?? expectedUnit ?? .metres
            ambiguous = true
        }

        return finish(value: value, unit: unit, text: numberText, ambiguous: ambiguous)
    }

    /// A unit marking visible on the screen.
    enum UnitMarking: Sendable { case metres, centimetres, millimetres, feet, inches }

    /// Finds the unit marking, allowing it to be glued to the digits.
    ///
    /// Order matters: `cm` and `mm` are tested before `m`, and `in` before a bare `m`, so a
    /// longer marking is never mistaken for a shorter one.
    static func unitMarking(in line: String) -> UnitMarking? {
        let lower = line.lowercased()
        func has(_ pattern: String) -> Bool {
            lower.range(of: pattern, options: .regularExpression) != nil
        }
        // A marking must follow a digit or a space, so stray letters elsewhere do not count.
        if has(#"[\d\s]\s*mm\b"#) { return .millimetres }
        if has(#"[\d\s]\s*cm\b"#) { return .centimetres }
        if has(#"[\d\s]\s*(ft|feet)\b"#) || has(#"\d\s*'"#) { return .feet }
        if has(#"[\d\s]\s*(in|inch|inches)\b"#) || has(#"\d\s*""#) { return .inches }
        if has(#"[\d\s]\s*m(?![a-z])"#) { return .metres }
        return nil
    }

    func finish(value: Double, unit: MeterUnit, text: String, ambiguous: Bool) -> LaserReading? {
        let metres = unit.toMetres(value)
        guard metres >= minimumMetres, metres <= maximumMetres else { return nil }
        // A clean parse with explicit units is fully trusted; an inferred unit is not.
        var confidence = 1.0
        if ambiguous { confidence -= 0.35 }
        // A value with no decimal point on a meter that reports millimetres is suspicious.
        if !text.contains(".") && unit == .metres { confidence -= 0.2 }
        return LaserReading(
            metres: metres,
            unit: unit,
            matchedText: text,
            confidence: max(confidence, 0.05),
            unitIsAmbiguous: ambiguous
        )
    }

    /// Guesses the units from the number's shape when the screen shows none.
    ///
    /// A DLR130K in metres reads like `4.372` — three decimals. In feet it reads like
    /// `14.34`, and in inches like `172.1`. The decimal count is the strongest signal.
    static func inferUnit(from value: Double, numberText: String) -> MeterUnit? {
        let decimals = numberText.split(separator: ".").dropFirst().first?.count ?? 0
        if decimals >= 3 { return .metres }
        if value > 50 { return .inches }      // too long to be metres or feet indoors
        if decimals == 2, value < 40 { return .feet }
        return nil
    }

    /// Parses `14' 4 1/8"`, `14'4-1/8"`, `14' 4.125"`, and `4'` on its own.
    public func parseFeetInches(_ line: String) -> LaserReading? {
        let pattern = #"(\d+)\s*'\s*(?:(\d+)(?:\s*[-\s]\s*(\d+)\s*/\s*(\d+)|\.(\d+))?\s*"?)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line))
        else { return nil }

        func group(_ i: Int) -> String? {
            guard let r = Range(m.range(at: i), in: line) else { return nil }
            return String(line[r])
        }
        guard let feetText = group(1), let feet = Double(feetText) else { return nil }
        var inches = 0.0
        if let whole = group(2), let w = Double(whole) { inches = w }
        if let num = group(3), let den = group(4),
           let n = Double(num), let d = Double(den), d != 0 {
            inches += n / d
        } else if let frac = group(5), let f = Double("0.\(frac)") {
            inches += f
        }
        guard inches < 12.0001 else { return nil }

        let metres = Length.fromFeet(feet) + Length.fromInches(inches)
        guard metres >= minimumMetres, metres <= maximumMetres else { return nil }
        return LaserReading(
            metres: metres,
            unit: .feetAndInches,
            matchedText: group(0) ?? line,
            confidence: 1.0,
            unitIsAmbiguous: false
        )
    }

    /// The first number in the line, after repairing segment-glyph confusions.
    func firstNumber(in line: String) -> (text: String, value: Double)? {
        // Split on whitespace, repair each token, then look for a numeric one.
        let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        for token in tokens {
            let repaired = Self.repairGlyphs(String(token))
                .replacingOccurrences(of: ",", with: ".")
            // Strip a trailing unit that is glued on, e.g. "4.372m".
            let numeric = repaired.prefix { $0.isASCIIDigit || $0 == "." || $0 == "-" }
            guard numeric.count >= 1, let value = Double(numeric), value > 0 else { continue }
            return (String(numeric), value)
        }
        // Fall back to a regular expression across the whole repaired line.
        let repaired = Self.repairGlyphs(line).replacingOccurrences(of: ",", with: ".")
        guard let r = repaired.range(of: #"\d+(\.\d+)?"#, options: .regularExpression),
              let value = Double(repaired[r]), value > 0 else { return nil }
        return (String(repaired[r]), value)
    }

    // MARK: - Reference edge

    /// Applies the reference-edge correction to a raw reading.
    ///
    /// The DLR130K measures from its back edge by default. When the meter is set to measure
    /// from the front edge but is still held against the wall at its back, every reading is
    /// short by the length of the housing — about 5¾″, which is far more than the accuracy
    /// this app is built for.
    ///
    /// - Parameters:
    ///   - raw: the value shown on the screen, in metres.
    ///   - edge: the meter's reference-edge setting at the time.
    ///   - bodyLength: distance between the meter's two reference edges.
    /// - Returns: the distance between the two surfaces, and the offset applied.
    public static func applyReferenceEdge(
        raw: Double, edge: ReferenceEdge, bodyLength: Double
    ) -> (corrected: Double, offsetApplied: Double) {
        switch edge {
        case .back:
            // The meter's back is against the near surface, which is what the model's
            // inside-face geometry expects. Nothing to add.
            return (raw, 0)
        case .front:
            // The reading starts at the front of the housing, so the housing's own length
            // sits between the near surface and the start of the measurement.
            return (raw + bodyLength, bodyLength)
        }
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}


extension Character {
    /// A digit `Double(_:)` will actually accept.
    ///
    /// `isNumber` also matches Unicode's other numerals — "½", "²", "٣" — which parse as
    /// nothing and would otherwise be carried into a number that then fails to convert.
    var isASCIIDigit: Bool { isASCII && isNumber }
}
