// The generated half of the CSS test: writes the sheets (generate.mjs), has Chrome and the app draw
// them, and judges every cell alone (judge.mjs). generated-known.json has the cells known to differ from
// Chrome, so this fails when any other does; -update records the current ones. A sheet that wasn't
// measured fails the run whatever the rest gave, and then nothing is recorded.
//
//	node tests/css/generated.mjs [prefix...] [-update]
import { spawn, spawnSync } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { judge, serialize, updated } from './judge.mjs'

const script = fileURLToPath(import.meta.url)
const here = path.dirname(script)
const root = path.resolve(here, '../..')
const sheets = path.join(root, 'build/css/generated')
const KNOWN = path.join(here, 'generated-known.json')

const SHOWN = 40
const CHROMES = 4
const TIMEOUT_S = 20 * 60
// As many as there are GPU slots, which each Chrome and css-test waits for.
const SHARDS = Math.max(1, Math.min(5, os.cpus().length - 2))

// The lock tests/css/run.nu takes too (take-locks in tools/lib.nu): both use build/css.
const lock = path.join(root, 'tmp/locks/css')
if (process.env.SUITE_LOCK !== lock) {
  fs.mkdirSync(path.dirname(lock), { recursive: true })
  const args = ['-k', '-t', '0', lock, process.execPath, script, ...process.argv.slice(2)]
  const locked = spawnSync('lockf', args, { stdio: 'inherit', env: { ...process.env, SUITE_LOCK: lock } })
  if (locked.error) throw locked.error
  process.exit(locked.status ?? 1)
}
delete process.env.SUITE_LOCK

const update = process.argv.includes('-update')
const prefixes = process.argv.slice(2).filter((a) => a && !a.startsWith('-'))

const run = (command, args) =>
  new Promise((done) => {
    const child = spawn(command, args, { cwd: root })
    let output = ''
    child.stdout.on('data', (data) => (output += data))
    child.stderr.on('data', (data) => (output += data))
    child.on('error', (error) => done({ code: 1, output: String(error) }))
    child.on('close', (code) => done({ code, output }))
  })

const fail = (message) => {
  console.log(message)
  process.exit(1)
}

// The time limit goes inside the slot: killing gpu-slot.nu would leave what it runs drawing, slot and all.
const draw = (command, args) =>
  run(path.join(root, 'tools/gpu-slot.nu'), ['timeout', '-k', '10', String(TIMEOUT_S), command, ...args])

const [built, generated] = await Promise.all([
  run(path.join(here, 'run.nu'), ['build']),
  run('timeout', [String(TIMEOUT_S), 'node', path.join(here, 'generate.mjs')]),
])
if (built.code !== 0) fail(`css-test doesn't build:\n${built.output}`)
if (generated.code !== 0) fail(`generate.mjs failed:\n${generated.output}`)

const groups = fs.readdirSync(sheets).filter((name) => !name.includes('.') && /^(matrix-|placed-|fuzz)/.test(name))
const wanted = prefixes.length > 0 ? prefixes : groups.map((group) => `${group}/`)
const manifest = JSON.parse(fs.readFileSync(path.join(sheets, 'manifest.json'), 'utf8'))
const expected = groups
  .flatMap((group) => fs.readdirSync(path.join(sheets, group)).map((file) => `${group}/${file}`))
  .filter((file) => file.endsWith('.html'))
  .map((file) => file.slice(0, -'.html'.length))
  .filter((name) => wanted.some((prefix) => name.startsWith(prefix)))
if (expected.length === 0) fail(`no fixture matches ${prefixes.join(' ')}`)

// Chrome first, a few at a time: one draws only what changed.
const chromes = await Promise.all(
  Array.from({ length: Math.min(CHROMES, wanted.length) }, (_, i) =>
    draw('node', [path.join(here, 'chrome.mjs'), ...wanted.filter((_, k) => k % CHROMES === i)]),
  ),
)
for (const chrome of chromes) {
  if (chrome.code !== 0) fail(`chrome.mjs failed (${chrome.code}):\n${chrome.output.slice(-2000)}`)
}

const results = {}
const failed = {}
const broken = []
const shards = Array.from({ length: SHARDS }, async (_, i) => {
  const file = path.join(root, `build/css/results-${i}.json`)
  fs.rmSync(file, { force: true })
  const drawn = await draw(path.join(root, 'build/css-test'), [...wanted, `-shard=${i}/${SHARDS}`, `-results=${file}`])
  const said = `(${drawn.code}):\n${drawn.output.slice(-2000)}`
  if (drawn.code === 124 || drawn.code === 137) return broken.push(`css-test took over ${TIMEOUT_S} s`)
  if (!fs.existsSync(file)) return broken.push(`the app stopped while drawing ${said}`)

  const shard = JSON.parse(fs.readFileSync(file, 'utf8'))
  if (drawn.code !== 0 && Object.keys(shard.errors).length === 0) broken.push(`css-test failed ${said}`)
  Object.assign(results, shard.results)
  Object.assign(failed, shard.errors)
})
await Promise.all(shards)
if (broken.length > 0) fail(broken.join('\n'))

// Chrome gives a layer that takes no space no box, and css-test then measures nothing there.
const chromeBoxes = {}
const hidden = (name, cell) => {
  chromeBoxes[name] ??= JSON.parse(fs.readFileSync(path.join(root, `build/css/chrome/${name}.json`), 'utf8')).boxes
  return chromeBoxes[name][cell] === null
}

const known = fs.existsSync(KNOWN) ? JSON.parse(fs.readFileSync(KNOWN, 'utf8')) : { cells: {}, sheets: {} }
const verdict = judge({ expected, results, failed, manifest, known, hidden })
const show = (title, lines) => {
  console.log(`${lines.length} ${title}:`)
  for (const line of lines.slice(0, SHOWN)) console.log(`  ${line}`)
}

console.log(`${verdict.judged} cells, ${verdict.differ} differ from Chrome, ${verdict.fixed} known ones now match`)
if (verdict.errors.length > 0) {
  show('sheets not measured', verdict.errors)
  if (update) console.log('generated-known.json left as it was')
}
if (verdict.errors.length === 0 && update) {
  const next = updated({ known, found: verdict.found, expected, everything: prefixes.length === 0 })
  // Whole or not at all.
  const part = `${KNOWN}.part`
  fs.writeFileSync(part, serialize(next))
  fs.renameSync(part, KNOWN)
  console.log('generated-known.json updated')
} else if (verdict.failures.length > 0) {
  show('new differences', verdict.failures)
  console.log('see one with: ./build/css-test <sheet> -keep, then build/css/out')
}
if (verdict.errors.length > 0 || (!update && verdict.failures.length > 0)) process.exit(1)
