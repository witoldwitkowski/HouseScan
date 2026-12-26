import SwiftUI
import HouseScanCore

/// Puts rooms from separate visits together by hand.
///
/// The way out when the phone could not recognise where it was. A doorway both rooms can see
/// settles position and turn in one tap; dragging and turning are there for when there is no
/// such doorway, or to nudge the result.
struct LineUpView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let levelID: LevelID
    /// The room to start with. Everything scanned along with it moves too.
    let roomID: RoomID

    /// Accumulated on a copy, so Cancel is really cancel.
    @State private var working: Level?
    @State private var move = PlanMove()
    @State private var drag: Point2 = .zero
    /// Ways of joining the rooms at a doorway, most believable first, and the one shown.
    @State private var matches: [DoorwayMatch] = []
    @State private var shown: Int?
    /// This room was filed with the others by mistake, and is being taken out of the group.
    @State private var separates = false

    private var moving: Set<RoomID> { Set(working?.roomsMoving(with: roomID) ?? []) }
    private var movingRooms: [Room] { working?.rooms.filter { moving.contains($0.id) } ?? [] }
    private var fixedRooms: [Room] { working?.rooms.filter { !moving.contains($0.id) } ?? [] }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                plan
                Rectangle().fill(Theme.ruleStrong).frame(height: Theme.Weight.rule)
                controls
            }
            .background(Theme.paper.ignoresSafeArea())
            .navigationTitle("Line up")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { save() }
                }
            }
        }
        .tint(Theme.measured)
        .interactiveDismissDisabled(move != PlanMove())
        .onAppear(perform: open)
    }

    /// Opens on the best guess rather than on the problem: agreeing with a drawing is easier
    /// than making one.
    private func open() {
        guard working == nil else { return }
        var project = model.project
        separates = project.level(id: levelID)?.doubtfulRooms.contains { $0.id == roomID } ?? false
        if separates { project.separate(roomID) }
        working = project.level(id: levelID)
        // Rooms already settled are where somebody wants them; those are only offered.
        let unsettled = movingRooms.contains { !$0.placement.confident }
        matches = RoomPlacer.matches(
            placing: movingRooms, against: fixedRooms, keepsHeading: separates)
        if (separates || unsettled), !matches.isEmpty { show(0) }
    }

    private func show(_ index: Int) {
        // Every match is worked out from where the rooms started.
        apply(inverse(of: move))
        apply(matches[index].move)
        shown = index
    }

    private func inverse(of m: PlanMove) -> PlanMove {
        PlanMove(rotation: -m.rotation,
                 translation: PlanMove(rotation: -m.rotation).apply(m.translation) * -1)
    }

    // MARK: The plan

    private var plan: some View {
        GeometryReader { geo in
            let view = Viewport(rooms: working?.rooms ?? [], size: geo.size)
            Canvas { context, _ in
                for room in fixedRooms { draw(room, .zero, view, Theme.vellumInk, &context) }
                for room in movingRooms { draw(room, drag, view, Theme.vellumMeasured, &context) }
            }
            .contentShape(.rect)
            .gesture(
                DragGesture()
                    .onChanged {
                        drag = Point2($0.translation.width / view.scale,
                                      -$0.translation.height / view.scale)
                    }
                    .onEnded { _ in
                        apply(PlanMove(translation: drag))
                        drag = .zero
                        shown = nil
                    }
            )
        }
        .background(Theme.vellum)
        .clipped()
        .accessibilityLabel("Plan of the level. \(names(movingRooms)) can be moved.")
    }

    /// Fits every room with margin to drag into. Steady during a drag, because it is worked
    /// out from committed positions only.
    private struct Viewport {
        var scale = 1.0, centre = Point2.zero, size: CGSize

        init(rooms: [Room], size: CGSize) {
            self.size = size
            let points = rooms.flatMap(RoomPlacer.corners)
            guard !points.isEmpty, size.width > 0, size.height > 0 else { return }
            let box = Polygon2.boundingBox(points)
            centre = (box.min + box.max) * 0.5
            scale = min(size.width / max(box.max.x - box.min.x + 2, 1),
                        size.height / max(box.max.y - box.min.y + 2, 1))
        }

        func point(_ p: Point2) -> CGPoint {
            CGPoint(x: size.width / 2 + (p.x - centre.x) * scale,
                    y: size.height / 2 - (p.y - centre.y) * scale)
        }
    }

    private func draw(
        _ room: Room, _ offset: Point2, _ view: Viewport, _ colour: Color,
        _ context: inout GraphicsContext
    ) {
        for wall in room.walls {
            var path = Path()
            path.move(to: view.point(wall.raw.start + offset))
            path.addLine(to: view.point(wall.raw.end + offset))
            context.stroke(path, with: .color(colour),
                           style: StrokeStyle(lineWidth: 4, lineCap: .round))
            // Doorways as gaps, since they are what the eye lines rooms up by.
            for o in room.openings(onWall: wall.id) where o.kind != .window {
                let c = wall.raw.start + wall.raw.direction * o.offsetFromWallStart + offset
                let half = wall.raw.direction * (o.width / 2)
                var gap = Path()
                gap.move(to: view.point(c - half))
                gap.addLine(to: view.point(c + half))
                context.stroke(gap, with: .color(Theme.vellum), lineWidth: 6)
            }
        }
        let corners = RoomPlacer.corners(room)
        guard !corners.isEmpty else { return }
        let box = Polygon2.boundingBox(corners)
        context.draw(
            Text(room.name).font(Theme.Face.caption).foregroundStyle(colour),
            at: view.point((box.min + box.max) * 0.5 + offset)
        )
    }

    // MARK: Controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: Theme.Space.row) {
            Explanation(shown != nil
                ? "Joined where both scans seem to show the same doorway. If that looks "
                  + "right, tap Done. If not, try the next one or drag the blue "
                  + (movingRooms.count > 1 ? "rooms." : "room.")
                : movingRooms.count > 1
                ? "Drag the blue rooms into place. \(names(movingRooms)) were scanned "
                  + "together, so they move together."
                : "Drag \(names(movingRooms)) into place, or join it to a doorway.")

            HStack(spacing: Theme.Space.row) {
                turn("Quarter turn left", "rotate.left", by: .pi / 2)
                turn("Slightly left", "chevron.left", by: Angle.radians(1))
                turn("Slightly right", "chevron.right", by: -Angle.radians(1))
                turn("Quarter turn right", "rotate.right", by: -.pi / 2)
                Spacer(minLength: 0)
            }

            if !matches.isEmpty {
                HStack(spacing: Theme.Space.row) {
                    if let shown, matches.count > 1 {
                        Button("Try the next doorway") { show((shown + 1) % matches.count) }
                            .buttonStyle(.bordered)
                    }
                    Menu(shown == nil ? "Join at a doorway" : "Choose a doorway") {
                        ForEach(Array(matches.prefix(12).enumerated()), id: \.element.id) { i, match in
                            Button(title(of: match)) { show(i) }
                        }
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(Theme.Space.section)
    }

    private func turn(_ label: String, _ icon: String, by angle: Double) -> some View {
        Button(label, systemImage: icon) {
            let box = Polygon2.boundingBox(movingRooms.flatMap(RoomPlacer.corners))
            apply(PlanMove(rotation: angle, about: (box.min + box.max) * 0.5))
            shown = nil
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.bordered)
        .buttonRepeatBehavior(abs(angle) < 0.1 ? .enabled : .disabled)
    }

    private func title(of match: DoorwayMatch) -> String {
        func name(_ room: RoomID, _ opening: OpeningID) -> String {
            guard let room = working?.rooms.first(where: { $0.id == room }),
                  let host = room.opening(id: opening)?.hostWallID else { return "Room" }
            return "\(room.name), \(room.wall(id: host)?.label.lowercased() ?? "wall")"
        }
        return "\(name(match.room, match.opening)) → \(name(match.anchor, match.target))"
    }

    private func names(_ rooms: [Room]) -> String {
        rooms.map(\.name).formatted(.list(type: .and))
    }

    // MARK: Moving

    private func apply(_ step: PlanMove) {
        guard var level = working else { return }
        let ids = moving
        for i in level.rooms.indices where ids.contains(level.rooms[i].id) {
            level.rooms[i].move(by: step)
        }
        working = level
        move = PlanMove(rotation: move.rotation + step.rotation,
                        translation: step.apply(move.translation))
    }

    private func save() {
        model.update { project in
            if separates { project.separate(roomID) }
            project.moveRooms(with: roomID, by: move, settled: true)
        }
        dismiss()
    }
}
