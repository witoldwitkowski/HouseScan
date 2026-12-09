import Foundation
import CoreGraphics
import ImageIO
import HouseScanCore
#if canImport(CoreImage)
import CoreImage
#endif
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

/// Renders synthetic Bosch DLR130K screens, so the OCR path can be measured without
/// standing in a room with a camera.
///
/// A real laser meter's screen is a segment LCD: the digits are made of seven bars, the
/// unlit bars stay faintly visible, and the whole thing sits behind a glossy window that
/// catches the light. All three matter, because they are exactly what makes recognition
/// hard, so all three are reproduced.
struct LaserLCDRenderer {

    /// One generated screen and the value it shows.
    struct Case: Sendable {
        var name: String
        /// What the screen reads, as a person would transcribe it.
        var displayText: String
        /// The true value in metres, for scoring.
        var metres: Double
        var variation: Variation
    }

    enum Variation: String, Sendable, CaseIterable {
        case clean
        /// Rotated, as if the photo was taken at an angle.
        case tilt
        /// Out of focus, the most common real-world failure.
        case blur
        /// A specular highlight across the digits.
        case glare
        /// Low light, so contrast is poor.
        case dim
    }

    // MARK: - Seven-segment geometry

    /// Segments lit for each digit: a=top, b=upper-left, c=upper-right, d=middle,
    /// e=lower-left, f=lower-right, g=bottom.
    static let segments: [Character: Set<Character>] = [
        "0": ["a", "b", "c", "e", "f", "g"],
        "1": ["c", "f"],
        "2": ["a", "c", "d", "e", "g"],
        "3": ["a", "c", "d", "f", "g"],
        "4": ["b", "c", "d", "f"],
        "5": ["a", "b", "d", "f", "g"],
        "6": ["a", "b", "d", "e", "f", "g"],
        "7": ["a", "c", "f"],
        "8": ["a", "b", "c", "d", "e", "f", "g"],
        "9": ["a", "b", "c", "d", "f", "g"],
    ]

    var digitWidth: CGFloat = 54
    var digitHeight: CGFloat = 96
    var barThickness: CGFloat = 11
    var digitGap: CGFloat = 14

    func segmentRects(for segment: Character, origin: CGPoint) -> CGRect {
        let w = digitWidth, h = digitHeight, t = barThickness
        let x = origin.x, y = origin.y
        switch segment {
        case "a": return CGRect(x: x + t * 0.6, y: y + h - t, width: w - t * 1.2, height: t)
        case "g": return CGRect(x: x + t * 0.6, y: y, width: w - t * 1.2, height: t)
        case "d": return CGRect(x: x + t * 0.6, y: y + h / 2 - t / 2, width: w - t * 1.2, height: t)
        case "b": return CGRect(x: x, y: y + h / 2, width: t, height: h / 2 - t * 0.6)
        case "c": return CGRect(x: x + w - t, y: y + h / 2, width: t, height: h / 2 - t * 0.6)
        case "e": return CGRect(x: x, y: y + t * 0.6, width: t, height: h / 2 - t * 0.6)
        case "f": return CGRect(x: x + w - t, y: y + t * 0.6, width: t, height: h / 2 - t * 0.6)
        default: return .zero
        }
    }

    // MARK: - Rendering

    func render(_ testCase: Case, size: CGSize = CGSize(width: 640, height: 420)) -> CGImage? {
        let colourSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height),
            bitsPerComponent: 8, bytesPerRow: 0, space: colourSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let dim = testCase.variation == .dim

        // Meter body.
        ctx.setFillColor(CGColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))

        // LCD panel: the characteristic yellow-green.
        let panel = CGRect(x: 40, y: 60, width: size.width - 80, height: size.height - 140)
        let panelBrightness: CGFloat = dim ? 0.45 : 1.0
        ctx.setFillColor(CGColor(
            red: 0.68 * panelBrightness, green: 0.73 * panelBrightness,
            blue: 0.60 * panelBrightness, alpha: 1
        ))
        ctx.fill(panel)

        ctx.saveGState()
        if testCase.variation == .tilt {
            // Rotate about the panel's centre, as a hand-held photo would be.
            ctx.translateBy(x: size.width / 2, y: size.height / 2)
            ctx.rotate(by: 7.5 * .pi / 180)
            ctx.translateBy(x: -size.width / 2, y: -size.height / 2)
        }

        drawReading(testCase.displayText, in: panel, context: ctx, dim: dim)
        ctx.restoreGState()

        if testCase.variation == .glare {
            drawGlare(in: panel, context: ctx)
        }

        guard let image = ctx.makeImage() else { return nil }
        if testCase.variation == .blur {
            return Self.blurred(image, radius: 3.2) ?? image
        }
        return image
    }

    /// Draws the reading right-aligned in the panel, as the meter does, with the unit
    /// marking in smaller type beside it.
    func drawReading(_ text: String, in panel: CGRect, context ctx: CGContext, dim: Bool) {
        // Split the digits from the unit marking.
        let parts = text.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        let digits = String(parts.first ?? "")
        let unit = parts.count > 1 ? String(parts[1]) : ""

        let onColour = CGColor(red: 0.10, green: 0.12, blue: 0.13, alpha: dim ? 0.75 : 1.0)
        // Unlit segments stay faintly visible on a real LCD. This is what makes an 8 read
        // as a 0 and a 1 read as a 7, so it is deliberately reproduced.
        let offColour = CGColor(red: 0.60, green: 0.66, blue: 0.54, alpha: dim ? 0.35 : 0.55)

        // Measure the glyph run so it can be right-aligned.
        var runWidth: CGFloat = 0
        for ch in digits {
            runWidth += (ch == "." || ch == "'" || ch == "\"") ? barThickness * 2 : digitWidth + digitGap
        }
        var cursor = panel.maxX - 150 - runWidth
        let baseline = panel.midY - digitHeight / 2

        for ch in digits {
            if ch == "." {
                ctx.setFillColor(onColour)
                ctx.fillEllipse(in: CGRect(
                    x: cursor, y: baseline - 2, width: barThickness, height: barThickness
                ))
                cursor += barThickness * 2
                continue
            }
            if ch == "'" || ch == "\"" {
                ctx.setFillColor(onColour)
                let markWidth = barThickness * 0.5
                ctx.fill(CGRect(x: cursor, y: baseline + digitHeight - 24, width: markWidth, height: 20))
                if ch == "\"" {
                    ctx.fill(CGRect(x: cursor + markWidth * 2, y: baseline + digitHeight - 24,
                                    width: markWidth, height: 20))
                }
                cursor += barThickness * 2
                continue
            }
            guard let lit = Self.segments[ch] else { cursor += digitWidth + digitGap; continue }
            for segment in "abcdefg" {
                ctx.setFillColor(lit.contains(segment) ? onColour : offColour)
                let rect = segmentRects(for: segment, origin: CGPoint(x: cursor, y: baseline))
                ctx.fill(rect)
            }
            cursor += digitWidth + digitGap
        }

        // Unit marking, drawn as plain bars so no font is needed and nothing depends on
        // what is installed on the machine.
        if !unit.isEmpty {
            drawUnitMark(unit, at: CGPoint(x: panel.maxX - 130, y: panel.midY - 20), context: ctx, colour: onColour)
        }
    }

    /// Draws `m`, `ft` or `in` as a small glyph built from bars.
    func drawUnitMark(_ unit: String, at point: CGPoint, context ctx: CGContext, colour: CGColor) {
        ctx.setFillColor(colour)
        let t: CGFloat = 6
        let h: CGFloat = 34
        var x = point.x
        let y = point.y
        func bar(_ dx: CGFloat, _ dy: CGFloat, _ w: CGFloat, _ hh: CGFloat) {
            ctx.fill(CGRect(x: x + dx, y: y + dy, width: w, height: hh))
        }
        for ch in unit.lowercased() {
            switch ch {
            case "m":
                // Three verticals joined at the top.
                bar(0, 0, t, h * 0.6)
                bar(t * 2, 0, t, h * 0.6)
                bar(t * 4, 0, t, h * 0.6)
                bar(0, h * 0.55, t * 5, t)
                x += t * 7
            case "f":
                bar(0, 0, t, h)
                bar(0, h - t, t * 3.5, t)
                bar(0, h * 0.5, t * 2.5, t)
                x += t * 5
            case "t":
                bar(t * 1.2, 0, t, h)
                bar(0, h - t, t * 3.5, t)
                x += t * 5
            case "i":
                bar(0, 0, t, h * 0.7)
                bar(0, h * 0.85, t, t)
                x += t * 3
            case "n":
                bar(0, 0, t, h * 0.6)
                bar(t * 2.5, 0, t, h * 0.6)
                bar(0, h * 0.55, t * 3.5, t)
                x += t * 5
            case "c":
                bar(0, 0, t, h * 0.6)
                bar(0, h * 0.55, t * 3, t)
                bar(0, 0, t * 3, t)
                x += t * 5
            default:
                x += t * 3
            }
        }
    }

    /// A specular highlight, as a glossy window catches a ceiling light.
    func drawGlare(in panel: CGRect, context ctx: CGContext) {
        guard let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [
                CGColor(red: 1, green: 1, blue: 1, alpha: 0.85),
                CGColor(red: 1, green: 1, blue: 1, alpha: 0.0),
            ] as CFArray,
            locations: [0, 1]
        ) else { return }
        ctx.saveGState()
        ctx.clip(to: panel)
        ctx.drawRadialGradient(
            gradient,
            startCenter: CGPoint(x: panel.midX + 70, y: panel.midY + 40), startRadius: 4,
            endCenter: CGPoint(x: panel.midX + 70, y: panel.midY + 40), endRadius: panel.width * 0.42,
            options: []
        )
        ctx.restoreGState()
    }

    static func blurred(_ image: CGImage, radius: Double) -> CGImage? {
        #if canImport(CoreImage)
        let input = CIImage(cgImage: image)
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage else { return nil }
        let context = CIContext()
        // Crop back to the original extent, since a blur grows the image.
        return context.createCGImage(output, from: input.extent)
        #else
        return nil
        #endif
    }

    // MARK: - The test set

    /// The screens the bake-off runs on: a spread of units, magnitudes and photo problems.
    static var testSet: [Case] {
        // Readings chosen to include the confusable digit shapes (8/0, 1/7, 5/6) and all
        // three unit systems the DLR130K can display.
        let base: [(String, Double)] = [
            ("4.372 m", 4.372),
            ("12.045 m", 12.045),
            ("0.853 m", 0.853),
            ("8.880 m", 8.880),
            ("1.715 m", 1.715),
            ("14.34 ft", Length.fromFeet(14.34)),
            ("23.08 ft", Length.fromFeet(23.08)),
            ("172.1 in", Length.fromInches(172.1)),
            ("96.5 in", Length.fromInches(96.5)),
            ("2.438 m", 2.438),
        ]
        var cases: [Case] = []
        // Every reading clean, then the harder variations spread across the readings so the
        // set stays small enough to keep the live test well under the spend cap.
        for (text, metres) in base {
            cases.append(Case(name: slug(text) + "-clean", displayText: text, metres: metres, variation: .clean))
        }
        let variations: [Variation] = [.tilt, .blur, .glare, .dim]
        for (index, (text, metres)) in base.enumerated() {
            let variation = variations[index % variations.count]
            cases.append(Case(
                name: slug(text) + "-" + variation.rawValue,
                displayText: text, metres: metres, variation: variation
            ))
        }
        return cases
    }

    static func slug(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: ".", with: "p")
            .replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: "\"", with: "in")
            .replacingOccurrences(of: "'", with: "ft")
    }

    // MARK: - Writing

    @discardableResult
    func writePNG(_ image: CGImage, to url: URL) -> Bool {
        #if canImport(UniformTypeIdentifiers)
        let type = UTType.png.identifier as CFString
        #else
        let type = "public.png" as CFString
        #endif
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type, 1, nil) else {
            return false
        }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination)
    }
}
