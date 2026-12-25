// Draws every fixture in headless Chrome as the reference for the CSS test (tests/css/main.odin):
// the frame's HTML as plain CSS in a box the frame's size, at 2x, with the CSS reset the design
// docs promise and the same Inter the app embeds. Writes build/css/chrome/<fixture>.png and .json
// (the layout boxes of the frame and of every [data-name] element). A fixture is drawn again only
// when its HTML, this script or Chrome changed, so most runs don't start Chrome at all.
//
//	node tests/css/chrome.mjs [prefix...] [-shard=i/n]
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

// Families the fixtures use besides Inter, as Google Fonts has them: the weights, and whether there
// are italics. Both sides draw the files kept in build/css/fonts, one per weight as the app fetches them.
const googleFamilies = {
  Lora: { weights: [400, 500, 600, 700], italics: true },
  'JetBrains Mono': { weights: [100, 200, 300, 400, 500, 600, 700, 800], italics: true },
  'Playfair Display': { weights: [400, 500, 600, 700, 800, 900], italics: true },
  'Space Grotesk': { weights: [300, 400, 500, 600, 700], italics: false },
}
const fontsDir = path.join(root, 'build/css/fonts')
const fontFaces = Object.entries(googleFamilies).flatMap(([family, { weights, italics }]) =>
  (italics ? ['n', 'i'] : ['n']).flatMap((style) =>
    weights.map((weight) => ({ family, weight, style, file: `${family}-${weight}-${style}.ttf` })),
  ),
)
fs.mkdirSync(fontsDir, { recursive: true })
await Promise.all(
  fontFaces.map(async ({ family, weight, style, file }) => {
    const at = path.join(fontsDir, file)
    if (fs.existsSync(at)) return
    const axis = googleFamilies[family].italics ? `ital,wght@${style === 'i' ? 1 : 0},${weight}` : `wght@${weight}`
    const query = `https://fonts.googleapis.com/css2?family=${family.replaceAll(' ', '+')}:${axis}`
    const css = await (await fetch(query, { headers: { 'user-agent': 'curl/8' } })).text()
    const url = css.match(/url\((https:[^)]+\.ttf)\)/)?.[1]
    if (!url) throw new Error(`${file}: Google Fonts gave no ttf`)
    const bytes = Buffer.from(await (await fetch(url)).arrayBuffer())
    // Named by process: several of these fetch the same fonts at once.
    const part = `${at}.${process.pid}.part`
    fs.writeFileSync(part, bytes)
    fs.renameSync(part, at)
  }),
)

// Lucide icons by name, which <i data-lucide="..."> becomes as the lucide script does it.
const lucide = Object.fromEntries(
  fs
    .readFileSync(path.join(root, 'assets/icons/lucide.tsv'), 'utf8')
    .split('\n')
    .filter(Boolean)
    .map((line) => line.split('\t')),
)

// Without a prefix, only the everyday groups: hunt/ and what generate.mjs wrote are many more, and
// are drawn when named.
const EVERYDAY = ['layout', 'paint', 'effects', 'text', 'elements', 'instances']
const generated = path.join(root, 'build/css/generated')
const fixtureFiles = {}
for (const [dir, groups] of [
  [here, [...EVERYDAY, 'hunt']],
  [generated, fs.existsSync(generated) ? fs.readdirSync(generated).filter((group) => !group.includes('.')) : []],
]) {
  for (const group of groups) {
    for (const f of fs.readdirSync(path.join(dir, group)).sort()) {
      if (f.endsWith('.html')) fixtureFiles[`${group}/${f.slice(0, -5)}`] = path.join(dir, group, f)
    }
  }
}
const fixtures = Object.keys(fixtureFiles)
const prefixes = process.argv.slice(2).filter((a) => a && !a.startsWith('-'))
const wanted = prefixes.length > 0 ? prefixes : EVERYDAY.map((group) => `${group}/`)
// -shard=i/n draws only every nth one, so that several of these can share the work.
const [shard, shards] = (process.argv.find((a) => a.startsWith('-shard='))?.slice(7) ?? '0/1').split('/').map(Number)
const picked = fixtures.filter((f) => wanted.some((p) => f.startsWith(p))).filter((_, i) => i % shards === shard)

// The components a fixture starts with, written as divs where they are placed: a component's root is a
// flex column with its own styles, which the instance's follow. A root that fits its content is left
// to its parent, which may stretch it.
function placeComponents(name, html) {
  const components = {}
  html = html.replace(
    /<template data-component="([^"]+)" style="([^"]*)">([\s\S]*?)<\/template>\s*/g,
    (_, component, style, content) => {
      components[component] = {
        style: style.replace(/(^|;)(\s*(?:width|height):\s*)fit-content(?=\s*(;|$))/g, '$1$2auto'),
        content,
      }
      return ''
    },
  )
  for (let changed = true; changed;) {
    changed = false
    html = html.replace(/<([A-Z]\w*)((?:\s+[\w-]+="[^"]*")*)\s*\/>/g, (_, component, attrs) => {
      const { style, content } = components[component] ?? {}
      if (content === undefined) throw new Error(`${name}: no component ${component}`)
      changed = true
      const own = attrs.match(/\sstyle="([^"]*)"/)?.[1] ?? ''
      const rest = attrs.replace(/\sstyle="[^"]*"/, '')
      // A root that sets its display starts over from CSS's own defaults, a row for flex.
      const base = /(^|;)\s*display:/.test(style) ? '' : 'display: flex; flex-direction: column; '
      return `<div${rest} style="${base}${style}; ${own}">${content}</div>`
    })
  }
  return html
}

const version = execFileSync(chromePath, ['--version']).toString().trim()
const self = fs.readFileSync(new URL(import.meta.url))
const parsed = {}
const stale = picked.filter((name) => {
  const src = fs.readFileSync(fixtureFiles[name], 'utf8')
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
  html = placeComponents(name, html)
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
  const pathname = decodeURIComponent(url.pathname)
  let file = path.join(here, pathname)
  if (pathname.startsWith('/fonts/')) file = path.join(root, 'assets', pathname)
  if (pathname.startsWith('/google/')) file = path.join(fontsDir, path.basename(pathname))
  fs.readFile(file, (err, data) => {
    const type = file.endsWith('.svg') ? { 'content-type': 'image/svg+xml' } : {}
    res.writeHead(err ? 404 : 200, type)
    res.end(data)
  })
})
await new Promise((r) => server.listen(0, '127.0.0.1', r))
const origin = `http://127.0.0.1:${server.address().port}`

// Optical sizing is off: Inter as Google Fonts and next/font serve it has no such axis, and the app
// draws it that way. !important, as a font: shorthand would turn it back on.
function page(f) {
  const google = fontFaces
    .filter(({ family }) => f.html.includes(family))
    .map(
      ({ family, weight, style, file }) =>
        `@font-face { font-family: '${family}'; font-style: ${style === 'i' ? 'italic' : 'normal'}; font-weight: ${weight}; font-display: block; src: url('/google/${file}'); }`,
    )
    .join('\n')
  const icons = Object.fromEntries(
    [...f.html.matchAll(/data-lucide="([^"]+)"/g)].filter((m) => lucide[m[1]]).map((m) => [m[1], lucide[m[1]]]),
  )
  return `<!doctype html><meta charset="utf-8"><style>
${google}
@font-face { font-family: Inter; font-style: normal; font-weight: 100 900; font-display: block; src: url(/fonts/InterVariable.ttf); }
@font-face { font-family: Inter; font-style: italic; font-weight: 100 900; font-display: block; src: url(/fonts/InterVariable-Italic.ttf); }
html, body { margin: 0; background: #fff; overflow: hidden; }
*, *::before, *::after { box-sizing: border-box; }
#frame :not(input):not(textarea):not(select):not(button) { margin: 0; padding: 0; }
#frame a { color: inherit; text-decoration: none; border: 0; background: none; font: inherit; }
#frame { width: ${f.w}px; height: ${f.h}px; display: flex; flex-direction: column; overflow: hidden;
  position: relative; isolation: isolate; background: #fff; font-family: Inter; font-size: 16px; color: #000;
  }
* { font-optical-sizing: none !important; }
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
  const { targetId } = await send('Target.createTarget', {
    url: 'about:blank',
    newWindow: true,
    // Outside the default 800x600 a screenshot can come out torn.
    width: Math.max(f.w * 2, 800),
    height: Math.max(f.h * 2, 600),
  })
  const { sessionId } = await send('Target.attachToTarget', { targetId, flatten: true })
  try {
    await send('Page.enable', {}, sessionId)
    await send(
      'Emulation.setDeviceMetricsOverride',
      // Emulated, not a real 2x screen: there Chrome rounds line heights to half px, so its layout
      // depends on the screen, which Designobo's doesn't.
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
    // Chrome now and then gives a torn screenshot, so one counts once it comes out twice.
    const capture = () =>
      send(
        'Page.captureScreenshot',
        { format: 'png', clip: { x: 0, y: 0, width: f.w, height: f.h, scale: 1 } },
        sessionId,
      )
    let shot = await capture()
    for (let tries = 0; tries < 5; tries++) {
      const again = await capture()
      if (again.data === shot.data) break
      shot = again
    }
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
