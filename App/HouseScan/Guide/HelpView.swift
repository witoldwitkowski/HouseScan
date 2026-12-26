import SwiftUI
import HouseScanCore

/// The questions people have once they are using it, each answered on one page.
enum HelpTopic: String, CaseIterable, Identifiable {
    case scanning, returning, laser, accuracy, plan, photographs, sharing
    var id: String { rawValue }

    var title: String {
        switch self {
        case .scanning: "Scanning a room well"
        case .returning: "Coming back another day"
        case .laser: "Taking a laser reading"
        case .accuracy: "What the ± means"
        case .plan: "Finding your way around the plan"
        case .photographs: "Photographs on the walls"
        case .sharing: "Which file to send"
        }
    }

    var symbol: String {
        switch self {
        case .scanning: "camera.viewfinder"
        case .returning: "arrow.uturn.backward.circle"
        case .laser: "ruler"
        case .accuracy: "plusminus"
        case .plan: "map"
        case .photographs: "photo.on.rectangle"
        case .sharing: "square.and.arrow.up"
        }
    }

    var intro: String {
        switch self {
        case .scanning:
            "A scan is only as good as what the camera sees."
        case .returning:
            "You can scan a house over as many days as you like. The first thing HouseScan "
            + "does on a new visit is look for a room it knows."
        case .laser:
            "A laser meter is several times more accurate than a phone. You only need to "
            + "measure the walls HouseScan asks for."
        case .accuracy:
            "±1″ means the true length is within an inch of the number shown, 19 times out of 20."
        case .plan:
            "Tap the plan to open it. Double-tap or pinch to zoom in, and the dimensions appear."
        case .photographs:
            "During a scan HouseScan takes photographs and lays them on the walls and "
            + "floor in 3D. They show what a room looks like. They never change a dimension."
        case .sharing:
            "Every file is made fresh from the latest version of your house."
        }
    }

    var points: [(symbol: String, title: String, text: String)] {
        switch self {
        case .scanning:
            ScanTips.tips + [
                ("sofa", "Leave furniture where it is", "HouseScan sees past most of it. Step "
                 + "to one side to show it a wall that is hidden."),
                ("rectangle.portrait.on.rectangle.portrait.angled", "Watch out for mirrors",
                 "Mirrors and big windows can look like more room. Check those walls after."),
                ("arrow.counterclockwise", "Not happy with it?",
                 "Open the room, tap ⋯ and choose Scan again."),
            ]
        case .returning:
            [
                ("location.viewfinder", "Start in a room you have scanned",
                 "Hold the phone up and look slowly around. When HouseScan knows where it is, "
                 + "walk on into the new room."),
                ("rectangle.split.2x1", "If it can’t find its place",
                 "Tap Scan without lining up. The new room is set to one side of the plan, and "
                 + "you join them yourself."),
                ("door.left.hand.open", "Joining rooms yourself",
                 "Tap Line it up. HouseScan suggests the doorway both rooms share. If it has the "
                 + "wrong one, try the next, or drag the room into place."),
                ("tray.full", "Closed the app too soon?",
                 "A finished room is kept even if you never named it. It is waiting on the "
                 + "House screen."),
            ]
        case .laser:
            [
                ("map", "Find the wall on the drawing",
                 "The orange line shows where to measure. Use the doors and windows to get "
                 + "your bearings."),
                ("arrow.left.and.line.vertical.and.arrow.right", "Hold the meter flat to one wall",
                 "Aim at the wall opposite, at about waist height. Keep it level: a slanted "
                 + "beam always reads long."),
                ("camera", "Photograph the screen", "HouseScan reads the number. Check it, "
                 + "then save. You can also type it in."),
                ("exclamationmark.triangle", "If the number looks wrong",
                 "HouseScan warns you when a reading is far from the scan. The usual reasons "
                 + "are the wrong wall, or the meter measuring from its other end."),
            ]
        case .accuracy:
            [
                (WallState.good.symbol, WallState.good.name, "Within your target. Nothing to do."),
                (WallState.needsReading.symbol, WallState.needsReading.name,
                 "A laser reading would make this wall noticeably more certain."),
                (WallState.houseLimit.symbol, WallState.houseLimit.name,
                 "Real walls bow and lean. Past a certain length that matters more than any "
                 + "measuring, so another reading will not help."),
                ("slider.horizontal.3", "Choosing a target", "An inch suits most jobs. Change "
                 + "it in Settings, along with how well your house was built."),
            ]
        case .plan:
            [
                ("safari", "North is just the top of the plan",
                 "Walls are named by where they sit on the drawing, not by compass."),
                ("door.left.hand.open", "Doors", "A gap in the wall, with a curve showing "
                 + "which way the door swings."),
                ("window.vertical.closed", "Windows", "A gap with a thin line across it."),
                ("square.dashed", "Furniture", "A dashed outline, so you can see what was there "
                 + "when you scanned."),
            ]
        case .photographs:
            [
                ("switch.2", "Turning them off", "Tap the photograph button in the 3D view to "
                 + "hide them. Settings can stop them being taken."),
                ("line.diagonal", "Striped patches", "Nothing was photographed there, often "
                 + "because furniture was in the way. Step to one side of it next time."),
                ("photo.badge.exclamationmark", "Smears and doubles", "Mirrors, furniture and "
                 + "quick movements all cause them. The walls themselves are not affected."),
                ("lock", "Where they are kept", "With the house. Find them on each room’s page."),
            ]
        case .sharing:
            [
                ("map", "Floor plans", "A PDF with every dimension. Best for most people."),
                ("doc.text", "Room inventory", "Every wall with its length and ±. Best for a "
                 + "builder."),
                ("cube.transparent", "3D model", "Opens on any iPhone, iPad or Mac."),
                ("sofa", "Sweet Home 3D", "For trying out furniture on a computer."),
                ("scribble.variable", "Plan drawings", "For drawing software such as "
                 + "Illustrator or Inkscape."),
            ]
        }
    }
}

/// Every article, on a page of its own so that Settings stays about settings.
struct HelpTopics: View {
    var body: some View {
        List(HelpTopic.allCases) { topic in
            NavigationLink { HelpArticle(topic: topic) } label: {
                Label(topic.title, systemImage: topic.symbol)
            }
        }
        .fieldBook()
        .navigationTitle("How to use HouseScan")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct HelpArticle: View {
    let topic: HelpTopic

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.section) {
                switch topic {
                case .scanning: GuideDrawing(subject: .scanning).frame(height: 200)
                case .laser: GuideDrawing(subject: .laser).frame(height: 200)
                default: EmptyView()
                }
                VStack(alignment: .leading, spacing: Theme.Space.section) {
                    Text(topic.title).font(Theme.Face.title)
                        .accessibilityAddTraits(.isHeader)
                    Text(topic.intro).font(.body)
                    if topic == .accuracy { LaserBenefit() }
                    TipList(tips: topic.points)
                    if topic == .accuracy { WhereDoubtComesFrom() }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Theme.Space.section)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, Theme.Space.section)
        }
        .background(Theme.paper.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// An article on its own, opened from the place the question came up.
struct HelpSheet: View {
    let topic: HelpTopic
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            HelpArticle(topic: topic)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .tint(Theme.measured)
    }
}

/// The three reasons a length is not exact, for anyone who wants them.
private struct WhereDoubtComesFrom: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.section) {
            Text("Where the doubt comes from").font(.headline)
            TipList(tips: [
                ("iphone", "The phone", "It measures with pulses of light, and works out "
                 + "corners from the walls either side. That is good to an inch or two."),
                ("ruler", "The meter", "Far more accurate. Its weak point is aim, which is why "
                 + "holding it flat to the wall matters."),
                ("house", "The house", "No wall is perfectly straight. "
                 + model.settings.construction.describe(wallLength: Length.fromFeet(16))),
            ])
        }
    }
}
