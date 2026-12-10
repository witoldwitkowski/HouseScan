import SwiftUI
import HouseScanCore

// MARK: - Error budget bar

/// Where a dimension's doubt comes from, drawn as one bar.
///
/// The app's one bold element, and the thing no tape measure or scanning app will tell you.
/// Each segment's **width is proportional to its share of the variance**, not of the
/// standard deviation, because that is how independent errors actually combine: a source
/// contributing twice the sigma contributes four times the doubt, and a bar drawn on sigma
/// would badly understate the dominant one.
///
/// The tick marks the accuracy target, so whether the bar clears it is a glance, not a
/// calculation.
struct ErrorBudgetBar: View {
    let budget: ErrorBudget
    var target: Double = Length.fromInches(1)
    var height: CGFloat = 10
    var showsTarget: Bool = true

    private var segments: [(source: ErrorBudget.Source, variance: Double)] {
        [
            (.lidar, budget.lidar * budget.lidar),
            (.laser, budget.laser * budget.laser),
            (.construction, budget.construction * budget.construction),
            (.fit, budget.fit * budget.fit),
        ].filter { $0.variance > 0 }
    }

    private var totalVariance: Double {
        max(segments.reduce(0) { $0 + $1.variance }, 1e-12)
    }

    /// The bar is scaled so the target sits at a fixed fraction of the width. A wall inside
    /// target fills less than that; a wall outside overflows past the tick. The scale is
    /// shared across every bar on screen, so two walls can be compared by eye.
    private var fullScale: Double { max(target * 1.6, budget.confidenceInterval95 * 1.05) }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let used = width * min(budget.confidenceInterval95 / fullScale, 1)

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: Theme.Radius.bar)
                    .fill(Color.primary.opacity(0.07))

                HStack(spacing: 1) {
                    ForEach(segments, id: \.source) { segment in
                        Theme.sourceColour(segment.source)
                            .frame(width: max(used * (segment.variance / totalVariance) - 1, 0))
                    }
                }
                .frame(width: used, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.bar))

                if showsTarget, fullScale > 0 {
                    Rectangle()
                        .fill(Color.primary.opacity(0.45))
                        .frame(width: 1.5, height: height + 6)
                        .offset(x: width * min(target / fullScale, 1))
                }
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel(accessibilityDescription)
    }

    private var accessibilityDescription: String {
        let f = DimensionFormatter.standard
        let within = budget.confidenceInterval95 <= target
        return "Known to plus or minus \(f.tolerance(budget.confidenceInterval95)), "
            + (within ? "inside" : "outside")
            + " the target. Mostly limited by \(budget.dominant.displayName)."
    }
}

/// The key to the bar above. Shown once per screen, never beside every bar.
struct ErrorBudgetKey: View {
    var sources: [ErrorBudget.Source] = ErrorBudget.Source.allCases.filter { $0 != .fit }

    var body: some View {
        HStack(spacing: Theme.Space.row) {
            ForEach(sources, id: \.self) { source in
                HStack(spacing: Theme.Space.tight + 1) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Theme.sourceColour(source))
                        .frame(width: 10, height: 10)
                    Text(source.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Wall row

/// One wall in a schedule.
///
/// The hairline down the left is coloured by what limits the wall. It is the fastest way to
/// read a long list: orange means go and measure it, brown means the house is the limit and
/// measuring is wasted effort.
struct WallRow: View {
    let accuracy: WallAccuracy
    var target: Double = Length.fromInches(1)
    var showsRoom: Bool = false

    private var meetsTarget: Bool { accuracy.confidenceInterval95 <= target }

    var body: some View {
        HStack(spacing: Theme.Space.row) {
            Rectangle()
                .fill(Theme.limitColour(accuracy.limitedBy))
                .frame(width: 3)
                .clipShape(Capsule())

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(showsRoom ? "\(accuracy.roomName) · \(accuracy.wallLabel)"
                                   : accuracy.wallLabel)
                        .font(Theme.Face.row)
                    Spacer(minLength: Theme.Space.snug)
                    Text(DimensionFormatter.standard.feetInches(accuracy.length))
                        .font(Theme.Face.figure)
                        .dimensionFigures()
                }
                HStack(alignment: .center, spacing: Theme.Space.snug) {
                    ErrorBudgetBar(budget: accuracy.budget, target: target, height: 7)
                        .frame(maxWidth: 120)
                    ToleranceLabel(
                        metres: accuracy.confidenceInterval95,
                        meetsTarget: meetsTarget, compact: true,
                        limit: accuracy.limitedBy
                    )
                    Spacer(minLength: 0)
                    Text(DimensionFormatter.standard.centimetres(accuracy.length))
                        .font(.caption2)
                        .dimensionFigures()
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, Theme.Space.tight)
        .accessibilityElement(children: .combine)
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
                .font(.system(size: 38, weight: .light))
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
