import SwiftUI
import HouseScanCore

/// The index of surveys: every house on disk, and the way to start another.
///
/// A field book holds more than one job, and the first page is the list of them. The open
/// house carries a tick rather than a highlight, because which survey you are in is a fact
/// about your place in the book, not something that needs attention drawn to it.
struct HousesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var houses: [HouseSummary] = []
    @State private var naming = false
    @State private var newName = ""
    @State private var renaming = false
    @State private var renamedName = ""
    @State private var pendingDelete: HouseSummary?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(houses) { house in
                        Button { open(house) } label: { HouseRow(house: house) }
                            .buttonStyle(.plain)
                            .bookRow()
                            .swipeActions(edge: .trailing) {
                                if house.url != nil {
                                    // No destructive role: that takes the row away before
                                    // the question has been answered.
                                    Button("Delete") { pendingDelete = house }.tint(.red)
                                }
                            }
                    }
                    if houses.isEmpty {
                        Text("Nothing surveyed yet.")
                            .font(Theme.Face.note)
                            .foregroundStyle(.secondary)
                            .bookRow()
                    }
                } header: {
                    SectionHead("Surveys", trailing: countLabel).bookRow()
                }

                Section {
                    Button { newName = ""; naming = true } label: {
                        Label("New house", systemImage: "plus")
                            .font(Theme.Face.row)
                            .foregroundStyle(Theme.measured)
                    }
                    .bookRow()

                    if !model.project.isSample {
                        Button {
                            renamedName = model.project.name
                            renaming = true
                        } label: {
                            Label("Rename this house", systemImage: "pencil")
                                .font(Theme.Face.row)
                        }
                        .bookRow()
                    }
                } header: {
                    SectionHead("Start").bookRow()
                }
            }
            .listStyle(.plain)
            .listSectionSpacing(0)
            .fieldBook()
            .navigationTitle("Houses")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                // Also in the toolbar, because the row version sits under the list of
                // surveys and a surveyor with a season's work saved cannot reach it.
                ToolbarItem(placement: .topBarLeading) {
                    Button("New house", systemImage: "plus") { newName = ""; naming = true }
                }
            }
            .task { await reload() }
            .alert("New house", isPresented: $naming) {
                TextField("Name", text: $newName)
                Button("Cancel", role: .cancel) {}
                Button("Create") { create() }
            } message: {
                Text("A name you will recognise later — the street, or whose house it is.")
            }
            .alert("Rename house", isPresented: $renaming) {
                TextField("Name", text: $renamedName)
                Button("Cancel", role: .cancel) {}
                Button("Rename") {
                    model.rename(to: renamedName)
                    Task { await reload() }
                }
            }
            .alert(
                "Delete \(pendingDelete?.name ?? "this house")?",
                isPresented: .init(
                    get: { pendingDelete != nil },
                    set: { if !$0 { pendingDelete = nil } }
                )
            ) {
                Button("Delete", role: .destructive) { confirmDelete() }
                Button("Cancel", role: .cancel) { pendingDelete = nil }
            } message: {
                // Said plainly, because the raw captures live inside the package and this is
                // the one action in the app that destroys something no rescan can recover.
                Text("Its rooms, readings and raw scans are deleted. This cannot be undone.")
            }
            .background {
                // Its own view, so it does not compete with the presentations above.
                Color.clear.alert("That did not work", isPresented: .init(
                    get: { failure != nil }, set: { if !$0 { failure = nil } }
                )) {
                    Button("OK") {}
                } message: { Text(failure ?? "") }
            }
        }
        .tint(Theme.measured)
    }

    private var countLabel: String? {
        houses.isEmpty ? nil : "\(houses.count)"
    }

    private func reload() async {
        let store = model.store
        let open = model.project
        let found = await Task.detached(priority: .userInitiated) { () -> [HouseSummary] in
            store.existingPackages().compactMap { url in
                guard let project = try? store.load(from: url) else {
                    // Listed, not skipped: a survey missing without a word looks deleted.
                    return HouseSummary(
                        id: url.path, url: url,
                        name: url.deletingPathExtension().lastPathComponent,
                        levels: 0, rooms: 0, modified: .distantPast,
                        isOpen: false, isSample: false, isDamaged: true
                    )
                }
                return HouseSummary(
                    id: url.path,
                    url: url,
                    name: project.name,
                    levels: project.levels.count,
                    rooms: project.allRooms.count,
                    modified: project.modifiedAt,
                    isOpen: project.id == open.id,
                    isSample: false
                )
            }
        }.value

        // The demonstration house is open but has no package, so it would otherwise be
        // missing from its own index — leaving nothing ticked and no way to tell which
        // house you are actually in.
        if open.isSample {
            houses = [HouseSummary(
                id: "sample", url: nil, name: open.name,
                levels: open.levels.count, rooms: open.allRooms.count,
                modified: open.modifiedAt, isOpen: true, isSample: true
            )] + found
        } else {
            houses = found
        }
    }

    private func open(_ house: HouseSummary) {
        guard !house.isOpen, let url = house.url else { dismiss(); return }
        guard let project = try? model.store.load(from: url) else {
            failure = "\(house.name) cannot be read. Its folder is still in Files, under "
                + "HouseScan, with its scans and photographs inside. Nothing has been deleted."
            return
        }
        Task {
            await model.open(project)
            dismiss()
        }
    }

    private func create() {
        Task {
            await model.newHouse(named: newName)
            dismiss()
        }
    }

    private func confirmDelete() {
        guard let house = pendingDelete else { return }
        pendingDelete = nil
        Task {
            do {
                if let url = house.url { try await model.delete(url) }
            } catch {
                failure = error.localizedDescription
            }
            await reload()
        }
    }
}

/// One line of the index. Decoded off the main actor, so the list never blocks on disk.
struct HouseSummary: Identifiable, Hashable, Sendable {
    let id: String
    /// Nil for the demonstration house, which is deliberately never written to disk.
    let url: URL?
    let name: String
    let levels: Int
    let rooms: Int
    let modified: Date
    let isOpen: Bool
    let isSample: Bool
    var isDamaged = false
}

private struct HouseRow: View {
    let house: HouseSummary

    var body: some View {
        HStack(spacing: Theme.Space.row) {
            VStack(alignment: .leading, spacing: Theme.Space.tight) {
                Text(house.name).font(Theme.Face.row).foregroundStyle(.primary)
                Text(detail).font(Theme.Face.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: Theme.Space.snug)
            if house.isOpen {
                Image(systemName: "checkmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.measured)
                    .accessibilityLabel("open")
            }
        }
        .contentShape(.rect)
    }

    private var detail: String {
        if house.isDamaged { return "Cannot be read" }
        let rooms = house.rooms == 1 ? "1 room" : "\(house.rooms) rooms"
        let levels = house.levels == 1 ? "1 level" : "\(house.levels) levels"
        if house.isSample { return "Sample · \(rooms) on \(levels) · not saved" }
        let when = house.modified.formatted(date: .abbreviated, time: .omitted)
        return house.rooms == 0 ? "Empty · \(when)" : "\(rooms) on \(levels) · \(when)"
    }
}
