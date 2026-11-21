package designobo

import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "db"
import d "design"
import r "render"

with_children :: proc(ids: []string) -> []string {
	out := make([dynamic]string, frame_alloc())
	seen := make(map[i64]bool, allocator = frame_alloc())
	queue := make([dynamic]i64, frame_alloc())

	for id in ids {
		fid := key_frame(id)
		if !strings.has_suffix(id, "-0") || fid == 0 {
			append(&out, id)
			continue
		}
		if seen[fid] do continue
		seen[fid] = true
		append(&out, id)
		append(&queue, fid)
	}

	for i := 0; i < len(queue); i += 1 {
		for f in app.frames do if f.parent == queue[i] && !seen[f.id] {
			seen[f.id] = true
			append(&queue, f.id)
			append(&out, frame_key(f.id))
		}
	}

	return out[:]
}

frame_rect :: proc(id: i64) -> ([4]f64, bool) {
	return r.node_world_rect(frame_key(id))
}

adopt_into_sections :: proc(ids: []string) {
	moved := make(map[i64]bool, allocator = frame_alloc())
	for id in ids do moved[key_frame(id)] = true

	tx_begin()
	defer tx_commit()

	for id in ids {
		f := find_design(app.designs, key_frame(id))
		if f == nil || is_section(f) || moved[f.parent] do continue
		if parent := find_design(app.designs, f.parent); parent != nil && !is_section(parent) do continue

		b := frame_rect(f.id) or_continue
		cx, cy := b[0] + b[2] / 2, b[1] + b[3] / 2
		into: i64
		for s in app.frames {
			if !is_section(s) || s.id == f.id do continue
			sb := frame_rect(s.id) or_continue
			if cx >= sb[0] && cx <= sb[0] + sb[2] && cy >= sb[1] && cy <= sb[1] + sb[3] do into = s.id
		}

		if into != f.parent {
			tx_touch(f.id)
			f.parent = into
		}
	}
}

Route :: struct {
	pts:       [dynamic][2]f64,
	label_pts: [][2]f64,
	label_at:  [2]f64,
	ok:        bool,
	dot:       bool,
}

arrow_color :: proc(name: string) -> r.Color {
	light := r.canvas_light()
	switch name {
	case "blue":
		return light ? {0x1f, 0x6f, 0xd6, 255} : {0x5a, 0xae, 0xff, 255}
	case "gray":
		return light ? {0x80, 0x85, 0x8f, 255} : {0x8a, 0x90, 0x9b, 255}
	case "red":
		return light ? {0xd1, 0x36, 0x36, 255} : {0xff, 0x6b, 0x6b, 255}
	case "green":
		return light ? {0x1a, 0x8f, 0x5a, 255} : {0x4c, 0xc3, 0x8a, 255}
	case "amber":
		return light ? {0xb4, 0x6a, 0x00, 255} : {0xf5, 0xb0, 0x3c, 255}
	}
	return light ? {0x2b, 0x2e, 0x34, 255} : {0xd5, 0xd8, 0xde, 255}
}

@(private = "file")
side_point :: proc(b: [4]f64, side: string, along: f64) -> [2]f64 {
	switch side {
	case "left":
		return {b[0], along}
	case "top":
		return {along, b[1]}
	case "bottom":
		return {along, b[1] + b[3]}
	}
	return {b[0] + b[2], along}
}

@(private = "file")
side_dir :: proc(side: string) -> [2]f64 {
	switch side {
	case "left":
		return {-1, 0}
	case "top":
		return {0, -1}
	case "bottom":
		return {0, 1}
	}
	return {1, 0}
}

@(private = "file")
horizontal_side :: proc(side: string) -> bool {
	return side == "left" || side == "right"
}

@(private = "file")
has_caption :: proc(id: i64) -> bool {
	for f in app.frames do if f.parent == id && f.kind == "note" do return true
	return false
}

route_arrow :: proc(a: db.Arrow) -> (rt: Route) {
	rt.pts = make([dynamic][2]f64, frame_alloc())

	af, aok := frame_rect(a.from_frame)
	bf, bok := frame_rect(a.to_frame)
	if !aok || !bok do return
	an, bn := af, bf
	if a.from_node != "" {
		if b, ok := r.node_world_rect(a.from_node); ok {
			an = b
			rt.dot = true
		}
	}
	if a.to_node != "" {
		if b, ok := r.node_world_rect(a.to_node); ok do bn = b
	}

	fs, ts := a.from_side, a.to_side
	if fs == "" || ts == "" {
		auto_from, auto_to := "right", "left"
		switch {
		case bf[0] >= af[0] + af[2]:
			auto_from, auto_to = "right", "left"
		case bf[0] + bf[2] <= af[0]:
			auto_from, auto_to = "left", "right"
		case bf[1] >= af[1] + af[3] && bf[1] - (af[1] + af[3]) >= 160 && !has_caption(a.from_frame) && !rt.dot:
			auto_from, auto_to = "bottom", "top"
		case bf[1] + bf[3] <= af[1] && af[1] - (bf[1] + bf[3]) >= 160 && !has_caption(a.to_frame) && !rt.dot:
			auto_from, auto_to = "top", "bottom"
		case:
			auto_from, auto_to = "right", "right"
		}
		if fs == "" do fs = auto_from
		if ts == "" do ts = auto_to
	}

	z := r.st.cam.zoom
	fa, ta: f64
	lo, hi: f64
	pointer := a.heads == "dot"
	if horizontal_side(fs) {
		fa = an[1] + an[3] / 2
		lo, hi = max(an[1], bn[1]), min(an[1] + an[3], bn[1] + bn[3])
		if !rt.dot && hi > lo do fa = (lo + hi) / 2
		if !rt.dot && hi <= lo && !pointer do fa += (bn[1] > an[1] ? 1 : -1) * an[3] / 4
		if pointer do fa = an[1] + min(an[3] / 2, 64)
	} else {
		fa = an[0] + an[2] / 2
		lo, hi = max(an[0], bn[0]), min(an[0] + an[2], bn[0] + bn[2])
		lower := fs == "bottom" ? a.to_frame : a.from_frame
		if lb, ok := r.frame_label_span(frame_key(lower)); ok && lb.x1 + 24 / z < hi do lo = max(lo, lb.x1 + 24 / z)
		if hi > lo do fa = (lo + hi) / 2
	}

	k, n := 0, 0
	for o in app.arrows {
		if !(o.from_frame == a.from_frame && o.to_frame == a.to_frame || o.from_frame == a.to_frame && o.to_frame == a.from_frame) do continue
		n += 1
		if o.id < a.id do k += 1
	}
	off := 0.0
	if n > 1 && !rt.dot {
		spread := max(40, 56 / z)
		if hi > lo do spread = min(spread, (hi - lo) / f64(n))
		else do spread = min(spread, (horizontal_side(fs) ? an[3] : an[2]) / 4 / f64(n))
		off = (f64(k) - f64(n - 1) / 2) * spread
		fa += off
	}

	if horizontal_side(ts) {
		ta = bn[1] + bn[3] / 2
		if horizontal_side(fs) && fa >= bn[1] && fa <= bn[1] + bn[3] do ta = fa
		else if !pointer && (an[1] + an[3] <= bn[1] || bn[1] + bn[3] <= an[1]) do ta += (an[1] > bn[1] ? 1 : -1) * bn[3] / 4 + off
	} else {
		ta = bn[0] + bn[2] / 2
		if !horizontal_side(fs) && fa >= bn[0] && fa <= bn[0] + bn[2] do ta = fa
	}

	p0 := side_point(an, fs, fa)
	p1 := side_point(bn, ts, ta)
	d0, d1 := side_dir(fs), side_dir(ts)

	rail := max(120, 40 / z)
	append(&rt.pts, p0)

	switch {
	case fs == "right" && ts == "left" && p1.x > p0.x, fs == "left" && ts == "right" && p1.x < p0.x:
		if p0.y != p1.y {
			mx := (p0.x + p1.x) / 2
			if rt.dot do mx = (af[0] + af[2] + bf[0]) / 2 if fs == "right" else (af[0] + bf[0] + bf[2]) / 2
			mx += (p1.y - p0.y) * (p1.x - p0.x) > 0 ? -off : off
			if pointer {
				pk, pn := 0, 0
				for o in app.arrows {
					if o.heads != "dot" || o.to_frame != a.to_frame do continue
					pn += 1
					if of, ok := frame_rect(o.from_frame); ok && (of[1] < af[1] || of[1] == af[1] && o.id < a.id) do pk += 1
				}
				t := f64(pk + 1) / f64(pn + 1)
				mx =
					bf[0] + bf[2] + (af[0] - bf[0] - bf[2]) * t if fs == "left" else af[0] + af[2] + (bf[0] - af[0] - af[2]) * t
			}
			append(&rt.pts, [2]f64{mx, p0.y}, [2]f64{mx, p1.y})
		}
	case fs == "bottom" && ts == "top" && p1.y > p0.y, fs == "top" && ts == "bottom" && p1.y < p0.y:
		if p0.x != p1.x {
			my := (p0.y + p1.y) / 2
			append(&rt.pts, [2]f64{p0.x, my}, [2]f64{p1.x, my})
		}
	case fs == ts && horizontal_side(fs):
		x := fs == "right" ? max(af[0] + af[2], bf[0] + bf[2]) + rail : min(af[0], bf[0]) - rail
		append(&rt.pts, [2]f64{x, p0.y}, [2]f64{x, p1.y})
	case fs == ts:
		y := fs == "bottom" ? max(af[1] + af[3], bf[1] + bf[3]) + rail : min(af[1], bf[1]) - rail
		append(&rt.pts, [2]f64{p0.x, y}, [2]f64{p1.x, y})
	case:
		stub := max(60, 24 / z)
		q0 := p0 + d0 * stub
		q1 := p1 + d1 * stub
		append(&rt.pts, q0)
		if horizontal_side(fs) do append(&rt.pts, [2]f64{q1.x, q0.y})
		else do append(&rt.pts, [2]f64{q0.x, q1.y})
		append(&rt.pts, q1)
	}
	append(&rt.pts, p1)

	t := 0.5
	if n > 1 {
		t = f64(k + 1) / f64(n + 1)
		if p1.x < p0.x || p1.y < p0.y do t = 1 - t
	}
	rt.label_pts = rt.pts[:]
	if rt.dot && len(rt.pts) >= 2 {
		lp := slice.clone(rt.pts[:], frame_alloc())
		if horizontal_side(fs) do lp[0].x = fs == "right" ? af[0] + af[2] : af[0]
		else do lp[0].y = fs == "bottom" ? af[1] + af[3] : af[1]
		rt.label_pts = lp
	}
	rt.label_at = path_middle(rt.label_pts, t)
	rt.ok = true
	return
}

label_fits :: proc(text: string, pts: [][2]f64, pos: [2]f64) -> bool {
	best, at := -1.0, 0
	for i in 0 ..< len(pts) - 1 {
		n := abs(pts[i + 1].x - pts[i].x) + abs(pts[i + 1].y - pts[i].y)
		if n > best do best, at = n, i
	}
	need := r.arrow_label_w(text)
	if abs(pts[at + 1].x - pts[at].x) < abs(pts[at + 1].y - pts[at].y) do need = r.arrow_label_h(text)
	if best * r.st.cam.zoom < need + 24 do return false
	z := r.st.cam.zoom
	w, h := r.arrow_label_w(text) / z, r.arrow_label_h(text) / z
	lb := [4]f64{pos.x - w / 2, pos.y - h / 2, w, h}
	for f in app.frames {
		if is_section(f) do continue
		fb := frame_rect(f.id) or_continue
		ow, oh := overlap(lb, fb)
		if ow > 0 && oh > 0 do return false
	}
	return true
}

path_middle :: proc(pts: [][2]f64, t := 0.5) -> [2]f64 {
	best, at := -1.0, 0
	for i in 0 ..< len(pts) - 1 {
		n := abs(pts[i + 1].x - pts[i].x) + abs(pts[i + 1].y - pts[i].y)
		if n > best do best, at = n, i
	}
	return pts[at] + (pts[at + 1] - pts[at]) * t
}

draw_board_arrows :: proc() {
	if app.screen != .Editor || len(app.arrows) == 0 do return
	r.arrow_gaps_begin()
	labels := make([dynamic]Board_Label, context.temp_allocator)
	for a in app.arrows {
		if find_design(app.designs, a.from_frame) == nil || find_design(app.designs, a.to_frame) == nil do continue
		rt := route_arrow(a)
		if !rt.ok do continue
		r.draw_arrow(
			{
				pts = rt.pts[:],
				color = arrow_color(a.color),
				dashed = a.dashed,
				head_end = a.heads == "end" || a.heads == "both" || a.heads == "",
				head_start = a.heads == "start" || a.heads == "both",
				dot_start = rt.dot,
				dot_end = a.heads == "dot",
			},
		)
		if a.label != "" && label_fits(a.label, rt.label_pts, rt.label_at) do append(&labels, Board_Label{a.label, rt.label_at, arrow_color(a.color)})
	}
	for l in labels do r.arrow_label(l.text, r.dev_x(l.at.x), r.dev_y(l.at.y), l.color)
}

Board_Label :: struct {
	text:  string,
	at:    [2]f64,
	color: r.Color,
}

open_board :: proc(page: i64) -> bool {
	project, ok := db.page_project(page)
	if !ok do return false

	app.bare, app.board = true, true
	open_project(project, page)
	app.focus = true
	app.comments_open = false
	clear_selection()
	board_fit()
	return true
}

board_fit :: proc(only := "") {
	r.st.css_w, r.st.css_h = plat.w, plat.h
	r.st.dirty = true
	if only == "" {
		r.camera_fit_all(48)
		return
	}

	keys := make([dynamic]string, frame_alloc())
	for part in strings.split(only, ",", frame_alloc()) {
		id, ok := strconv.parse_i64(strings.trim_space(part))
		if ok do append(&keys, frame_key(id))
	}
	x0, y0, x1, y1 := math.F64_MAX, math.F64_MAX, -math.F64_MAX, -math.F64_MAX
	for k in with_children(keys[:]) {
		b := r.node_world_rect(k) or_continue
		x0, y0 = min(x0, b[0]), min(y0, b[1] - 24)
		x1, y1 = max(x1, b[0] + b[2]), max(y1, b[1] + b[3])
	}
	if x1 < x0 {
		r.camera_fit_all(48)
		return
	}
	r.camera_fit_box(x0, y0, x1, y1, 48)
}

board_boxes :: proc(arg: string) -> bool {
	out, _, extra := strings.partition(arg, "@")
	b := strings.builder_make(frame_alloc())
	for f in app.frames {
		box := frame_rect(f.id) or_continue
		head := 0.0
		if is_section(f) && r.node_children(frame_key(f.id)) > 0 {
			kids := strings.split(strings.clone(string(r.st.ed.out[:]), frame_alloc()), "\n", frame_alloc())
			for k in kids {
				kb := r.node_world_rect(k) or_continue
				head = max(head, kb[1] + kb[3] - box[1])
			}
		}
		fmt.sbprintf(
			&b,
			"%d %s %.2f %.2f %.2f %.2f %.2f\n",
			f.id,
			f.kind == "" ? "design" : f.kind,
			box[0],
			box[1],
			box[2],
			box[3],
			head,
		)
	}
	for key in strings.split(extra, ",", frame_alloc()) {
		if key == "" do continue
		nb := r.node_world_rect(key) or_continue
		fmt.sbprintf(&b, "node %s %.2f %.2f %.2f %.2f\n", key, nb[0], nb[1], nb[2], nb[3])
	}
	for a in app.arrows {
		for key in ([]string{a.from_node, a.to_node}) {
			if key == "" do continue
			nb := r.node_world_rect(key) or_continue
			fmt.sbprintf(&b, "node %s %.2f %.2f %.2f %.2f\n", key, nb[0], nb[1], nb[2], nb[3])
		}
	}
	return os.write_entire_file(out, transmute([]u8)strings.to_string(b)) == nil
}

Board_Item :: struct {
	f:   ^Design,
	box: [4]f64,
}

@(private = "file")
overlap :: proc(a, b: [4]f64) -> (w, h: f64) {
	w = min(a[0] + a[2], b[0] + b[2]) - max(a[0], b[0])
	h = min(a[1] + a[3], b[1] + b[3]) - max(a[1], b[1])
	return max(w, 0), max(h, 0)
}

@(private = "file")
inside :: proc(a, b: [4]f64) -> bool {
	return(
		a[0] >= b[0] - 0.5 &&
		a[1] >= b[1] - 0.5 &&
		a[0] + a[2] <= b[0] + b[2] + 0.5 &&
		a[1] + a[3] <= b[1] + b[3] + 0.5 \
	)
}

@(private = "file")
segment_hits :: proc(p, q: [2]f64, b: [4]f64) -> bool {
	x0, x1 := min(p.x, q.x), max(p.x, q.x)
	y0, y1 := min(p.y, q.y), max(p.y, q.y)
	return x1 > b[0] + 1 && x0 < b[0] + b[2] - 1 && y1 > b[1] + 1 && y0 < b[1] + b[3] - 1
}

@(private = "file")
item_name :: proc(f: ^Design) -> string {
	kind := f.kind == "" ? "design" : f.kind
	if kind == "design" do kind = "frame"
	return tprintf("%s %d %q", kind, f.id, f.name)
}

@(private = "file")
related :: proc(a, b: ^Design) -> bool {
	for f := a; f != nil; f = find_design(app.designs, f.parent) {
		if f.parent == b.id do return true
		if f.parent == 0 || f.parent == f.id do break
	}
	for f := b; f != nil; f = find_design(app.designs, f.parent) {
		if f.parent == a.id do return true
		if f.parent == 0 || f.parent == f.id do break
	}
	return false
}

BOARD_GAP :: 120.0

move_hint :: proc(a, c: Board_Item, vertical: bool) -> string {
	first, second := a, c
	if vertical && c.box[1] < a.box[1] || !vertical && c.box[0] < a.box[0] do first, second = c, a
	return tprintf("move %d %s %d", second.f.id, vertical ? "-below" : "-right-of", first.f.id)
}

Arrow_Run :: struct {
	name: string,
	pts:  [][2]f64,
}

side_by_side :: proc(p, q: [][2]f64, near, long: f64) -> bool {
	for i in 0 ..< len(p) - 1 {
		for j in 0 ..< len(q) - 1 {
			a0, a1, b0, b1 := p[i], p[i + 1], q[j], q[j + 1]
			for k in 0 ..< 2 {
				o := 1 - k
				if abs(a0[k] - a1[k]) > 0.5 || abs(b0[k] - b1[k]) > 0.5 || abs(a0[k] - b0[k]) >= near do continue
				lo := max(min(a0[o], a1[o]), min(b0[o], b1[o]))
				hi := min(max(a0[o], a1[o]), max(b0[o], b1[o]))
				if hi - lo > long do return true
			}
		}
	}
	return false
}

board_issues :: proc(out: string) -> bool {
	b := strings.builder_make(frame_alloc())
	z := r.st.cam.zoom

	items := make([dynamic]Board_Item, frame_alloc())
	for f in app.frames {
		box := frame_rect(f.id) or_continue
		append(&items, Board_Item{f, box})
	}

	x0, y0, x1, y1 := math.F64_MAX, math.F64_MAX, -math.F64_MAX, -math.F64_MAX
	for it in items {
		x0, y0 = min(x0, it.box[0]), min(y0, it.box[1])
		x1, y1 = max(x1, it.box[0] + it.box[2]), max(y1, it.box[1] + it.box[3])
	}
	if len(items) > 0 {
		fmt.sbprintf(
			&b,
			"page: %d frames, %d arrows, %.0fx%.0f at %.0f,%.0f, seen at %.1f%% zoom\n",
			len(items),
			len(app.arrows),
			x1 - x0,
			y1 - y0,
			x0,
			y0,
			z * 100,
		)
	}

	n := 0
	issue :: proc(b: ^strings.Builder, n: ^int, format: string, args: ..any) {
		n^ += 1
		fmt.sbprintf(b, "issue: ")
		fmt.sbprintf(b, format, ..args)
		strings.write_byte(b, '\n')
	}

	for it, i in items {
		for jt in items[i + 1:] {
			a, c := it, jt
			if a.f.parent == 0 && c.f.parent == 0 {
				dx := max(c.box[0] - (a.box[0] + a.box[2]), a.box[0] - (c.box[0] + c.box[2]))
				dy := max(c.box[1] - (a.box[1] + a.box[3]), a.box[1] - (c.box[1] + c.box[3]))
				if gap := max(dx, dy); gap >= 0 && gap < BOARD_GAP {
					issue(
						&b,
						&n,
						"%s and %s are only %.0f apart: leave %.0f or more (%s)",
						item_name(a.f),
						item_name(c.f),
						gap,
						BOARD_GAP,
						move_hint(a, c, dy >= dx),
					)
				}
			}
			if is_section(a.f) || is_section(c.f) {
				s, o := a, c
				if !is_section(s.f) do s, o = c, a
				if is_section(o.f) {
					w, h := overlap(s.box, o.box)
					if w > 0 && h > 0 do issue(&b, &n, "%s and %s overlap by %.0fx%.0f: arrange them apart", item_name(s.f), item_name(o.f), w, h)
					continue
				}
				in_it := related(o.f, s.f)
				w, h := overlap(s.box, o.box)
				if in_it && !inside(o.box, s.box) {
					issue(
						&b,
						&n,
						"%s sticks out of its %s: section %d fits it round its frames again",
						item_name(o.f),
						item_name(s.f),
						s.f.id,
					)
				} else if !in_it && w > 0 && h > 0 {
					issue(
						&b,
						&n,
						"%s lies on %s but isn't in it: section %d -add %d puts it in, or move it off",
						item_name(o.f),
						item_name(s.f),
						s.f.id,
						o.f.id,
					)
				}
				continue
			}

			if a.f.kind == "disc" && a.f.parent == c.f.id || c.f.kind == "disc" && c.f.parent == a.f.id do continue
			w, h := overlap(a.box, c.box)
			if w > 0 && h > 0 {
				issue(
					&b,
					&n,
					"%s and %s overlap by %.0fx%.0f: %s, or arrange them",
					item_name(a.f),
					item_name(c.f),
					w,
					h,
					move_hint(a, c, w >= h),
				)
			}
		}
	}

	for it in items {
		key := frame_key(it.f.id)
		if is_design(it.f) {
			if it.box[2] * z < 80 {
				issue(
					&b,
					&n,
					"%s is %.0f px wide at fit, too small to show its name: make the board more compact",
					item_name(it.f),
					it.box[2] * z,
				)
			} else if !r.frame_label_shown(key) {
				issue(
					&b,
					&n,
					"the name of %s is hidden: something covers the band above it, leave a gap of 40 or more over it",
					item_name(it.f),
				)
			}
			top, bottom, height, cropped, ok := r.frame_content_extent(key)
			if ok && !cropped && bottom > height + 2 {
				issue(
					&b,
					&n,
					"%s cuts off its content %.0f px past its bottom: fit %d",
					item_name(it.f),
					bottom - height,
					it.f.id,
				)
			} else if ok && height >= 900 && height - bottom > max(240, height * 0.3) && top < height * 0.15 {
				issue(
					&b,
					&n,
					"%s has %.0f px of empty space under its content: fit %d",
					item_name(it.f),
					height - bottom,
					it.f.id,
				)
			}
			continue
		}

		lo, hi := r.frame_text_px(key)
		if hi > 0 && hi * f32(z) < 7 {
			issue(
				&b,
				&n,
				"%s reads at %.1f px at fit, too small for anyone to read: give it a bigger role or arrange the board tighter",
				item_name(it.f),
				hi * f32(z),
			)
		} else if lo > 0 && lo * f32(z) < 4 && is_section(it.f) {
			issue(&b, &n, "the description of %s is %.1f px at fit", item_name(it.f), lo * f32(z))
		}

		if it.f.kind == "note" && it.f.parent != 0 {
			p := find_design(app.designs, it.f.parent)
			if p != nil && !is_section(p) {
				pb := frame_rect(p.id) or_continue
				if it.box[1] < pb[1] + pb[3] || it.box[1] > pb[1] + pb[3] + 400 {
					issue(
						&b,
						&n,
						"%s isn't under the frame it captions (%s): caption %d moves it back",
						item_name(it.f),
						item_name(p),
						p.id,
					)
				}
			}
		}
	}

	scales := make(map[i64][dynamic]f64, frame_alloc())
	for it in items {
		k, ok := view_scale(it.f)
		if !ok do continue
		group := it.f.parent
		if p := find_design(app.designs, group); p == nil || !is_section(p) do group = 0
		if group not_in scales do scales[group] = make([dynamic]f64, frame_alloc())
		if !slice.contains(scales[group][:], k) do append(&scales[group], k)
	}
	for group, ks in scales {
		if len(ks) < 2 do continue
		slice.sort(ks[:])
		list := make([dynamic]string, frame_alloc())
		for k in ks do append(&list, tprintf("%g×", k))
		place := "this page"
		if p := find_design(app.designs, group); p != nil do place = item_name(p)
		issue(
			&b,
			&n,
			"the views in %s show their screens at %s: give them one -scale, so the same text reads the same size",
			place,
			strings.join(list[:], ", ", frame_alloc()),
		)
	}

	labels := make([dynamic][4]f64, frame_alloc())
	runs := make([dynamic]Arrow_Run, frame_alloc())
	for a in app.arrows {
		af, bf := find_design(app.designs, a.from_frame), find_design(app.designs, a.to_frame)
		if af == nil || bf == nil {
			issue(
				&b,
				&n,
				"arrow %d has lost an end (frame %d or %d is gone): delete-arrow %d",
				a.id,
				a.from_frame,
				a.to_frame,
				a.id,
			)
			continue
		}
		rt := route_arrow(a)
		if !rt.ok do continue
		name := a.label != "" ? tprintf("arrow %d %q", a.id, a.label) : tprintf("arrow %d", a.id)
		if a.color != "amber" {
			for o in runs {
				if side_by_side(rt.pts[:], o.pts, 16 / z, 48 / z) {
					issue(&b, &n, "%s runs alongside %s: give one of them sides (-from-side, -to-side)", name, o.name)
					break
				}
			}
			append(&runs, Arrow_Run{name, rt.pts[:]})
		}

		for it in items {
			if it.f.id == a.from_frame || it.f.id == a.to_frame || is_section(it.f) do continue
			if related(it.f, af) && it.f.kind == "note" && it.f.parent == af.id do continue
			for i in 0 ..< len(rt.pts) - 1 {
				if i == 0 && rt.dot do continue
				if segment_hits(rt.pts[i], rt.pts[i + 1], it.box) {
					issue(
						&b,
						&n,
						"%s crosses %s: move it out of the way or give the arrow sides (-from-side, -to-side)",
						name,
						item_name(it.f),
					)
					break
				}
			}
		}

		if a.label != "" {
			w := r.arrow_label_w(a.label) / z
			h := r.arrow_label_h(a.label) / z
			lb := [4]f64{rt.label_at.x - w / 2, rt.label_at.y - h / 2, w, h}
			if !label_fits(a.label, rt.label_pts, rt.label_at) {
				issue(
					&b,
					&n,
					"%s's label doesn't show with the whole page on screen: shorten it to a word or two, or move its frames apart",
					name,
				)
				continue
			}
			for o in labels {
				ow, oh := overlap(o, lb)
				if ow > 0 && oh > 0 do issue(&b, &n, "%s's label lies on another arrow's", name)
			}
			for it in items {
				if !is_design(it.f) do continue
				key := frame_key(it.f.id)
				if !r.frame_label_shown(key) do continue
				band := r.frame_label_span(key) or_continue
				ow, oh := overlap(lb, {band.x0, band.y0, band.x1 - band.x0, band.y1 - band.y0})
				if ow > 0 && oh > 0 {
					issue(
						&b,
						&n,
						"%s's label lies on the name of %s: leave a wider gap between the frames, or give the arrow sides (-from-side, -to-side)",
						name,
						item_name(it.f),
					)
				}
			}
			append(&labels, lb)
		}
	}

	if n == 0 do strings.write_string(&b, "no issues\n")
	return os.write_entire_file(out, transmute([]u8)strings.to_string(b)) == nil
}

@(private = "file")
view_scale :: proc(f: ^Design) -> (f64, bool) {
	if !is_design(f) || !read_design(app.designs, f) || f.doc.root == nil || len(f.doc.root.children) != 1 do return 0, false
	inst, ok := f.doc.root.children[0].(^d.Instance)
	if !ok do return 0, false
	for t in inst.base.transforms do if t.kind == .Scale do return math.round(t.x.value * 100) / 100, true
	return 1, true
}
