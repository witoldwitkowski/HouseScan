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

    /// Writes the model. Raw captures and photos already in the package are left alone:
    /// they are immutable once written, and rewriting them would be both slow and a way to
    /// lose them.
    func save(_ project: Project) throws {
        let package = packageURL(for: project)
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
