// Shows that the concurrent code-mark hazard found by the S-1 fuzz run happens between two
// *web* clients too (no Mac involved): one adds `code`, the other adds `bold`, to the same
// text at the same time. The merge holds code+bold, which the schema forbids (code excludes _).
// The web editor loads it without complaint (no Node.check), so both sides show code+bold.
//   node code-mark-hazard.mjs
import * as Y from 'yjs'
import { EditorState } from 'prosemirror-state'
import { initProseMirrorDoc, updateYFragment, prosemirrorJSONToYXmlFragment, yXmlFragmentToProsemirrorJSON } from '@tiptap/y-tiptap'
import { buildSchema } from './interop.mjs'

const schema = buildSchema()
const base = new Y.Doc(); base.clientID = 1
base.transact(() => prosemirrorJSONToYXmlFragment(schema, { type: 'doc', content: [{ type: 'paragraph', content: [{ type: 'text', text: 'hello world' }] }] }, base.getXmlFragment('default')))
const baseUpdate = Y.encodeStateAsUpdate(base)

function webClient(clientID, mark) {
  const ydoc = new Y.Doc(); ydoc.clientID = clientID
  Y.applyUpdate(ydoc, baseUpdate)
  const frag = ydoc.getXmlFragment('default')
  const { doc, meta } = initProseMirrorDoc(frag, schema)
  const state = EditorState.create({ schema, doc })
  const next = state.apply(state.tr.addMark(1, 6, schema.marks[mark].create()))
  const updates = []
  ydoc.on('update', (u) => updates.push(u))
  ydoc.transact(() => updateYFragment(ydoc, frag, next.doc, meta))
  return { ydoc, update: Y.mergeUpdates(updates) }
}

const a = webClient(2, 'code')
const b = webClient(3, 'bold')
Y.applyUpdate(a.ydoc, b.update)
Y.applyUpdate(b.ydoc, a.update)
const merged = yXmlFragmentToProsemirrorJSON(a.ydoc.getXmlFragment('default'))
console.log(JSON.stringify(merged.content[0].content))
try {
  initProseMirrorDoc(a.ydoc.getXmlFragment('default'), schema)
  console.log('after the web editor loads it:', JSON.stringify(yXmlFragmentToProsemirrorJSON(a.ydoc.getXmlFragment('default')).content[0]))
} catch (e) { console.log('load error:', e.message) }
