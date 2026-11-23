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
	active:   bool,
	root:     [dynamic]u8, // the frame's root id
	original: [dynamic]Node, // the frame's nodes when the drag began
	scratch:  [dynamic]Node,
	moved:    [dynamic]int, // the outermost dragged nodes in original, in document order
	origins:  [dynamic][2]f32, // their box corners in original, frame units
	free:     bool, // all absolutely positioned: they move by the offset
	target:   [dynamic]u8, // the box they drop into; empty when nowhere
	index:    int, // among its children, counted without the dragged ones
	applied:  bool, // the frame is laid out with target and index
	dx, dy:   f64, // the pointer's offset since the press, world units
}

node_drag_init :: proc() {
	drag := &state.editor.drag
	drag.root = make([dynamic]u8, 0, 32, state.allocator)
	drag.original = make([dynamic]Node, 0, 64, state.allocator)
	drag.scratch = make([dynamic]Node, 0, 64, state.allocator)
	drag.moved = make([dynamic]int, 0, 8, state.allocator)
	drag.origins = make([dynamic][2]f32, 0, 8, state.allocator)
	drag.target = make([dynamic]u8, 0, 32, state.allocator)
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
	drag := &state.editor.drag
	drag.active = false
	drag.applied = false
	clear(&drag.moved)
	clear(&drag.origins)
	clear(&drag.target)

	layout_dirty_frames()
	frame_idx := -1
	list := ids

	for id in strings.split_lines_iterator(&list) {
		ref, ok := node_ref(id)
		in_other_frame := frame_idx >= 0 && int(ref.frame) != frame_idx
		if !ok || ref.node == 0 || in_other_frame {
			return false
		}

		frame_idx = int(ref.frame)
		append(&drag.moved, int(ref.node))
	}

	if frame_idx < 0 {
		return false
	}

	frame := &state.frames[frame_idx]
	slice.sort(drag.moved[:])
	kept := 0

	for node_idx in drag.moved {
		if kept > 0 {
			last_kept := drag.moved[kept - 1]
			if node_idx < int(frame.nodes[last_kept].end) {
				continue
			}
		}

		drag.moved[kept] = node_idx
		kept += 1
	}
	resize(&drag.moved, kept)

	drag.free = true
	for node_idx in drag.moved {
		node := &frame.nodes[node_idx]
		drag.free = drag.free && node.absolute
		append(&drag.origins, [2]f32{node.box.x, node.box.y})
	}

	clear(&drag.root)
	append(&drag.root, frame_id(frame))
	clear(&drag.original)
	append(&drag.original, ..frame.nodes[:])

	first_moved := &frame.nodes[drag.moved[0]]
	first_parent := &frame.nodes[first_moved.parent]
	append(&drag.target, str_get(frame, first_parent.id))

	drag.index = 0
	for sibling := int(first_moved.parent) + 1; sibling < drag.moved[0]; sibling = int(frame.nodes[sibling].end) {
		if !slice.contains(drag.moved[:], sibling) {
			drag.index += 1
		}
	}

	if !drag.free {
		for node_idx in drag.moved {
			frame.nodes[node_idx].lifted = true
		}
	}

	drag.active = true
	frame.edits += 1
	scene_moved()
	return true
}

// Follows the pointer at (sx, sy) CSS px, (dx, dy) world units from the press. The layers go
// into the deepest container under the pointer at once, except that they stay in their box while
// the pointer is within LEAVE_PX of it over its gaps or padding, so a reflow can't bounce them
// between the box and its parent, and near a box's edge they go beside it. Off the frame they go
// back to where they were.
node_drag_update :: proc(sx, sy, dx, dy: f64) {
	drag := &state.editor.drag
	if !drag.active {
		return
	}

	drag.dx = dx
	drag.dy = dy
	frame_idx := frame_slot(string(drag.root[:]))
	if frame_idx < 0 {
		drag.active = false
		return
	}

	frame := &state.frames[frame_idx]
	frame.edits += 1
	scene_moved()

	if drag.free {
		copy(frame.nodes[:], drag.original[:])
		for node_idx in drag.moved {
			offset_node(&frame.nodes[node_idx], f32(dx), f32(dy))
		}
		frame.dirty = true
		return
	}

	layout_dirty_frames()
	point_x := f32(state.camera.x + sx / state.camera.zoom - frame.x)
	point_y := f32(state.camera.y + sy / state.camera.zoom - frame.y)
	if !rect_contains(frame.nodes[0].box, {point_x, point_y}) {
		drop_at(frame_idx, "", 0)
		return
	}

	chain: [MAX_DEPTH]int
	depth := containers_at(frame, point_x, point_y, chain[:])
	deepest := -1
	if depth > 0 {
		deepest = chain[depth - 1]
	}

	target_idx := -1
	target_ref, target_ok := node_ref(string(drag.target[:]))
	if target_ok && int(target_ref.frame) == frame_idx && container(frame, int(target_ref.node)) {
		target_idx = int(target_ref.node)
	}

	margin := f32(LEAVE_PX / state.camera.zoom)
	near := false
	if target_idx >= 0 {
		target_area := rect_expand(paint_box(&frame.nodes[target_idx]), margin)
		near = rect_contains(target_area, {point_x, point_y})
	}

	deepest_inside_target := near && deepest > target_idx && deepest < int(frame.nodes[target_idx].end)
	if !near || deepest_inside_target {
		target_idx = deepest
	}

	if target_idx < 0 {
		drop_at(frame_idx, "", 0)
		return
	}

	// Near a box's leading or trailing edge the layers go beside it, so rows that are boxes
	// themselves (a sidebar item) can be reordered instead of only nested into.
	target_node := &frame.nodes[target_idx]
	parent_idx := int(target_node.parent)
	if target_idx > 0 && !target_node.absolute && container(frame, parent_idx) {
		target_box := target_node.box
		edge_start := target_box.y
		edge_size := target_box.h
		along := point_y

		parent_layout := frame.nodes[parent_idx].layout
		if parent_layout == .Row || parent_layout == .Grid {
			edge_start = target_box.x
			edge_size = target_box.w
			along = point_x
		}

		zone := min(edge_size * EDGE_SHARE, f32(EDGE_PX / state.camera.zoom))

		if along < edge_start + zone || along > edge_start + edge_size - zone {
			target_idx = parent_idx
		}
	}

	container_node := &frame.nodes[target_idx]
	is_row := container_node.layout == .Row || container_node.layout == .Grid
	wraps := container_node.wrap || container_node.layout == .Grid
	drop_index := 0
	position := 0
	for child_idx := target_idx + 1; child_idx < int(container_node.end); child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if child.lifted {
			continue
		}

		position += 1
		if child.absolute {
			continue
		}

		child_box := child.box
		ahead: bool
		switch {
		case is_row && wraps:
			above := child_box.y + child_box.h <= point_y
			left_on_same_line := child_box.y <= point_y && child_box.x + child_box.w * 0.5 < point_x
			ahead = above || left_on_same_line
		case is_row:
			ahead = child_box.x + child_box.w * 0.5 < point_x
		case:
			ahead = child_box.y + child_box.h * 0.5 < point_y
		}

		if ahead {
			drop_index = position
		}
	}

	container_id := str_get(frame, container_node.id)
	drop_at(frame_idx, container_id, drop_index)
}

// Lays the frame out from its nodes at the press with the lifted layers moved into box `target`
// at index, or where they were when there is none.
drop_at :: proc(frame_idx: int, target: string, index: int) {
	drag := &state.editor.drag
	if drag.applied && string(drag.target[:]) == target && drag.index == index {
		return
	}

	clear(&drag.target)
	append(&drag.target, target)
	drag.index = index
	drag.applied = true

	frame := &state.frames[frame_idx]
	copy(frame.nodes[:], drag.original[:])
	for node_idx in drag.moved {
		frame.nodes[node_idx].lifted = true
	}

	target_idx := -1
	if target != "" {
		for &node, i in frame.nodes {
			if str_get(frame, node.id) == target {
				target_idx = i
				break
			}
		}
	}

	if target_idx >= 0 {
		clear(&drag.scratch)
		emit_tree(frame, &drag.scratch, 0, target_idx, index)
		copy(frame.nodes[:], drag.scratch[:])
	}

	reindex_nodes(frame_idx)
	frame.dirty = true
	scene_changed()
}

// Appends the subtree of node_idx in pre-order without the lifted layers, which go among target's
// children at index.
emit_tree :: proc(frame: ^Frame, out: ^[dynamic]Node, node_idx, target, index: int) {
	out_idx := len(out)
	append(out, frame.nodes[node_idx])
	placed := node_idx != target
	position := 0

	for child_idx := node_idx + 1;
	    child_idx < int(frame.nodes[node_idx].end);
	    child_idx = int(frame.nodes[child_idx].end) {
		if frame.nodes[child_idx].lifted {
			continue
		}

		if !placed && position == index {
			for moved_idx in state.editor.drag.moved {
				emit_tree(frame, out, moved_idx, -1, 0)
			}
			placed = true
		}

		emit_tree(frame, out, child_idx, target, index)
		position += 1
	}

	if !placed {
		for moved_idx in state.editor.drag.moved {
			emit_tree(frame, out, moved_idx, -1, 0)
		}
	}

	out[out_idx].end = u32(len(out))
}

// Points the index at the frame's nodes after they were reordered in place.
reindex_nodes :: proc(frame_idx: int) {
	frame := &state.frames[frame_idx]
	for &node, i in frame.nodes {
		ref, ok := node_ref_ptr(str_get(frame, node.id))
		if ok && ref.frame == u32(frame_idx) {
			ref.node = u32(i)
		}
	}
}

// A box the dragged layers can go into: a row or column, not dragged, and not an instance,
// whose layers come from its component.
container :: proc(frame: ^Frame, node_idx: int) -> bool {
	node := &frame.nodes[node_idx]
	if node.kind != .Box || node.layout == .None || node.lifted {
		return false
	}

	if strings.contains_rune(str_get(frame, node.id), '/') {
		return false
	}

	if int(node.end) == node_idx + 1 {
		return true
	}

	first_child := &frame.nodes[node_idx + 1]
	first_child_id := str_get(frame, first_child.id)
	return !strings.contains_rune(first_child_id, '/')
}

// The containers under (px, py) frame units from the outermost, skipping lifted layers. Returns
// how many.
containers_at :: proc(frame: ^Frame, px, py: f32, out: []int) -> int {
	count := 0
	node_idx := 0

	for node_idx < len(frame.nodes) && count < len(out) {
		node := &frame.nodes[node_idx]
		if node.lifted || !rect_contains(node.bounds, {px, py}) || node.opacity <= 0.002 {
			node_idx = int(node.end)
			continue
		}

		if node_contains(node, px, py) && container(frame, node_idx) {
			out[count] = node_idx
			count += 1
		}
		node_idx += 1
	}

	return count
}

// Moves an absolutely positioned node by (dx, dy) along the sides it is anchored to, as the
// server's offsetNodes does.
offset_node :: proc(node: ^Node, dx, dy: f32) {
	if .Left in node.anchors || .Right not_in node.anchors {
		node.x += dx
	}

	if .Right in node.anchors {
		node.right -= dx
	}

	if .Top in node.anchors || .Bottom not_in node.anchors {
		node.y += dy
	}

	if .Bottom in node.anchors {
		node.bottom -= dy
	}
}

// Ends the drag. Kept, the frame stays laid out with the drop until the server's document
// replaces it; otherwise, or when the layers end where they were, it goes back.
node_drag_end :: proc(keep: bool) -> (Drop, string, int) {
	drag := &state.editor.drag
	if !drag.active {
		return .None, "", 0
	}

	drag.active = false
	scene_changed()
	frame_idx := frame_slot(string(drag.root[:]))
	if frame_idx < 0 {
		return .None, "", 0
	}

	frame := &state.frames[frame_idx]
	for &node in frame.nodes {
		node.lifted = false
	}

	changed := false
	for node, i in frame.nodes {
		if node.id != drag.original[i].id {
			changed = true
			break
		}
	}

	switch {
	case drag.free && keep:
		return .Offset, "", 0
	case !drag.free && keep && changed && len(drag.target) > 0:
		return .Into, string(drag.target[:]), drag.index
	}

	copy(frame.nodes[:], drag.original[:])
	reindex_nodes(frame_idx)
	frame.dirty = true
	return .None, "", 0
}

// The frame in slot frame_idx is replaced or reordered by a document: a drag of it has nothing to go
// back to.
node_drag_forget :: proc(frame_idx: int) {
	drag := &state.editor.drag
	if drag.active && (frame_idx < 0 || frame_slot(string(drag.root[:])) == frame_idx) {
		drag.active = false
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
	frame := &state.frames[ref.frame]
	node := &frame.nodes[ref.node]
	parent_box := frame.nodes[node.parent].box

	if .Left in edges || .Right in edges {
		node.w = f32(max(w, 1))
		node.w_mode = .Fixed
		node.percent_w = 0
		if node.absolute {
			node.x = f32(x - frame.x) - parent_box.x
			node.anchors += {.Left}
		}
	}

	if .Top in edges || .Bottom in edges {
		node.h = f32(max(h, 1))
		node.h_mode = .Fixed
		node.percent_h = 0
		if node.absolute {
			node.y = f32(y - frame.y) - parent_box.y
			node.anchors += {.Top}
		}
	}

	frame.dirty = true
	scene_changed()
	return true
}

// How far a lifted layer is drawn from its place in the layout, frame units: where it was at the
// press plus the pointer's offset. Zero for others.
lift_offset :: proc(frame: ^Frame, node_idx: int) -> [2]f32 {
	drag := &state.editor.drag
	node := &frame.nodes[node_idx]

	if !node.lifted || !drag.active {
		return {}
	}

	lifted_before := 0
	for j in 0 ..< node_idx {
		if frame.nodes[j].lifted {
			lifted_before += 1
		}
	}

	if lifted_before >= len(drag.origins) {
		return {}
	}

	origin := drag.origins[lifted_before]
	return {origin.x + f32(drag.dx) - node.box.x, origin.y + f32(drag.dy) - node.box.y}
}

// The dragged layers under the pointer, and the box they drop into outlined with its name; in
// the frame's own flow, which the frame's outline doesn't tell apart, a line marks their slot.
// Their selection box follows them (node_span).
draw_node_drag :: proc() {
	drag := &state.editor.drag
	if !drag.active || drag.free {
		return
	}

	frame_idx := frame_slot(string(drag.root[:]))
	if frame_idx < 0 {
		return
	}

	frame := &state.frames[frame_idx]
	pixel_ratio := state.pixel_ratio
	frame_transform := frame_xform(frame)

	target_ref, target_ok := node_ref(string(drag.target[:]))
	if target_ok && int(target_ref.frame) == frame_idx {
		target_node := &frame.nodes[target_ref.node]
		box := xform_rect(frame_transform, paint_box(target_node))
		stroke_rect(box, pixel_ratio, SELECT_COLOR, target_node.radius * frame_transform.scale)
		if target_ref.node != 0 {
			draw_tag(layer_name(frame, target_node), box.x, box.y - 4 * pixel_ratio, SELECT_COLOR)
		} else {
			for &slot in frame.nodes {
				if !slot.lifted {
					continue
				}

				inner := Rect {
					target_node.box.x + target_node.padding[3],
					target_node.box.y + target_node.padding[0],
					target_node.box.w - target_node.padding[1] - target_node.padding[3],
					target_node.box.h - target_node.padding[0] - target_node.padding[2],
				}

				line := Rect{inner.x, slot.box.y + slot.box.h * 0.5, inner.w, 0}
				if target_node.layout == .Row || target_node.layout == .Grid {
					line = {slot.box.x + slot.box.w * 0.5, inner.y, 0, inner.h}
				}

				line_on_screen := xform_rect(frame_transform, line)
				marker_x := line_on_screen.x
				if line_on_screen.w == 0 {
					marker_x -= pixel_ratio
				}

				marker_y := line_on_screen.y
				if line_on_screen.h == 0 {
					marker_y -= pixel_ratio
				}

				marker := Rect {
					marker_x,
					marker_y,
					max(line_on_screen.w, 2 * pixel_ratio),
					max(line_on_screen.h, 2 * pixel_ratio),
				}
				fill_rect(marker, SELECT_COLOR)
				break
			}
		}
	}

	view := Rect{0, 0, state.css_w * state.pixel_ratio, state.css_h * state.pixel_ratio}
	for node_idx := 0; node_idx < len(frame.nodes); {
		node := &frame.nodes[node_idx]
		if !node.lifted {
			node_idx += 1
			continue
		}

		offset := lift_offset(frame, node_idx)
		lifted_transform := frame_transform
		lifted_transform.offset_x += offset.x * frame_transform.scale
		lifted_transform.offset_y += offset.y * frame_transform.scale
		draw_frame(frame, lifted_transform, view, node_idx, int(node.end))
		node_idx = int(node.end)
	}
}

// A short left-to-right text with its baseline at (x, y) device px, cut to TAG_CHARS characters.
draw_tag :: proc(text: string, x, y: f32, color: Color) {
	if !font_drawable(state.ui_font) {
		return
	}

	text := text
	buffer: [TAG_CHARS * 4 + 3]u8
	chars := 0

	for _, byte_idx in text {
		if chars == TAG_CHARS {
			length := copy(buffer[:], text[:byte_idx])
			length += copy(buffer[length:], "…")
			text = string(buffer[:length])
			break
		}
		chars += 1
	}

	font_px := LABEL_PX * state.pixel_ratio
	clip_frame := Clip_Frame {
		clip    = NO_CLIP,
		opacity = 1,
	}

	pen := x
	baseline := math.round(y)
	shaped := shape_plain(state.ui_font, text)
	for glyph in shaped_glyphs(shaped) {
		if .Hidden not_in glyph.flags && .Space not_in glyph.flags {
			glyph_x := pen + glyph.offset_x * font_px
			glyph_y := baseline - glyph.offset_y * font_px
			push_glyph(int(glyph.font), glyph.id, font_px, glyph_x, glyph_y, color, &clip_frame, 1)
		}

		pen += glyph.advance * font_px
	}
}

// A veil of the canvas background that breathes over each node in state.saving, which reads as the
// node fading while the server works.
draw_saving :: proc() {
	if len(state.saving) == 0 {
		return
	}

	phase := f32(math.sin(host_now() / SAVING_PERIOD_MS * 2 * math.PI))
	veil := with_alpha(state.background, 0.32 + 0.14 * phase)

	ids := string(state.saving[:])
	for id in strings.split_lines_iterator(&ids) {
		ref := node_ref(id) or_continue

		frame := &state.frames[ref.frame]
		node := &frame.nodes[ref.node]
		box, scale := node_overlay(frame, node)

		defer state.batch.space = DEVICE_SPACE
		veil_instance := Instance {
			rect   = {box.x, box.y, box.w, box.h},
			radii  = node.radius * scale,
			clip   = NO_CLIP,
			color0 = veil,
			params = {1, 0, 0, 1},
			meta   = {u8(Instance_Kind.Rect), u8(Instance_Fill.Solid), 0, 0},
		}
		batch_push(&state.batch, veil_instance)
	}

	state.more_frames = true
}
