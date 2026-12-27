# HouseScan

An iPhone app that scans a house room by room with LiDAR, joins the rooms into a 3D model with
floor plans, and says how well it knows each dimension. Add readings from a laser measure and it
corrects the walls and shows what is still worth measuring.

- Scan with RoomPlan; rooms line up by the walls and doorways they share
- See the whole house, a floor or a single room in 3D
- An error estimate for every wall, split between the phone, the meter and the building
- Export USDZ, floor plans (PDF, SVG), a room inventory (PDF) and Sweet Home 3D
- Everything stays on the phone. Optional room-name suggestions use your own OpenRouter key, and ask first

![The house screen](screenshots/01-house.png)

(The screenshots show the sample house built into the app, from an earlier version.)

## Build

Needs Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen). Scanning needs an
iPhone or iPad with LiDAR; the rest runs in the simulator with the sample house.

```sh
make team TEAM=XXXXXXXXXX   # your Apple Developer team, kept out of git
make project                # generates HouseScan.xcodeproj
make test                   # core tests, on the Mac
```

`Sources/HouseScanCore` holds the geometry, solver and exporters, with no UIKit.
`App/HouseScan` is the SwiftUI app. [DECISIONS.md](DECISIONS.md) records why things are the way
they are.
