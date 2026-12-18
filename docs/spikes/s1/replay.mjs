// D-22 gate: replays a Mac editing session (made through the TextKit 2 bridge, ILDocEditor) in
// the real Yjs + y-prosemirror (@tiptap/y-tiptap, what the website uses) and diffs the result.
//
//   IL_D22_INTEROP_DIR=docs/spikes/s1/out swift test --filter InteropReplayTests   (writes d22-*)
//   node replay.mjs                                                               (checks them)
//
// run-d22-replay.sh runs both.
import * as Y from 'yjs'
import { Node } from 'prosemirror-model'
import { EditorState } from 'prosemirror-state'
import {
  initProseMirrorDoc,
  updateYFragment,
  yXmlFragmentToProsemirrorJSON,
  yXmlFragmentToProseMirrorRootNode,
} from '@tiptap/y-tiptap'
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { buildSchema } from './interop.mjs'

const here = path.dirname(fileURLToPath(import.meta.url))
const repo = path.resolve(here, '../../..')
const fixtures = path.join(repo, 'Packages/ILKit/Tests/ILDocModelTests/Fixtures')
const outDir = path.join(here, 'out')
const schema = buildSchema()

let failures = 0
let warnings = 0
const check = (ok, what) => { console.log(`${ok ? 'PASS' : 'FAIL'}  ${what}`); if (!ok) failures++ }

// Same canonical form as interop.mjs: adjacent equal-mark text joined, keys and marks sorted.
function canonical(json) { return JSON.stringify(sortKeys(joinText(json))) }
function joinText(node) {
  if (!node || typeof node !== 'object' || !Array.isArray(node.content)) return node
  const content = []
  for (const child of node.content.map(joinText)) {
    const last = content[content.length - 1]
    if (child.type === 'text' && last?.type === 'text' && JSON.stringify(sortKeys(last.marks ?? [], 'marks')) === JSON.stringify(sortKeys(child.marks ?? [], 'marks'))) {
      content[content.length - 1] = { ...last, text: last.text + child.text }
    } else content.push(child)
  }
  if (!content.length) { const { content: _drop, ...rest } = node; return rest }
  return { ...node, content }
}
function sortKeys(v, key) {
  if (Array.isArray(v)) {
    const items = v.map((x) => sortKeys(x))
    return key === 'marks' ? items.sort((a, b) => a.type.localeCompare(b.type)) : items
  }
  if (v && typeof v === 'object') return Object.fromEntries(Object.keys(v).sort().map((k) => [k, sortKeys(v[k], k)]))
  return v
}

/// The website's view of a Yjs fragment: strict schema check, and what its editor would load.
function webCheck(frag, what) {
  const raw = yXmlFragmentToProsemirrorJSON(frag)
  try {
    const node = Node.fromJSON(schema, raw)
    node.check()
    const loaded = yXmlFragmentToProseMirrorRootNode(frag, schema)
    check(canonical(loaded.toJSON()) === canonical(node.toJSON()), `${what}: the web editor loads it without rewriting anything`)
  } catch (e) {
    // Concurrent "code" + another mark on the same text is the known Yjs-level hazard (S-1).
    if (/code/.test(JSON.stringify(raw)) && /Invalid content|mark/i.test(e.message)) {
      warnings++
      console.log(`WARN  ${what}: strict schema check rejects a code+mark merge (S-1 finding 1): ${e.message}`)
    } else {
      check(false, `${what}: passes the web schema (${e.message})`)
    }
  }
  return raw
}

const base = fs.readFileSync(path.join(fixtures, 'base.bin'))
const web = fs.readFileSync(path.join(fixtures, 'js-concurrent.bin'))
const updates = fs.readdirSync(outDir).filter((f) => /^d22-mac-update-\d+\.bin$/.test(f)).sort()
if (!updates.length) { console.error('no d22-mac-update-*.bin in out/: run swift test with IL_D22_INTEROP_DIR first'); process.exit(2) }
const read = (f) => fs.readFileSync(path.join(outDir, f))

// 1. The Mac session (which received the website's edit mid-way) replayed in Yjs, in order.
const doc = new Y.Doc(); Y.applyUpdate(doc, base); Y.applyUpdate(doc, web)
for (const f of updates) Y.applyUpdate(doc, read(f))
const macTree = JSON.parse(read('d22-mac-final.json'))
const replayed = webCheck(doc.getXmlFragment('default'), 'Mac session')
check(canonical(replayed) === canonical(macTree), `${updates.length} Mac updates replayed in Yjs give the Mac's tree`)

// 2. Order independence: the website's update last, and the Mac's updates in reverse.
const reversed = new Y.Doc(); Y.applyUpdate(reversed, base)
for (const f of updates.slice().reverse()) Y.applyUpdate(reversed, read(f))
Y.applyUpdate(reversed, web)
check(canonical(yXmlFragmentToProsemirrorJSON(reversed.getXmlFragment('default'))) === canonical(macTree), 'same tree with updates delivered out of order')

// 3. The Mac's full state equals the replay (nothing missing either way).
const macState = read('d22-mac-state.bin')
check(Buffer.compare(Buffer.from(Y.encodeStateVector(doc)), Buffer.from(Y.encodeStateVectorFromUpdate(macState))) === 0, 'state vectors match')

// 4. The website keeps editing on top of the Mac's result through its own path
//    (ProseMirror transaction → updateYFragment), and the result is still valid.
{
  const frag = doc.getXmlFragment('default')
  const { doc: pmDoc, meta } = initProseMirrorDoc(frag, schema)
  let state = EditorState.create({ schema, doc: pmDoc })
  const end = state.doc.content.size - 1
  state = state.apply(state.tr.insertText(' (web after Mac)', end))
  doc.transact(() => updateYFragment(doc, frag, state.doc, meta))
  webCheck(frag, 'website edit on top of the Mac session')
}

// 5. Two Macs' concurrent view-level fuzz sessions load in Yjs as the same tree.
for (const f of fs.readdirSync(outDir).filter((f) => /^d22-fuzz-\d+-state\.bin$/.test(f)).sort()) {
  const seed = f.match(/fuzz-(\d+)-/)[1]
  const d = new Y.Doc(); Y.applyUpdate(d, read(f))
  const raw = webCheck(d.getXmlFragment('default'), `two-Mac fuzz seed ${seed}`)
  check(canonical(raw) === canonical(JSON.parse(read(`d22-fuzz-${seed}.json`))), `two-Mac fuzz seed ${seed}: Yjs reads the same tree as yrs`)
}

if (warnings) console.log(`${warnings} warning(s): concurrent code-mark merges (not a Mac/web divergence)`)
if (failures) { console.error(`${failures} check(s) failed`); process.exit(1) }
console.log('replay: all D-22 interop checks passed')
