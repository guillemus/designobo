// What the generated CSS test makes of css-test's measurements: generated.mjs draws, this judges.

// A cell differs when a box is off, or more than this many px of its shape are.
export const SHAPE_SLACK = 60
// How much worse a sheet without cells can get before it counts.
export const SHEET_SLACK = 100

const measured = (px) => Number.isInteger(px) && px >= 0

// A sheet's measurements as css-test's -results writes them, or what is wrong with them. A cell that
// Chrome hides has none; hidden(name, cell) says whether it does.
function invalid(name, result, cells, hidden) {
  if (!result?.off || !measured(result.off.shape)) return `no shape measured: ${JSON.stringify(result?.off)}`
  if (!result.boxes || !Object.values(result.boxes).every(Number.isFinite)) return 'a box without a number'

  for (let i = 0; i < (cells?.length ?? 0); i++) {
    const cell = result.cells?.[`c${i}`]
    if (cell ? !measured(cell.shape) : !hidden(name, `c${i}`)) return `no shape measured for c${i}`
  }
  return null
}

// Judges the results of every expected sheet against the known differences. Sheets in the manifest are
// judged cell by cell, the rest whole. errors are the sheets that weren't measured: they say nothing about
// how the renderer draws, and with any of them neither a pass nor an update can be trusted. failed is what
// css-test couldn't draw, all errors: a prefix can pick fixtures that aren't expected, as they aren't sheets.
export function judge({ expected, results, failed, manifest, known, hidden }) {
  const found = { cells: {}, sheets: {} }
  const errors = []
  const failures = []
  let judged = 0
  let differ = 0
  let fixed = 0

  if (expected.length === 0) errors.push('no fixture matches')
  for (const name of Object.keys(failed).sort()) errors.push(`${name}: ${failed[name]}`)

  for (const name of [...expected].sort()) {
    if (name in failed) continue

    const result = results[name]
    const cells = manifest[name]
    const problem = result ? invalid(name, result, cells, hidden) : 'css-test left it out'
    if (problem) {
      errors.push(`${name}: ${problem}`)
      continue
    }

    if (!cells) {
      judged += 1
      const shape = result.off.shape
      const boxes = Object.keys(result.boxes).length
      if (boxes > 0 || shape > SHAPE_SLACK) {
        differ += 1
        found.sheets[name] = [shape, boxes]
      }
      const [knownShape, knownBoxes] = known.sheets[name] ?? [0, 0]
      if (!measured(knownShape) || !measured(knownBoxes)) {
        failures.push(`${name}: ${shape} px off in shape, ${boxes} boxes; generated-known.json has no number for it`)
      } else if (shape > knownShape + SHEET_SLACK || boxes > knownBoxes) {
        failures.push(`${name}: ${shape} px off in shape (was ${knownShape}), ${boxes} boxes (was ${knownBoxes})`)
      }
      continue
    }

    const boxed = new Set(Object.keys(result.boxes).map((box) => Number(box.match(/^c(\d+)/)?.[1] ?? -1)))
    const off = cells.flatMap((_, i) => (boxed.has(i) || result.cells[`c${i}`]?.shape > SHAPE_SLACK ? [i] : []))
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

  return { found, errors, failures, judged, differ, fixed }
}

// The known differences with those of the judged sheets replaced. Only a run of every sheet drops the
// entries it didn't judge, those of sheets that generate.mjs no longer writes.
export function updated({ known, found, expected, everything }) {
  const next = everything ? { cells: {}, sheets: {} } : structuredClone(known)
  for (const name of expected) {
    delete next.cells[name]
    delete next.sheets[name]
  }
  Object.assign(next.cells, found.cells)
  Object.assign(next.sheets, found.sheets)
  return next
}

export function serialize({ cells, sheets }) {
  const lines = (entries) =>
    Object.keys(entries)
      .sort()
      .map((name) => `    ${JSON.stringify(name)}: ${JSON.stringify(entries[name])}`)
      .join(',\n')
  return `{\n  "cells": {\n${lines(cells)}\n  },\n  "sheets": {\n${lines(sheets)}\n  }\n}\n`
}
