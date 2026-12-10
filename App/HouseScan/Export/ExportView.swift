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
        case inventory, floorPlans, usdz, sweetHome, svg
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
                "Every room and wall with its dimensions and its tolerance. The document to "
                + "hand a builder."
            case .floorPlans:
                "One page per level, dimensioned in both units, with doors, windows and "
                + "stairs."
            case .usdz:
                "Opens in Quick Look on any Apple device, and in most 3D software."
            case .sweetHome:
                "Opens in Sweet Home 3D for furniture planning. Walls, rooms and openings "
                + "come through as editable objects."
            case .svg:
                "Vector plans, one per level, for drawing software."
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
                        "Exports are built from the corrected model, with every reading "
                        + "applied. Your original scans are never changed."
                    )
                    .padding(.horizontal, Theme.Space.section)
                    .padding(.bottom, Theme.Space.section)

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
                    .disabled(generating != nil || model.display.levels.isEmpty)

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
                ShareSheet(url: item.url)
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
                let url = try await Task.detached(priority: .userInitiated) {
                    try writeExport(format, project: project, reports: reports,
                                    construction: construction)
                }.value
                shareItem = ShareItem(url: url)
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
) throws -> URL {
    let directory = URL.temporaryDirectory
        .appendingPathComponent("exports", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let base = project.name.replacingOccurrences(of: " ", with: "-").lowercased()

    switch format {
    case .inventory:
        let url = directory.appendingPathComponent("\(base)-inventory.pdf")
        let data = InventoryPDFExporter().pdf(
            for: project, reports: reports, construction: construction
        )
        try data.write(to: url, options: .atomic)
        return url

    case .floorPlans:
        let url = directory.appendingPathComponent("\(base)-floor-plans.pdf")
        try FloorPlanExporter().pdf(for: project).write(to: url, options: .atomic)
        return url

    case .usdz:
        let url = directory.appendingPathComponent("\(base).usdz")
        try USDZExporter().usdz(for: project).write(to: url, options: .atomic)
        return url

    case .sweetHome:
        let url = directory.appendingPathComponent("\(base).sh3d")
        try SweetHome3DExporter().sh3d(for: project).write(to: url, options: .atomic)
        return url

    case .svg:
        let url = directory.appendingPathComponent("\(base)-plans.svg")
        guard let level = project.levels.first else {
            throw CocoaError(.fileNoSuchFile)
        }
        let svg = FloorPlanExporter().svg(for: level, project: project)
        try Data(svg.utf8).write(to: url, options: .atomic)
        return url
    }
}

struct ShareItem: Identifiable {
    let url: URL
    var id: String { url.path }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
