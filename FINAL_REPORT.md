# HouseScan — final report

An iPhone app that builds a dimensioned 3D model of a whole house from LiDAR scans plus
laser-meter readings, and — the part that makes it worth using — tells you how well it
actually knows each dimension, and which of the three things limiting that you can do
anything about.

Measured to **±1⅜″ at worst** across a 12-room, 3-level, 1,837 sq ft test house with every
wall measured; **±2¼″** from scanning alone. Four walls cannot reach ±1″ at all, and the app
says so and says why.

---

## 1. Per-phase summary

### Phase 0 — Foundations
Swift package `HouseScanCore` (pure logic, no UIKit), Xcode project generated from
`project.yml`, `Makefile` wrapping `xcodebuild`, git from the first commit with `.env`
ignored before anything was staged. Phantom-typed IDs (`ID<Wall>`, `ID<Room>`) so a room ID
can never be passed where a wall ID belongs. Swift 6 language mode with strict concurrency
throughout.

### Phase 1 — Capture and the canonical model
`RawRoomSnapshot` is a portable, `Sendable`, `Codable` copy of everything RoomPlan returns;
`CanonicalMapper` turns it into the app's own model. Raw captures are immutable once
written. **Deviation:** no `CapturedRoom` is touched outside `RoomPlanAdapter.swift`, which
is the only device-only file in the app. That is what lets the entire pipeline — mapping,
adjustment, export, accuracy — run and be tested on a Mac against synthetic rooms.

### Phase 2 — Measurement and OCR
`LaserReadingParser` reads a Bosch DLR130K segment LCD, repairing the glyph confusions text
recognition reliably makes on seven-segment displays (`8`/`B`, `0`/`O`/`D`, `5`/`S`, …) and
picking the current reading out of the meter's stack of previous ones. On-device Vision
first; the vision model is only asked when Vision is unsure, which is why the total spend is
five cents rather than five dollars.

### Phase 3 — The adjustment
Weighted least squares over shared corner nodes: Gauss-Newton with Levenberg-Marquardt
damping, dense Cholesky with an LU fallback. Walls are stored as centrelines; the laser
measures inside faces; `InsideDimensions` is the single place that conversion happens.
Inside corners are properly mitred at `halfThickness / sin(θ/2)` — summing inward normals is
only correct at 90°, and this house has 45° chamfers. Offsets and geometry are iterated to a
fixed point because the mitre depends on the answer.

### Phase 4 — Model research
Candidate models compared on the real review prompt and schema, against the real fixture.
Results in `MODELS.md`. **Total OpenRouter spend: $0.0514**, against a $0.50 cap.

### Phase 5 — Exports
USDZ, floor plans (PDF and SVG), a room inventory PDF, and Sweet Home 3D `.sh3d`. The PDF
writer and ZIP writer are written by hand — no third-party dependencies anywhere in the
project. `.sh3d` is validated automatically by loading it with **Sweet Home 3D's own
`HomeFileRecorder`** from the official jar: `make validate-sh3d` runs 23 assertions and
passes.

### Phase 6 — The error model *(added in response to your question)*
Three sources modelled separately from physics rather than assumed: LiDAR, the laser meter,
and the building. Covered in full in §3.

### Phase 7 — The app
Four tabs, SwiftUI, iOS 26 deployment target built against the iOS 27 SDK, Liquid Glass via
system components, and fourteen UI tests that drive it on a simulator. Covered in §4.

---

## 2. What was built, in numbers

| | |
|---|---|
| `HouseScanCore` | 11,234 lines of Swift |
| The app | 3,209 lines of Swift |
| Tests | 3,691 lines of Swift |
| Unit tests | **200, all passing** |
| UI tests | **14, all passing**, driving the real app on a simulator |
| Sweet Home 3D assertions | **23, all passing**, against the official jar |
| Third-party dependencies | **none** |
| OpenRouter spend | **$0.0514**, against a $0.50 cap |

---

## 3. Measurement error, laser error, and poor building practice

You asked for all three. They were not three before you asked — measurement error was
modelled, construction error only partly, and the two were confounded in a way that
misreported the second as the user's fault. They are now three independent models composed
into an `ErrorBudget`, and every wall in the app carries one.

### The phone's LiDAR

Direct time-of-flight, so the error is not one number:

- **Grows with range.** A constant term plus a term in range², fitting the sensor's published
  behaviour: about a centimetre at a metre, two to three at five.
- **Grows with obliquity** as `1/cos θ`, because a glancing beam averages its return over a
  larger patch. Clamped at 80°, past which the sensor returns nothing rather than something
  infinitely bad.
- **RoomPlan averages away the random part but not the bias.** A plane is fitted to thousands
  of samples; what survives is the sensor's own bias and the plane being pulled by skirting
  and furniture that are not the wall.
- **It does not measure corners at all.** It intersects two fitted planes, and the
  intersection is worse than either input by `√2/sin θ`. This single fact explains why
  RoomPlan's published *dimension* errors are centimetres while its *plane* errors are
  millimetres, and why a 45° chamfer is the hardest thing in a house to scan.
- **The world drifts.** ARKit's origin wanders as a random walk as you walk, so two rooms ten
  metres apart are placed relative to each other far less well than either is known
  internally. Relocalising against a saved world map removes most of it; aligning two rooms
  by hand is the worst option and is modelled as such.

**This bug was caught twice.** A unit test found me using the plane error where a wall length
was wanted in the *reporting*; driving the app found the same mistake still sitting in the
*solver's* weights. With it, an unmeasured house came out at ±1⅝″ against ±1⅜″ measured —
which would have made carrying a laser meter around pointless. Three tests now pin the gap
down, including one that fails if readings ever stop mattering.

### The laser meter

The published ±1.5 mm is the easy part, and it barely moves with range. What actually limits
a reading is aiming: **a beam off-square measures the hypotenuse and reads long, never
short**, by `d(1/cos α − 1)` — about 2.5 mm at four metres and two degrees off. Because it is
one-sided it is a bias, not noise, so repeating the reading does not average it away, and it
is folded in separately rather than treated as spread. Dark, glossy and glazed targets widen
the spread. The reference edge is treated as a blunder, not a tolerance: 145 mm, two orders
of magnitude past everything else here, which is why the app confirms it once with a diagram
before you take a single reading.

### Poor building practice

Rates, not constants, because trade tolerances are quoted per unit length. The default is a
quarter inch in ten feet for flatness (1/480), which is the common specification.

| Preset | Bow | Out of square | Thickness variation |
|---|---|---|---|
| New construction | 1/720 | 0.2° | 1.5 mm |
| **Typical** (default) | 1/480 | 0.4° | 3 mm |
| Older home | 1/240 | 1.0° | 8 mm |
| Poor or heavily altered | 1/120 | 2.0° | 15 mm |

Exposed in Settings, because no instrument can tell a 1950s lath-and-plaster house from last
year's extension, and the right figure differs by a factor of four.

**Lean is reported separately from the tolerance.** A reading pins a dimension at the height
it was taken, so the full floor-to-ceiling lean does not belong inside that dimension's
tolerance. This matters most in your cathedral rooms: a six-metre wall can be known to a
quarter inch at waist height and still be an inch wider at the ridge. Folding them together
would be pessimistic at the bottom and simply wrong at the top.

### How the three combine

The solve's covariance — `(JᵀWJ)⁻¹`, which the adjustment already forms every iteration and
was previously discarding — is the authoritative statement of *measurement* uncertainty. It
already knows that a wall with no reading of its own is well determined when the room beyond
it was measured. So the instrument terms **apportion** that figure between phone and meter
rather than adding to it; only construction is added on top, because the covariance knows
nothing about whether a wall is straight.

An earlier version added them, and wrongly told the user to go and re-measure a shared wall
the adjustment had already pinned down. A test now covers that case.

### The uncomfortable result, kept rather than hidden

With bow modelled as a rate, **a wall longer than about 20 feet cannot be known to ±1″ as a
single number in an ordinary house**, because it bows more than that by itself. Four walls in
the test house are in that position. They are reported with their real tolerance, attributed
to the building, listed under "Building limited" rather than as work to do, and the app
states the limit outright. A flat construction sigma would have let every wall pass. It would
have been a more comfortable number and a false one.

---

## 4. The app

| Tab | Answers |
|---|---|
| **House** | What is this house? Levels, floor plans, rooms, dimensions. |
| **Accuracy** | How well is it known, what should I measure next, what can I stop worrying about. |
| **Review** | What has this cost, and what do the free on-device checks say. |
| **Export** | What do I take away. |

**Design.** Colours are taken from the trade and carry meaning rather than decoration:
cyanotype blue for structure the laser has touched, survey-marker orange used for nothing
except "needs a reading", a quiet brown for "the building is the limit". Dimensions are set
in tabular figures so a column scans, imperial large with metric paired beneath. A hairline
down the left of each wall row is coloured by what limits that wall — the fastest way to read
a list of 53.

**The one bold element** is the error-budget bar. Segment widths are shares of the
*variance*, not of sigma, because that is how independent errors actually combine; a bar
drawn on sigma would badly understate the dominant source. A tick marks your target, so
whether a wall clears it is a glance rather than a calculation.

**The on-screen floor plan is a third renderer over the core's `PlanDrawing`**, alongside the
SVG and PDF ones. The plan in the app and the plan in the exported PDF are built by the same
code from the same model and cannot disagree about where a wall is. The 3D preview likewise
hands SceneKit the USDZ exporter's own output, so what you turn around on screen is
byte-for-byte what you would send someone.

**Security.** The OpenRouter key lives only in the keychain, `WhenUnlockedThisDeviceOnly`, is
never written into a project, an export, a log or the bundle, and the app is fully functional
without one. `.env` was never committed — verified against the whole history in §7.

---

## 5. Installing it

```bash
git clone <this repo> && cd HouseScan
brew install xcodegen          # if you do not have it
xcodegen generate              # writes HouseScan.xcodeproj
open HouseScan.xcodeproj
```

Then in Xcode: select the **HouseScan** scheme, choose your iPhone, and set your team under
*Signing & Capabilities* (the project is on automatic signing with an empty team, so it
builds for the simulator with no signing at all but needs your team for a device).

```bash
make test             # 200 unit tests
make validate-sh3d    # 23 assertions, using Sweet Home 3D's own jar
make check            # both
swift run housescan-samples samples    # writes every export into samples/
swift run housescan-samples accuracy   # per-wall error budget for the fixture
```

**Tools installed on this Mac during development**, none of which ship in the app:
Homebrew `openjdk` 27.0.1.1, and Sweet Home 3D 7.5 at `tools/SweetHome3D.jar` (47 MB),
git-ignored and downloaded on demand by the Makefile from SourceForge.

---

## 6. Device test checklist

Everything below needs a LiDAR iPhone and could not be verified here. The simulator has no
LiDAR and no camera, so scanning and OCR are the two things you must try yourself.

### Scanning
- [ ] A single room scans and appears in the list with sensible walls and openings.
- [ ] Walking through a doorway into a second room keeps the two in one coordinate frame
      (check the plan: the shared wall should be one wall, not two parallel ones).
- [ ] Backgrounding the app mid-scan and returning does not corrupt the room.
- [ ] A room with a 20-foot cathedral ceiling scans, and the ceiling is shown as a range.
- [ ] An L-shaped or chamfered room keeps its corners rather than being squared off.
- [ ] A stairwell scans, and the stair appears under "Between levels" with a riser count.

### Measuring
- [ ] The reference-edge question appears once, before the first reading, with the diagram.
- [ ] Pointing the camera at the DLR130K's display reads the number live.
- [ ] A reading in feet-and-inches mode is read correctly, not silently taken as metres.
- [ ] A deliberately wrong reading (aim at the wrong wall) is flagged as a conflict, and the
      message offers both explanations rather than blaming you.
- [ ] The photo of the display is kept and is reachable from the measurement.
- [ ] Typing a reading by hand works when the camera cannot read the screen.

### Accuracy
- [ ] After scanning only, Accuracy reports roughly ±2″ and lists most walls as to-measure.
- [ ] After measuring a room, its walls move to building-limited and the figure drops.
- [ ] Changing the construction preset in Settings changes the tolerances but **not** a
      single dimension.

### Storage and export
- [ ] The project appears in Files under iCloud Drive → HouseScan.
- [ ] It survives force-quitting and relaunching.
- [ ] Each export opens: USDZ in Quick Look, the PDFs in Files, the `.sh3d` in Sweet Home 3D.
- [ ] The share sheet offers AirDrop and Mail for each.

### Keys and cost
- [ ] Adding a key in Settings shows "stored"; removing it shows "not set".
- [ ] With no key, every tab still works and Review says so plainly.
- [ ] After a review pass, the ledger shows a cost and the running total matches.

---

## 7. `.env` was never committed

```
$ git log --all --name-only --pretty=format: | grep -c '^\.env$'
0
```

Zero occurrences across every commit on every branch. `.env` was added to `.gitignore` before
the first commit. The key was read only via `set -a && . ./.env` in a subshell, or parsed in
Python, and was never printed, echoed, logged, or written into a source file, fixture, test
output, report or the app bundle.

---

## 8. Known limitations

1. **Scanning is unverified on hardware.** Everything downstream of `RawRoomSnapshot` is
   tested thoroughly against synthetic rooms; the RoomPlan adapter itself is compile-checked
   only. This is the single biggest risk and the reason for §6.
2. **The geometry cannot represent a bowed or leaning wall.** Walls are straight segments
   extruded vertically, one thickness each, and a level is one elevation. Construction error
   therefore appears only as a *tolerance*, never as shape. A figure is the distance near
   where the reading was taken, ±the stated amount — not a guarantee about the whole wall.
   The inventory PDF says this in as many words.
3. **Sloping floors are not modelled.** `floorLevelPerUnitSpan` exists in the error model but
   nothing consumes it, because a level has a single elevation.
4. **Multi-level registration is modelled but not solved.** Levels are adjusted
   independently; vertical connections are checked for plausibility (riser counts against the
   gap between floors) but do not constrain the solve.
5. **The exterior shell is out of scope**, as agreed. The data model accepts an "Exterior"
   level — `Level` is just a named elevation with rooms — so adding it later needs no
   migration.
6. **The review pass is wired but lightly exercised.** The prompt, schema, cost ledger and
   budget cap are all built and tested; only $0.05 of real traffic has gone through it.
7. **No iPad-specific layout.** The app runs on iPad (the target allows it) but is laid out
   for a phone.

## 9. What I would do next, in order

1. **Scan your actual house** and work through §6. Everything else is speculation until that
   happens.
2. **Constrain the levels to each other.** Stairwells and double-height spaces appear on two
   levels and currently only cross-check; making them shared nodes in one solve would tighten
   the whole building and is a natural extension of the existing corner graph.
3. **Measure a wall at two heights** and let the model express the lean rather than only
   quoting it. `CeilingSurface` is the precedent for how a wall would stop being a line.
4. **Calibrate the error model against your house.** The LiDAR constants come from published
   evaluations of the sensor, not from your phone. A dozen walls measured twice would let the
   app fit its own `constructionSigma` instead of asking you to pick a preset.
