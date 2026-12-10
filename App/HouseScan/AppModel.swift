import Foundation
import Observation
import HouseScanCore

/// The app's root state: the project, the adjustment, and what the adjustment concluded.
///
/// The solve is the expensive part and runs off the main actor. Everything the screens read
/// is kept here so no view ever does arithmetic in its body.
@MainActor
@Observable
final class AppModel {
    private(set) var project: Project
    /// The project with every reading applied. Nil until the first solve finishes.
    private(set) var corrected: Project?
    private(set) var reports: [CorrectionReport] = []
    private(set) var isSolving = false
    private(set) var lastSolveFailed: String?

    var store: DocumentStore

    init(project: Project, store: DocumentStore = DocumentStore()) {
        self.project = project
        self.store = store
    }

    // MARK: Derived

    var settings: ProjectSettings { project.settings }
    var target: Double { project.settings.accuracyTarget }
    /// The project the screens should display: corrected where available, raw before the
    /// first solve, so a freshly scanned room appears immediately rather than after a wait.
    var display: Project { corrected ?? project }

    var ledger: CostLedger { project.ledger }
    var accuracy: [WallAccuracy] { reports.flatMap(\.accuracy) }
    var conflicts: [MeasurementConflict] { reports.flatMap(\.conflicts) }

    /// Walls that are not yet good enough *and* that measuring would actually improve.
    ///
    /// A wall the building limits is excluded however wide it is: sending someone back to
    /// re-measure a wall that simply bows is the one thing this app must never do.
    var needingReadings: [WallAccuracy] {
        accuracy
            .filter { $0.confidenceInterval95 > target && $0.limitedBy != .construction }
            .sorted { $0.confidenceInterval95 > $1.confidenceInterval95 }
    }

    /// Walls outside the target that no further measuring can help.
    var limitedByBuilding: [WallAccuracy] {
        accuracy
            .filter { $0.confidenceInterval95 > target && $0.limitedBy == .construction }
            .sorted { $0.confidenceInterval95 > $1.confidenceInterval95 }
    }

    var worstTolerance: Double? { accuracy.map(\.confidenceInterval95).max() }

    var meetsTarget: Bool { needingReadings.isEmpty && limitedByBuilding.isEmpty }

    func report(for level: Level) -> CorrectionReport? {
        reports.first { $0.levelID == level.id }
    }

    func accuracy(forRoom room: Room) -> [WallAccuracy] {
        accuracy.filter { $0.roomID == room.id }
    }

    func accuracy(forWall wall: WallID) -> WallAccuracy? {
        accuracy.first { $0.wallID == wall }
    }

    // MARK: Houses

    /// Switches to another house, discarding the previous solve.
    func open(_ house: Project) async {
        project = house
        corrected = nil
        reports = []
        lastSolveFailed = nil
        await solve()
    }

    /// Starts an empty house and opens it.
    ///
    /// Saved straight away, before it holds anything, so it appears in the index and
    /// survives the app being killed between starting a survey and finishing the first room.
    @discardableResult
    func newHouse(named name: String) async -> Project {
        var house = Project(name: store.availableName(basedOn: name))
        // Carry the meter settings across: the reference edge is a property of the user's
        // laser measure, not of the house, and asking again for every house would be rude.
        house.settings = project.settings
        house.referenceEdgeConfirmed = project.referenceEdgeConfirmed
        try? store.save(house)
        await open(house)
        return house
    }

    /// Renames the open house, moving its package with it.
    func rename(to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != project.name else { return }
        project.name = store.availableName(basedOn: trimmed)
        project.modifiedAt = Date()
        if !project.isSample { try? store.save(project) }
    }

    /// Deletes a house. Returns false when it is the one currently open.
    @discardableResult
    func delete(_ package: URL) -> Bool {
        guard store.existingPackage(for: project) != package else { return false }
        try? store.delete(package)
        return true
    }

    // MARK: Mutation

    func update(_ change: (inout Project) -> Void) {
        change(&project)
        Task { await solve() }
    }

    func updateSettings(_ change: (inout ProjectSettings) -> Void) {
        change(&project.settings)
        Task { await solve() }
    }

    func record(_ measurement: HouseScanCore.Measurement, inRoom roomID: RoomID) {
        update { project in
            for l in project.levels.indices {
                for r in project.levels[l].rooms.indices
                where project.levels[l].rooms[r].id == roomID {
                    if let existing = project.levels[l].rooms[r].measurements
                        .firstIndex(where: { $0.id == measurement.id }) {
                        project.levels[l].rooms[r].measurements[existing] = measurement
                    } else {
                        project.levels[l].rooms[r].measurements.append(measurement)
                    }
                }
            }
        }
    }

    // MARK: Solving

    /// Runs the adjustment for every level.
    ///
    /// Off the main actor because a house with three levels takes long enough to drop
    /// frames, and the result is swapped in whole so the UI never shows a half-solved house.
    func solve() async {
        guard !isSolving else { return }
        isSolving = true
        defer { isSolving = false }

        let snapshot = project
        let weights = MeasurementErrorAnalysis(construction: snapshot.settings.construction)
            .solverWeights()

        let outcome = await Task.detached(priority: .userInitiated) { () -> SolveOutcome in
            let solver = CorrectionSolver(weights: weights)
            var levels: [Level] = []
            var reports: [CorrectionReport] = []
            for level in snapshot.levels {
                let (solved, report) = solver.correct(level: level, links: snapshot.links)
                levels.append(solved)
                reports.append(report)
            }
            var out = snapshot
            out.levels = levels
            return SolveOutcome(project: out, reports: reports)
        }.value

        corrected = outcome.project
        reports = outcome.reports
        lastSolveFailed = nil
        // The demonstration house is never written to disk. Saving it would put a fixture
        // in the user's iCloud Drive alongside real surveys and, worse, make it the newest
        // project — so every later launch would open a fake house as if it were theirs.
        if !project.isSample { try? store.save(project) }
    }

    private struct SolveOutcome: Sendable {
        let project: Project
        let reports: [CorrectionReport]
    }
}
