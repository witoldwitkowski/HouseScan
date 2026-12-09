import Foundation

/// A small PDF writer: enough to place vector drawings and text on pages.
///
/// Written by hand rather than taken from a library because the only PDF generator on the
/// platform worth using is Core Graphics, which cannot run in a macOS unit test against the
/// same code path the phone uses, and because a third-party dependency would need
/// justifying for what amounts to a few hundred lines of a well-documented file format.
/// Every page is a content stream of the same drawing commands the SVG exporter emits, so
/// the two outputs cannot drift apart.
public struct PDFWriter: Sendable {

    public struct Page: Sendable {
        public var width: Double
        public var height: Double
        /// Raw PDF content-stream operators.
        public var content: String
        public init(width: Double, height: Double, content: String) {
            self.width = width
            self.height = height
            self.content = content
        }
    }

    /// Points per inch. PDF's unit is 1/72 inch.
    public static let pointsPerInch = 72.0

    /// Standard page sizes in points.
    public enum PageSize: Sendable {
        case usLetter, usTabloid, a4, a3
        public var size: (width: Double, height: Double) {
            switch self {
            case .usLetter: (612, 792)
            case .usTabloid: (792, 1224)
            case .a4: (595.28, 841.89)
            case .a3: (841.89, 1190.55)
            }
        }
        public var landscape: (width: Double, height: Double) {
            (size.height, size.width)
        }
    }

    public var title: String
    public var author: String

    public init(title: String, author: String = AppInfo.name) {
        self.title = title
        self.author = author
    }

    /// Assembles the pages into a PDF file.
    public func data(pages: [Page]) -> Data {
        var objects: [String] = []

        // 1: catalogue, 2: pages, 3: info, 4: Helvetica, 5: Helvetica-Bold.
        // Then two objects per page: the page and its content stream.
        let pageObjectStart = 6
        let kids = pages.indices
            .map { "\(pageObjectStart + $0 * 2) 0 R" }
            .joined(separator: " ")

        objects.append("<< /Type /Catalog /Pages 2 0 R >>")
        objects.append("<< /Type /Pages /Kids [\(kids)] /Count \(pages.count) >>")
        objects.append("""
        << /Title (\(Self.escape(title))) /Producer (\(Self.escape(author))) \
        /Creator (\(Self.escape(author))) >>
        """)
        objects.append("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
        objects.append("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>")

        for (i, page) in pages.enumerated() {
            let contentRef = pageObjectStart + i * 2 + 1
            objects.append("""
            << /Type /Page /Parent 2 0 R /MediaBox [0 0 \(Self.num(page.width)) \(Self.num(page.height))] \
            /Resources << /Font << /F1 4 0 R /F2 5 0 R >> >> /Contents \(contentRef) 0 R >>
            """)
            let bytes = page.content.utf8.count
            objects.append("<< /Length \(bytes) >>\nstream\n\(page.content)\nendstream")
        }

        // Serialise, recording byte offsets for the cross-reference table.
        var out = Data("%PDF-1.4\n%\u{00E2}\u{00E3}\u{00CF}\u{00D3}\n".utf8)
        var offsets: [Int] = []
        for (i, object) in objects.enumerated() {
            offsets.append(out.count)
            out.append(Data("\(i + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }

        let xrefOffset = out.count
        var xref = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets {
            xref += String(format: "%010d 00000 n \n", offset)
        }
        xref += """
        trailer
        << /Size \(objects.count + 1) /Root 1 0 R /Info 3 0 R >>
        startxref
        \(xrefOffset)
        %%EOF

        """
        out.append(Data(xref.utf8))
        return out
    }

    // MARK: - Content stream helpers

    /// Builds a content stream. The origin is bottom-left, as PDF has it.
    public struct Content: Sendable {
        public private(set) var operators = ""
        public init() {}

        public mutating func fill(_ colour: (r: Double, g: Double, b: Double)) {
            operators += "\(PDFWriter.num(colour.r)) \(PDFWriter.num(colour.g)) \(PDFWriter.num(colour.b)) rg\n"
        }
        public mutating func stroke(_ colour: (r: Double, g: Double, b: Double)) {
            operators += "\(PDFWriter.num(colour.r)) \(PDFWriter.num(colour.g)) \(PDFWriter.num(colour.b)) RG\n"
        }
        public mutating func lineWidth(_ w: Double) {
            operators += "\(PDFWriter.num(w)) w\n"
        }
        public mutating func dash(_ pattern: [Double], phase: Double = 0) {
            let list = pattern.map(PDFWriter.num).joined(separator: " ")
            operators += "[\(list)] \(PDFWriter.num(phase)) d\n"
        }
        public mutating func polygon(_ points: [(x: Double, y: Double)], fill: Bool, stroke: Bool) {
            guard let first = points.first else { return }
            operators += "\(PDFWriter.num(first.x)) \(PDFWriter.num(first.y)) m\n"
            for p in points.dropFirst() {
                operators += "\(PDFWriter.num(p.x)) \(PDFWriter.num(p.y)) l\n"
            }
            operators += "h\n"
            operators += fill && stroke ? "B\n" : (fill ? "f\n" : "S\n")
        }
        public mutating func line(from a: (x: Double, y: Double), to b: (x: Double, y: Double)) {
            operators += """
            \(PDFWriter.num(a.x)) \(PDFWriter.num(a.y)) m
            \(PDFWriter.num(b.x)) \(PDFWriter.num(b.y)) l
            S

            """
        }
        public mutating func text(
            _ string: String, x: Double, y: Double, size: Double,
            bold: Bool = false, rotationDegrees: Double = 0
        ) {
            let font = bold ? "/F2" : "/F1"
            operators += "BT\n\(font) \(PDFWriter.num(size)) Tf\n"
            if abs(rotationDegrees) > 1e-6 {
                let r = rotationDegrees * .pi / 180
                let c = cos(r), s = sin(r)
                operators += """
                \(PDFWriter.num(c)) \(PDFWriter.num(s)) \(PDFWriter.num(-s)) \(PDFWriter.num(c)) \
                \(PDFWriter.num(x)) \(PDFWriter.num(y)) Tm

                """
            } else {
                operators += "1 0 0 1 \(PDFWriter.num(x)) \(PDFWriter.num(y)) Tm\n"
            }
            operators += "(\(PDFWriter.escape(string))) Tj\nET\n"
        }
        public mutating func raw(_ s: String) { operators += s }
    }

    /// Width of a string in Helvetica at a given size, for centring text.
    ///
    /// Helvetica's advance widths are part of the PDF specification's standard-14 metrics;
    /// this is a compact approximation good to a few percent, which is enough to centre a
    /// room label. Exact metrics would mean embedding the AFM tables for no visible gain.
    public static func textWidth(_ s: String, size: Double, bold: Bool = false) -> Double {
        var units = 0.0
        for character in s.unicodeScalars {
            switch character {
            case " ": units += 278
            case "i", "j", "l", "I", ".", ",", "'", "|", "!": units += 240
            case "f", "t", "r", "(", ")", "[", "]", "/", "\u{2032}", "\u{2033}": units += 333
            case "m", "M", "W", "w": units += 870
            case "A"..."Z": units += 700
            case "0"..."9": units += 556
            default: units += 556
            }
        }
        return units / 1000 * size * (bold ? 1.05 : 1.0)
    }

    static func num(_ v: Double) -> String {
        if !v.isFinite { return "0" }
        let r = (v * 1000).rounded() / 1000
        return r == r.rounded() ? String(Int(r)) : String(format: "%.3f", r)
    }

    /// Escapes a string for a PDF literal, and folds characters WinAnsi cannot show.
    static func escape(_ s: String) -> String {
        var out = ""
        for character in s {
            switch character {
            case "(": out += "\\("
            case ")": out += "\\)"
            case "\\": out += "\\\\"
            case "\n", "\r": out += " "
            // Prime marks and fractions are not in WinAnsiEncoding; spell them instead of
            // emitting a byte that renders as something else entirely.
            case "\u{2032}": out += "'"
            case "\u{2033}": out += "\""
            case "\u{215B}": out += " 1/8"
            case "\u{00BC}": out += " 1/4"
            case "\u{215C}": out += " 3/8"
            case "\u{00BD}": out += " 1/2"
            case "\u{215D}": out += " 5/8"
            case "\u{00BE}": out += " 3/4"
            case "\u{215E}": out += " 7/8"
            case "\u{2013}", "\u{2014}": out += "-"
            case "\u{00B7}": out += "-"
            default:
                let scalar = character.unicodeScalars.first!.value
                if scalar < 128 {
                    out.append(character)
                } else if scalar <= 255 {
                    out += String(format: "\\%03o", scalar)
                } else {
                    out += "?"
                }
            }
        }
        return out
    }
}
