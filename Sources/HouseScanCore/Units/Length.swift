import Foundation

/// All lengths are stored internally in metres.
public enum Length {
    public static let metresPerInch = 0.0254
    public static let metresPerFoot = 0.3048

    public static func inches(_ m: Double) -> Double { m / metresPerInch }
    public static func feet(_ m: Double) -> Double { m / metresPerFoot }
    public static func fromInches(_ inch: Double) -> Double { inch * metresPerInch }
    public static func fromFeet(_ ft: Double) -> Double { ft * metresPerFoot }
    public static func fromCentimetres(_ cm: Double) -> Double { cm / 100.0 }
    public static func centimetres(_ m: Double) -> Double { m * 100.0 }
}

/// Formats a length for display. The app shows **both** imperial and metric everywhere.
public struct DimensionFormatter: Sendable {
    /// Denominator for fractional inches. 8 => nearest 1/8".
    public let fractionDenominator: Int

    public init(fractionDenominator: Int = 8) {
        precondition(fractionDenominator > 0)
        self.fractionDenominator = fractionDenominator
    }

    public static let standard = DimensionFormatter()

    // MARK: - Imperial

    /// Feet and inches to the nearest 1/8", e.g. `14′ 4⅛″`.
    /// - Parameter omittingZeroFeet: drops a leading `0′` so a short length reads `5¾″`
    ///   rather than `0′ 5¾″`. Off by default, because a dimension in a table should keep
    ///   its feet column so the figures line up; on for prose, where the zero reads as a
    ///   mistake.
    public func feetInches(_ metres: Double, omittingZeroFeet: Bool = false) -> String {
        let negative = metres < 0
        let totalInches = abs(metres) / Length.metresPerInch
        // Round to the nearest fraction first so 11.99" becomes 12" => 1'0".
        let steps = (totalInches * Double(fractionDenominator)).rounded()
        let unitsPerFoot = 12 * fractionDenominator
        var feet = Int(steps) / unitsPerFoot
        var rem = Int(steps) % unitsPerFoot
        if rem < 0 { rem += unitsPerFoot; feet -= 1 }
        let wholeInches = rem / fractionDenominator
        let fracSteps = rem % fractionDenominator

        var out = negative ? "-" : ""
        if !(omittingZeroFeet && feet == 0) {
            out += "\(feet)′ "
        }
        out += "\(wholeInches)"
        if fracSteps > 0 {
            out += Self.fractionGlyph(numerator: fracSteps, denominator: fractionDenominator)
        }
        out += "″"
        return out
    }

    /// A signed delta in inches, e.g. `+1⅜″` or `-0⅛″`. Used for per-wall correction reports.
    public func signedInches(_ metres: Double) -> String {
        let sign = metres < 0 ? "-" : "+"
        let totalInches = abs(metres) / Length.metresPerInch
        let steps = Int((totalInches * Double(fractionDenominator)).rounded())
        let whole = steps / fractionDenominator
        let frac = steps % fractionDenominator
        var out = "\(sign)\(whole)"
        if frac > 0 { out += Self.fractionGlyph(numerator: frac, denominator: fractionDenominator) }
        out += "″"
        return out
    }

    /// A tolerance, unsigned, for writing after a "±".
    ///
    /// Unlike `signedInches` this drops a zero whole-inches part, so half an inch reads as
    /// `½″` rather than `0 ½″`, and it gives millimetres alongside because a tolerance below
    /// an inch is where the metric figure is the easier one to judge.
    public func tolerance(_ metres: Double, includeMetric: Bool = true) -> String {
        let totalInches = abs(metres) / Length.metresPerInch
        let steps = Int((totalInches * Double(fractionDenominator)).rounded())
        let whole = steps / fractionDenominator
        let frac = steps % fractionDenominator

        var imperial = ""
        if whole > 0 { imperial += "\(whole)" }
        if frac > 0 {
            if whole > 0 { imperial += " " }
            imperial += Self.fractionGlyph(numerator: frac, denominator: fractionDenominator)
        }
        if imperial.isEmpty { imperial = "0" }
        imperial += "″"

        guard includeMetric else { return imperial }
        let millimetres = abs(metres) * 1000
        return "\(imperial) / \(String(format: "%.0f", millimetres)) mm"
    }

    // MARK: - Metric

    /// Centimetres with one decimal, e.g. `437.2 cm`.
    public func centimetres(_ metres: Double) -> String {
        String(format: "%.1f cm", metres * 100)
    }

    /// Metres with three decimals, e.g. `4.372 m`.
    public func metres(_ metres: Double) -> String {
        String(format: "%.3f m", metres)
    }

    // MARK: - Both

    /// The dual display used throughout the UI, e.g. `4.372 m (14′ 4⅛″)`.
    public func both(_ metres: Double) -> String {
        "\(self.metres(metres)) (\(feetInches(metres)))"
    }

    /// Compact dual display for plans and reports, e.g. `14′ 4⅛″ / 437.2 cm`.
    public func bothCompact(_ metres: Double) -> String {
        "\(feetInches(metres)) / \(centimetres(metres))"
    }

    /// The same, written for a sentence rather than a table: `5¾″ / 14.5 cm`.
    public func prose(_ metres: Double) -> String {
        "\(feetInches(metres, omittingZeroFeet: true)) / \(centimetres(metres))"
    }

    /// Area in both square feet and square metres.
    public func area(squareMetres: Double) -> String {
        let sqft = squareMetres / (Length.metresPerFoot * Length.metresPerFoot)
        return String(format: "%.1f sq ft / %.2f m²", sqft, squareMetres)
    }

    static func fractionGlyph(numerator: Int, denominator: Int) -> String {
        var n = numerator, d = denominator
        let g = gcd(n, d)
        n /= g; d /= g
        switch (n, d) {
        case (1, 2): return "½"
        case (1, 4): return "¼"
        case (3, 4): return "¾"
        case (1, 8): return "⅛"
        case (3, 8): return "⅜"
        case (5, 8): return "⅝"
        case (7, 8): return "⅞"
        case (1, 16): return "¹⁄₁₆"
        case (1, 3): return "⅓"
        case (2, 3): return "⅔"
        default: return "\(n)/\(d)"
        }
    }

    static func gcd(_ a: Int, _ b: Int) -> Int {
        var a = abs(a), b = abs(b)
        while b != 0 { (a, b) = (b, a % b) }
        return max(a, 1)
    }
}
