import SwiftUI
import HouseScanCore

/// Whether the house hangs together.
///
/// The checks come first, because they are what the tab is for. It used to open on "$0.0000"
/// and "No API key", which is the least important thing in the app; that is now a footnote.
struct ReviewView: View {
    @Environment(AppModel.self) private var model
    @State private var hasKey = Keychain.hasAPIKey

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    verdict
                        .padding(.horizontal, Theme.Space.section)
                        .padding(.vertical, Theme.Space.row)

                    SectionHead("Checks").padding(.horizontal, Theme.Space.section)
                    ForEach(Array(localChecks.enumerated()), id: \.element.title) { i, check in
                        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.row) {
                            Image(systemName: check.passed ? "checkmark.circle.fill"
                                                           : "exclamationmark.circle.fill")
                                .foregroundStyle(check.passed ? Theme.onTarget : Theme.needsWork)
                                .accessibilityLabel(check.passed ? "Passed" : "Needs a look")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(check.title).font(Theme.Face.row)
                                Explanation(check.detail)
                            }
                            Spacer(minLength: 0)
                        }
                        .accessibilityElement(children: .combine)
                        .padding(.horizontal, Theme.Space.section)
                        .padding(.vertical, Theme.Space.row)
                        if i < localChecks.count - 1 { rule() }
                    }

                    SectionHead("Automatic room names").padding(.horizontal, Theme.Space.section)
                    VStack(alignment: .leading, spacing: Theme.Space.snug) {
                        Explanation(
                            hasKey
                            ? "Set up. Turn it on or off in Settings, under Photographs."
                            : "Optional. With an OpenRouter key in Settings, HouseScan can "
                              + "suggest a name for each room from its photographs."
                        )
                        if model.ledger.totalUSD > 0 { spendSummary }
                    }
                    .padding(.horizontal, Theme.Space.section)
                    .padding(.vertical, Theme.Space.row)

                    if !model.ledger.entries.isEmpty {
                        ForEach(model.ledger.entries.reversed()) { entry in
                            LedgerRow(entry: entry)
                                .padding(.horizontal, Theme.Space.section)
                                .padding(.vertical, Theme.Space.row)
                            rule()
                        }
                    }
                }
                .padding(.bottom, Theme.Space.chapter)
            }
            .background(Theme.paper.ignoresSafeArea())
            .navigationTitle("Review")
            .navigationBarTitleDisplayMode(.inline)
            .task { hasKey = Keychain.hasAPIKey }
        }
    }

    private func rule() -> some View {
        Rectangle()
            .fill(Theme.rule)
            .frame(height: Theme.Weight.rule)
            .padding(.horizontal, Theme.Space.section)
    }

    private var verdict: some View {
        let failing = localChecks.filter { !$0.passed }.count
        return VStack(alignment: .leading, spacing: Theme.Space.snug) {
            Text(model.display.allRooms.isEmpty ? "Nothing to check yet"
                 : failing == 0 ? "Everything fits together"
                 : "\(failing) thing\(failing == 1 ? "" : "s") to look at")
                .font(Theme.Face.title)
                .accessibilityAddTraits(.isHeader)
            Explanation("HouseScan checks your house as you add to it, on this device.")
        }
    }

    private var spendSummary: some View {
        VStack(alignment: .leading, spacing: Theme.Space.snug) {
            HStack(alignment: .lastTextBaseline, spacing: Theme.Space.snug) {
                Text(String(format: "$%.4f", model.ledger.totalUSD))
                    .font(.title2.weight(.medium))
                    .dimensionFigures()
                Text("spent so far").font(.subheadline).foregroundStyle(.secondary)
            }
            if let budget = model.settings.budgetUSD {
                ProgressView(value: min(model.ledger.totalUSD / budget, 1))
                    .tint(model.ledger.totalUSD > budget * 0.8
                          ? Theme.needsWork : Theme.measured)
                Explanation(String(format: "Cap is $%.2f. HouseScan stops before it.",
                                   budget))
            }
            if model.ledger.containsEstimates {
                Explanation("Some figures are estimates: the provider did not return an "
                            + "exact cost for every call.")
            }
        }
        .padding(.vertical, Theme.Space.tight)
    }

    /// Everything the app can check without sending anything anywhere.
    private var localChecks: [(title: String, detail: String, passed: Bool)] {
        let stairWarnings = model.display.stairConsistencyWarnings()
        let unconverged = model.reports.filter { !$0.converged }
        return [
            (
                "Rooms and readings fit together",
                unconverged.isEmpty
                    ? "Every level makes one consistent plan."
                    : "\(unconverged.count) level\(unconverged.count == 1 ? " does" : "s do") not "
                      + "yet. Treat the dimensions there as a guide.",
                unconverged.isEmpty
            ),
            (
                "Readings agree with each other",
                model.conflicts.isEmpty
                    ? "No reading contradicts another or the scan."
                    : "\(model.conflicts.count) need\(model.conflicts.count == 1 ? "s" : "") a "
                      + "second look. See Accuracy.",
                model.conflicts.isEmpty
            ),
            (
                "Stairs match the floors they join",
                stairWarnings.isEmpty
                    ? "The number of steps suits the height between levels."
                    : stairWarnings.joined(separator: " "),
                stairWarnings.isEmpty
            ),
        ]
    }
}

private struct LedgerRow: View {
    let entry: CostLedgerEntry

    var body: some View {
        HStack(spacing: Theme.Space.row) {
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.task.displayName).font(.subheadline)
                Text(entry.modelID).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text(String(format: "$%.5f", entry.costUSD))
                    .font(.subheadline).dimensionFigures()
                Text("\(entry.promptTokens + entry.completionTokens) tokens")
                    .font(.caption2).dimensionFigures().foregroundStyle(.secondary)
            }
        }
    }
}
