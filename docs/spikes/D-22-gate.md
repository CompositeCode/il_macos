# D-22 gate: TextKit 2 editor bound to the Yjs model

**Question (decisions.md D-22, spec 17.4/17.5):** Can a TextKit 2 editor bound to the Yjs document model (`ILDocModel` over the yrs C FFI, from S-1) edit InterlinedList documents reliably? The two unknowns S-1 left open are **(a) the TextKit 2 bridge under IME and remote updates** and **(b) tables without `NSTextTable`**. If either fails, 1.0 falls back to D-2 (Markdown saves with the live-edit guard).

**Verdict**

| | Result |
|---|---|
| **(a) TextKit 2 bridge under IME and remote updates** | **Pass with caveats** |
| **(b) Tables** | **Pass with caveats** |

**Recommendation: keep Yjs editing in 1.0** (D-22 as recommended), on three conditions listed in section 7. The decision stays with the owner.

Date: 2026-12-17. Time spent: about one day. Branch: `d22-gate-textkit-yjs` (worktree `agent-abe1cd0e464ac8ce8`). Nothing in `ILDocumentsFeature` was changed.

---

## 1. What was built

A new target, **`ILDocEditor`** (depends on `ILDocModel`, `ILCore`, `ILDesign`; added only when `CYrs.xcframework` exists, like `ILDocModel`).

| Area | Files | What it does |
|---|---|---|
| Tree commands | `Model/EditorCommands.swift`, `DeleteLines.swift`, `Normalizer.swift`, `Tables.swift`, `PMNode+Editing.swift` | Tiptap/ProseMirror behaviour as **pure functions over the ProseMirror tree**: `splitBlock`/`splitListItem` (an empty item lifts out), `joinBackward`/`joinForward` (list items, quotes, leaves, first heading), `sinkListItem`/`liftListItem`, `toggleList`, `setBlockType`, `toggleTask`, `toggleMark` across blocks, multi-block deletion, multi-line paste, block insertion, table rows/columns. A normalizer keeps the tree valid (list items start with a paragraph, cells never empty, ragged tables padded like `fixTables`). |
| Diff writer | `ILDocModel/TreeSync.swift` | A port of y-prosemirror's `updateYFragment`: a command's result is written to Yjs as a **minimal diff** (unchanged elements and text runs keep their Yjs identity, text runs get one delete+insert at the common prefix/suffix, formatting only where marks differ). This is how the website writes ProseMirror transactions into Yjs, so concurrent edits inside untouched nodes survive. |
| Bridge | `Bridge/DocumentModelBridge.swift`, `DocTextView.swift`, `LineRenderer.swift`, `BlockLayoutFragment.swift`, `Attachments.swift`, `RemoteCursors.swift` | `NSTextView` with `NSTextContentStorage`/`NSTextLayoutManager`. The S-1 buffer model (one line per textblock, U+FFFC leaves, U+2028 hard breaks) so buffer offsets equal ProseMirror offsets. Markers (bullets, numbers, checkboxes, quote bars, code background) are drawn by a custom `NSTextLayoutFragment`, not stored as text. Embeds, rules, images and tables are `NSTextAttachmentViewProvider` views. |
| Engine | `Engine/EditorDocument.swift` | Owns the `YrsDocument`, the yrs `UndoManager` (local origin only), and fan-out of local, remote and undo changes to every view (main editor and cell editors) with selection save/restore. |
| Tables | `Table/TableAttachment.swift` | A table is one attachment line whose view is a grid of cell editors; **each cell is its own `DocTextView` + `DocumentModelBridge` scoped to the cell's path**, bound to the same Yjs document. |
| Sync | `Sync/YjsDocumentSync.swift`, `DocumentSyncAPI.swift`, `YjsContentStore.swift` | `/state` load, schema check (mismatch → read-only), 250 ms batching, 256 KB limit, watermark gap → `/state` reload, reconnect catch-up that re-sends what the server lacks, offline retry with backoff. `YjsContentStore` is the `DocumentContentStore` adapter. |
| Awareness | `Sync/DocumentAwareness.swift` | y-protocols awareness encoding (not in yffi), `{user, cursor: {anchor, head}}` with Yjs relative positions, ≤ 1 publish/s with a trailing publish, 15 s heartbeat, newcomer answer, removal on close; remote carets, name flags and selections. |
| Wiring | `CollaborativeDocumentEditor.swift` | Sync + bridge + awareness for one window, plus a SwiftUI host view. |
| Mock | `ILMock/MockYjs.swift`, `MockDocumentHandlers.swift` | `GET /state` and `POST /updates` with a real per-document yrs state (seeded from the mock Markdown), shared watermark counter, `doc.update` events, test hooks (lost events, other editors' updates, schema override). Behind `IL_YRS`, defined only when `CYrs` exists, so a clone without Rust still builds. `MockCall`/`MockReply` gained binary bodies. |

`ILDocModel` gained only additive API (`TreeSync.swift`): `node(at:)`/`children(at:)`, single-transaction `replaceText`, the diff writer `replaceChildren`, `YrsUndoManager`, `anchorJSON`/`resolveAnchor` (relative positions that also work in empty blocks), plus a `localOrigin` on `YrsDocument` and one bug fix (section 2).

```sh
scripts/build-yrs.sh && cd Packages/ILKit && swift package --manifest-cache none describe >/dev/null
swift test --filter ILDocEditorTests                                    # 56 tests
IL_D22_FUZZ_STEPS=600 IL_D22_FUZZ_SEED_BASE=3 swift test --filter randomConcurrent
swift test -c release -Xswiftc -enable-testing --filter EditorPerformanceTests
docs/spikes/s1/run-d22-replay.sh                                        # needs Node 18+
IL_D22_SNAPSHOT_DIR=/tmp swift test --filter RenderingTests             # writes d22-editor.png
```

![The prototype rendering a document in an offscreen window](d22/editor-render.png)

*Offscreen render from `RenderingTests` (dark appearance): marks, nested bullets, a lettered ordered list, task checkboxes, quote bar, code block, rule, embed card, a table of cell editors, and a collaborator's caret, name flag and selection over "quoted".*

### How the bridge maps edits

- **Every buffer change** (typing, deletion, paste, drop, autocorrect, dictation, Writing Tools, input methods) passes through `shouldChangeText(in:replacementString:)`, which hands it to the bridge.
- **Typing inside one textblock is buffer-first.** The edit becomes one `replaceText` transaction on the `Y.XmlText` at the caret (so concurrent typing merges per character), the text view applies it, and the inserted run is restyled. Marks follow ProseMirror's `$pos.marks()`; ⌘B with no selection sets stored marks.
- **Everything structural is model-first.** Return, Backspace at a line start, Delete at a line end, Tab/Shift-Tab, selections across lines, paste, heading/list/task/mark commands and table structure run a tree command, write the diff, re-render only the top-level blocks that changed, and place the caret. Each command is its own undo step.
- **Input methods.** While `hasMarkedText()` nothing goes to Yjs. When the composition commits (`insertText`, `unmarkText`, or an empty `setMarkedText`), the line is diffed against the model and written as **one** update. Remote changes that arrive meanwhile are queued and applied after the commit, so the marked range is never rewritten under the input method. Composing over a selection that spans blocks deletes it structurally first.
- **Remote updates and undo.** Each view saves its selection as Yjs relative positions (including empty blocks, which y-prosemirror anchors to the element), the update is applied, changed top-level blocks are re-rendered, and the selection is restored. Undo uses the yrs `UndoManager` tracking only the local origin, so it never reverts a collaborator's change, and sends its own update.

## 2. Test results

`swift test` (Swift Testing, debug, Apple silicon): **every suite passes**.

| Suite | Tests |
|---|---|
| ILCoreTests | 92 (unchanged, with the mock changes) |
| ILDocModelTests | 30 (unchanged) |
| **ILDocEditorTests** | **56 (new)** |
| ILGridTests | 27 |
| ILListsFeatureTests | 41 |

`ListGridModelTests.pasteUpdatesExistingRowsCreatesNewOnesAndUndoesAsOne` failed once in the first baseline run on `main` before any change here and passed on every rerun: a pre-existing flaky test, not related.

**ILDocEditorTests** (all through the real `NSTextView` entry points: `insertText`, `deleteBackward`, `insertNewline`, `insertTab`, `setMarkedText`, `unmarkText`):

- `BlockEditingTests` (23): typing, replacing and deleting with marks; UTF-16 and emoji clusters; Return in paragraphs, headings, list items (empty item lifts out), task items (new item unchecked) and code blocks; Shift-Return hard break; Backspace joins (paragraphs, list items with sub-lists, first list item lifts, quote lift, first heading → paragraph, after a rule or embed); Delete joins; Tab/Shift-Tab nesting and un-nesting (including task lists, first item no-op, tab character outside lists); heading level changes; task toggle by character index **and by hit-testing the drawn checkbox**; list toggles; marks across blocks and stored marks; selection across blocks typed over; multi-line paste into paragraphs and lists; inserting and typing around leaves.
- `InputMethodAndUndoTests` (9): Japanese-style composition (`k → か → かん → 漢 → 漢字`) writes nothing until commit and then one update; remote updates queued during composition and applied after it, caret kept; `unmarkText` commit and Escape cancel; composing over a cross-block selection; undo/redo of typing and structure; undo reverts only your own changes; remote edits keep the local selection (same paragraph, new paragraph above, after it), the caret in an empty block and inside lists; a remote delete of the caret's block.
- `ConvergenceTests` (9): a scripted concurrent session, and a **seeded random fuzz of two editors driven through their text views** (typing, Backspace/Delete, Return, Tab/Shift-Tab, headings, list toggles, marks, paste, selection replace, IME commits, undo) with partial, delayed delivery. After **every step** each editor checks that its cached tree equals Yjs and its buffer equals a fresh render. Default 8 seeds × 120 steps. On the final code, also run with 8 seeds × 600 steps and 96 seeds × 300 steps (`IL_D22_FUZZ_SEED_BASE` 0–11): all converge.
- `TableTests` (9): see section 4.
- `SyncTests` (9), against the mock API through the real generated client and middlewares:
  - `/state` opens with embeds intact;
  - four edits within 250 ms are **one** POST, and the server's Yjs state and Markdown follow;
  - `doc.update` from the website applies;
  - a lost event (`prev_watermark` ahead) reloads `/state`;
  - offline: the edit is kept, shows **Not saved**, and is retried;
  - reconnect (`realtime.connected`) reloads and then sends;
  - a write the server acknowledged but lost is re-sent after the next reload;
  - a batch over the size limit is sent as its individual updates;
  - a newer `schema_version` opens read-only, sends nothing, and still shows others' edits;
  - `YjsContentStore` reads Yjs as Markdown (the `il-embed` link included), works under the existing `DocumentEditor`, and refuses Markdown overwrites;
  - awareness: published to `doc/{id}/awareness`, throttled to one publish per burst, the codec matches y-protocols byte for byte, and a collaborator's cursor resolves, follows local typing, and disappears when they leave.
- `RenderingTests` (1): lays out in a real offscreen window (the screenshot above). `EditorPerformanceTests` (1): section 5. `InteropReplayTests` (2 + 5 seeds): run only by the replay script. `SmokeTests` (1).

Without `CYrs.xcframework` (a fresh clone without Rust), the package still builds and ILCoreTests, ILGridTests and ILListsFeatureTests pass: `ILDocEditor` and the mock's Yjs routes drop out, as `ILDocModel` does.

**Bugs the fuzz found (fixed):**
1. A command could leave `content: []` where Yjs reads no content, so the cached tree differed from Yjs. The normalizer now tidies it.
2. **An S-1 bug that aborts the process:** `YrsDocument.relativePositionJSON` computed a negative index into yffi for a caret just before an inline leaf (hard break or image) at the start of a block, and yffi aborts on out-of-range input. Reached by remote updates arriving while the caret is there. Fixed in `ILDocModel/RelativePosition.swift`.

### Replay against the real Yjs + y-prosemirror

`docs/spikes/s1/run-d22-replay.sh` (Node 25, `yjs` 13.6, `@tiptap/y-tiptap`, the web editor's schema rebuilt from `doc-schema.json`) extends the S-1 harness. `InteropReplayTests` opens S-1's JS-made fixture (every node and mark), makes a Mac editing session **through the text view**, and writes its 152 updates. The session covers typing, heading level, stored italic, Return/Tab/Shift-Tab in lists, a task tick, a Backspace join, receiving the website's concurrent edit mid-session, a selection across a quote and a code block typed over, multi-line paste into a numbered list, an IME commit, an embed and a rule, cell typing, an added row and column, undo, and 150 random edits. It also writes five two-Mac view-level fuzz sessions. `replay.mjs` checks:

| Check | Result |
|---|---|
| The Mac's updates applied in Yjs give exactly the Mac's tree | PASS |
| The same with the updates delivered out of order (the website's last, the Mac's reversed) | PASS |
| State vectors match | PASS |
| The result passes the web schema (`Node.check()`), and the web editor's loader (`yXmlFragmentToProseMirrorRootNode`) loads it without rewriting anything | PASS |
| The website then edits on top of it through its own path (ProseMirror transaction → `updateYFragment`), and the result is still valid | PASS |
| Five two-Mac fuzz sessions (200 view-level edits each, delayed delivery) load in Yjs as the same tree and pass the web schema | PASS 5/5 |

## 3. Verdict (a): the TextKit 2 bridge under IME and remote updates — pass with caveats

**Why it passes.** The design S-1 sketched holds up in code: one choke point (`shouldChangeText`) for every buffer change; buffer-first typing and model-first structure; compositions held back from Yjs and committed as one update; remote changes queued during composition; selections restored from Yjs relative positions. Under a two-editor view-level fuzz with delayed, partial delivery, the buffer never drifted from the model (checked after every step), and both editors converged every time. The Mac's updates replay exactly in the real Yjs + y-prosemirror, pass the web schema, and the web editor keeps editing on top of them. Local edits stay within the 16 ms keystroke budget on a 2 MB document (section 5).

**Caveats** (none of them blocks the approach; each is work, listed in section 6):

1. **Input methods were driven through the same `NSTextInputClient` calls an IME makes** (`setMarkedText`, `insertText`, `unmarkText`), not by real input methods. A manual pass with Japanese (Kotoeri), Chinese (Pinyin), Korean (2-Set), press-and-hold accents, dictation and Writing Tools is still needed. Writing Tools' multi-paragraph rewrites go through the structural path today: the text comes back right, but marks inside the rewritten span are lost. It needs a block-level diff.
2. **A remote update re-reads the whole tree** (about 41 ms at 2 MB, under 1 ms for typical documents) and diffs top-level blocks. For large documents, scope the refresh with `observe_deep` event paths (yffi has them) and cache `Branch` pointers per line, as S-1 suggested.
3. **Markers aren't text.** Bullets, numbers and checkboxes are drawn by the layout fragment, so VoiceOver doesn't announce them. This needs accessibility work (custom accessibility elements for checkboxes, list-item context).
4. **Not built:** rich paste (HTML → nodes; plain text keeps the structure rules), input rules (`# `, `- `, `[ ] `, ```` ``` ````), link editing, arrow-key navigation into and out of tables and around leaves, drag to move blocks, live embed cards (currently a static card) and image loading.
5. **Not tested against the live service:** the 10-minute website soak (S-1 "done when") needs the real AppSync connection and a test account (#546).

## 4. Verdict (b): tables — pass with caveats

**Approach:** a table is one U+FFFC line in the main editor. Its `NSTextAttachmentViewProvider` view is a grid of cell editors, and **each cell is a full `DocTextView` + `DocumentModelBridge` scoped to `table/row/cell`**, bound to the same Yjs document. Cells get every editing rule for free (marks, lists inside cells, IME, undo) and concurrent cell edits merge per character. The table attachment and its view are updated in place on remote and structural changes, so cell editors (and their focus and selection) survive.

**What holds up (tests in `TableTests`, render in the screenshot above):**

- Typing, Return (a new paragraph inside the cell, as the schema allows `block+`), Backspace at a cell start (stays in the cell) and undo inside cells.
- Adding and removing rows and columns (header rows get header cells). The editors of surviving cells are kept. Tab moves to the next cell, and Tab in the last cell adds a row (prosemirror-tables `goToNextCell`).
- Concurrent edits: A types in a cell while B inserts a row above it and types in another cell. Both converge, and A's cell editor follows its cell down a row.
- The table moving: when B inserts paragraphs above the table, A's cell editors re-scope to the new path, keep their selection, and keep editing the right cell.
- Rendering: equal-width columns, header shading, row heights from the cell content.

**Caveats:**

1. **Concurrent "add row" + "add column" leaves a ragged table** (rows of 3, 3 and 2 cells), identically on every client: Yjs merges structure, not table semantics. The website relies on prosemirror-tables' `fixTables` to pad it. The prototype **renders the ragged table and pads it on the next local structure edit**, but deliberately not on receipt: if every client padded on receipt, the padding itself would be concurrent and could double. *Core-team question 1.*
2. **No cell selection** (prosemirror-tables `CellSelection`): you can't select across cells, or from body text into a table, to copy or delete. Find (⌘F) doesn't search inside cells, because they're separate text views. Both need a custom selection and find layer over the grid.
3. `colspan`/`rowspan` are kept in the model but drawn as plain cells. `colwidth` isn't applied, and there's no column resizing.
4. **One `NSTextView` per cell** is fine for typical tables but wasn't measured for large ones (for example 50 × 10). The production version should render cells as static text and create the editor on focus.
5. Remote carets aren't drawn inside cells yet (the main editor draws them).

None of these needs `NSTextTable` or a fall back to TextKit 1. The approach is sound, and the remaining work is ordinary feature work.

## 5. Performance

A document at the 2 MB limit (11,236 blocks, 1.79 M UTF-16 buffer), release build, Apple silicon, through the whole bridge including `NSTextView` (`EditorPerformanceTests`):

| Step | Time |
|---|---|
| Open from a `/state` body (load into yrs, read the tree, render, fill TextKit 2) | **0.36 s** |
| One keystroke at the end / in the middle | **0.8 ms / 1.4 ms** |
| Return in the middle (structural command + diff write + re-render) | **6.0 ms** |
| Backspace at a line start (join) | 5.4 ms |
| A remote update, selection kept | 38 ms |
| Undo | 34 ms |

Local editing is well inside the 16 ms keystroke budget (spec 18). Remote updates and undo re-read the whole tree, which is the cost to remove with `observe_deep`-scoped refreshes. These numbers exclude on-screen drawing (no window), which TextKit 2 limits to the viewport. The first measurement of the open (1.6 s) also included writing the whole document into yrs from scratch (about 0.65 s, which opening never does) and per-run `NSFontManager` conversions; with a font cache and measured from a `/state` body it is 0.36 s, and the attributed string could still be built off the main actor.

## 6. What's left for a shippable editor

S-1 estimated **16–20 engineer-weeks** for the whole Yjs editor. The gate built the riskiest parts at prototype quality (the bridge core, the structural command set for blocks and lists, the table approach, sync, awareness and undo) and showed they work. What remains:

| Work | Engineer-weeks |
|---|---|
| Bridge hardening: `observe_deep`-scoped refresh, cached branch pointers, off-main initial render; manual IME/dictation/Writing Tools pass and block-level diff for multi-paragraph replacements; accessibility of markers and checkboxes | 3 |
| Command parity with Tiptap: input rules (Markdown shortcuts), links (edit/remove, paste URL), code-block language, ordered-list start, arrow keys around leaves and tables, copy as Markdown/HTML, **rich paste (HTML → nodes)**, drag to move blocks, slash commands | 4 |
| Rendering: images (load, size, alt text), live embed cards through the link router, toolbar and Format menu state, writing mode | 2 |
| Tables to production: lazy cell editors, cell selection, copy and delete, find in cells, `colspan`/`rowspan`/`colwidth`, keyboard navigation in and out, remote carets in cells | 2.5 |
| Sync to production: persistent Outbox (unsent updates survive quit), yffi fork (`ymerge_updates`, `catch_unwind`), release-asset xcframework in CI | 1.5 |
| JS interop and fuzz in CI (the harness exists), the 10-minute website soak, UI tests, bug fixing | 2 |
| **Total remaining** | **about 15 weeks (13–17)** |

That is about 3.5 months for one engineer, consistent with S-1's estimate minus the roughly 3–4 weeks of work this gate already did. The Markdown fallback (D-2 with the live-edit guard) is already built, so the comparison is **about 15 more weeks for live co-editing** against **0–2 weeks to polish the Markdown editor**. That fallback still has A-9 (overwriting live web edits) and depends on A-18 (embeds surviving the conversion).

## 7. Recommendation for D-22

**Keep Yjs editing in 1.0 (D-22 as recommended).** Both gate questions pass with caveats, and none of the caveats is architectural. The fallback isn't needed on technical grounds. If schedule rather than risk is the concern, the S-1 alternative still stands: ship 1.0 on the Markdown path and use `YjsContentStore` for reading, so embeds and live content display correctly (it already plugs into the existing `DocumentEditor` unchanged), with Yjs editing after 1.0.

Conditions, in the first two weeks of the Phase 3 editor work:

1. A **manual input-method pass** (Japanese, Chinese, Korean, accents, dictation, Writing Tools) on the prototype in a real window. If an input method can't be made to work without writing to Yjs during composition, fall back.
2. **The 10-minute co-edit with the website** over real AppSync, with a test account. This was S-1's "done when" and needs #546 or the owner's account.
3. **The core team answers question 1** (`fixTables` on remote changes) before table editing ships.

## 8. Questions for the core team

1. **Ragged tables.** Does the website run prosemirror-tables `fixTables` (or any `appendTransaction` normalization) on transactions that come from y-sync? If two web clients both pad a ragged table on receipt, the padding duplicates. What should native clients do: pad on receipt, or leave it to the next local edit, as the prototype does?
2. **Awareness payload and colour.** Is `user.color` always `#rrggbb`, and is there a canonical per-user colour so the Mac matches the website? AppSync delivers `doc/{id}/awareness` events under the `doc/{id}` subscription. Please confirm that `type: "awareness"` with `data: {update, client}` is the shape clients receive (ListPresence found client events arrive flat).
3. **Batch encoding.** yffi has no `mergeUpdates`, so the Mac posts `encodeStateAsUpdate(since:)` from its last acknowledged clock. That includes the document's whole delete set. Is that acceptable in size and for compaction, or should we fork yffi to add `ymerge_updates_v1` (about 10 lines of Rust)?
4. **`doc` rate class.** Typing posts at most 4 updates per second per open document. What are the `doc` rate-class limits, and is 250 ms batching right?
5. **Schema changes.** Any `schema_version` change makes every installed Mac app read-only for that document. Will additive changes (a new optional attribute) bump the version? A compatibility policy, or a list of tolerated additions, would avoid needless read-only documents.
6. **Concurrent `code` + another mark** (S-1 finding 1) is still open. It happens between web clients too.
