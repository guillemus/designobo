// The judge of the generated CSS test, and generated.mjs itself with stubs in place of what draws.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'
import { judge, serialize, updated } from './judge.mjs'

const here = path.dirname(fileURLToPath(import.meta.url))

// What css-test measures of a sheet, where cells are the px each is off in shape.
const measure = (shape, cells = {}, boxes = {}) => ({
  off: { pixels: shape, shape },
  cells: Object.fromEntries(Object.entries(cells).map(([name, px]) => [name, { pixels: px, shape: px }])),
  boxes,
  warnings: [],
})
const about = { prop: 'color', value: 'red' }

const judged = (given) =>
  judge({
    expected: Object.keys(given.results ?? {}),
    results: {},
    failed: {},
    manifest: {},
    known: { cells: {}, sheets: {} },
    hidden: () => false,
    ...given,
  })

test('a sheet as Chrome draws it passes', () => {
  const verdict = judged({ results: { 'placed-a/x': measure(0) } })
  assert.deepEqual([verdict.errors, verdict.failures, verdict.judged], [[], [], 1])
})

test("a sheet's shape fails past its known one and the slack", () => {
  const known = { cells: {}, sheets: { 'placed-a/x': [500, 0] } }
  assert.equal(judged({ results: { 'placed-a/x': measure(600) }, known }).failures.length, 0)
  assert.match(
    judged({ results: { 'placed-a/x': measure(601) }, known }).failures[0],
    /601 px off in shape \(was 500\)/,
  )
  assert.equal(judged({ results: { 'placed-a/x': measure(101) } }).failures.length, 1)
})

test("a sheet's boxes fail past the known ones", () => {
  const results = { 'placed-a/x': measure(0, {}, { Card: 2 }) }
  assert.equal(judged({ results }).failures.length, 1)
  assert.equal(judged({ results, known: { cells: {}, sheets: { 'placed-a/x': [0, 1] } } }).failures.length, 0)
})

test('a known shape of null fails', () => {
  const known = { cells: {}, sheets: { 'placed-a/x': [null, 1] } }
  assert.match(judged({ results: { 'placed-a/x': measure(0) }, known }).failures[0], /has no number/)
})

test('a cell fails unless it is known', () => {
  const given = {
    results: { 'matrix-a/000': measure(0, { c0: 0, c1: 61 }) },
    manifest: { 'matrix-a/000': [about, about] },
  }
  assert.match(judged(given).failures[0], /c1: color: red/)
  assert.equal(judged({ ...given, known: { cells: { 'matrix-a/000': [1] }, sheets: {} } }).failures.length, 0)
})

test('what was not measured is an error, not a pass', () => {
  const manifest = { 'matrix-a/000': [about] }
  for (const shape of [undefined, null, NaN, -1, '12']) {
    assert.equal(judged({ results: { 'placed-a/x': measure(shape) } }).errors.length, 1, String(shape))
    assert.equal(judged({ results: { 'matrix-a/000': measure(0, { c0: shape }) }, manifest }).errors.length, 1)
  }
  // As css-test wrote it before it had an off, and as generated.mjs used to read it.
  assert.equal(judged({ results: { 'placed-a/x': { shape: 0, cells: {}, boxes: {} } } }).errors.length, 1)
  assert.equal(judged({ results: { 'placed-a/x': measure(0, {}, { Card: null }) } }).errors.length, 1)
  assert.equal(judged({ results: { 'matrix-a/000': measure(0) }, manifest }).errors.length, 1)
  assert.equal(judged({ results: { 'matrix-a/000': measure(0) }, manifest, hidden: () => true }).errors.length, 0)
})

test('a missing sheet, a failed one and no sheets at all are errors', () => {
  const results = { 'placed-a/x': measure(0) }
  assert.match(
    judged({ results, expected: ['placed-a/x', 'placed-a/y'] }).errors[0],
    /placed-a\/y: css-test left it out/,
  )
  const failed = { 'placed-a/y': "can't read" }
  assert.match(judged({ results, expected: ['placed-a/y'], failed }).errors[0], /placed-a\/y: can't read/)
  assert.deepEqual(judged({}).errors, ['no fixture matches'])
})

test('a failed fixture that is no expected sheet is an error too', () => {
  const verdict = judged({ results: { 'placed-a/x': measure(0) }, failed: { 'paint/fill': "can't read" } })
  assert.deepEqual(verdict.errors, ["paint/fill: can't read"])
})

test('an update of some sheets keeps the others', () => {
  const known = { cells: { 'matrix-a/000': [1], 'matrix-b/000': [2] }, sheets: { 'placed-a/x': [70, 1] } }
  const found = { cells: { 'matrix-a/000': [3] }, sheets: {} }
  const expected = ['matrix-a/000']
  const some = updated({ known, found, expected, everything: false })
  assert.deepEqual(some, { cells: { 'matrix-a/000': [3], 'matrix-b/000': [2] }, sheets: known.sheets })
  assert.deepEqual(updated({ known, found, expected, everything: true }), found)
  assert.deepEqual(JSON.parse(serialize(some)), some)
})

// A checkout with the real generated.mjs, where css-test writes what shards says, a function of the shard.
const checkout = (shards) => {
  const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'css-generated-')))
  const write = (file, text) => {
    fs.mkdirSync(path.dirname(path.join(root, file)), { recursive: true })
    fs.writeFileSync(path.join(root, file), text, { mode: 0o755 })
  }
  for (const file of ['generated.mjs', 'judge.mjs']) {
    write(`tests/css/${file}`, fs.readFileSync(path.join(here, file)))
  }
  write('tests/css/run.nu', '#!/bin/sh\n')
  write('tools/gpu-slot.nu', '#!/bin/sh\nexec "$@"\n')
  write('tests/css/chrome.mjs', '')
  write(
    'tests/css/generate.mjs',
    `import fs from 'node:fs'
fs.mkdirSync('build/css/generated/placed-a', { recursive: true })
for (const name of ['x', 'y']) fs.writeFileSync('build/css/generated/placed-a/' + name + '.html', '')
fs.writeFileSync('build/css/generated/manifest.json', '{}')
`,
  )
  write(
    'build/css-test',
    `#!/usr/bin/env node
const at = Number(process.argv.find((a) => a.startsWith('-shard=')).slice(7).split('/')[0])
const file = process.argv.find((a) => a.startsWith('-results=')).slice(9)
const said = (${shards})(at)
if (said) require('node:fs').writeFileSync(file, JSON.stringify(said))
process.exit(said && Object.keys(said.errors).length === 0 ? 0 : 1)
`,
  )
  const known = path.join(root, 'tests/css/generated-known.json')
  const before = serialize({ cells: { 'matrix-z/000': [4] }, sheets: { 'placed-a/x': [70, 1], 'placed-a/y': [80, 1] } })
  fs.writeFileSync(known, before)
  return {
    root,
    before,
    known: () => fs.readFileSync(known, 'utf8'),
    run: (...args) => {
      const ran = spawnSync(process.execPath, [path.join(root, 'tests/css/generated.mjs'), ...args], {
        encoding: 'utf8',
      })
      return { code: ran.status, said: ran.stdout + ran.stderr }
    },
  }
}
const scripted = (name, shards, check) =>
  test(name, () => {
    const made = checkout(shards)
    try {
      check(made)
    } finally {
      fs.rmSync(made.root, { recursive: true, force: true })
    }
  })

const sheet = (shape) => `{ off: { pixels: 0, shape: ${shape} }, cells: {}, boxes: {} }`
// Every shard but the first is empty, as when there are fewer sheets than shards.
const shardOf = (results, errors = '{}') =>
  `(at) => (at === 0 ? { results: ${results}, errors: ${errors} } : { results: {}, errors: {} })`

scripted(
  'generated.mjs passes with empty shards',
  shardOf(`{ 'placed-a/x': ${sheet(0)}, 'placed-a/y': ${sheet(0)} }`),
  (it) => {
    const ran = it.run()
    assert.equal(ran.code, 0, ran.said)
    assert.match(ran.said, /^2 cells/m)
  },
)

scripted(
  'generated.mjs fails on a worse shape',
  shardOf(`{ 'placed-a/x': ${sheet(900)}, 'placed-a/y': ${sheet(0)} }`),
  (it) => {
    const ran = it.run()
    assert.equal(ran.code, 1, ran.said)
    assert.match(ran.said, /placed-a\/x: 900 px off in shape \(was 70\)/)

    assert.equal(it.run('-update').code, 0)
    assert.deepEqual(JSON.parse(it.known()), { cells: {}, sheets: { 'placed-a/x': [900, 0] } })
    assert.equal(it.run().code, 0)
  },
)

scripted('generated.mjs fails when nothing matches', shardOf('{}'), (it) => {
  const ran = it.run('nothing-like-this')
  assert.equal(ran.code, 1, ran.said)
  assert.match(ran.said, /no fixture matches/)
})

for (const [what, shards, says, prefixes = []] of [
  ['a sheet left out', shardOf(`{ 'placed-a/x': ${sheet(0)} }`), /placed-a\/y: css-test left it out/],
  [
    'a sheet that failed',
    shardOf(`{ 'placed-a/x': ${sheet(0)} }`, `{ 'placed-a/y': 'broken' }`),
    /placed-a\/y: broken/,
  ],
  [
    'a fixture that failed and is no sheet',
    shardOf(`{ 'placed-a/x': ${sheet(0)}, 'placed-a/y': ${sheet(0)} }`, `{ 'paint/fill': 'broken' }`),
    /paint\/fill: broken/,
    ['p'],
  ],
  [
    'a sheet without a shape',
    shardOf(`{ 'placed-a/x': ${sheet(0)}, 'placed-a/y': ${sheet('null')} }`),
    /no shape measured/,
  ],
  ['a css-test that stops', '(at) => null', /the app stopped while drawing/],
]) {
  scripted(`generated.mjs fails on ${what}, and -update then records nothing`, shards, (it) => {
    for (const args of [[], ['-update']]) {
      const ran = it.run(...prefixes, ...args)
      assert.equal(ran.code, 1, ran.said)
      assert.match(ran.said, says)
    }
    assert.equal(it.known(), it.before)
  })
}

scripted(
  'generated.mjs fails when it cannot write generated-known.json',
  shardOf(`{ 'placed-a/x': ${sheet(0)}, 'placed-a/y': ${sheet(0)} }`),
  (it) => {
    fs.mkdirSync(path.join(it.root, 'tests/css/generated-known.json.part'))
    assert.notEqual(it.run('-update').code, 0)
    assert.equal(it.known(), it.before)
  },
)

scripted('generated.mjs stops while another run has build/css', shardOf('{}'), (it) => {
  const lock = path.join(it.root, 'tmp/locks/css')
  fs.mkdirSync(path.dirname(lock), { recursive: true })
  const script = path.join(it.root, 'tests/css/generated.mjs')
  const ran = spawnSync('lockf', ['-k', lock, process.execPath, script], { encoding: 'utf8' })
  assert.equal(ran.status, 75, ran.stderr)
  assert.match(ran.stderr, /already locked/)
  assert.ok(!fs.existsSync(path.join(it.root, 'build/css/generated')))
})
