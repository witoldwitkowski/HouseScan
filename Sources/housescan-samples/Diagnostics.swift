import Foundation
import HouseScanCore

/// Prints the per-wall error budget for the fixture house. Development aid, not shipped UI.
enum AccuracyDiagnostics {
    static func run() {
        let truth = FixtureBuilder.project(.truth)
        let project = FixtureMeasurements.addMeasurements(
            to: FixtureBuilder.project(.captured), truth: truth
        )
        let solver = CorrectionSolver()
        let f = DimensionFormatter.standard
        var rows: [(name: String, length: Double, budget: ErrorBudget, limit: String)] = []
        for level in project.levels {
            let (_, report) = solver.correct(level: level, links: project.links)
            for a in report.accuracy {
                rows.append((("\(a.roomName) — \(a.wallLabel)"), a.length, a.budget,
                             a.limitedBy.rawValue))
            }
        }
        rows.sort { $0.budget.confidenceInterval95 > $1.budget.confidenceInterval95 }
        print("wall                              length    lidar  laser   bldg    fit     95%   limited by")
        func line(_ r: (name: String, length: Double, budget: ErrorBudget, limit: String)) {
            let name = r.name.padding(toLength: 33, withPad: " ", startingAt: 0)
            print("\(name) \(f.feetInches(r.length).padding(toLength: 8, withPad: " ", startingAt: 0))"
                + String(format: " %6.1f %6.1f %6.1f %6.1f", r.budget.lidar * 1000,
                         r.budget.laser * 1000, r.budget.construction * 1000, r.budget.fit * 1000)
                + "  ±\(f.tolerance(r.budget.confidenceInterval95, includeMetric: false))  \(r.limit)")
        }
        for r in rows.prefix(6) { line(r) }
        print("  ...")
        for r in rows.suffix(3) { line(r) }
        let over = rows.filter { $0.budget.confidenceInterval95 > Length.fromInches(1) }
        print("\nover one inch: \(over.count) of \(rows.count)")
        print("longest wall: \(f.feetInches(rows.map(\.length).max() ?? 0))")
    }
}
