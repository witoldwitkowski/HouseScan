import SwiftUI
import HouseScanCore

/// One room: its dimensions, its walls, its openings, and what it still needs.
struct RoomView: View {
    @Environment(AppModel.self) private var model
    let room: Room
    let level: Level
    @State private var measuring: HouseScanCore.Measurement?

    private var walls: [WallAccuracy] { model.accuracy(forRoom: room) }
    private var outstanding: [HouseScanCore.Measurement] {
        room.measurements.filter { $0.status == .pending }.sorted { $0.priority > $1.priority }
    }

    var body: some View {
        List {
            Section { dimensions }

            if !outstanding.isEmpty {
                Section {
                    ForEach(outstanding) { measurement in
                        Button { measuring = measurement } label: {
                            PendingMeasurementRow(measurement: measurement)
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Still to measure")
                } footer: {
                    Explanation("Point your laser at each target and photograph the "
                                + "display. HouseScan reads the number for you.")
                }
            }

            Section {
                ForEach(walls) { wall in
                    NavigationLink(value: wall.wallID) {
                        WallRow(accuracy: wall, target: model.target)
                    }
                }
            } header: {
                Text("Walls")
            } footer: {
                if !walls.isEmpty { ErrorBudgetKey().padding(.top, Theme.Space.snug) }
            }

            if !room.openings.isEmpty {
                Section("Doors and windows") {
                    ForEach(room.openings) { OpeningRow(opening: $0) }
                }
            }

            if !room.furniture.isEmpty {
                Section("Furniture") {
                    ForEach(room.furniture) { item in
                        HStack {
                            Text(item.category.capitalized)
                            Spacer()
                            Text(DimensionFormatter.standard
                                .bothCompact(item.dimensions.x) + " wide")
                                .font(.caption)
                                .dimensionFigures()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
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
