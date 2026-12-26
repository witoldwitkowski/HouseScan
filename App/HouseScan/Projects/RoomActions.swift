import SwiftUI
import HouseScanCore

extension AppModel {
    func removeRoom(_ id: RoomID) {
        update { $0.removeRoom(id) }
        if saveFailure == nil { store.pruneCaptures(of: project) }
    }

    func removeLevel(_ id: LevelID) {
        update { $0.removeLevel(id) }
        if saveFailure == nil { store.pruneCaptures(of: project) }
    }
}

extension DocumentStore {
    /// Removes photographs and captures that belong to no room any more.
    ///
    /// These are pictures of the inside of someone's house: deleting the room has to delete
    /// them too. Works from what the model still names, so nothing in use can go.
    func pruneCaptures(of project: Project) {
        let root = packageURL(for: project).appendingPathComponent("captures")
        let used = Set(project.allRooms.flatMap { room in
            room.photos.map(\.filename) + (room.surfaceFrames ?? []).map(\.filename)
                + room.measurements.compactMap(\.photoFilename)
                + [room.rawCaptureFilename].compactMap { $0 }
        })
        let files = FileManager.default
        for folder in (try? files.contentsOfDirectory(atPath: root.path)) ?? [] {
            let url = root.appendingPathComponent(folder)
            let names = (try? files.contentsOfDirectory(atPath: url.path)) ?? []
            // The scan's log goes only when its room does.
            let isKept = project.allRooms.contains { $0.id.raw.uuidString == folder }
            for name in names where !(isKept && name == "scan-log.txt")
                && !used.contains("captures/\(folder)/\(name)") {
                try? files.removeItem(at: url.appendingPathComponent(name))
            }
            if ((try? files.contentsOfDirectory(atPath: url.path)) ?? []).isEmpty {
                try? files.removeItem(at: url)
            }
        }
        pruneMaps(of: project)
    }

    /// Removes saved maps that no level points at.
    func pruneMaps(of project: Project) {
        // An AR map is a likeness of the rooms it was made in. An unkept room still needs its
        // own, so nothing goes while one is waiting.
        guard !hasDraft(in: project) else { return }
        let maps = packageURL(for: project).appendingPathComponent("maps")
        let used = Set(project.levels.flatMap(\.resumableMaps).map(\.filename))
        let files = FileManager.default
        for name in (try? files.contentsOfDirectory(atPath: maps.path)) ?? []
        where name.hasSuffix(".arworldmap") && !used.contains("maps/\(name)") {
            try? files.removeItem(at: maps.appendingPathComponent(name))
        }
    }
}

/// Everything that can be done to a room as a whole, behind one button.
///
/// None of this existed: a room kept under the wrong name, on the wrong level or scanned
/// badly was there for good.
struct RoomMenu: View {
    @Environment(AppModel.self) private var model
    let room: Room
    let level: Level
    /// The room is gone; whatever shows it should close.
    var removed: () -> Void = {}

    @State private var renaming = false
    @State private var name = ""
    @State private var confirmingDelete = false
    @State private var liningUp = false
    @State private var rescan: ScanRequest?

    var body: some View {
        Menu("Room actions", systemImage: "ellipsis") {
            Button("Rename", systemImage: "pencil") { name = room.name; renaming = true }
            if !model.project.isSample {
                Button("Scan again", systemImage: "camera.viewfinder") {
                    rescan = ScanRequest(level: level, replacing: room.id)
                }
            }
            if level.rooms.count > level.roomsMoving(with: room.id).count {
                Button("Line up with other rooms", systemImage: "arrow.up.and.down.and.arrow.left.and.right") {
                    liningUp = true
                }
            }
            if model.project.levels.count > 1 {
                Menu("Move to another level", systemImage: "square.3.layers.3d") {
                    ForEach(model.project.levels.filter { $0.id != level.id }) { target in
                        Button(target.name) {
                            model.update { $0.moveRoom(room.id, to: target.id) }
                        }
                    }
                }
            }
            Divider()
            Button("Delete room", systemImage: "trash", role: .destructive) {
                confirmingDelete = true
            }
        }
        .alert("Rename room", isPresented: $renaming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                model.update { $0.editRoom(room.id) { $0.name = trimmed } }
            }
        }
        .confirmationDialog(
            "Delete \(room.name)?", isPresented: $confirmingDelete, titleVisibility: .visible
        ) {
            Button("Delete room", role: .destructive) {
                removed()
                model.removeRoom(room.id)
            }
        } message: {
            Text("Its scan, readings and photographs are deleted. This cannot be undone.")
        }
        .sheet(isPresented: $liningUp) { LineUpView(levelID: level.id, roomID: room.id) }
        .fullScreenCover(item: $rescan) { ScanScreen(request: $0) }
    }
}
