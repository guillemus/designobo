package renderer

import "core:math"
import "core:slice"
import "core:strings"

// What the host draws while the server decides: a veil over nodes whose change it hasn't
// answered yet, and layers being dragged or resized. Drags and resizes are previews on the
// renderer's copy of a frame, laid out as if the change were made: the host sends the change on
// release, and the server's next document replaces the copy (or the host draws the stored one
// again to cancel).

SAVING_PERIOD_MS :: 1600
LEAVE_PX :: 12.0 // CSS px past the target's edge before the dragged layers leave it for its parent
EDGE_SHARE :: 0.3 // of a box's size along its parent's axis that drops beside it, not into it
EDGE_PX :: 12.0 // the most that is, in CSS px
TAG_CHARS :: 16 // a target's name label is cut after this many characters
MAX_DEPTH :: 64

Node_Drag :: struct {
	active:  bool,
	root:    [dynamic]u8, // the frame's root id
	orig:    [dynamic]Node, // the frame's nodes when the drag began
	scratch: [dynamic]Node,
	moved:   [dynamic]int, // the outermost dragged nodes in orig, in document order
	origins: [dynamic][2]f32, // their box corners in orig, frame units
	free:    bool, // all absolutely positioned: they move by the offset
	target:  [dynamic]u8, // the box they drop into; empty when nowhere
	index:   int, // among its children, counted without the dragged ones
	applied: bool, // the frame is laid out with target and index
	dx, dy:  f64, // the pointer's offset since the press, world units
}

node_drag_init :: proc() {
	d := &st.ed.drag
	d.root = make([dynamic]u8, 0, 32, st.alloc)
	d.orig = make([dynamic]Node, 0, 64, st.alloc)
	d.scratch = make([dynamic]Node, 0, 64, st.alloc)
	d.moved = make([dynamic]int, 0, 8, st.alloc)
	d.origins = make([dynamic][2]f32, 0, 8, st.alloc)
	d.target = make([dynamic]u8, 0, 32, st.alloc)
}

Drop :: enum u8 {
	None,
	Into, // among a box's children
	Offset, // absolutely positioned layers, moved freely
}

// Starts dragging layers of one frame, '\n' separated ids. Absolutely positioned layers move
// freely; others are lifted out of the layout, which flows as if they were in the box they would
// drop into, starting with their parent.
node_drag_begin :: proc(ids: string) -> bool {
	d := &st.ed.drag
	d.active, d.applied = false, false
	clear(&d.moved)
	clear(&d.origins)
	clear(&d.target)

	layout_dirty_frames()
	ai := -1
	list := ids

	for id in strings.split_lines_iterator(&list) {
		ref, ok := node_ref(id)
		if !ok || ref.node == 0 || (ai >= 0 && int(ref.frame) != ai) {
			return false
		}
		ai = int(ref.frame)
		append(&d.moved, int(ref.node))
	}

	if ai < 0 {
		return false
	}

	fr := &st.frames[ai]
	slice.sort(d.moved[:])
	kept := 0

	for i in d.moved {
		if kept > 0 && i < int(fr.nodes[d.moved[kept - 1]].end) {
			continue
		}
		d.moved[kept] = i
		kept += 1
	}
	resize(&d.moved, kept)

	d.free = true
	for i in d.moved {
		n := &fr.nodes[i]
		d.free = d.free && n.absolute
		append(&d.origins, [2]f32{n.box.x, n.box.y})
	}

	clear(&d.root)
	append(&d.root, frame_id(fr))
	clear(&d.orig)
	append(&d.orig, ..fr.nodes[:])

	first := &fr.nodes[d.moved[0]]
	append(&d.target, str_get(fr, fr.nodes[first.parent].id))

	d.index = 0
	for c := int(first.parent) + 1; c < d.moved[0]; c = int(fr.nodes[c].end) {
		if !slice.contains(d.moved[:], c) {
			d.index += 1
		}
	}

	if !d.free {
		for i in d.moved {
			fr.nodes[i].lifted = true
		}
	}

	d.active = true
	fr.edits += 1
	scene_moved()
	return true
}

// Follows the pointer at (sx, sy) CSS px, (dx, dy) world units from the press. The layers go
// into the deepest container under the pointer at once, except that they stay in their box while
// the pointer is within LEAVE_PX of it over its gaps or padding, so a reflow can't bounce them
// between the box and its parent, and near a box's edge they go beside it. Off the frame they go
// back to where they were.
node_drag_update :: proc(sx, sy, dx, dy: f64) {
	d := &st.ed.drag
	if !d.active {
		return
	}

	d.dx, d.dy = dx, dy
	ai := frame_slot(string(d.root[:]))
	if ai < 0 {
		d.active = false
		return
	}

	fr := &st.frames[ai]
	fr.edits += 1
	scene_moved()

	if d.free {
		copy(fr.nodes[:], d.orig[:])
		for i in d.moved {
			offset_node(&fr.nodes[i], f32(dx), f32(dy))
		}
		fr.dirty = true
		return
	}

	layout_dirty_frames()
	px := f32(st.cam.x + sx / st.cam.zoom - fr.x)
	py := f32(st.cam.y + sy / st.cam.zoom - fr.y)
	if !rect_contains(fr.nodes[0].box, px, py) {
		drop_at(ai, "", 0)
		return
	}

	chain: [MAX_DEPTH]int
	depth := containers_at(fr, px, py, chain[:])
	deepest := depth > 0 ? chain[depth - 1] : -1

	t := -1
	if ref, ok := node_ref(string(d.target[:])); ok && int(ref.frame) == ai && container(fr, int(ref.node)) {
		t = int(ref.node)
	}

	margin := f32(LEAVE_PX / st.cam.zoom)
	near := t >= 0 && rect_contains(rect_expand(paint_box(&fr.nodes[t]), margin), px, py)

	if !near || (deepest > t && deepest < int(fr.nodes[t].end)) {
		t = deepest
	}

	if t < 0 {
		drop_at(ai, "", 0)
		return
	}

	// Near a box's leading or trailing edge the layers go beside it, so rows that are boxes
	// themselves (a sidebar item) can be reordered instead of only nested into.
	if p := int(fr.nodes[t].parent); t > 0 && !fr.nodes[t].absolute && container(fr, p) {
		b := fr.nodes[t].box
		lo, size, at := b.y, b.h, py
		if fr.nodes[p].layout == .Row || fr.nodes[p].layout == .Grid {
			lo, size, at = b.x, b.w, px
		}

		zone := min(size * EDGE_SHARE, f32(EDGE_PX / st.cam.zoom))

		if at < lo + zone || at > lo + size - zone {
			t = p
		}
	}

	c := &fr.nodes[t]
	row := c.layout == .Row || c.layout == .Grid
	index, pos := 0, 0
	for k := t + 1; k < int(c.end); k = int(fr.nodes[k].end) {
		child := &fr.nodes[k]
		if child.lifted {
			continue
		}

		pos += 1
		if child.absolute {
			continue
		}

		b := child.box
		ahead: bool
		switch {
		case row && (c.wrap || c.layout == .Grid):
			ahead = b.y + b.h <= py || (b.y <= py && b.x + b.w * 0.5 < px)
		case row:
			ahead = b.x + b.w * 0.5 < px
		case:
			ahead = b.y + b.h * 0.5 < py
		}

		if ahead {
			index = pos
		}
	}

	drop_at(ai, str_get(fr, c.id), index)
}

// Lays the frame out from its nodes at the press with the lifted layers moved into box `target`
// at index, or where they were when there is none.
drop_at :: proc(ai: int, target: string, index: int) {
	d := &st.ed.drag
	if d.applied && string(d.target[:]) == target && d.index == index {
		return
	}

	clear(&d.target)
	append(&d.target, target)
	d.index = index
	d.applied = true

	fr := &st.frames[ai]
	copy(fr.nodes[:], d.orig[:])
	for i in d.moved {
		fr.nodes[i].lifted = true
	}

	at := -1
	if target != "" {
		for &n, i in fr.nodes {
			if str_get(fr, n.id) == target {
				at = i
				break
			}
		}
	}

	if at >= 0 {
		clear(&d.scratch)
		emit_tree(fr, &d.scratch, 0, at, index)
		copy(fr.nodes[:], d.scratch[:])
	}

	reindex_nodes(ai)
	fr.dirty = true
	scene_changed()
}

// Appends node i's subtree in pre-order without the lifted layers, which go among target's
// children at index.
emit_tree :: proc(fr: ^Frame, out: ^[dynamic]Node, i, target, index: int) {
	at := len(out)
	append(out, fr.nodes[i])
	placed := i != target
	pos := 0

	for c := i + 1; c < int(fr.nodes[i].end); c = int(fr.nodes[c].end) {
		if fr.nodes[c].lifted {
			continue
		}

		if !placed && pos == index {
			for m in st.ed.drag.moved {
				emit_tree(fr, out, m, -1, 0)
			}
			placed = true
		}

		emit_tree(fr, out, c, target, index)
		pos += 1
	}

	if !placed {
		for m in st.ed.drag.moved {
			emit_tree(fr, out, m, -1, 0)
		}
	}

	out[at].end = u32(len(out))
}

// Points the index at the frame's nodes after they were reordered in place.
reindex_nodes :: proc(ai: int) {
	fr := &st.frames[ai]
	for &n, i in fr.nodes {
		if r, ok := node_ref_ptr(str_get(fr, n.id)); ok && r.frame == u32(ai) {
			r.node = u32(i)
		}
	}
}

// A box the dragged layers can go into: a row or column, not dragged, and not an instance,
// whose layers come from its component.
container :: proc(fr: ^Frame, i: int) -> bool {
	n := &fr.nodes[i]
	if n.kind != .Box || n.layout == .None || n.lifted {
		return false
	}

	if strings.contains_rune(str_get(fr, n.id), '/') {
		return false
	}

	return int(n.end) == i + 1 || !strings.contains_rune(str_get(fr, fr.nodes[i + 1].id), '/')
}

// The containers under (px, py) frame units from the outermost, skipping lifted layers. Returns
// how many.
containers_at :: proc(fr: ^Frame, px, py: f32, out: []int) -> int {
	count := 0
	i := 0

	for i < len(fr.nodes) && count < len(out) {
		n := &fr.nodes[i]
		if n.lifted || !rect_contains(n.bounds, px, py) || n.opacity <= 0.002 {
			i = int(n.end)
			continue
		}

		if node_contains(n, px, py) && container(fr, i) {
			out[count] = i
			count += 1
		}
		i += 1
	}

	return count
}

// Moves an absolutely positioned node by (dx, dy) along the sides it is anchored to, as the
// server's offsetNodes does.
offset_node :: proc(n: ^Node, dx, dy: f32) {
	if .Left in n.anchors || .Right not_in n.anchors {
		n.x += dx
	}

	if .Right in n.anchors {
		n.right -= dx
	}

	if .Top in n.anchors || .Bottom not_in n.anchors {
		n.y += dy
	}
	if .Bottom in n.anchors {
		n.bottom -= dy
	}
}

// Ends the drag. Kept, the frame stays laid out with the drop until the server's document
// replaces it; otherwise, or when the layers end where they were, it goes back.
node_drag_end :: proc(keep: bool) -> (drop: Drop, parent: string, index: int) {
	d := &st.ed.drag
	if !d.active {
		return
	}

	d.active = false
	scene_changed()
	ai := frame_slot(string(d.root[:]))
	if ai < 0 {
		return
	}

	fr := &st.frames[ai]
	for &n in fr.nodes {
		n.lifted = false
	}

	changed := false
	for n, i in fr.nodes {
		if n.id != d.orig[i].id {
			changed = true
			break
		}
	}

	switch {
	case d.free && keep:
		return .Offset, "", 0
	case !d.free && keep && changed && len(d.target) > 0:
		return .Into, string(d.target[:]), d.index
	}

	copy(fr.nodes[:], d.orig[:])
	reindex_nodes(ai)
	fr.dirty = true
	return
}

// The frame in slot ai is replaced or reordered by a document: a drag of it has nothing to go
// back to.
node_drag_forget :: proc(ai: int) {
	d := &st.ed.drag
	if d.active && (ai < 0 || frame_slot(string(d.root[:])) == ai) {
		d.active = false
	}
}

// Resizes a layer live while its handles are dragged: a fixed width or height for the axes the
// edges move, to the world rect (x, y, w, h), with the left or top of an absolutely positioned one.
resize_node :: proc(id: string, x, y, w, h: f64, edges: Snap_Edges) -> bool {
	ref, ok := node_ref(id)
	if !ok || ref.node == 0 {
		return false
	}

	layout_dirty_frames()
	fr := &st.frames[ref.frame]
	n := &fr.nodes[ref.node]
	parent := fr.nodes[n.parent].box

	if .Left in edges || .Right in edges {
		n.w, n.w_mode, n.pct_w = f32(max(w, 1)), .Fixed, 0
		if n.absolute {
			n.x = f32(x - fr.x) - parent.x
			n.anchors += {.Left}
		}
	}

	if .Top in edges || .Bottom in edges {
		n.h, n.h_mode, n.pct_h = f32(max(h, 1)), .Fixed, 0
		if n.absolute {
			n.y = f32(y - fr.y) - parent.y
			n.anchors += {.Top}
		}
	}

	fr.dirty = true
	scene_changed()
	return true
}

// How far a lifted layer is drawn from its place in the layout, frame units: where it was at the
// press plus the pointer's offset. Zero for others.
lift_offset :: proc(fr: ^Frame, i: int) -> [2]f32 {
	d := &st.ed.drag
	n := &fr.nodes[i]

	if !n.lifted || !d.active {
		return {}
	}

	k := 0
	for j in 0 ..< i {
		if fr.nodes[j].lifted {
			k += 1
		}
	}

	if k >= len(d.origins) {
		return {}
	}

	o := d.origins[k]
	return {o.x + f32(d.dx) - n.box.x, o.y + f32(d.dy) - n.box.y}
}

// The dragged layers under the pointer, and the box they drop into outlined with its name; in
// the frame's own flow, which the frame's outline doesn't tell apart, a line marks their slot.
// Their selection box follows them (node_span).
draw_node_drag :: proc() {
	d := &st.ed.drag
	if !d.active || d.free {
		return
	}

	ai := frame_slot(string(d.root[:]))
	if ai < 0 {
		return
	}

	fr := &st.frames[ai]
	px := st.dpr
	t := frame_xform(fr)

	if ref, ok := node_ref(string(d.target[:])); ok && int(ref.frame) == ai {
		n := &fr.nodes[ref.node]
		box := xform_rect(t, paint_box(n))
		stroke_rect(box, px, SELECT_COLOR, n.radius * t.scale)
		if ref.node != 0 {
			draw_tag(layer_name(fr, n), box.x, box.y - 4 * px, SELECT_COLOR)
		} else {
			for &slot in fr.nodes {
				if !slot.lifted {
					continue
				}

				inner := Rect {
					n.box.x + n.padding[3],
					n.box.y + n.padding[0],
					n.box.w - n.padding[1] - n.padding[3],
					n.box.h - n.padding[0] - n.padding[2],
				}

				line := Rect{inner.x, slot.box.y + slot.box.h * 0.5, inner.w, 0}
				if n.layout == .Row || n.layout == .Grid {
					line = {slot.box.x + slot.box.w * 0.5, inner.y, 0, inner.h}
				}

				r := xform_rect(t, line)
				fill_rect(
					{r.x - (r.w == 0 ? px : 0), r.y - (r.h == 0 ? px : 0), max(r.w, 2 * px), max(r.h, 2 * px)},
					SELECT_COLOR,
				)
				break
			}
		}
	}

	view := Rect{0, 0, st.css_w * st.dpr, st.css_h * st.dpr}
	for i := 0; i < len(fr.nodes); {
		n := &fr.nodes[i]
		if !n.lifted {
			i += 1
			continue
		}

		o := lift_offset(fr, i)
		lift := t
		lift.ox += o.x * t.scale
		lift.oy += o.y * t.scale
		draw_frame(fr, lift, view, i, int(n.end))
		i = int(n.end)
	}
}

// A short left-to-right text with its baseline at (x, y) device px, cut to TAG_CHARS characters.
draw_tag :: proc(text: string, x, y: f32, color: Color) {
	if !font_drawable(st.ui_font) {
		return
	}

	text := text
	buf: [TAG_CHARS * 4 + 3]u8
	chars := 0

	for _, at in text {
		if chars == TAG_CHARS {
			n := copy(buf[:], text[:at])
			n += copy(buf[n:], "…")
			text = string(buf[:n])
			break
		}
		chars += 1
	}

	px := LABEL_PX * st.dpr
	cur := Clip_Frame {
		clip    = NO_CLIP,
		opacity = 1,
	}

	pen := x
	for g in shaped_glyphs(shape_plain(st.ui_font, text)) {
		if .Hidden not_in g.flags && .Space not_in g.flags {
			push_glyph(int(g.font), g.id, px, pen + g.ox * px, math.round(y) - g.oy * px, color, &cur, 1)
		}

		pen += g.adv * px
	}
}

// A veil of the canvas background that breathes over each node in st.saving, which reads as the
// node fading while the server works.
draw_saving :: proc() {
	if len(st.saving) == 0 {
		return
	}

	phase := f32(math.sin(host_now() / SAVING_PERIOD_MS * 2 * math.PI))
	veil := with_alpha(st.background, 0.32 + 0.14 * phase)

	ids := string(st.saving[:])
	for id in strings.split_lines_iterator(&ids) {
		ref, ok := node_ref(id)
		if !ok {
			continue
		}

		fr := &st.frames[ref.frame]
		n := &fr.nodes[ref.node]
		box, sc := node_overlay(fr, n)

		defer st.batch.space = DEVICE_SPACE
		batch_push(
			&st.batch,
			Instance {
				rect = {box.x, box.y, box.w, box.h},
				radii = n.radius * sc,
				clip = NO_CLIP,
				color0 = veil,
				params = {1, 0, 0, 1},
				meta = {u8(Instance_Kind.Rect), u8(Instance_Fill.Solid), 0, 0},
			},
		)
	}

	st.more_frames = true
}
