import SwiftUI
import HouseScanCore

/// The app's visual vocabulary.
///
/// Taken from the trade this app belongs to rather than from a general-purpose palette:
/// cyanotype blue for structure that has been measured, the orange of survey markers and
/// tape for the one thing that needs attention, graphite for everything else. The colours
/// carry meaning — a wall is orange because it needs a reading, never because orange looks
/// good there — so they are named for what they mean, not for what they are.
enum Theme {
    // MARK: Colour

    /// Structure the laser has touched. The blue of a cyanotype print.
    static let measured = Color(red: 0.043, green: 0.431, blue: 0.549)
    /// Structure known only from the scan.
    static let scanned = Color(red: 0.42, green: 0.47, blue: 0.53)
    /// Needs a reading. Survey-marker orange, and used for nothing else.
    static let needsWork = Color(red: 0.894, green: 0.341, blue: 0.180)
    /// Inside the accuracy target.
    static let onTarget = Color(red: 0.290, green: 0.486, blue: 0.349)
    /// Limited by the building itself: as good as it will get.
    static let building = Color(red: 0.549, green: 0.435, blue: 0.325)

    /// Paper, for anything that represents a drawing.
    static let vellum = Color(red: 0.969, green: 0.957, blue: 0.925)
    /// Drafting lead.
    static let ink = Color(red: 0.082, green: 0.125, blue: 0.169)

    /// The colour that answers "what is holding this wall back?".
    static func limitColour(_ limit: WallAccuracy.AccuracyLimit) -> Color {
        switch limit {
        case .measurement: needsWork
        case .construction: building
        case .both: scanned
        }
    }

    /// The colour of one contribution to an error budget.
    static func sourceColour(_ source: ErrorBudget.Source) -> Color {
        switch source {
        case .lidar: scanned
        case .laser: measured
        case .construction: building
        case .fit: Color.secondary
        }
    }

    // MARK: Spacing

    /// A four-point grid. Named by role so a change of mind is one edit.
    enum Space {
        static let hairline: CGFloat = 1
        static let tight: CGFloat = 4
        static let snug: CGFloat = 8
        static let row: CGFloat = 12
        static let section: CGFloat = 20
        static let chapter: CGFloat = 32
    }

    enum Radius {
        static let card: CGFloat = 14
        static let chip: CGFloat = 7
        static let bar: CGFloat = 3
    }
}

// MARK: - Dimension type

extension View {
    /// Figures that line up in a column.
    ///
    /// Every dimension in this app sits in a table next to another dimension, and a column
    /// of proportional digits does not scan. This is the single most load-bearing
    /// typographic decision in the app.
    func dimensionFigures() -> some View {
        monospacedDigit()
    }
}

/// A length, shown in both units, with the imperial figure carrying the weight.
///
/// Both units everywhere is a requirement, not a preference, so this is the only way a
/// length is ever drawn. Pairing them vertically rather than on one line keeps the primary
/// figure large enough to read at arm's length while measuring.
struct DimensionLabel: View {
    let metres: Double
    var style: Style = .standard
    var alignment: HorizontalAlignment = .leading

    enum Style {
        /// A dimension in a table.
        case standard
        /// The dimension a screen is about.
        case hero
        /// A supporting figure.
        case compact
    }

    private var formatter: DimensionFormatter { .standard }

    private var imperialFont: Font {
        switch style {
        case .hero: .system(size: 40, weight: .medium)
        case .standard: .system(.body, weight: .medium)
        case .compact: .system(.subheadline, weight: .regular)
        }
    }

    private var metricFont: Font {
        switch style {
        case .hero: .system(.title3)
        case .standard: .system(.caption)
        case .compact: .system(.caption2)
        }
    }

    var body: some View {
        VStack(alignment: alignment, spacing: style == .hero ? 2 : 0) {
            Text(formatter.feetInches(metres))
                .font(imperialFont)
                .dimensionFigures()
                .foregroundStyle(.primary)
            Text(formatter.centimetres(metres))
                .font(metricFont)
                .dimensionFigures()
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(formatter.both(metres))
    }
}

/// A tolerance, written as the drawing would write it.
struct ToleranceLabel: View {
    let metres: Double
    var meetsTarget: Bool = true
    var compact: Bool = false

    var body: some View {
        Text("±" + DimensionFormatter.standard.tolerance(metres, includeMetric: false))
            .font(.system(compact ? .caption : .subheadline, weight: .medium))
            .dimensionFigures()
            .foregroundStyle(meetsTarget ? Color.secondary : Theme.needsWork)
            .accessibilityLabel(
                "plus or minus \(DimensionFormatter.standard.tolerance(metres))"
            )
    }
}
