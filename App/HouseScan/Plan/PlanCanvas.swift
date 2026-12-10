import SwiftUI
import HouseScanCore

/// Draws a `PlanDrawing` on screen.
///
/// The third renderer for the same drawing, alongside the SVG and PDF ones in the core. The
/// plan you see in the app and the plan in the exported PDF are built by the same code from
/// the same model, so they cannot disagree about where a wall is — which is the whole point
/// of having a drawing type rather than three drawing functions.
struct PlanCanvas: View {
    let drawing: PlanDrawing
    /// Scales the drawing to fit, preserving its aspect.
    var padding: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                guard drawing.width > 0, drawing.height > 0 else { return }
                let scale = min(
                    (size.width - padding * 2) / drawing.width,
                    (size.height - padding * 2) / drawing.height
                )
                let offsetX = (size.width - drawing.width * scale) / 2
                let offsetY = (size.height - drawing.height * scale) / 2

                context.translateBy(x: offsetX, y: offsetY)
                context.scaleBy(x: scale, y: scale)

                for element in drawing.elements {
                    draw(element, in: &context, scale: scale)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .accessibilityHidden(true)
    }

    private func draw(
        _ element: PlanDrawing.Element, in context: inout GraphicsContext, scale: CGFloat
    ) {
        switch element {
        case .polygon(let points, let fill, let stroke, let lineWidth, let dash):
            guard points.count > 1 else { return }
            var path = Path()
            path.move(to: cg(points[0]))
            for point in points.dropFirst() { path.addLine(to: cg(point)) }
            path.closeSubpath()
            if let fill { context.fill(path, with: .color(colour(fill))) }
            if let stroke {
                context.stroke(path, with: .color(colour(stroke)),
                               style: style(lineWidth, dash))
            }

        case .polyline(let points, let stroke, let lineWidth, let dash):
            guard points.count > 1 else { return }
            var path = Path()
            path.move(to: cg(points[0]))
            for point in points.dropFirst() { path.addLine(to: cg(point)) }
            context.stroke(path, with: .color(colour(stroke)), style: style(lineWidth, dash))

        case .arc(let centre, let radius, let start, let end, let stroke,
                  let lineWidth, let dash):
            var path = Path()
            path.addArc(
                center: cg(centre), radius: radius,
                startAngle: .degrees(start), endAngle: .degrees(end), clockwise: false
            )
            context.stroke(path, with: .color(colour(stroke)), style: style(lineWidth, dash))

        case .text(let string, let at, let size, let colourValue, let bold, let anchor,
                   let rotation):
            // Text is drawn unscaled and positioned by hand: scaling a font transform
            // would make the labels illegible on a plan that has been shrunk to fit.
            let resolved = context.resolve(
                Text(string)
                    .font(.system(size: size, weight: bold ? .semibold : .regular))
                    .foregroundStyle(colour(colourValue))
            )
            var sub = context
            sub.translateBy(x: cg(at).x, y: cg(at).y)
            if rotation != 0 { sub.rotate(by: .degrees(rotation)) }
            sub.draw(resolved, at: .zero, anchor: unitPoint(anchor))
        }
    }

    private func cg(_ p: PlanDrawing.Point) -> CGPoint { CGPoint(x: p.x, y: p.y) }

    private func colour(_ c: PlanDrawing.Colour) -> Color {
        Color(red: c.r, green: c.g, blue: c.b)
    }

    private func style(_ width: Double, _ dash: [Double]) -> StrokeStyle {
        StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round,
                    dash: dash.map { CGFloat($0) })
    }

    private func unitPoint(_ anchor: PlanDrawing.TextAnchor) -> UnitPoint {
        switch anchor {
        case .start: .leading
        case .middle: .center
        case .end: .trailing
        }
    }
}

/// A level's plan, sized for a list row, with the level's name over it.
struct LevelPlanThumbnail: View {
    @Environment(AppModel.self) private var model
    let level: Level

    private var drawing: PlanDrawing {
        FloorPlanExporter().drawing(
            for: level, project: model.display, includeTitleBlock: false
        )
    }

    var body: some View {
        PlanCanvas(drawing: drawing)
            .frame(height: 200)
            .background(Theme.vellum, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.caption)
                    .foregroundStyle(Theme.ink.opacity(0.4))
                    .padding(Theme.Space.snug)
            }
    }
}

/// A level, as a plan or in three dimensions.
struct LevelPlanView: View {
    @Environment(AppModel.self) private var model
    let level: Level
    @State private var mode: Mode = .plan
    @State private var zoom: CGFloat = 1
    @State private var committed: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var committedPan: CGSize = .zero

    enum Mode: String, CaseIterable, Identifiable {
        case plan = "Plan"
        case model = "3D"
        var id: String { rawValue }
    }

    var body: some View {
        Group {
            switch mode {
            case .plan: planView
            case .model: ModelPreviewView(level: level)
            }
        }
        .safeAreaInset(edge: .top) {
            Picker("View", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, Theme.Space.section)
            .padding(.bottom, Theme.Space.snug)
        }
    }

    private func resetPan() {
        pan = .zero
        committedPan = .zero
    }

    private var planView: some View {
        PlanCanvas(
            drawing: FloorPlanExporter().drawing(
                for: level, project: model.display, includeTitleBlock: false
            ),
            padding: 16
        )
            .scaleEffect(zoom)
            .offset(pan)
            .gesture(
                // Zooming without panning would be a dead end: a plan is wider than the
                // phone, so the part you magnified is usually not the part you want.
                SimultaneousGesture(
                    MagnifyGesture()
                        .onChanged { zoom = min(max(committed * $0.magnification, 1), 6) }
                        .onEnded { _ in
                            committed = zoom
                            if zoom == 1 { withAnimation(.snappy) { resetPan() } }
                        },
                    DragGesture()
                        .onChanged { value in
                            guard zoom > 1 else { return }
                            pan = CGSize(
                                width: committedPan.width + value.translation.width,
                                height: committedPan.height + value.translation.height
                            )
                        }
                        .onEnded { _ in committedPan = pan }
                )
            )
            .clipped()
            .background(Theme.vellum)
            .navigationTitle(level.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fit", systemImage: "arrow.up.left.and.arrow.down.right") {
                        withAnimation(.snappy) { zoom = 1; committed = 1; resetPan() }
                    }
                    .disabled(zoom == 1 && pan == .zero)
                }
            }
    }
}
