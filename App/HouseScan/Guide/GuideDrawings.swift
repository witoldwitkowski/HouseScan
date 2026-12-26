import SwiftUI
import HouseScanCore

/// The moving drawings in the tour, the scan tips and the help pages.
///
/// Drawn, not filmed: they follow the app's own drawing style, both appearances and any
/// screen size. With Reduce Motion on, each shows its finished state and holds still.
struct GuideDrawing: View {
    enum Subject { case house, scanning, laser }

    let subject: Subject
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var began = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { timeline in
            let t = reduceMotion ? nil : timeline.date.timeIntervalSince(began)
            Canvas { context, size in
                switch subject {
                case .house: Self.house(&context, size, t)
                case .scanning: Self.scanning(&context, size, t)
                case .laser: Self.laser(&context, size, t)
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .background(Theme.vellum)
        .accessibilityHidden(true)
    }

    // MARK: Drawing in room units

    /// A page 12 across and 8 down, centred and fitted.
    private struct Page {
        let scale: CGFloat, origin: CGPoint
        init(_ size: CGSize) {
            scale = min(size.width / 12, size.height / 8)
            origin = CGPoint(x: (size.width - 12 * scale) / 2, y: (size.height - 8 * scale) / 2)
        }
        func at(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: origin.x + x * scale, y: origin.y + y * scale)
        }
        func path(_ points: [(Double, Double)]) -> Path {
            Path { p in
                for (i, q) in points.enumerated() {
                    i == 0 ? p.move(to: at(q.0, q.1)) : p.addLine(to: at(q.0, q.1))
                }
            }
        }
    }

    private static let wall = StrokeStyle(lineWidth: 6, lineCap: .square, lineJoin: .miter)

    private static func eased(_ x: Double) -> Double {
        let c = min(max(x, 0), 1)
        return c * c * (3 - 2 * c)
    }

    /// A plan drawing itself, a room at a time.
    private static func house(_ c: inout GraphicsContext, _ size: CGSize, _ t: Double?) {
        let page = Page(size)
        let rooms: [(name: String, at: (Double, Double), walls: [[(Double, Double)]])] = [
            ("Living room", (3.6, 2.9), [[(6, 3.4), (6, 5), (1.2, 5), (1.2, 1), (6, 1), (6, 2.4)]]),
            ("Kitchen", (8.4, 2.4), [[(6, 1), (10.8, 1), (10.8, 3.8), (9.2, 3.8)],
                                     [(8.2, 3.8), (6, 3.8)]]),
            ("Bedroom", (8.4, 5.6), [[(10.8, 3.8), (10.8, 7.2), (6, 7.2), (6, 5)]]),
            ("Bath", (4.6, 6.1), [[(6, 7.2), (3.2, 7.2), (3.2, 5)]]),
        ]
        for (i, room) in rooms.enumerated() {
            let progress = t.map { eased(($0 - Double(i) * 0.7) / 0.9) } ?? 1
            guard progress > 0 else { continue }
            for wallPath in room.walls {
                c.stroke(page.path(wallPath).trimmedPath(from: 0, to: progress),
                         with: .color(Theme.vellumInk), style: wall)
            }
            var faded = c
            faded.opacity = eased((progress - 0.6) / 0.4)
            faded.draw(Text(room.name).font(.footnote.weight(.medium))
                .foregroundStyle(Theme.vellumInk), at: page.at(room.at.0, room.at.1))
        }
    }

    /// Someone walking round a room, the walls turning blue as the phone sees them.
    private static func scanning(_ c: inout GraphicsContext, _ size: CGSize, _ t: Double?) {
        let page = Page(size)
        let corners: [(Double, Double)] = [(2.6, 1.2), (9.4, 1.2), (9.4, 6.8), (2.6, 6.8)]
        let outline = page.path(corners + [corners[0], corners[1]])
        // 5 sides are drawn so the seam is hidden under the first; only 4 are walked.
        let walked = (2 * 6.8 + 2 * 5.6) / (3 * 6.8 + 2 * 5.6)
        let lap = 9.0, rest = 1.6
        let turn = t.map { min($0.truncatingRemainder(dividingBy: lap + rest) / lap, 1) } ?? 1

        c.stroke(outline.trimmedPath(from: 0, to: walked),
                 with: .color(Theme.vellumInk.opacity(0.18)), style: wall)
        if turn > 0 {
            c.stroke(outline.trimmedPath(from: 0, to: walked * turn),
                     with: .color(Theme.vellumMeasured), style: wall)
        }

        // The phone walks a smaller loop inside, looking out at the wall being drawn.
        guard let seen = outline.trimmedPath(from: 0, to: max(walked * turn, 0.001)).currentPoint
        else { return }
        let middle = page.at(6, 4)
        let person = CGPoint(x: middle.x + (seen.x - middle.x) * 0.42,
                             y: middle.y + (seen.y - middle.y) * 0.42)
        if turn < 1 {
            let angle = atan2(seen.y - person.y, seen.x - person.x)
            let reach = hypot(seen.x - person.x, seen.y - person.y)
            let view = Path { p in
                p.move(to: person)
                p.addArc(center: person, radius: reach, startAngle: .radians(angle - 0.4),
                         endAngle: .radians(angle + 0.4), clockwise: false)
                p.closeSubpath()
            }
            var indoors = c
            indoors.clip(to: page.path(corners))
            indoors.fill(view, with: .color(Theme.vellumMeasured.opacity(0.16)))
        }
        c.fill(Path(ellipseIn: CGRect(x: person.x - 9, y: person.y - 9, width: 18, height: 18)),
               with: .color(Theme.vellumInk))
        c.draw(Text(Image(systemName: "iphone")).font(.system(size: 10))
            .foregroundStyle(Theme.vellum), at: person)
    }

    /// A meter held to one wall and the beam running to the other.
    private static func laser(_ c: inout GraphicsContext, _ size: CGSize, _ t: Double?) {
        let page = Page(size)
        let cycle = t.map { $0.truncatingRemainder(dividingBy: 4.5) }
        let out = cycle.map { eased($0 / 0.9) } ?? 1
        for x in [1.4, 10.6] {
            c.stroke(page.path([(x, 1.4), (x, 6.6)]), with: .color(Theme.vellumInk), style: wall)
        }
        let start = 1.4 + 3 / page.scale
        let body = CGRect(origin: page.at(start, 3.55),
                          size: CGSize(width: 1.7 * page.scale, height: 0.9 * page.scale))
        c.fill(Path(roundedRect: body, cornerRadius: 5), with: .color(Theme.vellumInk))
        let from = 1.4 + 3 / page.scale + 1.7, far = 10.6 - 3 / page.scale
        c.stroke(page.path([(from, 4), (from + (far - from) * out, 4)]),
                 with: .color(Theme.vellumLaser), style: StrokeStyle(lineWidth: 3))
        if out >= 1 {
            let dot = page.at(far, 4)
            c.fill(Path(ellipseIn: CGRect(x: dot.x - 5, y: dot.y - 5, width: 10, height: 10)),
                   with: .color(Theme.vellumLaser))
        }
        var faded = c
        faded.opacity = cycle.map { eased(($0 - 0.9) / 0.4) } ?? 1
        faded.draw(Text(DimensionFormatter.standard.feetInches(Length.fromFeet(12)))
            .font(.title3.weight(.semibold)).foregroundStyle(Theme.vellumInk),
                   at: page.at(6.8, 3.2))
        c.draw(Text("Back of the meter flat to the wall").font(.caption)
            .foregroundStyle(Theme.vellumInk.opacity(0.75)), at: page.at(6, 7.4))
    }
}

/// One ordinary wall, known two ways.
///
/// The figures come from the same error model the app judges a real house by, so the tour
/// cannot promise something the Accuracy screen will not deliver.
struct LaserBenefit: View {
    private static let wall = Length.fromFeet(12)
    private static let target = Length.fromInches(1)

    private static func tolerance(measured: Bool) -> Double {
        let analysis = MeasurementErrorAnalysis()
        let scan = analysis.lidar.wallLengthSigma(
            range: LiDARErrorModel.typicalScanRange(roomDiagonal: wall), confidence: .medium,
            startAngle: .pi / 2, endAngle: .pi / 2
        )
        return analysis.budget(
            wallLength: wall, wallHeight: Length.fromFeet(8), hasLaserReading: measured,
            captureConfidence: .medium,
            fitSigma: measured ? analysis.laser.sigma(range: wall) : scan
        ).confidenceInterval95
    }

    var body: some View {
        let scan = Self.tolerance(measured: false), laser = Self.tolerance(measured: true)
        VStack(alignment: .leading, spacing: Theme.Space.row) {
            Text("How far out a 12-foot wall could be").font(Theme.Face.section)
            row("Phone scan", scan, Theme.needsWork, scale: scan)
            row("With a laser reading", laser, Theme.onTarget, scale: scan)
        }
        .accessibilityElement(children: .combine)
    }

    private func row(_ name: String, _ value: Double, _ colour: Color, scale: Double) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(name)
                Spacer()
                Text("±" + DimensionFormatter.standard.tolerance(value, includeMetric: false))
                    .fontWeight(.medium)
            }
            .font(Theme.Face.row)
            GeometryReader { geo in
                Capsule().fill(colour).frame(width: geo.size.width * value / scale)
            }
            .frame(height: 8)
            .padding(.vertical, 4)
        }
    }
}
