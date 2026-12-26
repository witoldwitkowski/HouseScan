# Decisions

Every choice made without asking, why it was made, and what else was considered.
Newest phase last.

---

## Phase 0 — API check and project setup

### D1. Toolchain is newer than the prompt assumed: Xcode 27.2 / iOS 27.2 SDK

**Found:** `xcodebuild -version` reports Xcode 27.2, and the only installed iOS SDK is 27.2.
Swift is 6.4.2. The prompt asked for "the current iOS SDK (iOS 26+)".

**Decision:** Deployment target is **iOS 26.0**, built with the iOS 27.2 SDK. That satisfies
"iOS 26+" while running on the current toolchain, and keeps the app installable on a device
that has not been updated to 27.

**Alternatives:** Target iOS 27 (rejected: no benefit, and it would refuse to install on an
iOS 26 phone). Target iOS 18 (rejected: the prompt asks for 26+).

**Consequence:** `Package.swift` needs `swift-tools-version: 6.2`, because `.iOS(.v26)` was
only added to `PackageDescription` in 6.2.

### D2. RoomPlan API verified against the SDK, not from memory

The prompt asked for the current API to be checked rather than recalled. Rather than rely on
documentation, the **actual Swift interface** shipped in the SDK was read:

```
$(xcrun --sdk iphoneos --show-sdk-path)/System/Library/Frameworks/RoomPlan.framework/
  Modules/RoomPlan.swiftmodule/arm64e-apple-ios.swiftinterface
```

What it confirms, and what the design relies on:

| API | Status in iOS 27.2 SDK | Used for |
| --- | --- | --- |
| `CapturedRoom` | `Codable`, `Sendable`. `walls`, `doors`, `windows`, `openings`, `objects`, `identifier`; `floors`, `sections`, `story`, `version` from iOS 17 | Raw capture, stored immutably |
| `CapturedRoom.Surface` | `category`, `confidence`, `completedEdges`, `dimensions`, `transform`, `identifier`, `story`, `curve`, `parentIdentifier`, `polygonCorners` | Walls and openings |
| `Surface.parentIdentifier` | iOS 17+, `UUID?` | **The host wall of a door or window** — no nearest-wall guessing needed when it is present |
| `Surface.dimensions` | `simd_float3` | `x` = width along the surface, `y` = height, `z` = thickness |
| `Surface.Category` | `wall`, `opening`, `window`, `door(isOpen:)`, `floor` | Opening kinds |
| `CapturedRoom.story` | iOS 17+, `Int` | Level assignment |
| `CapturedRoom.Section.Label` | `livingRoom`, `bedroom`, `bathroom`, `kitchen`, `diningRoom`, `unidentified` | Room category seeding |
| `RoomCaptureSession.init(arSession:)` | iOS 17+ | **Sharing one ARSession across consecutive rooms** |
| `RoomCaptureView.init(frame:arSession:)` | iOS 17+ | Same, for the coached UI |
| `RoomCaptureSession.stop(pauseARSession:)` | iOS 17+ | Ending a room **without** tearing down tracking, so the next room shares coordinates |
| `StructureBuilder(options:).capturedStructure(from:)` | iOS 17+, `async throws` | Merging rooms into a `CapturedStructure` |
| `RoomCaptureSession.isSupported` | static `Bool` | Gating the scan UI on hardware |
| `CapturedRoom.USDExportOptions` | `.parametric`, `.mesh`, `.model` | Raw USDZ export alongside the canonical one |

This matches the multi-room approach the prompt described, so no deviation was needed:
consecutive rooms run on one continuous `ARSession`, then `StructureBuilder` merges them.

### D3. The canonical model does not depend on RoomPlan — a portable capture seam

**Problem:** `CapturedRoom` and every nested type expose **only** `init(from: Decoder)` and
`encode(to:)`. There is no public memberwise initializer, so a `CapturedRoom` cannot be
constructed in code. It can only come from a real LiDAR scan or be decoded from JSON whose
exact private key layout is not documented (`transform` is a `simd_float4x4`, so the Codable
conformance is hand-written, and its shape cannot be assumed).

Guessing that JSON shape would have put the one thing that cannot be tested on a Mac — the
capture mapping — at the bottom of everything else.

**Decision:** a **portable capture seam**. `RawRoomSnapshot` / `RawSurface` / `RawObject` in
`HouseScanCore` mirror exactly the `CapturedRoom` fields the canonical mapping needs, as
plain `Codable` value types with public initializers. On device, a thin iOS-only adapter
(`CapturedRoom+Snapshot.swift`, ~60 lines, compile-checked against the real framework)
converts `CapturedRoom` into `RawRoomSnapshot`. Everything downstream — mapping, the
correction solver, review payloads, every exporter — consumes the snapshot.

**Why this is better than fixtures shaped like `CapturedRoom`:**

- The whole pipeline is testable on the Mac with `swift test`, in well under a second, with
  no simulator and no device.
- The one piece that genuinely needs the device shrinks to a field-by-field copy.
- The immutable raw capture is *still* stored as RoomPlan's own `CapturedRoom` JSON
  (`Codable`, so it round-trips exactly), satisfying "raw captures stay immutable so
  corrections can be re-run". The snapshot is stored next to it.

**Alternatives considered:** reverse-engineer the `CapturedRoom` JSON shape by iterating on
decoder errors in a simulator test. The coding keys do match the property names (confirmed
from the strings in the simulator runtime binary), but the nested encodings for
`simd_float4x4`, `Category` and `Confidence` would each need discovering, and a guess that
drifts with an OS update would fail silently. Rejected as a fragile foundation; the adapter
is checked by the compiler instead.

**Note:** RoomPlan *does* link against the simulator SDK, so the iOS test target can still
exercise the adapter's types; only a real scan can produce a `CapturedRoom` instance.

### D4. Pure logic lives in a local Swift package, not the app target

`HouseScanCore` builds for macOS **and** iOS. The app is a thin SwiftUI layer over it.

**Why:** the full non-device suite runs with `swift test` in ~0.05 s, so the solver and the
exporters are developed against a real test loop instead of a simulator boot. It also forces
the geometry to stay free of UIKit.

**Consequence:** exporters use only cross-platform API — CoreGraphics for PDF, hand-written
text generation for SVG and the Sweet Home 3D XML, and a small ZIP writer. No UIKit, no
third-party dependency.

### D5. No third-party dependencies

Nothing is pulled in. The two things that might have justified a dependency:

- **Linear algebra** for the correction solver: a level is at most a few hundred unknowns, so
  a dense Cholesky with an LU fallback (`LinearAlgebra.swift`, ~90 lines) is ample. Accelerate
  was considered but adds a platform-specific path for no measurable gain at this size.
- **ZIP writing** for `.sh3d` and `.usdz`: both formats need a plain store-method ZIP, which
  is about 120 lines. A dependency for that is not warranted.

### D6. Development tools installed on the Mac (not in the app bundle)

- `xcodegen` (already present via Homebrew) generates `HouseScan.xcodeproj` from
  `project.yml`, so the project file is reviewable and regenerable rather than a merge
  hazard. Run `make project`.
- `openjdk` and the Sweet Home 3D jar are used in Phase 5 to validate generated `.sh3d`
  files with Sweet Home 3D's own reader. Listed in `PROGRESS.md`.

### D7. Wall geometry is stored as a centreline, with inside faces derived

**Decision:** `WallGeometry` holds the wall's **centreline** plus height and thickness. Inside
faces are computed (`InsideDimensions`).

**Why it matters:** a laser reading is inside corner to inside corner, but the model's natural
shared representation is the centreline — a wall between two rooms is one wall, and both rooms
must agree on it. On a 4½″ stud wall the difference between centreline length and inside
length is 4½″ over the wall, which is more than the ±1″ the app is built to achieve. Modelling
it explicitly is the difference between hitting the target and missing it by an inch and a
half per wall.

`InsideDimensions` is the single place that conversion happens, so the number shown to the
user, the number sent to the reviewing model, and the number a reading is compared against
can never drift apart.

### D8. Shared walls resolve to one centreline, not two walls a thickness apart

A wall between two rooms is one physical wall. Both rooms keep their own `Wall` record (so
each room's openings and labels stay its own), but the correction drives both records onto a
single centreline; each room's interior face is then placed half a thickness to its own side
by the inside-corner offsets.

In practice the corner graph's snap tolerance (30 cm) already merges the two scans' views of
a shared wall, which handles ordinary stud and foundation walls. An explicit constraint covers
walls thicker than that tolerance.

### D9. Correction unknowns are shared corner nodes, not free wall endpoints

**Decision:** the solver's unknowns are the positions of **corner nodes**; walls reference two
nodes.

**Alternative rejected:** four unknowns per wall (both endpoints free). That lets a correction
pull a corner apart, needing extra constraints to stitch it back, and roughly doubles the
problem size. Sharing nodes makes corner closure structural rather than something the solver
has to be persuaded into, and makes "walls that don't close" impossible to produce.

### D10. Soft shape constraints are expressed in metres, and are weaker than the capture

The squareness and parallelism nudges multiply the direction dot/cross product by the shorter
wall's length, turning a dimensionless angle into a displacement in metres. Their sigmas
(20 cm, 25 cm) are deliberately **looser** than the capture anchor (5 cm), which is in turn far
looser than a laser reading (3 mm).

**Why:** the prompt asks to keep near-90° corners square "unless diagonals say otherwise". With
the sigmas expressed in comparable units and ordered this way, that falls out:

- A laser diagonal overrides everything, by two orders of magnitude.
- The capture overrides the squareness nudge, so the genuinely skewed bathroom in the fixture
  keeps its skew (verified by test: its corner angles change by under 2°).
- On a room that is square to within scan noise, the nudge gently cleans it up.

An earlier version used a dimensionless sigma of 0.02, which made squareness *stronger* than
the capture and quietly straightened the skewed room. Caught by test.

### D11. Conflicting readings: two checks, and an honest statement of the limit

The prompt asks that a reading conflicting with the others be "flagged as a likely
mis-measurement rather than silently absorbed". Three approaches were tried:

1. **Residual against a robust spread of the other residuals.** Works when readings are
   over-determined. Fails completely in the common case: four wall lengths and one diagonal
   *exactly* determine a quadrilateral, so a single wrong reading leaves no residual at all —
   the room simply reshapes to fit.
2. **Leave-one-out prediction.** For each reading, re-solve without it and compare. Measured
   on the fixture, this gave 1″–3.6″ deviations on readings that were all *correct*, and
   produced seven false positives on clean data. The reason is structural: removing a reading
   from an exactly-determined room leaves the prediction to fall back on the capture, so the
   "deviation" is just the capture's own error. Discarded, and the ~20 extra solves per level
   with it.
3. **Adopted: two independent checks.**
   - **Contradiction** — the adjustment could not satisfy the reading (residual past the
     meter's precision, ⅛″). Catches genuinely over-determined disagreements, including two
     readings of the same wall.
   - **Implausible against the capture** — the reading demands a change larger than RoomPlan
     could plausibly be wrong by on one span (4″). This is what catches the exactly-determined
     case, and it is the right signal: a wrong target, feet read as metres, or the wrong
     reference edge all produce errors far larger than 4″, whereas a real house being 4″ out
     over one wall is not what a scan gets wrong.
   - Repeated readings of one scalar (ceiling height, thickness, opening size) that disagree
     by more than ¼″.

**Stated limit:** a single wrong reading in an exactly-determined room, wrong by only an inch
or two, is not detectable by any method — there is no redundancy to detect it with. The app
does not pretend otherwise; the review asks for a second diagonal when it wants certainty.
This is recorded as a known limitation rather than papered over.

### D12. Openings hold a relative offset through a correction

Openings are not solver unknowns. After a solve, each opening's offset along its host wall is
rescaled by the wall's length ratio, so a door on a wall that grew an inch moves
proportionally instead of being left stranded or pushed past the end. Verified by test.

### D13. Phantom-typed identifiers

`ID<Wall>`, `ID<Room>` and friends wrap a `UUID` with a phantom type parameter, so a wall
identifier cannot be passed where a room identifier is expected. Costs nothing at runtime
(it encodes as a bare UUID string) and removes a whole class of mistake from a model with
seven kinds of identifier.

## D14 — Ceilings are a surface, not a number

**What.** `Room.ceiling` holds a `CeilingSurface`: `flat`, `shed`, `gabled` (a ridge with
two slopes) or `hipped`. Everything downstream — wall tops, the ceiling mesh, room volume,
the review payload — asks it for `height(at:)` rather than reading a single number.

**Why.** A great room with a twenty-foot cathedral ceiling is not describable by one height.
Worse, the walls under it are not rectangles: a gable wall is a pentagon whose top rises to
a peak. Treating ceiling height as a scalar would have produced walls clipped flat at either
eight feet (leaving a hole up to the roof) or twenty (burying the eaves in solid wall), and a
room volume out by a factor of two. RoomPlan itself reports a gable wall as one tall
rectangle, so the slope has to be measured or entered; it cannot be recovered from the scan.

**Alternatives.** Per-wall `heightAtStart`/`heightAtEnd` was simpler but cannot express a
wall that crosses the ridge, and leaves neighbouring walls free to disagree about the same
ceiling. A full triangulated ceiling mesh is more general but has nothing a laser can
measure: there is no reading that pins down an arbitrary surface, whereas an eave height and
a ridge height pin down all four cases here.

**Known limit.** Given only an eave and a ridge reading, the solver has to guess between a
gable and a hip: it picks a gable along the long axis when the room is more than 15% longer
one way, and a hip otherwise. That is a default, not a measurement. The room editor should
let the user set the shape and the ridge direction directly, and the review prompt asks for a
reading at a third point when the ceiling is not flat.

## D15 — Inside corners are mitred, not summed

**What.** `InsideCornerOffsets` finds the inside corner by intersecting the two offset wall
faces, rather than adding each wall's inward normal times half its thickness.

**Why.** The two agree at exactly 90 degrees and nowhere else. The mitre distance at an
interior angle θ is `halfThickness / sin(θ/2)`; the sum is only ever `halfThickness · √2`.
At the 135-degree corner a 45-degree chamfered bay makes, the sum is out by more than half an
inch per corner — a quarter of the whole ±1 inch budget, spent on arithmetic. The assessor's
plan that prompted this has chamfers, insets and re-entrant corners throughout, and the error
appeared on exactly those walls.

**Alternatives.** Keeping the sum and widening the tolerance was rejected: the target is ±1
inch and this was consuming a quarter of it before any real measurement error. Capping is
retained for degeneracy only: a corner sharper than about 15 degrees would mitre absurdly far
in, so the offset is capped at eight half-thicknesses.

## D16 — The offsets and the geometry are solved to a fixed point together

**What.** The position solve runs up to five times. After each pass the inside-corner offsets
are recomputed from the geometry that pass produced, and the solve repeats until the offsets
move less than 0.1 mm (usually two or three passes).

**Why.** The mitre depends on the *angle between* the walls at a corner, and the solve
changes those angles. Freezing the offsets at the scanned geometry — which is what the code
did when corners were only ever square — left a bias of up to an inch, and on the irregular
first floor the solve stopped converging at all, hitting the 60-iteration cap with a 1.6 inch
worst residual. With the outer loop the same floor converges in 6 iterations at 0.017 inches.

**Alternatives.** Differentiating the offsets inside the Jacobian would converge faster but
means hand-deriving the mitre's derivative with respect to four node positions, which is a
great deal of error-prone algebra for a loop that costs three extra solves of a problem that
takes milliseconds.

## D17 — Inward normals come from the outline, not the centroid

**What.** Whether a wall's normal points into the room is decided by testing a probe point
against the room's outline polygon, not by comparing against the room centroid.

**Why.** In an L-shaped or U-shaped room the centroid can lie in the notch — outside the room
entirely. Every wall on the far side of the L then gets an inverted normal, so its thickness
is applied outwards and the inside dimensions are wrong by a full wall thickness, about 4½
inches. This was the cause of a 4 inch worst residual and nine spurious conflicts on the
first floor once the L-shaped great room was added to the fixture. The centroid test is kept
only as a fallback for a room whose outline will not close.

## D18 — Stairs and double-height spaces are modelled explicitly

**What.** `Project.verticalConnections` holds `VerticalConnection` values linking a room on
one level to a room on the level above, as a `stair`, `openToBelow` or `hatch`. Rooms carry
`floorIsOpen` and `isOpenToBelow`, and a room with either gets no floor slab in the exports.

**Why.** Without it a staircase is invisible: the upper level gets a floor slab straight
across the stairwell, so the model shows no route between storeys and the floor plans show a
solid floor where the stair is. The riser count also gives a free consistency check on the
floor-to-floor height — `stairConsistencyWarnings()` catches a level whose elevation is
wrong, which is otherwise very easy to miss and corrupts every height in the model.

**Alternatives.** Inferring the connection from footprint overlap alone is what
`FixtureBuilder.inferVerticalConnections` does for the fixture, and the app will offer it as
a suggestion, but it cannot distinguish a stairwell from a cupboard that happens to sit above
another cupboard, so the model stores the user's answer rather than re-guessing.

## D19 — USDZ is written as USDA text in our own ZIP container

**What.** `USDZExporter` emits USDA text and `ZipWriter.usdz` packs it with 64-byte aligned,
stored (uncompressed) entries.

**Why.** USDA is readable, so a wrong coordinate can be found by eye and asserted on in a
unit test; a binary writer's output could not be. It also keeps the named groups —
Structure, Floors, Ceilings, Furniture — under our control, which the brief requires, and
makes the output byte-deterministic between runs. The same `ZipWriter` serves `.sh3d`.

**Alternatives.** ModelIO would have to run on-device and gives no control over prim naming
or grouping, and nothing about it is testable on macOS. glTF can be produced later by
conversion from the USDZ.

## D20 — The floor plan is built once and rendered twice

**What.** `FloorPlanExporter` produces a `PlanDrawing` — a list of polygons, lines, arcs and
text — which `SVGRenderer` and `PDFPlanRenderer` each turn into their own format.

**Why.** The SVG and the PDF have to show the same house. Writing the plan out separately
for each format means a fix to one silently leaves the other wrong, and nobody finds out
until somebody builds from the wrong drawing. With one drawing there is nothing to keep in
step.

**Alternatives.** Rendering the SVG and converting it to PDF would need an SVG renderer;
Core Graphics could draw both but cannot be tested on macOS against the same code path the
phone runs, and produces no SVG at all.

## D21 — The PDF writer is written by hand

**What.** `PDFWriter` emits PDF 1.4 directly: objects, content streams, a cross-reference
table.

**Why.** It is a few hundred lines of a well-documented format, every byte of it testable on
macOS, against no dependency. Core Graphics would tie the exporter to a platform API that
unit tests cannot exercise the same way the device does.

**Known limit.** Helvetica advance widths are approximated rather than taken from the AFM
tables, so centred text can be a couple of percent off centre. Exact metrics would mean
embedding the tables for no visible gain at plan scale. Characters outside WinAnsiEncoding —
prime marks, the eighths — are spelled out (`14' 4 1/8"`), because emitting them raw renders
as something else entirely.

## D22 — The .sh3d format was taken from Sweet Home 3D, not from its DTD

**What.** `SweetHome3DExporter` writes no `<!DOCTYPE>` and uses `version='7400'`.

**Why.** Both were found by building a known home with Sweet Home 3D's own model classes,
saving it, and reading the file back (`Tools/sh3d-validate`). Neither is in the published
DTD, and both are necessary:

- Emitting the DOCTYPE makes the file **unloadable**. Sweet Home 3D's parser then fetches
  `http://www.sweethome3d.com/SweetHome3D.dtd`, which does not itself parse: it has a stray
  semicolon in `dimensionLine`'s `endMarkSize` and `CADATA` for `CDATA` in `camera`. The
  error reads "The markup declarations ... must be well-formed", which looks like a fault in
  the file being loaded and is not. This cost a full debugging cycle and is why the
  validation runs against the real jar rather than against a schema.
- `7400` is the **format** version. Sweet Home 3D 7.5 writes `7400`, not `7.5`.

Lengths are centimetres and the plan's y axis points south, both confirmed the same way.

**Known limit.** Sweet Home 3D can slope a wall's top from one end to the other but cannot
express a wall that rises to a peak in the middle. A gable wall is therefore written at ridge
height and the room carries a label describing the real ceiling. A shed ceiling exports
exactly, via `heightAtEnd`.

## D23 — A ceiling reading never flattens a ceiling known to slope

**What.** When a room already has a sloped ceiling and only an eave height is measured, the
solver shifts the whole surface to match the reading and keeps the slope, rather than
replacing it with a flat ceiling at that height.

**Why.** Found by the Sweet Home 3D validation: the twenty-foot great room was exporting at
seventeen feet. A single reading taken at the wall says nothing whatever about the ridge, so
treating it as the ceiling height discards the most distinctive thing about the room on the
strength of a measurement that does not bear on it. A ridge reading, when there is one, is
used directly.

## D24 — Measurement error and construction error are tracked separately

**What.** `SolverWeights.constructionSigma` (default ¼″) describes how far a real wall
departs from the straight vertical plane the model draws: bow along its length, lean out of
plumb, uneven thickness. It sits alongside `laserSigma` (3 mm), which describes the meter.
Every wall gets a `WallAccuracy` carrying both, added in quadrature, with a 95% interval and
a `limitedBy` verdict of `.measurement`, `.construction` or `.both`.

**Why.** The two were confounded, and the confusion had three visible consequences.

1. **The report claimed an accuracy it had not established.** `meetsAccuracyTarget` was
   `worstResidual ≤ ⅛″` — a goodness-of-fit statistic. A room measured once agrees with
   itself perfectly and is barely known at all. It now asks the different question of how far
   each dimension could actually be out, and `readingsAreConsistent` carries the old meaning
   under an honest name.
2. **The solver blamed the user for the house being crooked.** Any residual over ⅛″ was
   reported as "a likely mis-measurement". But a stud wall bows a quarter of an inch over
   sixteen feet, so two perfectly good readings taken at different heights legitimately
   disagree by more than that. The threshold is now `2√(laserσ² + constructionσ²)`, and
   where a reading really is unsatisfiable the message offers both explanations.
3. **Nothing said where more work would help.** The covariance tells you: a wall limited by
   construction is as good as it will ever get, and another reading is wasted effort.

**How the uncertainty is obtained.** With `weight = 1/σ`, the normal matrix `JᵀWJ` the solve
already forms every iteration *is* the Fisher information, so its inverse is the covariance
of the fitted node positions. A wall's inside length is a function of two of those positions,
so its variance is `gᵀΣg` — standard propagation, no new machinery. The solve was discarding
the matrix; it is now rebuilt once at the answer. This falls out correctly: on the fixture, a
kitchen stripped of every reading shows ±3.45″ on its far wall but ±0.52″ on the wall it
shares with the measured living room next door, because the covariance carries information
through the shared geometry.

**What is still not modelled.** The geometry cannot *represent* a bowed or leaning wall —
walls are straight segments extruded vertically, one thickness each, and a level is a single
elevation. Construction error therefore appears only as a tolerance on each dimension, never
as shape. The inventory report says so in as many words, because a figure quoted without that
caveat invites someone to treat a plan dimension as true everywhere along the wall. Modelling
bow properly would need readings at several points along a wall and a curved wall type;
`CeilingSurface` is the precedent for how that would be done if it is ever wanted.

**Alternatives.** Widening `laserSigma` to swallow construction error was rejected: it would
have produced the same total tolerance while making the solver trust good readings less, and
it would still have had nothing to say about which walls are worth re-measuring.

## D25 — Three error sources, modelled separately and from physics

**What.** `LiDARErrorModel`, `LaserErrorModel` and `ConstructionErrorModel`, composed by
`MeasurementErrorAnalysis` into an `ErrorBudget` of four terms (the three instruments plus
what the fit leaves). Every wall carries one.

**Why each is its own model rather than a constant.**

*LiDAR.* Time-of-flight error is not one number. It grows with range — roughly a centimetre
at a metre, two to three at five, which fits a constant plus a range-squared term — and with
obliquity as `1/cos θ`, because a glancing beam averages its return over a larger patch.
RoomPlan then fits a plane to thousands of samples, which removes most of the random part
but none of the bias. **And it does not measure corners at all**: it intersects two fitted
planes, and the intersection is worse than either input by `√2/sin θ`. That single fact
explains why RoomPlan's published *dimension* errors are centimetres while its *plane* errors
are millimetres, and why a 45° chamfer is the hardest thing in a house to scan. Modelling
only the plane error would have flattered the scan by a factor of two and understated exactly
the irregular rooms this house is full of. Finally ARKit's origin drifts as you walk, as a
random walk, so two rooms ten metres apart are placed relative to one another far less well
than either is known internally.

*Laser.* The published ±1.5 mm is the easy part and barely moves with range. What actually
limits a reading is aiming: a beam off-square measures the hypotenuse and reads **long, never
short**, by `d(1/cos α − 1)` — about 2.5 mm at four metres and two degrees. Because it is
one-sided it is a bias, and repeating the reading does not average it away, so it is folded
in separately rather than treated as noise.

*Construction.* Rates, not constants, because trade tolerances are quoted per unit length: a
quarter inch in ten feet for flatness, which is 1/480. Four presets from new construction to
poor, exposed as a user setting, because the right figure for a 1950s lath-and-plaster house
is not the right figure for last year's extension.

**The decomposition, and why the instruments do not simply add.** The solve's covariance is
the authoritative statement of measurement uncertainty: it already knows that a wall with no
reading of its own is well determined when the room on the other side of it was measured. So
the instrument terms *apportion* the fit sigma between scan and meter rather than adding to
it; only construction is added on top, because the covariance knows nothing about whether a
wall is straight. An earlier version added them, which wrongly told the user to re-measure a
shared wall the solve had already pinned down.

**Lean is reported separately from the tolerance.** A reading fixes a dimension at the height
it was taken, so the full floor-to-ceiling lean does not belong in that dimension's tolerance.
It is reported as its own figure, which matters most in the cathedral rooms: a six-metre wall
can be known to a quarter inch at waist height and still be an inch wider at the ridge.
Folding the two together would be pessimistic at the bottom and wrong at the top.

**The uncomfortable consequence, kept rather than hidden.** With bow modelled as a rate, a
wall longer than about twenty feet cannot be known to ±1″ as a single number in an ordinary
house, because it bows more than that. Four walls in the fixture are in that position. They
are reported with their real tolerance and attributed to the building, and the report states
the limit explicitly. The alternative — a flat construction sigma that let every wall pass —
would have been a more comfortable number and a false one.

## D26 — The error budget is the app's organising idea, not a detail screen

**What.** The Accuracy tab is a peer of the house itself, and every wall row everywhere in
the app carries a stacked bar showing which of the three sources limits it. Segment widths
are shares of the *variance*, not of sigma.

**Why.** Every other scanning app shows you a model and leaves you to guess how much to
trust it. Knowing a figure is ±1⅜″ and that measuring again will not improve it is more
useful than the figure alone — it is the difference between a measurement and a number.
Variance shares rather than sigma shares because independent errors add in quadrature: a
bar drawn on sigma shows a 10 mm source and a 3 mm source as roughly 3:1 when the second
contributes under a tenth of the doubt. Drawing it the easy way would systematically
understate the dominant source, which is exactly the thing the bar exists to show.

**Alternatives.** A single "confidence: high/medium/low" badge — rejected as uselessly
vague, and it would hide the one actionable distinction. A number with no breakdown —
rejected because the user cannot then tell a wall worth re-measuring from one that is as
good as it will ever get.

## D27 — Three renderers over one drawing, never three drawing functions

**What.** `PlanDrawing` is a list of primitives in page coordinates. `SVGRenderer`,
`PDFRenderer` and the app's `PlanCanvas` each walk it. The 3D preview hands SceneKit the
USDZ exporter's own bytes rather than building its own geometry.

**Why.** A plan on screen that disagreed with the exported PDF about where a wall is would
be worse than having no plan on screen. Sharing the model but not the drawing code was the
obvious cheaper option and is exactly how that drift starts.

**Alternatives.** A SwiftUI-native plan view reading the model directly — rejected: it
would have been less code today and a second source of truth forever.

## D28 — `LengthFormatter` renamed to `DimensionFormatter`

**What.** The core's formatter is now `DimensionFormatter`.

**Why.** Foundation has a `LengthFormatter` class. On iOS the two are ambiguous at every
use site inside a view, and the error message does not say so clearly.

## D29 — `isNumber` is not a digit test

**What.** Everywhere a character is tested before being fed to `Double(_:)` or into a USD
prim name, the test is `isASCII && isNumber`.

**Why.** Swift's `Character.isNumber` is true for "½", "²" and "٣". A UI test parsing
"±1 ⅜″" silently read it as zero, because the fraction was consumed as a digit and then
failed to convert. The same trap sat in the laser OCR parser, where it would have dropped a
recoverable reading, and in the USD identifier sanitiser, where a room called "Bedroom ½"
would have produced a prim name no reader will accept. The UI test found a real bug in
production code, which is the argument for having written it.

## D30 — The app is a field book, not a settings screen

**What.** The app is set on paper rather than the system's blue-grey, and its structure is
carried by ruled lines rather than by cards. `Theme.paper` grounds every screen;
`Theme.vellum` is reserved for drawings. Sections are a name over a heavier rule; entries
are full-width rows separated by hairlines. No container has a border or a shadow.

**Why.** The first version was default SwiftUI with a considered palette bolted on: inset
grouped lists, white rounded cards at one radius, iOS grey behind everything. It was
competent and it was anonymous — nothing about it said the subject was measured drawings.
A drawing encodes hierarchy in **line weight**, so using rule weight for hierarchy is both
distinctive and literally correct for the trade. It also removes a whole class of visual
noise: five identical rounded rectangles per screen became five entries on a page.

**No serif anywhere**, despite the paper ground inviting one: technical lettering is a sans
(ISO 3098, and every title block ever drawn), so a serif display face would be wrong for
the subject. The type scale does the work instead — a readout, a title, a section name, a
row, a note, a caption, and nothing between them.

**Alternatives.** Keeping the card chrome and only adjusting colour — rejected as the thing
that made it anonymous in the first place. A blueprint-dark ground throughout — rejected:
the content is dense numeric tables, which want a light ground, and the plans are black
ink.

## D31 — Colour marks what you can act on, never what is merely true

**What.** Survey orange means, and only means, "measuring this would help". A wall that
misses the target because the building itself limits it is lettered in the building's
brown, not in orange — including the whole-house figure at the top of the Accuracy screen.
A finished room gets a tick, not a green chip.

**Why.** Three separate places had got this backwards. The house headline was orange while
the sentence beneath it said "4 are as good as they can get", so the colour contradicted
the words. Every completed room carried a saturated green chip, which put the loudest mark
on the screen next to the one state that asks nothing of the reader. And each wall row's
tolerance was orange whenever it missed target, regardless of whether a reading could do
anything about it.

**Alternatives.** Colouring the tolerance by the full three-way breakdown — rejected: a
wall limited by the phone *and* the building is still worth measuring, and lettering it
slate would read as "no action" when the opposite is true. The hairline beside each row
keeps the three-way distinction; the figure answers the simpler question.

## D32 — The drawing is the hero, and it does not invert at night

**What.** The House tab opens on the level plans as a set of sheets you page through on
trace paper, with a title block of three facts beneath. `Theme.vellum` is the one colour
in the app that does not follow the system appearance.

**Why.** The screen used to open with a big number, a small label and supporting stats,
which is the most generic hero there is and says nothing about the subject. A house is a
thing you know the shape of. Making the plan adaptive looked right for about a minute and
then made the walls vanish: a plan is drawn in black ink, so a dark sheet erases it. A
drawing does not invert at night any more than a photograph does — in the dark it reads as
a lit sheet laid on the table, which is both correct and better-looking than the
alternative.

## D33 — A scroll view where a List was fought

**What.** Accuracy, Review, Export and the room detail are `ScrollView` + `LazyVStack`,
not `List`.

**Why.** None of them uses list behaviour — no selection, no swipe actions, no editing —
and `List` insists on drawing its own surface under each section, which is the one thing a
field book must not have. Three attempts to clear it (`listRowBackground(.clear)`,
`scrollContentBackground(.hidden)`, painting the row) each fixed part of the screen and
left a white band under the rest. Owning the rules outright turned out to be less code than
fighting for them, and the result is exact. The House tab stays a `List`, because its
sections and headers do earn it.

## D34 — A sample house must never pretend to be yours

**What.** The demonstration house is marked `isSample`, is never written to disk, says
plainly on screen that it is a fixture, and appears in the index as "not saved".

**Why.** The app opened with a fixture so the first screen would teach something, which is
right. But `solve()` saved unconditionally, so the fixture was written to the user's iCloud
Drive on first launch and became the newest project — every later launch then opened
invented rooms with invented readings as though they were a survey of the user's actual
house. For an app whose whole claim is "know how well you know it", presenting fabricated
figures as measurements is the worst bug it could have. The sample now has to declare
itself, and tapping "Scan a room" inside it starts a real house first rather than attaching
someone's first real room to a fixture that is about to be discarded.

**Alternatives.** Open empty on a fresh install: honest, but the first screen then teaches
nothing about what the app is for. Keep saving the sample and let the user delete it: puts
the burden of noticing on the person least able to notice.

## D35 — Houses are an index, not a setting

**What.** A `Houses` sheet lists every survey on disk, ticks the open one, and is where a
house is created, renamed or deleted.

**Why.** The storage layer always supported many projects — `existingPackages()` returns
them sorted — but nothing in the interface did, so the app behaved as though a person owned
one house and had already surveyed it. A field book holds more than one job and opens on
the list of them. Deletion is the one action here that destroys something no rescan can
recover, since the raw captures live inside the package, so it says so and cannot touch the
house currently open.

**A bug this surfaced.** The package folder is named for the project, so renaming a house
wrote a second folder and stranded the original with all its captures inside. `save` now
finds the package by project identity and moves it. Two houses sharing a name collided the
same way; `availableName` resolves that before it happens.

## D36 — The scanner had no way to say "done"

**What.** A "Finish this room" button stops the capture; a sheet shows what was found and
lets it be named and kept; "Keep and scan another" starts the next room without dropping
the AR session.

**Why.** `RoomCaptureView` was hosted with no control that called `stop()`, so a scan could
be started and never completed — the one path the whole app depends on. RoomPlan has no
pause: the SDK offers only `stop()` and `stop(pauseARSession:)`, so "another room" means
ending one capture and running the next. Passing `pauseARSession: false` keeps the AR
session alive, which is what holds adjacent rooms in one coordinate space; tearing it down
between rooms would make each room an island the adjustment then has to place by guesswork.

## D37 — Errors from the scanner are shown, not swallowed

**What.** `shouldPresent` always returns true, `didPresent` no longer drops a result when
an error is attached, and every `CaptureError` case maps to a sentence saying what to do.

**Why.** Both delegate methods began `error == nil`, so every failure was discarded in
silence: a room that RoomPlan could not work out simply never appeared, with nothing on
screen to say why. That is indistinguishable from the app being broken. A capture that
reports a problem but still produced walls is now kept — three good walls beat nothing —
and the problem is said out loud either way.

## D38 — What can and cannot be done about small rooms

**What.** A room that comes back with no walls says so, and says to measure it with the
laser instead. Fewer than three walls is flagged while the user is still standing in it.

**Why.** `RoomCaptureSession.Configuration` has exactly one property, `isCoachingEnabled`.
There is no sensitivity setting, no minimum-size setting, nothing to tune — checked against
the SDK interface in Xcode 27.3 rather than from memory. RoomPlan needs to see a few feet
of each wall from a step or two back, which a cupboard or a small bathroom does not allow.
So the honest answer is to stop pretending it will work and point at the tool that does:
at that size a laser reading is more accurate than LiDAR anyway, which is the app's own
argument turned on its head.

## D39 — The screen must never sleep while scanning

**What.** `isIdleTimerDisabled` is set for the life of the scan screen.

**Why.** A survey is done with the phone held up and untouched for minutes. The display
sleeping ends the capture and loses the room — a default that is right for every other
screen and wrong for this one.

## D40 — The model names things; it never measures them

**What.** `InventoryResult` carries a room name, a list of what is visible, and a hint at
which storey. It has no field for a length, an angle or an area, and `ObservedItem` is a
separate type from `FurnitureItem` precisely so that a described sofa cannot be mistaken
for a measured one.

**Why.** The app's whole claim is that every figure on screen has a known provenance and a
stated tolerance. A model's guess at a wall length would render identically to a laser
reading while being worth nothing, and the error budget has nowhere to put it. Naming is
safe because a wrong name is obvious and costs a tap; a wrong dimension is invisible and
costs the survey. The types enforce the line rather than a convention asking people to
remember it.

## D41 — Photographs are asked for once, in full, before any leave

**What.** `ProjectSettings.photoNaming` is `notAsked` until the user answers a prompt that
names the model, says the pictures are of the inside of their house, and says they leave the
device. There is a Settings toggle for changing it later.

**Why.** Every other part of HouseScan works offline, which means a user has no reason to
expect anything to be sent. Quietly uploading interior photographs of someone's home on the
strength of a feature request would be a betrayal of that, however the feature was asked
for. Declining costs only the suggestion.

## D42 — A level hint is ignored unless the room itself was recognised

**What.** `InventoryResponseMapper` drops `level_hint` whenever the room's own confidence is
low.

**Why.** Found by testing against the live model rather than by reasoning. A featureless
grey image came back, correctly, as `{"name":"Room","confidence":"low"}` — and in the same
reply as `{"kind":"upper","confidence":"high"}`. A model that cannot tell what room it is
standing in cannot know what storey it is on; the second answer was confabulated. Renaming a
level rewrites every drawing in the set, so it needs a higher bar than naming one room.

## D43 — Frames come from the scan, not from a photography step

**What.** `FrameSampler` takes up to four frames from the AR session RoomPlan is already
running, at least 2.5 seconds apart, reduced to 768 points and JPEG quality 0.6.

**Why.** Asking someone to stop and photograph each room would be a second chore on top of
scanning, and they would skip it. Taking frames from the session costs nothing and spreads
them across the room by construction, because the phone is being walked around it. The size
is chosen against the bill: these go to a model priced by the pixel and are never shown at
full size, and a measured call came to $0.000086 a room.

## D44 — One presentation per view, and a way back from every state

**What.** The captured-room sheet hangs off the scan screen's content; the failure alert
hangs off the navigation stack above it; the consent request is shown inside the sheet
rather than as a modal of its own. When a room is captured and its sheet is not on screen,
the bottom control reads "Review room".

**Why.** Three presentation modifiers — one sheet and two alerts — were attached to the same
view. SwiftUI honours one, so finishing a room set every piece of state correctly and
nothing appeared: the scan ended on a disabled button with no way forward, which is the
worst possible place to strand someone, because the room is captured and one wrong tap
discards it. Asking for consent beside the room it would name is better than a modal over a
modal in any case.

The "Review room" control is the general fix rather than the specific one. Whatever stops a
sheet presenting — this bug, a future one, a system alert arriving at the wrong moment — a
finished capture must never be unreachable.

## D45 — The scanner is testable without a LiDAR device

**What.** `--captured` opens the scanner and seeds it with a fixture room, so the whole
captured-room flow runs on a simulator.

**Why.** Two faults reached a real scan of a real house — no way to finish a room, then a
sheet that never appeared — and neither could have been caught, because `RoomPlan` does not
run on a simulator and that screen had no path a test could reach. Every other part of this
app is exercised against synthetic rooms; the one screen that was not is the one that
shipped broken twice. The flag only injects a fixture: the capture itself is still
device-only, and still on the device checklist.

## D46 — A key you can check before you need it

**What.** Settings has a "Check key" button that calls OpenRouter's model list. A pasted
"Bearer " prefix is stripped when the key is saved. A 401 or 402 during a scan is reported
as a sentence naming where to fix it, not as the response body.

**Why.** A stored key proved nothing. The first time this one was exercised, the answer was
`HTTP 401 {"error":{"message":"Missing Authentication header"}}` printed into the
captured-room sheet, in a room, with the phone held up. The client was never at fault —
a test that records the outgoing request confirms the bearer header is sent — so the stored
key was wrong, and the only moment that could be discovered was the worst one.

"Bearer " is stripped because copying a key out of documentation routinely brings it along,
which yields `Bearer Bearer sk-…` and a 401 that reads as a *missing* header rather than a
malformed one. That is a trap worth absorbing silently.

Every message of this kind now ends by saying the scan and its measurements are unaffected.
A failed name suggestion must never read as a failed survey.

## D47 — The primary action is not in the bottom bar

**What.** "Scan a room" is a top-bar item and a row at the end of every level's section,
naming the level it joins. It is never a `.bottomBar` toolbar item.

**Why.** Inside a `TabView`, `.bottomBar` is where the tab bar already is. The button
rendered into the tab bar as an unlabelled ghost between Accuracy and Review: on screen,
untappable, and impossible to name. The app's one essential action — continuing a survey —
was the only thing a person could not find, and twenty tests were green.

The per-level row exists because a survey is never finished after one room, and because
scanning is per level: the row says which level the next room joins, which a floating
button cannot.

## D48 — `--fresh` deletes, and the index is reachable from the toolbar

**What.** `--fresh` removes saved packages before launch, in DEBUG builds only. "New house"
is in the Houses toolbar as well as in a row.

**Why.** `--fresh` only skipped *reopening* the newest package, so every UI test run that
created a house left it on disk. After ten runs the index held ten houses, which pushed the
"Start" section out of the lazy list, and two unrelated tests began failing for a reason
that had nothing to do with either of them. Test pollution that accumulates across runs
produces failures that look like regressions in whatever was changed last.

The DEBUG gate is the point: a shipped app must never honour a launch argument that deletes
a survey.

A control that lives below an unbounded list is reachable only while the list is short. The
same applies to anyone with a season's work saved.

## D49 — A second visit is found again, or set apart; never overlaid

**What.** Each visit to the scanner has a frame identity, stored on every room taken in it,
and an `ARWorldMap` saved in the package (`maps/`). Opening the scanner on a level with
earlier rooms first tries to relocalise in the last map. If that works, the new rooms join
the old frame. If it does not, or the person skips it, the visit gets a new frame, its rooms
are set down to one side, and the house screen asks for them to be lined up: by dragging and
turning, or by naming the doorway two rooms share. Rooms of one visit move together.

**Why.** Every visit had its own origin, and the app put them all in one frame. A room
scanned on Tuesday landed on top of Monday's, and the solver then snapped their corners
together and bent both. Relocalisation can fail for ordinary reasons (furniture moved, it is
dark), so it is never the only way forward, and a guess is never shown as a fact.

## D50 — A captured room is on disk before it has a name

**What.** The moment RoomPlan returns a room it is written to `draft/` in the package, and
removed only when the room is saved or explicitly discarded. The house screen offers it back.

**Why.** Naming a room is the least important step, and closing the app during it lost five
minutes of walking.

## D51 — Photographs on the walls are a picture, not a measurement

**What.** During a scan up to 20 sharp, spread-out frames are kept with the camera's position.
The 3D view projects them onto the walls and floor. A toggle there hides them; a setting
stops them being taken. Parts no photograph saw are hatched, and a coverage list says how
much of each surface was seen.

**Why.** It will fail in places: mirrors, furniture in front of walls, drift. Hatching says
"not seen" where a stretched or invented texture would pass for the wall. Nothing derived
from the pictures reaches a dimension. They are not in the exported USDZ.

## D52 — Every scanned room is given readings to take

**What.** `MeasurementPlanner` writes a room's laser tasks when it is kept. Any wall can also
be measured from its own page, and any reading can be retaken or removed.

**Why.** Only the fixture ever had tasks. A real house offered no way to enter a laser
reading at all, which is the purpose of the app. Every test used the fixture.

## D53 — The 3D view states its own camera, light and materials

**What.** `ModelPreviewView` places a camera looking down into the rooms and colours
structure, floors and furniture for the screen. A UI test counts the colours actually drawn.

**Why.** SceneKit's default stood at floor level facing a wall, white on white. The test that
covered it asserted only that no error was shown, and passed on a blank page.

## D54 — The icon is drawn by a script

**What.** `swift Design/make-icon.swift` writes the light, dark and tinted icons and the
launch mark. The PNGs are committed; the script is the source.

**Why.** The colours are the app's own and should be changeable in one place.

## D55 — The app introduces itself, once, in place of its screens

**What.** A four-page tour on the first launch, scanning tips before the first scan, and a
checklist on a new house that ticks itself off from what the house contains. Help lives in
Settings, and the question marks open the article they are about.

**Why.** The first thing a new person saw was a question about which end their laser meter
measures from. That is now asked by the first reading. The tour replaces the tabs rather than
covering them, so it cannot compete with the sheets the screens raise for themselves. Its
"with a laser reading" figures come from the app's own error model.

## D56 — One set of status colours, one scale

**What.** Green, orange and violet for on target, worth measuring, and as good as it gets,
always with a symbol or a name. Every tolerance bar in the house is drawn to one scale.

**Why.** Brown and orange are the same colour to a red-green colour-blind reader; the new set
was checked by calculation in both appearances. Each bar used to choose its own scale, so two
walls could look alike and be inches apart.

## D57 — A wall is shown, not only named

**What.** Wherever the app names a wall it draws the room with that wall marked. On screen
the plan letters room names at a readable size and shows dimensions only once zoomed in.

**Why.** "South wall" is a place on the drawing, not a compass bearing, and nobody standing in
the room can tell which it is. The paper plan's lettering was two points high on a phone.

## D58 — Walls are named by the way they face

**What.** `labelWalls` uses the outward normal. Names are worked out afresh when a house is
opened and when a room is turned, and carried into the readings that mention them.

**Why.** They went by position from the middle of the room, which swaps the names of the two
walls at an L-shaped room's inside corner. Turning a room to join it left its names behind.

## D59 — A room is joined to the last by measurement, never by assumption

**What.** RoomPlan can move the AR session's origin when a second capture starts. Every
finished room leaves an anchor behind and a list of the features its map saw. When the next is
finished the app works out where the origin went from features seen in both, or failing that
from the anchor, and undoes it (`FrameContinuity`). If neither vouches for it the room gets a
frame of its own and the house screen asks where it goes. Each saved map records its own
relation to the frame, and has its own file.

**Why.** The first real two-room scan came out 5.5 m wrong and marked as lined up. The saved
map gave the cause away: it held both rooms and a displaced reference origin, so tracking had
never been lost. What makes RoomPlan do it is not known, so nothing depends on it.

## D60 — Rooms are matched by their doorways, and shown

**What.** `RoomPlacer.matches` ranks every pairing of doorways by size, by whether the rooms
would share floor, and by what the other openings say. Line up opens on the best one, with
"Try the next doorway". A room whose floor is over 12 cm from its neighbours', or that lies on
top of them, is offered the same check (`Level.doubtfulRooms`).

**Why.** On the real scan the right doorway ranked first, but not by a margin worth trusting
without a look. Agreeing with a drawing is easier than making one.

## D61 — Photographs are chosen by smear, and pinned

**What.** A picture is judged by how many pixels it moves during its exposure: under 2 is
sharp, over 5 is refused, and a sharp look replaces a soft one of the same thing. The app
asks for a pause only after a view has gone 1.5 s without a sharp picture, and then rests. The
limit is 72, with novelty deciding how many a room needs. Each picture is pinned with an
`ARAnchor`, and its position read back when the room is finished.

**Why.** The old limit allowed 12 pixels of smear. Twenty pictures covered 28% of a large
scan and 65% of a single room. A position written down at the time keeps whatever drift ARKit
corrects afterwards; outlines in that scan missed the real corners by 5 to 25 cm.

## D62 — Nothing floats over RoomPlan's view

**What.** The advice and the Finish button sit in a solid bar below the camera, not in glass
over it. Past 35 m of walking the bar suggests finishing. (It also
did at 14 walls, until a bedroom with 23 was called too large after 11 metres.)

**Why.** They covered RoomPlan's live model. Drift grows with the distance walked, and the
single room scanned after the large one lined up closely.

## D63 — A sloping ceiling is read from the walls under it

**What.** RoomPlan has no ceilings, but a wall under a slope comes back with a corner cut off
and the low wall comes back short. `CeilingReader` puts the two together as
`CeilingSurface.sloped`: a flat height with sloping strips, which stop at a dormer's sides.
At least one cut corner is needed, because a short wall alone may be a half wall. The slopes
are always in the model and the exports. Rooms already kept are read again from their raw
capture when the house is opened.

**Why.** The app kept each wall's outline and never used it, so a room under a roof got a flat
lid at the average wall height.

## D64 — A room's outline falls back on the scanner's

**What.** When joining nearest wall ends makes a loop that crosses itself, the floor polygon
RoomPlan drew is used. Inside corners are ordered along the outline, not by angle.

**Why.** In a room with 23 walls the loop crossed itself: the floor area came out 39 m² and is
48, the floor was in pieces, and walls were named for the wrong directions.

## D65 — Photographs are matched in brightness, then mixed in two parts

**What.** Every photograph gets a gain per channel so that they agree where they overlap. Then
the broad colour of a spot is mixed from up to five of them and the fine detail taken from the
best one. Glass keeps its photograph as taken. Ceilings and slopes are photographed too.
Whatever furniture hides is left clear and not counted against the scan.

**Why.** The camera resets its exposure constantly, and a window makes it drop a long way.
Mixing whole pictures shows everything twice, because positions are centimetres out.

## D66 — A round of photographs after the room is finished

**What.** The captured-room sheet says how much was photographed and offers "Photograph the
gaps": the camera, with an orange square on every half metre that has no picture, each going
as it is taken. The most kept in a scan is 96, plus 48 in the round, and a new one is taken
for a smaller change of view.

**Why.** A gap can only be filled while standing there, and "walk slowly" does not say where.
ARKit offers apps the main camera only, so a wider view is not available to make up for it.

## D67 — RoomPlan draws the face of a wall, not its middle

**What.** A capture whose walls have no thickness is taken as a drawing of the visible faces.
`Room.centreWalls()` moves each wall outwards by half its thickness and carries it on to the
corner it formed; openings keep their place in the world. `Room.wallsCentred` records that it
has been done, and rooms kept earlier are done from their raw capture when the house is opened.

**Why.** The model stores middles (D7), and faces were being filed as middles. Every inside
dimension came out a wall's thickness short, about 4½ inches, and two rooms' copies of one wall
had no line they could agree on. Seen by drawing both lines over a scan's own photographs: the
reported one runs along the baseboard. A floor's area is now the area between inside faces.

**Limit.** The thickness is assumed until measured. Inside dimensions do not depend on it, but a
thickness entered later moves the inside faces until a length is read as well.

## D68 — Rooms are drawn together by the walls they share

**What.** `Project.aligned()` moves each room bodily onto the ones before it, using shared walls
for the turn and for the slide across them, and shared doorways for the slide along them. The
slide is the one most of the shared length agrees on, not an average. Then shared walls are
linked, so the solver holds them to one line along their whole length and not only at corners.

**Why.** Tracking drifts between rooms: a couple of degrees and up to a foot. Merging corners
within 30 cm, all that was done before, left a long wall and the short ones beside it as a wedge.

**Bounds.** 5 degrees and half a metre. An overlap of 40 cm is believed, a gap only of 20: rooms
cannot be inside one another, but there may be a chimney between them. Rooms that are waiting to
be lined up are not touched. It is worked out for each solve and never stored.

**Also.** An opening only one room recorded is cut through both copies of the wall. A stub that
lies on a longer wall is left out of the outline.

## D69 — The house opens on its floors, in 3D

**What.** One picture per floor, the top of the house first. A floor opens in 3D with its rooms
listed beneath; a room opens in 3D with a button to its figures. What is left to measure is one
folded row. The pictures are rendered from the exporter's output, like the 3D view itself.

**Why.** The model is what people scan for and it was three taps down, under a list of rooms and
walls. Photographs are laid by one actor, a room at a time, and not while the scanner is open.

## D70 — A page asks its own questions

**What.** Alerts, sheets and covers hang on the page they concern: never on a toolbar menu, and
never on a page underneath. After a room or floor is deleted or moved, the app goes to the floor
that is left, and a page whose subject has gone says so.

**Why.** "Rename floor" and "Delete floor" set a flag on the house screen, underneath, where an
alert is never shown: both did nothing, every time. The room's menu asked from the menu itself,
while it was closing. That worked in the simulator and not on a phone, where the same tap left
no trace in the saved house. Deleting a room by way of 3D ended on a blank page.

**Also.** Progress that changes while a page is open is kept in an object read by the one view
that shows it. As page state it redrew the toolbar, and an open menu lost its place.

**Tests.** `ButtonTests` presses the buttons and checks where each leaves you. The ones it cannot
reach need a camera: finishing a room, the photo round, and reading a laser's screen.
