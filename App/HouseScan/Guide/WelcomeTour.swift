import SwiftUI
import HouseScanCore

/// What the app is and how it goes, in four pages, before anything is asked of anyone.
///
/// The first thing a new person used to see was a question about which end their laser meter
/// measures from. Shown once; Settings can show it again.
struct WelcomeTour: View {
    @Environment(AppModel.self) private var model
    @State private var page = 0

    private struct Page {
        let drawing: GuideDrawing.Subject
        let title: String
        let text: String
    }

    private static let pages = [
        Page(drawing: .house, title: "Measure your house by walking through it",
             text: "HouseScan turns a walk around each room into a floor plan, a 3D model and "
                 + "a list of every wall."),
        Page(drawing: .scanning, title: "Scan one room at a time",
             text: "Hold up your phone and walk slowly around the room. Each wall is drawn as "
                 + "the camera sees it. Most rooms take a minute or two."),
        Page(drawing: .laser, title: "Tighten it with a laser meter",
             text: "HouseScan shows you which walls to measure, and reads the number off the "
                 + "meter’s screen. No meter? You still get the whole plan."),
        Page(drawing: .house, title: "Always know how sure it is",
             text: "Every length comes with a ±, so you know which numbers to trust before you "
                 + "order a sofa or a kitchen."),
    ]

    private var isLast: Bool { page == Self.pages.count - 1 }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button("Skip") { finish() }
                    .buttonStyle(.glass)
                    .opacity(isLast ? 0 : 1)
                    .disabled(isLast)
                    .accessibilityHidden(isLast)
            }
            .padding(.horizontal, Theme.Space.section)
            .padding(.vertical, Theme.Space.snug)

            TabView(selection: $page) {
                ForEach(Self.pages.indices, id: \.self) { i in
                    // Only the page on show runs, so each drawing starts when you reach it.
                    pageView(Self.pages[i], index: i).tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            dots
            actions
        }
        .background(Theme.paper.ignoresSafeArea())
        .tint(Theme.measured)
    }

    private func pageView(_ content: Page, index: Int) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.section) {
                Group {
                    if index == Self.pages.count - 1 {
                        LaserBenefit()
                            .padding(Theme.Space.section)
                            .frame(maxWidth: .infinity, minHeight: 290)
                    } else if index == page {
                        GuideDrawing(subject: content.drawing).frame(height: 290)
                    } else {
                        Theme.vellum.frame(height: 290)
                    }
                }
                .overlay(alignment: .top) { rule }
                .overlay(alignment: .bottom) { rule }

                VStack(alignment: .leading, spacing: Theme.Space.row) {
                    Text(content.title)
                        .font(Theme.Face.title)
                        .accessibilityAddTraits(.isHeader)
                    Text(content.text)
                        .font(.body)
                        .foregroundStyle(.secondary)
                    if index == Self.pages.count - 1 {
                        Label("No account needed. Your house is kept "
                              + (model.store.isUsingCloud ? "in your own iCloud"
                                                          : "on this iPhone")
                              + ". Its photographs go nowhere else unless you turn on room "
                              + "naming.", systemImage: "lock")
                            .font(Theme.Face.note)
                            .foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Theme.Space.section)
            }
            .padding(.bottom, Theme.Space.section)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var rule: some View {
        Rectangle().fill(Theme.rule).frame(height: Theme.Weight.rule)
    }

    private var dots: some View {
        HStack(spacing: Theme.Space.snug) {
            ForEach(Self.pages.indices, id: \.self) { i in
                Capsule()
                    .fill(i == page ? Theme.measured : Theme.ink.opacity(0.2))
                    .frame(width: i == page ? 22 : 7, height: 7)
            }
        }
        .animation(.snappy, value: page)
        .padding(.vertical, Theme.Space.row)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Page \(page + 1) of \(Self.pages.count)")
    }

    private var actions: some View {
        VStack(spacing: Theme.Space.snug) {
            if !isLast {
                primary("Continue") { withAnimation { page += 1 } }
            } else if model.project.isSample {
                primary("Start my house") {
                    Task {
                        await model.newHouse(named: "My House")
                        finish()
                    }
                }
                Button { finish() } label: {
                    Text("Look around a sample first").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .controlSize(.large)
            } else {
                primary("Back to \(model.project.name)") { finish() }
            }
        }
        .padding(.horizontal, Theme.Space.section)
        .padding(.bottom, Theme.Space.row)
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).frame(maxWidth: .infinity) }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
    }

    private func finish() {
        UserDefaults.standard.set(true, forKey: Seen.tour)
        withAnimation { model.isShowingTour = false }
    }
}

/// What a person has already been shown. On the phone, not in the house: it is about them.
enum Seen {
    static let tour = "hasSeenTour"
    static let scanTips = "hasSeenScanTips"
    static let shared = "hasSharedAnExport"
    static let gettingStartedHidden = "hidesGettingStarted"
    static let noLaser = "hasNoLaserMeter"

    static func forgetEverything() {
        for key in [tour, scanTips, shared, gettingStartedHidden, noLaser] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}
