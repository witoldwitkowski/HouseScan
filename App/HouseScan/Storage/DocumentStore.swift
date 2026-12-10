import Foundation
import HouseScanCore

/// Where a project lives on disk.
///
/// One folder per project inside the app's iCloud Drive container, so the whole survey —
/// model, photos and raw captures — moves together and can be opened in Files. Falls back to
/// the local Documents directory when iCloud is unavailable, because a survey half-recorded
/// is worse than one recorded locally: the app must never refuse to save.
struct DocumentStore: Sendable {
    /// The package's extension. A folder, not a single file, because the raw captures are
    /// large and must stay individually readable.
    static let packageExtension = "housescan"
    private static let containerID = "iCloud.com.housescan.HouseScan"

    var root: URL

    init(root: URL? = nil) {
        if let root {
            self.root = root
        } else if let cloud = FileManager.default
            .url(forUbiquityContainerIdentifier: Self.containerID)?
            .appendingPathComponent("Documents", isDirectory: true) {
            self.root = cloud
        } else {
            self.root = URL.documentsDirectory
        }
    }

    /// True when projects are going to iCloud Drive rather than staying on the device.
    var isUsingCloud: Bool {
        FileManager.default.url(forUbiquityContainerIdentifier: Self.containerID) != nil
    }

    func packageURL(for project: Project) -> URL {
        root
            .appendingPathComponent(project.name.isEmpty ? "House" : project.name)
            .appendingPathExtension(Self.packageExtension)
    }

    /// The package currently holding this project, found by identity rather than by name.
    ///
    /// Reads every model on disk, so it is only worth calling when the name has moved out
    /// from under the project. `save` does that check cheaply before paying for this.
    func existingPackage(for project: Project) -> URL? {
        existingPackages().first { (try? load(from: $0))?.id == project.id }
    }

    /// A name no package on disk is already using.
    ///
    /// Two houses called "My House" would otherwise resolve to one folder and quietly
    /// overwrite each other, since the folder is named for readability in Files.
    func availableName(basedOn name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "My House" : trimmed
        let taken = Set(existingPackages().map { $0.deletingPathExtension().lastPathComponent })
        guard taken.contains(base) else { return base }
        for n in 2... where !taken.contains("\(base) \(n)") { return "\(base) \(n)" }
        return base
    }

    /// Removes a project and everything inside it, raw captures included.
    func delete(_ package: URL) throws {
        try FileManager.default.removeItem(at: package)
    }

    /// Writes the model. Raw captures and photos already in the package are left alone:
    /// they are immutable once written, and rewriting them would be both slow and a way to
    /// lose them.
    func save(_ project: Project) throws {
        let package = packageURL(for: project)
        // A renamed project must move, not fork. The folder is named for the project, so
        // writing straight to the new path would leave the old folder behind as a second
        // house on disk — with all of this survey's captures still inside it.
        if !FileManager.default.fileExists(atPath: package.path),
           let current = existingPackage(for: project), current != package {
            try? FileManager.default.moveItem(at: current, to: package)
        }
        try FileManager.default.createDirectory(
            at: package, withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(project)
        // Written to a sibling and moved into place, so an interrupted save cannot leave a
        // truncated model where a good one used to be.
        let destination = package.appendingPathComponent("model.json")
        let scratch = package.appendingPathComponent("model.json.writing")
        try data.write(to: scratch, options: .atomic)
        _ = try FileManager.default.replaceItemAt(destination, withItemAt: scratch)
    }

    func load(from package: URL) throws -> Project {
        let data = try Data(contentsOf: package.appendingPathComponent("model.json"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Project.self, from: data)
    }

    func existingPackages() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey]
        ))?
        .filter { $0.pathExtension == Self.packageExtension }
        .sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate) ?? .distantPast
            return da > db
        } ?? []
    }

    /// Where a room's raw capture and photos go. Immutable once written.
    func capturesDirectory(for project: Project) -> URL {
        packageURL(for: project).appendingPathComponent("captures", isDirectory: true)
    }
}
