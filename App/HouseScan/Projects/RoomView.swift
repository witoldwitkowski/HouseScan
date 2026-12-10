import SwiftUI
import HouseScanCore

/// One room: its dimensions, its walls, its openings, and what it still needs.
struct RoomView: View {
    @Environment(AppModel.self) private var model
    let room: Room
    let level: Level
    @State private var measuring: HouseScanCore.Measurement?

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
                            PendingMeasurementRow(measurement: measurement)
                                .contentShape(.rect)
                                .padding(.horizontal, Theme.Space.section)
                                .padding(.vertical, Theme.Space.row)
                        }
                        .buttonStyle(.plain)
                        rule()
                    }
                    Explanation("Point your laser at each target and photograph the "
                                + "display. HouseScan reads the number for you.")
                        .padding(.horizontal, Theme.Space.section)
                        .padding(.vertical, Theme.Space.row)
                }

                SectionHead("Walls")
                    .padding(.horizontal, Theme.Space.section)
                ForEach(walls) { wall in
                    NavigationLink(value: wall.wallID) {
                        HStack(spacing: Theme.Space.snug) {
                            WallRow(accuracy: wall, target: model.target)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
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
                    ErrorBudgetKey()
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
            }
            .padding(.bottom, Theme.Space.chapter)
        }
        .background(Theme.paper.ignoresSafeArea())
        .navigationTitle(room.name)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: WallID.self) { id in
            if let wall = model.accuracy(forWall: id) { WallDetailView(accuracy: wall) }
        }
        .sheet(item: $measuring) { measurement in
            MeasureFlowView(measurement: measurement, room: room)
        }
    }

    private var dimensions: some View {
        VStack(alignment: .leading, spacing: Theme.Space.row) {
            HStack(alignment: .top, spacing: Theme.Space.chapter) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Floor area").font(.caption).foregroundStyle(.secondary)
                    Text(String(format: "%.0f sq ft", room.floorAreaSquareMetres * 10.7639))
                        .font(.system(.title3, weight: .medium))
                        .dimensionFigures()
                    Text(String(format: "%.1f m²", room.floorAreaSquareMetres))
                        .font(.caption).dimensionFigures().foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(room.hasCathedralCeiling ? "Ceiling, eave to ridge" : "Ceiling")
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
                Spacer(minLength: 0)
            }

            if room.hasCathedralCeiling {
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

private struct PendingMeasurementRow: View {
    let measurement: HouseScanCore.Measurement

    var body: some View {
        HStack(spacing: Theme.Space.row) {
            Image(systemName: "scope")
                .foregroundStyle(Theme.needsWork)
                .frame(width: 22)
            Text(measurement.instruction)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
            Spacer(minLength: Theme.Space.snug)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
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
