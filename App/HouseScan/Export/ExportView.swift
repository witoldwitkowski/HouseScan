import SwiftUI
import UniformTypeIdentifiers
import HouseScanCore

/// Everything the survey can leave as.
///
/// Each format is generated on demand from the corrected model, so an export can never be
/// stale, and each is described by what you would do with it rather than by its extension.
struct ExportView: View {
    @Environment(AppModel.self) private var model
    @State private var generating: Format?
    @State private var shareItem: ShareItem?
    @State private var failure: String?

    enum Format: String, CaseIterable, Identifiable {
        case floorPlans, inventory, usdz, sweetHome, svg
        var id: String { rawValue }

        var title: String {
            switch self {
            case .inventory: "Room inventory"
            case .floorPlans: "Floor plans"
            case .usdz: "3D model"
            case .sweetHome: "Sweet Home 3D"
            case .svg: "Plan drawings"
            }
        }

        var detail: String {
            switch self {
            case .inventory:
                "Every wall with its length and its ±. Good for a builder."
            case .floorPlans:
                "A PDF with every dimension, one page for each level. Good for most people."
            case .usdz:
                "Opens on any iPhone, iPad or Mac, and in most 3D software."
            case .sweetHome:
                "For trying out furniture on a computer, with the free Sweet Home 3D app."
            case .svg:
                "SVG files, one for each level, for drawing software."
            }
        }

        var icon: String {
            switch self {
            case .inventory: "doc.text"
            case .floorPlans: "map"
            case .usdz: "cube.transparent"
            case .sweetHome: "sofa"
            case .svg: "scribble.variable"
            }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Explanation(
                        model.display.allRooms.isEmpty
                        ? "There is nothing to export yet. Scan a room first."
                        : "Made fresh each time from your latest scans and readings."
                    )
                    .padding(.horizontal, Theme.Space.section)
                    .padding(.bottom, Theme.Space.section)

                    if let level = model.display.levels.max(by: { $0.rooms.count < $1.rooms.count }),
                       !level.rooms.isEmpty {
                        let overview = FloorPlanExporter().overview(for: level,
                                                                    project: model.display)
                        PlanCanvas(drawing: overview.drawing, padding: 14, labels: overview.labels)
                            .frame(height: 180)
                            .background(Theme.vellum)
                            .padding(.bottom, Theme.Space.section)
                    }

                    Rectangle()
                        .fill(Theme.ruleStrong)
                        .frame(height: Theme.Weight.rule)
                        .padding(.horizontal, Theme.Space.section)

                    ForEach(Array(Format.allCases.enumerated()), id: \.element) { i, format in
                    Button { export(format) } label: {
                        HStack(spacing: Theme.Space.row) {
                            Image(systemName: format.icon)
                                .font(.title3)
                                .foregroundStyle(Theme.measured)
                                .frame(width: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(format.title)
                                .font(Theme.Face.row)
                                .foregroundStyle(.primary)
                                Explanation(format.detail)
                            }
                            Spacer(minLength: Theme.Space.snug)
                            if generating == format {
                                ProgressView()
                            } else {
                                Image(systemName: "square.and.arrow.up")
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .contentShape(.rect)
                        .padding(.horizontal, Theme.Space.section)
                        .padding(.vertical, Theme.Space.row + 2)
                    }
                    .buttonStyle(.plain)
                    .disabled(generating != nil || model.display.allRooms.isEmpty)

                    if i < Format.allCases.count - 1 {
                        Rectangle()
                            .fill(Theme.rule)
                            .frame(height: Theme.Weight.rule)
                            .padding(.horizontal, Theme.Space.section)
                    }
                    }
                }
                .padding(.bottom, Theme.Space.chapter)
            }
            .background(Theme.paper.ignoresSafeArea())
            .navigationTitle("Export")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $shareItem) { item in
                ShareSheet(urls: item.urls)
            }
            .alert("Could not export", isPresented: .init(
                get: { failure != nil }, set: { if !$0 { failure = nil } }
            )) {
                Button("OK") { failure = nil }
            } message: {
                Text(failure ?? "")
            }
        }
    }

    private func export(_ format: Format) {
        generating = format
        let project = model.display
        let reports = model.reports
        let construction = model.settings.construction
        Task {
            defer { generating = nil }
            do {
                let urls = try await Task.detached(priority: .userInitiated) {
                    try writeExport(format, project: project, reports: reports,
                                    construction: construction)
                }.value
                shareItem = ShareItem(urls: urls)
                UserDefaults.standard.set(true, forKey: Seen.shared)
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

/// Builds one export into a temporary file. Off the main actor: a whole-house USDZ takes
/// long enough to drop frames.
private func writeExport(
    _ format: ExportView.Format, project: Project,
    reports: [CorrectionReport], construction: ConstructionErrorModel
) throws -> [URL] {
    let directory = URL.temporaryDirectory
        .appendingPathComponent("exports", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    // The same rule as the package's own folder: a slash in a house's name is not a path.
    let base = DocumentStore.folderName(for: project.name)
        .replacingOccurrences(of: " ", with: "-").lowercased()

    switch format {
    case .inventory:
        let url = directory.appendingPathComponent("\(base)-inventory.pdf")
        let data = InventoryPDFExporter().pdf(
            for: project, reports: reports, construction: construction
        )
        try data.write(to: url, options: .atomic)
        return [url]

    case .floorPlans:
        let url = directory.appendingPathComponent("\(base)-floor-plans.pdf")
        try FloorPlanExporter().pdf(for: project).write(to: url, options: .atomic)
        return [url]

    case .usdz:
        let url = directory.appendingPathComponent("\(base).usdz")
        try USDZExporter().usdz(for: project).write(to: url, options: .atomic)
        return [url]

    case .sweetHome:
        let url = directory.appendingPathComponent("\(base).sh3d")
        try SweetHome3DExporter().sh3d(for: project).write(to: url, options: .atomic)
        return [url]

    case .svg:
        // One file for every level. It used to be the first level only, whatever it said.
        return try project.levels.filter { !$0.rooms.isEmpty }.enumerated().map { i, level in
            let url = directory.appendingPathComponent(
                "\(base)-\(i + 1)-\(MeshBuilder.slug(level.name)).svg")
            let svg = FloorPlanExporter().svg(for: level, project: project)
            try Data(svg.utf8).write(to: url, options: .atomic)
            return url
        }
    }
}

struct ShareItem: Identifiable {
    let urls: [URL]
    var id: String { urls.map(\.path).joined() }
}

struct ShareSheet: UIViewControllerRepresentable {
    let urls: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: urls, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
