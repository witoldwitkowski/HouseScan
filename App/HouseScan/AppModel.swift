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
    /// Goes up with every solution, so that a picture knows when it is out of date.
    private(set) var solution = 0
    private(set) var lastSolveFailed: String?

    /// Why the last save did not happen. Shown until one succeeds: a survey that looks
    /// saved and is not is the worst thing this app could do to someone.
    private(set) var saveFailure: String?
    /// A captured room is waiting on disk to be named.
    private(set) var hasDraft = false
    /// The scanner is up, so nothing else may present over it.
    var isScanning = false
    /// The tour is up, in place of everything else.
    var isShowingTour = LaunchOptions.current.tour
        || (!LaunchOptions.current.suppressesGuides
            && !UserDefaults.standard.bool(forKey: Seen.tour))

    var store: DocumentStore

    /// Counts edits, so a solve can tell that what it solved is no longer what is open.
    private var revision = 0
    private var solving: Task<Void, Never>?

    init(project: Project, store: DocumentStore = DocumentStore()) {
        var project = project
        project.refreshWallNames()
        self.project = project
        self.store = store
        planReadings()
        refreshDraft()
    }

    /// Rooms scanned before readings were planned on the device have none; give them some.
    private func planReadings() {
        guard !project.isSample else { return }
        project.planMissingMeasurements()
    }

    func refreshDraft() { hasDraft = !project.isSample && store.hasDraft(in: project) }

    func discardDraft() {
        try? store.discardDraft(in: project)
        refreshDraft()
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

    /// What the full width of a tolerance bar stands for. One figure for the whole house, so
    /// that any two bars anywhere in the app can be compared by eye.
    var toleranceScale: Double { max(worstTolerance ?? 0, target * 1.6) }

    /// How many walls are in each state, in the order they are always listed.
    var wallStates: [(state: WallState, count: Int)] {
        let states = accuracy.map { WallState($0, target: target) }
        return WallState.allCases.map { state in (state, states.count { $0 == state }) }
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
        project.refreshWallNames()
        revision += 1
        planReadings()
        refreshDraft()
        saveFailure = nil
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
        await open(house)
        save()
        return house
    }

    /// Renames the open house, moving its package with it.
    func rename(to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != project.name else { return }
        let old = project.name
        project.name = store.availableName(
            basedOn: trimmed, excluding: store.packageURL(for: project))
        project.modifiedAt = Date()
        revision += 1
        save()
        // The folder could not follow, so the name goes back: the two must agree or every
        // photograph in the package becomes unreachable.
        if saveFailure != nil { project.name = old }
        Task { await solve() }
    }

    /// Deletes a house. When it is the open one, the next most recent opens in its place,
    /// or the sample when there is nothing left.
    func delete(_ package: URL) async throws {
        let wasOpen = store.packageURL(for: project).lastPathComponent
            == package.lastPathComponent
        try store.delete(package)
        guard wasOpen, !project.isSample else { return }
        let next = store.existingPackages().lazy.compactMap { try? self.store.load(from: $0) }.first
        await open(next ?? Self.sampleHouse())
    }

    /// The demonstration house.
    static func sampleHouse() -> Project {
        var project = FixtureMeasurements.addMeasurements(
            to: FixtureBuilder.project(.captured),
            truth: FixtureBuilder.project(.truth)
        )
        project.name = "Sample House"
        // Marked, so the interface can say so and so it is never written to disk.
        project.isSample = true
        return project
    }

    // MARK: Mutation

    func update(_ change: (inout Project) -> Void) {
        change(&project)
        project.modifiedAt = Date()
        revision += 1
        // Now, not when the solve finishes: a solve can take a second, and the app can be
        // killed in it.
        save()
        Task { await solve() }
    }

    func updateSettings(_ change: (inout ProjectSettings) -> Void) {
        update { change(&$0.settings) }
    }

    /// Writes the open house. The demonstration house is never written: it would become the
    /// newest project, and every later launch would open a fixture as if it were real.
    func save() {
        guard !project.isSample else { return }
        do {
            try store.save(project)
            saveFailure = nil
        } catch {
            saveFailure = error.localizedDescription
        }
    }

    /// Takes a reading back, leaving the task to be done again.
    func clearReading(_ id: MeasurementID, inRoom roomID: RoomID) {
        update { project in
            project.editRoom(roomID) { room in
                guard let i = room.measurements.firstIndex(where: { $0.id == id }) else { return }
                let old = room.measurements[i]
                room.measurements[i] = HouseScanCore.Measurement(
                    id: old.id, target: old.target, instruction: old.instruction,
                    createdBy: old.createdBy, priority: old.priority
                )
            }
        }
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

    /// Runs the adjustment for every level, and returns once it matches the open project.
    ///
    /// Off the main actor because a house with three levels takes long enough to drop
    /// frames, and the result is swapped in whole so the UI never shows a half-solved house.
    ///
    /// An edit made while a solve is running makes that solve stale, so it is thrown away
    /// and run again. It used to be the *edit* that was ignored — and opening another house
    /// mid-solve put the first house's rooms under the second one's name.
    func solve() async {
        if solving == nil {
            isSolving = true
            solving = Task {
                while !(await solveOnce()) {}
                isSolving = false
                solving = nil
            }
        }
        await solving?.value
    }

    /// Returns false when the project changed underneath.
    private func solveOnce() async -> Bool {
        let started = revision
        let snapshot = project
        let weights = MeasurementErrorAnalysis(construction: snapshot.settings.construction)
            .solverWeights()

        let outcome = await Task.detached(priority: .userInitiated) { () -> SolveOutcome in
            let solver = CorrectionSolver(weights: weights)
            var levels: [Level] = []
            var reports: [CorrectionReport] = []
            let house = snapshot.aligned()
            for level in house.levels {
                let (solved, report) = solver.correct(level: level, links: house.links)
                levels.append(solved)
                reports.append(report)
            }
            var out = house
            out.levels = levels
            return SolveOutcome(project: out, reports: reports)
        }.value

        guard started == revision else { return false }
        corrected = outcome.project
        solution += 1
        reports = outcome.reports
        lastSolveFailed = nil
        return true
    }

    private struct SolveOutcome: Sendable {
        let project: Project
        let reports: [CorrectionReport]
    }
}
