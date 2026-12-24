package renderer

import "base:runtime"
import "core:math"
import "core:slice"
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

// Nodes this faint are skipped by picking, the layers panel and the marquee.
@(private = "file")
VISIBLE_OPACITY :: 0.002

// World units within which two edges count as lined up.
@(private = "file")
SAME_POSITION :: 0.01

// Measured gaps narrower than this (world units) draw nothing.
@(private = "file")
MIN_MEASURED_GAP :: 0.05

editor_init :: proc() {
	state.editor.guides = make([dynamic][4]f64, 0, 16, state.allocator)
	state.editor.out = make([dynamic]u8, 0, 1024, state.allocator)
}

// Parent indices follow the pre-order tree; filled with each layout.
link_parents :: proc(frame: ^Frame) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	stack := make([dynamic]u32, 0, 32, context.temp_allocator)

	for &node, i in frame.nodes {
		for len(stack) > 0 {
			open_idx := stack[len(stack) - 1]
			if u32(i) < frame.nodes[open_idx].end {
				break
			}

			pop(&stack)
		}

		parent: u32 = 0
		if len(stack) > 0 {
			parent = stack[len(stack) - 1]
		}

		node.parent = parent
		if node.end > u32(i) + 1 {
			append(&stack, u32(i))
		}
	}
}

// A node's box in world units.
node_span :: proc(frame: ^Frame, node_idx: int) -> Span4 {
	box := paint_box(frame, &frame.nodes[node_idx])
	x := frame.x + f64(box.x)
	y := frame.y + f64(box.y)

	return {x, y, x + f64(box.w), y + f64(box.h)}
}

id_span :: proc(id: string) -> (Span4, bool) {
	ref, ok := node_ref(id)
	if !ok do return {}, false

	frame := &state.frames[ref.frame]

	return node_span(frame, int(ref.node)), true
}

span_union :: proc(a, b: Span4) -> Span4 {
	return {min(a.x0, b.x0), min(a.y0, b.y0), max(a.x1, b.x1), max(a.y1, b.y1)}
}

// World to device px.
device_x :: #force_inline proc(x: f64) -> f32 {
	return f32((x - state.camera.x) * state.camera.zoom * f64(state.pixel_ratio))
}
device_y :: #force_inline proc(y: f64) -> f32 {
	return f32((y - state.camera.y) * state.camera.zoom * f64(state.pixel_ratio))
}
device_rect :: proc(span: Span4) -> Rect {
	x0 := device_x(span.x0)
	y0 := device_y(span.y0)
	return {x0, y0, device_x(span.x1) - x0, device_y(span.y1) - y0}
}

// Topmost painted node of the frame under (x, y) in frame units, -1 when outside it: the
// last one in paint order.
leaf_at :: proc(frame: ^Frame, x, y: f32) -> int {
	if !frame_root_contains(frame, x, y) do return -1

	return leaf_at_inside(frame, x, y)
}

@(private = "file")
frame_root_contains :: proc(frame: ^Frame, x, y: f32) -> bool {
	if len(frame.nodes) == 0 do return false

	root := &frame.nodes[0]
	if root.warp_index == 0 && root.projection_index == 0 {
		return rect_contains(root.bounds, {x, y})
	}
	if warp := warp_of(frame, root); warp != nil {
		if warp.hidden do return false
		if warp.above == 0 do return rect_contains(root.bounds, {x, y})
	}

	return bounds_contain(frame, root, x, y)
}

@(private = "file")
leaf_at_inside :: proc(frame: ^Frame, x, y: f32) -> int {
	// Paint ranges of a clip the point is outside of, where only fixed nodes it does not hold can
	// be hit, and of the fixed subtrees in them, where the rest can again.
	Range :: struct {
		end:     int,
		clip:    int, // the clipping node of a blocked range
		blocked: bool,
	}
	ranges := make([dynamic]Range, 0, 8, context.temp_allocator)

	hit := -1
	for paint_pos := 0; paint_pos < len(frame.nodes); {
		node_idx := paint_node(frame, paint_pos)
		node := &frame.nodes[node_idx]
		span := paint_span(frame, node_idx)
		for len(ranges) > 0 && ranges[len(ranges) - 1].end <= paint_pos {
			pop(&ranges)
		}
		blocked := len(ranges) > 0 && ranges[len(ranges) - 1].blocked
		if blocked && node.fixed {
			// Free unless a clip at or above its containing block is what blocks it.
			free := true
			#reverse for held in ranges {
				if !held.blocked do break
				if held.clip <= int(node.anchor) do free = false
			}
			if free {
				append(&ranges, Range{end = paint_pos + span})
				blocked = false
			}
		}

		invisible := node.opacity <= VISIBLE_OPACITY
		if invisible ||
		   !bounds_contain(frame, node, x, y) ||
		   escaped(frame, node_idx, paint_pos, x, y) {
			paint_pos += span
			continue
		}

		inside := !blocked && node_contains(frame, node, x, y)
		if !blocked && node.clip && node.clip_axis == .Both && !inside {
			append(&ranges, Range{end = paint_pos + span, clip = node_idx, blocked = true})
		}
		if inside && node.marker == .None && !node.part do hit = node_idx

		paint_pos += 1
	}

	return hit
}

// Whether paint order lifts the node out of its parent's subtree, past a clip of an ancestor
// that the point is outside of.
escaped :: proc(frame: ^Frame, node_idx, paint_pos: int, x, y: f32) -> bool {
	if len(frame.paint) == 0 || node_idx == 0 do return false

	parent_idx := int(frame.nodes[node_idx].parent)
	parent_pos := paint_index(frame, parent_idx)
	if paint_pos > parent_pos && paint_pos < parent_pos + paint_span(frame, parent_idx) {
		return false
	}

	return ancestor_clips_out(frame, node_idx, x, y)
}

// Whether a clip that holds the node leaves the point out: its ancestors', but for those between
// a fixed node and its containing block.
ancestor_clips_out :: proc(frame: ^Frame, node_idx: int, x, y: f32) -> bool {
	next :: proc(frame: ^Frame, node_idx: int) -> int {
		node := &frame.nodes[node_idx]
		return int(node.anchor) if node.fixed else int(node.parent)
	}

	for ancestor := next(frame, node_idx); ancestor > 0; ancestor = next(frame, ancestor) {
		ancestor_node := &frame.nodes[ancestor]
		clips := ancestor_node.clip && ancestor_node.clip_axis == .Both
		if clips && !node_contains(frame, ancestor_node, x, y) {
			return true
		}
	}

	return false
}

// The selection is exactly one frame or layer: it shows resize handles.
selected_one :: proc() -> (Node_Ref, bool) {
	selection := string(state.selection[:])
	several := strings.contains_rune(selection, '\n')
	if selection == "" || several || .Readonly in state.options {
		return {}, false
	}

	ref, ok := node_ref(selection)

	return ref, ok
}

// Handle centers in CSS px: nw, n, ne, e, se, s, sw, w. Only the corners draw; the edges are
// invisible grab zones along the sides.
handle_points :: proc(span: Span4) -> [8][2]f64 {
	zoom := state.camera.zoom
	x0 := (span.x0 - state.camera.x) * zoom
	y0 := (span.y0 - state.camera.y) * zoom
	x1 := (span.x1 - state.camera.x) * zoom
	y1 := (span.y1 - state.camera.y) * zoom
	mid_x := (x0 + x1) * 0.5
	mid_y := (y0 + y1) * 0.5

	return {
		{x0, y0},
		{mid_x, y0},
		{x1, y0},
		{x1, mid_y},
		{x1, y1},
		{mid_x, y1},
		{x0, y1},
		{x0, mid_y},
	}
}

// Edge zones are off on nodes too small on screen to tell them from the corners.
handle_shown :: proc(span: Span4, handle: int) -> bool {
	if handle % 2 == 0 do return true

	zoom := state.camera.zoom
	wide_enough := (span.x1 - span.x0) * zoom >= 4 * HANDLE_PX
	tall_enough := (span.y1 - span.y0) * zoom >= 4 * HANDLE_PX

	return wide_enough && tall_enough
}

// What a press at (screen_x, screen_y) CSS px grabs: a resize handle of the selected frame, a
// frame's name label, or the node to select given the selected node `from`. A click outside the
// frame's layers selects the frame itself, and inside them stays at the depth reached: the child,
// toward the deepest node under the point, of the deepest container of `from` that holds that
// node. So it picks siblings of `from` and of its containers, and keeps `from` for a point inside it.
pick :: proc(
	screen_x, screen_y: f64,
	from: string,
	flags: Pick_Flags,
) -> (
	zone: Pick_Zone,
	handle: int,
	id: string,
) {
	layout_dirty_frames()

	selected_ref, has_selected := selected_one()
	if has_selected && .Descend not_in flags {
		selected_frame := &state.frames[selected_ref.frame]
		selected_span := node_span(selected_frame, int(selected_ref.node))
		points := handle_points(selected_span)
		selected_id := str_get(selected_frame, selected_frame.nodes[selected_ref.node].id)
		grab_radius := HANDLE_PX * 0.5 + HANDLE_SLOP

		for corner := 0; corner < 8; corner += 2 {
			near_x := abs(screen_x - points[corner].x) <= grab_radius
			near_y := abs(screen_y - points[corner].y) <= grab_radius
			if near_x && near_y do return .Handle, corner, selected_id
		}

		x0 := points[0].x
		y0 := points[0].y
		x1 := points[4].x
		y1 := points[4].y

		// Too short for all its edges, such as a line of text from afar, a node still has its sides.
		is_line := y1 - y0 < 4 * HANDLE_PX && y1 - y0 >= HANDLE_PX && x1 - x0 >= 4 * HANDLE_PX
		if is_line && abs(screen_y - points[3].y) <= (y1 - y0) / 4 {
			if abs(screen_x - x1) <= HANDLE_SLOP do return .Handle, 3, selected_id
			if abs(screen_x - x0) <= HANDLE_SLOP do return .Handle, 7, selected_id
		}

		if handle_shown(selected_span, 1) {
			between_y := screen_y > y0 && screen_y < y1
			between_x := screen_x > x0 && screen_x < x1

			switch {
			case between_x && abs(screen_y - y0) <= HANDLE_SLOP:
				return .Handle, 1, selected_id
			case between_y && abs(screen_x - x1) <= HANDLE_SLOP:
				return .Handle, 3, selected_id
			case between_x && abs(screen_y - y1) <= HANDLE_SLOP:
				return .Handle, 5, selected_id
			case between_y && abs(screen_x - x0) <= HANDLE_SLOP:
				return .Handle, 7, selected_id
			}
		}
	}

	world_x := state.camera.x + screen_x / state.camera.zoom
	world_y := state.camera.y + screen_y / state.camera.zoom
	from_ref, has_from := node_ref(from)

	spans := frame_spans()
	zone_h := LABEL_ZONE_PX / state.camera.zoom
	#reverse for bounds, frame_idx in state.frame_bounds {
		span := spans[frame_idx]
		in_bounds_x := world_x >= bounds.x0 && world_x <= bounds.x1
		in_bounds_y := world_y >= bounds.y0 && world_y <= bounds.y1
		near_label_x := world_x >= span.x0 && world_x <= span.x1 + zone_h
		near_label_y := world_y >= span.y0 - zone_h && world_y < span.y0
		in_bounds := in_bounds_x && in_bounds_y
		near_label := near_label_x && near_label_y
		if !in_bounds && !near_label do continue

		frame := &state.frames[frame_idx]
		if len(frame.nodes) == 0 do continue

		if .Descend not_in flags && .Hide_Labels not_in state.options {
			if label_span_valid(span) {
				zoom := state.camera.zoom
				screen_w := (span.x1 - span.x0) * zoom
				if screen_w >= LABEL_MIN_PX {
					band_limit_x := span.x0 + screen_w / zoom
					in_band_y := world_y >= span.y0 - LABEL_ZONE_PX / zoom && world_y < span.y0
					in_band_x := world_x >= span.x0 && world_x <= band_limit_x
					if in_band_x && in_band_y {
						band, has_band := label_box(frame_idx)
						exact_x := world_x >= band.x0 && world_x <= band.x1
						exact_y := world_y >= band.y0 && world_y < band.y1
						if has_band && exact_x && exact_y && label_clear(frame_idx, band) {
							return .Label, -1, frame_id(frame)
						}
					}
				}
			}
		}

		leaf_x := f32(world_x - frame.x)
		leaf_y := f32(world_y - frame.y)
		if !frame_root_contains(frame, leaf_x, leaf_y) do continue

		leaf := leaf_at_inside(frame, leaf_x, leaf_y)
		if leaf < 0 do continue

		inside :: proc(frame: ^Frame, outer, node_idx: int) -> bool {
			return outer < node_idx && u32(node_idx) < frame.nodes[outer].end
		}

		toward :: proc(frame: ^Frame, top, leaf: int) -> int {
			ancestor := leaf
			for ancestor > top && int(frame.nodes[ancestor].parent) != top {
				ancestor = int(frame.nodes[ancestor].parent)
			}

			return ancestor
		}

		from_in_frame := has_from && int(from_ref.frame) == frame_idx
		from_node := int(from_ref.node)

		if .Descend in flags {
			if !from_in_frame || !inside(frame, from_node, leaf) {
				return .None, -1, ""
			}

			child_idx := toward(frame, from_node, leaf)
			frame_set_lazy(frame_idx, false)
			return .Node, -1, str_get(frame, frame.nodes[child_idx].id)
		}

		if .Deep in flags {
			frame_set_lazy(frame_idx, false)
			return .Node, -1, str_get(frame, frame.nodes[leaf].id)
		}

		// The first click takes the whole frame, so it can be moved or copied; a double click goes in.
		if !from_in_frame || from_ref.node == 0 {
			return .Node, -1, frame_id(frame)
		}

		if leaf == 0 {
			root_zone := Pick_Zone.Node
			if frame.nodes[0].end > 1 {
				root_zone = .Body
			}

			return root_zone, -1, frame_id(frame)
		}

		top := 0
		if from_in_frame && from_ref.node != 0 {
			first_container := int(frame.nodes[from_ref.node].parent)
			for container_idx := first_container;
			    container_idx > 0;
			    container_idx = int(frame.nodes[container_idx].parent) {
				if inside(frame, container_idx, leaf) {
					top = container_idx
					break
				}
			}
		}

		child_idx := toward(frame, top, leaf)

		return .Node, -1, str_get(frame, frame.nodes[child_idx].id)
	}

	return .None, -1, ""
}

// Where a frame's name label sits in world units: above its top-left corner, as wide as the
// name and at most the frame. Hidden like Figma's when the frame is too narrow on screen or
// another frame reaches into that band, which the label would cover.
label_band :: proc(frame_idx: int) -> (band: Span4, shown: bool) {
	ok: bool
	band, ok = label_box(frame_idx)
	shown = ok && label_clear(frame_idx, band)

	return band, shown
}

@(private = "file")
Label_Cell :: struct {
	x, y: i64,
}

@(private = "file")
Label_Cell_Entry :: struct {
	cell:      Label_Cell,
	frame_idx: int,
}

@(private = "file")
MAX_LABEL_CELLS :: 64

@(private = "file")
label_spans_gen: u64

@(private = "file")
label_grid_stale: bool

@(private = "file")
label_grid_cell: f64

@(private = "file")
label_grid_entries: [dynamic]Label_Cell_Entry

@(private = "file")
label_grid_huge: [dynamic]int

@(private = "file")
label_widths: [dynamic]f32

@(private = "file")
label_widths_gen: [dynamic]u64

label_box :: proc(frame_idx: int) -> (band: Span4, ok: bool) {
	frame := &state.frames[frame_idx]
	if len(frame.nodes) == 0 || .Hide_Labels in state.options || frame_plain(frame) {
		return {}, false
	}

	root_span, has_span := frame_span(frame_idx)
	if !has_span do return {}, false

	zoom := state.camera.zoom
	screen_w := (root_span.x1 - root_span.x0) * zoom
	if screen_w < LABEL_MIN_PX do return {}, false

	text_w := label_text_width(frame_idx, frame)
	label_w := min(text_w, screen_w)
	label := Span4 {
		root_span.x0,
		root_span.y0 - LABEL_ZONE_PX / zoom,
		root_span.x0 + label_w / zoom,
		root_span.y0,
	}

	return label, true
}

frame_span :: proc(frame_idx: int) -> (span: Span4, ok: bool) {
	spans := frame_spans()
	span = spans[frame_idx]
	if !label_span_valid(span) do return {}, false

	return span, true
}

label_text_width :: proc(frame_idx: int, frame: ^Frame) -> f64 {
	if len(label_widths) != len(state.frames) {
		resize(&label_widths, len(state.frames))
		resize(&label_widths_gen, len(state.frames))
	}
	if state.scene_gen == 0 || label_widths_gen[frame_idx] != state.scene_gen {
		label_widths[frame_idx] = ui_text_width(frame_label(frame), LABEL_PX)
		label_widths_gen[frame_idx] = state.scene_gen
	}

	return f64(label_widths[frame_idx])
}

label_span_valid :: proc(span: Span4) -> bool {
	return(
		span.x0 <= span.x1 &&
		span.y0 <= span.y1 &&
		span.x0 > -1e300 &&
		span.x1 < 1e300 &&
		span.y0 > -1e300 &&
		span.y1 < 1e300 \
	)
}

label_span_overlaps :: proc(other, band: Span4) -> bool {
	overlaps_x := other.x0 < band.x1 && band.x0 < other.x1
	overlaps_y := other.y0 < band.y1 && band.y0 < other.y1
	return overlaps_x && overlaps_y
}

label_cell_before :: proc(a, b: Label_Cell_Entry) -> bool {
	if a.cell.x != b.cell.x do return a.cell.x < b.cell.x
	return a.cell.y < b.cell.y
}

label_clear :: proc(frame_idx: int, band: Span4) -> bool {
	spans := frame_spans()
	if label_grid_stale do label_grid_rebuild()
	for i in label_grid_huge {
		if i == frame_idx do continue
		if label_span_overlaps(spans[i], band) do return false
	}

	cell := label_grid_cell
	fx0 := math.floor(band.x0 / cell)
	fx1 := math.floor(band.x1 / cell)
	fy0 := math.floor(band.y0 / cell)
	fy1 := math.floor(band.y1 / cell)
	cell_count := (fx1 - fx0 + 1) * (fy1 - fy0 + 1)
	out_of_range :=
		math.is_nan(fx0) ||
		math.is_nan(fx1) ||
		math.is_nan(fy0) ||
		math.is_nan(fy1) ||
		math.abs(fx0) > 1e15 ||
		math.abs(fx1) > 1e15 ||
		math.abs(fy0) > 1e15 ||
		math.abs(fy1) > 1e15
	if out_of_range || cell_count > f64(len(spans)) {
		for other, i in spans {
			if i == frame_idx do continue
			if label_span_overlaps(other, band) do return false
		}

		return true
	}

	qx0 := i64(fx0)
	qx1 := i64(fx1)
	qy0 := i64(fy0)
	qy1 := i64(fy1)
	entries := label_grid_entries[:]
	for cx := qx0; cx <= qx1; cx += 1 {
		for cy := qy0; cy <= qy1; cy += 1 {
			lo := 0
			hi := len(entries)
			for lo < hi {
				mid := lo + (hi - lo) / 2
				entry_cell := entries[mid].cell
				before := entry_cell.x < cx || (entry_cell.x == cx && entry_cell.y < cy)
				if before {
					lo = mid + 1
				} else {
					hi = mid
				}
			}

			for j := lo; j < len(entries); j += 1 {
				if entries[j].cell.x != cx || entries[j].cell.y != cy do break

				other_idx := entries[j].frame_idx
				if other_idx == frame_idx do continue
				if label_span_overlaps(spans[other_idx], band) do return false
			}
		}
	}

	return true
}

frame_spans :: proc() -> []Span4 {
	if label_spans_gen == state.scene_gen && len(state.label_spans) == len(state.frames) {
		return state.label_spans[:]
	}

	if len(state.label_spans) != len(state.frames) do label_grid_stale = true
	resize(&state.label_spans, len(state.frames))
	resize(&state.frame_bounds, len(state.frames))
	for slot in 0 ..< len(state.frames) {
		span_refresh(slot)
	}
	label_spans_gen = state.scene_gen

	return state.label_spans[:]
}

// scene_moved for a change to one frame: the spans of the others stay good. Screens load on most
// frames of a pan.
scene_moved_slot :: proc(slot: int) {
	others_fresh :=
		label_spans_gen == state.scene_gen && len(state.label_spans) == len(state.frames)
	scene_moved()
	if !others_fresh do return

	span_refresh(slot)
	label_spans_gen = state.scene_gen
}

@(private = "file")
span_refresh :: proc(slot: int) {
	frame := &state.frames[slot]
	span := Span4{math.INF_F64, math.INF_F64, -math.INF_F64, -math.INF_F64}
	if len(frame.nodes) > 0 && !frame_plain(frame) {
		span = node_span(frame, 0)
	}

	state.frame_bounds[slot] = frame_world_bounds(frame)
	if state.label_spans[slot] != span {
		state.label_spans[slot] = span
		label_grid_stale = true
	}
}

// A rect of the canvas in device px, with room px around it, in world units.
world_span :: proc(rect: Rect, room: f32) -> Span4 {
	scale := state.camera.zoom * f64(state.pixel_ratio)
	return {
		state.camera.x + f64(rect.x - room) / scale,
		state.camera.y + f64(rect.y - room) / scale,
		state.camera.x + f64(rect.x + rect.w + room) / scale,
		state.camera.y + f64(rect.y + rect.h + room) / scale,
	}
}

// What a frame covers in world units, a little larger than exact: outside it, nothing of the frame
// is there. Everywhere when its root is projected.
@(private = "file")
frame_world_bounds :: proc(frame: ^Frame) -> Span4 {
	if len(frame.nodes) == 0 do return {math.INF_F64, math.INF_F64, -math.INF_F64, -math.INF_F64}

	root := &frame.nodes[0]
	if root.warp_index != 0 || root.projection_index != 0 {
		return {-math.INF_F64, -math.INF_F64, math.INF_F64, math.INF_F64}
	}

	bounds := rect_union(root.bounds, root.box)
	x := frame.x + f64(bounds.x)
	y := frame.y + f64(bounds.y)
	w := f64(bounds.w)
	h := f64(bounds.h)
	slack := 1 + (abs(f64(bounds.x)) + abs(f64(bounds.y)) + w + h) * 1e-6
	return {x - slack, y - slack, x + w + slack, y + h + slack}
}

label_grid_rebuild :: proc() {
	if label_grid_entries == nil {
		label_grid_entries = make(
			[dynamic]Label_Cell_Entry,
			0,
			4 * len(state.label_spans),
			state.allocator,
		)
	}
	if label_grid_huge == nil {
		label_grid_huge = make([dynamic]int, 0, 16, state.allocator)
	}
	clear(&label_grid_entries)
	clear(&label_grid_huge)
	label_grid_stale = false

	// Cells about the size of a frame.
	area: f64
	area_count := 0
	for span in state.label_spans {
		if !label_span_valid(span) || span.x1 <= span.x0 || span.y1 <= span.y0 do continue

		area += (span.x1 - span.x0) * (span.y1 - span.y0)
		area_count += 1
	}
	label_grid_cell = 1
	if area_count > 0 do label_grid_cell = math.sqrt(area / f64(area_count))
	if !finite(label_grid_cell) || label_grid_cell <= 0 do label_grid_cell = 1

	cell := label_grid_cell
	for span, i in state.label_spans {
		if !label_span_valid(span) do continue

		fx0 := math.floor(span.x0 / cell)
		fx1 := math.floor(span.x1 / cell)
		fy0 := math.floor(span.y0 / cell)
		fy1 := math.floor(span.y1 / cell)
		cells := (fx1 - fx0 + 1) * (fy1 - fy0 + 1)
		out_of_range :=
			math.abs(fx0) > 1e15 ||
			math.abs(fx1) > 1e15 ||
			math.abs(fy0) > 1e15 ||
			math.abs(fy1) > 1e15
		if out_of_range || cells > f64(MAX_LABEL_CELLS) {
			append(&label_grid_huge, i)
			continue
		}

		cx0 := i64(fx0)
		cx1 := i64(fx1)
		cy0 := i64(fy0)
		cy1 := i64(fy1)
		for cx := cx0; cx <= cx1; cx += 1 {
			for cy := cy0; cy <= cy1; cy += 1 {
				append(&label_grid_entries, Label_Cell_Entry{cell = {cx, cy}, frame_idx = i})
			}
		}
	}

	slice.sort_by(label_grid_entries[:], label_cell_before)
}

frame_label :: proc(frame: ^Frame) -> string {
	name := str_get(frame, frame.name)
	if name != "" do return name

	return frame_id(frame)
}

// The layers a selection key moves to: the children of `id` (Enter), written '\n' separated to
// state.editor.out. Returns how many.
node_children :: proc(id: string) -> int {
	clear(&state.editor.out)
	ref, ok := node_ref(id)
	if !ok do return 0

	layout_dirty_frames()
	frame := &state.frames[ref.frame]
	parent_idx := int(ref.node)
	count := 0

	for child_idx := parent_idx + 1;
	    child_idx < int(frame.nodes[parent_idx].end);
	    child_idx = int(frame.nodes[child_idx].end) {
		child_id := str_get(frame, frame.nodes[child_idx].id)
		out_line(child_id)
		count += 1
	}

	return count
}

out_line :: proc(parts: ..string) {
	if len(state.editor.out) > 0 {
		append(&state.editor.out, '\n')
	}

	for part, i in parts {
		if i > 0 do append(&state.editor.out, '\t')

		for character in transmute([]u8)part {
			out_character := character
			if character == '\t' || character == '\n' || character == '\r' {
				out_character = ' '
			}

			append(&state.editor.out, out_character)
		}
	}
}

// A layer's icon name, the symbol designLayerIcons (internal/views/design_panels.templ) draws.
layer_icon :: proc(frame: ^Frame, node_idx: int) -> string {
	node := &frame.nodes[node_idx]
	switch {
	case node_idx == 0:
		return "frame"
	case node.video.len > 0:
		return "video"
	case node.kind != .Box:
		return NODE_KIND_NAMES[node.kind]
	case is_instance(frame, node_idx):
		return "instance"
	}

	if node.layout == .Row do return "row"

	return "column"
}

// A placed component: its expanded layers have ids under its own, as in 857-2/856-1.
is_instance :: proc(frame: ^Frame, node_idx: int) -> bool {
	node := &frame.nodes[node_idx]
	if node.end <= u32(node_idx) + 1 {
		return false
	}

	id := str_get(frame, node.id)
	child_id := str_get(frame, frame.nodes[node_idx + 1].id)
	return len(child_id) > len(id) && strings.has_prefix(child_id, id) && child_id[len(id)] == '/'
}

layer_name :: proc(frame: ^Frame, node: ^Node) -> string {
	name := str_get(frame, node.name)
	if name != "" do return name

	return NODE_KIND_NAMES[node.kind]
}

// A frame's layers for the layers panel, the way Figma lists them: depth first, the topmost
// layer first. Lines "id\tname\ticon\tdepth\tchildren\tvisible" at state.editor.out, children and visible
// 0 or 1. Returns how many.
layer_rows :: proc(root: string) -> int {
	clear(&state.editor.out)
	ref, ok := node_ref(root)
	if !ok || ref.node != 0 {
		return 0
	}

	frame := &state.frames[ref.frame]

	return layer_rows_of(frame, 0, 1)
}

layer_rows_of :: proc(frame: ^Frame, parent_idx, depth: int) -> int {
	count := 0
	children := children_of(frame, parent_idx)

	#reverse for child_idx in children {
		child := &frame.nodes[child_idx]

		has_children := "0"
		if child.end > u32(child_idx) + 1 {
			has_children = "1"
		}

		visible := "0"
		if child.opacity > VISIBLE_OPACITY do visible = "1"

		depth_buf: [16]u8
		child_id := str_get(frame, child.id)
		name := layer_name(frame, child)
		icon := layer_icon(frame, child_idx)
		depth_text := format_px(depth_buf[:], f64(depth))
		out_line(child_id, name, icon, depth_text, has_children, visible)

		count += 1 + layer_rows_of(frame, child_idx, depth + 1)
	}

	return count
}

// Child indices of node `parent_idx` in paint order, in the temp allocator.
children_of :: proc(frame: ^Frame, parent_idx: int) -> []int {
	children := make([dynamic]int, 0, 8, context.temp_allocator)
	for child_idx := parent_idx + 1;
	    child_idx < int(frame.nodes[parent_idx].end);
	    child_idx = int(frame.nodes[child_idx].end) {
		if frame.nodes[child_idx].marker == .None && !frame.nodes[child_idx].part do append(&children, child_idx)
	}

	return children[:]
}

// Node `parent_idx`'s children in paint order, the bottom one first.
painted_children :: proc(frame: ^Frame, parent_idx: int) -> []int {
	children := make([dynamic]int, 0, 8, context.temp_allocator)
	for child_idx := parent_idx + 1;
	    child_idx < int(frame.nodes[parent_idx].end);
	    child_idx = int(frame.nodes[child_idx].end) {
		if frame.nodes[child_idx].marker == .None && !frame.nodes[child_idx].part do append(&children, child_idx)
	}

	for i in 1 ..< len(children) {
		for j := i;
		    j > 0 && paint_index(frame, children[j - 1]) > paint_index(frame, children[j]);
		    j -= 1 {
			children[j - 1], children[j] = children[j], children[j - 1]
		}
	}

	return children[:]
}

MAX_STACK_LAYERS :: 200

layers_under :: proc(frame: ^Frame, node_idx, depth: int, x, y: f32) -> int {
	node := &frame.nodes[node_idx]
	inside := node_contains(frame, node, x, y)
	clipped_out := node.clip && !inside
	invisible := node.opacity <= VISIBLE_OPACITY
	if !bounds_contain(frame, node, x, y) || clipped_out || invisible {
		return 0
	}

	count := 0
	if inside {
		name: string
		if node_idx == 0 {
			name = frame_label(frame)
		} else {
			name = layer_name(frame, node)
		}

		depth_buf: [16]u8
		node_id := str_get(frame, node.id)
		icon := layer_icon(frame, node_idx)
		depth_text := format_px(depth_buf[:], f64(depth))
		out_line(node_id, name, icon, depth_text)
		count = 1
	}

	child_depth := depth
	if inside do child_depth = depth + 1

	children := painted_children(frame, node_idx)

	#reverse for child_idx in children {
		if count >= MAX_STACK_LAYERS do break

		count += layers_under(frame, child_idx, child_depth, x, y)
	}

	return count
}

// The node a selection key moves to: the parent, the first child, or the next or previous
// sibling (frames cycle through the page's frames).
node_nav :: proc(id: string, op: Nav) -> string {
	PASSED_SELF :: -2

	ref, ok := node_ref(id)
	if !ok do return ""

	layout_dirty_frames()
	frame := &state.frames[ref.frame]
	node_idx := int(ref.node)

	switch op {
	case .Parent:
		if node_idx == 0 do return ""

		parent_idx := frame.nodes[node_idx].parent
		return str_get(frame, frame.nodes[parent_idx].id)

	case .First_Child:
		has_children := int(frame.nodes[node_idx].end) > node_idx + 1
		if !has_children do return ""

		return str_get(frame, frame.nodes[node_idx + 1].id)

	case .Next, .Prev:
		step := -1
		if op == .Next do step = 1

		if node_idx == 0 {
			frame_count := len(state.frames)
			next_frame_idx := (int(ref.frame) + step + frame_count) % frame_count
			return frame_id(&state.frames[next_frame_idx])
		}

		parent_idx := int(frame.nodes[node_idx].parent)
		first := parent_idx + 1
		last := parent_idx + 1
		prev := -1
		after := -1

		for child_idx := parent_idx + 1;
		    child_idx < int(frame.nodes[parent_idx].end);
		    child_idx = int(frame.nodes[child_idx].end) {
			if child_idx == node_idx {
				after = PASSED_SELF
			} else if after == PASSED_SELF {
				after = child_idx
			}

			if child_idx < node_idx do prev = child_idx

			last = child_idx
		}

		target := node_idx
		if op == .Next {
			target = first
			if after >= 0 do target = after
		} else {
			target = last
			if prev >= 0 do target = prev
		}

		return str_get(frame, frame.nodes[target].id)
	}

	return ""
}

marquee_set :: proc(x0, y0, x1, y1: f32) {
	state.editor.marquee = {min(x0, x1), min(y0, y1), abs(x1 - x0), abs(y1 - y0)}
	scene_moved()
}

// What the marquee touches: frames, or the children of `scope` when given. Writes the ids to
// state.editor.out.
marquee_pick :: proc(scope: string) -> int {
	layout_dirty_frames()
	clear(&state.editor.out)
	marquee := state.editor.marquee
	zoom := state.camera.zoom

	area := Span4 {
		state.camera.x + f64(marquee.x) / zoom,
		state.camera.y + f64(marquee.y) / zoom,
		state.camera.x + f64(marquee.x + marquee.w) / zoom,
		state.camera.y + f64(marquee.y + marquee.h) / zoom,
	}

	touches :: proc(a, b: Span4) -> bool {
		touches_x := a.x0 <= b.x1 && b.x0 <= a.x1
		touches_y := a.y0 <= b.y1 && b.y0 <= a.y1
		return touches_x && touches_y
	}

	add :: proc(id: string) {
		if len(state.editor.out) > 0 {
			append(&state.editor.out, '\n')
		}

		append(&state.editor.out, id)
	}

	count := 0
	if scope == "" {
		for &frame in state.frames {
			if len(frame.nodes) == 0 do continue

			root_span := node_span(&frame, 0)
			if touches(root_span, area) {
				add(frame_id(&frame))
				count += 1
			}
		}

		return count
	}

	ref, ok := node_ref(scope)
	if !ok do return 0

	frame := &state.frames[ref.frame]
	scope_idx := int(ref.node)

	for child_idx := scope_idx + 1;
	    child_idx < int(frame.nodes[scope_idx].end);
	    child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if child.opacity <= VISIBLE_OPACITY || child.part do continue

		child_span := node_span(frame, child_idx)
		if touches(child_span, area) {
			add(str_get(frame, child.id))
			count += 1
		}
	}

	return count
}

// Snaps the edges of a moved or resized frame (world rect `rect` = x, y, w, h) to the edges and
// centers of the other frames within threshold CSS px, and records guides where they line up.
snap_rect :: proc(id: string, rect: [4]f64, edges: Snap_Edges, threshold: f64) -> [4]f64 {
	layout_dirty_frames()
	clear(&state.editor.guides)
	scene_moved()
	out := rect

	if edges == {} {
		return out
	}

	tolerance := threshold / state.camera.zoom
	move := .Move in edges

	for axis in 0 ..< 2 {
		pos := out[axis]
		size := out[axis + 2]

		low_edge := Snap_Edge.Left
		high_edge := Snap_Edge.Right
		if axis == 1 {
			low_edge = .Top
			high_edge = .Bottom
		}

		sources: [3]f64
		source_count := 0
		if move || low_edge in edges {
			sources[source_count] = pos
			source_count += 1
		}

		if move {
			sources[source_count] = pos + size * 0.5
			source_count += 1
		}

		if move || high_edge in edges {
			sources[source_count] = pos + size
			source_count += 1
		}

		best := tolerance
		delta := 0.0
		found := false

		for &frame in state.frames {
			if len(frame.nodes) == 0 || snap_skips(&frame, id) {
				continue
			}

			other := node_span(&frame, 0)
			lines := [3]f64{other.y0, (other.y0 + other.y1) * 0.5, other.y1}
			if axis == 0 {
				lines = {other.x0, (other.x0 + other.x1) * 0.5, other.x1}
			}

			for source in sources[:source_count] {
				for line in lines {
					distance := line - source
					if abs(distance) <= best {
						best = abs(distance)
						delta = distance
						found = true
					}
				}
			}
		}

		if !found do continue

		switch {
		case move:
			out[axis] = pos + delta
		case low_edge in edges:
			out[axis] = pos + delta
			out[axis + 2] = max(size - delta, 1)
		case high_edge in edges:
			out[axis + 2] = max(size + delta, 1)
		}
	}

	// Guides wherever an edge or center of the result lines up with another frame's.
	result := Span4{out[0], out[1], out[0] + out[2], out[1] + out[3]}
	for &frame in state.frames {
		if len(frame.nodes) == 0 || snap_skips(&frame, id) {
			continue
		}

		other := node_span(&frame, 0)
		result_lines := [2][3]f64 {
			{result.x0, (result.x0 + result.x1) * 0.5, result.x1},
			{result.y0, (result.y0 + result.y1) * 0.5, result.y1},
		}
		other_lines := [2][3]f64 {
			{other.x0, (other.x0 + other.x1) * 0.5, other.x1},
			{other.y0, (other.y0 + other.y1) * 0.5, other.y1},
		}

		for axis in 0 ..< 2 {
			for line_idx in 0 ..< 3 {
				is_center := line_idx == 1
				if is_center && !move do continue

				for line in other_lines[axis] {
					if abs(line - result_lines[axis][line_idx]) > SAME_POSITION {
						continue
					}

					if axis == 0 {
						guide := [4]f64 {
							line,
							min(result.y0, other.y0),
							line,
							max(result.y1, other.y1),
						}
						append(&state.editor.guides, guide)
					} else {
						guide := [4]f64 {
							min(result.x0, other.x0),
							line,
							max(result.x1, other.x1),
							line,
						}
						append(&state.editor.guides, guide)
					}
				}
			}
		}
	}

	return out
}

// Snapping ignores the dragged frame and the others moving with it (the selection and, in a
// move, the raised frames, children included).
snap_skips :: proc(frame: ^Frame, id: string) -> bool {
	own_id := frame_id(frame)
	return own_id == id || frame.raised || own_id in state.selected
}

// Moves and resizes a frame's root box live, while its handles are dragged.
resize_frame :: proc(id: string, x, y, w, h: f64) -> bool {
	frame_idx := find_frame(id)
	if frame_idx < 0 do return false

	frame := &state.frames[frame_idx]
	root := &frame.nodes[0]
	frame.x = x
	frame.y = y
	node_set_size(frame, root, 0, f32(max(w, 1)))
	node_set_size(frame, root, 1, f32(max(h, 1)))
	root.w_mode = .Fixed
	root.h_mode = .Fixed

	frame.dirty = true
	scene_moved()

	return true
}

// Lengths in frame px: whole numbers, else one decimal.
format_px :: proc(buf: []u8, value: f64) -> string {
	rounded := math.round(abs(value) * 10) / 10
	whole := int(rounded)
	tenth := int(math.round((rounded - f64(whole)) * 10))
	if tenth == 10 {
		whole += 1
		tenth = 0
	}

	digits: [24]u8
	digit_count := 0
	for {
		digits[digit_count] = u8('0' + whole % 10)
		digit_count += 1
		whole /= 10
		if whole == 0 do break
	}

	written := 0
	for j := digit_count - 1; j >= 0 && written < len(buf); j -= 1 {
		buf[written] = digits[j]
		written += 1
	}

	if tenth != 0 && written + 2 <= len(buf) {
		buf[written] = '.'
		buf[written + 1] = u8('0' + tenth)
		written += 2
	}

	return string(buf[:written])
}

fill_rect :: proc(box: Rect, color: Color, radius: f32 = 0) {
	instance := Instance {
		rect   = {box.x, box.y, box.w, box.h},
		radii  = radius,
		clip   = NO_CLIP,
		color0 = color,
		params = {1, 0, 0, 1},
		meta   = {u8(Instance_Kind.Rect), u8(Instance_Fill.Solid), 0, 0},
	}
	batch_push(&state.batch, instance)
}

stroke_rect :: proc(box: Rect, width: f32, color: Color, radii: [4]f32 = {}) {
	instance := Instance {
		rect   = {box.x, box.y, box.w, box.h},
		radii  = radii,
		clip   = NO_CLIP,
		color1 = color,
		params = {width + 1, width, 0, 1},
		meta   = {u8(Instance_Kind.Rect), u8(Instance_Fill.None), 0, u8(Stroke_Align.Center)},
	}
	batch_push(&state.batch, instance)
}

// One device px wide lines, centered on whole pixels so they stay crisp.
hline :: proc(x0, x1, y: f32, color: Color) {
	thickness := max(state.pixel_ratio, 1)
	line := Rect{min(x0, x1), math.round(y - thickness * 0.5), abs(x1 - x0), thickness}
	fill_rect(line, color)
}
vline :: proc(x, y0, y1: f32, color: Color) {
	thickness := max(state.pixel_ratio, 1)
	line := Rect{math.round(x - thickness * 0.5), min(y0, y1), thickness, abs(y1 - y0)}
	fill_rect(line, color)
}

dashed :: proc(x0, y0, x1, y1: f32, color: Color) {
	dash := 4 * state.pixel_ratio
	gap := 3 * state.pixel_ratio
	period := dash + gap
	view_w := state.css_w * state.pixel_ratio
	view_h := state.css_h * state.pixel_ratio

	// Only the dashes on screen: zoomed in, a frame's edge is many screens long.
	if y0 == y1 {
		if y0 < -dash || y0 > view_h + dash do return

		start, end_x := min(x0, x1), min(max(x0, x1), view_w + period)
		if start < -period do start += math.floor((-period - start) / period) * period
		for x := start; x < end_x; x += period {
			hline(x, min(x + dash, max(x0, x1)), y0, color)
		}
	} else {
		if x0 < -dash || x0 > view_w + dash do return

		start, end_y := min(y0, y1), min(max(y0, y1), view_h + period)
		if start < -period do start += math.floor((-period - start) / period) * period
		for y := start; y < end_y; y += period {
			vline(x0, y, min(y + dash, max(y0, y1)), color)
		}
	}
}

ui_text_width :: proc(text: string, px: f32) -> f32 {
	total_w: f32
	shaped := shape_plain(state.ui_font, text)
	for glyph in shaped_glyphs(shaped) {
		total_w += glyph.advance * px
	}

	return total_w
}

// A pill with a short left-to-right text, centered on (center_x, center_y) device px.
draw_pill :: proc(text: string, center_x, center_y: f32, background: Color) {
	PADDING :: 4
	HEIGHT :: 16
	RADIUS :: 2
	BASELINE_DROP :: 0.36

	if !font_drawable(state.ui_font) do return

	pixel_ratio := state.pixel_ratio
	font_px := LABEL_PX * pixel_ratio
	text_w := ui_text_width(text, font_px)
	pill_h := HEIGHT * pixel_ratio
	pill := Rect {
		math.round(center_x - text_w * 0.5 - PADDING * pixel_ratio),
		math.round(center_y - pill_h * 0.5),
		math.round(text_w + 2 * PADDING * pixel_ratio),
		pill_h,
	}
	fill_rect(pill, background, RADIUS * pixel_ratio)

	clip_frame := Clip_Frame {
		clip    = NO_CLIP,
		opacity = 1,
	}

	pen_x := pill.x + PADDING * pixel_ratio
	baseline := math.round(center_y + font_px * BASELINE_DROP)

	shaped := shape_plain(state.ui_font, text)
	for glyph in shaped_glyphs(shaped) {
		drawn := .Hidden not_in glyph.flags && .Space not_in glyph.flags
		if drawn {
			glyph_x := pen_x + glyph.offset_x * font_px
			glyph_y := baseline - glyph.offset_y * font_px
			push_glyph(
				int(glyph.font),
				glyph.id,
				font_px,
				glyph_x,
				glyph_y,
				BADGE_TEXT,
				&clip_frame,
				1,
			)
		}

		pen_x += glyph.advance * font_px
	}
}

draw_editor :: proc() {
	pixel_ratio := state.pixel_ratio
	selection := string(state.selection[:])
	count := 0
	box: Span4
	first := ""

	for id in strings.split_lines_iterator(&selection) {
		span := id_span(id) or_continue

		if count == 0 {
			box = span
			first = id
		} else {
			box = span_union(box, span)
		}

		count += 1
	}

	if count > 0 {
		selection_rect := device_rect(box)
		if count > 1 do stroke_rect(selection_rect, pixel_ratio, SELECT_COLOR)

		// The selection's parent, dashed.
		parent_span, has_parent := id_span(node_nav(first, .Parent))
		if has_parent && !state.text_edit.active {
			parent_rect := device_rect(parent_span)
			dash_color := with_alpha(SELECT_COLOR, 0.7)
			left := parent_rect.x
			top := parent_rect.y
			right := parent_rect.x + parent_rect.w
			bottom := parent_rect.y + parent_rect.h
			dashed(left, top, right, top, dash_color)
			dashed(left, bottom, right, bottom, dash_color)
			dashed(left, top, left, bottom, dash_color)
			dashed(right, top, right, bottom, dash_color)
		}

		size_buf: [48]u8
		size_len := len(format_px(size_buf[:], box.x1 - box.x0))
		size_len += copy(size_buf[size_len:], " × ")
		size_len += len(format_px(size_buf[size_len:], box.y1 - box.y0))

		if !state.text_edit.active {
			size_text := string(size_buf[:size_len])
			pill_x := selection_rect.x + selection_rect.w * 0.5
			pill_y := selection_rect.y + selection_rect.h + 14 * pixel_ratio
			draw_pill(size_text, pill_x, pill_y, SELECT_COLOR)
		}

		if selected_ref, ok := selected_one(); ok {
			selected_span := node_span(&state.frames[selected_ref.frame], int(selected_ref.node))
			points := handle_points(selected_span)
			side := HANDLE_PX * pixel_ratio

			for point, handle in points {
				if handle % 2 == 1 do continue

				x := math.round(f32(point.x) * pixel_ratio - side * 0.5)
				y := math.round(f32(point.y) * pixel_ratio - side * 0.5)

				handle_square := Instance {
					rect   = {x, y, side, side},
					clip   = NO_CLIP,
					color0 = {255, 255, 255, 255},
					color1 = SELECT_COLOR,
					params = {pixel_ratio + 1, pixel_ratio, 0, 1},
					meta   = {
						u8(Instance_Kind.Rect),
						u8(Instance_Fill.Solid),
						0,
						u8(Stroke_Align.Inside),
					},
				}
				batch_push(&state.batch, handle_square)
			}
		}

		if state.editor.measure do draw_measure(box, first)
	}

	for guide in state.editor.guides {
		if guide[0] == guide[2] {
			vline(device_x(guide[0]), device_y(guide[1]), device_y(guide[3]), MEASURE_COLOR)
		} else {
			hline(device_x(guide[0]), device_x(guide[2]), device_y(guide[1]), MEASURE_COLOR)
		}
	}

	marquee := state.editor.marquee
	if marquee.w > 0 || marquee.h > 0 {
		marquee_rect := Rect {
			marquee.x * pixel_ratio,
			marquee.y * pixel_ratio,
			marquee.w * pixel_ratio,
			marquee.h * pixel_ratio,
		}
		fill_rect(marquee_rect, with_alpha(SELECT_COLOR, 0.08))
		stroke_rect(marquee_rect, pixel_ratio, SELECT_COLOR)
	}
}

// Alt held: red distances from the selection to the hovered node, or to the edges of the
// selection's parent when nothing else is hovered.
draw_measure :: proc(selected: Span4, first: string) {
	target := ""
	hovered := string(state.hover[:])

	if hovered != "" && !strings.contains_rune(hovered, '\n') {
		target = hovered
		selection := string(state.selection[:])

		for id in strings.split_lines_iterator(&selection) {
			if id == hovered do target = ""
		}
	}

	if target == "" do target = node_nav(first, .Parent)

	target_span, ok := id_span(target)
	if target == "" || !ok do return

	stroke_rect(device_rect(target_span), state.pixel_ratio, MEASURE_COLOR)

	overlap_x0 := max(selected.x0, target_span.x0)
	overlap_x1 := min(selected.x1, target_span.x1)
	overlap_y0 := max(selected.y0, target_span.y0)
	overlap_y1 := min(selected.y1, target_span.y1)
	x_overlap := overlap_x0 < overlap_x1
	y_overlap := overlap_y0 < overlap_y1

	// Lines run through the middle of the shared span, else through the selection's middle.
	mid_y := (selected.y0 + selected.y1) * 0.5
	if y_overlap {
		mid_y = (overlap_y0 + overlap_y1) * 0.5
	}

	mid_x := (selected.x0 + selected.x1) * 0.5
	if x_overlap {
		mid_x = (overlap_x0 + overlap_x1) * 0.5
	}

	if target_span.x1 <= selected.x0 {
		gap_x(target_span.x1, selected.x0, mid_y, target_span)
	} else if target_span.x0 >= selected.x1 {
		gap_x(selected.x1, target_span.x0, mid_y, target_span)
	} else if y_overlap {
		gap_x(selected.x0, target_span.x0, mid_y, target_span)
		gap_x(selected.x1, target_span.x1, mid_y, target_span)
	}

	if target_span.y1 <= selected.y0 {
		gap_y(target_span.y1, selected.y0, mid_x, target_span)
	} else if target_span.y0 >= selected.y1 {
		gap_y(selected.y1, target_span.y0, mid_x, target_span)
	} else if x_overlap {
		gap_y(selected.y0, target_span.y0, mid_x, target_span)
		gap_y(selected.y1, target_span.y1, mid_x, target_span)
	}
}

gap_x :: proc(x0, x1, y: f64, target: Span4) {
	if abs(x1 - x0) < MIN_MEASURED_GAP {
		return
	}

	line_y := device_y(y)
	hline(device_x(x0), device_x(x1), line_y, MEASURE_COLOR)

	// The target does not reach the line: a dashed extension of its edge does.
	edge := x1
	starts_at_end := abs(x0 - target.x1) < SAME_POSITION
	starts_at_start := abs(x0 - target.x0) < SAME_POSITION
	if starts_at_end || starts_at_start {
		edge = x0
	}

	if y < target.y0 {
		dashed(device_x(edge), line_y, device_x(edge), device_y(target.y0), MEASURE_COLOR)
	} else if y > target.y1 {
		dashed(device_x(edge), device_y(target.y1), device_x(edge), line_y, MEASURE_COLOR)
	}

	buf: [16]u8
	label := format_px(buf[:], x1 - x0)
	label_x := (device_x(x0) + device_x(x1)) * 0.5
	draw_pill(label, label_x, line_y, MEASURE_COLOR)
}

gap_y :: proc(y0, y1, x: f64, target: Span4) {
	if abs(y1 - y0) < MIN_MEASURED_GAP {
		return
	}

	line_x := device_x(x)
	vline(line_x, device_y(y0), device_y(y1), MEASURE_COLOR)

	edge := y1
	starts_at_end := abs(y0 - target.y1) < SAME_POSITION
	starts_at_start := abs(y0 - target.y0) < SAME_POSITION
	if starts_at_end || starts_at_start {
		edge = y0
	}

	if x < target.x0 {
		dashed(line_x, device_y(edge), device_x(target.x0), device_y(edge), MEASURE_COLOR)
	} else if x > target.x1 {
		dashed(device_x(target.x1), device_y(edge), line_x, device_y(edge), MEASURE_COLOR)
	}

	buf: [16]u8
	label := format_px(buf[:], y1 - y0)
	label_y := (device_y(y0) + device_y(y1)) * 0.5
	draw_pill(label, line_x, label_y, MEASURE_COLOR)
}
