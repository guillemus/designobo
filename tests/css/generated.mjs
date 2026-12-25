// The generated half of the CSS test: writes the sheets (generate.mjs), has Chrome and the app draw
// them, and judges every cell alone. generated-known.json has the cells known to differ from
// Chrome, so this fails when any other does; -update records the current ones.
//
//	node tests/css/generated.mjs [prefix...] [-update]
import { spawn } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

const here = path.dirname(new URL(import.meta.url).pathname)
const root = path.resolve(here, '../..')
const sheets = path.join(root, 'build/css/generated')
const KNOWN = path.join(here, 'generated-known.json')

// A cell differs when a box is off, or more than this many px of its shape are.
const SHAPE_SLACK = 60
// How much worse a sheet without cells can get before it counts.
const SHEET_SLACK = 100
const SHOWN = 40
const CHROMES = 4
const TIMEOUT_S = 20 * 60
// As many as there are GPU slots, which each Chrome and css-test waits for.
const SHARDS = Math.max(1, Math.min(5, os.cpus().length - 2))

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

// The time limit goes inside the slot: killing gpu-slot.nu would leave what it runs drawing, slot and all.
const draw = (command, args) =>
  run(path.join(root, 'tools/gpu-slot.nu'), ['timeout', '-k', '10', String(TIMEOUT_S), command, ...args])

const generated = await run('timeout', [String(TIMEOUT_S), 'node', path.join(here, 'generate.mjs')])
if (generated.code !== 0) throw new Error(generated.output)

const groups = fs.readdirSync(sheets).filter((name) => !name.includes('.') && /^(matrix-|placed-|fuzz)/.test(name))
const wanted = prefixes.length > 0 ? prefixes : groups.map((group) => `${group}/`)
const manifest = JSON.parse(fs.readFileSync(path.join(sheets, 'manifest.json'), 'utf8'))

// Chrome first, a few at a time: one draws only what changed.
const chromes = await Promise.all(
  Array.from({ length: Math.min(CHROMES, wanted.length) }, (_, i) =>
    draw('node', [path.join(here, 'chrome.mjs'), ...wanted.filter((_, k) => k % CHROMES === i)]),
  ),
)
for (const chrome of chromes) {
  if (chrome.code !== 0) throw new Error(`chrome.mjs failed:\n${chrome.output.slice(-2000)}`)
}

const results = {}
const shards = Array.from({ length: SHARDS }, async (_, i) => {
  const file = path.join(root, `build/css/results-${i}.json`)
  fs.rmSync(file, { force: true })
  const drawn = await draw(path.join(root, 'build/css-test'), [...wanted, `-shard=${i}/${SHARDS}`, `-results=${file}`])
  if (drawn.output.includes('no fixture matches')) return
  if (drawn.code === 124) throw new Error(`css-test took over ${TIMEOUT_S} s`)
  if (!fs.existsSync(file)) throw new Error(`the app stopped while drawing:\n${drawn.output.slice(-2000)}`)

  Object.assign(results, JSON.parse(fs.readFileSync(file, 'utf8')))
})
await Promise.all(shards)

const known = fs.existsSync(KNOWN) ? JSON.parse(fs.readFileSync(KNOWN, 'utf8')) : { cells: {}, sheets: {} }
const found = { cells: {}, sheets: {} }
const failures = []
let judged = 0
let differ = 0
let fixed = 0

for (const name of Object.keys(results).sort()) {
  const result = results[name]
  const cells = manifest[name]
  if (!cells) {
    judged += 1
    const boxes = Object.keys(result.boxes).length
    if (boxes > 0 || result.shape > SHAPE_SLACK) {
      differ += 1
      found.sheets[name] = [result.shape, boxes]
    }
    const [shape, off] = known.sheets[name] ?? [0, 0]
    if (result.shape > shape + SHEET_SLACK || boxes > off) {
      failures.push(`${name}: ${result.shape} px off in shape (was ${shape}), ${boxes} boxes (was ${off})`)
    }
    continue
  }

  const boxed = new Set(Object.keys(result.boxes).map((box) => Number(box.match(/^c(\d+)/)?.[1] ?? -1)))
  const off = cells.flatMap((_, i) => (boxed.has(i) || (result.cells[`c${i}`]?.shape ?? 0) > SHAPE_SLACK ? [i] : []))
  const before = new Set(known.cells[name] ?? [])
  judged += cells.length
  differ += off.length
  fixed += [...before].filter((i) => !off.includes(i)).length
  if (off.length > 0) found.cells[name] = off
  for (const i of off) {
    if (before.has(i)) continue

    const { prop, value, with: beside, ...rest } = cells[i]
    const what = prop ? `${prop}: ${value}` : 'random mix'
    failures.push(
      `${name} c${i}: ${what}${beside ? `; ${beside}` : ''} (${Object.values(rest).join(', ').slice(0, 200)})`,
    )
  }
}

console.log(`${judged} cells, ${differ} differ from Chrome, ${fixed} known ones now match`)
if (update) {
  const next = prefixes.length > 0 ? known : { cells: {}, sheets: {} }
  for (const name of Object.keys(results)) {
    delete next.cells[name]
    delete next.sheets[name]
  }
  Object.assign(next.cells, found.cells)
  Object.assign(next.sheets, found.sheets)
  const lines = (entries) =>
    Object.keys(entries)
      .sort()
      .map((name) => `    ${JSON.stringify(name)}: ${JSON.stringify(entries[name])}`)
      .join(',\n')
  fs.writeFileSync(KNOWN, `{\n  "cells": {\n${lines(next.cells)}\n  },\n  "sheets": {\n${lines(next.sheets)}\n  }\n}\n`)
  console.log('generated-known.json updated')
} else if (failures.length > 0) {
  console.log(`${failures.length} new differences:`)
  for (const failure of failures.slice(0, SHOWN)) console.log(`  ${failure}`)
  console.log('see one with: ./build/css-test <sheet> -keep, then build/css/out')
  process.exit(1)
}
