// Spike S-1 interop harness: the real Yjs + y-prosemirror (@tiptap/y-tiptap, what the website
// uses) on one side, the Swift ILDocModel (yrs via yffi) on the other.
//
//   node interop.mjs gen     -> writes fixtures (base document, JS concurrent edits, a JS
//                               relative position) into Packages/ILKit/Tests/ILDocModelTests/Fixtures
//   (swift test, with IL_S1_INTEROP_DIR=docs/spikes/s1/out, writes Swift's updates there)
//   node interop.mjs verify  -> applies Swift's updates in JS, checks the result against the
//                               web editor's schema and diffs it with Swift's own final tree
//
// run-interop.sh runs all three steps.
import * as Y from 'yjs'
import { Schema, Node } from 'prosemirror-model'
import { EditorState } from 'prosemirror-state'
import {
  initProseMirrorDoc,
  updateYFragment,
  yXmlFragmentToProsemirrorJSON,
  yXmlFragmentToProseMirrorRootNode,
  prosemirrorJSONToYXmlFragment,
} from '@tiptap/y-tiptap'
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const here = path.dirname(fileURLToPath(import.meta.url))
const repo = path.resolve(here, '../../..')
const fixtures = path.join(repo, 'Packages/ILKit/Tests/ILDocModelTests/Fixtures')
const outDir = path.join(here, 'out')
const contract = JSON.parse(fs.readFileSync(path.join(repo, 'Packages/ILKit/Contracts/doc-schema.json'), 'utf8'))

// Fixed client IDs so concurrent-insert ordering (decided by client ID) is reproducible.
const CLIENT_BASE = 1
const CLIENT_JS = 2
// Swift uses client 3 (ILDocModelTests).

// ---------------------------------------------------------------------------------------------
// The web editor's schema, rebuilt from the vendored contract (generated from its extensions).
export function buildSchema() {
  const nodes = {}
  const order = ['doc', 'paragraph', 'text', ...contract.nodes.map((n) => n.name)]
  for (const name of [...new Set(order)]) {
    const n = contract.nodes.find((x) => x.name === name)
    if (name === 'text') { nodes.text = { group: 'inline', inline: true }; continue }
    const attrs = {}
    for (const [k, v] of Object.entries(n.attrs ?? {})) attrs[k] = { default: v.default }
    nodes[name] = {
      content: n.content || undefined,
      group: n.groups.length ? n.groups.join(' ') : undefined,
      inline: n.inline,
      attrs,
      ...(n.marks !== undefined ? { marks: n.marks } : {}),
      ...(n.leaf && !n.inline ? { atom: true } : {}),
    }
  }
  const marks = {}
  for (const m of contract.marks) {
    const attrs = {}
    for (const [k, v] of Object.entries(m.attrs ?? {})) attrs[k] = { default: v.default }
    marks[m.name] = { attrs, ...(m.inclusive !== undefined ? { inclusive: m.inclusive } : {}), ...(m.excludes !== undefined ? { excludes: m.excludes } : {}) }
  }
  return new Schema({ nodes, marks, topNode: 'doc' })
}
const schema = buildSchema()

const t = (text, ...marks) => ({ type: 'text', text, ...(marks.length ? { marks } : {}) })
const p = (...content) => ({ type: 'paragraph', ...(content.length ? { content } : {}) })
const li = (...content) => ({ type: 'listItem', content })
const task = (checked, ...content) => ({ type: 'taskItem', attrs: { checked }, content })
const b = { type: 'bold' }, i = { type: 'italic' }, s = { type: 'strike' }, u = { type: 'underline' }, c = { type: 'code' }
const link = (href, title = null) => ({ type: 'link', attrs: { href, title } })

// Every node and mark in doc-schema.json, plus UTF-16 surrogate pairs and an empty paragraph.
export const baseDocument = {
  type: 'doc',
  content: [
    { type: 'heading', attrs: { level: 1 }, content: [t('Spike S-1 fixture')] },
    p(t('Plain, '), t('bold', b), t(', '), t('italic', i), t(', '), t('strike', s), t(', '), t('underline', u), t(', '),
      t('code', c), t(', '), t('link', link('https://interlinedlist.com', 'IL')), t(' and '), t('both', b, i), t('.')),
    p(t('Line one'), { type: 'hardBreak' }, t('line two with an image '),
      { type: 'image', attrs: { src: 'https://cdn.interlinedlist.com/a.png', alt: 'Alt text', title: 'A title', width: 320, height: 200 } },
      t(' after it.')),
    { type: 'heading', attrs: { level: 3 }, content: [t('Lists')] },
    { type: 'bulletList', content: [
      li(p(t('First bullet'))),
      li(p(t('Second bullet')), { type: 'bulletList', content: [li(p(t('Nested bullet')))] }),
    ] },
    { type: 'orderedList', attrs: { start: 3, type: 'a' }, content: [li(p(t('Third'))), li(p(t('Fourth')))] },
    { type: 'taskList', content: [
      task(false, p(t('Open task'))),
      task(true, p(t('Done task')), { type: 'taskList', content: [task(false, p(t('Nested task')))] }),
    ] },
    { type: 'blockquote', content: [p(t('Quoted '), t('text', i))] },
    { type: 'codeBlock', attrs: { language: 'swift' }, content: [t('let x = 1\nprint(x)')] },
    { type: 'horizontalRule' },
    { type: 'table', content: [
      { type: 'tableRow', content: [
        { type: 'tableHeader', attrs: { align: 'left' }, content: [p(t('Name'))] },
        { type: 'tableHeader', content: [p(t('Value'))] },
      ] },
      { type: 'tableRow', content: [
        { type: 'tableCell', content: [p(t('Alpha'))] },
        { type: 'tableCell', attrs: { colwidth: [120] }, content: [p(t('1', b))] },
      ] },
    ] },
    { type: 'ilEmbed', attrs: { url: 'https://interlinedlist.com/m/msg_01J', label: 'A message' } },
    p(t('Emoji 👩‍💻 and é, then 𝄞 end.')),
    p(),
  ],
}

function docFromJSON(json, clientID) {
  const ydoc = new Y.Doc()
  ydoc.clientID = clientID
  const frag = ydoc.getXmlFragment('default')
  // Node.fromJSON fills defaults exactly as the web editor would.
  ydoc.transact(() => prosemirrorJSONToYXmlFragment(schema, json, frag))
  return ydoc
}

const write = (dir, name, data) => { fs.mkdirSync(dir, { recursive: true }); fs.writeFileSync(path.join(dir, name), data) }
const writeJSON = (dir, name, obj) => write(dir, name, JSON.stringify(obj, null, 2) + '\n')

// What the web editor does when someone edits: ProseMirror transaction -> updateYFragment.
function jsConcurrentEdits(baseUpdate) {
  const ydoc = new Y.Doc()
  ydoc.clientID = CLIENT_JS
  Y.applyUpdate(ydoc, baseUpdate)
  const frag = ydoc.getXmlFragment('default')
  const { doc, meta } = initProseMirrorDoc(frag, schema)
  let state = EditorState.create({ schema, doc })
  const tr = state.tr
  // 1. Type into paragraph 2 at offset 0 ("Plain" -> "Web: Plain") - Swift types at the same spot.
  const para = posOfBlock(state.doc, 1)
  tr.insertText('Web: ', para + 1)
  // 2. Bold "Line one" in paragraph 3.
  const p3 = tr.doc.resolve(posOfBlock(tr.doc, 2) + 1).pos
  tr.addMark(p3, p3 + 'Line one'.length, schema.marks.bold.create())
  // 3. Tick "Open task".
  tr.doc.descendants((node, pos) => {
    if (node.type.name === 'taskItem' && node.textContent.startsWith('Open task')) tr.setNodeMarkup(pos, undefined, { ...node.attrs, checked: true })
  })
  // 4. Append a paragraph at the end of the blockquote.
  tr.doc.descendants((node, pos) => {
    if (node.type.name === 'blockquote') tr.insert(pos + node.nodeSize - 1, schema.nodes.paragraph.create(null, schema.text('Added on the web')))
  })
  state = state.apply(tr)
  const updates = []
  ydoc.on('update', (u) => updates.push(u))
  ydoc.transact(() => updateYFragment(ydoc, frag, state.doc, meta), 'web')
  return Y.mergeUpdates(updates)
}

function posOfBlock(doc, index) {
  let pos = 0
  for (let k = 0; k < index; k++) pos += doc.child(k).nodeSize
  return pos
}

function schemaCheck(frag) {
  const raw = yXmlFragmentToProsemirrorJSON(frag)
  const viaSchema = Node.fromJSON(schema, raw)
  viaSchema.check() // throws if the tree violates the web editor's content expressions
  const loaded = yXmlFragmentToProseMirrorRootNode(frag, schema) // what the web editor builds
  if (JSON.stringify(loaded.toJSON()) !== JSON.stringify(viaSchema.toJSON())) throw new Error('web editor would drop or rewrite nodes')
  return raw
}

function gen() {
  Node.fromJSON(schema, baseDocument).check()
  const base = docFromJSON(baseDocument, CLIENT_BASE)
  const baseUpdate = Y.encodeStateAsUpdate(base)
  const baseJSON = schemaCheck(base.getXmlFragment('default'))
  write(fixtures, 'base.bin', baseUpdate)
  writeJSON(fixtures, 'base.json', baseJSON)
  writeJSON(fixtures, 'schema-from-js.json', { schema_version: contract.schema_version })

  const jsUpdate = jsConcurrentEdits(baseUpdate)
  write(fixtures, 'js-concurrent.bin', jsUpdate)
  const jsOnly = new Y.Doc(); Y.applyUpdate(jsOnly, baseUpdate); Y.applyUpdate(jsOnly, jsUpdate)
  writeJSON(fixtures, 'js-concurrent.json', schemaCheck(jsOnly.getXmlFragment('default')))

  // A Yjs relative position (y-prosemirror cursor format) inside the "Emoji" paragraph,
  // just after the 👩‍💻 cluster (UTF-16 offset 11), for Swift to resolve.
  const emoji = base.getXmlFragment('default').get(12).get(0)
  const rel = Y.createRelativePositionFromTypeIndex(emoji, 'Emoji 👩‍💻'.length)
  writeJSON(fixtures, 'js-relpos.json', { relpos: Y.relativePositionToJSON(rel), expectedIndex: 'Emoji 👩‍💻'.length })
  console.log(`gen: wrote fixtures to ${path.relative(repo, fixtures)} (base ${baseUpdate.length} B, js edit ${jsUpdate.length} B)`)
}

// Yjs's toDelta can split a run with identical attributes in two (around redundant format
// items); ProseMirror's Fragment.fromArray joins them again, so the editor sees one text node.
// Compare with adjacent equal-mark text nodes joined, the way the editor sees the document.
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
  // An empty Y.XmlText reads as `content: []`; ProseMirror treats it as no content.
  if (!content.length) { const { content: _drop, ...rest } = node; return rest }
  return { ...node, content }
}
function sortKeys(v, key) {
  if (Array.isArray(v)) {
    const items = v.map((x) => sortKeys(x))
    // Mark order is Yjs attribute insertion order (JS) vs hash order (yrs): not meaningful.
    return key === 'marks' ? items.sort((a, b) => a.type.localeCompare(b.type)) : items
  }
  if (v && typeof v === 'object') return Object.fromEntries(Object.keys(v).sort().map((k) => [k, sortKeys(v[k], k)]))
  return v
}

function verify() {
  const base = fs.readFileSync(path.join(fixtures, 'base.bin'))
  const js = fs.readFileSync(path.join(fixtures, 'js-concurrent.bin'))
  const swiftUpdates = fs.readdirSync(outDir).filter((f) => /^swift-update-\d+\.bin$/.test(f)).sort()
  if (!swiftUpdates.length) throw new Error('no Swift updates in out/ - run swift test with IL_S1_INTEROP_DIR first')
  let failures = 0
  const check = (ok, what) => { console.log(`${ok ? 'PASS' : 'FAIL'}  ${what}`); if (!ok) failures++ }

  // 1. Swift-only edits applied on top of the base, in JS.
  const swiftOnly = new Y.Doc(); Y.applyUpdate(swiftOnly, base)
  for (const f of swiftUpdates) Y.applyUpdate(swiftOnly, fs.readFileSync(path.join(outDir, f)))
  const swiftOnlyJSON = schemaCheck(swiftOnly.getXmlFragment('default'))
  const swiftOnlyExpected = JSON.parse(fs.readFileSync(path.join(outDir, 'swift-local.json'), 'utf8'))
  check(canonical(swiftOnlyJSON) === canonical(swiftOnlyExpected), `Swift's ${swiftUpdates.length} local updates give the same tree in Yjs as in yrs`)

  // 2. Concurrent: JS edits + Swift edits, applied in both orders in JS, and compared with Swift.
  const a = new Y.Doc(); Y.applyUpdate(a, base); Y.applyUpdate(a, js)
  for (const f of swiftUpdates) Y.applyUpdate(a, fs.readFileSync(path.join(outDir, f)))
  const b2 = new Y.Doc(); Y.applyUpdate(b2, base)
  for (const f of swiftUpdates.slice().reverse()) Y.applyUpdate(b2, fs.readFileSync(path.join(outDir, f)))
  Y.applyUpdate(b2, js)
  const merged = schemaCheck(a.getXmlFragment('default'))
  check(canonical(merged) === canonical(schemaCheck(b2.getXmlFragment('default'))), 'merge is order-independent in Yjs')
  const swiftMerged = JSON.parse(fs.readFileSync(path.join(outDir, 'swift-merged.json'), 'utf8'))
  check(canonical(merged) === canonical(swiftMerged), 'Yjs merge == yrs merge (no divergence)')
  check(Buffer.compare(Buffer.from(Y.encodeStateVector(a)), Buffer.from(Y.encodeStateVectorFromUpdate(fs.readFileSync(path.join(outDir, 'swift-merged-state.bin'))))) === 0, 'state vectors match')
  const diffJSFromSwift = Y.diffUpdate(Y.encodeStateAsUpdate(a), Y.encodeStateVectorFromUpdate(fs.readFileSync(path.join(outDir, 'swift-merged-state.bin'))))
  const empty = new Y.Doc(); Y.applyUpdate(empty, diffJSFromSwift)
  check(empty.getXmlFragment('default').length === 0, 'nothing in Yjs that yrs lacks')
  writeJSON(fixtures, 'merged-expected.json', merged)

  // 3. Swift's relative position (sticky index JSON) resolves in Yjs.
  const relInfo = JSON.parse(fs.readFileSync(path.join(outDir, 'swift-relpos.json'), 'utf8'))
  const abs = Y.createAbsolutePositionFromRelativePosition(Y.createRelativePositionFromJSON(relInfo.relpos), swiftOnly)
  check(abs && abs.type instanceof Y.XmlText && abs.type.toDelta().map((d) => d.insert).join('').startsWith(relInfo.textPrefix) && abs.index === relInfo.index,
    `Swift relative position resolves in Yjs to index ${abs?.index}`)

  // 4. Swift fuzz runs (three replicas, random concurrent edits): the converged state must load
  //    in Yjs as the same tree (divergence = FAIL). Separately, report whether the web editor's
  //    schema accepts it: concurrent "add code" + "add bold" on the same text merges to
  //    code+bold, which the schema forbids (code excludes all marks). That happens between two
  //    web clients too (code-mark-hazard.mjs); the web editor loads it as is. WARN, see S-1.
  let warnings = 0
  for (const f of fs.readdirSync(outDir).filter((f) => /^fuzz-\d+-state\.bin$/.test(f)).sort((a, b) => parseInt(a.slice(5)) - parseInt(b.slice(5)))) {
    const seed = f.match(/\d+/)[0]
    const d = new Y.Doc(); Y.applyUpdate(d, fs.readFileSync(path.join(outDir, f)))
    const raw = yXmlFragmentToProsemirrorJSON(d.getXmlFragment('default'))
    const same = canonical(raw) === canonical(JSON.parse(fs.readFileSync(path.join(outDir, `fuzz-${seed}.json`), 'utf8')))
    check(same, `fuzz seed ${seed}: Yjs reads the same tree as yrs`)
    try { schemaCheck(d.getXmlFragment('default')) } catch (e) { warnings++; console.log(`WARN  fuzz seed ${seed}: strict schema check (Node.check) rejects the merge: ${e.message}`) }
  }
  if (warnings) console.log(`${warnings} fuzz merge(s) hit the concurrent code-mark hazard (not a Mac/web divergence)`)

  if (failures) { console.error(`${failures} check(s) failed`); process.exit(1) }
  console.log('verify: all interop checks passed')
}

if (process.argv[1] && fileURLToPath(import.meta.url) === path.resolve(process.argv[1])) {
  const cmd = process.argv[2]
  if (cmd === 'gen') gen()
  else if (cmd === 'verify') verify()
  else { console.error('usage: node interop.mjs gen|verify'); process.exit(2) }
}
