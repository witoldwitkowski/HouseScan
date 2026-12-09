import Foundation

/// A resolution-independent drawing, rendered to either SVG or PDF.
///
/// The floor plan is built once as a list of primitives and then rendered twice. That is the
/// only way the SVG and the PDF are guaranteed to show the same house: if the plan were
/// written out separately for each format, a fix to one would quietly leave the other wrong,
/// and nobody would notice until a wall was built from the wrong drawing.
///
/// Coordinates are in points, with the origin at the top left and y growing downwards, as
/// SVG has it. The PDF renderer flips y, which is a single operation at the boundary.
public struct PlanDrawing: Sendable {
    public var width: Double
    public var height: Double
    public var elements: [Element] = []

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }

    public struct Colour: Sendable, Hashable {
        public var r: Double, g: Double, b: Double
        public init(_ r: Double, _ g: Double, _ b: Double) {
            self.r = r; self.g = g; self.b = b
        }
        /// From a `#rrggbb` string.
        public init(hex: String) {
            let cleaned = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
            let value = UInt32(cleaned, radix: 16) ?? 0
            r = Double((value >> 16) & 0xFF) / 255
            g = Double((value >> 8) & 0xFF) / 255
            b = Double(value & 0xFF) / 255
        }
        public var hex: String {
            String(format: "#%02x%02x%02x",
                   Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
        }
        public static let black = Colour(0, 0, 0)
        public static let white = Colour(1, 1, 1)
    }

    public enum TextAnchor: String, Sendable {
        case start, middle, end
    }

    public struct Point: Sendable, Hashable {
        public var x: Double, y: Double
        public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    }

    public enum Element: Sendable {
        case polygon(
            points: [Point], fill: Colour?, stroke: Colour?,
            lineWidth: Double, dash: [Double]
        )
        case polyline(
            points: [Point], stroke: Colour,
            lineWidth: Double, dash: [Double]
        )
        /// A circular arc, used for door swings. Angles are degrees, measured as SVG does.
        case arc(
            centre: Point, radius: Double, startDegrees: Double, endDegrees: Double,
            stroke: Colour, lineWidth: Double, dash: [Double]
        )
        case text(
            String, at: Point, size: Double, colour: Colour,
            bold: Bool, anchor: TextAnchor, rotationDegrees: Double
        )
    }

    // MARK: - Building

    public mutating func add(_ element: Element) { elements.append(element) }

    public mutating func polygon(
        _ points: [Point], fill: Colour? = nil, stroke: Colour? = nil,
        lineWidth: Double = 1, dash: [Double] = []
    ) {
        guard points.count >= 2 else { return }
        elements.append(.polygon(points: points, fill: fill, stroke: stroke,
                                 lineWidth: lineWidth, dash: dash))
    }

    public mutating func line(
        from a: Point, to b: Point, stroke: Colour,
        lineWidth: Double = 1, dash: [Double] = []
    ) {
        elements.append(.polyline(points: [a, b], stroke: stroke,
                                  lineWidth: lineWidth, dash: dash))
    }

    public mutating func text(
        _ string: String, at point: Point, size: Double, colour: Colour = .black,
        bold: Bool = false, anchor: TextAnchor = .start, rotationDegrees: Double = 0
    ) {
        guard !string.isEmpty else { return }
        elements.append(.text(string, at: point, size: size, colour: colour,
                              bold: bold, anchor: anchor, rotationDegrees: rotationDegrees))
    }
}

// MARK: - SVG

public struct SVGRenderer: Sendable {
    public init() {}

    public func render(_ drawing: PlanDrawing) -> String {
        var body = ""
        for element in drawing.elements {
            switch element {
            case .polygon(let points, let fill, let stroke, let lineWidth, let dash):
                body += """
                <path d="\(path(points, close: true))" fill="\(fill?.hex ?? "none")" \
                \(strokeAttributes(stroke, lineWidth, dash))/>

                """
            case .polyline(let points, let stroke, let lineWidth, let dash):
                body += """
                <path d="\(path(points, close: false))" fill="none" \
                \(strokeAttributes(stroke, lineWidth, dash))/>

                """
            case .arc(let centre, let radius, let start, let end, let stroke, let lineWidth, let dash):
                let a = Self.onCircle(centre, radius, start)
                let b = Self.onCircle(centre, radius, end)
                let sweep = (end - start) > 0 ? 1 : 0
                let large = abs(end - start) > 180 ? 1 : 0
                body += """
                <path d="M \(num(a.x)) \(num(a.y)) A \(num(radius)) \(num(radius)) 0 \(large) \(sweep) \
                \(num(b.x)) \(num(b.y))" fill="none" \(strokeAttributes(stroke, lineWidth, dash))/>

                """
            case .text(let string, let at, let size, let colour, let bold, let anchor, let rotation):
                let transform = abs(rotation) < 1e-6 ? "" :
                    " transform=\"rotate(\(num(rotation)) \(num(at.x)) \(num(at.y)))\""
                body += """
                <text x="\(num(at.x))" y="\(num(at.y))" text-anchor="\(anchor.rawValue)"\(transform) \
                font-family="Helvetica, Arial, sans-serif" font-size="\(num(size))" \
                \(bold ? "font-weight=\"600\" " : "")fill="\(colour.hex)">\(escape(string))</text>

                """
            }
        }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <svg xmlns="http://www.w3.org/2000/svg" width="\(num(drawing.width))" \
        height="\(num(drawing.height))" viewBox="0 0 \(num(drawing.width)) \(num(drawing.height))">
        <rect width="100%" height="100%" fill="#ffffff"/>
        \(body)</svg>

        """
    }

    func strokeAttributes(_ stroke: PlanDrawing.Colour?, _ width: Double, _ dash: [Double]) -> String {
        guard let stroke else { return "" }
        var out = "stroke=\"\(stroke.hex)\" stroke-width=\"\(num(width))\" stroke-linejoin=\"round\""
        if !dash.isEmpty {
            out += " stroke-dasharray=\"\(dash.map(num).joined(separator: " "))\""
        }
        return out
    }

    func path(_ points: [PlanDrawing.Point], close: Bool) -> String {
        guard !points.isEmpty else { return "" }
        var d = "M \(num(points[0].x)) \(num(points[0].y))"
        for p in points.dropFirst() { d += " L \(num(p.x)) \(num(p.y))" }
        return close ? d + " Z" : d
    }

    static func onCircle(_ c: PlanDrawing.Point, _ r: Double, _ degrees: Double) -> PlanDrawing.Point {
        let a = degrees * .pi / 180
        return PlanDrawing.Point(c.x + r * cos(a), c.y + r * sin(a))
    }

    func num(_ v: Double) -> String {
        guard v.isFinite else { return "0" }
        let r = (v * 100).rounded() / 100
        return r == r.rounded() ? String(Int(r)) : String(format: "%.2f", r)
    }

    func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
         .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

// MARK: - PDF

public struct PDFPlanRenderer: Sendable {
    public init() {}

    /// One PDF page from one drawing. y is flipped, since PDF's origin is bottom-left.
    public func page(_ drawing: PlanDrawing) -> PDFWriter.Page {
        var content = PDFWriter.Content()
        let h = drawing.height
        func pt(_ p: PlanDrawing.Point) -> (x: Double, y: Double) { (p.x, h - p.y) }

        // White background, so a viewer that does not assume white does not show grey.
        content.fill((1, 1, 1))
        content.polygon([(0, 0), (drawing.width, 0), (drawing.width, h), (0, h)],
                        fill: true, stroke: false)

        for element in drawing.elements {
            switch element {
            case .polygon(let points, let fill, let stroke, let lineWidth, let dash):
                if let fill { content.fill((fill.r, fill.g, fill.b)) }
                if let stroke { content.stroke((stroke.r, stroke.g, stroke.b)) }
                content.lineWidth(lineWidth)
                content.dash(dash)
                content.polygon(points.map(pt), fill: fill != nil, stroke: stroke != nil)

            case .polyline(let points, let stroke, let lineWidth, let dash):
                content.stroke((stroke.r, stroke.g, stroke.b))
                content.lineWidth(lineWidth)
                content.dash(dash)
                guard let first = points.first else { continue }
                var operators = "\(pdfNum(pt(first).x)) \(pdfNum(pt(first).y)) m\n"
                for p in points.dropFirst() {
                    operators += "\(pdfNum(pt(p).x)) \(pdfNum(pt(p).y)) l\n"
                }
                content.raw(operators + "S\n")

            case .arc(let centre, let radius, let start, let end, let stroke, let lineWidth, let dash):
                content.stroke((stroke.r, stroke.g, stroke.b))
                content.lineWidth(lineWidth)
                content.dash(dash)
                // PDF has no arc operator; approximate with a polyline, which at plan scale
                // is indistinguishable from a curve.
                let steps = max(8, Int(abs(end - start) / 6))
                var operators = ""
                for i in 0...steps {
                    let angle = start + (end - start) * Double(i) / Double(steps)
                    let p = SVGRenderer.onCircle(centre, radius, angle)
                    let q = pt(p)
                    operators += "\(pdfNum(q.x)) \(pdfNum(q.y)) \(i == 0 ? "m" : "l")\n"
                }
                content.raw(operators + "S\n")

            case .text(let string, let at, let size, let colour, let bold, let anchor, let rotation):
                content.fill((colour.r, colour.g, colour.b))
                let width = PDFWriter.textWidth(string, size: size, bold: bold)
                let dx: Double
                switch anchor {
                case .start: dx = 0
                case .middle: dx = -width / 2
                case .end: dx = -width
                }
                let origin = pt(at)
                // SVG rotates clockwise, PDF anticlockwise.
                content.text(string, x: origin.x + dx, y: origin.y, size: size,
                             bold: bold, rotationDegrees: -rotation)
            }
        }

        return PDFWriter.Page(width: drawing.width, height: h, content: content.operators)
    }

    func pdfNum(_ v: Double) -> String {
        guard v.isFinite else { return "0" }
        let r = (v * 1000).rounded() / 1000
        return r == r.rounded() ? String(Int(r)) : String(format: "%.3f", r)
    }
}
