# Spike S-2: Data grid (NSTableView, 50,000 rows)

**Question (SPECIFICATION.md 17.4):** does an AppKit `NSTableView`, wrapped for SwiftUI, with server-side paging, filter and sort, stay at 60 fps with a 50,000-row list while supporting type-specific cell editors, arrow/Tab navigation, ⌥↑/⌥↓ row moves, multi-select and TSV paste?

**Verdict:** **Yes for 60 fps on Apple silicon. Use NSTableView for Phase 4**, with drawn cells and no table-drawn grid. On an M1 Max at normal scrolling speed, a frame takes 6.5 ms at p50 and 8 ms at p99. That holds 120 Hz on 99% of frames and leaves about 2× headroom at 60 Hz. First rows appear in 140–190 ms against a simulated 30–80 ms server (target < 300 ms). Very fast flings run at about 60 fps with occasional 50–100 ms hitches; nearly every row on screen is still a placeholder at that speed. Two things were open at the end of the spike:

1. a post-fling slowdown in the final configuration, since traced to App Nap throttling the benchmark process, not the grid (fixed in the benchmark in Phase 4; see "Open issues"), and
2. the Intel measurement the spike called for. **Intel was not measured** because no Intel Mac was available.

Status: time-boxed spike, partial. Prototype code lives in `Packages/ILKit/Sources/ILGrid` and isn't wired into the app shell.

---

## 1. What was built

| Piece | File | Notes |
|---|---|---|
| Models | `ILGrid/GridModels.swift` | `GridField` (all 21 types), `GridRow` (version → `W/"v"`), `GridPage`, `GridConflict`, `GridRowPlacement` (`after_id`/`before_id`), `GridWriteError` |
| Query and seams | `ILGrid/GridQuery.swift` | `GridSort` (`<field>:asc\|desc`, header-click cycle asc → desc → none), `GridQuery` (RuleGroup filter validation ≤ 8 deep, `limit`/`offset`/`cursor`/`include=total`/`view_id`/`filter`/`sort`/`q` query items with canonical filter JSON). Protocols: `GridRowFetching`, `GridRowWriting`, `GridDataSource` |
| Windowed paging cache | `ILGrid/PagedRowCache.swift` | Offset pages of 100 around the visible range: visible pages first, 3 ahead / 1 behind in the scroll direction, 40 ms debounce while scrolling (none for the first page), cancellation when a page leaves the window, at most 30 pages cached (farthest evicted first), at most 4 loads in flight. Handles the server's capped `total` as a growing estimate. Query change = reset with a generation guard against late pages |
| Edits | `ILGrid/GridEditController.swift` | Optimistic apply → `PATCH {changes, expect}` + `If-Match` → server row. On 409 the cache shows `details.current` and the `onConflict` hook fires; `resolve(_:choices:)` covers keep mine / take theirs / merged. Other errors roll back. Paste runs PATCHes (6 at a time) and then `rows:batch` creates; ⌥↑/↓ uses `PUT position` and swaps locally once acknowledged |
| Paste and copy | `ILGrid/TSV.swift`, `ILGrid/CellValueCodec.swift` | Excel/Numbers TSV (quoted cells, `""`, CRLF, trailing newline). Paste planner: anchor cell, fill-down of one value onto a selection, extra lines become new rows chunked to 500, columns past the last are dropped, all-or-nothing validation, unloaded rows block the paste. Per-type parse/display/clipboard codec |
| AppKit grid | `ILGrid/GridTableController.swift`, `GridTableView.swift`, `GridCells.swift` | View-based `NSTableView`, a column per field, fixed 24 pt rows, multi-select, a keyboard cell cursor (←/→, Tab/⇧Tab with row wrap, Return or typing to edit, Esc to cancel, ↑/↓ commit and move, Space toggles, ⌥↑/↓ move, ⌘C/⌘V). Header click sorts by one key. Cells for text/number/currency/etc. (inline editor created on demand), checkbox, date (calendar popover), select/priority (pill + menu), rating (stars, click or digit) and a generic fallback. Only visible cells are refreshed when a page lands |
| SwiftUI wrapper | `ILGrid/DataGridView.swift` | `NSViewRepresentable`; the controller is the coordinator; intents go out through `DataGridActions` |
| Demo | `ILGrid/GridSpikeDemoView.swift` | `GridSpikeDemoView` + `#Preview`: search, "Not done only" filter, header sort, editing, "Simulate remote edit" → conflict sheet, status bar with cache and request stats. Also `swift run -c release ILGridBench --demo` |
| Simulated server | `ILGrid/SimulatedListServer.swift` | Actor, 50,000 deterministic rows × 12 fields, 30–80 ms per page and 40–90 ms per write, RuleGroup filter, single-key sort with empties last, the API's stale-`If-Match` merge rule, 409s, batch create, fractional positions |
| Measurement | `ILGrid/GridScrollProbe.swift`, `ILGridBench/main.swift` | `CADisplayLink`-driven scrolling. Per frame it records the callback interval, the scroll/tiling work and **main-thread busy time** (callback → run loop idle, so it includes the Core Animation commit where cells draw). Also records cell draws per frame and physical footprint. Cross-checked with `xctrace` Time Profiler |

Tests: `Packages/ILKit/Tests/ILGridTests` (Swift Testing, 37 tests). They cover paging (first page and count, direction-aware prefetch, nearest-first ordering, eviction, cancellation of in-flight loads, debounce skipping pages during a fling, capped-total growth, query reset ignoring stale pages, local replace/swap); TSV (line endings, quoting, round trip), codec (booleans, spreadsheet numbers, options by label, dates, ratings, locations) and paste mapping (anchor, new rows, unchanged cells, dropped columns, all-or-nothing errors, fill-down, unloaded rows, 500-row chunks, copy order); sort parameters and the header cycle, query items, filter and sort validation, and server sort/filter; edits (optimistic then server row, conflict surfaced with the cache showing theirs, keep mine, stale version merging on other keys, take theirs, rollback on other errors, move, paste updates + batch create).

## 2. How it was measured

- **Machine:** Apple M1 Max (arm64, 10 cores, 64 GB), macOS 26.6.2 (25G83), release build.
- **Displays:** built-in Liquid Retina XDR (120 Hz, @2x), window 1500 × 900 pt. External LG 5120 × 1440 (60 Hz, @1x), same window size. With 12 columns about 37 rows (≈ 440 cells) are visible.
- **Data:** 50,000 rows from `SimulatedListServer` in-process (30–80 ms per page of 100), with exact totals (see API finding 1).
- **Scrolling:** programmatic, driven from `CADisplayLink`. "Steady" means 300 rows/s, about 2.5 rows per frame at 120 Hz (reading speed). "Fling" means 2,500 rows/s top → bottom and 10,000 rows/s bottom → top (scroller drag). Programmatic scrolling bypasses AppKit's responsive-scrolling overdraw, so real trackpad scrolling should do the same or better.
- **Environment caveat:** other work was running throughout: a QEMU VM (≈ 1.1 cores), Thunderbird (≈ 0.8 core), and at times other builds (load average 6–55). Numbers are from runs whose first scenario matched the low-load baseline; contaminated runs were discarded.
- **Frame budget:** 16.7 ms at 60 Hz, 8.3 ms at 120 Hz. "Busy" is main-thread time per frame.

## 3. Results

### 3.1 Scrolling, final cell design (drawn cells, cell-drawn separators), built-in 120 Hz

| Scenario | Busy p50 / p95 / p99 / max (ms) | Frames over 16.7 ms | Frames over 8.3 ms | Display interval p50 | Placeholder frames |
|---|---|---|---|---|---|
| Steady 300 rows/s (3 runs) | **6.4–6.6 / 7.4–7.6 / 7.8–8.2 / 44–48** | 2 of ~1,195 | 4–9 of ~1,195 | 8.3 ms (120 Hz) | 0 % |
| Fling 2,500 rows/s, 50k rows in 20 s | 15.4 / 16.9–17.4 / 52–103 / 104–143 | 73–97 of ~1,200 | all | 15.6–16.0 ms (≈ 60 fps) | 98 % |
| Fling 10,000 rows/s (pre-regression build, §3.4) | 14.0 / 14.8 / 43 / 52 | 12 of 340 | all | 12.9 ms | 98 % |

One-off first-frame costs (44–48 ms max) are warm-up: creating the first reusable cells.

### 3.2 What changed the numbers (steady 300 rows/s)

| Variant | Busy p50 / p95 (ms) | Notes |
|---|---|---|
| NSTextField label per cell, sublayers for focus/placeholder, table grid + alternating rows | 10.2 / 13.1 @120 Hz (897 of 927 frames > 8.3 ms) | ≈ 340 µs per newly visible cell. Profile: `NSViewBackingLayer display` ≈ 40 % of main thread, plus per-cell dynamic-colour `CGColor` conversion in `updateLayer` |
| Drawn cells (`draw(_:)`, no NSTextField, editors only while editing), table grid + alternating rows | 7.5 / 9.3 @120 Hz | ≈ 175–200 µs per new cell |
| + no `NSTableView` grid lines or alternating rows | 6.9 / 8.4 @120 Hz | Table background/grid drawing cost about 2 ms per frame |
| + separators drawn by cells (final) | 6.4–6.6 / 7.4–7.6 @120 Hz | |
| Same, external 1x 60 Hz (61 new cells per frame) | 10.1 / 11.0 | 2 of 599 frames > 16.7 ms |
| `canDrawSubviewsIntoLayer` per row (one layer per row) | no change (10.1 vs 10.4 @60 Hz) | Not worth it: a cell edit redraws the whole row |
| `CALayer.drawsAsynchronously` on row layers | slightly worse (12.6 @60 Hz) | Rejected |

Cell draws per frame equal the newly visible cells (31 at 120 Hz, 61 at 60 Hz), so scrolling never redraws rows already on screen. A fling replaces every row each frame (≈ 440 cells). That puts per-frame cost at about 15 ms whatever the paging, so 60 fps is the ceiling for flings with this cell cost.

### 3.3 Loading, editing, paste, memory

| Measure | Result | Target or comment |
|---|---|---|
| Time to first rows, cold (empty cache, unknown count), 5 runs | **141–187 ms** built-in, 136–160 ms external | < 300 ms ✔. About 50 ms network + about 100 ms main thread for the first full draw of ≈ 440 cells. Before the first page skipped the debounce: 200–280 ms |
| Scroller jump to a random row → visible rows filled (30 jumps) | p50 161 ms, p95 188 ms, max 189 ms | 40 ms debounce + 30–80 ms page + draw |
| Sort change (3 keys) → first rows | 258–275 ms | Includes the simulated server sorting 50k rows |
| Filter change → first rows | 199 ms | |
| Edit: optimistic value visible | p50 0.2 ms, p95 0.2 ms, max 1.1 ms (n = 100) | Before the request is sent |
| Edit: server round trip | p50 70 ms, p95 89 ms (n = 100) | Simulated write latency 40–90 ms, so the client adds about nothing |
| Conflict (stale `If-Match`, key changed elsewhere) | 20 of 20 detected; round trip p50 70 ms | Cache shows `details.current`, hook fires |
| Paste plan: 200 rows × 3 columns | 0.6 ms | |
| Paste apply: 200 PATCHes (6 concurrent) + `rows:batch` of 300 | 3.0–3.2 s | Dominated by one PATCH per existing row (API finding 3) |
| Requests while scrolling 3,000 rows | 28 | |
| Requests during a 50k-row fling (2,500 rows/s) | 6–15 sent, 437–469 cancelled before sending (built-in) | At 60 Hz, 144–405 were sent, because a page stays on screen for about the 40 ms debounce |
| Memory: process before / with 50k-row simulated server / grid shown / after scrolling all 50k | 7.6 / 77 / 147 / 128 MB | The simulated server's 50k rows (≈ 70 MB) live server-side in the real app. **Client-only ≈ 45–60 MB**, with the cache capped at 30 pages (3,000 rows) |

### 3.4 Open issues found while measuring

1. **Post-fling slowdown: resolved in Phase 4 (it was App Nap, not the grid).** In the final spike build, after a 20 s top → bottom fling, a full-screen refresh cost about 100–200 ms instead of about 14 ms, and later steady scrolling stayed at 100–200 ms per frame (the time-based scroll path feeds on itself, since a long frame scrolls more rows). Phase 4 bisected it on an M1 Max (2026-12-17):
   - Reverting the cell-drawn separators (`IL_NO_SEP`) and restoring the first-page debounce (`IL_DEBOUNCE_FIRST`), the two changes not bisected in the spike, didn't change it: post-fling steady busy p50 stayed at 202 ms and 211 ms (baseline 212 ms).
   - Live cell views (468), row views created (219), table subviews and layers stayed the same before and after the fling, so nothing accumulated in the table. A `sample` of the slow phase showed ordinary cell drawing and tiling, each 5–20× slower (frame-callback work 8 ms → 39 ms for the same full-screen replacement of rows 0/60).
   - A new scenario, `ILGridBench --post-fling` (full-screen replacement of loaded rows before the fling, after it, and after 10 s idle), showed that a **10 s fling didn't trigger it, but 10 s of idling afterwards did**: 11 ms → 211 ms. The bench logged that its window wasn't visible and the app wasn't active (it's launched from a terminal). That's the App Nap condition: macOS throttles the process a few seconds after it goes quiet.
   - With `ProcessInfo.beginActivity(options: [.userInitiated, .latencyCritical])` held for the run, the full `--scroll-only` set stays fast after the flings: steady at the bottom 0.9 ms p50, steady 0→3,000 again 1.2 ms p50 (were 213 and 212 ms), and `--post-fling` after 10 s idle 45 ms p50 for full-screen replacements of loaded rows (was 192–211 ms).
   - Why it looked like a regression of the last three changes: the cold first-rows loop and the first-page timing moved the point where the quiet period (and App Nap) fell relative to the flings; the window's visibility also varied between runs.

   **Fix:** `ILGridBench` now holds that activity assertion unless `--allow-app-nap` is passed, and logs a warning when its window isn't visible. The app needs no change: App Nap only applies while its windows are hidden or occluded and it isn't frontmost. These Phase 4 runs were on a loaded machine with a hidden window, so their absolute numbers aren't comparable with §3.1; only the before/after comparison matters. The CI gate's "no frame > 250 ms after a fling" check should run `--post-fling` as well as `--scroll-only`.
2. **One-off ~1 s main-thread stall** seen twice at the start of a scenario after about 100k rows of flinging (earlier builds). It isn't reproducible from a plain bottom → top jump. It probably shares issue 1's cause (App Nap resuming a throttled process); not seen in the Phase 4 runs with the assertion held.
3. **Not measured:** Intel Macs (17.4 asks for M1 *and* Intel), real trackpad/momentum scrolling, VoiceOver on a large table, variable row heights, a real network or production API, image or file cells, multi-line text, narrow windows.

## 4. API findings (for the core team; propose as A-20…A-22 in 17.6)

1. **`page.total` is capped at 10,000** (`maximum: 10000` in `openapi.json`). A 50,000-row grid can't size its scroller. The cache treats a capped total as a lower bound and grows the count one page ahead as pages load (tested), but dragging the scroller to "the end" only reaches the estimate. **Ask:** an exact `total` with `include=total` up to the 50,000-row list limit, or a separate count endpoint.
2. **Random access needs `offset`.** `cursor` encodes the sort value, so scroller jumps need `offset` paging (supported, "numbered pages"). **Ask:** confirm `offset` performance near 50,000 rows under filter and sort; deep `OFFSET` scans can be slow server-side.
3. **There's no batch update.** `rows:batch` only creates. Pasting over N existing rows means N separate PATCHes: not all-or-nothing, no single server-side undo, and about 3 s for 200 rows at 6-way concurrency. That falls short of 8.5's "all-or-nothing, single Undo" for the existing-row part of a paste. **Ask:** `POST …/rows:batch-update` (≤ 500, per-row `expect`/version, all-or-nothing, Idempotency-Key). Until then, the app validates all-or-nothing locally and undoes client-side.

## 5. Recommended Phase 4 architecture

```
ILListsFeature (SwiftUI): ListWindow, toolbar, filter/sort/view pickers, inspector, Resolve-conflict sheet
        │  DataGridView (NSViewRepresentable)
        ▼
ILGrid (AppKit core, promoted from this spike)
  GridTableController ── NSTableView (view-based, fixed row height, plain style, no table grid)
        │                 cells: drawn GridCellView subclasses, one reuse id per renderer kind;
        │                 editors (text overlay, date/select/person/row pickers, uploads) created on demand
        ├── GridDataSource ◄── PagedRowCache (offset pages of 100, ±3 pages, 30-page cap, 40 ms debounce,
        │                                     cancellation, generation guard, capped-total estimate)
        │                          ▲ GridRowFetching
        └── GridEditController ── GridRowWriting (optimistic, If-Match + expect, 409 → Resolve sheet,
                                                  paste via GridPastePlanner, moves via PUT position)
ILCore: ListRowsClient (live GridRowFetching + GridRowWriting over ILClient); realtime row.* events
        → cache.replace(row) when newer than the cached version; schema.changed → setFields + invalidate
```

Decisions:

- **NSTableView, view-based, fixed 24 pt rows.** No SwiftUI `Table` and no custom canvas: neither is needed for the targets measured here. AppKit owns scrolling, selection, the keyboard and editing; SwiftUI owns everything around the grid.
- **Cells draw themselves.** No NSTextField per cell, no per-cell sublayers, grid lines drawn by cells, no alternating rows from the table. Real controls exist only while editing. Accessibility values are answered on demand (`accessibilityValue()`), not set on every configure.
- **Paging:** `PagedRowCache` as built, on `offset` + `include=total`. Keep `filter`/`sort`/`view_id` stable per cache generation; a query change resets. No debounce for the first page.
- **Edits, paste, moves:** `GridEditController` and `GridPastePlanner` as built. Local all-or-nothing validation before any request. Client-side single Undo (restore the `expect` values) until a batch-update endpoint exists.
- **Performance gate in CI (Apple silicon):** `ILGridBench --scroll-only` with thresholds: steady busy p95 < 12 ms, fling busy p50 < 20 ms, no frame > 250 ms after a fling (catches issue 1), time to first rows < 300 ms.
- **First Phase 4 task:** bisect and fix the post-fling slowdown (§3.4; done, it was App Nap), then run the bench on an Intel Mac. If Intel steady busy p95 exceeds 16.7 ms, the next lever is caching typeset `CTLine`s per cell value and cutting per-cell view overhead (one view per row drawing all its cells), not replacing NSTableView.

## 6. Risks

| Risk | Assessment | Mitigation |
|---|---|---|
| **Variable row heights** (multi-line text, wrapped Markdown) | `usesAutomaticRowHeights` asks Auto Layout for every row height; with 50k rows and unloaded pages this breaks scroll-position stability and costs layout | Keep fixed heights in the grid; show long text truncated, with the full value in the inspector or an expanding editor. If per-row height is ever required, use `heightOfRow` from a measured-height cache with `noteHeightOfRows(withIndexesChanged:)` on load, not automatic heights |
| **Accessibility / VoiceOver on 50k rows** | NSTableView exposes row and column counts and creates AX elements only for realised rows, so size isn't the issue. Drawn cells have no built-in AX text: this prototype answers `accessibilityLabel`/`Value` on demand. Placeholder rows read "Loading". **Not tested with VoiceOver** | Phase 4: a VoiceOver pass (row/column headers, cell value and type, edit hints, announcements when pages load or conflicts appear), Full Keyboard Access, Increase Contrast for the cell cursor |
| **Cell reuse** | Reused cells must not carry state: the inline editor, popovers, focus ring, hover. The prototype ends editing before reloads and skips the editing cell on refresh, but has no `prepareForReuse` teardown yet | Add `prepareForReuse` (end editor, close popover, reset focus); test editing while pages land and while scrolling |
| **Main-thread cost per new cell (≈ 200 µs on M1 Max)** | Fine for 60 Hz and nearly for 120 Hz at reading speed. Flings cap at about 60 fps. An older Intel Mac could be 2–3× slower | Intel measurement; the `CTLine` cache / row-drawing fallback above |
| **Post-fling slowdown and the ~1 s stall** | Resolved: App Nap throttling the hidden benchmark window (§3.4) | Bench holds an activity assertion; CI gate runs `--post-fling` |
| **Capped `total`, no batch update, deep offsets** | API shape | Findings 1–3 above |
| **Simulated server only** | Real latency tails, rate limits (fast scrolling sends requests; debounce and cancellation keep this to tens per 50k-row fling on 120 Hz) and 429 handling aren't covered | Contract tests against the mock (`ILMock` rows endpoints) and the live API in Phase 4 |

## 7. Reproducing

```sh
cd Packages/ILKit
swift test --filter ILGridTests                     # 37 tests
swift build -c release --product ILGridBench
caffeinate -dimsu .build/release/ILGridBench --screen builtin --out report.json   # full run (~90 s, opens a window)
.build/release/ILGridBench --scroll-only            # scroll scenarios only (JSON to stdout)
.build/release/ILGridBench --demo                   # interactive demo window
# Variants: --table-grid (NSTableView grid + alternating rows), --flatten, --async-draw, --trace-fetch,
#           --stall-repro, --ttfr-once, --screen external, --post-fling (§3.4 regression check),
#           --allow-app-nap (don't hold the activity assertion; reproduces §3.4 with a hidden window)
xcrun xctrace record --template 'Time Profiler' --launch -- .build/release/ILGridBench --scroll-only
```
