# Spike S-1: Yjs ↔ native editor

**Question (spec 17.4):** Can a native macOS editor co-edit InterlinedList documents through Yjs, using the y-crdt (Yrs) Swift bindings, without diverging from the website's editor?

**Verdict: it works, with caveats.** The data layer (load `/state`, read and write the y-prosemirror tree, local edits as v1 updates, remote updates, relative positions) interoperates exactly with the real Yjs and y-prosemirror. Every check against JavaScript passed, including 50 seeded runs of random concurrent editing. The caveats are in the bindings (the published Swift package can't be used, so we wrap the C FFI) and in the size of the editor itself. The CRDT is no longer the risk. The risk is the cost of rebuilding ProseMirror's editing behaviour (lists, tables, paste, undo) on TextKit 2.

Date: 2026-12-17. Time spent: about one day. Branch: `worktree-agent-a6c783ead711ed218`.

---

## 1. Bindings: what exists and what we used

| | `y-crdt/yswift` (uniffi) | **`yffi`** (C FFI in the `y-crdt` monorepo) |
|---|---|---|
| Version and activity | 0.2.1 (April 2024). Last push July 2024. Pinned to yrs 0.18 | **0.28.2 (2026-11-19)**, the same release train as yrs. Pushed 2026-12-16 |
| XmlFragment / XmlElement / XmlText | **None.** Only YText, YArray, YMap and UndoManager | Yes: insert and remove elements and text, attributes, formatted text chunks, siblings, tree walker |
| v1 encode/decode | Yes | Yes (`ytransaction_state_diff_v1`, `ytransaction_apply`, state vectors). v2 is also available |
| Observe with deltas | Text, array and map only | `yxmlelem_observe`, `yxmltext_observe`, `yobserve_deep` with event paths and deltas |
| Relative positions | No | `ysticky_index_*`, including **Yjs RelativePosition JSON** (`ysticky_index_to_json` / `from_json`) |
| UTF-16 offsets (JS indexes) | Yes | Yes (`Y_OFFSET_UTF16`; required, set by `YrsDocument`) |
| Undo | Yes | `yundo_manager_*` with tracked origins |
| Swift 6 / macOS 15 | Swift 5.6 manifest, no Sendable annotations | Plain C. The Swift 6 wrapper is ours (`ILDocModel`) and compiles warning-free under Swift 6 strict concurrency |
| Prebuilt binaries | xcframework (yrs 0.18) | Release assets are `aarch64-macos` only. **No x86_64**, so we build it ourselves |
| Size | — | Universal static library 3.3 MB stripped. About **650 KB per architecture** once linked and dead-stripped (measured on arm64) |
| License | MIT | MIT |
| Missing | — | `mergeUpdates` and the y-protocols **awareness** encoding (neither is in the C API). Rust **panics abort the process** (no unwinding across FFI) |

**Choice: `yffi` plus a thin Swift wrapper.** `scripts/build-yrs.sh` builds y-crdt v0.28.2 for arm64 and x86_64 (about 1 minute), runs `lipo`, and packages the result as `Packages/ILKit/Vendor/CYrs.xcframework`. The script copies the vendored header from `tests-ffi/include/libyrs.h`: the export count matches `yffi/src/lib.rs` (216).

## 2. Prototype: `ILDocModel` (Packages/ILKit)

ILDocModel is a Foundation-only target with no UI dependency. It depends only on the `CYrs` binary target.

| File | Responsibility |
|---|---|
| `YrsDocument.swift` | Owns one yrs `Doc` (UTF-16 offsets, optional fixed client ID). Provides `transact` (one transaction returns exactly one v1 update, captured with `ytransaction_observe_updates_v1`), `apply(update:)`, `encodeStateAsUpdate(since:)` and `stateVector()` |
| `YrsTree.swift` | Reads the `XmlFragment('default')` into ProseMirror JSON, mirroring `yXmlFragmentToProsemirrorJSON`. Writes the tree the way `createTypeFromElementNode` does: null attributes omitted, adjacent text merged into one `Y.XmlText`, marks stored as `{name: attrs}` formatting attributes |
| `DocumentEditor.swift` | `DocumentEditing` protocol with `insertText`, `deleteText`, `toggleMark` (including `code` excluding other marks), `setTextblockType` and `setHeading`, `setAttribute`, `toggleTaskItem`, `insertBlocks`, `insertEmbed`, `deleteBlock` and `splitBlock`. Each edit is one transaction that returns its update. All positions are validated in Swift before any FFI call |
| `RelativePosition.swift` | Converts a caret to a Yjs RelativePosition JSON (the y-prosemirror cursor format) and back |
| `BlockLayout.swift` | Converts the tree to a flat `NSAttributedString` with semantic attributes (`il.block`, `il.marks`, `il.node`) and back. Also maps buffer offsets to `TextPosition` |
| `MarkdownSerializer.swift` | GFM preview. Embeds are written `[label](url "il-embed")` and underline is written `<u>…</u>`, following the website's conversion |
| `DocSchema.swift` / `PMNode.swift` / `JSONValue.swift` | Schema `2c49a993b4be5d6b` (node and mark names, defaults, textblocks, leaves) and the ProseMirror JSON model |

**Buffer model.** Each textblock becomes one paragraph ending in `\n`. A block leaf (`horizontalRule`, `ilEmbed`) is a U+FFFC paragraph. `hardBreak` is U+2028. `image` is an inline U+FFFC. Newlines inside a `codeBlock` are U+2028. Every character carries its textblock's path and ancestor chain (lists, items, quote, cell), so the tree can be rebuilt exactly. Buffer units and ProseMirror inline units are both UTF-16 with 1 per inline leaf, so offset mapping is just `line start + offset`.

### How to run it

```sh
scripts/build-yrs.sh                        # needs rustup; writes Packages/ILKit/Vendor/CYrs.xcframework
cd Packages/ILKit && swift test             # 30 ILDocModel tests + the existing 19
docs/spikes/s1/run-interop.sh               # JS gen → Swift edits → JS verify (needs Node 18+)
IL_S1_FUZZ_SEEDS=50 IL_S1_FUZZ_ROUNDS=400 docs/spikes/s1/run-interop.sh   # the long fuzz run
```

The xcframework is **not committed**. `Package.swift` only adds `CYrs`, `ILDocModel` and `ILDocModelTests` when the xcframework exists, so a fresh clone and CI still build without Rust. SwiftPM caches the evaluated manifest, so after building or deleting the xcframework you need to run `swift package --manifest-cache none …` once (or edit `Package.swift`). For Phase 3, publish the zipped xcframework as a release asset and use `.binaryTarget(url:checksum:)`, as yswift does.

## 3. Interop against the real Yjs (Node 25, `yjs` 13.6, `@tiptap/y-tiptap` + `prosemirror-*`)

`docs/spikes/s1/interop.mjs` rebuilds the web editor's ProseMirror schema from the vendored `doc-schema.json`. It then runs three steps.

1. **gen.** Builds a fixture containing **every node and mark** in the schema, plus surrogate pairs and an empty paragraph, using `prosemirrorJSONToYXmlFragment`. It also makes the web's concurrent edits through the editor's own path (ProseMirror transaction → `updateYFragment`): typing at the same offset where the Mac types, bolding text, ticking a task, and adding a paragraph inside a quote. It writes `Tests/ILDocModelTests/Fixtures/*.bin|json` and a JS RelativePosition. The output is deterministic because client IDs are fixed (base 1, web 2, Mac 3).
2. **Swift** (`InteropTests`, `FuzzTests`). Loads the base, makes 9 Mac edits (typing at the conflict point, italic, heading 3→2, untick a task, typing into a table cell, a delete, paragraph→heading, typing emoji into an empty paragraph, inserting an `ilEmbed`), applies the web's update, and writes its updates and trees.
3. **verify** (JS). Checks the following.

| Check | Result |
|---|---|
| The Mac's 9 updates applied in Yjs give the same tree as in yrs | PASS |
| Web and Mac concurrent edits: the Yjs merge is order-independent and equals the yrs merge | PASS |
| State vectors are equal, and Yjs holds nothing that yrs lacks | PASS |
| The merged document passes the web schema (`Node.check()`) and the web editor's own loader (`yXmlFragmentToProseMirrorRootNode`) without rewriting anything | PASS |
| A RelativePosition created in Swift resolves in Yjs to the same text and index. A JS RelativePosition resolves in Swift (`relativePositionsFromJavaScriptResolve`) | PASS |
| **Fuzz:** 50 seeds × 400 random edits across 3 Swift replicas with shuffled, partial delivery (text with emoji, flags and combining marks; delete; mark toggles; task toggles; block type changes; embeds). Every converged state loads in Yjs as the same tree | **PASS 50/50** |

`merged-expected.json` (the Yjs merge) is committed as a fixture, so `swift test` checks the Mac/web merge without needing Node.

### Findings from interop

1. **Concurrent `code` + another mark (schema hazard, not a divergence).** In 10 of the 50 fuzz runs, one replica added `code` while another added `bold` to the same text. The merge holds `code`+`bold`, which the schema forbids (`code` excludes `_`). Yjs and yrs agree on that merged state. `code-mark-hazard.mjs` shows the **same result between two web clients**. The web editor loads it without complaint (it doesn't call `Node.check`). Action: the Mac reader must tolerate it the same way. It already does, because it renders whatever marks are present. Mention it to the core team.
2. **Changing a block's type replaces the element.** Yjs can't rename an `XmlElement`, so paragraph→heading deletes the element and reinserts it, the same as y-prosemirror does. Text a collaborator types into that paragraph at the same moment is lost, **identically on every client** (`blockTypeChangeDropsAConcurrentEditInsideIt`). This matches the website.
3. **Yjs `toDelta` sometimes splits a run that has identical marks.** This happens around redundant format items. ProseMirror rejoins the pieces, so comparisons join adjacent equal-mark text. An empty `Y.XmlText` reads as `content: []` in JS and as no content in Swift. Both differences are cosmetic.
4. **Typing after a bold run.** Yjs `insert()` negates the active formatting. yrs does the same only for keys you pass, so `ILDocModel` always passes every schema mark, with `null` for marks that aren't wanted (`typingAfterBoldIsNotBoldUnlessAsked`).
5. **Numbers.** yrs encodes integral attributes such as `level: 2` with lib0's integer encoding, so JS reads `2` rather than a BigInt. Booleans (`checked`) and arrays (`colwidth`) round-trip.

## 4. Tests (`Packages/ILKit/Tests/ILDocModelTests`, Swift Testing)

The suite has 30 tests in 7 suites, and all pass. The existing ILCoreTests (19 tests) also still pass.

- **SchemaTests:** checks that `schema_version` and the node and mark names equal the vendored `doc-schema.json`.
- **RoundTripTests:**
  - loads the JS fixture as the exact same tree
  - checks that the fixture covers every node and mark
  - writes the whole fixture from Swift
  - a parameterized round trip with 19 cases (one per node type, one per mark, plus stacked marks) through Yjs and through the attributed buffer
  - buffer↔model offset mapping
  - Markdown preview
- **EditTests:**
  - insert and delete
  - UTF-16 offsets after `👩‍💻`
  - deleting across a `hardBreak`
  - toggling marks on and off
  - `code` excluding other marks
  - link attributes
  - heading level and block type
  - task toggle
  - **ilEmbed round trip** (Yjs, buffer, Markdown, state reload, delete)
  - split block
  - typing into an empty paragraph and a table cell
  - out-of-range edits throw instead of aborting
  - relative positions from JS
  - relative positions following concurrent edits
- **ConcurrencyTests:**
  - two Macs converge in both orders, plus a third order: same-offset inserts, overlapping formatting, the same task toggled by both, concurrent embeds, a table deleted while a cell is edited
  - block-type replacement semantics
  - idempotent re-apply
  - reconnect catch-up with `encodeStateAsUpdate(since:)`
- **InteropTests:**
  - web edits apply in Swift
  - the Mac+web merge equals the Yjs merge
- **FuzzTests:** 5 seeds × 150 edits by default; configurable through environment variables.
- **PerformanceTests:** a 2 MB document.

## 5. Performance (2 MB document, release build, Apple silicon)

The test document has 11,236 blocks, a 1.79 M UTF-16 buffer and a 2.5 MB Yjs state.

| Step | Time |
|---|---|
| Load `/state` into yrs | **17 ms** |
| Read the tree (sibling walk) | 33 ms |
| Build the flat `NSAttributedString` | 209 ms (once, at open; can be built off the main actor) |
| One keystroke at the end of the document, including path lookup | **1.6 ms**, 12-byte update |
| Encode the full state | 4 ms |
| Write the whole document from scratch | 655 ms (new documents only) |

An early version enumerated children with `yxmlelem_get(i)`, which is O(i) per call. That made the tree read and the keystroke path quadratic (0.7 s per keystroke on 2 MB). Walking siblings fixed it. For Phase 3, cache `Branch` pointers per line in `BlockLayout` so that locating a keystroke is O(1).

## 6. TextKit 2 binding sketch (`DocumentModelBridge`, Phase 3)

This design is not built yet.

```
NSTextView (TextKit 2) ── NSTextContentStorage ── NSTextStorage (attributes from BlockRenderer)
        │  shouldChangeText / insertText / deleteBackward                 ▲  performEditingTransaction
        ▼                                                                 │  (re-render touched blocks)
 DocumentModelBridge (@MainActor) ── DocumentEditing (YrsDocument) ── observe_deep(fragment)
        │ v1 updates (batch 100–250 ms)                                   ▲ doc.update / awareness
        ▼                                                                 │
 DocumentSyncService (actor): POST /updates, watermarks, gap → /state, Outbox
```

- **Local edits, model first for structure, buffer first for typing.** Intercept `shouldChangeText(in:replacementString:)`. Map the range with `BlockLayout.position(forBufferOffset:)`:
  - An edit inside one textblock becomes `deleteText` + `insertText` in **one** Yjs transaction. Let the text view apply it; it already matches.
  - Return, Backspace at a block start, Tab/Shift-Tab, paste, and multi-block deletes become model commands (`splitBlock`, join, `splitListItem`/`lift`/`sink`, …). The bridge applies those to Yjs first, returns `false`, and re-renders the affected blocks.
  - Typing attributes come from the marks at the caret (ProseMirror `storedMarks` semantics: link is `inclusive`, code is exclusive).
- **Remote edits.** Before applying, convert the local selection to relative positions. Apply the update, then use `observe_deep` events (paths plus deltas) to find the touched textblocks. Replace only those lines inside `performEditingTransaction`, then restore the selection from the relative positions. Changes to structure only (attributes, task checked) restyle the line without touching text.
- **IME and marked text.** Don't write to Yjs while `hasMarkedText()`. Commit on `insertText` / `unmarkText`. Remote updates that arrive during composition are queued and applied when composition ends, so the marked range is never rewritten under the input method. Dictation and Writing Tools go through the same `insertText`/replace path. Writing Tools' multi-paragraph replacements become a block-level diff.
- **Undo.** Turn off NSTextView's own undo (`allowsUndo = false`) and drive ⌘Z/⇧⌘Z from yrs `yundo_manager` tracking the local origin, so undo reverts only your own changes, as the website's `yUndoPlugin` does. Group changes with a capture timeout of about 500 ms. Mirror the stack state into `NSUndoManager` for menu validation.
- **Rendering.** Headings, quotes, lists and checkboxes are styled from `il.block`. Embeds and images use `NSTextAttachmentViewProvider` (live cards, as in 7.3). **Tables are the hard part: TextKit 2 does not support `NSTextTable`** (using it falls back to TextKit 1). The options are a table attachment hosting a grid of small text views (one per cell, each bound to the cell's textblocks), or a custom `NSTextLayoutFragment`. Budget for this explicitly.
- **Awareness.** The y-protocols awareness encoding (`varUint count, [clientID, clock, JSON state]`) isn't in yffi, but it's about 100 lines of Swift. Publish `{user, cursor: {anchor, head}}` using `relativePositionJSON`, throttled to at most 2/s and within 120 per minute per user. Remove your state on close.
- **Batching.** yffi has no `mergeUpdates`. Either send the per-transaction updates in sequence, or for a batch send `encodeStateAsUpdate(since: svAtBatchStart)`. The second is correct, but it carries the whole delete set. Adding `ymerge_updates_v1` to a small yffi fork is about 10 lines of Rust.
- **Performance at 2 MB.** TextKit 2 lays out only the viewport, so a 1.8 M-character buffer is fine. Build the initial attributed string off the main actor. Per-keystroke cost is dominated by the bridge, not yrs (cache branch pointers). `YrsDocument` is not `Sendable`; keep it on the main actor next to TextKit, since its operations take milliseconds. Network and encoding run in an actor.

## 7. Risks

| Risk | Severity | Mitigation |
|---|---|---|
| Rebuilding ProseMirror editing behaviour natively: list split/lift/sink, join on Backspace, table editing, paste (HTML/Markdown → nodes), drag to move | **High** (the bulk of the work) | Port the Tiptap command set one at a time. Fuzz every command against JS in CI (the harness exists) |
| TextKit 2 has no tables | High | Table attachment with per-cell editors, or a custom layout fragment. Prototype first in Phase 3 |
| Bridge bugs that desync the buffer from Yjs | Medium | Model-first for structure. Debug assertion `parse(buffer) == tree` after each edit. A 10-minute website soak test (S-1 "done when") before beta |
| FFI panics abort the app | Medium | Validate every index in Swift (done for all edits). Consider a yffi fork with `catch_unwind` |
| Binding upkeep (yffi header copied by hand, no x86_64 release asset) | Low–Medium | Pinned tag, reproducible script, CI job that builds the xcframework and runs the JS interop |
| Concurrent `code`+mark merges (also happens web↔web) | Low | Tolerate it when reading. Raise with the core team |
| Schema drift (`schema_version`) | Low | The test compares against the vendored contract. Read-only fallback per 7.3 step 5 |

**Not done in this spike:** the live 10-minute co-edit with the website (needs the TextKit bridge and realtime). Instead, interop was proven with the website's own libraries and editor code path (`updateYFragment`). Awareness, undo manager and observe-deep were checked in the API but not exercised.

## 8. Estimate for the Phase 3 editor (Yjs path)

| Work | Engineer-weeks |
|---|---|
| Production packaging of yrs (release asset, CI build, small FFI fork: merge, panics) | 1 |
| `DocumentModelBridge`: incremental two-way sync, selection, IME queueing, remote re-render | 3–4 |
| Editing commands at Tiptap parity (blocks, lists, task lists, marks, links, code blocks, paste, drag) | 4–6 |
| Rendering: block styles, list and checkbox UI, embeds and images as view providers, **tables** | 3–4 |
| Sync service: batching, POST /updates, watermarks and gap handling, Outbox, reconnect catch-up, awareness and remote cursors | 2 |
| Undo/redo (yrs UndoManager), text services, Writing Tools, accessibility | 1–1.5 |
| JS fuzz in CI, 10-minute website soak, bug fixing | 1.5–2 |
| **Total** | **about 16–20 weeks for one engineer** |

By comparison, the Markdown path with the live-edit guard is about 6–8 weeks. It reuses the Markdown renderer, `PUT /content` and a merge sheet. But it still loses web edits that land between the guard's re-read and the `PUT` (A-9), and it depends on the conversion preserving embeds (A-18).

## 9. Recommendation for D-22

**Adopt Yjs editing for 1.0 (keep the D-22 recommendation), using `yffi` and the `ILDocModel` approach validated here.** Schedule **Lists (Phase 4) before Documents (Phase 3)**, so the 4–5 month editor can start early and isn't on the critical path of everything else. Concretely:

1. Take the yffi packaging and the `ILDocModel` layer forward as they are. The interop question is answered.
2. Spend the first two weeks of the editor work on the two unknowns this spike didn't close: **the TextKit 2 bridge under IME and remote updates**, and **tables without `NSTextTable`**. If either fails, fall back to D-2 with the live-edit guard for 1.0, keeping `ILDocModel` for post-1.0.
3. Keep the JS interop harness and fuzz as a CI job (Node plus the xcframework) for the life of the editor.

If 1.0 can't absorb about 4 months of editor work, keep D-2 with the live-edit guard for 1.0. Then ship Yjs read-only rendering (tree → buffer, already built) so embeds and live content at least display correctly, and add editing after 1.0.
