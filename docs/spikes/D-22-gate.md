# D-22 gate: TextKit 2 editor bound to the Yjs model

**Question (decisions.md D-22, spec 17.4/17.5):** Can a TextKit 2 editor bound to the Yjs document model (`ILDocModel` over the yrs C FFI, from S-1) edit InterlinedList documents reliably? The two unknowns S-1 left open are **(a) the TextKit 2 bridge under IME and remote updates** and **(b) tables without `NSTextTable`**. If either fails, 1.0 falls back to D-2 (Markdown saves with the live-edit guard).

**Verdict**

| | Result |
|---|---|
| **(a) TextKit 2 bridge under IME and remote updates** | **Pass with caveats** |
| **(b) Tables** | **Pass with caveats** |

**Recommendation: keep Yjs editing in 1.0** (D-22 as recommended), on three conditions listed in section 7. The decision stays with the owner.

Date: 2026-12-17. Time spent: about one day. Branch: `d22-gate-textkit-yjs` (worktree `agent-abe1cd0e464ac8ce8`). Nothing in `ILDocumentsFeature` was changed.

**Update 2026-12-18:** the owner decided D-22 (Yjs editing in 1.0). The document window now uses `ILDocEditor`, and most of the editor work in section 6 is built. Section 9 lists what was built, the tests, and what remains (about 10 engineer-weeks, down from 15). A second pass the same day (section 9.5) built tables to production, the persistent outbox, CI for the editor, the code block language picker, ordered-list start numbers, bridge hardening and drops onto documents; about 6 engineer-weeks remain (section 9.6). Sections 1–8 are the gate report as written.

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
7. **`ilEmbed.label`** (added 2026-12-18). The Mac sets `label` to the item's title when an embed comes from a slash command, and leaves it out when a pasted link is embedded (the card loads the title live). Does the website need `label`, and does it ever refresh it when the item is renamed?
8. **Embeds on the clipboard** (added 2026-12-18). The Mac copies an embed as `<div data-type="il-embed" data-url="…" data-label="…">` and reads it back. What HTML does the website's editor write for `ilEmbed` on copy (its `renderHTML`/`parseHTML`), so embeds survive copy and paste between the website and the Mac in both directions?
9. **Live embed cards** (added 2026-12-18). Cards are loaded once when shown (message, list or document metadata). Is there a realtime channel a document viewer may subscribe to for changes to the embedded items (for example `message/{id}` or `list/{id}` events without being a member), or should cards refresh on open and on focus only?

10. **Send to… at a drop point** (added 2026-12-18, A-47). `into.position` is `end` or `after_heading` (matched by text). A message, row or list dropped between two paragraphs lands after the heading above. Would the API accept a Yjs relative position (`{kind: "at", relative_position}`) so drops land exactly where they're dropped?
11. **Code block languages** (added 2026-12-18, A-48). `codeBlock.language` is a free string. Which ids does the website's highlighter know? The Mac offers lowlight's `common` set and shows any other value as is.

## 9. Phase 3 editor work (2026-12-18)

The owner decided D-22 on 2026-12-18. This pass switched the document window to the Yjs editor and built most of section 6. Branch: `worktree-agent-ae898d58d7f7a6198`.

### 9.1 The document window

`DocumentWindow` picks its editor through a `DocumentEditingBackend` protocol (`ILDocumentsFeature/EditingBackend.swift`):

- **`LiveEditingBackend`** (Yjs, `CollaborativeDocumentEditor`) when the build has `CYrs` and `DocumentEditingMode.choose` sees a matching `schema_version` (spec 7.3 step 5).
- **`MarkdownEditingBackend`** (the D-2 editor with the live-edit guard) when the build has no yrs library, and **read-only** with "This document uses newer formatting…" on a schema mismatch (no Markdown writes).

Header, save status (Saving… / Saved / Not saved with Retry / Read only), comments, versions, share, publish, export, print, Send to…, writing mode and the formatting toolbar work against either. In the Yjs editor the side pane shows the Markdown source instead of a preview, the toolbar shows the active formatting, ⌘K opens a link sheet, open comments' quotes are highlighted (a click focuses the thread), and a version restore arrives as a live `doc.update` (the mock now sends the real update). A **Format** menu (spec 4.3 shortcuts, plus Move Block Up/Down) drives the focused document. `ILDocumentsFeature` depends on `ILDocEditor` only when the xcframework exists (same pattern as `ILDocModel`); a clone without Rust still builds and opens the Markdown editor.

Shell hooks (small and separate): `ILAppShell/DocumentCommands.swift` re-exports the Format menu, and `App/InterlinedListApp.swift` adds it to `.commands`. Embedded documents and lists open through SwiftUI `openWindow` (the app's existing `document`/`list` window groups); anything else opens on the website. No sidebar code changed.

### 9.2 Editor features built

| Feature | Where | Notes |
|---|---|---|
| Links | `Model/FormattingCommands.swift`, `DocumentModelBridge+Formatting.swift` | Set on a selection, edit or remove the link around the caret, insert a URL as a link. Tiptap's link attributes (`target`, `rel`, null `class`/`title`) so the website sees identical marks. |
| Toolbar / Format menu | `DocumentModelBridge+Formatting.swift` | Every `MarkdownAction` as a tree command, with active state (`isActive`); quote toggle (wraps the list around an item), code block toggle, rule, table, image. |
| Markdown shortcuts | `Model/InputRules.swift`, `DocumentModelBridge+InputRules.swift` | `#`–`######`, `-`/`*`/`+`, `1.` (start kept), `[ ]`/`[x]`, `>`, ```` ```lang ```` (also on Return), `---`; inline `**`, `__`, `*`, `_`, `` ` ``, `~~`. Not in a list item's first paragraph or code blocks, as on the website. Backspace right after a shortcut undoes it and leaves the typed text. |
| Rich and plain paste, copy | `Paste/HTMLImporter.swift`, `AttributedImporter.swift`, `HTMLSerializer.swift`, `Model/InsertFragment.swift`, `DocumentModelBridge+Paste.swift` | Order: the editor's own slice (ProseMirror JSON) → HTML (Tiptap, GitHub task lists, Google Docs and Word inline CSS, tables, code with language) → RTF (`NSTextList` lists, traits, links, monospaced code) → plain text. Paste and Match Style keeps the structure rules. Pasted blocks split the paragraph around them; lists pasted into a list become items. Copy writes slice, HTML and plain text. |
| Live embed cards | `Embeds/EmbedProvider.swift`, `EmbedCardView.swift` | `EmbedProvider` protocol; `SessionEmbedProvider` loads cards through `session.messages`, `session.lists`, `session.documents` and opens through the window's route callback. Click opens; the context menu opens, moves or removes; dragging a card moves its block. |
| Paste a link | `DocumentModelBridge+Paste.swift` | A lone InterlinedList message/list/document URL pops up **Embed** (highlighted, Return), **Insert Content** (message text, the document's HTML export, or the list's title and description) or **Keep Link**. |
| Slash commands | `Embeds/SlashMenu.swift` | `/message`, `/list`, `/doc`, `/embed` at the start of a paragraph: a popover lists commands, then the person's items (debounced search) or the pasted link; arrows, Return, Tab and Escape drive it; the paragraph becomes an `ilEmbed` with the title as `label`. |
| Arrow keys and tables | `Table/TableNavigation.swift` | Up/Down/Left/Right enter a table from the neighbouring line, move between cells at their edges (wrapped lines move inside the cell first), and leave the table (adding a paragraph after a last-block table). |
| Moving blocks | `Bridge/BlockHandle.swift`, `DocTextView` | A grip in the left margin beside the hovered top-level block drags it; the drop lands before or after the block under the pointer. Move Block Up/Down (⌃⌘↑/↓) moves the list item or top-level block at the caret. Dragging selected text inside the app copies (moving it through the text system's offsets would bypass the tree). |
| Images | `Embeds/ImageAttachment.swift` | Insert after upload (`purpose: "document"`) with the alt prompt; pasted or dropped image files and image data go through the same prompt. Images load through a cached loader, scale to the line (≤ 480 pt tall), and the context menu edits the alt text. |
| Writing Tools | `DocumentModelBridge+WritingTools.swift` | `writingToolsBehavior = .complete`, plain-text results. A replacement with the same number of lines as it replaces is diffed line by line, so block types, list items and the marks outside the rewritten words survive (also Find & Replace and multi-paragraph autocorrection). Collaborators' changes wait while Writing Tools is active, like a composition. |
| VoiceOver | `Bridge/Accessibility.swift` | Task checkboxes are accessibility checkboxes (value, press toggles). **List Items** and **Tasks** rotors announce "Bullet, level 2: …", "3. …", "Done task: …". |
| Scoped remote updates | `ILDocModel/TopLevelChanges.swift`, `EditorDocument`, bridge | A deep observer collects `observe_deep` event paths while an update or undo applies; the main editor re-reads only the touched top-level blocks, and cell editors of untouched tables don't refresh. A change to the root's own children still re-reads everything. |
| Send to… bubble | `Bridge/SelectionBubble.swift` | A small **Send to…** button over a selection opens Send to… with the selection's Markdown; also on the toolbar and in More. |

### 9.3 Tests

`swift test`, debug, Apple silicon: every suite passes (ILCoreTests 95 (was 92), ILDocModelTests 30, **ILDocEditorTests 97** (was 56), ILGridTests 27, ILListsFeatureTests 41). New ILDocEditor suites: `FormattingTests` (toolbar actions and state, links, images, block moves, selection text, comment highlights, a version restore reaching an open editor through the mock), `InputRuleTests` (including Tiptap's exit from a code block on a third Return, now built), `PasteAndEmbedTests` (HTML from the web and office apps, Google Docs' bold wrapper, own HTML round trip, RTF, fragment insertion, list-into-list, pasteboard copy/paste, paste-a-link's three choices, embed cards, `SessionEmbedProvider` against the mock), `SlashAndNavigationTests` (slash menu, table arrows, block drops), `ScopedRefreshTests`, `WritingToolsAndAccessibilityTests`, `ImageAndBubbleTests`. ILCoreTests gained `DocumentEditingModeTests` (mode choice, read-only Markdown never writes, link input). The two-editor view-level fuzz still checks after every step that each editor's tree equals Yjs and its buffer equals a fresh render, now with scoped refreshes (also run with 2 × 8 seeds × 600 steps: all converge). UI tests (`UITests/DocumentsUITests.swift`) cover the Yjs editor's toolbar state, Markdown shortcuts with a slash embed, the link sheet and the Send to… bubble; they compile but haven't run (Automation Mode is off on the development Mac). The JS replay (`run-d22-replay.sh`, Node 25) passes every check. Its Mac session now also covers Markdown shortcuts (heading, ordered list from 3, code fence with a language), an inline bold shortcut, a link, rich paste of HTML with a task list, a slash embed, a block move, an inline image, a quote toggle and a two-line Writing Tools–style rewrite: 205 updates replay to the Mac's tree in order and out of order, pass the web schema and load in the web editor unchanged.

Performance (release, 2 MB document, `EditorPerformanceTests`): open 0.39 s, keystroke 1.2–1.3 ms, Return 6.2 ms, Backspace join 6.0 ms, **remote update 9.8 ms (was 38 ms)** for seven keystroke updates in one block, undo 36 ms. The undo measured reverts a Backspace join, which changes the root's children, so it still re-reads everything; undoing typing is scoped like a remote update.

### 9.4 What remained after the first pass (superseded by 9.6)

| Work | Engineer-weeks |
|---|---|
| The D-22 conditions: manual input-method pass (Kotoeri, Pinyin, 2-Set Korean, accents, dictation, Writing Tools on real text), the 10-minute website co-edit over real AppSync (#546), the core team's answer on table padding (question 1), and the fixes they bring | 1.5 |
| Tables to production: lazy cell editors, cell selection, copy and delete across cells, find in cells, `colspan`/`rowspan`/`colwidth`, remote carets in cells | 2.5 |
| Sync to production: persistent Outbox (unsent updates survive quit), yffi fork (`ymerge_updates`, `catch_unwind`), release-asset xcframework in CI | 1.5 |
| Bridge hardening: off-main initial render, cached branch pointers; arrow keys around inline leaves; code-block language picker; ordered-list start editing | 1 |
| Drag and drop from elsewhere (spec 12 "Other ways in"): messages, rows and lists dropped onto a document; nested block moves (list items by grip) with a drop indicator | 1 |
| Embeds and images polish: live card refresh (question 9), image resize and `width`/`height`, upload placeholder while uploading, print from the TextKit view | 0.5 |
| Accessibility pass with VoiceOver users and Accessibility Inspector; rich Writing Tools results (lists, tables) | 0.5 |
| JS interop and fuzz in CI, running the UI tests (Automation Mode), bug fixing | 1.5 |
| **Total remaining** | **about 10 weeks (8–12)** |

### 9.5 Second pass (2026-12-18): what was built

Everything in 9.4 that needs no human or core-team input. Branch: `worktree-agent-a23f41b89aefa6dd0`.

| Area | Where | What it does |
|---|---|---|
| Merged cells and the grid | `Model/TableMap.swift`, `Model/Tables.swift` | `TableMap` places cells on the grid with `colspan`/`rowspan` as prosemirror-tables stores them (holes for ragged rows, overlong row spans clipped). Commands are rectangle arithmetic on placed cells, then the rows are rebuilt: a row or column inserted through a merged cell widens it; deleting one shrinks it (a merged cell starting in a deleted row moves down); `mergeCells` (content of every non-empty cell, `colwidth` per column), `splitCell`, `toggleHeaderRow`/`toggleHeaderColumn`, `clearCells`, `subTable`, `pasteCells` (grows the table), `setColumnWidth`. |
| Column widths | `Table/TableGridView.swift` | `colwidth` (one entry per spanned column, 0 = unset) is applied when drawing; unset columns share what's left; everything scales down to fit the line. Dragging a column's right border shows a guide and writes `colwidth` on every cell in the column once, on release (`columnResizing` writes it the same way). **Reset Column Width** in the menu. |
| Cell selection, copy, delete, paste | `TableAttachment.swift`, `TableGridView.swift`, `DocTextView` | Shift-click another cell, drag out of a cell into another, or Shift-arrows: a rectangle of cells (grown so no merged cell sticks out), drawn over the grid, which takes the keyboard. Copy writes the editor's slice (a table), HTML and tab-separated text; Cut and Delete/Backspace empty the cells; Paste (of copied cells, or tab-separated text from a spreadsheet) fills cells from the selection or the caret's cell, adding rows and columns as needed; Escape and plain arrows return to a cell. |
| Find in cells | `Bridge/DocumentFinder.swift` | One `NSTextFinderClient` for ⌘F, Find Next/Previous, Use Selection for Find and Replace (All): a virtual string of the main buffer with each table's U+FFFC replaced by its cells' text in reading order, each piece a search boundary. A match in a cell makes that cell's editor (if it was static) and selects in it; Replace goes through the normal edit path of the view holding the match. |
| Lazy cell editors | `TableAttachment`, `TableGridView` | Cells holding only textblocks are drawn as static text until clicked, focused by the keyboard, searched or edited in code; others (lists, images) get an editor up front. Measured heights are cached per cell; a change to one cell re-reads only that cell from Yjs, re-measures it and redraws it. Views skip notifications for paths they don't overlap (an edit in one cell no longer refreshes every other cell editor). |
| Table menu and hover buttons | `TableGridView.swift` (`TableMenu`) | Right-click a cell (static or editing): Insert Row Above/Below, Insert Column Left/Right, Delete Row/Column, Merge Cells, Split Cell, Header Row, Header Column, Reset Column Width, Delete Table. Hovering the table shows **+** buttons below it (add a row) and to its right (add a column). |
| Ragged tables (A-36 unanswered) | `Model/Normalizer.swift` | Kept as before: never padded on receipt; padded on the next local structure edit. Padding is now hole-aware (merged cells count on the grid) and clips row spans that run past the last row. |
| Persistent outbox | `Sync/DocumentOutbox.swift`, `YjsDocumentSync` | Every local update is written (fsynced append) to `Application Support/<bundle>/DocumentOutbox/<account>/<document>.ilyjs` in the app's container before it's posted, with its client and clock range. Acknowledged entries leave the file. On open, entries the server's state vector already covers are skipped (a delete-only entry counts as known once the server has anything later from that client, since every post carries the whole delete set); the rest are applied before the editor shows and posted with the next batch under the earlier session's client. A record cut short by a crash is ignored. |
| Not yet saved, close warning | `YjsDocumentSync.Status.offline`, `LiveEditingBackend`, `ILDesign/WindowCloseGuard.swift`, `DocumentWindow` | An offline post shows **Not yet saved** ("kept on this Mac") with Retry. Closing the window while offline with unsent changes asks first (**Keep Open** / **Close Anyway**), through a window-delegate proxy in front of SwiftUI's. |
| Code block language | `Bridge/DocumentModelBridge+Blocks.swift` | A small pop-up at the top right of the code block with the caret (lowlight's `common` ids; an unknown value the website set is shown as is), and **Code Language ▸** in the context menu. Plain Text removes the attribute. |
| Ordered-list start | same | Click a list's number, or **Start Numbering At…** in the context menu: a popover with a field and a stepper sets `start` on the innermost ordered list (hosts can replace the popover with `onRequestListStart`). |
| Bridge hardening | `DocumentModelBridge` | A command while an input method is composing (toolbar, menu) commits the composition first. Before a partial re-render or a command, a cheap invariant (the block table covers the buffer exactly) is checked; if something changed the buffer behind the bridge's back, it re-renders from Yjs instead of writing at wrong offsets (`repairs` counts it). |
| Drops onto documents | `DocTextView`, `DocumentModelBridge+Blocks.swift`, `LiveEditingBackend`, `DocumentWindow`, `DocumentsScreen` | Messages, rows and lists (`SendDragItem`) dropped on an open document start Send to… with `.intoDocument` preselected: in the Yjs editor after the heading above the drop point (a drop on a table cell uses the heading above the table; see A-47), in the Markdown editor at the end. Documents in the Documents browser are drop targets too (`sendToDropTarget`, editable documents outside Trash). |
| CI | `.github/workflows/ci.yml` | A `yrs` job builds the xcframework from upstream yffi at the tag pinned in `build-yrs.sh` (no fork: A-38 is open), cached by that tag; package tests build once, then run the core tests, the ILDocModel/ILDocEditor tests, a 300-step two-editor fuzz seeded by the run number, and the JS replay (Node 22); a job checks that a clone without the xcframework builds and passes ILCoreTests; the app job reuses the cached xcframework. |

**Tests** (`swift test`, debug, Apple silicon; every suite passes): ILCoreTests 104, ILDocModelTests 30, **ILDocEditorTests 121** (was 97), ILGridTests 54, ILListsFeatureTests 40. New: `TableProductionTests` (the grid with merged cells; rows and columns through merged cells; merge and split from a cell selection with undo; header row and column; column widths written and applied; copy, delete and paste of cells including tab-separated text; Shift-arrows and Escape; Find across cells and main text with replace in each; lazy editors not made by Find, remote or structural changes; menu and hover buttons; ragged tables with merged cells padded on the next local change only), `TablePerformanceTests`, `OutboxTests` (file storage with a torn write; dedupe by state vector; edits made offline survive quit and are posted on the next open under a new client ID, with a delete-only edit; entries the server already has aren't replayed or re-posted), `BlockAttributeAndDropTests` (picker and menu, unknown languages, list start drawn and set through the host hook and menu, innermost list, drops with the heading above, from a cell), `BridgeHardeningTests` (command during a composition, buffer repair, scoped notifications), and in ILCoreTests `WindowCloseGuardTests`. `SyncTests` now expects **Not yet saved** offline. The JS replay (`run-d22-replay.sh`, Node 25) passes every check; its Mac session also merges cells, sets a column width, toggles the header column and sets a code block language and a list start: **216 updates** replay to the Mac's tree in order and out of order, pass the web schema and load in the web editor unchanged. UI tests (`UITests/DocumentsUITests.swift`: table hover buttons and cell menu, code language picker, list start, dragging a message onto an open document) compile with `build-for-testing` but haven't run (Automation Mode is off). Without `CYrs.xcframework` the package still builds and ILCoreTests, ILGridTests and ILListsFeatureTests pass (checked with a separate scratch path).

**Performance** (release, Apple silicon):

| | Lazy cell editors | One editor per cell (prototype) |
|---|---|---|
| 200 × 10 table: open the document | 10 ms | 8 ms |
| Show the table (make the grid view, measure, lay out, draw) | **80 ms** | 7.5 s |
| Keystroke in a cell | **1.3 ms** | 5.5 ms |
| Keystroke in the main text | **0.24 ms** | 4.4 ms |
| Cell editors made | 1 (the cell typed in) | 2,000 |

The 2 MB document is unchanged: open 0.34 s, keystroke 1.0–1.7 ms, Return 6.4 ms, Backspace join 5.9 ms, remote update 9.3–10.9 ms, undo of a join 36 ms.

### 9.6 What remains

| Work | Engineer-weeks |
|---|---|
| The D-22 conditions: manual input-method pass (Kotoeri, Pinyin, 2-Set Korean, accents, dictation, Writing Tools on real text), the 10-minute website co-edit over real AppSync (#546), the core team's answer on table padding (A-36), and the fixes they bring | 1.5 |
| yffi fork (`ymerge_updates`, `catch_unwind`) only if A-38 asks for it; release-asset xcframework (`binaryTarget(url:checksum:)`) for signed builds | 0.5 |
| Tables: remote carets in cells, a selection from body text into a table (and deleting across it), column alignment (`align`) controls, nested tables inside cells drawn as tables | 1 |
| Bridge: off-main initial render, cached branch pointers, arrow keys around inline leaves, a node selection for block leaves | 0.5 |
| Nested block moves (list items by grip) with a drop indicator; drops at the exact point (A-47) | 0.5 |
| Embeds and images polish: live card refresh (question 9), image resize and `width`/`height`, upload placeholder, print from the TextKit view | 0.5 |
| Accessibility pass with VoiceOver users and Accessibility Inspector (including the table grid and cell selection); rich Writing Tools results | 0.5 |
| Running the UI tests (Automation Mode), longer fuzz runs, bug fixing | 1 |
| **Total remaining** | **about 6 weeks (5–8)** |
