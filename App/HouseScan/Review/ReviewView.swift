import SwiftUI
import HouseScanCore

/// The optional second opinion, and what it costs.
///
/// Everything else in HouseScan works offline. This screen is the only part that sends
/// anything anywhere, so it says exactly what it would send, what it would cost, and what it
/// has already spent — before it is used, not after.
struct ReviewView: View {
    @Environment(AppModel.self) private var model
    @State private var hasKey = Keychain.hasAPIKey

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    spendSummary
                        .padding(.horizontal, Theme.Space.section)
                        .padding(.bottom, Theme.Space.section)

                    if !hasKey {
                        EmptyState(
                            icon: "key",
                            title: "No API key",
                            message: "Add an OpenRouter key in Settings to have a model "
                                + "check your rooms for missed walls and mislabelled "
                                + "openings. HouseScan works fully without one."
                        )
                        .padding(.horizontal, Theme.Space.section)
                    }

                    if !model.ledger.entries.isEmpty {
                        SectionHead("What has been spent")
                            .padding(.horizontal, Theme.Space.section)
                        ForEach(model.ledger.entries.reversed()) { entry in
                            LedgerRow(entry: entry)
                                .padding(.horizontal, Theme.Space.section)
                                .padding(.vertical, Theme.Space.row)
                            rule()
                        }
                    }

                    SectionHead("Checks that run on this device")
                        .padding(.horizontal, Theme.Space.section)
                    ForEach(Array(localChecks.enumerated()), id: \.element.title) { i, check in
                        VStack(alignment: .leading, spacing: Theme.Space.tight) {
                            HStack(spacing: Theme.Space.snug) {
                                Image(systemName: check.passed
                                      ? "checkmark.circle.fill"
                                      : "exclamationmark.circle.fill")
                                    .foregroundStyle(check.passed ? Theme.onTarget
                                                                  : Theme.needsWork)
                                Text(check.title).font(Theme.Face.row)
                                Spacer(minLength: 0)
                            }
                            Explanation(check.detail)
                        }
                        .padding(.horizontal, Theme.Space.section)
                        .padding(.vertical, Theme.Space.row)
                        if i < localChecks.count - 1 { rule() }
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

    private var spendSummary: some View {
        VStack(alignment: .leading, spacing: Theme.Space.snug) {
            HStack(alignment: .lastTextBaseline, spacing: Theme.Space.snug) {
                Text(String(format: "$%.4f", model.ledger.totalUSD))
                    .font(.system(size: 34, weight: .medium))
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
                "Every level’s adjustment settled",
                unconverged.isEmpty
                    ? "All \(model.reports.count) levels converged."
                    : "\(unconverged.count) did not. Their dimensions are provisional.",
                unconverged.isEmpty
            ),
            (
                "Readings agree with each other",
                model.conflicts.isEmpty
                    ? "No reading contradicts another or the scan."
                    : "\(model.conflicts.count) need a second look — see Accuracy.",
                model.conflicts.isEmpty
            ),
            (
                "Stairs match the floors they join",
                stairWarnings.isEmpty
                    ? "Riser counts are consistent with the gap between levels."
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
