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

/// What was picked from a room's menu, waiting to be asked about or carried out.
enum RoomAction { case rename, scanAgain, lineUp, delete }

/// Everything that can be done to a room as a whole, behind one button.
///
/// It only says what was picked. The questions that follow belong to the page, through
/// `roomActions`: hung on the menu itself they were raised by a button in the middle of
/// closing, and on a phone "Delete room" could be tapped with nothing at all happening.
struct RoomMenu: View {
    @Environment(AppModel.self) private var model
    let room: Room
    let level: Level
    @Binding var action: RoomAction?
    /// The room is on another floor now.
    var moved: (LevelID) -> Void = { _ in }

    var body: some View {
        Menu("Room actions", systemImage: "ellipsis") {
            Button("Rename", systemImage: "pencil") { action = .rename }
            if !model.project.isSample {
                Button("Scan again", systemImage: "camera.viewfinder") { action = .scanAgain }
            }
            if level.rooms.count > level.roomsMoving(with: room.id).count {
                Button("Line up with other rooms", systemImage: "arrow.up.and.down.and.arrow.left.and.right") {
                    action = .lineUp
                }
            }
            if model.project.levels.count > 1 {
                Menu("Move to another floor", systemImage: "square.3.layers.3d") {
                    ForEach(model.project.levels.filter { $0.id != level.id }) { target in
                        Button(target.name) {
                            model.update { $0.moveRoom(room.id, to: target.id) }
                            // To where it went: the room's own page looks the same on any
                            // floor, so staying on it looked as if nothing had happened.
                            moved(target.id)
                        }
                    }
                }
            }
            Divider()
            Button("Delete room", systemImage: "trash", role: .destructive) { action = .delete }
        }
    }
}

extension View {
    /// Asks about, and carries out, whatever was picked from a room's menu.
    ///
    /// - Parameter removed: the room is about to go; whatever shows it should close.
    func roomActions(
        _ action: Binding<RoomAction?>, room: Room, level: Level, removed: @escaping () -> Void
    ) -> some View {
        modifier(RoomActions(action: action, room: room, level: level, removed: removed))
    }
}

private struct RoomActions: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var action: RoomAction?
    let room: Room
    let level: Level
    let removed: () -> Void
    @State private var name = ""

    private func isPicked(_ wanted: RoomAction) -> Binding<Bool> {
        .init(get: { action == wanted }, set: { if !$0, action == wanted { action = nil } })
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: action) { if action == .rename { name = room.name } }
            .alert("Rename room", isPresented: isPicked(.rename)) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Rename") {
                    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    model.update { $0.editRoom(room.id) { $0.name = trimmed } }
                }
            }
            .alert("Delete \(room.name)?", isPresented: isPicked(.delete)) {
                Button("Cancel", role: .cancel) {}
                Button("Delete room", role: .destructive) {
                    removed()
                    model.removeRoom(room.id)
                }
            } message: {
                Text("Its scan, readings and photographs are deleted. This cannot be undone.")
            }
            .sheet(isPresented: isPicked(.lineUp)) {
                LineUpView(levelID: level.id, roomID: room.id)
            }
            .fullScreenCover(isPresented: isPicked(.scanAgain)) {
                ScanScreen(request: ScanRequest(level: level, replacing: room.id))
            }
    }
}

/// In place of a page whose subject has been deleted. A destination with nothing to show is
/// a blank white screen, which reads as a crash.
struct GoneView: View {
    let what: String

    var body: some View {
        EmptyState(icon: "questionmark.square.dashed", title: "This \(what) is gone",
                   message: "It was deleted. Go back to see what is left.")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.paper.ignoresSafeArea())
    }
}
