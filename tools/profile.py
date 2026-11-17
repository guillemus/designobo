import collections
import datetime
import os
import re
import subprocess
import sys
import xml.etree.ElementTree as ET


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
            elif c.tag == 'backtrace':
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


def plan(steps, shots):
    out, group = [], 0
    for i, step in enumerate(steps):
        out.append(step)
        if i + 1 == len(steps) or command(steps[i + 1]) != command(step):
            group += 1
            out.append(f'shot:{shots}/{group:02d}-{command(step)}.png')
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
            shots[id(p)] = p['steps'][0][3].split(':', 1)[1]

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
            common = {'designobo::main', 'designobo::frame'}
            incl = [(name, v) for name, v in p['incl'].most_common(14) if name not in common][:10]
            print('- inclusive: ' + ', '.join(f'{name[:60]} {100 * v / p["cpu"]:.0f}%' for name, v in incl))
        nxt = phases[i + 1] if i + 1 < len(phases) else None
        if nxt is not None and id(nxt) in shots:
            print(f'- shot: {os.path.relpath(shots[id(nxt)], d)}')
        print()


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
    elif cmd == 'plan':
        plan(args[0].split(';'), args[1])
    elif cmd == 'report':
        report(args[0])
