# Progress

## Status

| Phase | State |
| --- | --- |
| 0 — API check and diagnostics screen | core done, app screen pending |
| 1 — Projects, levels, scanning, saved state | not started |
| 2 — Laser measurements and geometry correction | **solver done and passing acceptance test**; capture flow pending |
| 3 — LLM room review | not started |
| 4 — Models, cost tracking, settings | ledger done; research pending |
| 5 — Exports | not started |

## Done

### Phase 0
- Verified the RoomPlan, ARKit and Vision API against the **installed SDK's Swift interface**
  rather than from memory. Findings in `DECISIONS.md` (D2).
- Xcode 27.2 / iOS 27.2 SDK / Swift 6.4.2. Deployment target iOS 26.0.
- `HouseScanCore` Swift package: builds for macOS and iOS, Swift 6 language mode.
- `.env` added to `.gitignore` and verified ignored **before the first commit**.

### Core model and logic (tested, 39 tests passing in ~0.05 s)
- Units: metres internally, dual ft-in (to ⅛″) and metric display everywhere.
- Geometry: 2-D/3-D points, segments, polygons, angles.
- Canonical model: Project → Levels → Rooms → Walls / Openings / Furniture / Photos /
  Measurements / Reviews / Inventory, plus inter-room links, cost ledger and settings.
  Walls carry `raw` and `corrected` geometry separately.
- Portable capture seam (`RawRoomSnapshot`) and the mapper to the canonical model.
- `InsideDimensions`: the single conversion between stored centrelines and the inside faces a
  laser actually measures.
- Correction solver: weighted least-squares over shared corner nodes, Levenberg-Marquardt
  damped, with measured lengths, diagonals, ceiling heights and thicknesses; soft squareness,
  parallelism and shared-wall constraints; per-wall deltas, residuals and conflict flagging.
- Cost ledger with per-room / per-level / per-project totals, budget states, CSV export, and
  on-device OCR logged at $0 so the LLM fallback rate is visible.
- Review payload schema (strict JSON) for geometry issues, laser tasks, cross-room issues and
  inventory notes.
- Synthetic multi-level house fixture: 3 levels, 7 rooms, shared walls, doors and windows, a
  deliberately skewed bathroom, and deliberate capture errors of 1″–3″.

### Verified by test
- The Phase 2 acceptance criterion: after correcting, **every measured distance matches within
  ⅛″** (worst residual on the fixture is 0.007″), and the correction recovers the true
  geometry of all 7 rooms to within ⅛″.
- Corrections are non-destructive, idempotent on a second run, and individual readings can be
  excluded.
- Unmeasured walls stay plausible when only some walls are measured.
- A deliberately skewed room keeps its skew; a bad reading is flagged, not absorbed.

## Deviations from the prompt

1. **`CapturedRoom`-shaped JSON fixtures are not used.** The prompt allowed this ("if the type
   can be decoded from fixtures"). `CapturedRoom` has no public initializer and a hand-written
   Codable conformance whose JSON shape is undocumented, so a portable capture seam is used
   instead and the device-only part is reduced to a compile-checked field copy. Full reasoning
   in `DECISIONS.md` (D3).
2. **Deployment target iOS 26.0 built with the iOS 27.2 SDK** — the toolchain on this Mac is
   newer than the prompt assumed. `DECISIONS.md` (D1).

## Known gaps

- The diagnostics screen, scanning flow, measurement capture UI, review UI, settings and every
  exporter are still to come.
- Live OpenRouter model research and the vision OCR bake-off have not run yet (Phase 4).

## Future phases (out of scope, noted for later)

- **Exterior shell.** Out of scope as instructed. The data model can already take it: add an
  `Exterior` level and the existing wall/opening types cover it unchanged. Nothing in the
  solver or the exporters assumes a level is interior.

## Tools installed on this Mac for verification

| Tool | Why | In the app bundle? |
| --- | --- | --- |
| `xcodegen` (Homebrew, pre-existing) | Generates `HouseScan.xcodeproj` from `project.yml` | No |


## Update — irregular geometry, cathedral ceilings, multiple storeys

Prompted by a real assessor's plan: insets, re-entrant corners, 45-degree chamfers, several
storeys stacked over one footprint, and twenty-foot ceilings. The fixture house was a grid
of rectangles with flat ceilings, which hid four genuine faults. All four are fixed and
covered by tests.

| Fault | Effect | Fix |
|---|---|---|
| Inside corners summed the wall normals | Only correct at 90°; out by >½″ per corner at a 45° chamfer | Proper mitre: `half / sin(θ/2)` (D15) |
| Inward normals tested against the centroid | An L-shaped room's centroid can fall outside it, inverting thickness on every wall past the notch | Tested against the outline (D17) |
| Offsets frozen at the scanned geometry | The mitre depends on corner angles the solve changes; the first floor stopped converging | Solve and offsets iterate to a fixed point (D16) |
| A door with a zero sill got a full-height panel | Every doorway in every export was bricked up | Sill panel skipped for doors |
| One ceiling reading replaced a known slope | The 20 ft cathedral exported at 17 ft | The surface shifts and keeps its slope (D23) |

The last was found by the Sweet Home 3D validation, not by a unit test — which is the point
of validating against the real application.

### What the fixture now contains

- **Great Room**: L-shaped, six corners including one re-entrant, under a gabled cathedral
  ceiling from 8 ft at the eaves to **20 ft at the ridge**, open to the storey above.
- **Sun Room**: five corners with a **45-degree chamfer**, under a shed roof rising 8 ft to 11 ft.
- **Stairwell / Stair Landing**: the same footprint on both storeys, linked by a
  `VerticalConnection` with a riser count that is checked against the floor-to-floor height.
- **Great Room Upper**: the void over the great room, with walls but no floor.
- Three storeys, twelve rooms, fifty distinct walls, deliberate capture errors of 1–3.2 inches
  on the awkward corners.

Accuracy across the whole irregular house: every measured inside length within **⅛ inch**,
worst solver residual **0.017 inch**, no conflicts, all three levels converging in 4–6
iterations.

### Phase 5 exports — done

| Export | Status | Checked by |
|---|---|---|
| USDZ | done | ZIP structure, 64-byte alignment, `unzip -t`, named groups, index bounds |
| Floor plan SVG | done | one `PlanDrawing` per level; nothing overflows the page |
| Floor plan PDF | done | same drawing, second renderer; xref offset verified |
| `.sh3d` | done | **loaded by Sweet Home 3D's own `HomeFileRecorder`: 23 assertions, 0 failures** |
| Inventory PDF | done | 8 pages; content read back from the uncompressed streams |

`make check` runs the 146 unit tests and the headless Java validation together.

### Tools installed on this Mac

| Tool | Why | Where |
|---|---|---|
| Homebrew `openjdk` 27.0.1.1 | runs the Sweet Home 3D validator | `brew --prefix openjdk` |
| `tools/SweetHome3D.jar` (Sweet Home 3D 7.5, 47 MB) | the official reader used for validation | `tools/`, git-ignored, fetched by `make` |
| `xcodegen` | generates `HouseScan.xcodeproj` from `project.yml`, the file that is in git | `brew install xcodegen` |

Neither goes anywhere near the app bundle.

### Still to do

Phases 0–4 are implemented as core logic with tests, but **none of the iOS app's UI exists
yet**: no Xcode project, no SwiftUI screens, no Keychain settings, no scanning flow. That is
the bulk of what remains, along with `FINAL_REPORT.md`.

## Phase 7 — the iOS app

**Done.** Four tabs (House, Accuracy, Review, Export) in SwiftUI, Swift 6 strict
concurrency, iOS 26 deployment target built against the iOS 27 SDK, Liquid Glass through
system components. The on-screen floor plan is a third renderer over the core's
`PlanDrawing`; the 3D preview is SceneKit fed the USDZ exporter's own output. RoomPlan is
confined to one adapter file. The OpenRouter key lives only in the keychain and the app is
fully functional without one.

**Tests.** 14 XCUITests drive the real app on a simulator, including one that fails if
scanning alone ever stops being reported as worse than scanning plus laser readings. They
found two real bugs: the solver's `captureSigma` using a wall *plane* error where a wall
*length* error was wanted, and `Character.isNumber` accepting vulgar fractions in the OCR
parser and the USD identifier sanitiser.

**Deviations.** No iPad-specific layout — the app runs on iPad but is laid out for a phone.
Room photos and the manual doorway-match fallback for relocalisation are not built.

**Known gaps.** RoomPlan scanning itself is compile-checked only; it needs a LiDAR iPhone.
The device checklist is in `FINAL_REPORT.md` §6.

## Phase 8 — Houses

The app managed one house. `DocumentStore` always handled many, but no screen did, so a
second survey was unreachable and the built-in sample was being saved to iCloud Drive as
though it were the user's own.

- `HousesView`: the index of surveys — create, switch, rename, delete, with the open one
  ticked. Deleting says what it destroys and refuses the open house.
- `Project.isSample`, so the fixture declares itself and is never persisted.
- Scanning from the sample starts a real house first, rather than attaching the first real
  room to a fixture that is discarded on quit.
- `DocumentStore.save` moves a renamed package instead of forking it; `availableName`
  stops two houses with one name overwriting each other.
- `GENERATE_INFOPLIST_FILE` on the UI test target, which only began signing for real once
  `DEVELOPMENT_TEAM` was no longer empty.

Tests: 200 unit, 17 UI (three new, covering the sample notice, creating a house, and the
index). Verified on an iPhone 16 Pro Max running iOS 27.3.

**Known gap.** A sample house saved by an earlier build is still on disk from before the
fix. It appears in the index and can be deleted there; nothing migrates it automatically,
because no rule for recognising it could be made tight enough to be safe around real work.

## Phase 9 — Scanning, from the device

Four faults found by scanning a real house, all in the one screen that had never been run
on hardware.

- **No way to finish.** `RoomCaptureView` was hosted with nothing that called `stop()`. A
  scan could be started and never completed. There is now "Finish this room", a sheet
  showing what was found, and "Keep and scan another".
- **Errors swallowed.** Both delegate methods opened with `error == nil`, so every failure
  vanished without a word. All six `CaptureError` cases now map to a sentence saying what
  to do about it.
- **Small rooms.** Not configurable: `Configuration` carries only `isCoachingEnabled`,
  confirmed against the Xcode 27.3 SDK interface. A room with no walls now says so and
  points at the laser, which beats LiDAR at that range.
- **The screen dimmed.** `isIdleTimerDisabled` for the life of the scan screen.

Rooms are also named as they are kept, from RoomPlan's own section label where it offers
one, rather than arriving as "Room 7".

Tests: 203 unit (three new, on the naming rule), 17 UI. Installed and run on an iPhone 16
Pro Max, iOS 27.3.

**Still open.** Rooms scanned on separate visits to the scanner are in separate coordinate
spaces: continuity holds within one visit, because the AR session is kept alive, but not
across visits. That needs `ARWorldMap` saved to the package and relocalised on return,
which remains the largest unbuilt item. (Built in Phase 14.)

## Phase 10 — Naming rooms from photographs

The OpenRouter client, the cost ledger, the `.inventory` task, `RoomPhoto`,
`InventoryNote` and a chosen model all existed. Nothing called any of it: `OpenRouterClient`
had never been invoked from the app. This phase connects it, for naming only.

- `InventoryPromptBuilder` / `InventoryResponseMapper` / `InventorySchema` in the core, so
  the parsing is testable on a Mac. 15 tests, including the defensive cases that matter —
  prose around the JSON, a sentence where a name should be, a count of zero, an unknown
  category, a name in quotation marks.
- `FrameSampler` takes up to four frames from RoomPlan's own AR session during the scan.
- `InventoryService` makes the call, records every entry in the ledger whether it succeeded
  or not, and declines to call at all with no key, no consent or no budget left.
- Consent is asked once per project and is off until answered.
- The suggestion pre-fills the name only at medium confidence or better, and never over
  something already typed.

Verified against the live model, not only against fixtures: one call, HTTP 200, schema-valid
JSON, $0.000086. That call found a real fault — see D42.

Tests: 215 unit, 17 UI.

**Not done.** Re-running a suggestion for a room already kept; the photographs are stored
for it but nothing offers it yet. Floor-area context is passed as nil at scan time because
the area is not known until the solve has run.

## Phase 11 — The sheet that never appeared

Finishing a room set `pending`, `phase` and `showingResult` correctly and then showed
nothing: a disabled button over a finished scan, with the room captured and no way forward.

One sheet and two alerts were attached to the same view. SwiftUI honours one presentation
per view, and the alerts suppressed the sheet.

- The sheet now hangs off the screen's content, the failure alert off the navigation stack
  above it, and consent is asked inside the sheet instead of as a second modal.
- The bottom control reads "Review room" whenever a captured room has no sheet on screen,
  so no failure of this kind can strand a finished capture again.
- The scan controls moved from the camera view to the screen, which is where they belong
  and is also what lets them exist where RoomPlan does not run.

`--captured` seeds the scanner with a fixture room so the flow runs on a simulator. Two UI
tests cover it: the sheet opens and can keep the room, and a dismissed sheet leaves a way
back. Both fail against the previous build.

Tests: 215 unit, 19 UI.

## Phase 12 — Two buttons, and a key that never worked

From the first real scan of a real room:

- **Two "Finish this room" buttons.** Moving the controls to the screen in Phase 11 left the
  originals in the camera view: the edit that was meant to remove them silently matched
  nothing, and nothing asserted that it had. Both copies rendered.
- **`HTTP 401 Missing Authentication header`**, printed raw into the captured-room sheet.
  A recorded-request test proved the client sends `Authorization: Bearer …` to the right
  URL, so the stored key itself was bad. Settings now has "Check key", a pasted "Bearer "
  prefix is stripped on save, and 401/402 are sentences that say where to fix it and that
  the measurements are unaffected.
- **"LivingRoom".** RoomPlan's labels are camel case; the cleaner only split on spaces.

Tests: 218 unit, 19 UI.

## Phase 13 — The ghost in the tab bar

Reported as two things, which were one: "is there a button hiding under the menu?" and
"I can't figure out how to continue scanning."

- **The scan button was a `.bottomBar` toolbar item inside a `TabView`**, so it rendered
  into the tab bar as a faint unlabelled icon between two tabs. It is now a top-bar item,
  plus a row at the end of each level that names the level the next room joins.
- **Two sheets on the root `TabView`** — settings and the reference edge — are now one
  presentation with stated precedence. The reference edge wins: nothing measured before it
  is answered means anything.
- **`--fresh` never deleted anything**, so ten houses had piled up from test runs and
  pushed "New house" out of the lazy list. It now clears saved packages in DEBUG builds,
  and "New house" is in the toolbar too.

Two UI tests cover it: the scan button must exist *and* be hittable, and the tab bar must
hold exactly four things.

Tests: 218 unit, 21 UI.

## Phase 14 — A review with fresh eyes

Whole journeys walked on the simulator, and what they turned up.

- **Resuming.** Rooms from separate visits were laid on top of each other. Visits are now
  relocalised from a saved AR map, or set apart and lined up by hand (D49). A captured but
  unnamed room survives the app closing (D50).
- **Real rooms had no readings to take**; only the fixture did (D52). Readings can be retaken
  and removed, and the photograph of the meter is now actually kept.
- **Photographs on the walls** (D51), and a room's photographs can be seen at all.
- **The 3D view was blank** for the sample too, and had a passing test (D53).
- **Dead ends**: levels can be added, renamed and deleted; rooms renamed, moved, rescanned
  and deleted; a refused camera says so; discarding asks first; the open house can be deleted.
- **Data loss**: a house name with a slash vanished on relaunch; failed saves were silent;
  a damaged file fell back to the sample without a word. The last good model is kept beside
  the current one.
- **Smaller**: window sills were always 0 on real scans; the reading check compared against
  the wrong line of the wall; the SVG export wrote one level; the units picker did nothing.
- **An icon** (D54).

**Not verified: anything needing the camera.** Relocalisation, RoomPlan on the app's own AR
session, taking the wall photographs, and recovering from a phone call mid-scan compile for
the device but have not been run on one. Check these first: scan a room, leave, come back
and scan the next; then the same with "Scan without lining up".

Tests: 242 unit, 28 UI.

## Phase 15 — Someone's first five minutes

- **A tour, scan tips and a checklist** (D55), and a help section with seven articles.
- **"Which wall?"** Drawings of the room beside every wall and reading (D57).
- **Charts** redrawn: walls split by what to do about them, bars on one scale, and what
  limits a wall as ranked bars (D56). Saving a reading says what it was worth.
- **Review** leads with its checks, not with an API bill of $0.0000.
- **Type** follows the reader's text size everywhere; much of it was fixed.
- **Plain words**: "datum", "converged" and "95% confidence" are gone from the screens. (The PDF for a builder keeps the last.)
- **Fixed on the way**: walls in L-shaped rooms had each other's names (D58).

The scan tips and the hint during a scan have not been seen over a live camera.

Tests: 245 unit, 31 UI.

## Phase 16 — What the first real two-room scan showed

- **Rooms joined by measurement** (D59), with doorway matching behind it (D60). An existing
  house with a misplaced room is offered the repair on the House screen.
- **Sharper and more photographs**, a "Hold still" prompt, positions that follow ARKit's
  corrections (D61).
- **A bar under the camera** instead of glass over RoomPlan's model, and a suggestion to
  finish a large scan (D62).
- **`scan-log.txt`** is kept beside each room's capture: joins, shifts, sizes.

Checked against the real scan: the doorway match and the repair. **Not verified on a phone**:
undoing the origin shift as it happens, the prompt, pinned photographs, and the bar.

Tests: 259 unit, 31 UI.

## Phase 17 — A bedroom under a roof

- **Sloping ceilings** with knee walls and dormers (D63), and an outline that survives a room
  with many corners (D64). Both also repair rooms already scanned.
- **Photographs** evened out and mixed (D65), more of them, on ceilings and slopes too, and a
  round for the gaps (D66).
- **Fixed on the way**: a white line above the scan bar; "Big scans drift" after 11 metres.

Checked against the real capture and its 37 photographs. **Not verified on a phone**: the
photograph round.

Tests: 269 unit, 31 UI.

## Phase 18 — Rooms that meet, and 3D first

- Walls are moved from the face RoomPlan draws to the middle of the wall; inside dimensions and
  floor areas are right by about 4½ inches a room (D67).
- Rooms are aligned by shared walls and doorways before each solve, and shared walls are held to
  one line (D68).
- The house screen is a picture of each floor; floors open to rooms, rooms open in 3D, and the
  measuring list folds away (D69).
- The solver no longer reports failure when all that is left is rounding.
- Tests: 277 unit, 31 UI. Not yet tried on a phone: how long the floor pictures take there.

## Phase 19 — Every button does something

- Room and floor menus ask from the page itself; deleting or moving a room leaves you on a floor
  (D70). A room's menu is on its 3D page too.
- A reading taken back leaves the list at once. The furniture switch works on every floor.
  Scanning from one of the sample's floors no longer leaves a dead page behind.
- Tests: 277 unit, 44 UI.
