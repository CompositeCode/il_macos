// Debug helper: show where Yjs and yrs read a fuzz state differently.
//   node diff-fuzz.mjs <seed>
import * as Y from 'yjs'
import { yXmlFragmentToProsemirrorJSON } from '@tiptap/y-tiptap'
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const out = path.join(path.dirname(fileURLToPath(import.meta.url)), 'out')
const seed = process.argv[2] ?? '3'
const d = new Y.Doc()
Y.applyUpdate(d, fs.readFileSync(path.join(out, `fuzz-${seed}-state.bin`)))
const js = yXmlFragmentToProsemirrorJSON(d.getXmlFragment('default'))
const swift = JSON.parse(fs.readFileSync(path.join(out, `fuzz-${seed}.json`), 'utf8'))
const norm = (n) => JSON.stringify(n, (k, v) => (k === 'marks' && Array.isArray(v) ? [...v].sort((a, b) => a.type.localeCompare(b.type)) : v && typeof v === 'object' && !Array.isArray(v) ? Object.fromEntries(Object.keys(v).sort().map((x) => [x, v[x]])) : v))
for (let i = 0; i < Math.max(js.content.length, swift.content.length); i++) {
  const a = norm(js.content[i]), b = norm(swift.content[i])
  if (a !== b) { console.log(`block ${i}\n  yjs:   ${a}\n  swift: ${b}`) }
}
