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
