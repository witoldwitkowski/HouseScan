import SwiftUI

/// What makes a scan come out well, said before the camera starts.
///
/// Shown ahead of the first scan only, and kept in Help. During a scan it is too late: the
/// lights are off, the door is shut and the phone is already up.
struct ScanTips: View {
    nonisolated static let tips: [(symbol: String, title: String, text: String)] = [
        ("lightbulb", "Turn on the lights", "The camera needs to see edges and corners."),
        ("door.left.hand.open", "Open the inside doors",
         "Rooms join up at their doorways, and you can walk through without stopping."),
        ("figure.walk", "Walk slowly around the walls",
         "Stay a few steps back, and tilt to show where walls meet the floor and ceiling."),
        ("camera", "Show it everything once",
         "Pause for a second on each wall, the ceiling and the floor. Photographs are taken "
         + "while the phone is still, and what it never sees stays blank in the 3D model."),
        ("checkmark.circle", "Finish one room at a time",
         "When every wall is outlined, finish, name it and walk into the next. Small scans "
         + "are more accurate than one big one."),
    ]

    let start: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.section) {
                GuideDrawing(subject: .scanning).frame(height: 200)
                VStack(alignment: .leading, spacing: Theme.Space.section) {
                    Text("Before you scan")
                        .font(Theme.Face.title)
                        .accessibilityAddTraits(.isHeader)
                    TipList(tips: Self.tips)
                }
                .padding(.horizontal, Theme.Space.section)
            }
            .padding(.bottom, Theme.Space.section)
        }
        .safeAreaInset(edge: .bottom) {
            Button(action: start) { Text("Start scanning").frame(maxWidth: .infinity) }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .padding(Theme.Space.section)
        }
        .background(Theme.paper.ignoresSafeArea())
        .tint(Theme.measured)
    }
}

struct TipList: View {
    let tips: [(symbol: String, title: String, text: String)]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.section) {
            ForEach(tips, id: \.title) { tip in
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.row) {
                    Image(systemName: tip.symbol)
                        .font(.title3)
                        .foregroundStyle(Theme.measured)
                        .frame(minWidth: 36)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tip.title).font(.body.weight(.medium))
                        Text(tip.text).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}
