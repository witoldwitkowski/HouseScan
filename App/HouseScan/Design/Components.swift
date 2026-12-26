import SwiftUI
import HouseScanCore

// MARK: - How sure

/// What to do about a wall. The one question every list and chart of walls answers.
enum WallState: CaseIterable {
    case good, needsReading, houseLimit

    init(_ accuracy: WallAccuracy, target: Double) {
        if accuracy.confidenceInterval95 <= target { self = .good }
        else if accuracy.limitedBy == .construction { self = .houseLimit }
        else { self = .needsReading }
    }

    var colour: Color {
        switch self {
        case .good: Theme.onTarget
        case .needsReading: Theme.needsWork
        case .houseLimit: Theme.building
        }
    }

    /// For a drawing, whose sheet stays light in the dark.
    var drawingColour: Color {
        switch self {
        case .good: Color(red: 0.078, green: 0.525, blue: 0.427)
        case .needsReading: Theme.vellumLaser
        case .houseLimit: Color(red: 0.482, green: 0.310, blue: 0.690)
        }
    }

    /// Never colour alone: the symbol says the same thing.
    var symbol: String {
        switch self {
        case .good: "checkmark.circle.fill"
        case .needsReading: "ruler.fill"
        case .houseLimit: "house.circle.fill"
        }
    }

    var name: String {
        switch self {
        case .good: "On target"
        case .needsReading: "Worth measuring"
        case .houseLimit: "As good as it gets"
        }
    }
}

/// How far out one length could be, against the target.
///
/// `scale` is the length the full width stands for, and the caller passes the same one to
/// every bar on screen. Each bar used to pick its own, so a wall known to three inches could
/// draw the same as one known to one, and the target mark sat somewhere different on each.
struct ToleranceMeter: View {
    let tolerance: Double
    let target: Double
    let scale: Double
    let colour: Color
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            let unit = geo.size.width / max(scale, 1e-6)
            ZStack(alignment: .leading) {
                Capsule().fill(colour.opacity(0.18))
                Capsule().fill(colour)
                    .frame(width: max(min(tolerance * unit, geo.size.width), height))
                Rectangle()
                    .fill(Theme.ink.opacity(0.7))
                    .frame(width: 1.5, height: height + 8)
                    .offset(x: target * unit - 0.75)
            }
        }
        .frame(height: height)
        .padding(.vertical, 4)
        .accessibilityHidden(true)
    }
}

/// Every wall in the house, split by what to do about it.
struct WallStateBar: View {
    let counts: [(state: WallState, count: Int)]

    private var total: Int { max(counts.reduce(0) { $0 + $1.count }, 1) }
    private var shown: [(state: WallState, count: Int)] { counts.filter { $0.count > 0 } }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.row) {
            GeometryReader { geo in
                let gaps = CGFloat(max(shown.count - 1, 0)) * 2
                HStack(spacing: 2) {
                    ForEach(shown, id: \.state) { item in
                        RoundedRectangle(cornerRadius: 4)
                            .fill(item.state.colour)
                            .frame(width: (geo.size.width - gaps)
                                   * CGFloat(item.count) / CGFloat(total))
                    }
                }
            }
            .frame(height: 20)

            VStack(alignment: .leading, spacing: Theme.Space.snug) {
                ForEach(counts, id: \.state) { item in
                    HStack(spacing: Theme.Space.snug) {
                        Image(systemName: item.state.symbol)
                            .foregroundStyle(item.state.colour)
                            .frame(minWidth: 28)
                        Text(item.state.name)
                        Spacer(minLength: Theme.Space.snug)
                        Text("\(item.count)").dimensionFigures().fontWeight(.medium)
                    }
                    .font(Theme.Face.row)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(counts.map { "\($0.count) walls: \($0.state.name)" }
            .joined(separator: ", "))
    }
}

// MARK: - Wall row

/// One wall in a schedule: how long, how sure, and whether to do anything.
struct WallRow: View {
    let accuracy: WallAccuracy
    let target: Double
    let scale: Double
    var showsRoom: Bool = false

    private var state: WallState { WallState(accuracy, target: target) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.row) {
            Image(systemName: state.symbol)
                .foregroundStyle(state.colour)
                .frame(minWidth: 28)
                .accessibilityLabel(state.name)

            VStack(alignment: .leading, spacing: 2) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline) {
                        name.lineLimit(1)
                        Spacer(minLength: Theme.Space.snug)
                        length
                    }
                    VStack(alignment: .leading) { name; length }
                }
                HStack(spacing: Theme.Space.row) {
                    ToleranceMeter(tolerance: accuracy.confidenceInterval95, target: target,
                                   scale: scale, colour: state.colour)
                    // Set in the width of the widest figure, so that every bar in the list has
                    // the same length to be a share of.
                    ZStack(alignment: .trailing) {
                        Text("±8 ⅞″").hidden()
                        Text("±" + DimensionFormatter.standard
                            .tolerance(accuracy.confidenceInterval95, includeMetric: false))
                    }
                    .font(.system(.footnote, weight: .medium))
                    .dimensionFigures()
                    .fixedSize()
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var name: some View {
        // A view of its own, so a wall can be found by its name alone.
        Text(showsRoom ? "\(accuracy.roomName) · \(accuracy.wallLabel)" : accuracy.wallLabel)
            .font(Theme.Face.row)
    }

    private var length: some View {
        Text(DimensionFormatter.standard.feetInches(accuracy.length))
            .font(Theme.Face.figure)
            .dimensionFigures()
    }
}

/// What the mark on every bar means. Shown once, under the first list.
struct ToleranceKey: View {
    let target: Double

    var body: some View {
        Explanation("Shorter bars are better. The line marks your target, "
                    + DimensionFormatter.standard.tolerance(target) + ".")
    }
}

// MARK: - Small pieces

/// A label and a value on one line, aligned down a column.
struct FactRow: View {
    let label: String
    let value: String
    var emphasis: Bool = false
    var colour: Color?

    init(_ label: String, _ value: String, emphasis: Bool = false, colour: Color? = nil) {
        self.label = label
        self.value = value
        self.emphasis = emphasis
        self.colour = colour
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer(minLength: Theme.Space.row)
            Text(value)
                .font(.system(.body, weight: emphasis ? .semibold : .regular))
                .dimensionFigures()
                .foregroundStyle(colour ?? .primary)
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }
}

/// A short status word with its own colour. Used for a wall's limit and a room's state.
struct StatusChip: View {
    let text: String
    let colour: Color
    var filled: Bool = false

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, Theme.Space.snug)
            .padding(.vertical, 3)
            .background(colour.opacity(filled ? 0.9 : 0.14),
                        in: RoundedRectangle(cornerRadius: Theme.Radius.chip))
            .foregroundStyle(filled ? .white : colour)
    }
}

/// A sentence explaining a number, set apart from it.
struct Explanation: View {
    let text: String
    var tone: Tone = .neutral

    enum Tone { case neutral, attention }

    init(_ text: String, tone: Tone = .neutral) {
        self.text = text
        self.tone = tone
    }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(tone == .attention ? Theme.needsWork : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A screen with nothing on it yet, and the one thing to do about that.
struct EmptyState: View {
    let icon: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: Theme.Space.row) {
            Image(systemName: icon)
                .font(.system(.largeTitle, weight: .light))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.glassProminent)
                    .padding(.top, Theme.Space.tight)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Theme.Space.section)
    }
}
