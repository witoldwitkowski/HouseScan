import SwiftUI
import HouseScanCore

/// One room: its dimensions, its walls, its openings, and what it still needs.
struct RoomView: View {
    @Environment(AppModel.self) private var model
    let room: Room
    let level: Level
    /// Where to go once the room is deleted, or has moved to the floor given.
    var leave: (LevelID?) -> Void = { _ in }
    @State private var action: RoomAction?
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var measuring: HouseScanCore.Measurement?
    @State private var improvement: Improvement?

    /// A wall just measured, and how well it was known before.
    private struct Improvement: Equatable {
        let wall: WallID, label: String, before: Double
    }

    private var taken: [HouseScanCore.Measurement] {
        room.measurements.filter(\.isUsable).sorted { $0.priority > $1.priority }
    }

    private func rule() -> some View {
        Rectangle()
            .fill(Theme.rule)
            .frame(height: Theme.Weight.rule)
            .padding(.horizontal, Theme.Space.section)
    }

    private var walls: [WallAccuracy] { model.accuracy(forRoom: room) }
    private var outstanding: [HouseScanCore.Measurement] {
        room.measurements.filter { $0.status == .pending }.sorted { $0.priority > $1.priority }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                RoomSketch(
                    room: room,
                    wallColours: Dictionary(
                        walls.map { ($0.wallID, WallState($0, target: model.target).drawingColour) },
                        uniquingKeysWith: { a, _ in a }
                    ),
                    showsWallNames: true
                )
                .frame(height: 210)

                if let improvement, let now = model.accuracy(forWall: improvement.wall),
                   now.confidenceInterval95 < improvement.before - 0.0005 {
                    ImprovementNote(label: improvement.label, before: improvement.before,
                                    after: now.confidenceInterval95)
                        .padding(.horizontal, Theme.Space.section)
                        .padding(.top, Theme.Space.row)
                        .transition(.opacity)
                }

                // The room's own title block, ruled off from the schedules below it.
                dimensions
                    .padding(.horizontal, Theme.Space.section)
                    .padding(.top, Theme.Space.snug)
                    .padding(.bottom, Theme.Space.row)
                Rectangle()
                    .fill(Theme.ruleStrong)
                    .frame(height: Theme.Weight.rule)
                    .padding(.horizontal, Theme.Space.section)

                if !outstanding.isEmpty {
                    SectionHead("Still to measure")
                        .padding(.horizontal, Theme.Space.section)
                    ForEach(outstanding) { measurement in
                        Button { measuring = measurement } label: {
                            ReadingRow(measurement: measurement, room: room)
                                .contentShape(.rect)
                                .padding(.horizontal, Theme.Space.section)
                                .padding(.vertical, Theme.Space.snug)
                        }
                        .buttonStyle(.plain)
                        rule()
                    }
                    Explanation("Longest walls first, because that is where a reading helps "
                                + "most. You do not have to do them all.")
                        .padding(.horizontal, Theme.Space.section)
                        .padding(.vertical, Theme.Space.row)
                }

                NavigationLink {
                    ModelPreviewView(level: level, room: room.id)
                } label: {
                    HStack {
                        Label("See this room in 3D", systemImage: "cube.transparent")
                            .font(Theme.Face.row)
                            .foregroundStyle(Theme.measured)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(.rect)
                    .padding(.horizontal, Theme.Space.section)
                    .padding(.vertical, Theme.Space.row + 4)
                }
                .buttonStyle(.plain)
                rule()

                RoomPhotographs(room: room)

                SectionHead("Walls")
                    .padding(.horizontal, Theme.Space.section)
                ForEach(walls) { wall in
                    NavigationLink(value: wall.wallID) {
                        HStack(spacing: Theme.Space.snug) {
                            WallRow(accuracy: wall, target: model.target,
                                    scale: model.toleranceScale)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(.rect)
                        .padding(.horizontal, Theme.Space.section)
                        .padding(.vertical, Theme.Space.row)
                    }
                    .buttonStyle(.plain)
                    rule()
                }
                if !walls.isEmpty {
                    ToleranceKey(target: model.target)
                        .padding(.horizontal, Theme.Space.section)
                        .padding(.vertical, Theme.Space.row)
                }

                if !taken.isEmpty {
                    SectionHead("Readings", trailing: "\(taken.count)")
                        .padding(.horizontal, Theme.Space.section)
                    // Under an identity of its own. A reading taken back moves to the list
                    // above, and while it was the same row in both, the lazy stack went on
                    // drawing it here: "Remove reading" looked as if it did nothing.
                    ForEach(taken, id: \.idWhenTaken) { reading in
                        Button { measuring = reading } label: {
                            ReadingRow(measurement: reading, room: room)
                                .contentShape(.rect)
                                .padding(.horizontal, Theme.Space.section)
                                .padding(.vertical, Theme.Space.snug)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Remove reading", systemImage: "trash", role: .destructive) {
                                model.clearReading(reading.id, inRoom: room.id)
                            }
                        }
                        rule()
                    }
                    Explanation("Tap a reading to take it again. Touch and hold to remove it.")
                        .padding(.horizontal, Theme.Space.section)
                        .padding(.vertical, Theme.Space.row)
                }

                if !room.openings.isEmpty {
                    SectionHead("Doors and windows")
                        .padding(.horizontal, Theme.Space.section)
                    ForEach(Array(room.openings.enumerated()), id: \.element.id) { i, o in
                        OpeningRow(opening: o)
                            .padding(.horizontal, Theme.Space.section)
                            .padding(.vertical, Theme.Space.row)
                        if i < room.openings.count - 1 { rule() }
                    }
                }

                if !room.furniture.isEmpty {
                    SectionHead("Furniture")
                        .padding(.horizontal, Theme.Space.section)
                    ForEach(Array(room.furniture.enumerated()), id: \.element.id) { i, item in
                        HStack {
                            Text(item.category.capitalized).font(Theme.Face.row)
                            Spacer()
                            Text(DimensionFormatter.standard
                                .bothCompact(item.dimensions.x) + " wide")
                                .font(Theme.Face.caption)
                                .dimensionFigures()
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, Theme.Space.section)
                        .padding(.vertical, Theme.Space.row)
                        if i < room.furniture.count - 1 { rule() }
                    }
                }

                if !room.inventoryNotes.isEmpty {
                    SectionHead("Seen in the photographs")
                        .padding(.horizontal, Theme.Space.section)
                    ForEach(room.inventoryNotes) { note in
                        HStack {
                            Text(note.description).font(Theme.Face.row)
                            Spacer()
                            if note.approximateCount > 1 {
                                Text("×\(note.approximateCount)")
                                    .font(Theme.Face.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, Theme.Space.section)
                        .padding(.vertical, Theme.Space.row)
                    }
                }
            }
            .padding(.bottom, Theme.Space.chapter)
        }
        .background(Theme.paper.ignoresSafeArea())
        .navigationTitle(room.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                RoomMenu(room: room, level: level, action: $action) { leave($0) }
            }
        }
        .roomActions($action, room: room, level: level) { leave(nil) }
        .navigationDestination(for: WallID.self) { id in
            if let wall = model.accuracy(forWall: id) {
                WallDetailView(accuracy: wall)
            } else {
                GoneView(what: "wall")
            }
        }
        .sheet(item: $measuring) { measurement in
            MeasureFlowView(measurement: measurement, room: room, level: level) { saved in
                if case .wallLength(let id) = saved.target,
                   let before = model.accuracy(forWall: id) {
                    improvement = Improvement(wall: id, label: before.wallLabel,
                                              before: before.confidenceInterval95)
                }
            }
        }
        .animation(.snappy, value: improvement)
        .sensoryFeedback(.success, trigger: improvement) { $1 != nil }
    }

    private var dimensions: some View {
        VStack(alignment: .leading, spacing: Theme.Space.row) {
            // Beside each other where they fit, and one above the other in large text.
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Space.row))
                : AnyLayout(HStackLayout(alignment: .top, spacing: Theme.Space.chapter))
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Floor area").font(.caption).foregroundStyle(.secondary)
                    Text(String(format: "%.0f sq ft", room.floorAreaSquareMetres * 10.7639))
                        .font(.system(.title3, weight: .medium))
                        .dimensionFigures()
                    Text(String(format: "%.1f m²", room.floorAreaSquareMetres))
                        .font(.caption).dimensionFigures().foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(room.hasCathedralCeiling ? "Ceiling, lowest to highest" : "Ceiling")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(room.hasCathedralCeiling
                         ? DimensionFormatter.standard.feetInches(room.ceilingHeight)
                           + " – "
                           + DimensionFormatter.standard.feetInches(room.peakCeilingHeight)
                         : DimensionFormatter.standard.feetInches(room.ceilingHeight))
                        .font(.system(.title3, weight: .medium))
                        .dimensionFigures()
                    Text(room.hasCathedralCeiling
                         ? DimensionFormatter.standard.centimetres(room.ceilingHeight)
                           + " – "
                           + DimensionFormatter.standard.centimetres(room.peakCeilingHeight)
                         : DimensionFormatter.standard.centimetres(room.ceilingHeight))
                        .font(.caption).dimensionFigures().foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !room.ceilingSurface.isFlat {
                // The shape, not the figures: those are directly above.
                Explanation(room.ceilingSurface.shapeDescription)
            }
            if !room.hasFloorSlab {
                Explanation(room.isOpenToBelow
                    ? "Open to the room below. No floor is drawn here."
                    : "This floor is open — the space below shows through.")
            }
        }
        .padding(.vertical, Theme.Space.tight)
    }
}

private extension HouseScanCore.Measurement {
    var idWhenTaken: String { "taken-\(id.raw)" }
}

/// A reading, taken or still wanted, with a drawing of what it measures.
private struct ReadingRow: View {
    let measurement: HouseScanCore.Measurement
    let room: Room

    var body: some View {
        HStack(spacing: Theme.Space.row) {
            RoomSketch(room: room, target: measurement.target, padding: 7)
                .frame(width: 60, height: 44)
                .clipShape(.rect(cornerRadius: Theme.Radius.chip))
            VStack(alignment: .leading, spacing: 2) {
                Text(measurement.shortTitle(in: room))
                    .font(Theme.Face.row)
                    .multilineTextAlignment(.leading)
                if measurement.conflictNote != nil {
                    Label("Disagrees with the others", systemImage: "exclamationmark.triangle.fill")
                        .font(Theme.Face.caption)
                        .foregroundStyle(Theme.needsWork)
                }
            }
            Spacer(minLength: Theme.Space.snug)
            if let value = measurement.confirmedValue {
                DimensionLabel(metres: value, style: .compact, alignment: .trailing)
            } else {
                Text("Measure").font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.measured)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            measurement.confirmedValue.map {
                "\(measurement.shortTitle(in: room)), \(DimensionFormatter.standard.both($0))"
            } ?? "Measure: \(measurement.instruction)"
        )
    }
}

/// What a reading was worth, said while the meter is still in hand.
private struct ImprovementNote: View {
    let label: String
    let before: Double
    let after: Double

    var body: some View {
        let f = DimensionFormatter.standard
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.row) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.onTarget)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(label) is more certain now").font(.callout.weight(.semibold))
                Text("From ±\(f.tolerance(before, includeMetric: false)) to "
                     + "±\(f.tolerance(after, includeMetric: false))")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(Theme.Space.row)
        .background(Theme.onTarget.opacity(0.12), in: .rect(cornerRadius: Theme.Radius.card))
        .accessibilityElement(children: .combine)
    }
}

private struct OpeningRow: View {
    let opening: Opening

    var body: some View {
        HStack(spacing: Theme.Space.row) {
            Image(systemName: opening.kind == .door ? "door.left.hand.closed"
                                                    : "window.vertical.closed")
                .foregroundStyle(Theme.measured)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(opening.kind == .door ? "Door" : "Window").font(.subheadline)
                Text(DimensionFormatter.standard.bothCompact(opening.width) + " wide · "
                     + DimensionFormatter.standard.bothCompact(opening.height) + " tall")
                    .font(.caption).dimensionFigures().foregroundStyle(.secondary)
            }
            Spacer()
        }
    }
}
