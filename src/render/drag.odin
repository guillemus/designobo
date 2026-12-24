package renderer

import "core:math"
import "core:strings"

// What the host draws while the server decides: a veil over nodes whose change it hasn't
// answered yet, and layers being resized. Resizes are previews on the renderer's copy of a
// frame: the host sends the change on release, and the server's next document replaces the copy.

SAVING_PERIOD_MS :: 1600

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
		node_set_size(frame, node, 0, f32(max(w, 1)))
		node.w_mode = .Fixed
		node.percent_w = 0
		if node.absolute {
			node_set_start(frame, node, 0, f32(x - frame.x) - parent_box.x)
			node.anchors += {.Left}
		}
	}

	if .Top in edges || .Bottom in edges {
		node_set_size(frame, node, 1, f32(max(h, 1)))
		node.h_mode = .Fixed
		node.percent_h = 0
		if node.absolute {
			node_set_start(frame, node, 1, f32(y - frame.y) - parent_box.y)
			node.anchors += {.Top}
		}
	}

	frame.dirty = true
	scene_changed()
	return true
}

// node_set_size gives a node a width (axis 0) or a height (1) that the next layout keeps: one with
// percentages starts each layout from the sizes kept with them.
node_set_size :: proc(frame: ^Frame, node: ^Node, axis: int, size: f32) {
	if axis == 0 {
		node.w = size
	} else {
		node.h = size
	}
	if node.percents == 0 do return

	percents := &frame.percents[node.percents - 1]
	kept := size
	if percents.inner {
		added := node.padding - percents.padding_px
		if axis == 0 {
			kept -= added[1] + added[3]
		} else {
			kept -= added[0] + added[2]
		}
	}

	if axis == 0 {
		percents.w_px = kept
	} else {
		percents.h_px = kept
	}
}

// node_set_start gives an absolute node its left (axis 0) or its top (1), likewise.
node_set_start :: proc(frame: ^Frame, node: ^Node, axis: int, start: f32) {
	if axis == 0 {
		node.x = start
	} else {
		node.y = start
	}
	if node.percents == 0 do return

	percents := &frame.percents[node.percents - 1]
	side := 3
	if axis == 1 do side = 0
	percents.inset_px[side] = start
	percents.inset[side] = 0
}

// A veil of the canvas background that breathes over each node in state.saving, which reads as the
// node fading while the server works.
draw_saving :: proc() {
	if len(state.saving) == 0 do return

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
