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
    /// Lighter in the dark, where the printed blue is too dim to read as a button.
    static let measured = adaptive(
        light: (0.043, 0.431, 0.549), dark: (0.161, 0.561, 0.702)
    )
    /// The same blue on a drawing, which is always on the light sheet below.
    static let vellumMeasured = Color(red: 0.043, green: 0.431, blue: 0.549)
    /// Needs a reading. Survey-marker orange, and used for nothing else.
    static let needsWork = adaptive(
        light: (0.851, 0.325, 0.118), dark: (0.894, 0.341, 0.180)
    )
    /// Inside the accuracy target.
    static let onTarget = adaptive(
        light: (0.078, 0.525, 0.427), dark: (0.184, 0.639, 0.525)
    )
    /// Limited by the building itself: as good as it will get.
    ///
    /// Violet, where it used to be brown. These three sit side by side in every chart, and
    /// brown and orange are the same colour to a red-green colour-blind reader. This set was
    /// checked by calculation in both appearances, every pair against every other.
    static let building = adaptive(
        light: (0.482, 0.310, 0.690), dark: (0.604, 0.420, 0.816)
    )

    // MARK: Ground
    //
    // This app is a field book, not a settings screen, so it is set on paper rather than
    // on the system's blue-grey. Two papers: a near-neutral stock for the book itself, and
    // the warmer trace paper only where something is actually a drawing. Keeping them
    // apart stops the whole app sliding into sepia, and means the drawings read as
    // drawings — a different surface, laid on the page.

    /// The book. Warm enough not to read as screen white, neutral enough not to read as
    /// a period pastiche. In the dark it becomes the drafting table rather than the sheet.
    static let paper = adaptive(
        light: (0.969, 0.965, 0.957), dark: (0.086, 0.086, 0.082)
    )
    /// A sheet laid on the book: a raised surface, used sparingly.
    static let sheet = adaptive(
        light: (0.992, 0.990, 0.984), dark: (0.137, 0.137, 0.129)
    )
    /// Trace paper. Drawings only, and the one colour here that does **not** follow the
    /// system appearance: a plan is printed in black ink, so a dark sheet makes its walls
    /// vanish into the background. A drawing does not invert at night any more than a
    /// photograph does — in the dark it simply reads as a sheet laid on the table.
    static let vellum = Color(red: 0.969, green: 0.957, blue: 0.925)
    /// The laser, on a drawing.
    static let vellumLaser = Color(red: 0.851, green: 0.325, blue: 0.118)
    /// Lettering on a drawing, which is always on the light sheet above.
    static let vellumInk = Color(red: 0.247, green: 0.231, blue: 0.204)
    /// Drafting lead.
    static let ink = adaptive(
        light: (0.082, 0.125, 0.169), dark: (0.898, 0.894, 0.878)
    )

    /// Between entries.
    static let rule = ink.opacity(0.13)
    /// Under a section head. A drawing carries hierarchy in line weight, not in boxes.
    static let ruleStrong = ink.opacity(0.30)

    private static func adaptive(
        light: (Double, Double, Double), dark: (Double, Double, Double)
    ) -> Color {
        Color(UIColor { trait in
            let c = trait.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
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

    /// Line weights, in points, as a drawing would letter them.
    enum Weight {
        static let hairline: CGFloat = 0.5
        static let rule: CGFloat = 1
        static let heavy: CGFloat = 1.75
    }

    // MARK: Type
    //
    // One family. Technical lettering is a sans — ISO 3098 is a sans, and so is every
    // title block ever drawn — so a serif display face would be wrong here, however
    // handsome. The scale does the work instead.
    //
    // Every face is a system text style, so all of it follows the reader's text size. These
    // were fixed point sizes once: with large text on, half of each screen grew and the
    // other half stayed put.

    enum Face {
        /// The figure a screen is about. An instrument readout.
        static let readout = Font.system(.largeTitle, weight: .medium)
        /// A screen's name.
        static let title = Font.system(.title, weight: .semibold)
        /// A section's name. Sentence case: a drawing letters its notes, it does not shout.
        static let section = Font.system(.subheadline, weight: .semibold)
        /// An entry in the book.
        static let row = Font.system(.callout)
        /// A figure in a column.
        static let figure = Font.system(.callout, weight: .medium)
        /// A note under an entry.
        static let note = Font.system(.footnote)
        /// The smallest thing that still has to be read.
        static let caption = Font.system(.caption)
    }
}

// MARK: - The book

extension View {
    /// Sets a screen on paper, and takes the system's grey away.
    func fieldBook() -> some View {
        scrollContentBackground(.hidden)
            .background(Theme.paper.ignoresSafeArea())
    }

    /// An entry in the book: full width, ruled off from the next, never boxed.
    func bookRow(inset: CGFloat = Theme.Space.section) -> some View {
        // Painted rather than cleared: a cleared row still shows the list's own surface
        // through it, which is white, and the whole point here is that it is paper.
        listRowBackground(Theme.paper)
            .listRowSeparatorTint(Theme.rule)
            .listRowInsets(.init(top: Theme.Space.row, leading: inset,
                                 bottom: Theme.Space.row, trailing: inset))
    }
}

/// A section's name, with the heavier rule a drawing puts under a heading.
struct SectionHead: View {
    let text: String
    var trailing: String?

    init(_ text: String, trailing: String? = nil) {
        self.text = text
        self.trailing = trailing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.tight + 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(text)
                    .font(Theme.Face.section)
                    .foregroundStyle(.primary)
                if let trailing {
                    Spacer(minLength: Theme.Space.row)
                    Text(trailing)
                        .font(Theme.Face.caption)
                        .dimensionFigures()
                        .foregroundStyle(.secondary)
                }
            }
            Rectangle()
                .fill(Theme.ruleStrong)
                .frame(height: Theme.Weight.rule)
        }
        .textCase(nil)
        .padding(.top, Theme.Space.chapter)
        .padding(.bottom, Theme.Space.tight)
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
        case .hero: .system(.largeTitle, weight: .medium)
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
    /// What is holding this dimension back, when anything is.
    ///
    /// Orange is the app's word for "go and do something about this", so a figure that
    /// misses the target only earns it when measuring would actually help. A wall the
    /// building itself limits is lettered in the building's own colour instead.
    var limit: WallAccuracy.AccuracyLimit?

    private var colour: Color {
        if meetsTarget { return .secondary }
        // Coloured by whether anything can be done, not by the three-way breakdown: a
        // wall the phone and the building limit together is still a wall worth measuring,
        // and lettering it slate would read as "no action" when the opposite is true. The
        // hairline beside the row keeps the full distinction.
        guard let limit else { return Theme.needsWork }
        return limit == .construction ? Theme.building : Theme.needsWork
    }

    var body: some View {
        Text("±" + DimensionFormatter.standard.tolerance(metres, includeMetric: false))
            .font(.system(compact ? .caption : .subheadline, weight: .medium))
            .dimensionFigures()
            .foregroundStyle(colour)
            .accessibilityLabel(
                "plus or minus \(DimensionFormatter.standard.tolerance(metres))"
            )
    }
}
