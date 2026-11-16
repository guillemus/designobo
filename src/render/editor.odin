package renderer

import "core:math"
import "core:strings"

// Editing geometry and overlays: picking at Figma's selection depth, keyboard navigation of the
// tree, marquee, frame snapping and resizing, and the selection, measurement and guide
// overlays (dragged and resized layers are in drag.odin). The host only runs the gesture state machine and keeps the selection.

MEASURE_COLOR :: Color{242, 72, 34, 255}
BADGE_TEXT :: Color{255, 255, 255, 255}
HANDLE_PX :: 7.0 // CSS px side of a corner's resize handle
HANDLE_SLOP :: 3.0 // extra CSS px around a handle, and on each side of an edge, that still grabs it
LABEL_ZONE_PX :: 24.0 // CSS px above a frame where its name label is grabbed
LABEL_MIN_PX :: 80.0 // narrower frames draw no label (draw_label)

Editor :: struct {
	marquee: Rect, // CSS px of the canvas; w = h = 0 when none
	measure: bool, // Alt held: distances from the selection
	guides:  [dynamic][4]f64, // snap guides as world segments x0, y0, x1, y1
	out:     [dynamic]u8, // '\n' separated ids for the host (marquee results)
	stack:   [dynamic]u32, // link_parents scratch
	drag:    Node_Drag,
}

Pick_Zone :: enum i32 {
	None,
	Node,
	Label,
	Handle,
	Body, // the empty area of a frame with layers: a click there selects nothing
}

Pick_Flag :: enum u32 {
	Deep, // the deepest node under the point
	Descend, // one level into `from`, toward the point (double-click)
}
Pick_Flags :: bit_set[Pick_Flag;u32]

Nav :: enum i32 {
	Parent,
	First_Child,
	Next,
	Prev,
}

// World rectangle as edges.
Span4 :: struct {
	x0, y0, x1, y1: f64,
}

// Snap edges of a rectangle (the host's bitmask): moving drags them all together.
Snap_Edge :: enum u32 {
	Left,
	Right,
	Top,
	Bottom,
	Move,
}
Snap_Edges :: bit_set[Snap_Edge;u32]

editor_init :: proc() {
	st.ed.guides = make([dynamic][4]f64, 0, 16, st.alloc)
	st.ed.out = make([dynamic]u8, 0, 1024, st.alloc)
	st.ed.stack = make([dynamic]u32, 0, 64, st.alloc)
	node_drag_init()
}

// Parent indices follow the pre-order tree; filled with each layout.
link_parents :: proc(fr: ^Frame) {
	stack := &st.ed.stack
	clear(stack)
	for &n, i in fr.nodes {
		for len(stack) > 0 && u32(i) >= fr.nodes[stack[len(stack) - 1]].end {
			pop(stack)
		}
		n.parent = len(stack) > 0 ? stack[len(stack) - 1] : 0
		if n.end > u32(i) + 1 {
			append(stack, u32(i))
		}
	}
}

// A node's box in world units; a dragged one's where it is drawn under the pointer.
node_span :: proc(fr: ^Frame, i: int) -> Span4 {
	b := paint_box(&fr.nodes[i])
	o := lift_offset(fr, i)
	x, y := fr.x + f64(b.x + o.x), fr.y + f64(b.y + o.y)
	return {x, y, x + f64(b.w), y + f64(b.h)}
}

id_span :: proc(id: string) -> (Span4, bool) {
	ref, ok := st.node_ids[id]
	if !ok {
		return {}, false
	}
	return node_span(&st.frames[ref.frame], int(ref.node)), true
}

span_union :: proc(a, b: Span4) -> Span4 {
	return {min(a.x0, b.x0), min(a.y0, b.y0), max(a.x1, b.x1), max(a.y1, b.y1)}
}

// World to device px.
dev_x :: #force_inline proc(x: f64) -> f32 {
	return f32((x - st.cam.x) * st.cam.zoom * f64(st.dpr))
}
dev_y :: #force_inline proc(y: f64) -> f32 {
	return f32((y - st.cam.y) * st.cam.zoom * f64(st.dpr))
}
dev_rect :: proc(s: Span4) -> Rect {
	x0, y0 := dev_x(s.x0), dev_y(s.y0)
	return {x0, y0, dev_x(s.x1) - x0, dev_y(s.y1) - y0}
}

// Topmost painted node of the frame under (px, py) in frame units, -1 when outside it: the
// last one in paint order.
leaf_at :: proc(fr: ^Frame, px, py: f32) -> int {
	if len(fr.nodes) == 0 || !rect_contains(fr.nodes[0].bounds, px, py) {
		return -1
	}
	hit := -1
	// Boxes under the point that paint after their negative z children (box_late) and where.
	late := make([dynamic][2]int, 0, 4, context.temp_allocator)
	for p := 0; p < len(fr.nodes); {
		for len(late) > 0 && p >= late[len(late) - 1][1] {
			hit = pop(&late)[0]
		}
		i := paint_node(fr, p)
		n := &fr.nodes[i]
		inside := node_contains(n, px, py)
		if !rect_contains(n.bounds, px, py) || (n.clip && !inside) || n.opacity <= 0.002 {
			p += int(n.end) - i
			continue
		}
		if inside && n.box_late {
			append(&late, [2]int{i, box_late_at(fr, i, p)})
		} else if inside {
			hit = i
		}
		p += 1
	}
	for len(late) > 0 {
		hit = pop(&late)[0]
	}
	return hit
}

// The selection is exactly one frame or layer: it shows resize handles.
selected_one :: proc() -> (Node_Ref, bool) {
	sel := string(st.selection[:])
	if sel == "" || strings.contains_rune(sel, '\n') || .Readonly in st.options {
		return {}, false
	}
	ref, ok := st.node_ids[sel]
	return ref, ok
}

// Handle centers in CSS px: nw, n, ne, e, se, s, sw, w. Only the corners draw; the edges are
// invisible grab zones along the sides.
handle_points :: proc(s: Span4) -> [8][2]f64 {
	z := st.cam.zoom
	x0, y0 := (s.x0 - st.cam.x) * z, (s.y0 - st.cam.y) * z
	x1, y1 := (s.x1 - st.cam.x) * z, (s.y1 - st.cam.y) * z
	mx, my := (x0 + x1) * 0.5, (y0 + y1) * 0.5
	return {{x0, y0}, {mx, y0}, {x1, y0}, {x1, my}, {x1, y1}, {mx, y1}, {x0, y1}, {x0, my}}
}

// Edge zones are off on nodes too small on screen to tell them from the corners.
handle_shown :: proc(s: Span4, h: int) -> bool {
	if h % 2 == 0 {
		return true
	}
	z := st.cam.zoom
	return (s.x1 - s.x0) * z >= 4 * HANDLE_PX && (s.y1 - s.y0) * z >= 4 * HANDLE_PX
}

// What a press at (sx, sy) CSS px grabs: a resize handle of the selected frame, a frame's
// name label, or the node to select given the selected node `from`. A click outside the frame's
// layers selects the frame itself, and inside them stays at the depth reached: the child, toward the
// deepest node under the point, of the deepest container of `from` that holds that node. So it
// picks siblings of `from` and of its containers, and keeps `from` for a point inside it.
pick :: proc(sx, sy: f64, from: string, flags: Pick_Flags) -> (zone: Pick_Zone, handle: int, id: string) {
	layout_dirty_frames()
	if ref, ok := selected_one(); ok && .Descend not_in flags {
		fr := &st.frames[ref.frame]
		s := node_span(fr, int(ref.node))
		pts := handle_points(s)
		id := str_get(fr, fr.nodes[ref.node].id)
		r := HANDLE_PX * 0.5 + HANDLE_SLOP
		for h := 0; h < 8; h += 2 {
			if abs(sx - pts[h].x) <= r && abs(sy - pts[h].y) <= r {
				return .Handle, h, id
			}
		}
		x0, y0, x1, y1 := pts[0].x, pts[0].y, pts[4].x, pts[4].y
		if handle_shown(s, 1) {
			between_y := sy > y0 && sy < y1
			between_x := sx > x0 && sx < x1
			switch {
			case between_x && abs(sy - y0) <= HANDLE_SLOP:
				return .Handle, 1, id
			case between_y && abs(sx - x1) <= HANDLE_SLOP:
				return .Handle, 3, id
			case between_x && abs(sy - y1) <= HANDLE_SLOP:
				return .Handle, 5, id
			case between_y && abs(sx - x0) <= HANDLE_SLOP:
				return .Handle, 7, id
			}
		}
	}

	wx := st.cam.x + sx / st.cam.zoom
	wy := st.cam.y + sy / st.cam.zoom
	from_ref, has_from := st.node_ids[from]
	#reverse for &fr, ai in st.frames {
		if len(fr.nodes) == 0 || frame_hidden(&fr) {
			continue
		}
		if .Descend not_in flags {
			if band, shown := label_band(ai);
			   shown && wx >= band.x0 && wx <= band.x1 && wy >= band.y0 && wy < band.y1 {
				return .Label, -1, frame_id(&fr)
			}
		}
		leaf := leaf_at(&fr, f32(wx - fr.x), f32(wy - fr.y))
		if leaf < 0 {
			continue
		}
		inside :: proc(fr: ^Frame, outer, n: int) -> bool {
			return outer < n && u32(n) < fr.nodes[outer].end
		}
		toward :: proc(fr: ^Frame, top, leaf: int) -> int {
			at := leaf
			for at > top && int(fr.nodes[at].parent) != top {
				at = int(fr.nodes[at].parent)
			}
			return at
		}
		mine := has_from && int(from_ref.frame) == ai
		if .Descend in flags {
			if !mine || !inside(&fr, int(from_ref.node), leaf) {
				return .None, -1, ""
			}
			return .Node, -1, str_get(&fr, fr.nodes[toward(&fr, int(from_ref.node), leaf)].id)
		}
		if .Deep in flags {
			return .Node, -1, str_get(&fr, fr.nodes[leaf].id)
		}
		// The first click takes the whole frame, so it can be moved or copied; a double click goes in.
		if !mine || from_ref.node == 0 {
			return .Node, -1, frame_id(&fr)
		}
		if leaf == 0 {
			return fr.nodes[0].end > 1 ? .Body : .Node, -1, frame_id(&fr)
		}
		top := 0
		if mine && from_ref.node != 0 {
			for a := int(fr.nodes[from_ref.node].parent); a > 0; a = int(fr.nodes[a].parent) {
				if inside(&fr, a, leaf) {
					top = a
					break
				}
			}
		}
		return .Node, -1, str_get(&fr, fr.nodes[toward(&fr, top, leaf)].id)
	}
	return .None, -1, ""
}

// Where a frame's name label sits in world units: above its top-left corner, as wide as the
// name and at most the frame. Hidden like Figma's when the frame is too narrow on screen or
// another frame reaches into that band, which the label would cover.
label_band :: proc(ai: int) -> (band: Span4, shown: bool) {
	fr := &st.frames[ai]
	if len(fr.nodes) == 0 || .Hide_Labels in st.options {
		return {}, false
	}
	s := node_span(fr, 0)
	pad := f64(outline_pad(fr))
	s = {s.x0 - pad, s.y0 - pad, s.x1 + pad, s.y1 + pad}
	z := st.cam.zoom
	w := (s.x1 - s.x0) * z
	if w < LABEL_MIN_PX {
		return {}, false
	}
	text := f64(ui_text_width(frame_label(fr), LABEL_PX))
	band = {s.x0, s.y0 - LABEL_ZONE_PX / z, s.x0 + min(text, w) / z, s.y0}
	for &other, oi in st.frames {
		if oi == ai || len(other.nodes) == 0 || frame_hidden(&other) {
			continue
		}
		o := node_span(&other, 0)
		if o.x0 < band.x1 && band.x0 < o.x1 && o.y0 < band.y1 && band.y0 < o.y1 {
			return band, false
		}
	}
	return band, true
}

frame_label :: proc(fr: ^Frame) -> string {
	name := str_get(fr, fr.name)
	return name != "" ? name : frame_id(fr)
}

// The layers a selection key moves to: the children of `id` (Enter), written '\n' separated to
// st.ed.out. Returns how many.
node_children :: proc(id: string) -> int {
	clear(&st.ed.out)
	ref, ok := st.node_ids[id]
	if !ok {
		return 0
	}
	layout_dirty_frames()
	fr := &st.frames[ref.frame]
	p := int(ref.node)
	count := 0
	for c := p + 1; c < int(fr.nodes[p].end); c = int(fr.nodes[c].end) {
		out_line(str_get(fr, fr.nodes[c].id))
		count += 1
	}
	return count
}

out_line :: proc(parts: ..string) {
	if len(st.ed.out) > 0 {
		append(&st.ed.out, '\n')
	}
	for part, i in parts {
		if i > 0 {
			append(&st.ed.out, '\t')
		}
		for c in transmute([]u8)part {
			append(&st.ed.out, c == '\t' || c == '\n' || c == '\r' ? ' ' : c)
		}
	}
}

// A layer's icon name, the symbol designLayerIcons (internal/views/design_panels.templ) draws.
layer_icon :: proc(fr: ^Frame, i: int) -> string {
	n := &fr.nodes[i]
	switch {
	case i == 0:
		return "frame"
	case n.kind != .Box:
		return NODE_KIND_NAMES[n.kind]
	}
	return n.layout == .Row ? "row" : "column"
}

layer_name :: proc(fr: ^Frame, n: ^Node) -> string {
	name := str_get(fr, n.name)
	return name != "" ? name : NODE_KIND_NAMES[n.kind]
}

depth_text :: proc(buf: []u8, depth: int) -> string {
	return format_px(buf, f64(depth))
}

// A frame's layers for the layers panel, the way Figma lists them: depth first, the topmost
// layer first. Lines "id\tname\ticon\tdepth\tchildren\tvisible" at st.ed.out, children and visible
// 0 or 1. Returns how many.
layer_rows :: proc(root: string) -> int {
	clear(&st.ed.out)
	ref, ok := st.node_ids[root]
	if !ok || ref.node != 0 {
		return 0
	}
	fr := &st.frames[ref.frame]
	return layer_rows_of(fr, 0, 1)
}

layer_rows_of :: proc(fr: ^Frame, p, depth: int) -> int {
	count := 0
	kids := children_of(fr, p)
	#reverse for c in kids {
		n := &fr.nodes[c]
		buf: [16]u8
		has := n.end > u32(c) + 1 ? "1" : "0"
		out_line(
			str_get(fr, n.id),
			layer_name(fr, n),
			layer_icon(fr, c),
			depth_text(buf[:], depth),
			has,
			n.opacity > 0.002 ? "1" : "0",
		)
		count += 1 + layer_rows_of(fr, c, depth + 1)
	}
	return count
}

// Child indices of node p in paint order, in the temp allocator.
children_of :: proc(fr: ^Frame, p: int) -> []int {
	kids := make([dynamic]int, 0, 8, context.temp_allocator)
	for c := p + 1; c < int(fr.nodes[p].end); c = int(fr.nodes[c].end) {
		append(&kids, c)
	}
	return kids[:]
}

// Node p's children in paint order, the bottom one first.
painted_children :: proc(fr: ^Frame, p: int) -> []int {
	kids := make([dynamic]int, 0, 8, context.temp_allocator)
	at := paint_index(fr, p)
	end := at + int(fr.nodes[p].end) - p
	for q := at + 1; q < end; {
		c := paint_node(fr, q)
		append(&kids, c)
		q += int(fr.nodes[c].end) - c
	}
	return kids[:]
}

// Every layer under (sx, sy) CSS px on the topmost frame there, its root included, for the
// Select layer menu: listed like layer_rows, with each layer's depth among the listed ones.
// Lines "id\tname\ticon\tdepth" at st.ed.out. Returns how many.
layers_at :: proc(sx, sy: f64) -> int {
	layout_dirty_frames()
	clear(&st.ed.out)
	wx := st.cam.x + sx / st.cam.zoom
	wy := st.cam.y + sy / st.cam.zoom
	#reverse for &fr in st.frames {
		if frame_hidden(&fr) {
			continue
		}
		px, py := f32(wx - fr.x), f32(wy - fr.y)
		if leaf_at(&fr, px, py) < 0 {
			continue
		}
		return layers_under(&fr, 0, 0, px, py)
	}
	return 0
}

MAX_STACK_LAYERS :: 200

layers_under :: proc(fr: ^Frame, i, depth: int, px, py: f32) -> int {
	n := &fr.nodes[i]
	inside := node_contains(n, px, py)
	if !rect_contains(n.bounds, px, py) || (n.clip && !inside) || n.opacity <= 0.002 {
		return 0
	}
	count := 0
	if inside {
		buf: [16]u8
		name := i == 0 ? frame_label(fr) : layer_name(fr, n)
		out_line(str_get(fr, n.id), name, layer_icon(fr, i), depth_text(buf[:], depth))
		count = 1
	}
	inner := depth + (inside ? 1 : 0)
	kids := painted_children(fr, i)
	#reverse for c in kids {
		if count >= MAX_STACK_LAYERS {
			break
		}
		count += layers_under(fr, c, inner, px, py)
	}
	return count
}

// The node a selection key moves to: the parent, the first child, or the next or previous
// sibling (frames cycle through the page's frames).
node_nav :: proc(id: string, op: Nav) -> string {
	ref, ok := st.node_ids[id]
	if !ok {
		return ""
	}
	layout_dirty_frames()
	fr := &st.frames[ref.frame]
	i := int(ref.node)
	switch op {
	case .Parent:
		return i == 0 ? "" : str_get(fr, fr.nodes[fr.nodes[i].parent].id)
	case .First_Child:
		return int(fr.nodes[i].end) > i + 1 ? str_get(fr, fr.nodes[i + 1].id) : ""
	case .Next, .Prev:
		step := op == .Next ? 1 : -1
		if i == 0 {
			n := len(st.frames)
			next := &st.frames[(int(ref.frame) + step + n) % n]
			return frame_id(next)
		}
		p := int(fr.nodes[i].parent)
		first, last, prev := p + 1, p + 1, -1
		after := -1
		for c := p + 1; c < int(fr.nodes[p].end); c = int(fr.nodes[c].end) {
			if c == i {
				after = -2
			} else if after == -2 {
				after = c
			}
			if c < i {
				prev = c
			}
			last = c
		}
		target := i
		if op == .Next {
			target = after >= 0 ? after : first
		} else {
			target = prev >= 0 ? prev : last
		}
		return str_get(fr, fr.nodes[target].id)
	}
	return ""
}

marquee_set :: proc(x0, y0, x1, y1: f32) {
	st.ed.marquee = {min(x0, x1), min(y0, y1), abs(x1 - x0), abs(y1 - y0)}
	st.dirty = true
}

// What the marquee touches: frames, or the children of `scope` when given. Writes the ids to
// st.ed.out.
marquee_pick :: proc(scope: string) -> int {
	layout_dirty_frames()
	clear(&st.ed.out)
	m := st.ed.marquee
	z := st.cam.zoom
	area := Span4 {
		st.cam.x + f64(m.x) / z,
		st.cam.y + f64(m.y) / z,
		st.cam.x + f64(m.x + m.w) / z,
		st.cam.y + f64(m.y + m.h) / z,
	}
	touches :: proc(a, b: Span4) -> bool {
		return a.x0 <= b.x1 && b.x0 <= a.x1 && a.y0 <= b.y1 && b.y0 <= a.y1
	}
	add :: proc(id: string) {
		if len(st.ed.out) > 0 {
			append(&st.ed.out, '\n')
		}
		append(&st.ed.out, id)
	}
	count := 0
	if scope == "" {
		for &fr in st.frames {
			if len(fr.nodes) > 0 && !frame_hidden(&fr) && touches(node_span(&fr, 0), area) {
				add(frame_id(&fr))
				count += 1
			}
		}
		return count
	}
	ref, ok := st.node_ids[scope]
	if !ok {
		return 0
	}
	fr := &st.frames[ref.frame]
	p := int(ref.node)
	for c := p + 1; c < int(fr.nodes[p].end); c = int(fr.nodes[c].end) {
		if fr.nodes[c].opacity > 0.002 && touches(node_span(fr, c), area) {
			add(str_get(fr, fr.nodes[c].id))
			count += 1
		}
	}
	return count
}

// Snaps the edges of a moved or resized frame (world rect r = x, y, w, h) to the edges and
// centers of the other frames within threshold CSS px, and records guides where they line up.
snap_rect :: proc(id: string, r: [4]f64, edges: Snap_Edges, threshold: f64) -> [4]f64 {
	layout_dirty_frames()
	clear(&st.ed.guides)
	st.dirty = true
	out := r
	if edges == {} {
		return out
	}
	tol := threshold / st.cam.zoom
	move := .Move in edges

	for axis in 0 ..< 2 {
		pos, size := out[axis], out[axis + 2]
		lo, hi := Snap_Edge.Left, Snap_Edge.Right
		if axis == 1 {
			lo, hi = .Top, .Bottom
		}
		sources: [3]f64
		n := 0
		if move || lo in edges {
			sources[n] = pos
			n += 1
		}
		if move {
			sources[n] = pos + size * 0.5
			n += 1
		}
		if move || hi in edges {
			sources[n] = pos + size
			n += 1
		}
		best := tol
		delta := 0.0
		found := false
		for &fr in st.frames {
			if len(fr.nodes) == 0 || snap_skips(&fr, id) || frame_hidden(&fr) {
				continue
			}
			s := node_span(&fr, 0)
			lines := axis == 0 ? [3]f64{s.x0, (s.x0 + s.x1) * 0.5, s.x1} : [3]f64{s.y0, (s.y0 + s.y1) * 0.5, s.y1}
			for src in sources[:n] {
				for t in lines {
					if d := t - src; abs(d) <= best {
						best, delta, found = abs(d), d, true
					}
				}
			}
		}
		if !found {
			continue
		}
		switch {
		case move:
			out[axis] = pos + delta
		case lo in edges:
			out[axis] = pos + delta
			out[axis + 2] = max(size - delta, 1)
		case hi in edges:
			out[axis + 2] = max(size + delta, 1)
		}
	}

	// Guides wherever an edge or center of the result lines up with another frame's.
	res := Span4{out[0], out[1], out[0] + out[2], out[1] + out[3]}
	for &fr in st.frames {
		if len(fr.nodes) == 0 || snap_skips(&fr, id) || frame_hidden(&fr) {
			continue
		}
		s := node_span(&fr, 0)
		mine := [2][3]f64{{res.x0, (res.x0 + res.x1) * 0.5, res.x1}, {res.y0, (res.y0 + res.y1) * 0.5, res.y1}}
		theirs := [2][3]f64{{s.x0, (s.x0 + s.x1) * 0.5, s.x1}, {s.y0, (s.y0 + s.y1) * 0.5, s.y1}}
		for axis in 0 ..< 2 {
			for k in 0 ..< 3 {
				if k == 1 && !move {
					continue
				}
				for t in theirs[axis] {
					if abs(t - mine[axis][k]) > 0.01 {
						continue
					}
					if axis == 0 {
						append(&st.ed.guides, [4]f64{t, min(res.y0, s.y0), t, max(res.y1, s.y1)})
					} else {
						append(&st.ed.guides, [4]f64{min(res.x0, s.x0), t, max(res.x1, s.x1), t})
					}
				}
			}
		}
	}
	return out
}

// Snapping ignores the dragged frame and the others moving with it (the selection).
snap_skips :: proc(fr: ^Frame, id: string) -> bool {
	aid := frame_id(fr)
	if aid == id {
		return true
	}
	sel := string(st.selection[:])
	for s in strings.split_lines_iterator(&sel) {
		if s == aid {
			return true
		}
	}
	return false
}

// Moves and resizes a frame's root box live, while its handles are dragged.
resize_frame :: proc(id: string, x, y, w, h: f64) -> bool {
	i := find_frame(id)
	if i < 0 {
		return false
	}
	fr := &st.frames[i]
	root := &fr.nodes[0]
	fr.x, fr.y = x, y
	root.w, root.h = f32(max(w, 1)), f32(max(h, 1))
	root.w_mode, root.h_mode = .Fixed, .Fixed
	fr.dirty = true
	st.dirty = true
	return true
}

// Lengths in frame px: whole numbers, else one decimal.
format_px :: proc(buf: []u8, v: f64) -> string {
	v := math.round(abs(v) * 10) / 10
	whole := int(v)
	tenth := int(math.round((v - f64(whole)) * 10))
	if tenth == 10 {
		whole, tenth = whole + 1, 0
	}
	digits: [24]u8
	n := 0
	for {
		digits[n] = u8('0' + whole % 10)
		n += 1
		whole /= 10
		if whole == 0 {
			break
		}
	}
	k := 0
	for j := n - 1; j >= 0 && k < len(buf); j -= 1 {
		buf[k] = digits[j]
		k += 1
	}
	if tenth != 0 && k + 2 <= len(buf) {
		buf[k] = '.'
		buf[k + 1] = u8('0' + tenth)
		k += 2
	}
	return string(buf[:k])
}

fill_rect :: proc(r: Rect, color: Color, radius: f32 = 0) {
	batch_push(
		&st.batch,
		Instance {
			rect = {r.x, r.y, r.w, r.h},
			radii = radius,
			clip = NO_CLIP,
			color0 = color,
			params = {1, 0, 0, 1},
			meta = {u8(Instance_Kind.Rect), u8(Instance_Fill.Solid), 0, 0},
		},
	)
}

stroke_rect :: proc(r: Rect, width: f32, color: Color, radii: [4]f32 = {}) {
	batch_push(
		&st.batch,
		Instance {
			rect = {r.x, r.y, r.w, r.h},
			radii = radii,
			clip = NO_CLIP,
			color1 = color,
			params = {width + 1, width, 0, 1},
			meta = {u8(Instance_Kind.Rect), u8(Instance_Fill.None), 0, u8(Stroke_Align.Center)},
		},
	)
}

// One device px wide lines, centered on whole pixels so they stay crisp.
hline :: proc(x0, x1, y: f32, color: Color) {
	w := max(st.dpr, 1)
	fill_rect({min(x0, x1), math.round(y - w * 0.5), abs(x1 - x0), w}, color)
}
vline :: proc(x, y0, y1: f32, color: Color) {
	w := max(st.dpr, 1)
	fill_rect({math.round(x - w * 0.5), min(y0, y1), w, abs(y1 - y0)}, color)
}

dashed :: proc(x0, y0, x1, y1: f32, color: Color) {
	dash, gap := 4 * st.dpr, 3 * st.dpr
	if y0 == y1 {
		for x := min(x0, x1); x < max(x0, x1); x += dash + gap {
			hline(x, min(x + dash, max(x0, x1)), y0, color)
		}
	} else {
		for y := min(y0, y1); y < max(y0, y1); y += dash + gap {
			vline(x0, y, min(y + dash, max(y0, y1)), color)
		}
	}
}

ui_text_width :: proc(text: string, px: f32) -> f32 {
	w: f32
	for g in shaped_glyphs(shape_plain(st.ui_font, text)) {
		w += g.adv * px
	}
	return w
}

// A pill with a short left-to-right text, centered on (cx, cy) device px.
draw_pill :: proc(text: string, cx, cy: f32, bg: Color) {
	if !font_drawable(st.ui_font) {
		return
	}
	d := st.dpr
	px := LABEL_PX * d
	tw := ui_text_width(text, px)
	h := 16 * d
	r := Rect{math.round(cx - tw * 0.5 - 4 * d), math.round(cy - h * 0.5), math.round(tw + 8 * d), h}
	fill_rect(r, bg, 2 * d)
	cur := Clip_Frame {
		clip    = NO_CLIP,
		opacity = 1,
	}
	x := r.x + 4 * d
	baseline := math.round(cy + px * 0.36)
	for g in shaped_glyphs(shape_plain(st.ui_font, text)) {
		if .Hidden not_in g.flags && .Space not_in g.flags {
			push_glyph(int(g.font), g.id, px, x + g.ox * px, baseline - g.oy * px, BADGE_TEXT, &cur, 1)
		}
		x += g.adv * px
	}
}

draw_editor :: proc() {
	d := st.dpr
	sel := string(st.selection[:])
	count := 0
	box: Span4
	first := ""
	for id in strings.split_lines_iterator(&sel) {
		s, ok := id_span(id)
		if !ok {
			continue
		}
		if count == 0 {
			box, first = s, id
		} else {
			box = span_union(box, s)
		}
		count += 1
	}

	if count > 0 {
		r := dev_rect(box)
		if count > 1 {
			stroke_rect(r, d, SELECT_COLOR)
		}
		// The selection's parent, dashed; a drag outlines where it drops instead.
		if p, ok := id_span(node_nav(first, .Parent)); ok && !st.ed.drag.active && !st.te.active {
			pr := dev_rect(p)
			c := with_alpha(SELECT_COLOR, 0.7)
			dashed(pr.x, pr.y, pr.x + pr.w, pr.y, c)
			dashed(pr.x, pr.y + pr.h, pr.x + pr.w, pr.y + pr.h, c)
			dashed(pr.x, pr.y, pr.x, pr.y + pr.h, c)
			dashed(pr.x + pr.w, pr.y, pr.x + pr.w, pr.y + pr.h, c)
		}
		buf: [48]u8
		n := len(format_px(buf[:], box.x1 - box.x0))
		n += copy(buf[n:], " × ")
		n += len(format_px(buf[n:], box.y1 - box.y0))
		if !st.te.active {
			draw_pill(string(buf[:n]), r.x + r.w * 0.5, r.y + r.h + 14 * d, SELECT_COLOR)
		}

		if ref, ok := selected_one(); ok {
			s := node_span(&st.frames[ref.frame], int(ref.node))
			pts := handle_points(s)
			side := HANDLE_PX * d
			for p, h in pts {
				if h % 2 == 1 {
					continue
				}
				x := math.round(f32(p.x) * d - side * 0.5)
				y := math.round(f32(p.y) * d - side * 0.5)
				batch_push(
					&st.batch,
					Instance {
						rect = {x, y, side, side},
						clip = NO_CLIP,
						color0 = {255, 255, 255, 255},
						color1 = SELECT_COLOR,
						params = {d + 1, d, 0, 1},
						meta = {u8(Instance_Kind.Rect), u8(Instance_Fill.Solid), 0, u8(Stroke_Align.Inside)},
					},
				)
			}
		}

		if st.ed.measure {
			draw_measure(box, first)
		}
	}

	for g in st.ed.guides {
		if g[0] == g[2] {
			vline(dev_x(g[0]), dev_y(g[1]), dev_y(g[3]), MEASURE_COLOR)
		} else {
			hline(dev_x(g[0]), dev_x(g[2]), dev_y(g[1]), MEASURE_COLOR)
		}
	}

	if m := st.ed.marquee; m.w > 0 || m.h > 0 {
		r := Rect{m.x * d, m.y * d, m.w * d, m.h * d}
		fill_rect(r, with_alpha(SELECT_COLOR, 0.08))
		stroke_rect(r, d, SELECT_COLOR)
	}
}

// Alt held: red distances from the selection to the hovered node, or to the edges of the
// selection's parent when nothing else is hovered.
draw_measure :: proc(a: Span4, first: string) {
	target := ""
	hovered := string(st.hover[:])
	if hovered != "" && !strings.contains_rune(hovered, '\n') {
		target = hovered
		sel := string(st.selection[:])
		for id in strings.split_lines_iterator(&sel) {
			if id == hovered {
				target = ""
			}
		}
	}
	if target == "" {
		target = node_nav(first, .Parent)
	}
	b, ok := id_span(target)
	if target == "" || !ok {
		return
	}
	stroke_rect(dev_rect(b), st.dpr, MEASURE_COLOR)

	ox0, ox1 := max(a.x0, b.x0), min(a.x1, b.x1)
	oy0, oy1 := max(a.y0, b.y0), min(a.y1, b.y1)
	x_overlap, y_overlap := ox0 < ox1, oy0 < oy1
	// Lines run through the middle of the shared span, else through the selection's middle.
	my := y_overlap ? (oy0 + oy1) * 0.5 : (a.y0 + a.y1) * 0.5
	mx := x_overlap ? (ox0 + ox1) * 0.5 : (a.x0 + a.x1) * 0.5

	if b.x1 <= a.x0 {
		gap_x(b.x1, a.x0, my, b)
	} else if b.x0 >= a.x1 {
		gap_x(a.x1, b.x0, my, b)
	} else if y_overlap {
		gap_x(a.x0, b.x0, my, b)
		gap_x(a.x1, b.x1, my, b)
	}
	if b.y1 <= a.y0 {
		gap_y(b.y1, a.y0, mx, b)
	} else if b.y0 >= a.y1 {
		gap_y(a.y1, b.y0, mx, b)
	} else if x_overlap {
		gap_y(a.y0, b.y0, mx, b)
		gap_y(a.y1, b.y1, mx, b)
	}
}

gap_x :: proc(x0, x1, y: f64, b: Span4) {
	if abs(x1 - x0) < 0.05 {
		return
	}
	sy := dev_y(y)
	hline(dev_x(x0), dev_x(x1), sy, MEASURE_COLOR)
	// The target does not reach the line: a dashed extension of its edge does.
	edge := abs(x0 - b.x1) < 0.01 || abs(x0 - b.x0) < 0.01 ? x0 : x1
	if y < b.y0 {
		dashed(dev_x(edge), sy, dev_x(edge), dev_y(b.y0), MEASURE_COLOR)
	} else if y > b.y1 {
		dashed(dev_x(edge), dev_y(b.y1), dev_x(edge), sy, MEASURE_COLOR)
	}
	buf: [16]u8
	draw_pill(format_px(buf[:], x1 - x0), (dev_x(x0) + dev_x(x1)) * 0.5, sy, MEASURE_COLOR)
}

gap_y :: proc(y0, y1, x: f64, b: Span4) {
	if abs(y1 - y0) < 0.05 {
		return
	}
	sx := dev_x(x)
	vline(sx, dev_y(y0), dev_y(y1), MEASURE_COLOR)
	edge := abs(y0 - b.y1) < 0.01 || abs(y0 - b.y0) < 0.01 ? y0 : y1
	if x < b.x0 {
		dashed(sx, dev_y(edge), dev_x(b.x0), dev_y(edge), MEASURE_COLOR)
	} else if x > b.x1 {
		dashed(dev_x(b.x1), dev_y(edge), sx, dev_y(edge), MEASURE_COLOR)
	}
	buf: [16]u8
	draw_pill(format_px(buf[:], y1 - y0), sx, (dev_y(y0) + dev_y(y1)) * 0.5, MEASURE_COLOR)
}
