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
    /// Lettered at a fixed size on screen, whatever the scale of the drawing.
    var labels: [FloorPlanExporter.RoomLabel] = []
    /// Applied while drawing, not to the finished picture, so a magnified plan is sharp.
    var zoom: CGFloat = 1
    var pan: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                guard drawing.width > 0, drawing.height > 0 else { return }
                let scale = zoom * min(
                    (size.width - padding * 2) / drawing.width,
                    (size.height - padding * 2) / drawing.height
                )
                let offsetX = (size.width - drawing.width * scale) / 2 + pan.width
                let offsetY = (size.height - drawing.height * scale) / 2 + pan.height
                let page = context

                context.translateBy(x: offsetX, y: offsetY)
                context.scaleBy(x: scale, y: scale)

                for element in drawing.elements {
                    draw(element, in: &context, scale: scale)
                }
                for label in labels {
                    letter(label, in: page, scale: scale,
                           offset: CGPoint(x: offsetX, y: offsetY))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .accessibilityHidden(true)
    }

    /// Sets a name as large as its room allows, over two lines if that helps. A room too
    /// small for a readable name goes without one rather than running over its neighbour.
    private func letter(
        _ label: FloorPlanExporter.RoomLabel, in context: GraphicsContext,
        scale: CGFloat, offset: CGPoint
    ) {
        let room = CGSize(width: label.width * scale - 1, height: label.height * scale)
        for size in stride(from: 13.0, through: 8, by: -1) {
            let text = context.resolve(
                Text(label.name).font(.system(size: size, weight: .medium))
                    .foregroundStyle(Theme.vellumInk)
            )
            // The longest word decides: wrapping between words is fine, inside one is not.
            let widest = label.name.split(separator: " ").map { word in
                context.resolve(Text(word).font(.system(size: size, weight: .medium)))
                    .measure(in: CGSize(width: 1000, height: 100)).width
            }.max() ?? 0
            let fitted = text.measure(in: CGSize(width: room.width, height: 1000))
            guard widest <= room.width, fitted.height <= room.height else { continue }
            let centre = CGPoint(x: label.at.x * scale + offset.x,
                                 y: label.at.y * scale + offset.y)
            var centred = context
            centred.translateBy(x: centre.x, y: centre.y)
            // A point of slack: measured widths round down, and that cost a last letter.
            centred.draw(text, in: CGRect(x: -fitted.width / 2 - 1, y: -fitted.height / 2,
                                          width: fitted.width + 2, height: fitted.height + 1))
            return
        }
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

/// Asks for a room in 3D, as distinct from its figures, which a bare `RoomID` asks for.
struct RoomModelLink: Hashable { let room: RoomID }

/// A floor: all of it in 3D, or as a plan, with its rooms listed underneath.
struct LevelPlanView: View {
    @Environment(AppModel.self) private var model
    let level: Level
    var scan: () -> Void = {}
    /// The floor is about to go, and this page with it.
    var removed: () -> Void = {}
    @State private var renaming = false
    @State private var name = ""
    @State private var confirmingDelete = false
    /// 3D first. It is what a floor was scanned for, and it used to be behind two taps.
    @State private var mode: Mode = .model
    @State private var showsRooms = true
    @State private var zoom: CGFloat = 1
    @State private var committed: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var committedPan: CGSize = .zero

    enum Mode: String, CaseIterable, Identifiable {
        case model = "3D"
        case plan = "Plan"
        var id: String { rawValue }
    }

    var body: some View {
        GeometryReader { space in
            VStack(spacing: 0) {
                Group {
                    if level.rooms.isEmpty {
                        EmptyState(icon: "cube.transparent", title: "Nothing on this floor yet",
                                   message: "Scan a room and it appears here in 3D.")
                    } else {
                        switch mode {
                        case .plan: planView
                        case .model: ModelPreviewView(level: level)
                        }
                    }
                }
                .frame(maxHeight: .infinity)
                rooms(height: space.size.height * 0.34)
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
        .background(Theme.paper.ignoresSafeArea())
        .navigationTitle(level.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !model.display.isSample {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Floor actions", systemImage: "ellipsis") {
                        Button("Rename floor", systemImage: "pencil") {
                            name = level.name
                            renaming = true
                        }
                        Button("Delete floor", systemImage: "trash", role: .destructive) {
                            confirmingDelete = true
                        }
                    }
                }
            }
        }
        // Asked by this page. The house screen used to ask, from underneath, where a question
        // is never shown: both buttons did nothing.
        .alert("Rename floor", isPresented: $renaming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { model.update { $0.renameLevel(level.id, to: name) } }
        }
        .alert("Delete \(level.name)?", isPresented: $confirmingDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete floor", role: .destructive) {
                removed()
                model.removeLevel(level.id)
            }
        } message: {
            Text(level.rooms.isEmpty
                 ? "There are no rooms on it."
                 : "Its \(level.rooms.count) room\(level.rooms.count == 1 ? "" : "s"), with "
                   + "their readings and photographs, are deleted. This cannot be undone.")
        }
    }

    /// The rooms, in a panel that folds away to give the model the whole screen.
    private func rooms(height: CGFloat) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.ruleStrong).frame(height: Theme.Weight.rule)
            Button { withAnimation(.snappy) { showsRooms.toggle() } } label: {
                HStack {
                    Text("Rooms").font(Theme.Face.section)
                    Text("\(level.rooms.count)").dimensionFigures().foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(showsRooms ? 0 : 180))
                }
                .padding(.horizontal, Theme.Space.section)
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint(showsRooms ? "Folds the list away" : "Shows the list")

            if showsRooms {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(level.rooms) { room in
                            NavigationLink(value: RoomModelLink(room: room.id)) {
                                HStack(spacing: Theme.Space.row) {
                                    Image(systemName: "cube")
                                        .foregroundStyle(Theme.measured)
                                    Text(room.name).font(Theme.Face.row)
                                    Spacer()
                                    Text(String(format: "%.0f sq ft",
                                                room.floorAreaSquareMetres * 10.7639))
                                        .font(Theme.Face.note).dimensionFigures()
                                        .foregroundStyle(.secondary)
                                    Image(systemName: "chevron.right")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, Theme.Space.section)
                                .frame(minHeight: 48)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Opens the room in 3D")
                        }
                        Button(action: scan) {
                            Label("Scan a room into \(level.name)", systemImage: "plus")
                                .font(Theme.Face.row)
                                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                                .padding(.horizontal, Theme.Space.section)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.measured)
                    }
                }
                .frame(height: height)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background(Theme.paper)
    }

    private func resetPan() {
        pan = .zero
        committedPan = .zero
    }

    /// Dimensions are set for paper. Below this they are too small to read, and only grey the
    /// drawing, so the plan shows room names until you have zoomed in far enough.
    private static let dimensionsAppear: CGFloat = 2

    private var showsDimensions: Bool { zoom >= Self.dimensionsAppear }

    private var planView: some View {
        let overview = FloorPlanExporter().overview(for: level, project: model.display)
        return PlanCanvas(
            drawing: showsDimensions
                ? FloorPlanExporter().drawing(
                    for: level, project: model.display, includeTitleBlock: false)
                : overview.drawing,
            padding: 16,
            labels: showsDimensions ? [] : overview.labels,
            zoom: zoom, pan: pan
        )
            .contentShape(.rect)
            .gesture(
                // Zooming without panning would be a dead end: a plan is wider than the
                // phone, so the part you magnified is usually not the part you want.
                SimultaneousGesture(
                    MagnifyGesture()
                        .onChanged { zoom = min(max(committed * $0.magnification, 1), 8) }
                        .onEnded { _ in
                            committed = zoom
                            if zoom == 1 { resetPan() }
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
            .onTapGesture(count: 2) { zoom > 1 ? fit() : magnify() }
            .clipped()
            .background(Theme.vellum)
            .overlay(alignment: .bottom) {
                if !showsDimensions {
                    Button("Show dimensions", systemImage: "plus.magnifyingglass") { magnify() }
                        .buttonStyle(.glass)
                        .padding(.bottom, Theme.Space.section)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Plan of \(level.name). Rooms: "
                                + level.rooms.map(\.name).joined(separator: ", "))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fit", systemImage: "arrow.down.right.and.arrow.up.left") { fit() }
                        .disabled(zoom == 1 && pan == .zero)
                }
            }
    }

    private func magnify() {
        zoom = 3
        committed = 3
    }

    private func fit() {
        zoom = 1
        committed = 1
        resetPan()
    }
}
