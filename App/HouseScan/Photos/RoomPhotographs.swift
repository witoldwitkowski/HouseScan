import SwiftUI
import HouseScanCore

/// The photographs a scan took of a room, and where they went.
///
/// They were always taken and never shown, which left nobody able to tell what the app had
/// kept of the inside of their house.
struct RoomPhotographs: View {
    @Environment(AppModel.self) private var model
    let room: Room
    @State private var viewing: Picture?

    struct Picture: Identifiable, Hashable {
        let url: URL
        let orientation: Int
        var id: URL { url }
    }

    private var pictures: [Picture] {
        let positioned = (room.surfaceFrames ?? []).map { ($0.filename, $0.uprightOrientation) }
        let naming = room.photos.map { ($0.filename, 1) }
        return (positioned + naming).compactMap { name, orientation in
            let url = model.store.url(for: name, in: model.project)
            return FileManager.default.fileExists(atPath: url.path)
                ? Picture(url: url, orientation: orientation) : nil
        }
    }

    var body: some View {
        let pictures = self.pictures
        if !pictures.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Space.row) {
                SectionHead("Photographs", trailing: "\(pictures.count)")
                    .padding(.horizontal, Theme.Space.section)
                ScrollView(.horizontal) {
                    LazyHStack(spacing: Theme.Space.snug) {
                        ForEach(Array(pictures.enumerated()), id: \.element.id) { i, picture in
                            Button { viewing = picture } label: {
                                PhotographView(picture: picture, longestEdge: 300)
                                    .scaledToFill()
                                    .frame(width: 96, height: 96)
                                    .clipShape(.rect(cornerRadius: Theme.Radius.chip))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Photograph \(i + 1) of \(pictures.count)")
                        }
                    }
                    .padding(.horizontal, Theme.Space.section)
                }
                .scrollIndicators(.hidden)
                .frame(height: 96)
                Explanation("Taken during the scan and kept on this device with the house. "
                            + ((room.surfaceFrames ?? []).isEmpty
                               ? "These have no camera positions, so they cannot be laid on "
                                 + "the walls. Scan the room again to get ones that can."
                               : "See them laid on the walls in 3D."))
                    .padding(.horizontal, Theme.Space.section)
            }
            .sheet(item: $viewing) { first in
                PhotographBrowser(pictures: pictures, shown: first.id)
            }
        }
    }
}

private struct PhotographBrowser: View {
    @Environment(\.dismiss) private var dismiss
    let pictures: [RoomPhotographs.Picture]
    @State var shown: URL

    var body: some View {
        NavigationStack {
            TabView(selection: $shown) {
                ForEach(pictures) { picture in
                    PhotographView(picture: picture, longestEdge: 1400)
                        .scaledToFit()
                        .tag(picture.id)
                }
            }
            .tabViewStyle(.page)
            .background(.black)
            .navigationTitle("Photographs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) { ShareLink(item: shown) }
            }
        }
        .tint(Theme.measured)
    }
}

/// One picture, decoded off the main actor at the size it is shown.
private struct PhotographView: View {
    let picture: RoomPhotographs.Picture
    let longestEdge: Int
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable()
            } else {
                Theme.rule
            }
        }
        .task(id: picture) {
            let picture = self.picture, edge = longestEdge
            image = await Task.detached { () -> UIImage? in
                guard let source = CGImageSourceCreateWithURL(picture.url as CFURL, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                          kCGImageSourceCreateThumbnailFromImageAlways: true,
                          kCGImageSourceThumbnailMaxPixelSize: edge,
                          kCGImageSourceCreateThumbnailWithTransform: false,
                      ] as CFDictionary) else { return nil }
                let turned = CIImage(cgImage: cg).oriented(forExifOrientation: Int32(picture.orientation))
                return CIContext().createCGImage(turned, from: turned.extent).map(UIImage.init)
            }.value
        }
    }
}
