import SwiftUI
import HouseScanCore

/// One room, drawn small, with something on it pointed out.
///
/// An instruction that says "South wall" is no use to someone standing in the room: the name
/// comes from the drawing, not from a compass. So wherever the app names a wall it also
/// shows which one, with the doors and windows to find it by.
struct RoomSketch: View {
    let room: Room
    /// What the meter is to measure, drawn as the beam.
    var target: MeasurementTarget?
    /// Colours for individual walls, for showing how each stands.
    var wallColours: [WallID: Color] = [:]
    var showsWallNames = false
    var padding: CGFloat = 10

    private var isVertical: Bool {
        switch target {
        case .ceilingHeight, .ridgeHeight, .ceilingHeightAt: true
        default: false
        }
    }

    var body: some View {
        Canvas { context, size in
            if isVertical { drawCeiling(&context, size) } else { drawPlan(&context, size) }
        }
        // The drawing cannot grow with its lettering, so the lettering stops at what fits.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .background(Theme.vellum)
        .accessibilityHidden(true)
    }

    // MARK: From above

    private func drawPlan(_ context: inout GraphicsContext, _ size: CGSize) {
        let points = room.walls.flatMap { [$0.current.start, $0.current.end] }
        guard !points.isEmpty, size.width > 0, size.height > 0 else { return }
        let box = Polygon2.boundingBox(points)
        let small = size.width < 100
        let inset = padding + (showsWallNames || (target != nil && !small) ? 18 : 0)
        let scale = min((size.width - inset * 2) / max(box.max.x - box.min.x, 0.1),
                        (size.height - inset * 2) / max(box.max.y - box.min.y, 0.1))
        let centre = (box.min + box.max) * 0.5
        func at(_ p: Point2) -> CGPoint {
            CGPoint(x: size.width / 2 + (p.x - centre.x) * scale,
                    y: size.height / 2 - (p.y - centre.y) * scale)
        }
        func line(_ a: Point2, _ b: Point2) -> Path {
            Path { $0.move(to: at(a)); $0.addLine(to: at(b)) }
        }
        let wallWidth: CGFloat = small ? 2.5 : 6

        for wall in room.walls {
            context.stroke(
                line(wall.current.start, wall.current.end),
                with: .color(wallColours[wall.id] ?? Theme.vellumInk),
                style: StrokeStyle(lineWidth: wallWidth, lineCap: .round)
            )
        }
        // Openings after every wall, so a neighbour's rounded end cannot cover one.
        for opening in room.openings {
            guard let wall = room.wall(id: opening.hostWallID) else { continue }
            let middle = wall.current.start + wall.current.direction * opening.offsetFromWallStart
            let half = wall.current.direction * (opening.width / 2)
            let gap = line(middle - half, middle + half)
            context.stroke(gap, with: .color(Theme.vellum), lineWidth: wallWidth + 1)
            if opening.kind == .window {
                context.stroke(gap, with: .color(Theme.vellumInk.opacity(0.6)), lineWidth: 1)
            }
            if !small, target != nil, opening.kind != .opening {
                let inward = -RoomPlacer.outwardNormal(of: wall.current.segment, in: room)
                context.draw(
                    Text(opening.kind == .door ? "door" : "window")
                        .font(.caption2).foregroundStyle(Theme.vellumInk.opacity(0.7)),
                    at: at(middle - inward * (13 / scale))
                )
            }
        }

        if showsWallNames {
            // Outside the room; at an inside corner two names want the same place, so the
            // second goes inside. A name with nowhere to go is left out: it is in the list.
            var taken: [CGRect] = []
            for wall in room.walls.sorted(by: { $0.current.length > $1.current.length }) {
                let outward = RoomPlacer.outwardNormal(of: wall.current.segment, in: room)
                let direction = wall.current.direction
                var angle = -atan2(direction.y, direction.x)
                if angle > .pi / 2 { angle -= .pi }
                if angle <= -.pi / 2 { angle += .pi }
                let name = context.resolve(
                    Text(wall.label).font(.caption2.weight(.medium))
                        .foregroundStyle(Theme.vellumInk)
                )
                let text = name.measure(in: CGSize(width: 400, height: 100))
                guard wall.current.length * scale > text.width * 0.8 else { continue }
                let box = CGSize(
                    width: abs(cos(angle)) * text.width + abs(sin(angle)) * text.height,
                    height: abs(sin(angle)) * text.width + abs(cos(angle)) * text.height
                )
                for side in [1.0, -1.0] {
                    let p = at(wall.current.midpoint + outward * (side * 14 / scale))
                    let rect = CGRect(x: p.x - box.width / 2, y: p.y - box.height / 2,
                                      width: box.width, height: box.height)
                    guard !taken.contains(where: { $0.intersects(rect) }) else { continue }
                    taken.append(rect)
                    var turned = context
                    turned.translateBy(x: p.x, y: p.y)
                    turned.rotate(by: .radians(angle))
                    turned.draw(name, at: .zero)
                    break
                }
            }
        }

        guard let target, let (a, b) = beam(target, towards: centre, scale: scale, small: small)
        else { return }
        drawBeam(&context, from: at(a), to: at(b), small: small)
    }

    /// Where the beam runs, in the room's own coordinates.
    private func beam(
        _ target: MeasurementTarget, towards centre: Point2, scale: Double, small: Bool
    ) -> (Point2, Point2)? {
        func point(_ ref: FeatureRef) -> Point2? {
            switch ref {
            case .wallStart(let w): room.wall(id: w)?.current.start
            case .wallEnd(let w): room.wall(id: w)?.current.end
            case .wallMidpoint(let w): room.wall(id: w)?.current.midpoint
            default: nil
            }
        }
        switch target {
        case .wallLength(let id):
            guard let g = room.wall(id: id)?.current else { return nil }
            let inward = -RoomPlacer.outwardNormal(of: g.segment, in: room)
            // Just inside the wall it measures, and short of the corners it runs between.
            let off = inward * ((small ? 5 : 13) / scale)
            let trim = g.direction * ((small ? 3 : 6) / scale)
            return (g.start + off + trim, g.end + off - trim)
        case .diagonal(let a, let b), .pointToPoint(let a, let b):
            guard let p = point(a), let q = point(b), p.distance(to: q) > 0.1 else { return nil }
            let trim = (q - p) * ((small ? 5 : 11) / scale / p.distance(to: q))
            return (p + trim, q - trim)
        case .wallThickness(let id, _):
            guard let g = room.wall(id: id)?.current else { return nil }
            let reach = g.normal * (10 / scale)
            return (g.midpoint - reach, g.midpoint + reach)
        case .openingDimension(let id, _):
            guard let o = room.opening(id: id), let g = room.wall(id: o.hostWallID)?.current
            else { return nil }
            let middle = g.start + g.direction * o.offsetFromWallStart
            return (middle - g.direction * (o.width / 2), middle + g.direction * (o.width / 2))
        default: return nil
        }
    }

    private func drawBeam(
        _ context: inout GraphicsContext, from a: CGPoint, to b: CGPoint, small: Bool
    ) {
        context.stroke(Path { $0.move(to: a); $0.addLine(to: b) },
                       with: .color(Theme.vellumLaser), lineWidth: small ? 2 : 3)
        // A dimension line's end ticks, square across the beam.
        let length = max(hypot(b.x - a.x, b.y - a.y), 1)
        let half: CGFloat = small ? 3 : 6
        let across = CGVector(dx: -(b.y - a.y) / length * half, dy: (b.x - a.x) / length * half)
        for end in [a, b] {
            context.stroke(Path {
                $0.move(to: CGPoint(x: end.x - across.dx, y: end.y - across.dy))
                $0.addLine(to: CGPoint(x: end.x + across.dx, y: end.y + across.dy))
            }, with: .color(Theme.vellumLaser),
               style: StrokeStyle(lineWidth: small ? 2 : 3, lineCap: .round))
        }
    }

    // MARK: From the side

    /// A ceiling cannot be shown from above, so this one is a section: floor, ceiling, and
    /// the meter standing on the floor looking up.
    private func drawCeiling(_ context: inout GraphicsContext, _ size: CGSize) {
        let small = size.width < 100
        let height = size.height - padding * 2
        let width = min(size.width - padding * 2, height * 1.5)
        let left = (size.width - width) / 2, floor = size.height - padding
        let ink = GraphicsContext.Shading.color(Theme.vellumInk)
        let sloped = room.hasCathedralCeiling
        let eave = sloped ? padding + height * 0.4 : padding
        let ridge = padding

        var shell = Path()
        shell.move(to: CGPoint(x: left, y: floor))
        shell.addLine(to: CGPoint(x: left, y: eave))
        shell.addLine(to: CGPoint(x: left + width / 2, y: ridge))
        shell.addLine(to: CGPoint(x: left + width, y: eave))
        shell.addLine(to: CGPoint(x: left + width, y: floor))
        shell.closeSubpath()
        context.stroke(shell, with: ink,
                       style: StrokeStyle(lineWidth: small ? 2.5 : 5, lineJoin: .round))

        var x = left + width / 2, top = ridge
        if sloped, case .ceilingHeight = target {
            x = left + (small ? 6 : 14)
            top = eave
        }
        let meter = CGRect(x: x - (small ? 2 : 5), y: floor - (small ? 7 : 24),
                           width: small ? 4 : 10, height: small ? 6 : 20)
        context.fill(Path(roundedRect: meter, cornerRadius: small ? 1 : 3), with: ink)
        drawBeam(&context, from: CGPoint(x: x, y: meter.minY),
                 to: CGPoint(x: x, y: top + (small ? 4 : 9)), small: small)
    }
}

extension HouseScanCore.Measurement {
    /// What is being measured, in as few words as will do beside a drawing of it.
    func shortTitle(in room: Room) -> String {
        func wall(_ id: WallID) -> String { room.wall(id: id)?.label ?? "Wall" }
        func opening(_ id: OpeningID) -> String {
            switch room.opening(id: id)?.kind {
            case .door: "Door"
            case .window: "Window"
            default: "Opening"
            }
        }
        return switch target {
        case .wallLength(let id): wall(id)
        case .diagonal: "Corner to corner"
        case .ceilingHeight: room.hasCathedralCeiling ? "Ceiling, low side" : "Ceiling height"
        case .ridgeHeight: "Ceiling, highest point"
        case .ceilingHeightAt: "Ceiling height"
        case .wallThickness(let id, _): "\(wall(id)), thickness"
        case .openingDimension(let id, let dimension): "\(opening(id)) \(dimension.rawValue)"
        case .pointToPoint: "Between two points"
        }
    }
}
