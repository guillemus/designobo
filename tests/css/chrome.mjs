// Draws every fixture in headless Chrome as the reference for the CSS test (tests/css/main.odin):
// the frame's HTML as plain CSS in a box the frame's size, at 2x, with the CSS reset the design
// docs promise and the same Inter the app embeds. Writes build/css/chrome/<fixture>.png and .json
// (the layout boxes of the frame and of every [data-name] element). A fixture is drawn again only
// when its HTML, this script or Chrome changed, so most runs don't start Chrome at all.
//
//	node tests/css/chrome.mjs [prefix...]
import { spawn, execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import fs from 'node:fs'
import http from 'node:http'
import os from 'node:os'
import path from 'node:path'

const here = path.dirname(new URL(import.meta.url).pathname)
const root = path.resolve(here, '../..')
const out = path.join(root, 'build/css/chrome')
const chromePath = process.env.CHROME || '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
const tabs = Math.max(4, os.cpus().length)

// Families the fixtures use besides Inter, from Google Fonts with their whole axes.
const googleAxes = {
  Lora: 'ital,wght@0,400..700;1,400..700',
  'JetBrains Mono': 'ital,wght@0,100..800;1,100..800',
  'Playfair Display': 'ital,wght@0,400..900;1,400..900',
  'Space Grotesk': 'wght@300..700',
}

// Lucide icons by name, which <i data-lucide="..."> becomes as the lucide script does it.
const lucide = Object.fromEntries(
  fs
    .readFileSync(path.join(root, 'assets/icons/lucide.tsv'), 'utf8')
    .split('\n')
    .filter(Boolean)
    .map((line) => line.split('\t')),
)

const fixtures = []
// hunt/ holds generated bug-hunt fixtures, drawn only when a prefix asks for them.
const huntAsked = process.argv.slice(2).some((a) => a.startsWith('hunt'))
for (const group of ['layout', 'paint', 'effects', 'text', 'elements', 'hunt']) {
  if (group === 'hunt' && (!huntAsked || !fs.existsSync(path.join(here, group)))) continue
  for (const f of fs.readdirSync(path.join(here, group)).sort()) {
    if (f.endsWith('.html')) fixtures.push(`${group}/${f.slice(0, -5)}`)
  }
}
const prefixes = process.argv.slice(2).filter((a) => !a.startsWith('-'))
const picked = fixtures.filter((f) => prefixes.length === 0 || prefixes.some((p) => f.startsWith(p)))

const version = execFileSync(chromePath, ['--version']).toString().trim()
const self = fs.readFileSync(new URL(import.meta.url))
const parsed = {}
const stale = picked.filter((name) => {
  const src = fs.readFileSync(path.join(here, name + '.html'), 'utf8')
  const m = src.match(/^<!--\s*(\d+)x(\d+)\s*-->\s*/)
  if (!m) throw new Error(`${name}: start the fixture with its frame size, as <!-- 360x160 -->`)
  const key = createHash('sha1').update(version).update(self).update(src).digest('hex')
  let html = src.slice(m[0].length)
  const probes = html.match(/^<!--\s*hits:([^>]*)-->\s*/)
  const hits = probes
    ? probes[1]
        .trim()
        .split(/\s+/)
        .map((p) => p.split(',').map(Number))
    : []
  if (probes) html = html.slice(probes[0].length)
  parsed[name] = { w: +m[1], h: +m[2], html, hits, key }
  try {
    const was = JSON.parse(fs.readFileSync(path.join(out, name + '.json'), 'utf8'))
    return was.key !== key || !fs.existsSync(path.join(out, name + '.png'))
  } catch {
    return true
  }
})
if (stale.length === 0) process.exit(0)

const server = http.createServer((req, res) => {
  const url = new URL(req.url, 'http://x')
  if (url.pathname === '/frame') {
    const f = parsed[url.searchParams.get('f')]
    res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' })
    res.end(page(f))
    return
  }
  const file = url.pathname.startsWith('/fonts/')
    ? path.join(root, 'assets', url.pathname)
    : path.join(here, url.pathname)
  fs.readFile(file, (err, data) => {
    res.writeHead(err ? 404 : 200)
    res.end(data)
  })
})
await new Promise((r) => server.listen(0, '127.0.0.1', r))
const origin = `http://127.0.0.1:${server.address().port}`

function page(f) {
  const families = [...f.html.matchAll(/font-family\s*:\s*([^;"]+)/g)]
    .flatMap((m) => m[1].replaceAll('&quot;', '').split(','))
    .map((s) => s.trim().replace(/^['"]|['"]$/g, ''))
    .filter((s) => googleAxes[s])
  const google = [...new Set(families)]
    .map(
      (s) =>
        `<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=${encodeURIComponent(s)}:${googleAxes[s]}&display=block">`,
    )
    .join('')
  const icons = Object.fromEntries(
    [...f.html.matchAll(/data-lucide="([^"]+)"/g)].filter((m) => lucide[m[1]]).map((m) => [m[1], lucide[m[1]]]),
  )
  return `<!doctype html><meta charset="utf-8">${google}<style>
@font-face { font-family: Inter; font-style: normal; font-weight: 100 900; font-display: block; src: url(/fonts/InterVariable.ttf); }
@font-face { font-family: Inter; font-style: italic; font-weight: 100 900; font-display: block; src: url(/fonts/InterVariable-Italic.ttf); }
html, body { margin: 0; background: #fff; overflow: hidden; }
*, *::before, *::after { box-sizing: border-box; }
#frame :not(input):not(textarea):not(select):not(button) { margin: 0; padding: 0; }
#frame a { color: inherit; text-decoration: none; border: 0; background: none; font: inherit; }
#frame { width: ${f.w}px; height: ${f.h}px; display: flex; flex-direction: column; overflow: hidden;
  position: relative; isolation: isolate; background: #fff; font-family: Inter; font-size: 16px; color: #000; }
</style><body><script>
window.result = (async () => {
    document.body.innerHTML = '<div id="frame">' + ${JSON.stringify(f.html)} + '</div>'
    const icons = ${JSON.stringify(icons)}
    for (const el of document.querySelectorAll('[data-lucide]')) {
        const size = el.getAttribute('size') || '24'
        const wrap = document.createElement('div')
        wrap.innerHTML = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="' + size + '" height="' + size +
            '" fill="none" stroke="currentColor" stroke-width="' + (el.getAttribute('stroke-width') || '2') +
            '" stroke-linecap="round" stroke-linejoin="round">' + icons[el.dataset.lucide] + '</svg>'
        const svg = wrap.firstChild
        for (const attr of el.attributes) if (!['size', 'data-lucide'].includes(attr.name)) svg.setAttribute(attr.name, attr.value)
        if (!svg.hasAttribute('data-name')) svg.setAttribute('data-name', el.dataset.lucide)
        el.replaceWith(svg)
    }
    await document.fonts.ready
    const backgrounds = [...document.body.innerHTML.matchAll(/url\\(\\s*['"]?([^'")#]+)/g)].map((m) => {
        const img = new Image()
        img.src = m[1]
        return img
    })
    await Promise.all([...document.images, ...backgrounds].map((img) => img.decode().catch(() => {})))
    await document.fonts.ready
    await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)))
    const frame = document.getElementById('frame')
    const f = frame.getBoundingClientRect()
    const boxes = { '': [0, 0, f.width, f.height] }
    const inline = []
    for (const el of frame.querySelectorAll('[data-name]')) {
        const name = el.dataset.name
        if (name in boxes) throw new Error('two elements have data-name="' + name + '"')
        if (el.getClientRects().length === 0) {
            boxes[name] = null
            continue
        }
        if (getComputedStyle(el).display === 'inline') inline.push(name)
        const b = el.getBoundingClientRect()
        boxes[name] = [b.x - f.x, b.y - f.y, b.width, b.height]
    }
    // What a click at each probe hits: the nearest [data-name] element, '' for the frame, null
    // for nothing.
    const hits = {}
    for (const [x, y] of ${JSON.stringify(f.hits)}) {
        let el = document.elementFromPoint(f.x + x, f.y + y)
        while (el && el !== frame && !el.dataset.name) el = el.parentElement
        hits[x + ',' + y] = !el ? null : el === frame ? '' : el.dataset.name
    }
    return { boxes, inline, hits }
})()
</script>`
}

// Chrome over the DevTools protocol: one browser, a tab per fixture, sessions on one socket.
// A profile per run, so several runs can draw at once.
const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'css-chrome-'))
const chrome = spawn(
  chromePath,
  [
    '--headless',
    '--remote-debugging-port=0',
    `--user-data-dir=${profile}`,
    '--hide-scrollbars',
    '--font-render-hinting=none',
    '--force-color-profile=srgb',
    '--no-first-run',
    '--no-default-browser-check',
    'about:blank',
  ],
  { stdio: ['ignore', 'ignore', 'pipe'] },
)
const wsUrl = await new Promise((resolve, reject) => {
  let buf = ''
  chrome.stderr.on('data', (d) => {
    buf += d
    const m = buf.match(/DevTools listening on (ws:\S+)/)
    if (m) resolve(m[1])
  })
  chrome.on('exit', () => reject(new Error(`chrome exited:\n${buf}`)))
})
const ws = new WebSocket(wsUrl)
await new Promise((r) => ws.addEventListener('open', r))
let nextId = 1
const pending = new Map()
const waiters = []
ws.addEventListener('message', (e) => {
  const msg = JSON.parse(e.data)
  if (msg.id) {
    const p = pending.get(msg.id)
    pending.delete(msg.id)
    msg.error ? p.reject(new Error(msg.error.message)) : p.resolve(msg.result)
    return
  }
  for (const w of waiters) if (w.sessionId === msg.sessionId && w.method === msg.method) w.resolve(msg.params)
})
const send = (method, params = {}, sessionId) =>
  new Promise((resolve, reject) => {
    const id = nextId++
    pending.set(id, { resolve, reject })
    ws.send(JSON.stringify({ id, method, params, sessionId }))
  })
const event = (sessionId, method) =>
  new Promise((resolve) => {
    const w = { sessionId, method, resolve: (p) => (waiters.splice(waiters.indexOf(w), 1), resolve(p)) }
    waiters.push(w)
  })

async function draw(name) {
  const f = parsed[name]
  const { targetId } = await send('Target.createTarget', { url: 'about:blank' })
  const { sessionId } = await send('Target.attachToTarget', { targetId, flatten: true })
  try {
    await send('Page.enable', {}, sessionId)
    await send(
      'Emulation.setDeviceMetricsOverride',
      { width: f.w, height: f.h, deviceScaleFactor: 2, mobile: false },
      sessionId,
    )
    const loaded = event(sessionId, 'Page.loadEventFired')
    await send('Page.navigate', { url: `${origin}/frame?f=${encodeURIComponent(name)}` }, sessionId)
    await loaded
    const r = await send(
      'Runtime.evaluate',
      { expression: 'window.result', awaitPromise: true, returnByValue: true },
      sessionId,
    )
    if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? r.exceptionDetails.text)
    const shot = await send(
      'Page.captureScreenshot',
      { format: 'png', clip: { x: 0, y: 0, width: f.w, height: f.h, scale: 1 } },
      sessionId,
    )
    fs.mkdirSync(path.dirname(path.join(out, name)), { recursive: true })
    fs.writeFileSync(path.join(out, name + '.png'), Buffer.from(shot.data, 'base64'))
    fs.writeFileSync(path.join(out, name + '.json'), JSON.stringify({ key: f.key, ...r.result.value }))
  } finally {
    await send('Target.closeTarget', { targetId })
  }
}

const t0 = performance.now()
let failed = 0
const queue = [...stale]
await Promise.all(
  Array.from({ length: Math.min(tabs, queue.length) }, async () => {
    for (let name; (name = queue.shift());) {
      try {
        await draw(name)
      } catch (e) {
        failed++
        console.error(`chrome: ${name}: ${e.message}`)
      }
    }
  }),
)
console.error(`chrome: drew ${stale.length - failed} fixture(s) in ${((performance.now() - t0) / 1000).toFixed(1)}s`)
ws.close()
chrome.kill()
server.close()
process.exit(failed ? 1 : 0)
