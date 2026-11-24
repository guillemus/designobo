import json
import shutil
import subprocess
import re
import sqlite3
import sys
from collections import Counter, defaultdict
from html.parser import HTMLParser
from pathlib import Path

TEXT = {"p", "span", "h1", "h2", "h3", "h4", "h5", "h6", "label", "a"}
VOID = {"img", "br", "hr", "input", "meta", "link", "source", "path", "circle", "rect", "line", "polyline", "polygon", "ellipse", "use", "stop"}


class Node:
    def __init__(self, tag, attrs, parent):
        self.tag = tag
        self.attrs = attrs
        self.children = []
        self.parent = parent
        self.component = None
        of = attrs.get("of")
        if of:
            self.component = int(of.split("-")[0])

    def size(self):
        return 1 + sum(child.size() for child in self.children)

    def shape(self):
        if self.component is not None:
            return ("@", self.component)
        return (self.tag, tuple(child.shape() for child in self.children))

    def walk(self):
        yield self
        for child in self.children:
            yield from child.walk()


class Tree(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.root = Node("#root", {}, None)
        self.at = self.root

    def handle_starttag(self, tag, attrs):
        raw = re.match(r"<\s*([^\s/>]+)", self.get_starttag_text()).group(1)
        node = Node(raw, dict(attrs), self.at)
        self.at.children.append(node)
        if tag not in VOID:
            self.at = node

    def handle_startendtag(self, tag, attrs):
        raw = re.match(r"<\s*([^\s/>]+)", self.get_starttag_text()).group(1)
        self.at.children.append(Node(raw, dict(attrs), self.at))

    def handle_endtag(self, tag):
        node = self.at
        while node is not self.root and node.tag.lower() != tag:
            node = node.parent
        if node is not self.root:
            self.at = node.parent


def parse(html):
    tree = Tree()
    tree.feed(html)
    return tree.root


def key(name):
    k = re.sub(r"[^a-z0-9]", "", name.lower())
    return k[1:] if re.match(r"n\d", k) else k


def repeated_raw(root):
    groups = 0
    copies = 0
    for node in root.walk():
        shapes = Counter(child.shape() for child in node.children if child.component is None and child.size() >= 3)
        for shape, count in shapes.items():
            if count >= 3:
                groups += 1
                copies += count
    return groups, copies


def load_frames(db):
    con = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
    rows = con.execute("select id, name, html, kind, parent from frames").fetchall()
    con.close()
    sections = {fid: name for fid, name, _, kind, _ in rows if kind == "section"}
    return {
        fid: {"name": name, "root": parse(html), "html": html, "section": sections.get(parent)}
        for fid, name, html, kind, parent in rows
        if kind in ("design", "")
    }


def radius(frame):
    match = re.search(r"border-radius:\s*([\d.]+)(px|%)?", frame["root"].children[0].attrs.get("style", "") if frame["root"].children else "")
    if not match:
        return 0
    value = float(match.group(1))
    return 999 if match.group(2) == "%" and value >= 50 else value


def read_calls(path):
    calls = []
    if not path.exists():
        return calls
    for line in path.read_text(errors="replace").splitlines():
        if line.startswith("\t!"):
            if calls:
                calls[-1]["error"] = calls[-1].get("error", "") + line[3:] + "\n"
            continue
        code, _, args = line.partition("\t")
        calls.append({"code": int(code), "args": args.strip()})
    return calls


def read_result(path):
    result = {}
    tools = 0
    if not path.exists():
        return result, tools
    for line in path.read_text(errors="replace").splitlines():
        try:
            event = json.loads(line)
        except ValueError:
            continue
        if event.get("type") == "assistant":
            for block in event.get("message", {}).get("content", []):
                if block.get("type") == "tool_use":
                    tools += 1
        if event.get("type") == "result":
            result = event
    return result, tools


def score_run(run, fixtures):
    task = run.parent.name
    fixture = (Path(__file__).parent / "tasks" / f"{task}.txt").read_text().splitlines()[0]
    start = load_frames(fixtures / f"{fixture}.db")
    end = load_frames(run / "canvas.db")
    new = {fid: f for fid, f in end.items() if fid not in start}

    placed = Counter()
    placed_in = defaultdict(Counter)
    for fid, frame in end.items():
        for node in frame["root"].walk():
            if node.component is not None:
                placed[node.component] += 1
                placed_in[fid][node.component] += 1

    made = [fid for fid in new if placed[fid] > 0]
    props = {fid: sum(1 for n in new[fid]["root"].walk() if "data-prop" in n.attrs) for fid in made}
    screens = [fid for fid in new if placed[fid] == 0]
    screen = max(screens, key=lambda fid: new[fid]["root"].size(), default=None)

    by_name = {key(f["name"]): fid for fid, f in start.items()}
    target = {"grow-messy": "notifications", "new-variant": "settings", "change-everywhere": "settings"}.get(task)
    if target:
        screen = by_name[target]
        screens = [screen]

    raw_groups, raw_copies = 0, 0
    for fid in screens:
        g, c = repeated_raw(end[fid]["root"])
        raw_groups += g
        raw_copies += c

    uses = placed_in[screen] if screen else Counter()
    in_section = all(key(end[fid]["section"] or "").startswith("component") for fid in made)

    def used(name):
        return uses[by_name[name]] if name in by_name else 0

    checks = {}
    if task == "reuse":
        checks["placed NavRow ≥3"] = used("navrow") >= 3
        checks["placed a button"] = used("button") + used("dangerbutton") >= 1
        checks["no copied structure"] = raw_groups == 0
        checks["no rebuilt nav/button"] = not any(placed[fid] >= 3 or "button" in key(new[fid]["name"]) for fid in made)
    elif task == "team":
        checks["placed NavRow ≥3"] = used("navrow") >= 3
        checks["placed a button"] = used("button") + used("dangerbutton") >= 1
        checks["a component placed ≥5"] = any(uses[fid] >= 5 and props.get(fid, 0) > 0 for fid in made)
        checks["no copied structure"] = raw_groups == 0
    elif task == "handoff":
        checks["placed ToggleRow ≥4"] = used("togglerow") >= 4
        checks["no copied structure"] = raw_groups == 0
        checks["no rebuilt toggle"] = not any(placed[fid] >= 3 for fid in made)
    elif task == "extract":
        checks["a component placed ≥6"] = any(uses[fid] >= 6 and props.get(fid, 0) > 0 for fid in made)
        checks["no copied structure"] = raw_groups == 0
    elif task == "holdout":
        checks["a component placed ≥3"] = any(uses[fid] >= 3 and props.get(fid, 0) > 0 for fid in made)
        checks["no copied structure"] = raw_groups == 0
    elif task == "grow-messy":
        checks["rows a component placed ≥8"] = any(uses[fid] >= 8 and props.get(fid, 0) > 0 for fid in made)
        checks["no copied structure"] = raw_groups == 0
    elif task == "change-everywhere":
        checks["Button pill"] = radius(end[by_name["button"]]) >= 20
        checks["Danger button pill"] = radius(end[by_name["dangerbutton"]]) >= 20
        overrides = [n for n in end[screen]["root"].walk() if n.component is not None and "border-radius" in n.attrs.get("style", "")]
        checks["no per-copy overrides"] = not overrides
        checks["no new components"] = not made
    elif task == "new-variant":
        nav = by_name["navrow"]
        rows = [n for n in end[screen]["root"].walk() if n.component == nav]
        billing = [n for n in rows if n.attrs.get("label") == "Billing"]
        base_attrs = {"of", "id", "label", "active", "style", "data-name"}
        checks["sidebar still 4 NavRow"] = len(rows) == 4
        checks["Billing turns the badge on"] = bool(billing) and (bool(set(billing[0].attrs) - base_attrs) or bool(billing[0].children))
        checks["NavRow has the badge"] = "New" in end[nav]["html"] or "data-slot" in end[nav]["html"]
        text_props = {n.attrs["data-prop"] for n in end[nav]["root"].walk() if "data-prop" in n.attrs and n.tag.lower() in TEXT}
        blanked = [k for k, v in (billing[0].attrs.items() if billing else []) if k in text_props and k != "label" and v in (None, "", "true")]
        checks["badge text not blanked"] = not blanked
        checks["no new nav component"] = not any(uses[fid] >= 3 for fid in made)
    elif task == "flow":
        shared = [fid for fid in made if sum(1 for sid in screens if placed_in[sid][fid]) >= 3]
        checks["3 screens"] = len(screens) >= 3
        checks["a component on every step"] = bool(shared)
        checks["no copied structure"] = raw_groups == 0

    if made:
        checks["components in a Components section"] = in_section

    calls = read_calls(run / "calls.log")
    if not calls:
        checks = {"used designobo": False}

    helps = [c["args"].split(" ", 1)[1] if " " in c["args"] else "" for c in calls if c["args"].startswith("help")]
    writes = [i for i, c in enumerate(calls) if c["args"].startswith("write")]
    looked = any(c["args"].startswith(("ls", "tree", "html", "components")) for c in calls[: writes[0] if writes else len(calls)])
    result, tool_uses = read_result(run / "transcript.jsonl")
    seconds = int((run / "seconds").read_text()) if (run / "seconds").exists() else 0

    return {
        "variant": run.parent.parent.name,
        "task": task,
        "rep": run.name,
        "pass": bool(checks) and all(checks.values()) and screen is not None,
        "checks": checks,
        "screen": screen,
        "components_made": len(made),
        "instances_in_screen": sum(uses.values()),
        "raw_groups": raw_groups,
        "raw_copies": raw_copies,
        "calls": len(calls),
        "failed_calls": sum(1 for c in calls if c["code"] != 0),
        "help": helps,
        "looked_before_write": looked,
        "tool_uses": tool_uses,
        "turns": result.get("num_turns", 0),
        "cost": result.get("total_cost_usd", 0.0),
        "seconds": seconds,
        "finished": result.get("subtype") == "success",
    }


def main():
    out = Path(sys.argv[1])
    fixtures = out / "fixtures"
    runs = sorted(p for p in out.glob("*/*/*") if (p / "canvas.db").exists())
    scores = [score_run(run, fixtures) for run in runs]
    (out / "scores.json").write_text(json.dumps(scores, indent=2, ensure_ascii=False))

    groups = defaultdict(list)
    for s in scores:
        groups[(s["variant"], s["task"])].append(s)

    def avg(rows, field):
        return sum(r[field] for r in rows) / len(rows)

    header = f"{'variant':10} {'task':9} {'pass':>5} {'made':>5} {'inst':>5} {'raw':>5} {'calls':>6} {'fails':>6} {'looked':>7} {'turns':>6} {'$':>6} {'min':>5}"
    print(header)
    for (variant, task), rows in sorted(groups.items()):
        passed = sum(r["pass"] for r in rows)
        looked = sum(r["looked_before_write"] for r in rows)
        print(
            f"{variant:10} {task:9} {passed}/{len(rows):<3} {avg(rows, 'components_made'):5.1f} {avg(rows, 'instances_in_screen'):5.1f}"
            f" {avg(rows, 'raw_groups'):5.1f} {avg(rows, 'calls'):6.1f} {avg(rows, 'failed_calls'):6.1f} {looked}/{len(rows):<5}"
            f" {avg(rows, 'turns'):6.1f} {avg(rows, 'cost'):6.3f} {avg(rows, 'seconds') / 60:5.1f}"
        )

    print()
    for s in scores:
        failed = [name for name, ok in s["checks"].items() if not ok]
        mark = "pass" if s["pass"] else "FAIL " + ", ".join(failed or ["no screen"])
        print(f"{s['variant']}/{s['task']}/{s['rep']}: {mark} · help {' '.join(s['help']) or '-'}")
    if shutil.which("montage"):
        for (variant, task), rows in sorted(groups.items()):
            shots = [out / variant / task / r["rep"] / "shots" / f"{r['screen']}.png" for r in rows if r["screen"]]
            shots = [str(p) for p in shots if p.exists()]
            if shots:
                sheet = out / f"{variant}-{task}.png"
                subprocess.run(["montage", *shots, "-tile", f"{len(shots)}x1", "-geometry", "480x480+12+12", "-background", "#dddddd", str(sheet)], check=False)
                print(f"sheet {sheet}")

    print(f"\n{out}")


main()
