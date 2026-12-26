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
            .appendingPathComponent(Self.folderName(for: project.name))
            .appendingPathExtension(Self.packageExtension)
    }

    /// A house's name as a folder name.
    ///
    /// "12/14 Elm" is a perfectly good name for a house and a path with a directory in it:
    /// used raw, the survey was written somewhere the index never looks, and vanished.
    static func folderName(for name: String) -> String {
        var out = String(name.map { "/:\\\0\n\r".contains($0) ? "-" : $0 })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // A leading dot makes it a hidden file.
        while out.hasPrefix(".") { out.removeFirst() }
        // The file system's limit is 255 bytes, not characters, and the extension needs some.
        while out.utf8.count > 200 { out.removeLast() }
        return out.isEmpty ? "House" : out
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
    ///
    /// `excluding` is the project's own package, so changing only the capitals in a name
    /// does not collide with itself and come back as "Elm Street 2".
    func availableName(basedOn name: String, excluding own: URL? = nil) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "My House" : trimmed
        // Without case, because iCloud Drive and a Mac both treat Elm and elm as one folder.
        let taken = Set(existingPackages()
            .filter { $0.lastPathComponent != own?.lastPathComponent }
            .map { $0.deletingPathExtension().lastPathComponent.lowercased() })
        func isTaken(_ s: String) -> Bool { taken.contains(Self.folderName(for: s).lowercased()) }
        guard isTaken(base) else { return base }
        var n = 2
        while isTaken("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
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
            // Not `try?`: carrying on after a failed move would start an empty second folder
            // and leave every photograph behind in the first.
            try FileManager.default.moveItem(at: current, to: package)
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
        let previous = package.appendingPathComponent(Self.previousModel)
        // The last good copy is kept, so one damaged file is never the whole survey.
        if FileManager.default.fileExists(atPath: destination.path) {
            try? FileManager.default.removeItem(at: previous)
            try? FileManager.default.copyItem(at: destination, to: previous)
        }
        try data.write(to: scratch, options: .atomic)
        _ = try FileManager.default.replaceItemAt(destination, withItemAt: scratch)
    }

    private static let previousModel = "model.previous.json"

    func load(from package: URL) throws -> Project {
        var project: Project
        do {
            project = try decode(package.appendingPathComponent("model.json"))
        } catch {
            // The error worth reporting is the first one, not "no backup either".
            guard let older = try? decode(package.appendingPathComponent(Self.previousModel))
            else { throw error }
            project = older
        }
        readCaptures(into: &project, from: package)
        return project
    }

    /// Rooms kept by an earlier version get what it did not know how to read. It was in the
    /// raw capture all along, which is what keeping the raw capture is for.
    private func readCaptures(into project: inout Project, from package: URL) {
        for l in project.levels.indices {
            for r in project.levels[l].rooms.indices {
                let room = project.levels[l].rooms[r]
                guard room.scannedOutline == nil || room.wallsCentred == nil,
                      let name = room.rawCaptureFilename,
                      let data = try? Data(contentsOf: package.appendingPathComponent(name)),
                      let snapshot = try? JSONDecoder().decode(RawRoomSnapshot.self, from: data)
                else { continue }
                project.levels[l].rooms[r].bringUpToDate(from: snapshot)
            }
        }
    }

    private func decode(_ url: URL) throws -> Project {
        let data = try Data(contentsOf: url)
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

    /// A file named by a path relative to the project's package.
    func url(for relativePath: String, in project: Project) -> URL {
        packageURL(for: project).appendingPathComponent(relativePath)
    }

    /// Writes a file into the package, making folders as needed.
    func write(_ data: Data, to relativePath: String, in project: Project) throws {
        let url = url(for: relativePath, in: project)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }

    // MARK: The room not yet kept

    private static let draftFolder = "draft"

    /// Keeps a captured room on disk from the moment it exists, not from when it is named.
    ///
    /// Naming can take a minute, and a phone call or a flat battery in that minute used to
    /// cost the room.
    func saveDraft(_ draft: CaptureDraft, in project: Project) throws {
        try? discardDraft(in: project)
        for (i, photo) in draft.photos.enumerated() {
            try write(photo, to: "\(Self.draftFolder)/photo-\(i).jpg", in: project)
        }
        for shot in draft.shots {
            try write(shot.jpeg, to: "\(Self.draftFolder)/\(shot.frame.id).jpg", in: project)
        }
        // Last, because its presence is what says the rest is all there.
        try write(JSONEncoder().encode(draft.header), to: "\(Self.draftFolder)/draft.json",
                  in: project)
    }

    func loadDraft(in project: Project) -> CaptureDraft? {
        let folder = url(for: Self.draftFolder, in: project)
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("draft.json")),
              let header = try? JSONDecoder().decode(CaptureDraft.Header.self, from: data)
        else { return nil }
        return CaptureDraft(
            header: header,
            photos: (0..<header.photoCount).compactMap {
                try? Data(contentsOf: folder.appendingPathComponent("photo-\($0).jpg"))
            },
            shots: header.frames.compactMap { frame in
                (try? Data(contentsOf: folder.appendingPathComponent("\(frame.id).jpg")))
                    .map { SurfaceShot(frame: frame, jpeg: $0) }
            }
        )
    }

    /// Whether a room is waiting, without reading its photographs.
    func hasDraft(in project: Project) -> Bool {
        FileManager.default.fileExists(
            atPath: url(for: "\(Self.draftFolder)/draft.json", in: project).path)
    }

    func discardDraft(in project: Project) throws {
        let folder = url(for: Self.draftFolder, in: project)
        if FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
        }
    }

    /// Where a room's raw capture and photos go. Immutable once written.
    func capturesDirectory(for project: Project) -> URL {
        packageURL(for: project).appendingPathComponent("captures", isDirectory: true)
    }
}

/// A photograph with its pose, not yet written into the package.
struct SurfaceShot: Sendable {
    var frame: SurfaceFrame
    var jpeg: Data
}

/// A captured room that has not been kept yet.
struct CaptureDraft: Sendable {
    /// The part stored as JSON; the photographs sit beside it.
    struct Header: Codable, Sendable {
        var snapshot: RawRoomSnapshot
        var levelID: LevelID
        var replacing: RoomID?
        var frameID: UUID
        /// See `SavedWorldMap.frameFromMap`.
        var frameFromMap: Mat4?
        var frames: [SurfaceFrame]
        var photoCount: Int
    }

    var header: Header
    var photos: [Data]
    var shots: [SurfaceShot]
}
