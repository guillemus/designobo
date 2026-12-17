import argparse
import bisect
import collections
import concurrent.futures
import datetime
import json
import math
import os
import re
import shutil
import statistics
import struct
import subprocess
import sys
import time
import xml.etree.ElementTree as ET
import zlib


def samples(path, t0=0.0, t1=1e18, main_only=True):
    ids = {}

    def resolve(el):
        r = el.get('ref')
        if r is not None:
            return ids[r]
        i = el.get('id')
        if i is not None:
            ids[i] = el
        for c in el:
            resolve(c)
        return el

    for _, el in ET.iterparse(path, events=('end',)):
        if el.tag != 'row':
            continue
        t, thread, w, stack = None, '', 1.0, []
        for c in el:
            c = resolve(c)
            if c.tag == 'sample-time':
                t = int(c.text) / 1e6
            elif c.tag == 'thread':
                thread = c.get('fmt', '')
            elif c.tag == 'weight':
                w = int(c.text) / 1e6
            elif c.tag in ('backtrace', 'tagged-backtrace'):
                for f in c.iter('frame'):
                    if f.get('ref'):
                        f = ids[f.get('ref')]
                    b = f.find('binary')
                    if b is not None and b.get('ref'):
                        b = ids[b.get('ref')]
                    stack.append((f.get('name') or f.get('addr'), f.get('addr'), b))
        if t is None or not t0 <= t <= t1:
            continue
        if main_only and not thread.startswith('Main Thread'):
            continue
        yield t, thread, w, stack


def short(name):
    return name.split(':proc(')[0]


def cpu(path, t0=0.0, t1=1e18):
    threads = collections.Counter()
    for _, th, w, _ in samples(path, t0, t1, main_only=False):
        threads[th] += w
    rows = list(samples(path, t0, t1))
    total = sum(r[2] for r in rows) or 1
    own, incl, binaries = collections.Counter(), collections.Counter(), collections.Counter()
    timeline = collections.defaultdict(lambda: [0.0, collections.Counter()])
    for t, _, w, s in rows:
        b = timeline[int(t // 500)]
        b[0] += w
        if not s:
            continue
        leaf = short(s[0][0])
        own[leaf] += w
        b[1][leaf] += w
        binaries[s[0][2].get('name') if s[0][2] is not None else '?'] += w
        for name in {short(f[0]) for f in s}:
            incl[name] += w

    print(f'window {rows[0][0]:.0f}-{rows[-1][0]:.0f} ms' if rows else 'no samples')
    print('\n## CPU ms per thread')
    for th, ms in threads.most_common(6):
        print(f'{ms:9.0f}  {th}')
    print(f'\n## main thread: {total:.0f} ms on CPU')
    print('\n### self time by binary')
    for n, ms in binaries.most_common(8):
        print(f'{ms:9.0f} {100 * ms / total:5.1f}%  {n}')
    print('\n### self time by function')
    for n, ms in own.most_common(40):
        print(f'{ms:9.0f} {100 * ms / total:5.1f}%  {n}')
    print('\n### inclusive time, app functions')
    for n, ms in [kv for kv in incl.most_common() if '::' in kv[0]][:50]:
        print(f'{ms:9.0f} {100 * ms / total:5.1f}%  {n}')
    print('\n### timeline: main thread CPU ms per 500 ms, top self functions')
    for k in sorted(timeline):
        ms, c = timeline[k]
        print(f'{k * 0.5:6.1f}s {ms:5.0f}  ' + ', '.join(f'{n} {v:.0f}' for n, v in c.most_common(3)))


def tree(path, root, t0=0.0, depth=4, min_pct=1.5):
    nodes, total = {}, 0
    for _, _, w, s in samples(path, t0):
        names = [short(f[0]) for f in reversed(s)]
        if root not in names:
            continue
        total += w
        node = nodes
        for name in names[names.index(root) + 1:][:depth] or ['(self)']:
            e = node.setdefault(name, [0.0, {}])
            e[0] += w
            node = e[1]
    print(f'{root}: {total:.0f} ms')

    def show(node, ind):
        for name, (ms, kids) in sorted(node.items(), key=lambda kv: -kv[1][0]):
            if total and 100 * ms / total >= min_pct:
                print(f'{"  " * ind}{ms:7.0f} {100 * ms / total:5.1f}%  {name[:110]}')
                show(kids, ind + 1)

    show(nodes, 0)


def lines(path, binary, t0=0.0):
    name = binary.rsplit('/', 1)[-1]
    addrs, load = collections.Counter(), None
    for _, _, w, s in samples(path, t0):
        if s and s[0][2] is not None and s[0][2].get('name') == name:
            addrs[s[0][1]] += w
            load = s[0][2].get('load-addr')
    if not addrs:
        print('no samples in', name)
        return
    keys = list(addrs)
    out = subprocess.run(['atos', '-o', binary, '-l', load] + keys, capture_output=True, text=True).stdout.splitlines()
    at = collections.Counter()
    for k, o in zip(keys, out):
        m = re.search(r'^(.*?) \(in [^)]*\) \(([^)]*)\)$', o)
        at[f'{m[2]}  {short(m[1])}' if m else o] += addrs[k]
    total = sum(addrs.values())
    for where, ms in at.most_common(50):
        print(f'{ms:7.0f} {100 * ms / total:5.1f}%  {where}')


def spikes(d, limit=8.0, root=None):
    ticks, segs = [], []
    scn = ''
    for line in open(f'{d}/trace.tsv', errors='replace'):
        f = line.rstrip('\n').split('\t')
        if f[0] == 'step' and f[4].startswith('log:scn='):
            scn = f[4][8:]
        elif f[0] == 'tick' and len(f) >= 26:
            ticks.append((float(f[1]), float(f[4]), float(f[2]), float(f[24]), scn))
    over = [t for t in ticks if t[2] > limit]
    print(f'{len(over)} of {len(ticks)} frames over {limit:g} ms work')
    by = collections.Counter(t[4] for t in over)
    print('by segment: ' + ', '.join(f'{k} {v}' for k, v in by.most_common()))
    for t in sorted(over, key=lambda t: -t[2])[:25]:
        print(f'  {t[0]:.0f} {t[4]:<14} work {t[2]:5.1f} deferred {t[3]:5.2f}')
    if not over:
        return
    base = start_ms(f'{d}/toc.xml')
    starts = [t[0] for t in over]
    own, incl, kids = collections.Counter(), collections.Counter(), {}
    total = 0.0
    for t, _, w, s in samples(f'{d}/cpu.xml'):
        t += base
        i = bisect.bisect_right(starts, t) - 1
        if i < 0 or t > over[i][0] + over[i][1] or not s:
            continue
        names = [short(f[0]) for f in reversed(s)]
        if root:
            if root not in names:
                continue
            names = names[names.index(root):]
        total += w
        own[names[-1]] += w
        for n in set(names):
            incl[n] += w
        node = kids
        for n in names[1:6] if root else []:
            e = node.setdefault(n, [0.0, {}])
            e[0] += w
            node = e[1]
    print(f'\n{total:.0f} ms of main-thread samples in those frames')
    print('\n### self')
    for n, ms in own.most_common(30):
        print(f'{ms:8.0f} {100 * ms / total:5.1f}%  {n[:100]}')
    print('\n### inclusive')
    for n, ms in [kv for kv in incl.most_common() if '::' in kv[0]][:45]:
        print(f'{ms:8.0f} {100 * ms / total:5.1f}%  {n[:100]}')
    if root:
        print(f'\n### tree under {root}')

        def show(node, ind):
            for name, (ms, sub) in sorted(node.items(), key=lambda kv: -kv[1][0]):
                if 100 * ms / total >= 1.5:
                    print(f'{"  " * ind}{ms:7.0f} {100 * ms / total:5.1f}%  {name[:100]}')
                    show(sub, ind + 1)

        show(kids, 0)


def mem(path):
    site, site_n, chain, top = (collections.Counter() for _ in range(4))
    total = 0
    for line in open(path):
        m = re.match(r'(\d+) calls? for (\d+) bytes: (.*)', line)
        if not m:
            continue
        names = [re.sub(r'^0x[0-9a-f]+ \([^)]*\) ', '', f.strip()) for f in m[3].split(' | ')]
        if names[-1] not in ('mmap', 'mach_vm_allocate'):
            continue
        n, b = int(m[1]), int(m[2])
        total += b
        app = [x for x in names if x.startswith(('design::', 'renderer::', 'designobo::'))]
        if not app:
            continue
        site[app[-1]] += b
        site_n[app[-1]] += n
        chain[' <- '.join(reversed(app[-3:]))] += b
        entry = [x for x in app if x.startswith(('design::', 'renderer::'))]
        top[(entry[0] if entry else app[-1]).split('  ')[0]] += b
    mb = 1 << 20
    print(f'{total / mb:.0f} MB of virtual memory mapped with a stack')
    print('\n## by entry into design:: or renderer::')
    for k, v in top.most_common(15):
        print(f'{v / mb:8.0f} MB  {k}')
    print('\n## by the line that grew an arena or mapped memory')
    for k, v in site.most_common(30):
        print(f'{v / mb:8.0f} MB {site_n[k]:6d} maps  {k}')
    print('\n## by the last three app frames')
    for k, v in chain.most_common(25):
        print(f'{v / mb:8.0f} MB  {k}')


def command(step):
    return step.split(':', 1)[0]


STEP_COMMANDS = ('wheel', 'notch', 'zoom', 'pinch', 'pan', 'idle', 'wait', 'hold', 'open', 'page', 'visit', 'cam',
                 'camfit', 'camon', 'shot', 'click', 'dbl', 'rclick', 'hover', 'move', 'glide', 'drag', 'down', 'up',
                 'press', 'type', 'key', 'drop', 'select', 'tool', 'focus', 'frame', 'size', 'log', 'note', 'expect')


def expand(args):
    out = []
    for a in args:
        if re.fullmatch(r'x\d+', a):
            if not out:
                sys.exit(f'{a} repeats the step before it, and there is none')
            out += [out[-1]] * (int(a[1:]) - 1)
            continue
        joined = re.findall(rf'(?:^|\s)(?:{"|".join(STEP_COMMANDS)}):', a)
        if len(joined) > 1:
            sys.exit(f'one argument holds {len(joined)} steps: {a[:80]}…\n'
                     'pass each step as its own argument (zsh does not split $var: use an array or ${=var}), '
                     'or repeat one step with xN, as in wheel:900,500|2|3 x60')
        out.append(a)
    print(';'.join(out))


def plan(steps, shots):
    out, group = [], 0
    for i, step in enumerate(steps):
        out.append(step)
        if i + 1 == len(steps) or command(steps[i + 1]) != command(step):
            group += 1
            out.append(f'shot:{shots}/{group:02d}-{command(step)}.tif')
    print(';'.join(out))


def start_ms(toc):
    date = ET.parse(toc).find('.//summary/start-date').text
    return datetime.datetime.fromisoformat(date).timestamp() * 1000


def pct(xs, p):
    xs = sorted(xs)
    return xs[min(len(xs) - 1, int(p * len(xs)))] if xs else 0


def report(d):
    steps, frames = [], []
    for line in open(f'{d}/trace.tsv'):
        f = line.rstrip('\n').split('\t')
        if f[0] == 'step':
            steps.append((float(f[1]), int(f[2]), int(f[3]), f[4]))
        elif f[0] == 'frame':
            frames.append((float(f[1]), float(f[2]), float(f[3]), *map(int, f[4:])))
    if not steps:
        print('no steps in trace.tsv')
        return
    end = frames[-1][0] + frames[-1][1] + frames[-1][2] + 1 if frames else steps[-1][0]

    phases = []
    for i, st in enumerate(steps):
        t1 = steps[i + 1][0] if i + 1 < len(steps) else end
        cmd = command(st[3])
        if cmd != 'shot' and phases and phases[-1]['cmd'] == cmd and phases[-1]['open']:
            phases[-1]['steps'].append(st)
            phases[-1]['t1'] = t1
            continue
        if phases:
            phases[-1]['open'] = False
        phases.append({'cmd': cmd, 'steps': [st], 't0': st[0], 't1': t1, 'open': cmd != 'shot',
                       'self': collections.Counter(), 'incl': collections.Counter(), 'cpu': 0.0})

    shots = {}
    for p in phases:
        if p['cmd'] == 'shot':
            shots[id(p)] = re.sub(r'\.tif$', '.png', p['steps'][0][3].split(':', 1)[1])

    base = start_ms(f'{d}/toc.xml')
    k = 0
    for t, _, w, s in samples(f'{d}/cpu.xml'):
        t += base
        while k < len(phases) and t >= phases[k]['t1']:
            k += 1
        if k == len(phases):
            break
        if t < phases[k]['t0'] or not s:
            continue
        p = phases[k]
        p['cpu'] += w
        p['self'][short(s[0][0])] += w
        for name in {short(f[0]) for f in s}:
            if '::' in name:
                p['incl'][name] += w

    mb = 1 << 20
    feet = [fr[-1] for fr in frames]
    print(f'# Profile of {d}\n')
    if os.path.exists(f'{d}/source'):
        print(open(f'{d}/source').read().rstrip().replace('\n', '\\\n') + '\n')
    print(f'{len(steps)} steps, {(end - steps[0][0]) / 1000:.1f} s, {len(frames)} frames')
    if feet:
        print(f'footprint: start {steps[0][2] / mb:.0f} MB, end {feet[-1] / mb:.0f} MB, peak {max(feet) / mb:.0f} MB')
    print('\nTimes are wall ms per loop iteration (script step + frame); CPU is main-thread samples.')
    print('Shots are taken after each group of steps. cpu.txt has the whole-run CPU summary.\n')

    n = 0
    for i, p in enumerate(phases):
        if p['cmd'] == 'shot':
            continue
        n += 1
        fs = [fr for fr in frames if p['t0'] <= fr[0] + fr[1] + fr[2] < p['t1']]
        ms = [fr[1] + fr[2] for fr in fs]
        first, last = p['steps'][0], p['steps'][-1]
        label = first[3] if len(p['steps']) == 1 else f'{first[3]} … {last[3]}  ({len(p["steps"])} steps)'
        print(f'## {n}. {label}\n')
        print(f'- steps {first[1]}-{last[1]}, {(p["t1"] - p["t0"]):.0f} ms, {len(fs)} frames')
        if ms:
            print(f'- per frame: p50 {pct(ms, 0.5):.1f} ms, p95 {pct(ms, 0.95):.1f} ms, max {max(ms):.1f} ms'
                  f' (step {max(fr[1] for fr in fs):.0f} ms, draw {max(fr[2] for fr in fs):.0f} ms at most)')
            print(f'- drawn: {max(fr[3] for fr in fs)} instances, {max(fr[4] for fr in fs)} nodes visited,'
                  f' {max(fr[5] for fr in fs)} draw calls, images {fs[-1][6] / mb:.0f} MB on GPU')
            print(f'- footprint: {first[2] / mb:.0f} MB → {fs[-1][-1] / mb:.0f} MB')
        if p['cpu']:
            top = ', '.join(f'{name[:60]} {100 * v / p["cpu"]:.0f}%' for name, v in p['self'].most_common(6))
            print(f'- CPU {p["cpu"]:.0f} ms. self: {top}')
            common = {'designobo::main', 'designobo::tick'}
            incl = [(name, v) for name, v in p['incl'].most_common(14) if name not in common][:10]
            print('- inclusive: ' + ', '.join(f'{name[:60]} {100 * v / p["cpu"]:.0f}%' for name, v in incl))
        nxt = phases[i + 1] if i + 1 < len(phases) else None
        if nxt is not None and id(nxt) in shots:
            print(f'- shot: {os.path.relpath(shots[id(nxt)], d)}')
        print()

SMOOTH_PROJECT = 'Port: Logs workspace'
SMOOTH_PAGES = {
    'small': 'small frames stress test',
    'medium': 'medium frames stress test',
    'big': 'big frames stress test',
}
SMOOTH_LANDING = 'actual thing'
SMOOTH_OTHER = ('Designobo app', 'v2 styles', 'Themes')
SMOOTH_FIXTURES = {
    'stress': dict(dir='db', source='source.db', project=SMOOTH_PROJECT, pages=SMOOTH_PAGES, landing=SMOOTH_LANDING,
                   reference='reference'),
    'realistic': dict(dir='realistic', source='real.db', project='Realistic bench', landing='overview',
                      pages={'small': 'small realistic', 'medium': 'medium realistic', 'big': 'big realistic'},
                      reference='realistic/reference'),
}
SMOOTH_SCENARIOS = ('open', 'idle', 'pan', 'zoom', 'revisit', 'session', 'first')
SMOOTH_WORK = ('open', 'pan', 'zoom', 'revisit', 'first')
SMOOTH_SESSION_ZOOMS = (0.03, 0.18, 0.31, 1.0)
SMOOTH_SELALL_MS = 50
SMOOTH_SIZE = '1728x1080'
SMOOTH_W, SMOOTH_H = 1728, 1080
SMOOTH_MIN_FREE = 20 << 30
SMOOTH_BUDGET_MS = 8.0
SMOOTH_IDLE_FRAMES = 3
SMOOTH_SPEARMAN = 0.8
SMOOTH_INVERSIONS = 0.1
SMOOTH_JITTER = 8
SMOOTH_PIXEL_TOL = 16
SMOOTH_SHOT_SHARE = 0.005
SMOOTH_SHOTS = (
    ('fit', 'camfit:0.5,0.5,1'),
    ('mid', 'camfit:0.35,0.4,3'),
    ('near', 'camon:{mid},0.25'),
    ('full', 'camon:{mid},1'),
)
Tick = collections.namedtuple('Tick', 't work wait total step frame load spent visible sharp soft never regressed '
                              'dots pictured screens more quiet zooming moving builds instances footprint deferred busy')


def smooth_use(cfg, name):
    global SMOOTH_PROJECT, SMOOTH_PAGES, SMOOTH_LANDING
    fx = SMOOTH_FIXTURES[name]
    SMOOTH_PROJECT, SMOOTH_PAGES, SMOOTH_LANDING = fx['project'], fx['pages'], fx['landing']
    cfg.fixture = name
    cfg.db = f"{cfg.state}/{fx['dir']}"
    cfg.source = f"{cfg.db}/{fx['source']}"
    cfg.warm = f'{cfg.db}/warm.views'
    cfg.default_reference = f"{cfg.state}/{fx['reference']}"


def smooth_budget(hz):
    return SMOOTH_BUDGET_MS if not hz or hz >= 100 else round(1000 / hz - 0.67, 1)


def smooth_first_steps(key):
    settle = 25 if key == 'big' else 12
    return [f'open:{SMOOTH_PROJECT}', 'log:scn=first/visit', f'visit:{SMOOTH_PAGES[key]}', f'idle:{settle}',
            'wait-real:200', 'log:scn=end', 'quit']


def smooth_geometry(db):
    q = ("select p.name, count(*), min(f.x), max(f.x), min(f.y), max(f.y) from pages p "
         "join frames f on f.page = p.id group by p.id")
    out = subprocess.run(['sqlite3', '-separator', '\t', f'file:{db}?immutable=1', q],
                         capture_output=True, text=True, check=True).stdout
    geo = {}
    for line in out.splitlines():
        name, n, x0, x1, y0, y1 = line.split('\t')
        geo[name] = {'n': int(n), 'x0': float(x0), 'x1': float(x1), 'y0': float(y0), 'y1': float(y1)}
    return geo


def smooth_zooms(g):
    w, h = g['x1'] - g['x0'] + 1500, g['y1'] - g['y0'] + 1200
    fit = min(max(min((SMOOTH_W - 128) / w, (SMOOTH_H - 128) / h), 0.02), 64)
    pan = min(max(SMOOTH_W / (w / 5), 2 * fit), 0.25)
    return fit, pan


def smooth_pan(g, zoom, speed, frames, start):
    x, y = start
    vx, vy = speed, speed * 0.23
    out = []
    w, h = g['x1'] - g['x0'], g['y1'] - g['y0']
    for _ in range(frames):
        nx, ny = x + vx / zoom / w, y + vy / zoom / h
        if not 0.05 <= nx <= 0.95:
            vx = -vx
        if not 0.05 <= ny <= 0.95:
            vy = -vy
        x += vx / zoom / w
        y += vy / zoom / h
        out.append(f'wheel:864,540|{-vy:.2f}|{-vx:.2f}')
    return out, (x, y)


def smooth_steps(key, g, scenarios):
    page = SMOOTH_PAGES[key]
    fit, pan_zoom = smooth_zooms(g)
    settle = 25 if key == 'big' else 12
    seg = lambda name: f'log:scn={name}'
    s = [f'open:{SMOOTH_PROJECT}', 'idle:20', seg('boot')]
    s += [seg('open/visit'), f'visit:{page}', f'idle:{settle}', 'wait-real:200']
    s += [seg('open/fit'), 'fit', 'idle:6', 'wait-real:200']
    if 'idle' in scenarios:
        s += [seg('idle/hold'), 'wait-real:3000']
    if 'pan' in scenarios:
        at = (0.15, 0.2)
        s += [seg('pan/start'), f'cam:{at[0]},{at[1]},{pan_zoom:.5f}', 'idle:4']
        for name, speed, frames in (('slow', 3, 240), ('medium', 16, 240), ('fast', 64, 240), ('fling', 200, 180)):
            steps, at = smooth_pan(g, pan_zoom, speed, frames, at)
            s += [seg(f'pan/{name}')] + steps
        s += [seg('pan/settle'), 'idle:4', 'wait-real:200']
    if 'zoom' in scenarios:
        n = max(int(math.log(max(1 / fit, 1.5)) / 0.06), 8)
        s += [seg('zoom/start'), 'camfit:0.5,0.5,1', 'idle:4']
        points = ((864, 540, 'wheel'), (420, 300, 'wheel'), (1300, 760, 'pinch'), (640, 820, 'pinch'))
        for i, (x, y, kind) in enumerate(points):
            step_in = f'cmdwheel:{x},{y}|30' if kind == 'wheel' else f'zoom:{x},{y}|1.35'
            step_out = f'cmdwheel:{x},{y}|-30' if kind == 'wheel' else f'zoom:{x},{y}|0.7408'
            s += [seg(f'zoom/in{i}')] + [step_in] * n + ['idle:3', 'wait-real:150']
            s += [seg(f'zoom/out{i}')] + [step_out] * n + ['idle:3', 'wait-real:150']
    if 'revisit' in scenarios:
        s += [seg('revisit/leave'), f'visit:{SMOOTH_LANDING}', 'idle:4']
        s += [seg('revisit/back'), f'visit:{page}', f'idle:{settle}', 'wait-real:200']
        s += [seg('revisit/near'), f'cam:0.2,0.25,{pan_zoom:.5f}', 'idle:3']
        steps, _ = smooth_pan(g, pan_zoom, 90, 200, (0.2, 0.25))
        s += [seg('revisit/away')] + steps + ['idle:3']
        s += [seg('revisit/return'), f'cam:0.2,0.25,{pan_zoom:.5f}', 'idle:3', 'wait-real:150']
    if 'session' in scenarios:
        project, other, other2 = SMOOTH_OTHER
        s += [seg('session/landing'), f'visit:{SMOOTH_LANDING}', 'idle:10', 'wait-real:200']
        for name in SMOOTH_PAGES.values():
            s += [f'visit:{name}', 'idle:4']
        s += [seg('session/other'), f'open:{project}', f'page:{other}', 'idle:20', 'wait-real:200', f'visit:{other2}',
              'idle:10', f'visit:{other}', 'camfit:0.5,0.5,1', 'idle:10']
        for z in SMOOTH_SESSION_ZOOMS:
            s += [f'cam:0.5,0.5,{z}', 'idle:10', 'wait-real:200']
        s += [seg('session/back'), f'open:{SMOOTH_PROJECT}', f'visit:{page}', f'idle:{settle}', 'wait-real:200']
        for z in SMOOTH_SESSION_ZOOMS:
            s += [seg(f'session/z{round(z * 100)}'), f'cam:0.5,0.5,{z}', f'idle:{settle}', 'wait-real:200']
        s += [seg('session/selall'), 'camfit:0.5,0.5,1', 'idle:10', 'key:cmd+a', f'idle:{settle}', 'wait-real:200']
        s += [seg('session/deselect'), 'key:esc', f'idle:{settle}', 'wait-real:200']
    s += [seg('end'), 'quit']
    return s


def smooth_clone(src, dst):
    subprocess.run(['cp', '-c', src, dst], check=True)
    os.chmod(dst, 0o644)


def smooth_clean(d):
    for name in os.listdir(d):
        if name.startswith('profile.db'):
            os.remove(os.path.join(d, name))


def smooth_disk(path):
    free = shutil.disk_usage(path).free
    if free < SMOOTH_MIN_FREE:
        sys.exit(f'stopping: only {free / (1 << 30):.1f} GB free on disk')


def smooth_app(cfg, d, steps, views, timeout):
    hz = getattr(cfg, 'hz', None)
    os.makedirs(d, exist_ok=True)
    smooth_disk(d)
    db = f'{d}/profile.db'
    smooth_clone(cfg.source, db)
    if views:
        smooth_clone(views, f'{db}.views')
    with open(f'{d}/steps', 'w') as f:
        f.write(';'.join(steps))
    env = dict(os.environ, DESIGNOBO_SHOW='1', DESIGNOBO_DB=db, DESIGNOBO_SIZE=SMOOTH_SIZE, DESIGNOBO_FONTS='offline',
               DESIGNOBO_TRACE=f'{d}/trace.tsv', DESIGNOBO_DO=f'@{d}/steps', SDL_MAC_BACKGROUND_APP='1',
               SDL_WINDOW_ACTIVATE_WHEN_RAISED='0', SDL_WINDOW_ACTIVATE_WHEN_SHOWN='0')
    if os.environ.get('PROFILE_HIDDEN'):
        del env['DESIGNOBO_SHOW']
    if hz:
        env['DESIGNOBO_HZ'] = str(hz)
    with open(f'{d}/app.log', 'w') as log:
        try:
            code = subprocess.run([cfg.bin], env=env, cwd=d, stdout=log, stderr=subprocess.STDOUT,
                                  timeout=timeout).returncode
        except subprocess.TimeoutExpired:
            code = 'timeout'
    return code


def smooth_read(path):
    ticks, steps, firsts, lost, rects = [], [], [], [], collections.defaultdict(list)
    units = collections.defaultdict(list)
    hz = 0.0
    for line in open(path, errors='replace'):
        f = line.rstrip('\n').split('\t')
        k = f[0]
        if k == 'tick' and len(f) >= 26:
            ticks.append(Tick(*map(float, f[1:9]), *map(int, f[9:24]), float(f[24]), int(f[25])))
        elif k == 'step':
            steps.append((float(f[1]), f[4]))
        elif k == 'first':
            firsts.append((float(f[1]), int(f[2]), int(f[3]), float(f[4]), int(f[5]), int(f[6]), int(f[7])))
        elif k == 'lost':
            lost.append((float(f[1]), int(f[2]), int(f[3])))
        elif k == 'shotrect':
            rects[f[1]].append((int(f[2]), f[3], *map(float, f[4:8])))
        elif k == 'unit' and ticks:
            units[len(ticks) - 1].append((f[1], float(f[2]), int(f[3])))
        elif k == 'meta':
            hz = float(f[1])
    return ticks, steps, firsts, lost, rects, hz, units


def smooth_segments(ticks, steps):
    marks = [(t, s[8:]) for t, s in steps if s.startswith('log:scn=')]
    times = [m[0] for m in marks]
    segs = collections.defaultdict(list)
    for tk in ticks:
        i = bisect.bisect_right(times, tk.t + tk.total) - 1
        if i >= 0:
            segs[(i, marks[i][1])].append(tk)
    return marks, segs


def smooth_reach(ticks, t0, ok):
    last = -1
    for i, tk in enumerate(ticks):
        if not ok(tk):
            last = i
    if last == len(ticks) - 1:
        return None
    tk = ticks[last + 1]
    return max(tk.t + tk.total - t0, 0)


def smooth_rank(xs):
    order = sorted(range(len(xs)), key=xs.__getitem__)
    out = [0.0] * len(xs)
    i = 0
    while i < len(order):
        j = i
        while j + 1 < len(order) and xs[order[j + 1]] == xs[order[i]]:
            j += 1
        for k in range(i, j + 1):
            out[order[k]] = (i + j) / 2
        i = j + 1
    return out


def smooth_spearman(a, b):
    if len(a) < 4:
        return None
    ra, rb = smooth_rank(a), smooth_rank(b)
    ma, mb = statistics.fmean(ra), statistics.fmean(rb)
    num = sum((x - ma) * (y - mb) for x, y in zip(ra, rb))
    den = math.sqrt(sum((x - ma) ** 2 for x in ra) * sum((y - mb) ** 2 for y in rb))
    return num / den if den else None


def smooth_opening(ticks, firsts, t0, end):
    out = {'first_frame_ms': None, 'frames_to_canvas': None, 'pictured_ms': None, 'sharp_ms': None, 'idle_ms': None,
           'spearman': None, 'inversions': None, 'first_events': 0}
    if not ticks:
        return out
    tk0 = ticks[0]
    out['first_frame_ms'] = tk0.t + tk0.total - t0
    top = max(tk.visible for tk in ticks)
    if top:
        out['frames_to_canvas'] = next(i + 1 for i, tk in enumerate(ticks) if tk.visible >= 0.98 * top)
    out['pictured_ms'] = smooth_reach(ticks, t0, lambda k: k.never + k.regressed == 0 and k.visible > 0)
    out['sharp_ms'] = smooth_reach(ticks, t0, lambda k: k.never + k.regressed + k.soft == 0 and k.visible > 0)
    out['idle_ms'] = smooth_reach(ticks, t0, lambda k: k.quiet == 1)
    ev = [e for e in firsts if t0 <= e[0] <= end]
    out['first_events'] = len(ev)
    if ev:
        out['spearman'] = smooth_spearman([e[0] for e in ev], [e[3] for e in ev])
        out['inversions'] = sum(1 for e in ev if e[5] > SMOOTH_JITTER) / len(ev)
    return out


def smooth_run_metrics(path):
    ticks, steps, firsts, lost, _, hz, units = smooth_read(path)
    index = {id(k): i for i, k in enumerate(ticks)}
    marks, segs = smooth_segments(ticks, steps)
    run = {'hz': hz, 'scenarios': {}, 'peak_mb': max((k.footprint for k in ticks), default=0) / (1 << 20)}
    budget = smooth_budget(hz)
    grouped = collections.defaultdict(list)
    for (i, name), tks in sorted(segs.items()):
        grouped[name.split('/')[0]].append((i, name, tks))
    mark_times = [m[0] for m in marks]
    unsettled = collections.Counter()
    for j, (t, s) in enumerate(steps):
        if s.startswith('idle:') and j + 1 < len(steps):
            limit = float(s[5:]) * 1000
            if steps[j + 1][0] - t >= limit * 0.98:
                i = bisect.bisect_right(mark_times, t) - 1
                if i >= 0:
                    unsettled[marks[i][1].split('/')[0]] += 1
    asleep = collections.defaultdict(list)
    for a, b in zip(ticks, ticks[1:]):
        if b.quiet and a.screens > 0:
            i = bisect.bisect_right(mark_times, a.t + a.total) - 1
            if i >= 0:
                asleep[marks[i][1].split('/')[0]].append(a.soft + a.never + a.regressed)
    for scn, parts in grouped.items():
        if scn in ('boot', 'end'):
            continue
        tks = [k for _, _, ts in parts for k in ts]
        t0 = tks[0].t
        tend = tks[-1].t + tks[-1].total
        m = {
            'work': [k.work for k in tks],
            'interval': [b.t - a.t for a, b in zip(tks, tks[1:])],
            'regressed': sum(k.regressed for k in tks),
            'regressed_frames': sum(1 for k in tks if k.regressed),
            'regressed_peak': max(k.regressed for k in tks),
            'never': sum(k.never for k in tks),
            'never_frames': sum(1 for k in tks if k.never),
            'never_seconds': sum(k.never * k.total for k in tks) / 1000,
            'lost': len({e[2] for e in lost if t0 <= e[0] <= tend}),
            'peak_mb': max(k.footprint for k in tks) / (1 << 20),
            'more_frames': sum(k.more for k in tks),
            'frames': len(tks),
            'over_deferred': sum(1 for k in tks if k.work > budget and k.work - k.deferred <= budget),
            'over_fixed': [round(k.work - k.deferred, 2) for k in tks if k.work - k.deferred > budget],
            'units': {},
            'unsettled': unsettled[scn],
            'idle_ticks': len(asleep[scn]),
            'idle_unfinished_ticks': sum(1 for v in asleep[scn] if v),
            'idle_unfinished': max(asleep[scn], default=0),
        }
        if scn == 'session':
            sel = [k.work for i, name, ts in parts if name == 'session/selall' for k in ts]
            m['selall_max'] = max(sel, default=None)
        for k in tks:
            for kind, ms, w in units.get(index[id(k)], ()):
                m['units'].setdefault(kind, []).append(ms)
        if scn in ('open', 'revisit', 'first'):
            for i, name, ts in parts:
                if name in ('open/visit', 'open/fit', 'revisit/back', 'first/visit'):
                    step = 'fit' if name == 'open/fit' else 'visit:'
                    mark = marks[i][0]
                    nxt = marks[i + 1][0] if i + 1 < len(marks) else tend
                    t = next((t for t, s in steps if mark <= t <= nxt and s.startswith(step)), mark)
                    ts = [k for k in ts if k.t + k.total >= t]
                    m[name.split('/')[1]] = smooth_opening(ts, firsts, t, nxt)
        if scn == 'idle':
            body = tks[5:]
            m['busy_frames'] = sum(1 for k in body if not k.quiet)
            m['idle_window_frames'] = len(body)
        run['scenarios'][scn] = m
    return run


def smooth_pct(xs, p):
    xs = sorted(xs)
    return xs[min(len(xs) - 1, int(p * len(xs)))] if xs else None


def smooth_worst(values, high=True):
    vs = [v for v in values if v is not None]
    if len(vs) < len(values) or not vs:
        return None
    return max(vs) if high else min(vs)


def smooth_group(runs, hz):
    out = {}
    budget = 1000 / hz if hz else 16.67
    for scn in SMOOTH_SCENARIOS:
        ms = [r['scenarios'][scn] for r in runs if scn in r['scenarios']]
        if not ms:
            continue
        work = [v for m in ms for v in m['work']]
        g = {
            'runs': len(ms), 'frames': len(work),
            'work_p50': smooth_pct(work, 0.5), 'work_p95': smooth_pct(work, 0.95),
            'work_p99': smooth_pct(work, 0.99), 'work_max': max(work, default=None),
            'over_8ms': sum(1 for v in work if v > smooth_budget(hz)),
            'over_refresh': sum(1 for v in work if v > budget),
            'longest_stall_ms': max((v for m in ms for v in m['interval']), default=None),
            'flat_regressed': sum(m['regressed'] for m in ms),
            'regressed_frames': sum(m['regressed_frames'] for m in ms),
            'regressed_peak': max(m['regressed_peak'] for m in ms),
            'screens_lost': max(m['lost'] for m in ms),
            'flat_never': sum(m['never'] for m in ms),
            'never_frames': sum(m['never_frames'] for m in ms),
            'never_seconds': sum(m['never_seconds'] for m in ms) / len(ms),
            'more_frames_share': sum(m['more_frames'] for m in ms) / max(sum(m['frames'] for m in ms), 1),
            'peak_mb': max(m['peak_mb'] for m in ms),
            'unsettled': sum(m['unsettled'] for m in ms),
            'idle_ticks': sum(m['idle_ticks'] for m in ms),
            'idle_unfinished_ticks': sum(m['idle_unfinished_ticks'] for m in ms),
            'idle_unfinished': max(m['idle_unfinished'] for m in ms),
        }
        if scn == 'session':
            g['selall_max'] = smooth_worst([m['selall_max'] for m in ms])
        g['over_8ms_share'] = g['over_8ms'] / len(work) if work else 0
        g['over_deferred'] = sum(m['over_deferred'] for m in ms)
        fixed = [v for m in ms for v in m['over_fixed']]
        g['over_fixed'] = len(fixed)
        g['over_fixed_max'] = max(fixed, default=None)
        us = collections.defaultdict(list)
        for m in ms:
            for kind, v in m['units'].items():
                us[kind] += v
        g['units'] = {kind: {'n': len(v), 'p50': smooth_pct(v, 0.5), 'p95': smooth_pct(v, 0.95),
                             'p99': smooth_pct(v, 0.99), 'max': max(v), 'total': sum(v) / len(ms)}
                      for kind, v in sorted(us.items())}
        g['over_refresh_share'] = g['over_refresh'] / len(work) if work else 0
        if scn == 'idle':
            g['busy_frames'] = max(m['busy_frames'] for m in ms)
            g['idle_window_frames'] = min(m['idle_window_frames'] for m in ms)
        for part in ('visit', 'fit', 'back'):
            ps = [m[part] for m in ms if part in m]
            if not ps:
                continue
            g[part] = {k: smooth_worst([p[k] for p in ps]) for k in
                       ('first_frame_ms', 'frames_to_canvas', 'pictured_ms', 'sharp_ms', 'idle_ms', 'inversions')}
            g[part]['spearman'] = smooth_worst([p['spearman'] for p in ps], high=False)
            g[part]['first_events'] = max(p['first_events'] for p in ps)
        out[scn] = g
    return out


def smooth_criteria(groups, hz):
    out = []
    frame_ms = 1000 / hz if hz else 16.67

    def add(where, name, value, limit, ok):
        out.append({'where': where, 'criterion': name, 'value': value, 'limit': limit, 'pass': bool(ok)})

    for where, g in groups.items():
        for scn, m in g.items():
            at = f'{where} {scn}'
            budget = smooth_budget(hz)
            if scn in SMOOTH_WORK:
                add(at, 'work_ms p99', m['work_p99'], f'< {budget:g}', m['work_p99'] < budget)
                add(at, f'frames > {budget:g} ms', m['over_8ms'], '= 0', m['over_8ms'] == 0)
            if 'over_deferred' in m:
                add(at, f'frames > {budget:g} ms from deferred work', m['over_deferred'], '= 0', m['over_deferred'] == 0)
            add(at, 'flat_regressed', m['flat_regressed'], '= 0', m['flat_regressed'] == 0)
            add(at, 'idle steps that never settled', m['unsettled'], '= 0', m['unsettled'] == 0)
            add(at, 'unfinished screens when idle', m['idle_unfinished'], '= 0', m['idle_unfinished'] == 0)
            if scn == 'session':
                v = m['selall_max']
                add(at, 'select all, longest frame ms', v, f'<= {SMOOTH_SELALL_MS:g}', v is not None and v <= SMOOTH_SELALL_MS)
            if scn == 'idle':
                add(at, 'frames drawn when settled', m['busy_frames'], f'<= {SMOOTH_IDLE_FRAMES}',
                    m['busy_frames'] <= SMOOTH_IDLE_FRAMES)
            for part in ('visit', 'back'):
                v = m.get(part)
                if not v:
                    continue
                fc = v.get('frames_to_canvas')
                if scn != 'first':
                    add(at, 'frames to full canvas', fc, '<= 2', fc is not None and fc <= 2)
                ff = v.get('first_frame_ms')
                add(at, 'first frame ms', ff, f'<= {2 * frame_ms:.1f}', ff is not None and ff <= 2 * frame_ms)
            for part in ('visit', 'fit', 'back'):
                v = m.get(part)
                if not v:
                    continue
                sp, inv = v.get('spearman'), v.get('inversions')
                add(f'{at}/{part}', 'centre-first spearman', sp, f'>= {SMOOTH_SPEARMAN}',
                    sp is None or sp >= SMOOTH_SPEARMAN)
                add(f'{at}/{part}', 'centre-first inversions', inv, f'<= {SMOOTH_INVERSIONS}',
                    inv is None or inv <= SMOOTH_INVERSIONS)
    return out


def smooth_fmt(v, nd=1):
    if v is None:
        return '-'
    if isinstance(v, float):
        return f'{v:.{nd}f}'
    return str(v)


def smooth_markdown(summary):
    o = [f"# Smoothness gate {summary['name']}\n",
         f"Build: `{summary['bin']}`. Display {summary['hz']:.0f} Hz, repeats {summary['repeat']}, "
         f"pages {', '.join(summary['pages'])}, cache {', '.join(summary['cache'])}.\n",
         '## Work per frame (ms, main thread without vsync and fence wait)\n',
         '| page/cache | scenario | frames | p50 | p95 | p99 | max | >8 ms | >refresh | longest gap | regressed '
         '| lost | never s | peak MB |', '|---|---|---|---|---|---|---|---|---|---|---|---|---|---|']
    for where, g in summary['groups'].items():
        for scn, m in g.items():
            o.append(f"| {where} | {scn} | {m['frames']} | {smooth_fmt(m['work_p50'])} | {smooth_fmt(m['work_p95'])} | "
                     f"{smooth_fmt(m['work_p99'])} | {smooth_fmt(m['work_max'])} | {100 * m['over_8ms_share']:.1f}% | "
                     f"{100 * m['over_refresh_share']:.1f}% | {smooth_fmt(m['longest_stall_ms'])} | "
                     f"{m['flat_regressed']} | {m['screens_lost']} | {smooth_fmt(m['never_seconds'])} | "
                     f"{m['peak_mb']:.0f} |")
    o += ['', '## Frames over 8 ms by cause (all repeats)\n',
          '| page/cache | scenario | over 8 ms | deferred work pushed it over | non-deferrable alone over | worst non-deferrable |',
          '|---|---|---|---|---|---|']
    for where, g in summary['groups'].items():
        for scn, m in g.items():
            if 'over_deferred' in m:
                o.append(f"| {where} | {scn} | {m['over_8ms']} | {m['over_deferred']} | {m['over_fixed']} | "
                         f"{smooth_fmt(m['over_fixed_max'])} |")
    o += ['', '## Idle check (all repeats)\n',
          'A tick is idle when the app would sleep after the frame before it; that frame must show every visible '
          'screen sharp or live.\n',
          '| page/cache | scenario | idle steps never settled | idle ticks | idle ticks with unfinished screens '
          '| most unfinished | select all max ms |', '|---|---|---|---|---|---|---|']
    for where, g in summary['groups'].items():
        for scn, m in g.items():
            o.append(f"| {where} | {scn} | {m['unsettled']} | {m['idle_ticks']} | {m['idle_unfinished_ticks']} | "
                     f"{m['idle_unfinished']} | {smooth_fmt(m.get('selall_max'))} |")
    o += ['', '## Deferrable units (ms per unit, all repeats; total is ms per run)\n',
          '| page/cache | scenario | unit | n | p50 | p95 | p99 | max | total |', '|---|---|---|---|---|---|---|---|---|']
    for where, g in summary['groups'].items():
        for scn, m in g.items():
            for kind, u in m.get('units', {}).items():
                o.append(f"| {where} | {scn} | {kind} | {u['n']} | {smooth_fmt(u['p50'], 3)} | {smooth_fmt(u['p95'], 3)} | "
                         f"{smooth_fmt(u['p99'], 3)} | {smooth_fmt(u['max'], 2)} | {smooth_fmt(u['total'], 0)} |")
    o += ['', '## Opening (worst of the repeats, ms; - means not reached before the step gave up)\n',
          '| page/cache | step | first frame | frames to canvas | all pictured | all sharp | idle | spearman '
          '| inversions | first events |', '|---|---|---|---|---|---|---|---|---|---|']
    for where, g in summary['groups'].items():
        for scn, part in (('open', 'visit'), ('open', 'fit'), ('revisit', 'back'), ('first', 'visit')):
            v = g.get(scn, {}).get(part)
            if v:
                o.append(f"| {where} | {scn}/{part} | {smooth_fmt(v['first_frame_ms'])} | "
                         f"{smooth_fmt(v['frames_to_canvas'])} | {smooth_fmt(v['pictured_ms'])} | "
                         f"{smooth_fmt(v['sharp_ms'])} | {smooth_fmt(v['idle_ms'])} | {smooth_fmt(v['spearman'], 2)} | "
                         f"{smooth_fmt(v['inversions'], 2)} | {v['first_events']} |")
    o += ['', '## Criteria\n', '| result | where | criterion | value | limit |', '|---|---|---|---|---|']
    for c in summary['criteria']:
        o.append(f"| {'PASS' if c['pass'] else 'FAIL'} | {c['where']} | {c['criterion']} | "
                 f"{smooth_fmt(c['value'], 2)} | {c['limit']} |")
    q = summary.get('quality')
    if q:
        o += ['', f"## Quality against {q['reference']}\n", '| result | shot | differing pixels | worst screens |',
              '|---|---|---|---|']
        for s in q['shots']:
            worst = ', '.join(f"{i} ({100 * v:.0f}%)" for i, v in s['screens'][:4])
            o.append(f"| {'PASS' if s['pass'] else 'FAIL'} | {s['name']} | {100 * s['share']:.3f}% | {worst} |")
    return '\n'.join(o) + '\n'


def png_read(path):
    d = open(path, 'rb').read()
    i, z, w, h, ct = 8, [], 0, 0, 0
    while i < len(d):
        n = struct.unpack('>I', d[i:i + 4])[0]
        t = d[i + 4:i + 8]
        if t == b'IHDR':
            w, h, depth, ct = struct.unpack('>IIBB', d[i + 8:i + 18])
            if depth != 8 or ct not in (2, 6):
                raise ValueError(f'{path}: unsupported PNG')
        elif t == b'IDAT':
            z.append(d[i + 8:i + 8 + n])
        i += 12 + n
    raw = zlib.decompress(b''.join(z))
    bpp = 4 if ct == 6 else 3
    stride = w * bpp
    rows, prev = [], bytes(stride)
    for y in range(h):
        at = y * (stride + 1)
        kind = raw[at]
        line = bytearray(raw[at + 1:at + 1 + stride])
        if kind == 1:
            for k in range(bpp, stride):
                line[k] = (line[k] + line[k - bpp]) & 255
        elif kind == 2:
            for k in range(stride):
                line[k] = (line[k] + prev[k]) & 255
        elif kind == 3:
            for k in range(stride):
                left = line[k - bpp] if k >= bpp else 0
                line[k] = (line[k] + ((left + prev[k]) >> 1)) & 255
        elif kind == 4:
            for k in range(bpp):
                line[k] = (line[k] + prev[k]) & 255
            for k in range(bpp, stride):
                a, b, c = line[k - bpp], prev[k], prev[k - bpp]
                pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - c - c)
                pred = a if pa <= pb and pa <= pc else b if pb <= pc else c
                line[k] = (line[k] + pred) & 255
        prev = bytes(line)
        rows.append(prev)
    return w, h, bpp, rows


def png_write(path, w, h, rgb):
    def chunk(t, data):
        return struct.pack('>I', len(data)) + t + data + struct.pack('>I', zlib.crc32(t + data))

    raw = b''.join(b'\0' + bytes(rgb[y * w * 3:(y + 1) * w * 3]) for y in range(h))
    with open(path, 'wb') as f:
        f.write(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 2, 0, 0, 0)) +
                chunk(b'IDAT', zlib.compress(raw, 6)) + chunk(b'IEND', b''))


def smooth_compare(job):
    name, ref, cur, rects, out = job
    if not os.path.exists(ref) or not os.path.exists(cur):
        return {'name': name, 'share': 1.0, 'screens': [], 'pass': False, 'note': 'missing image'}
    w, h, bpp, a = png_read(cur)
    rw, rh, rbpp, b = png_read(ref)
    if (w, h, bpp) != (rw, rh, rbpp):
        return {'name': name, 'share': 1.0, 'screens': [], 'pass': False, 'note': f'size {w}x{h} vs {rw}x{rh}'}
    tol, cell = SMOOTH_PIXEL_TOL, 16
    cw, ch = w // cell + 1, h // cell + 1
    cells = [0] * (cw * ch)
    total = 0

    def near(row, x, p):
        k = x * bpp
        return (abs(row[k] - p[0]) <= tol and abs(row[k + 1] - p[1]) <= tol and abs(row[k + 2] - p[2]) <= tol)

    for y in range(h):
        ra, rb = a[y], b[y]
        if ra == rb:
            continue
        up, down = b[max(y - 1, 0)], b[min(y + 1, h - 1)]
        for x in range(w):
            k = x * bpp
            p = (ra[k], ra[k + 1], ra[k + 2])
            if abs(p[0] - rb[k]) <= tol and abs(p[1] - rb[k + 1]) <= tol and abs(p[2] - rb[k + 2]) <= tol:
                continue
            if near(rb, max(x - 1, 0), p) or near(rb, min(x + 1, w - 1), p) or near(up, x, p) or near(down, x, p):
                continue
            total += 1
            cells[(y // cell) * cw + x // cell] += 1

    share = total / (w * h)
    screens = []
    if total:
        sums = [0] * ((cw + 1) * (ch + 1))
        for j in range(ch):
            for i in range(cw):
                sums[(j + 1) * (cw + 1) + i + 1] = (cells[j * cw + i] + sums[j * (cw + 1) + i + 1] +
                                                    sums[(j + 1) * (cw + 1) + i] - sums[j * (cw + 1) + i])
        for id_, _, x, y, rw_, rh_ in rects:
            x0, y0 = max(int(x) // cell, 0), max(int(y) // cell, 0)
            x1, y1 = min(int(x + rw_) // cell + 1, cw), min(int(y + rh_) // cell + 1, ch)
            if x0 >= x1 or y0 >= y1:
                continue
            n = sums[y1 * (cw + 1) + x1] - sums[y0 * (cw + 1) + x1] - sums[y1 * (cw + 1) + x0] + sums[y0 * (cw + 1) + x0]
            area = max((x1 - x0) * (y1 - y0) * cell * cell, 1)
            if n:
                screens.append((id_, min(n / area, 1.0)))
        screens.sort(key=lambda e: -e[1])
        step = 4
        dw, dh = w // step, h // step
        rgb = bytearray(dw * dh * 3)
        for y in range(dh):
            row = b[y * step]
            for x in range(dw):
                k = x * step * bpp
                g = (row[k] + row[k + 1] + row[k + 2]) // 6
                bad = cells[(y * step // cell) * cw + x * step // cell] > 0
                rgb[(y * dw + x) * 3:(y * dw + x) * 3 + 3] = bytes((255, 40, 40) if bad else (g, g, g))
        png_write(out, dw, dh, rgb)
    return {'name': name, 'share': share, 'screens': screens[:12], 'pass': share <= SMOOTH_SHOT_SHARE,
            'diff': out if total else None}


def smooth_shots(cfg, d, pages, views):
    os.makedirs(f'{d}/shots', exist_ok=True)
    geo = smooth_geometry(cfg.source)
    steps = [f'open:{SMOOTH_PROJECT}', 'idle:20']
    names = []
    for key in pages:
        steps += [f'visit:{SMOOTH_PAGES[key]}', f'idle:{25 if key == "big" else 12}']
        mid = geo[SMOOTH_PAGES[key]]['n'] // 2
        for name, cam in SMOOTH_SHOTS:
            path = f'{d}/shots/{key}-{name}.png'
            steps += [cam.format(mid=mid), 'idle:15', 'wait-real:300', f'shot:{path}', 'wait-real:60']
            names.append(f'{key}-{name}')
    steps.append('quit')
    code = smooth_app(cfg, d, steps, views, 900)
    smooth_clean(d)
    if code != 0:
        print(f'quality run exited with {code}, see {d}/app.log')
    return names


def smooth_quality(cfg, d, pages, reference):
    views = cfg.warm
    names = smooth_shots(cfg, d, pages, views)
    rects = smooth_read(f'{d}/trace.tsv')[4]
    if cfg.write_reference:
        os.makedirs(cfg.write_reference, exist_ok=True)
        for name in names:
            shutil.copy(f'{d}/shots/{name}.png', f'{cfg.write_reference}/{name}.png')
        print(f'reference written to {cfg.write_reference}')
        return None
    jobs = [(n, f'{reference}/{n}.png', f'{d}/shots/{n}.png', rects.get(f'{d}/shots/{n}.png', []),
             f'{d}/shots/{n}-diff.png') for n in names]
    with concurrent.futures.ProcessPoolExecutor(max_workers=4) as pool:
        shots = list(pool.map(smooth_compare, jobs))
    shots.sort(key=lambda s: -s['share'])
    return {'reference': reference, 'shots': shots, 'pass': all(s['pass'] for s in shots)}


def smooth_lock(root):
    path = f'{root}/smooth.lock'
    if os.path.exists(path):
        try:
            os.kill(int(open(path).read()), 0)
            sys.exit(f'another gate is running ({path})')
        except (OSError, ValueError):
            os.remove(path)
    with open(path, 'w') as f:
        f.write(str(os.getpid()))
    return path


def smooth_args(root, binary, argv):
    ap = argparse.ArgumentParser(prog='tools/profile smooth')
    ap.add_argument('--full', action='store_true', help='every page, cache and scenario, 3 repeats, quality check')
    ap.add_argument('--pages', help='small,medium,big')
    ap.add_argument('--cache', help='warm,cold')
    ap.add_argument('--scenarios', help='open,idle,pan,zoom,revisit,session,first (open always runs; first opens each page cold right after the project; session replays a user session across pages, projects, zooms and select all)')
    ap.add_argument('--repeat', type=int)
    ap.add_argument('--hz', type=float, help='schedule frames for this refresh rate instead of the display one')
    ap.add_argument('--reference', help='compare settled screenshots with this directory')
    ap.add_argument('--write-reference', help='write settled screenshots to this directory and stop')
    ap.add_argument('--no-quality', action='store_true')
    ap.add_argument('--quality-only', action='store_true', help='only compare screenshots with --reference')
    ap.add_argument('--out', help='also copy summary.json and summary.md here')
    ap.add_argument('--name', default='')
    ap.add_argument('--fixture', choices=sorted(SMOOTH_FIXTURES), default='stress',
                    help='stress: repeated log-viewer screens; realistic: varied screens, images and fonts')
    a = ap.parse_args(argv)
    a.root, a.bin = root, binary
    a.state = os.environ.get('SMOOTH_STATE', os.path.dirname(os.path.abspath(root)))
    smooth_use(a, a.fixture)
    pick = lambda v, dflt: v.split(',') if v else list(dflt)
    if a.full:
        a.pages, a.cache = pick(a.pages, SMOOTH_PAGES), pick(a.cache, ('warm', 'cold'))
        a.scenarios, a.repeat = pick(a.scenarios, SMOOTH_SCENARIOS), a.repeat or 3
        if not a.reference and not a.no_quality and os.path.isdir(a.default_reference):
            a.reference = a.default_reference
    else:
        a.pages, a.cache = pick(a.pages, ('medium',)), pick(a.cache, ('warm',))
        a.scenarios, a.repeat = pick(a.scenarios, SMOOTH_SCENARIOS), a.repeat or 1
    for v, known in ((a.pages, SMOOTH_PAGES), (a.cache, ('warm', 'cold')), (a.scenarios, SMOOTH_SCENARIOS)):
        for x in v:
            if x not in known:
                ap.error(f'unknown value {x}')
    return a


def smooth(root, binary, argv):
    cfg = smooth_args(root, binary, argv)
    for f in (cfg.source, cfg.warm):
        if not os.path.exists(f):
            sys.exit(f'{f} is missing, run tools/profile smooth-fixture --fixture {cfg.fixture}')
    lock = smooth_lock(root)
    stamp = datetime.datetime.now().strftime('%Y%m%d-%H%M%S')
    d = f'{root}/smooth-{"" if cfg.fixture == "stress" else cfg.fixture + "-"}{cfg.name + "-" if cfg.name else ""}{stamp}'
    os.makedirs(d)
    try:
        if cfg.write_reference:
            smooth_quality(cfg, f'{d}/quality', cfg.pages, None)
            return 0
        geo = smooth_geometry(cfg.source)
        groups, hz, failed = {}, 0.0, []
        started = time.time()
        if cfg.quality_only and not cfg.reference:
            sys.exit('--quality-only needs --reference')
        for key in ([] if cfg.quality_only else cfg.pages):
            if 'first' in cfg.scenarios:
                runs = []
                for n in range(cfg.repeat):
                    rd = f'{d}/{key}-first-{n}'
                    t0 = time.time()
                    code = smooth_app(cfg, rd, smooth_first_steps(key), None, 600)
                    smooth_clean(rd)
                    print(f'{key}/first run {n + 1}/{cfg.repeat}: {time.time() - t0:.0f} s, exit {code}', flush=True)
                    if code != 0:
                        failed.append(f'{key}/first/{n}: exit {code}')
                    run = smooth_run_metrics(f'{rd}/trace.tsv')
                    hz = hz or run['hz']
                    runs.append(run)
                groups[f'{key}/first'] = smooth_group(runs, hz)
            if set(cfg.scenarios) == {'first'}:
                continue
            steps = smooth_steps(key, geo[SMOOTH_PAGES[key]], cfg.scenarios)
            for cache in cfg.cache:
                runs = []
                for n in range(cfg.repeat):
                    rd = f'{d}/{key}-{cache}-{n}'
                    views = cfg.warm if cache == 'warm' else None
                    t0 = time.time()
                    code = smooth_app(cfg, rd, steps, views, 600)
                    smooth_clean(rd)
                    print(f'{key}/{cache} run {n + 1}/{cfg.repeat}: {time.time() - t0:.0f} s, exit {code}', flush=True)
                    if code != 0:
                        failed.append(f'{key}/{cache}/{n}: exit {code}')
                    run = smooth_run_metrics(f'{rd}/trace.tsv')
                    hz = hz or run['hz']
                    runs.append(run)
                groups[f'{key}/{cache}'] = smooth_group(runs, hz)
        criteria = smooth_criteria(groups, hz)
        summary = {'name': cfg.name or stamp, 'fixture': cfg.fixture, 'dir': d, 'bin': cfg.bin, 'hz': hz, 'repeat': cfg.repeat,
                   'pages': cfg.pages, 'cache': cfg.cache, 'scenarios': cfg.scenarios, 'seconds': time.time() - started,
                   'failed_runs': failed, 'groups': groups, 'criteria': criteria}
        ok = not failed and all(c['pass'] for c in criteria)
        if cfg.reference and not cfg.no_quality:
            q = smooth_quality(cfg, f'{d}/quality', cfg.pages, cfg.reference)
            summary['quality'] = q
            ok = ok and q['pass']
        summary['pass'] = ok
        with open(f'{d}/summary.json', 'w') as f:
            json.dump(summary, f, indent=1)
        md = smooth_markdown(summary)
        with open(f'{d}/summary.md', 'w') as f:
            f.write(md)
        if cfg.out:
            os.makedirs(cfg.out, exist_ok=True)
            shutil.copy(f'{d}/summary.json', cfg.out)
            shutil.copy(f'{d}/summary.md', cfg.out)
        for c in criteria:
            print(f"{'PASS' if c['pass'] else 'FAIL'}  {c['where']:<22} {c['criterion']:<26} "
                  f"{smooth_fmt(c['value'], 2):>10}  (limit {c['limit']})")
        if summary.get('quality'):
            for s in summary['quality']['shots']:
                print(f"{'PASS' if s['pass'] else 'FAIL'}  quality {s['name']:<16} {100 * s['share']:.3f}% differ"
                      + (f"  {s.get('diff')}" if s.get('diff') else ''))
        for f in failed:
            print('FAIL  run', f)
        print(f"{'PASS' if ok else 'FAIL'}: {d}/summary.md")
        return 0 if ok else 1
    finally:
        for sub, _, _ in os.walk(d):
            smooth_clean(sub)
        os.remove(lock)


def smooth_rows(db_views, db, page):
    ids = subprocess.run(['sqlite3', f'file:{db}?immutable=1',
                          f"select id from frames where page = (select id from pages where name = '{page}')"],
                         capture_output=True, text=True, check=True).stdout.split()
    have = subprocess.run(['sqlite3', f'file:{db_views}?immutable=1', 'select frame from frame_views'],
                          capture_output=True, text=True, check=True).stdout.split()
    have = set(have)
    return sum(1 for i in ids if i in have), len(ids)


def smooth_fixture(root, binary, argv):
    ap = argparse.ArgumentParser(prog='tools/profile smooth-fixture')
    ap.add_argument('src', nargs='?', default='tmp/dev.db')
    ap.add_argument('--fixture', choices=sorted(SMOOTH_FIXTURES), default='stress')
    cfg = ap.parse_args(argv)
    cfg.root, cfg.bin = root, binary
    cfg.state = os.environ.get('SMOOTH_STATE', os.path.dirname(os.path.abspath(root)))
    smooth_use(cfg, cfg.fixture)
    os.makedirs(cfg.db, exist_ok=True)
    src = cfg.src
    smooth_disk(cfg.db)
    source = cfg.source
    if not os.path.exists(source) and cfg.fixture != 'stress':
        sys.exit(f'{source} is missing, generate it first')
    seed = f'{cfg.db}/views.seed'
    if not os.path.exists(source):
        subprocess.run(['sqlite3', '-readonly', src, f'.backup {source}'], check=True)
        subprocess.run(['sqlite3', source, "DELETE FROM prefs WHERE key IN ('perf', 'project');"
                        "UPDATE pages SET cam_x = NULL, cam_y = NULL, zoom = NULL;"
                        f"UPDATE projects SET page = (SELECT id FROM pages WHERE name = '{SMOOTH_LANDING}') "
                        f"WHERE name = '{SMOOTH_PROJECT}'; PRAGMA wal_checkpoint(TRUNCATE);"],
                       check=True, stdout=subprocess.DEVNULL)
        for suffix in ('-wal', '-shm'):
            if os.path.exists(source + suffix):
                os.remove(source + suffix)
    if cfg.fixture == 'stress' and not os.path.exists(seed):
        if os.path.exists(f'{src}.views'):
            subprocess.run(['sqlite3', '-readonly', f'{src}.views', f'.backup {seed}'], check=True)
    warm = cfg.warm
    if os.path.exists(warm):
        os.chmod(warm, 0o644)
        current = warm
    else:
        current = seed if os.path.exists(seed) else None
    d = f'{root}/fixture'
    best = -1
    for attempt in range(6):
        shutil.rmtree(d, ignore_errors=True)
        steps = [f'open:{SMOOTH_PROJECT}', 'idle:20']
        for key, page in SMOOTH_PAGES.items():
            steps += [f'visit:{page}', 'camfit:0.5,0.5,1', 'idle:60']
            if key == 'big':
                for u in (0.17, 0.5, 0.83):
                    for v in (0.2, 0.5, 0.8):
                        steps += [f'camfit:{u},{v},1', 'idle:45']
        steps.append('quit')
        code = smooth_app(cfg, d, steps, current, 1800)
        out = f'{d}/profile.db.views'
        subprocess.run(['sqlite3', out, 'PRAGMA wal_checkpoint(TRUNCATE);'], check=True, stdout=subprocess.DEVNULL)
        smooth_clone(out, f'{cfg.db}/warm.next')
        for suffix in ('-wal', '-shm'):
            if os.path.exists(out + suffix):
                os.remove(out + suffix)
        os.replace(f'{cfg.db}/warm.next', warm)
        current = warm
        counts = {k: smooth_rows(warm, source, p) for k, p in SMOOTH_PAGES.items()}
        total = sum(c[0] for c in counts.values())
        print(f'pass {attempt + 1}: exit {code}, ' + ', '.join(f'{k} {a}/{b}' for k, (a, b) in counts.items()), flush=True)
        smooth_clean(d)
        if all(a == b for a, b in counts.values()) or total <= best:
            break
        best = total
    os.chmod(source, 0o444)
    os.chmod(warm, 0o444)
    print(f'fixtures in {cfg.db}')


if __name__ == '__main__':
    cmd, args = sys.argv[1], sys.argv[2:]
    if cmd == 'cpu':
        cpu(args[0], *map(float, args[1:3]))
    elif cmd == 'tree':
        tree(args[0], args[1], float(args[2]) if len(args) > 2 else 0.0, int(args[3]) if len(args) > 3 else 4)
    elif cmd == 'lines':
        lines(args[0], args[1], float(args[2]) if len(args) > 2 else 0.0)
    elif cmd == 'mem':
        mem(args[0])
    elif cmd == 'spikes':
        spikes(args[0], float(args[1]) if len(args) > 1 else 8.0, args[2] if len(args) > 2 else None)
    elif cmd == 'steps':
        expand(args)
    elif cmd == 'plan':
        plan(args[0].split(';'), args[1])
    elif cmd == 'report':
        report(args[0])
    elif cmd == 'smooth':
        sys.exit(smooth(args[0], args[1], args[2:]))
    elif cmd == 'smooth-fixture':
        smooth_fixture(args[0], args[1], args[2:])
