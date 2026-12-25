package renderer

import "app:prof"
import "core:math"
import "core:math/linalg"
import "core:mem"
import "core:slice"
import "core:strings"

GREEK_PX :: 4.0 // below this em size (device px) text lines are drawn as bars
LABEL_PX :: 11.0
LABEL_COLOR :: Color{0x85, 0x8b, 0x96, 255}
HOVER_COLOR :: Color{13, 153, 255, 255}
SELECT_COLOR :: Color{13, 153, 255, 255}
PRESENCE_COLOR :: Color{168, 85, 247, 255}
PLACEHOLDER_COLOR :: Color{226, 232, 240, 255}

Clip_Frame :: struct {
	end:        u32, // paint position one past the subtree
	clip:       [4]f32,
	radii:      [4]f32,
	radii_y:    [4]f32,
	clip_xform: Mat2, // device to the clip's space: a rotated box clips in its own space
	outer:      [4]f32, // device clip rect of ancestors' clips in another space (Instance.outer)
	opacity:    f32,
	stroke:     i32, // box whose stroke is drawn when its subtree ends, -1 = none
	owner:      i32,
	depth:      i32,
	layer:      u32,
	layer_rect: [4]f32,
	layer_fade: f32,
	flat:       bool, // owner is a warped node drawn flat: it blends after its warp
	view:       Rect, // device px worth drawing, before the clips
	// In the layer of a filter that reaches past its pixels: the clips around the owner, left out of
	// clip, cut the filtered layer instead. Not with a mask or a clip-path, which take the one
	// rounded clip the filtered layer has.
	filtered:   bool,
}

// Which instances push_box emits. A box whose children reach into its stroke paints the stroke
// after the subtree so content never covers it (in CSS content cannot overlap a border either);
// otherwise fill and stroke stay one instance.
Box_Part :: enum u8 {
	All,
	Fill,
	Stroke,
}

clip_rect :: #force_inline proc(clip: [4]f32) -> Rect {
	return {clip[0], clip[1], clip[2], clip[3]}
}

rect_overlaps :: #force_inline proc(a, b: Rect) -> bool {
	return a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h
}

rect_intersect :: proc(a, b: Rect) -> Rect {
	x0 := max(a.x, b.x)
	y0 := max(a.y, b.y)
	x1 := min(a.x + a.w, b.x + b.w)
	y1 := min(a.y + a.h, b.y + b.h)
	return {x0, y0, max(x1 - x0, 0), max(y1 - y0, 0)}
}

draw_scene :: proc(view: Rect) {
	prof.zone("draw scene")
	solo_frame := -1
	if len(state.solo) > 0 {
		if ref, ok := node_ref(string(state.solo[:])); ok {
			solo_frame = int(ref.frame)
		}
	}

	if solo_frame < 0 do previews_centre_first(view)

	// draw_scene_frame has the exact test.
	frame_spans()
	seen := world_span(view, 2)
	any_raised := false
	for pass in 0 ..< 2 {
		raised_pass := pass == 1
		if raised_pass && !any_raised do break

		for bounds, frame_idx in state.frame_bounds {
			if !label_span_overlaps(bounds, seen) do continue

			frame := &state.frames[frame_idx]
			hidden_by_solo := solo_frame >= 0 && frame_idx != solo_frame
			any_raised ||= frame.raised
			if frame.raised != raised_pass || hidden_by_solo {
				continue
			}

			draw_scene_frame(frame, frame_idx, view)
		}
	}
}

draw_scene_frame :: proc(frame: ^Frame, frame_idx: int, view: Rect) {
	if len(frame.nodes) == 0 do return

	transform := frame_xform(frame)
	root := &frame.nodes[0]

	root_bounds := xform_rect(transform, root.bounds)
	if !rect_overlaps(root_bounds, view) do return

	if root_bounds.w < 3 && root_bounds.h < 3 {
		dot := Instance {
			rect   = {
				root_bounds.x,
				root_bounds.y,
				max(root_bounds.w, 0.5),
				max(root_bounds.h, 0.5),
			},
			clip   = NO_CLIP,
			color0 = shown_fill(frame),
			params = {1, 0, 0, 1},
			meta   = {u8(Instance_Kind.Rect), u8(Instance_Fill.Solid), 0, 0},
		}
		batch_push(&state.batch, dot)

		if probe.on {
			probe_note(frame, frame_idx, root_bounds, .Dot)
		}
		return
	}

	live := !preview_draw(frame, root_bounds)
	recorded := len(frame.nodes) > 1 || playback_in(frame)
	if live && recorded && !state.preview.off {
		batch_close(&state.batch)
		probe.kind = .Live
		fallback := preview_fallback(frame, root_bounds)
		batch_close(&state.batch)
		live_ref(frame, frame_idx, root_bounds, fallback)

		newest_ref := state.cache.refs[len(state.cache.refs) - 1]
		if newest_ref.entry >= 0 do probe.kind = .Live

		if probe.on {
			probe_note(frame, frame_idx, root_bounds, probe.kind)
		}
	} else {
		if live do draw_frame(frame, transform, view)

		if probe.on {
			probe_kind := probe.kind
			if live do probe_kind = .Live
			probe_note(frame, frame_idx, root_bounds, probe_kind)
		}
	}
}

// Draws the nodes in [first, last), a subtree or one node; last < 0 means to the end. They
// paint in the frame's paint order (paint_order), where the subtree is as many positions long.
// clip and radii confine the frame to a device rect, as the app's cards draw it. With flat, first
// is a warped node drawn into its layer (draw_warped), which draws its warp, opacity, blend mode
// and backdrop; layers start at depth.
draw_frame :: proc(
	frame: ^Frame,
	transform: Xform,
	view: Rect,
	first := 0,
	last := -1,
	opacity: f32 = 1,
	clip := NO_CLIP,
	radii := [4]f32{},
	clip_xf := MAT2_IDENTITY,
	depth: i32 = 0,
	flat := false,
) {
	clear(&state.clip_stack)
	clip_frame := Clip_Frame {
		end        = max(u32),
		clip       = clip,
		radii      = radii,
		clip_xform = clip_xf,
		outer      = NO_CLIP,
		opacity    = opacity,
		stroke     = -1,
		owner      = -1,
		depth      = depth,
		view       = view,
	}

	defer state.batch.space = DEVICE_SPACE
	cull := view

	paint_pos := paint_index(frame, first)
	stop := len(frame.nodes)
	if last >= 0 {
		stop = paint_pos + last - first
		if last == int(frame.nodes[first].end) {
			stop = paint_pos + paint_span(frame, first)
		}
	}

	// What the baked base holds is not drawn again, only walked for its clips.
	base_end := 0
	if first == 0 && state.baked != nil do base_end = base_push(frame, transform, state.baked)
	if state.baking != nil && state.baking.base_only do stop = min(stop, state.baking.base_end)

	for paint_pos < stop {
		for {
			if len(state.clip_stack) == 0 || u32(paint_pos) < clip_frame.end {
				break
			}

			clip_frame = end_subtree(frame, transform, clip_frame)
			cull = rect_intersect(clip_frame.view, clip_device_rect(clip_frame))
		}

		node_idx := paint_node(frame, paint_pos)
		node := &frame.nodes[node_idx]
		span := paint_span(frame, node_idx)

		if node_idx != first && clip_frame.owner >= 0 && i32(node.parent) != clip_frame.owner {
			append(&state.clip_stack, clip_frame)
			clip_frame = escape_clip(frame, transform, node_idx, clip_frame, paint_pos + span)
			cull = rect_intersect(clip_frame.view, clip_device_rect(clip_frame))
		}

		// A fixed node escapes the clips between it and its containing block.
		if held, ok := anchor_clip(node, clip_frame); ok && node_idx != first {
			framed := held
			append(&state.clip_stack, clip_frame)
			clip_frame.end = u32(paint_pos + span)
			clip_frame.clip = framed.clip
			clip_frame.radii = framed.radii
			clip_frame.radii_y = framed.radii_y
			clip_frame.clip_xform = framed.clip_xform
			clip_frame.outer = framed.outer
			clip_frame.stroke = -1
			clip_frame.layer = 0
			cull = rect_intersect(clip_frame.view, clip_device_rect(clip_frame))
		}

		state.stats.nodes_visited += 1
		flat_root := flat && node_idx == first
		// A warped node's bounds are where it lands; its layer draws it flat.
		bounds := xform_rect(transform, node.bounds)
		if flat_root do bounds = xform_rect(transform, warp_of(frame, node).flat_bounds)
		node_opacity := clip_frame.opacity * node.opacity
		if flat_root do node_opacity = clip_frame.opacity

		too_small := bounds.w < 0.25 && bounds.h < 0.25
		invisible := node_opacity <= 0.002 || node.cut
		if !rect_overlaps(bounds, cull) || too_small || invisible {
			paint_pos += span
			continue
		}

		in_base := paint_pos < base_end
		if in_base && node.effect_index != 0 {
			paint_pos += span
			continue
		}

		if warp := warp_of(frame, node); warp != nil && !flat_root {
			if !warp.hidden do draw_warped(frame, node_idx, transform, cull, clip_frame, node_opacity)
			paint_pos += span
			continue
		}

		node_transform, rotation := node_space(transform, node, clip_frame)
		box := node_rect(node_transform, node)

		node_cull := cull
		if rotation != MAT2_IDENTITY {
			inverse, _ := xform_inverse(mat2_xform(rotation))
			node_cull = xform_rect(inverse, cull)
		}

		has_children := int(node.end) > node_idx + 1
		late_stroke := has_children && node.kind == .Box && node.late_stroke
		part := Box_Part.All
		if late_stroke do part = .Fill

		effect := effect_of(frame, node)
		if effect != nil && effect.backdrop_count > 0 && !flat_root {
			draw_backdrop(frame, node_idx, transform, clip_frame, node_opacity)
			node_transform, rotation = node_space(transform, node, clip_frame)
		}
		if effect != nil && effect.filter_count > 0 {
			if blur := baked_blur(node_idx, .Filter); blur != nil {
				baked_push(frame, node, transform, blur, node_opacity, clip_frame)
				paint_pos += span
				continue
			}
		}

		layer: u32
		layer_rect: [4]f32
		layer_fade := node_opacity
		own_opacity := node.opacity < 0.999 && !flat_root
		wants_layer := has_children && own_opacity && !group_flat(frame, node_idx)
		own_clip := clip_frame
		layered := effect_layered(effect, blend = !flat_root) && !filter_inline(node, effect)
		if wants_layer || layered {
			reach := effect_reach(effect) * node_transform.scale
			// What paints into cull comes from as far on the other side.
			area := rect_intersect(
				bounds,
				rect_grow(cull, {reach[2], reach[3], reach[0], reach[1]}),
			)
			x0 := math.floor(area.x)
			y0 := math.floor(area.y)
			x1 := math.ceil(area.x + area.w)
			y1 := math.ceil(area.y + area.h)
			layer_rect = {x0, y0, x1 - x0, y1 - y0}
			if layer_rect[2] > 0 && layer_rect[3] > 0 {
				layer = gpu_layer_texture(
					int(clip_frame.depth),
					i32(layer_rect[2]),
					i32(layer_rect[3]),
				)
			}

			if layer != 0 {
				state.batch.reach = max(reach[0], reach[1], reach[2], reach[3])
				batch_layer(&state.batch, clip_frame.depth + 1, layer_rect)
				state.batch.reach = 0
				node_opacity = 1
			}

			if layer != 0 && reach != {} && effect.mask < 0 && !effect.has_clip {
				own_clip.filtered = true
				own_clip.view = clip_rect(layer_rect)
				own_clip.clip = NO_CLIP
				own_clip.outer = NO_CLIP
				own_clip.radii = {}
				own_clip.radii_y = {}
				own_clip.clip_xform = MAT2_IDENTITY
				node_space(transform, node, own_clip)

				node_cull = own_clip.view
				if rotation != MAT2_IDENTITY {
					inverse, _ := xform_inverse(mat2_xform(rotation))
					node_cull = xform_rect(inverse, node_cull)
				}
			} else {
				own_clip.filtered = false
			}
		}

		state.free_depth = clip_frame.depth + (1 if layer != 0 else 0)
		covered := in_base
		covered ||= has_children && node_opacity >= 1 && covering_child(frame, node_idx) >= 0
		if !covered && has_children && node_opacity >= 1 && layer == 0 && effect == nil {
			covered = hidden_in_view(frame, node_idx, transform, rect_intersect(bounds, cull))
		}
		if !covered &&
		   node.table != .Row &&
		   node.fills_clipped &&
		   node.kind == .Box &&
		   node.fill_kind != .None {
			draw_clipped_fill(
				frame,
				node,
				node_transform,
				box,
				&own_clip,
				node_opacity,
				node_cull,
				part,
				rotation,
			)
		} else if !covered && node.table != .Row {
			draw_node(frame, node, node_transform, box, &own_clip, node_opacity, node_cull, part)
		}
		late_outline := node.outline_width > 0 && has_children && node.kind == .Box
		if node.outline_width > 0 && !late_outline {
			draw_outline(frame, node, box, &own_clip, node_opacity, node_transform.scale)
		}
		if effect != nil && effect.text_clip {
			shown := cull
			if own_clip.filtered do shown = own_clip.view
			draw_text_clip(
				frame,
				node,
				node_idx + 1,
				int(node.end),
				transform,
				own_clip,
				node_opacity,
				rect_intersect(bounds, shown),
			)
		}
		if node.kind == .Text && text_of(frame, node).box_count > 0 && node_transform.scale > 0 {
			draw_inline_clips(frame, node_idx, transform, own_clip, node_opacity, cull)
		}

		if layer != 0 && !has_children {
			done := own_clip
			done.owner = i32(node_idx)
			done.layer = layer
			done.depth += 1
			done.layer_rect = layer_rect
			done.layer_fade = layer_fade
			done.flat = flat_root
			batch_layer(&state.batch, -1)
			effect_composite(frame, transform, done, clip_frame)
		}

		if has_children {
			append(&state.clip_stack, clip_frame)

			child_clip := own_clip
			child_clip.end = u32(paint_pos + span)
			child_clip.opacity = node_opacity
			child_clip.stroke = -1
			child_clip.owner = i32(node_idx)
			child_clip.flat = flat_root
			child_clip.layer = layer
			if layer != 0 {
				child_clip.depth += 1
				child_clip.layer_rect = layer_rect
				child_clip.layer_fade = layer_fade
			}
			if late_stroke || late_outline do child_clip.stroke = i32(node_idx)

			if node.clip {
				inset := stroke_inset(node) * node_transform.scale
				scale := node_transform.scale
				clip_radii, clip_radii_y := inset_radii(
					node.radius * scale,
					node.radius_y * scale,
					inset,
				)
				clip_box := inset_rect(box, inset)
				clip_open_axis(node, &clip_box, &clip_radii, &clip_radii_y)
				clip_to(&child_clip, own_clip, clip_box, clip_radii, clip_radii_y, rotation)
			}
			cull = rect_intersect(child_clip.view, clip_device_rect(child_clip))

			if node.table == .Table do paint_rows(frame, node_idx, node_transform, &child_clip, cull)
			clip_frame = child_clip
		}

		paint_pos += 1
	}

	for {
		if len(state.clip_stack) == 0 do break

		clip_frame = end_subtree(frame, transform, clip_frame)
	}
}

// paint_rows draws a table's rows before its cells, as CSS does, so a cell spanning into a row
// (rowspan) is not covered by that row's background. A row's own visit then skips it.
paint_rows :: proc(
	frame: ^Frame,
	table_idx: int,
	transform: Xform,
	clip_frame: ^Clip_Frame,
	cull: Rect,
) {
	end := int(frame.nodes[table_idx].end)
	for row_idx := table_idx + 1; row_idx < end; row_idx = int(frame.nodes[row_idx].end) {
		if frame.nodes[row_idx].table == .Caption do continue
		row := &frame.nodes[row_idx]
		if !rect_overlaps(xform_rect(transform, row.bounds), cull) do continue

		row_box := node_rect(transform, row)
		draw_node(
			frame,
			row,
			transform,
			row_box,
			clip_frame,
			clip_frame.opacity * row.opacity,
			cull,
			.All,
		)
	}

	// A transparent cell spanning rows shows its first row's background over all of its rows.
	for row_idx := table_idx + 1; row_idx < end; row_idx = int(frame.nodes[row_idx].end) {
		if frame.nodes[row_idx].table == .Caption do continue
		row := &frame.nodes[row_idx]
		if row.fill_kind == .None do continue
		cell_end := int(row.end)
		for cell_idx := row_idx + 1;
		    cell_idx < cell_end;
		    cell_idx = int(frame.nodes[cell_idx].end) {
			cell := &frame.nodes[cell_idx]
			if cell.fill_kind != .None || grid_of(frame, cell).cell[3] <= 1 do continue

			bare := row^
			bare.stroke_width = 0
			bare.stroke_widths = {}
			bare.stroke_sides = false
			bare.stroke_multi = false
			cell_box := node_rect(transform, cell)
			draw_node(
				frame,
				&bare,
				transform,
				cell_box,
				clip_frame,
				clip_frame.opacity * row.opacity,
				cull,
				.All,
			)
		}
	}
}

// The clip state inside a fixed node's containing block, when it is not the one in effect.
anchor_clip :: proc(node: ^Node, clip_frame: Clip_Frame) -> (Clip_Frame, bool) {
	if !node.fixed || clip_frame.owner == i32(node.anchor) do return {}, false

	#reverse for held in state.clip_stack {
		if held.owner == i32(node.anchor) do return held, true
	}
	return {}, false
}

escape_clip :: proc(
	frame: ^Frame,
	transform: Xform,
	node_idx: int,
	parent: Clip_Frame,
	end: int,
) -> Clip_Frame {
	escape := parent
	escape.end = u32(end)
	escape.owner = i32(frame.nodes[node_idx].parent)
	escape.stroke = -1
	escape.layer = 0

	chain := make([dynamic]int, 0, 8, context.temp_allocator)
	for ancestor := int(frame.nodes[node_idx].parent); i32(ancestor) != parent.owner; {
		append(&chain, ancestor)
		if ancestor == 0 do break

		ancestor = int(frame.nodes[ancestor].parent)
	}

	#reverse for ancestor_idx in chain {
		ancestor := &frame.nodes[ancestor_idx]
		if !ancestor.clip do continue

		ancestor_transform, rotation := xform_split(xform_mul(transform, ancestor.xform))
		box := node_rect(ancestor_transform, ancestor)
		scale := ancestor_transform.scale
		inset := stroke_inset(ancestor) * scale
		radii, radii_y := inset_radii(ancestor.radius * scale, ancestor.radius_y * scale, inset)
		next := escape
		clip_box := inset_rect(box, inset)
		clip_open_axis(ancestor, &clip_box, &radii, &radii_y)
		clip_to(&next, escape, clip_box, radii, radii_y, rotation)
		escape = next
	}

	return escape
}

covering_child :: proc(frame: ^Frame, node_idx: int) -> int {
	node := &frame.nodes[node_idx]
	if node.kind != .Box || node.stroke_width > 0 || node.shadow_count > 0 do return -1

	for child_idx := node_idx + 1;
	    child_idx < int(node.end);
	    child_idx = int(frame.nodes[child_idx].end) {
		if covers(node, &frame.nodes[child_idx]) {
			return child_idx
		}
	}

	return -1
}

covers :: proc(node, child: ^Node) -> bool {
	opaque :=
		child.kind == .Box &&
		child.fill_kind == .Solid &&
		child.fill.a == 255 &&
		child.opacity >= 1
	if !opaque do return false

	same_space := child.xform == node.xform
	both_plain := xform_plain(node.xform) && xform_plain(child.xform)
	if !same_space && !both_plain {
		return false
	}

	area := node_rect(node.xform, node)
	child_area := node_rect(child.xform, child)
	same_radii := child.radius == node.radius && child.radius_y == node.radius_y
	square := child.radius == {} || (same_space && same_radii && child.box == node.box)
	inside :=
		child_area.x <= area.x &&
		child_area.y <= area.y &&
		child_area.x + child_area.w >= area.x + area.w &&
		child_area.y + child_area.h >= area.y + area.h
	return square && inside
}

// Whether a descendant painted later fills all of area (device px) opaquely. Zoomed in, the
// boxes behind the one filling the screen would each shade every pixel for nothing.
hidden_in_view :: proc(frame: ^Frame, node_idx: int, transform: Xform, area: Rect) -> bool {
	if area.w <= 0 || area.h <= 0 do return false

	node := &frame.nodes[node_idx]
	// A child whose bounds leave some of area out can't fill it.
	inner_area := rect_expand(area, -1)
	for child_idx := node_idx + 1;
	    child_idx < int(node.end);
	    child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if child.opacity < 0.999 || child.fixed || child.sticky || (child.z_set && child.z < 0) {
			continue
		}
		reach := xform_rect(transform, child.bounds)
		too_narrow := reach.x > inner_area.x || reach.x + reach.w < inner_area.x + inner_area.w
		too_short := reach.y > inner_area.y || reach.y + reach.h < inner_area.y + inner_area.h
		if too_narrow && area.w > 2 || too_short && area.h > 2 do continue
		if effect_of(frame, child) != nil || warp_of(frame, child) != nil do continue

		full := xform_mul(transform, child.xform)
		if !xform_plain(full) do continue

		box := node_rect(full, child)
		inset := stroke_inset(child)
		inner := Rect {
			box.x + inset[3] * full.scale,
			box.y + inset[0] * full.scale_y,
			box.w - (inset[1] + inset[3]) * full.scale,
			box.h - (inset[0] + inset[2]) * full.scale_y,
		}
		radii_y: [4]f32
		for corner in 0 ..< 4 {
			radii_y[corner] =
				child.radius_y[corner] > 0 ? child.radius_y[corner] : child.radius[corner]
		}
		if !rounded_contains(inner, child.radius * full.scale, radii_y * full.scale_y, area) do continue

		if opaque_fill(frame, child) || hidden_in_view(frame, child_idx, transform, area) do return true
	}

	return false
}

// Whether the node's fill leaves no pixel of its padding box see-through.
opaque_fill :: proc(frame: ^Frame, node: ^Node) -> bool {
	if node.kind != .Box do return false
	if node.under.a == 255 && (node.fill_kind == .Gradient || node.layer_count > 0) do return true

	#partial switch node.fill_kind {
	case .Solid:
		return node.fill.a == 255
	case .Gradient:
		layer := &frame.fills[node.gradient]
		gradient := &layer.gradient
		if layer.bg_sized || gradient.kind != .Linear || gradient.tile_pos != {} do return false
		if gradient.count == 0 do return false
		for stop in gradient.stops[:gradient.count] {
			if !stop.hint && stop.color.a != 255 do return false
		}
		return true
	}

	return false
}

// Whether area lies inside box with these corner radii (tl, tr, br, bl), which CSS shrinks
// together when two on a side overlap.
rounded_contains :: proc(box: Rect, radii, radii_y: [4]f32, area: Rect) -> bool {
	if area.x < box.x || area.y < box.y do return false
	if area.x + area.w > box.x + box.w || area.y + area.h > box.y + box.h do return false

	fit := min(
		1,
		box.w / max(radii[0] + radii[1], 1e-6),
		box.w / max(radii[3] + radii[2], 1e-6),
		box.h / max(radii_y[0] + radii_y[3], 1e-6),
		box.h / max(radii_y[1] + radii_y[2], 1e-6),
	)
	points := [4][2]f32 {
		{area.x, area.y},
		{area.x + area.w, area.y},
		{area.x + area.w, area.y + area.h},
		{area.x, area.y + area.h},
	}
	for corner in 0 ..< 4 {
		rx := radii[corner] * fit
		ry := radii_y[corner] * fit
		if rx <= 0 || ry <= 0 do continue

		left := corner == 0 || corner == 3
		top := corner < 2
		center := [2]f32 {
			left ? box.x + rx : box.x + box.w - rx,
			top ? box.y + ry : box.y + box.h - ry,
		}
		for point in points {
			beyond_x := left ? point.x < center.x : point.x > center.x
			beyond_y := top ? point.y < center.y : point.y > center.y
			if !beyond_x || !beyond_y do continue

			d := (point - center) / [2]f32{rx, ry}
			if d.x * d.x + d.y * d.y > 1 do return false
		}
	}

	return true
}

shown_fill :: proc(frame: ^Frame) -> Color {
	node_idx := 0
	for {
		child_idx := covering_child(frame, node_idx)
		if child_idx < 0 {
			return frame.nodes[node_idx].fill
		}

		node_idx = child_idx
	}
}

// Leaves a subtree: restores the parent's clip state and paints the box's deferred stroke.
end_subtree :: proc(frame: ^Frame, transform: Xform, done: Clip_Frame) -> Clip_Frame {
	parent := pop(&state.clip_stack)
	if done.stroke >= 0 {
		node := &frame.nodes[done.stroke]
		node_transform, _ := node_space(transform, node, parent)
		node_box := node_rect(node_transform, node)
		if node.late_stroke {
			push_box(
				frame,
				node,
				node_box,
				node.radius * node_transform.scale,
				&parent,
				done.opacity,
				node_transform.scale,
				.Stroke,
			)
		}
		if node.outline_width > 0 {
			draw_outline(frame, node, node_box, &parent, done.opacity, node_transform.scale)
		}
	}

	if done.layer != 0 {
		batch_layer(&state.batch, -1)
		effect_composite(frame, transform, done, parent)
	}

	return parent
}

group_flat :: proc(frame: ^Frame, node_idx: int) -> bool {
	node := &frame.nodes[node_idx]
	if int(node.end) == node_idx + 1 {
		return true
	}

	paints := node.fill_kind != .None || node.stroke_width > 0 || node.shadow_count > 0
	if node.kind != .Box || paints || int(node.end) - node_idx > 64 {
		return false
	}

	for child_idx := node_idx + 1;
	    child_idx < int(node.end);
	    child_idx = int(frame.nodes[child_idx].end) {
		if !group_flat(frame, child_idx) do return false

		for other_idx := node_idx + 1;
		    other_idx < child_idx;
		    other_idx = int(frame.nodes[other_idx].end) {
			if rect_overlaps(frame.nodes[other_idx].bounds, frame.nodes[child_idx].bounds) {
				return false
			}
		}
	}

	return true
}

// node_rect is where a node's box is drawn: its edges on whole device px at 100% zoom, as browsers
// snap them. Text is placed by its own glyphs.
node_rect :: proc(transform: Xform, node: ^Node) -> Rect {
	if node.kind == .Text do return xform_rect(transform, node.box)

	x := edge_snapped(node.box.x)
	y := edge_snapped(node.box.y)
	right := edge_snapped(node.box.x + node.box.w)
	bottom := edge_snapped(node.box.y + node.box.h)
	return xform_rect(transform, {x, y, right - x, bottom - y})
}

edge_snapped :: #force_inline proc(edge: f32) -> f32 {
	density := state.edge_density
	if density == 0 do density = max(state.pixel_ratio, 1)
	return math.floor(edge * density + 0.501) / density
}

// Sets the batch's space for drawing node under the clip clip_frame and returns the node's plain
// transform in that space, and the space's rotation.
node_space :: proc(transform: Xform, node: ^Node, clip_frame: Clip_Frame) -> (Xform, Mat2) {
	node_full_transform := xform_mul(transform, node.xform)
	node_transform, rotation := xform_split(node_full_transform, node.kind == .Text)
	state.batch.space = {rotation, clip_frame.clip_xform, clip_frame.outer, {}}
	return node_transform, rotation
}

// clip_open_axis leaves the axis a box doesn't clip without an edge, which has no corners either.
clip_open_axis :: proc(node: ^Node, box: ^Rect, radii, radii_y: ^[4]f32) {
	FAR :: 1e5
	switch node.clip_axis {
	case .Both:
		return
	case .X:
		box.y -= FAR
		box.h += 2 * FAR
	case .Y:
		box.x -= FAR
		box.w += 2 * FAR
	}
	radii^ = {}
	radii_y^ = {}
}

// Narrows next, a copy of the parent's clip state parent_clip, to box, which is in the space
// rotation maps to device px. Clips in one space intersect into one rounded rect; across spaces
// the parent's clip becomes the outer device rect, around its corners.
clip_to :: proc(
	next: ^Clip_Frame,
	parent_clip: Clip_Frame,
	box: Rect,
	radii, radii_y: [4]f32,
	rotation: Mat2,
) {
	inverse, _ := xform_inverse(mat2_xform(rotation))
	clip_xform := xform_mat2(inverse)

	if mat2_near(clip_xform, parent_clip.clip_xform) {
		next.clip, next.radii, next.radii_y = intersect_clip(parent_clip, box, radii, radii_y)
		return
	}

	if parent_clip.clip[2] < 1e8 {
		next.outer = rect_to_clip(clip_device_rect(parent_clip))
	}

	next.clip = rect_to_clip(box)
	next.radii = radii
	next.radii_y = radii_y
	next.clip_xform = clip_xform
}

mat2_near :: #force_inline proc(a, b: Mat2) -> bool {
	difference := a - b
	return(
		abs(difference[0]) < 1e-4 &&
		abs(difference[1]) < 1e-4 &&
		abs(difference[2]) < 1e-4 &&
		abs(difference[3]) < 1e-4 \
	)
}

rect_to_clip :: #force_inline proc(rect: Rect) -> [4]f32 {
	return {rect.x, rect.y, rect.w, rect.h}
}

// The device px a clip state lets through, as a bounding box.
clip_device_rect :: proc(clip_frame: Clip_Frame) -> Rect {
	rect := clip_rect(clip_frame.clip)
	rotated := clip_frame.clip_xform != MAT2_IDENTITY && clip_frame.clip[2] < 1e8
	if rotated {
		to_device, _ := xform_inverse(mat2_xform(clip_frame.clip_xform))
		rect = xform_rect(to_device, rect)
	}

	return rect_intersect(rect, clip_rect(clip_frame.outer))
}

// Nested rounded clips are approximated by one rounded rect: the intersection of both rects,
// keeping the radius of whichever rect owns each corner. A corner set inside the parent's rounded
// one, as a child inside a border is, keeps what that curve cuts of it (corner_kept).
intersect_clip :: proc(
	parent: Clip_Frame,
	box: Rect,
	radii, radii_y: [4]f32,
) -> (
	clip: [4]f32,
	out_radii: [4]f32,
	out_radii_y: [4]f32,
) {
	elliptical := radii_y != {} || parent.radii_y != {}
	parent_rect := clip_rect(parent.clip)
	clipped := rect_intersect(parent_rect, box)
	clip = {clipped.x, clipped.y, clipped.w, clipped.h}

	clipped_corners := [4][2]f32 {
		{clipped.x, clipped.y},
		{clipped.x + clipped.w, clipped.y},
		{clipped.x + clipped.w, clipped.y + clipped.h},
		{clipped.x, clipped.y + clipped.h},
	}
	box_corners := [4][2]f32 {
		{box.x, box.y},
		{box.x + box.w, box.y},
		{box.x + box.w, box.y + box.h},
		{box.x, box.y + box.h},
	}
	parent_corners := [4][2]f32 {
		{parent_rect.x, parent_rect.y},
		{parent_rect.x + parent_rect.w, parent_rect.y},
		{parent_rect.x + parent_rect.w, parent_rect.y + parent_rect.h},
		{parent_rect.x, parent_rect.y + parent_rect.h},
	}

	for corner in 0 ..< 4 {
		clipped_corner := clipped_corners[corner]
		box_corner := box_corners[corner]
		parent_corner := parent_corners[corner]

		at_box_corner :=
			abs(clipped_corner.x - box_corner.x) < 0.5 &&
			abs(clipped_corner.y - box_corner.y) < 0.5
		if at_box_corner {
			out_radii[corner] = max(out_radii[corner], radii[corner])
			out_radii_y[corner] = max(out_radii_y[corner], radius_y_of(radii, radii_y, corner))
		}

		inset_x := abs(clipped_corner.x - parent_corner.x)
		inset_y := abs(clipped_corner.y - parent_corner.y)
		parent_ry := radius_y_of(parent.radii, parent.radii_y, corner)
		kept_x, kept_y := corner_kept(parent.radii[corner], parent_ry, inset_x, inset_y)
		if abs(kept_x - kept_y) > 0.01 do elliptical = true
		out_radii[corner] = max(out_radii[corner], kept_x)
		out_radii_y[corner] = max(out_radii_y[corner], kept_y)
	}

	if !elliptical {
		out_radii_y = {}
	} else {
		for corner in 0 ..< 4 {
			if out_radii[corner] <= 0 || out_radii_y[corner] <= 0 {
				out_radii[corner] = 0
				out_radii_y[corner] = 0
			}
		}
	}

	return clip, out_radii, out_radii_y
}

// corner_kept is the corner nearest to what a curve of radii rx and ry cuts off a corner set in from
// the curve's by inset: it meets the curve halfway, and is square when the curve passes outside.
corner_kept :: proc(rx, ry, inset_x, inset_y: f32) -> (f32, f32) {
	if rx <= inset_x || ry <= inset_y do return 0, 0
	if inset_x == 0 && inset_y == 0 do return rx, ry

	center := [2]f32{1 - inset_x / rx, 1 - inset_y / ry}
	if linalg.dot(center, center) <= 1 do return 0, 0

	// Where the curve crosses the two edges, then the diagonal between those.
	cut := [2]f32 {
		center.x - math.sqrt(1 - center.y * center.y),
		center.y - math.sqrt(1 - center.x * center.x),
	}
	a := linalg.dot(cut, cut)
	b := linalg.dot(center, cut)
	c := linalg.dot(center, center) - 1
	diagonal := (b - math.sqrt(max(b * b - a * c, 0))) / a
	scale := diagonal / (1 - math.SQRT_TWO / 2)
	return cut.x * rx * scale, cut.y * ry * scale
}

radius_y_of :: #force_inline proc(radii, radii_y: [4]f32, corner: int) -> f32 {
	if radii_y[corner] > 0 do return radii_y[corner]

	return radii[corner]
}

draw_node :: proc(
	frame: ^Frame,
	node: ^Node,
	transform: Xform,
	box: Rect,
	clip_frame: ^Clip_Frame,
	opacity: f32,
	cull: Rect,
	part: Box_Part,
) {
	scale := transform.scale
	radii := node.radius * scale

	// CSS paints the first shadow on top.
	node_shadows := frame.shadows[node.shadow_first:][:node.shadow_count]
	#reverse for shadow in node_shadows {
		if shadow.inset do continue

		spread := shadow.spread * scale
		sigma := shadow.blur * 0.5 * scale
		shadow_rect := Rect {
			box.x + shadow.x * scale - spread,
			box.y + shadow.y * scale - spread,
			box.w + 2 * spread,
			box.h + 2 * spread,
		}
		if shadow_rect.w <= 0 || shadow_rect.h <= 0 {
			continue
		}

		shadow_instance := Instance {
			rect         = {shadow_rect.x, shadow_rect.y, shadow_rect.w, shadow_rect.h},
			radii        = radii,
			radii_y      = node.radius_y * scale,
			clip         = clip_frame.clip,
			clip_radii   = clip_frame.radii,
			clip_radii_y = clip_frame.radii_y,
			uv           = {box.x, box.y, box.w, box.h},
			color0       = shadow.color,
			params       = {3 * sigma + 1, spread, sigma, opacity},
			meta         = {u8(Instance_Kind.Shadow), 0, 0, 0},
		}
		// The shader cuts the box out of its shadow.
		push_ring(shadow_instance, rect_inset(box, corner_reach(radii, node.radius_y * scale)))
	}

	switch node.kind {
	case .Box, .Rect:
		if effect := effect_of(frame, node); effect != nil && effect.text_clip {
			// The background shows only through the text inside (draw_text_clip).
			bare := node^
			bare.fill_kind = .None
			bare.layer_count = 0
			bare.under = {}
			if bare.stroke_width > 0 {
				push_box(frame, &bare, box, radii, clip_frame, opacity, scale, part)
			}
		} else if node.fill_kind != .None || node.stroke_width > 0 {
			push_box(frame, node, box, radii, clip_frame, opacity, scale, part)
		}

		draw_inset_shadows(frame, node, box, radii, clip_frame, opacity, scale, part)

	case .Image:
		// Under the picture, which is the image's content.
		draw_inset_shadows(frame, node, box, radii, clip_frame, opacity, scale, part)
		if node.padding != {} || node.fill_kind != .None || node.layer_count > 0 {
			push_framed_image(frame, node, box, radii, clip_frame, opacity, scale, part)
		} else {
			push_box(frame, node, box, radii, clip_frame, opacity, scale, part)
		}

	case .Svg:
		if node.fill_kind != .None || node.stroke_width > 0 {
			push_box(frame, node, box, radii, clip_frame, opacity, scale, part)
		}

		draw_inset_shadows(frame, node, box, radii, clip_frame, opacity, scale, part)
		draw_svg(node, box, clip_frame, opacity)

	case .Text:
		draw_inline_boxes(frame, node, transform, clip_frame, opacity, cull)
		draw_text_shadows(frame, node, transform, box, clip_frame, opacity, cull)
		draw_text(frame, node, transform, box, clip_frame, opacity, cull)
	}
}

// inline_part is an inline box of a text as the box of its part on a line: without the border,
// padding and corners of the ends other lines have.
inline_part :: proc(frame: ^Frame, node: ^Node, part: Decoration_Rect) -> Node {
	part_node := inline_box_node(frame, node, part.span + 1)^
	part_node.box = {node.box.x + part.x, node.box.y + part.y, part.w, part.h}
	part_node.xform = node.xform

	CORNERS :: [Box_End][2]int {
		.Left  = {0, 3},
		.Right = {1, 2},
	}
	SIDES :: [Box_End]int {
		.Left  = 3,
		.Right = 1,
	}
	corners := CORNERS
	sides := SIDES
	for end in Box_End {
		if end in part.ends do continue

		side := sides[end]
		part_node.padding[side] = 0
		part_node.stroke_widths[side] = 0
		if part_node.stroke_width > 0 do part_node.stroke_sides = true
		for corner in corners[end] {
			part_node.radius[corner] = 0
			part_node.radius_y[corner] = 0
		}
	}

	return part_node
}

// inline_parts are the parts of a text's inline boxes on its lines.
@(private = "file")
inline_parts :: proc(frame: ^Frame, node: ^Node) -> []Decoration_Rect {
	text_info := text_of(frame, node)
	if text_info.box_count == 0 do return nil

	return frame.decorations[text_info.decoration_first:][:text_info.decoration_count]
}

// inline_boxes_bounds is what a text's inline boxes paint, in the space of its box.
inline_boxes_bounds :: proc(frame: ^Frame, node: ^Node) -> Rect {
	bounds := node.box
	for part in inline_parts(frame, node) {
		if part.style != .Box do continue

		part_node := inline_part(frame, node, part)
		outline := max(part_node.outline_offset + part_node.outline_width, 0)
		bounds = rect_union(bounds, rect_expand(part_node.box, outline))
		for shadow in frame.shadows[part_node.shadow_first:][:part_node.shadow_count] {
			if shadow.inset do continue

			shadow_rect := part_node.box
			shadow_rect.x += shadow.x
			shadow_rect.y += shadow.y
			reach := shadow.spread + shadow.blur * 1.5
			bounds = rect_union(bounds, rect_expand(shadow_rect, reach))
		}
	}

	return bounds
}

// draw_inline_boxes draws the inline boxes of a text, under it.
draw_inline_boxes :: proc(
	frame: ^Frame,
	node: ^Node,
	transform: Xform,
	clip_frame: ^Clip_Frame,
	opacity: f32,
	cull: Rect,
) {
	rotation := state.batch.space.xform
	for part in inline_parts(frame, node) {
		if part.style != .Box do continue

		part_node := inline_part(frame, node, part)
		part_box := node_rect(transform, &part_node)
		if part_node.fills_clipped && part_node.fill_kind != .None {
			draw_clipped_fill(
				frame,
				&part_node,
				transform,
				part_box,
				clip_frame,
				opacity,
				cull,
				.All,
				rotation,
			)
		} else {
			draw_node(frame, &part_node, transform, part_box, clip_frame, opacity, cull, .All)
		}
		if part_node.outline_width > 0 {
			draw_outline(frame, &part_node, part_box, clip_frame, opacity, transform.scale)
		}
	}
}

// draw_inline_clips draws the inline boxes of a text with background-clip: text, over it.
draw_inline_clips :: proc(
	frame: ^Frame,
	node_idx: int,
	transform: Xform,
	clip_frame: Clip_Frame,
	opacity: f32,
	cull: Rect,
) {
	node := &frame.nodes[node_idx]
	for part in inline_parts(frame, node) {
		if part.style != .Box do continue

		part_node := inline_part(frame, node, part)
		effect := effect_of(frame, &part_node)
		if effect == nil || !effect.text_clip do continue

		part_bounds := xform_rect(transform, xform_rect(part_node.xform, part_node.box))
		area := rect_intersect(part_bounds, cull)
		state.ink_box = part.span + 1
		draw_text_clip(
			frame,
			&part_node,
			node_idx,
			node_idx + 1,
			transform,
			clip_frame,
			opacity,
			area,
		)
		state.ink_box = 0
	}
}

// bg_inset is how far in from the border box a background box is, per side.
bg_inset :: proc(node: ^Node, box: Bg_Clip) -> [4]f32 {
	switch box {
	case .Border:
	case .Padding:
		if node.stroke_align == .Inside do return stroke_inset(node)
	case .Content:
		return node.padding
	}

	return {}
}

// fill_layer_node is node with a background layer as its only fill.
fill_layer_node :: proc(frame: ^Frame, node: ^Node, layer: ^Fill_Layer) -> Node {
	layer_node := node^
	layer_node.under = {}
	layer_node.layer_count = 0
	layer_node.fill_kind = layer.kind
	layer_node.fill = layer.color
	layer_node.image = layer.image
	layer_node.fit = layer.fit
	layer_node.image_pos = layer.image_pos
	layer_node.image_px = layer.image_px
	layer_node.bg_sized = layer.bg_sized
	layer_node.bg_size = layer.bg_size
	layer_node.bg_size_pct = layer.bg_size_pct
	layer_node.bg_repeat = layer.bg_repeat
	layer_node.fill_clip = layer.clip
	layer_node.fill_origin = layer.origin
	if layer.kind == .Gradient {
		layer_node.gradient = u32(mem.ptr_sub(layer, &frame.fills[0]))
	}

	return layer_node
}

// push_clipped_fill draws one background, the only fill of node, inside its background-clip box.
push_clipped_fill :: proc(
	frame: ^Frame,
	node: ^Node,
	box: Rect,
	clip_frame: ^Clip_Frame,
	opacity: f32,
	scale: f32,
	rotation: Mat2,
) {
	inset := bg_inset(node, node.fill_clip) * scale
	radii := node.radius * scale
	inner_x, inner_y := inset_radii(radii, node.radius_y * scale, inset)
	fill_clip := clip_frame^
	if node.fill_clip != .Border {
		clip_box := inset_rect(box, inset)
		clip_to(&fill_clip, clip_frame^, clip_box, inner_x, inner_y, rotation)
	}
	push_box(frame, node, box, radii, &fill_clip, opacity, scale, .Fill)
}

// draw_clipped_fill draws a box some of whose backgrounds have a background-clip other than the
// border box: the shadows, then each clipped to its box, then the border over them.
draw_clipped_fill :: proc(
	frame: ^Frame,
	node: ^Node,
	transform: Xform,
	box: Rect,
	clip_frame: ^Clip_Frame,
	opacity: f32,
	cull: Rect,
	part: Box_Part,
	rotation: Mat2,
) {
	bare := node^
	bare.fill_kind = .None
	bare.layer_count = 0
	bare.under = {}
	shadows := bare
	shadows.stroke_width = 0
	draw_node(frame, &shadows, transform, box, clip_frame, opacity, cull, part)

	if part != .Stroke {
		scale := transform.scale
		if node.under.a > 0 {
			under := bare
			under.shadow_count = 0
			under.fill_kind = .Solid
			under.fill = node.under
			under.fill_clip = node.bg_clip
			push_clipped_fill(frame, &under, box, clip_frame, opacity, scale, rotation)
		}

		layers := frame.fills[node.layer_first:][:node.layer_count]
		#reverse for &layer in layers {
			layer_node := fill_layer_node(frame, node, &layer)
			layer_node.shadow_count = 0
			push_clipped_fill(frame, &layer_node, box, clip_frame, opacity, scale, rotation)
		}

		top := node^
		top.shadow_count = 0
		top.under = {}
		top.layer_count = 0
		push_clipped_fill(frame, &top, box, clip_frame, opacity, scale, rotation)
	}

	if node.stroke_width > 0 {
		stroke := bare
		stroke.shadow_count = 0
		push_box(
			frame,
			&stroke,
			box,
			node.radius * transform.scale,
			clip_frame,
			opacity,
			transform.scale,
			.Stroke,
		)
	}
}

// draw_outline draws a CSS outline as a ring outside the border box at its offset, following the
// border radius as Chrome does.
draw_outline :: proc(
	frame: ^Frame,
	node: ^Node,
	box: Rect,
	clip_frame: ^Clip_Frame,
	opacity: f32,
	scale: f32,
) {
	grow := (node.outline_offset + node.outline_width) * scale
	ring_box := Rect{box.x - grow, box.y - grow, box.w + 2 * grow, box.h + 2 * grow}
	if ring_box.w <= 0 || ring_box.h <= 0 do return

	ring := Node {
		kind          = .Box,
		stroke        = node.outline,
		stroke_width  = node.outline_width,
		stroke_widths = node.outline_width,
		stroke_style  = node.outline_style,
		stroke_align  = .Inside,
		stroke_colors = node.outline,
		stroke_styles = node.outline_style,
	}
	if node.outline_style > .Dotted {
		stroke_shade(&ring, node.outline_width)
		ring.stroke_sides = true
	}
	radii: [4]f32
	for i in 0 ..< 4 {
		if node.radius[i] > 0 do radii[i] = max(node.radius[i] * scale + grow, 0)
		if node.radius_y[i] > 0 do ring.radius_y[i] = max(node.radius_y[i] + grow / scale, 0)
	}
	push_box(frame, &ring, ring_box, radii, clip_frame, opacity, scale, .All)
}

// Inset shadows paint over the fill and under the children and the border, inside the padding box.
draw_inset_shadows :: proc(
	frame: ^Frame,
	node: ^Node,
	box: Rect,
	radii: [4]f32,
	clip_frame: ^Clip_Frame,
	opacity: f32,
	scale: f32,
	part: Box_Part,
) {
	if part == .Stroke || node.shadow_count == 0 {
		return
	}

	padding, padding_radii, padding_radii_y := padding_box(node, box, radii, scale)
	if padding.w <= 0 || padding.h <= 0 {
		return
	}

	node_shadows := frame.shadows[node.shadow_first:][:node.shadow_count]
	#reverse for shadow in node_shadows {
		if !shadow.inset do continue

		spread := shadow.spread * scale
		sigma := shadow.blur * 0.5 * scale
		hole := Rect {
			padding.x + shadow.x * scale + spread,
			padding.y + shadow.y * scale + spread,
			padding.w - 2 * spread,
			padding.h - 2 * spread,
		}

		shadow_instance := Instance {
			rect         = {padding.x, padding.y, padding.w, padding.h},
			radii        = padding_radii,
			radii_y      = padding_radii_y,
			clip         = clip_frame.clip,
			clip_radii   = clip_frame.radii,
			clip_radii_y = clip_frame.radii_y,
			uv           = {hole.x, hole.y, max(hole.w, 0), max(hole.h, 0)},
			color0       = shadow.color,
			params       = {1, -spread, sigma, opacity},
			meta         = {u8(Instance_Kind.Shadow), 0, 0, 1},
		}
		// Well inside the hole the shadow has faded out. The hole's corners are the padding box's
		// moved by the spread at most.
		reach := 3 * sigma + 1 + corner_reach(padding_radii, padding_radii_y) + abs(spread)
		push_ring(shadow_instance, rect_inset(hole, reach))
	}
}

// What a corner's curve takes from each side: the box inset by it on every side is plain.
corner_reach :: proc(radii, radii_y: [4]f32) -> f32 {
	return max(
		radii[0],
		radii[1],
		radii[2],
		radii[3],
		radii_y[0],
		radii_y[1],
		radii_y[2],
		radii_y[3],
	)
}

rect_inset :: proc(rect: Rect, by: f32) -> Rect {
	return {rect.x + by, rect.y + by, rect.w - 2 * by, rect.h - 2 * by}
}

// Pushes instance, leaving out inner, where it draws nothing: as up to four strips around it,
// each trimmed by its clip, so the GPU shades no pixel of the middle. A big shadow zoomed in
// otherwise shades the whole screen to draw its edge.
push_ring :: proc(instance: Instance, inner: Rect) {
	RING_MIN :: 64 // px: a smaller middle saves less than the strips cost

	plain :=
		state.batch.space.xform == MAT2_IDENTITY && state.batch.space.clip_xform == MAT2_IDENTITY
	if !plain || inner.w < RING_MIN || inner.h < RING_MIN {
		batch_push(&state.batch, instance)
		return
	}

	// Whole pixels, so strips meet without a seam where the clip's edge would soften.
	x0 := math.ceil(inner.x)
	y0 := math.ceil(inner.y)
	x1 := math.floor(inner.x + inner.w)
	y1 := math.floor(inner.y + inner.h)
	// The clip cut to the quad (its rect grown by the pad), whole pixels a little outside it: a
	// clip as wide as NO_CLIP would lose the strips' edges to float precision.
	clip := instance.clip
	rect := instance.rect
	pad := instance.params.x + 2
	cx0 := max(clip[0], math.floor(rect[0] - pad))
	cy0 := max(clip[1], math.floor(rect[1] - pad))
	cx1 := min(clip[0] + clip[2], math.ceil(rect[0] + rect[2] + pad))
	cy1 := min(clip[1] + clip[3], math.ceil(rect[1] + rect[3] + pad))
	if cx1 <= cx0 || cy1 <= cy0 do return

	strips := [4][4]f32 {
		{cx0, cy0, cx1, min(y0, cy1)}, // top
		{cx0, max(y1, cy0), cx1, cy1}, // bottom
		{cx0, max(y0, cy0), min(x0, cx1), min(y1, cy1)}, // left
		{max(x1, cx0), max(y0, cy0), cx1, min(y1, cy1)}, // right
	}
	// A strip's clip is a plain rect: under a rounded clip, only strips clear of its corners,
	// where it is that rect too.
	if instance.clip_radii != {} || instance.clip_radii_y != {} {
		for corner in 0 ..< 4 {
			rx := instance.clip_radii[corner]
			ry := max(instance.clip_radii_y[corner], rx)
			reach := max(rx, ry)
			if reach <= 0 do continue

			left := corner == 0 || corner == 3
			top := corner < 2
			square := [4]f32 {
				left ? clip[0] : clip[0] + clip[2] - reach,
				top ? clip[1] : clip[1] + clip[3] - reach,
				0,
				0,
			}
			square[2] = square[0] + reach
			square[3] = square[1] + reach
			for strip in strips {
				if strip[2] <= strip[0] || strip[3] <= strip[1] do continue
				apart :=
					strip[2] <= square[0] ||
					strip[0] >= square[2] ||
					strip[3] <= square[1] ||
					strip[1] >= square[3]
				if !apart {
					batch_push(&state.batch, instance)
					return
				}
			}
		}
	}

	for strip in strips {
		if strip[2] <= strip[0] || strip[3] <= strip[1] do continue

		part := instance
		part.clip = {strip[0], strip[1], strip[2] - strip[0], strip[3] - strip[1]}
		part.clip_radii = {}
		part.clip_radii_y = {}
		batch_push(&state.batch, part)
	}
}

// The box inside its inside stroke (CSS's padding box), with corner radii shrunk by the stroke.
padding_box :: proc(
	node: ^Node,
	box: Rect,
	radii: [4]f32,
	scale: f32,
) -> (
	inner: Rect,
	inner_radii, inner_radii_y: [4]f32,
) {
	if node.stroke_width <= 0 || node.stroke_align != .Inside {
		return box, radii, node.radius_y * scale
	}

	widths := node.stroke_widths * scale
	inner = Rect {
		box.x + widths[3],
		box.y + widths[0],
		box.w - widths[1] - widths[3],
		box.h - widths[0] - widths[2],
	}
	inner_radii, inner_radii_y = inset_radii(radii, node.radius_y * scale, widths)

	return inner, inner_radii, inner_radii_y
}

// push_framed_image draws an image's background and border, then the image in its content box.
push_framed_image :: proc(
	frame: ^Frame,
	node: ^Node,
	box: Rect,
	radii: [4]f32,
	clip_frame: ^Clip_Frame,
	opacity: f32,
	scale: f32,
	part: Box_Part,
) {
	around := node^
	around.kind = .Rect
	around.image = -1
	push_box(frame, &around, box, radii, clip_frame, opacity, scale, part)
	if part == .Stroke do return

	picture := node^
	picture.box = inset_rect(node.box, node.padding)
	picture.fill_kind = .None
	picture.layer_count = 0
	picture.under = {}
	picture.stroke_width = 0
	picture.stroke_widths = {}
	picture.stroke_sides = false
	picture.stroke_multi = false
	if picture.box.w <= 0 || picture.box.h <= 0 do return

	// Its edges are on whole device px as the box's are.
	content := picture.box
	left := edge_snapped(content.x) - edge_snapped(node.box.x)
	top := edge_snapped(content.y) - edge_snapped(node.box.y)
	width := edge_snapped(content.x + content.w) - edge_snapped(content.x)
	height := edge_snapped(content.y + content.h) - edge_snapped(content.y)
	padding := node.padding * scale
	picture_radii, picture_radii_y := inset_radii(radii, node.radius_y * scale, padding)
	picture.radius_y = picture_radii_y / scale
	push_box(
		frame,
		&picture,
		{box.x + left * scale, box.y + top * scale, width * scale, height * scale},
		picture_radii,
		clip_frame,
		opacity,
		scale,
		part,
	)
}

push_box :: proc(
	frame: ^Frame,
	node: ^Node,
	box: Rect,
	radii: [4]f32,
	clip_frame: ^Clip_Frame,
	opacity: f32,
	scale: f32,
	part: Box_Part,
) {
	if node.table == .Cell && node.collapse && node.stroke_width > 0 {
		if part != .Stroke {
			bare := node^
			bare.stroke_width = 0
			bare.stroke_widths = {}
			bare.stroke_sides = false
			bare.stroke_multi = false
			push_box(frame, &bare, box, radii, clip_frame, opacity, scale, .Fill)
		}
		if part != .Fill do push_collapsed(frame, node, box, clip_frame, opacity, scale)
		return
	}

	rings := part != .Fill && stroke_has_rings(node)
	defer if rings do push_rings(frame, node, box, radii, clip_frame, opacity, scale)

	stroke_w: f32 = 0
	if part != .Fill && !rings {
		stroke_w = node.stroke_width * scale
	}

	outside: f32
	switch node.stroke_align {
	case .Inside:
	case .Center:
		outside = stroke_w * 0.5
	case .Outside:
		outside = stroke_w
	}

	instance := Instance {
		rect         = {box.x, box.y, box.w, box.h},
		radii        = radii,
		radii_y      = node.radius_y * scale,
		clip         = clip_frame.clip,
		clip_radii   = clip_frame.radii,
		clip_radii_y = clip_frame.radii_y,
		color0       = node.fill,
		color1       = node.stroke,
		params       = {outside + 1, stroke_w, 0, opacity},
		meta         = {u8(Instance_Kind.Rect), u8(Instance_Fill.None), 0, u8(node.stroke_align)},
	}

	instance.extra[1] = stroke_flags(node.stroke_style, node.stroke_width)

	// A background image is sized and placed in its origin box, and repeats around it.
	origin := node.box
	border: [4]f32
	if node.fill_kind == .Image {
		border = bg_inset(node, node.fill_origin)
		origin = inset_rect(node.box, border)
	}

	if part == .Stroke {
		// Fill already drawn before the children.
	} else if node.kind == .Image || node.fill_kind == .Image {
		ready := false
		missing := false
		if playback_draws(frame, node) {
			instance.meta[2] = batch_slot(&state.batch, playback.texture)
			instance.meta[1] = u8(Instance_Fill.Image)
			instance.uv = fit_uv(
				node.fit,
				fit_position(node, origin, playback.w, playback.h),
				origin.w,
				origin.h,
				playback.w,
				playback.h,
			)
			instance.uv += fit_shift(node, origin, playback.w, playback.h)
			ready = true
		} else if node.image >= 0 {
			request_w := box.w
			request_h := box.h
			request_fit := node.fit
			tile: [2]f32
			own_size := fit_natural(node, node.box, &state.images.list[node.image])
			contained := node.fill_kind == .Image && node.fit == .Contain
			sized := (node.bg_sized || own_size || contained) && node.box.w > 0
			if sized {
				tile = bg_tile(node, origin, &state.images.list[node.image])
				device := box.w / node.box.w
				request_w = tile.x * device
				request_h = tile.y * device
				request_fit = .Fill
			}
			image := image_request(int(node.image), request_w, request_h, request_fit)
			if image.state == .Ready {
				instance.meta[2] = batch_slot(&state.batch, image.texture)
				instance.meta[1] = u8(Instance_Fill.Image)
				instance.uv = fit_uv(
					node.fit,
					fit_position(node, origin, image.w, image.h),
					origin.w,
					origin.h,
					image.w,
					image.h,
				)
				instance.uv += fit_shift(node, origin, image.w, image.h)
				if sized do instance.uv = tile_uv(node, origin, tile)
				if border != {} && origin.w > 0 && origin.h > 0 {
					per_px := (instance.uv.zw - instance.uv.xy) / [2]f32{origin.w, origin.h}
					instance.uv.xy -= per_px * [2]f32{border[3], border[0]}
					instance.uv.zw += per_px * [2]f32{border[1], border[2]}
				}
				if node.fill_kind == .Image {
					instance.extra[0] = u16(transmute(u8)node.bg_repeat)
				}
				if !batch_rotated(&state.batch) {
					snap_image(&instance, image.w, image.h)
				}
				ready = true
			}
			missing = state.image_missing[node.image]
		} else {
			// An image without a src.
			missing = true
		}

		if !ready {
			// A missing image may never come: pictures waiting for it would be drawn again for ever.
			if missing {
				state.missing_drawn += 1
			} else {
				state.unready += 1
			}
			instance.meta[1] = u8(Instance_Fill.Solid)
			instance.color0 = PLACEHOLDER_COLOR
		}

		effect := effect_of(frame, node)
		if filter_inline(node, effect) {
			colors := filter_inline_matrix(effect)
			if ready {
				at := effect_record(EFFECT_MATRIX, 0, 0, 0, colors)
				instance.color0 = {u8(at), u8(at >> 8), u8(at >> 16), u8(at >> 24)}
				instance.extra[0] |= IMAGE_FILTERED
			} else {
				instance.color0 = color_filtered(PLACEHOLDER_COLOR, colors)
			}
		}
	} else {
		switch node.fill_kind {
		case .None, .Image:
		case .Solid:
			instance.meta[1] = u8(Instance_Fill.Solid)
		case .Gradient:
			instance.meta[1] = u8(Instance_Fill.Paint)
			instance.color0 = paint_color0(node, &frame.fills[node.gradient])
		}
	}

	layered_fill :=
		instance.meta[1] == u8(Instance_Fill.Image) ||
		instance.meta[1] == u8(Instance_Fill.Paint) ||
		node.layer_count > 0
	if part != .Stroke && node.under.a > 0 && layered_fill {
		under := instance
		under.color0 = node.under
		under.params.y = 0
		under.meta[1] = u8(Instance_Fill.Solid)
		under.meta[3] = 0
		under.extra = {}
		batch_push(&state.batch, under)
	}

	if part != .Stroke && node.layer_count > 0 {
		// Lower layers first, each drawn as the node with that layer as its only fill.
		layers := frame.fills[node.layer_first:][:node.layer_count]
		#reverse for &layer in layers {
			layer_node := fill_layer_node(frame, node, &layer)
			push_box(frame, &layer_node, box, radii, clip_frame, opacity, scale, .Fill)
		}
	}

	// CSS's inner edge of an elliptical border is an ellipse with smaller radii, which the shader
	// draws only for per-side widths: else it offsets the outer ellipse, too thick along its curve.
	elliptical_inside := node.radius_y != {} && node.stroke_align == .Inside
	if (node.stroke_sides || elliptical_inside) && stroke_w > 0 {
		// Per-side widths travel in the uv slot; when the fill needs it too, the border is a
		// second quad.
		fill_kind := instance.meta[1]
		if fill_kind == u8(Instance_Fill.Paint) || fill_kind == u8(Instance_Fill.Image) {
			fill := instance
			fill.params.y = 0
			batch_push(&state.batch, fill)
			instance.meta[1] = u8(Instance_Fill.None)
		}

		// A box no thicker than one border is all that border: its opposite counts as wide too, or
		// the shader gives half of the box to a side without width.
		widths := node.stroke_widths
		shown: bit_set[0 ..< 4;u8]
		for side in 0 ..< 4 {
			if widths[side] > 0 do shown += {side}
		}
		for side in 0 ..< 4 {
			across := node.box.h if side % 2 == 0 else node.box.w
			opposite := (side + 2) % 4
			if side in shown && opposite not_in shown && across <= widths[side] + 0.01 {
				widths[opposite] = widths[side]
			}
		}

		instance.uv = widths * scale
		instance.meta[3] = STROKE_SIDES

		if node.stroke_multi {
			// One quad per colour and style, each drawing only its sides of the ring.
			if instance.meta[1] != u8(Instance_Fill.None) {
				fill := instance
				fill.params.y = 0
				fill.meta[3] = 0
				batch_push(&state.batch, fill)
				instance.meta[1] = u8(Instance_Fill.None)
			}

			sides_done: bit_set[0 ..< 4;u8]
			for side in 0 ..< 4 {
				if side in sides_done || side not_in shown {
					continue
				}

				side_mask: u16
				for other in side ..< 4 {
					alike :=
						node.stroke_colors[other] == node.stroke_colors[side] &&
						node.stroke_styles[other] == node.stroke_styles[side]
					if other in shown && alike {
						side_mask |= 1 << u16(other)
						sides_done += {other}
					}
				}
				for other in 0 ..< 4 {
					if other not_in shown && widths[other] > 0 && (other + 2) % 4 == side {
						side_mask |= 1 << u16(other)
					}
				}

				side_instance := instance
				side_instance.color1 = node.stroke_colors[side]
				side_instance.extra[1] =
					stroke_flags(node.stroke_styles[side], node.stroke_widths[side]) |
					side_mask << 8
				batch_push(&state.batch, side_instance)
			}

			return
		}
	}

	if instance.meta[1] == u8(Instance_Fill.None) && stroke_w <= 0 {
		return
	}

	// A radial glow is often a small part of a big box: the quad stops where it turns transparent.
	plain :=
		state.batch.space.xform == MAT2_IDENTITY && state.batch.space.clip_xform == MAT2_IDENTITY
	if instance.meta[1] == u8(Instance_Fill.Paint) &&
	   stroke_w <= 0 &&
	   node.stroke_width <= 0 &&
	   !node.collapse &&
	   plain &&
	   instance.clip_radii == {} &&
	   instance.clip_radii_y == {} {
		reach, ok := paint_reach(&frame.fills[node.gradient], {node.box.w, node.box.h})
		if ok {
			painted := Rect {
				box.x + reach[0] * scale - 1,
				box.y + reach[1] * scale - 1,
				reach[2] * scale + 2,
				reach[3] * scale + 2,
			}
			clip := instance.clip
			kept := rect_intersect({clip[0], clip[1], clip[2], clip[3]}, painted)
			if kept.w <= 0 || kept.h <= 0 do return
			instance.clip = {kept.x, kept.y, kept.w, kept.h}
		}
	}

	batch_push(&state.batch, instance)
}

// A gradient fill's paint record offset (paint_record), as the bytes of the instance's color0.
paint_color0 :: proc(node: ^Node, layer: ^Fill_Layer) -> Color {
	at := paint_record(layer, {node.box.w, node.box.h}, bg_inset(node, node.fill_origin))
	return {u8(at), u8(at >> 8), u8(at >> 16), u8(at >> 24)}
}

// Stroke style flag: under 3 CSS px, where Chrome's dashes are longer, and up to 3 for its dots,
// which are square there.
STROKE_THIN :: 4

stroke_flags :: proc(style: Stroke_Style, width: f32) -> u16 {
	if style == .Solid || style > .Dotted do return 0

	thin := width < 3
	if style == .Dotted do thin = width <= 3
	if thin do return u16(style) | STROKE_THIN

	return u16(style)
}

// Stroke align value telling the shader that uv holds [t, r, b, l] inside border widths.
STROKE_SIDES :: 3

draw_text :: proc(
	frame: ^Frame,
	node: ^Node,
	transform: Xform,
	box: Rect,
	clip_frame: ^Clip_Frame,
	opacity: f32,
	cull: Rect,
) {
	text_info := text_of(frame, node)
	scale := transform.scale
	em := text_info.font_size * scale
	lines := frame.lines[text_info.line_first:][:text_info.line_count]

	if em < GREEK_PX {
		if !font_drawable(int(text_info.font)) {
			return
		}

		exact_h := text_info.font_size * 0.55 * scale
		bar_h := max(exact_h, 0.5)
		bar_ink := state.ink.? or_else node.fill
		bar_color := with_alpha(bar_ink, 0.45 * exact_h / bar_h)
		for line in lines {
			if line.w <= 0 do continue

			bar := Instance {
				rect         = {
					box.x + line.x * scale,
					box.y + line.baseline * scale - bar_h,
					line.w * scale,
					bar_h,
				},
				clip         = clip_frame.clip,
				clip_radii   = clip_frame.radii,
				clip_radii_y = clip_frame.radii_y,
				color0       = bar_color,
				params       = {1, 0, 0, opacity},
				meta         = {u8(Instance_Kind.Rect), u8(Instance_Fill.Solid), 0, 0},
			}
			batch_push(&state.batch, bar)
		}

		return
	}

	spans := frame.spans[text_info.span_first:][:text_info.span_count]
	node_ready := font_drawable(int(text_info.font))
	scale_y := transform.scale_y
	has_spans := len(spans) > 0
	cull_right := cull.x + cull.w
	cull_reach := em * 1.5
	ink_color, has_ink := state.ink.?
	base_color := node.fill
	if has_ink do base_color = ink_color

	// Baselines snap where the box edges do.
	snap_y :: proc(node: ^Node, box: Rect, y, scale_y: f32) -> f32 {
		return box.y + (edge_snapped(node.box.y + y) - node.box.y) * scale_y
	}

	// The strokes go over all the glyphs.
	stroked := text_info.stroke_width > 0
	for span in spans {
		stroked ||= span.stroke_width > 0
	}
	pass_count := 1
	if stroked do pass_count = 2

	for pass in 0 ..< pass_count {
		for line in lines {
			baseline := box.y + line.baseline * scale_y
			above_cull := baseline + em * 0.6 < cull.y
			below_cull := baseline - em * 1.3 > cull.y + cull.h
			if above_cull || below_cull do continue

			line_glyphs := frame.glyphs[line.glyph_first:][:line.glyph_count]
			for glyph in line_glyphs {
				pen_x := box.x + glyph.x * scale
				if pen_x > cull_right || pen_x + cull_reach < cull.x {
					continue
				}

				color := base_color
				glyph_em := em
				stroke_width := text_info.stroke_width
				stroke_color := text_info.stroke
				if state.ink_span > 0 && glyph.span != state.ink_span - 1 do continue
				if has_spans {
					span := spans[glyph.span]
					outside :=
						state.ink_box > 0 &&
						!inline_box_holds(frame, node, state.ink_box, span.box)
					if outside do continue

					color = span.color
					if has_ink do color = ink_color
					glyph_em = span.size * scale
					stroke_width = span.stroke_width
					stroke_color = span.stroke
				}

				glyph_y := snap_y(node, box, glyph.y, scale_y)
				if pass == 1 {
					if stroke_width <= 0 do continue

					if has_ink do stroke_color = ink_color
					push_glyph_stroke(
						int(glyph.font),
						glyph.id,
						glyph_em,
						stroke_width * scale / glyph_em,
						pen_x,
						glyph_y,
						stroke_color,
						clip_frame,
						opacity,
					)
					continue
				}

				push_glyph(
					int(glyph.font),
					glyph.id,
					glyph_em,
					pen_x,
					glyph_y,
					color,
					clip_frame,
					opacity,
				)
			}
		}
	}

	if !node_ready do return

	push_bar :: proc(
		rect: [4]f32,
		corner_radius: f32,
		color: Color,
		clip_frame: ^Clip_Frame,
		opacity: f32,
	) {
		bar := Instance {
			rect         = rect,
			radii        = corner_radius,
			clip         = clip_frame.clip,
			clip_radii   = clip_frame.radii,
			clip_radii_y = clip_frame.radii_y,
			color0       = color,
			params       = {1, 0, 0, opacity},
			meta         = {u8(Instance_Kind.Rect), u8(Instance_Fill.Solid), 0, 0},
		}
		batch_push(&state.batch, bar)
	}

	gaps := make([dynamic][2]f32, 0, 8, context.temp_allocator)
	decorations := frame.decorations[text_info.decoration_first:][:text_info.decoration_count]
	for decoration in decorations {
		decoration := decoration
		if decoration.style == .Box do continue
		if state.ink_span > 0 && decoration.span != state.ink_span - 1 do continue
		if state.ink_box > 0 {
			inner := spans[decoration.span].box
			if !inline_box_holds(frame, node, state.ink_box, inner) do continue
		}
		if ink, ok := state.ink.?; ok do decoration.color = ink

		clear(&gaps)
		if decoration.skip_h > 0 do decoration_gaps(frame, node, decoration, &gaps)
		for &gap in gaps {
			gap = box.x + gap * scale
		}

		h := max(decoration.h * scale_y, 1)
		y := snap_y(node, box, decoration.y, scale_y)
		if h < 3 do y = math.round(y)

		x := box.x + decoration.x * scale
		w := decoration.w * scale

		// The parts of a bar the gaps leave.
		push_cut :: proc(
			rect: [4]f32,
			gaps: [][2]f32,
			color: Color,
			clip_frame: ^Clip_Frame,
			opacity: f32,
		) {
			left := rect.x
			right := rect.x + rect.z
			for gap in gaps {
				if gap[0] > left {
					end := min(gap[0], right)
					if end > left do push_bar({left, rect.y, end - left, rect.w}, 0, color, clip_frame, opacity)
				}
				left = max(left, gap[1])
			}
			if right > left {
				push_bar({left, rect.y, right - left, rect.w}, 0, color, clip_frame, opacity)
			}
		}

		switch decoration.style {
		case .Solid, .Double:
			push_cut({x, y, w, h}, gaps[:], decoration.color, clip_frame, opacity)

		case .Dotted, .Dashed:
			dash := 2 * h
			if decoration.style == .Dotted do dash = h

			for along: f32 = 0; along < w; along += dash + h {
				push_cut(
					{x + along, y, min(dash, w - along), h},
					gaps[:],
					decoration.color,
					clip_frame,
					opacity,
				)
			}

		case .Wavy:
			// A chain of overlapping dots along the wave strokes it h thick, cut at its ends and gaps.
			length, amplitude := decoration_wave(decoration.h)
			thick := decoration.h * scale
			step := max(thick * 0.2, 0.35, w / 4000)
			mid := box.y + (decoration.y + decoration.h / 2 + amplitude) * scale_y

			left := x
			for i in 0 ..= len(gaps) {
				right := x + w
				if i < len(gaps) do right = min(gaps[i][0], right)
				piece := clip_frame^
				cuts := piece.radii == {} && !batch_rotated(&state.batch)
				if cuts do piece.clip = rect_to_clip(rect_intersect(clip_rect(piece.clip), {left, mid - 1e4, right - left, 2e4}))

				for along := left - x - thick;
				    right > left && along <= right - x + thick;
				    along += step {
					// How far along its wave the dot is, 0 to 1.
					turn := along / (length * scale)
					turn -= math.floor(turn)
					t := wave_time(turn)
					offset := amplitude * 6 * math.sqrt(f32(3)) * t * (1 - t) * (1 - 2 * t)
					push_bar(
						{
							x + along - thick * 0.5,
							mid + offset * scale_y - thick * 0.5,
							thick,
							thick,
						},
						thick * 0.5,
						decoration.color,
						&piece,
						opacity,
					)
				}
				if i < len(gaps) do left = max(left, gaps[i][1])
			}

		case .Box:
		}
	}
}

// wave_time is the parameter of a cubic whose control points are both halfway along it where it has
// gone that part of its length.
wave_time :: proc(part: f32) -> f32 {
	t := part
	for _ in 0 ..< 4 {
		at := t * (1.5 + t * (t - 1.5))
		slope := 1.5 + t * (3 * t - 3)
		t = clamp(t - (at - part) / slope, 0, 1)
	}
	return t
}

MAX_SKIP_REACH :: 13

// decoration_gaps adds where a decoration makes way for the glyphs that reach into its band
// (text-decoration-skip-ink), in the text's px, sorted: each glyph's reach in it, and a thickness
// more on both sides.
decoration_gaps :: proc(
	frame: ^Frame,
	node: ^Node,
	decoration: Decoration_Rect,
	gaps: ^[dynamic][2]f32,
) {
	text_info := text_of(frame, node)
	if decoration.line >= text_info.line_count do return

	spans := frame.spans[text_info.span_first:][:text_info.span_count]
	line := frame.lines[text_info.line_first + decoration.line]
	reach := min(decoration.h, MAX_SKIP_REACH)

	for glyph in frame.glyphs[line.glyph_first:][:line.glyph_count] {
		size := text_info.font_size
		if len(spans) > 0 do size = spans[glyph.span].size
		if size <= 0 ||
		   glyph.x > decoration.x + decoration.w ||
		   glyph.x + 2 * size < decoration.x {
			continue
		}
		if state.fonts[glyph.font].colr do continue

		vector, ok, pending := vector_glyph(&state.glyph_store, int(glyph.font), glyph.id)
		if pending do state.unready += 1
		if !ok do continue

		top := (glyph.y - decoration.skip_y) / size
		bottom := top - decoration.skip_h / size
		left, right := vector_span(&state.glyph_store, vector, bottom, top)
		if left > right do continue

		append(gaps, [2]f32{glyph.x + left * size - reach, glyph.x + right * size + reach})
	}

	slice.sort_by(gaps[:], proc(a, b: [2]f32) -> bool {return a[0] < b[0]})
}

// push_glyph_stroke draws a glyph's outline `width` em wide, always from its curves.
push_glyph_stroke :: proc(
	font: int,
	glyph: u32,
	em, width, pen_x, baseline: f32,
	color: Color,
	clip_frame: ^Clip_Frame,
	opacity: f32,
) {
	if font >= len(state.fonts) || state.fonts[font].colr do return

	vector, ok, pending := stroke_glyph(&state.glyph_store, font, glyph, width)
	if pending do state.unready += 1
	if !ok do return

	y := baseline
	if em <= SUBPIXEL_MAX && !batch_rotated(&state.batch) {
		y = math.round(baseline)
	}
	push_vector_glyph(vector, em, pen_x, y, color, clip_frame, opacity)
}

push_vector_glyph :: proc(
	vector: Vector_Glyph,
	em, x, y: f32,
	color: Color,
	clip_frame: ^Clip_Frame,
	opacity: f32,
) {
	state.stats.glyphs_drawn += 1
	state.stats.glyphs_vector += 1
	bbox := vector.bbox
	vector_instance := Instance {
		rect         = {
			x + bbox[0] * em,
			y - bbox[3] * em,
			(bbox[2] - bbox[0]) * em,
			(bbox[3] - bbox[1]) * em,
		},
		clip         = clip_frame.clip,
		clip_radii   = clip_frame.radii,
		clip_radii_y = clip_frame.radii_y,
		uv           = {bbox[0], bbox[3], bbox[2], bbox[1]},
		color0       = color,
		params       = {1, 0, 0, opacity},
		meta         = {u8(Instance_Kind.Vector), 0, 0, 0},
		extra        = {u16(vector.base), u16(vector.base >> 16)},
	}
	batch_push(&state.batch, vector_instance)
}

// Small glyphs come from the bitmap atlas (Chrome-like coverage, subpixel bins), large and rotated
// ones from their curves. Color glyphs (COLR v1 emoji) are one quad running their paint program at any size.
push_glyph :: proc(
	font: int,
	glyph: u32,
	em, pen_x, baseline: f32,
	color: Color,
	clip_frame: ^Clip_Frame,
	opacity: f32,
) {
	if font >= len(state.fonts) {
		return
	}

	rotated := batch_rotated(&state.batch)
	if state.fonts[font].colr {
		paint_program, ok, pending := color_glyph(&state.glyph_store, font, glyph)
		if pending {
			state.unready += 1
			return
		}

		if ok {
			state.stats.glyphs_drawn += 1
			x := math.round(pen_x)
			y := math.round(baseline)

			if em < COLOR_CELL_MAX_EM && !rotated {
				cell, has := color_cell(&state.color_atlas, font, glyph, paint_program, em, color)
				if has {
					ratio := em / cell.size
					if state.recording {
						note_cell(em, cell.size)
					}

					page := &state.color_atlas.pages[cell.page]
					slot := batch_slot(&state.batch, page.texture)
					texel: f32 = 1.0 / COLOR_PAGE_SIZE

					cell_instance := Instance {
						rect         = {
							x + f32(cell.offset_x) * ratio,
							y + f32(cell.offset_y) * ratio,
							f32(cell.w) * ratio,
							f32(cell.h) * ratio,
						},
						clip         = clip_frame.clip,
						clip_radii   = clip_frame.radii,
						clip_radii_y = clip_frame.radii_y,
						uv           = {
							f32(cell.x) * texel,
							f32(cell.y) * texel,
							f32(cell.x + cell.w) * texel,
							f32(cell.y + cell.h) * texel,
						},
						color0       = color,
						params       = {0, 0, 0, opacity},
						meta         = {u8(Instance_Kind.Color_Cell), 0, slot, 0},
					}
					batch_push(&state.batch, cell_instance)
					return
				}
			}

			bbox := paint_program.bbox
			color_instance := Instance {
				rect         = {
					x + bbox[0] * em,
					y - bbox[3] * em,
					(bbox[2] - bbox[0]) * em,
					(bbox[3] - bbox[1]) * em,
				},
				clip         = clip_frame.clip,
				clip_radii   = clip_frame.radii,
				clip_radii_y = clip_frame.radii_y,
				uv           = {bbox[0], bbox[3], bbox[2], bbox[1]},
				color0       = color,
				params       = {1, 0, 0, opacity},
				meta         = {u8(Instance_Kind.Color), 0, 0, 0},
				extra        = {u16(paint_program.base), u16(paint_program.base >> 16)},
			}
			batch_push(&state.batch, color_instance)
			return
		}
	}

	if em >= VECTOR_MIN_EM || rotated {
		vector, ok, pending := vector_glyph(&state.glyph_store, font, glyph)
		if ok {
			// Whole-pixel baselines like the bitmaps below SUBPIXEL_MAX, so crossing the threshold
			// moves nothing; x stays exact (the bitmaps' quarter-pixel bins are within 1/8 px).
			y := baseline
			if em <= SUBPIXEL_MAX && !rotated {
				y = math.round(baseline)
			}

			push_vector_glyph(vector, em, pen_x, y, color, clip_frame, opacity)
			return
		}

		if !pending do return
	}

	bin: u32
	x := pen_x
	y := baseline

	if em <= SUBPIXEL_MAX {
		// Nearest of the subpixel positions, like Chrome; the last one rounds up to the next pixel.
		pixel_x := math.floor(pen_x)
		subpixel_bin := u32((pen_x - pixel_x) * SUBPIXEL_BINS)
		if subpixel_bin == SUBPIXEL_BINS {
			pixel_x += 1
			subpixel_bin = 0
		}

		bin = subpixel_bin
		x = pixel_x
		y = math.round(baseline)
	}

	entry, ok := atlas_glyph(&state.atlas, font, glyph, em, bin)
	if !ok do return

	ratio := em / entry.size
	if state.recording do note_cell(em, entry.size)

	page := &state.atlas.pages[entry.page]
	slot := batch_slot(&state.batch, page.texture)
	texel: f32 = 1.0 / ATLAS_SIZE
	state.stats.glyphs_drawn += 1

	magnify: f32 = 0
	if ratio > 1.05 do magnify = ratio

	glyph_instance := Instance {
		rect         = {
			x + f32(entry.offset_x) * ratio,
			y + f32(entry.offset_y) * ratio,
			f32(entry.w) * ratio,
			f32(entry.h) * ratio,
		},
		clip         = clip_frame.clip,
		clip_radii   = clip_frame.radii,
		clip_radii_y = clip_frame.radii_y,
		uv           = {
			f32(entry.x) * texel,
			f32(entry.y) * texel,
			f32(entry.x + entry.w) * texel,
			f32(entry.y + entry.h) * texel,
		},
		color0       = color,
		params       = {0, 0, magnify, opacity},
		meta         = {u8(Instance_Kind.Glyph), 0, slot, 0},
	}
	batch_push(&state.batch, glyph_instance)
}

draw_labels :: proc(view: Rect) {
	if .Hide_Labels in state.options do return
	if !font_drawable(state.ui_font) do return

	solo_frame := -1
	if len(state.solo) > 0 {
		if ref, ok := node_ref(string(state.solo[:])); ok {
			solo_frame = int(ref.frame)
		}
	}

	// With room for a label above or below the view. draw_label has the exact test.
	frame_spans()
	seen := world_span(view, 64 * state.pixel_ratio)
	for bounds, frame_idx in state.frame_bounds {
		hidden_by_solo := solo_frame >= 0 && frame_idx != solo_frame
		if hidden_by_solo || !label_span_overlaps(bounds, seen) do continue

		frame := &state.frames[frame_idx]
		if len(frame.nodes) == 0 do continue

		draw_label(frame_idx, frame_xform(frame), view)
	}
}

// The frame's name above its top-left corner, cut with an ellipsis at the frame's width
// and hidden when it has no room (label_band).
draw_label :: proc(frame_idx: int, transform: Xform, view: Rect) {
	frame := &state.frames[frame_idx]

	box := xform_rect(transform, frame.nodes[0].box)
	label_px := LABEL_PX * state.pixel_ratio
	pixel_ratio := state.pixel_ratio

	right_of_view := box.x > view.x + view.w
	left_of_view := box.x + box.w < view.x
	cull_above := box.y - 8 * pixel_ratio < view.y
	cull_below := box.y - 16 * pixel_ratio - label_px > view.y + view.h
	if cull_above || cull_below || right_of_view || left_of_view {
		return
	}

	root_span, has_span := frame_span(frame_idx)
	if !has_span do return

	screen_w := (root_span.x1 - root_span.x0) * state.camera.zoom
	if screen_w < LABEL_MIN_PX do return

	color := LABEL_COLOR
	id := frame_id(frame)
	if id in state.selected {
		color = SELECT_COLOR
	}

	gap: f32 = 8
	if ring_color, ok := presence_color(id); ok {
		color = ring_color
		gap = 16 // clear of the presence ring and halo
	}

	baseline := box.y - gap * state.pixel_ratio
	above_view := baseline < view.y
	below_view := baseline - label_px > view.y + view.h
	if above_view || below_view || right_of_view || left_of_view {
		return
	}

	if _, shown := label_band(frame_idx); !shown {
		return
	}

	clip_frame := Clip_Frame {
		clip    = {box.x, view.y, box.w, view.h},
		opacity = 1,
	}

	shaped := shape_plain(state.ui_font, frame_label(frame))
	glyphs := shaped_glyphs(shaped)
	levels := &state.text.levels
	order := &state.text.order
	resize(levels, len(glyphs))
	resize(order, len(glyphs))

	width: f32
	for glyph, i in glyphs {
		levels[i] = glyph.level
		width += glyph.advance * label_px
	}

	visual_order(levels[:], order[:])

	ellipsis_shaped := shape_plain(state.ui_font, "…")
	ellipsis_glyphs := shaped_glyphs(ellipsis_shaped)
	truncated := width > box.w
	room := box.x + box.w
	if truncated {
		for mark in ellipsis_glyphs {
			room -= mark.advance * label_px
		}
	}

	pen_x := box.x
	for glyph_idx in order {
		glyph := glyphs[glyph_idx]
		if truncated && pen_x + glyph.advance * label_px > room {
			for mark in ellipsis_glyphs {
				mark_x := pen_x + mark.offset_x * label_px
				mark_y := baseline - mark.offset_y * label_px
				push_glyph(
					int(mark.font),
					mark.id,
					label_px,
					mark_x,
					mark_y,
					color,
					&clip_frame,
					1,
				)
				pen_x += mark.advance * label_px
			}
			break
		}

		if .Hidden not_in glyph.flags && .Space not_in glyph.flags {
			glyph_x := pen_x + glyph.offset_x * label_px
			glyph_y := baseline - glyph.offset_y * label_px
			push_glyph(
				int(glyph.font),
				glyph.id,
				label_px,
				glyph_x,
				glyph_y,
				color,
				&clip_frame,
				1,
			)
		}

		pen_x += glyph.advance * label_px
	}
}

set_highlight_ids :: proc(kind: int, ids: string) {
	list: ^[dynamic]u8
	switch kind {
	case 0:
		list = &state.hover
	case 1:
		list = &state.selection
	case 3:
		list = &state.saving
	case 4:
		list = &state.around
	case:
		list = &state.presence
	}

	clear(list)
	append(list, ids)
	if list == &state.selection {
		clear(&state.selected)
		selection := string(state.selection[:])
		for id in strings.split_lines_iterator(&selection) {
			state.selected[id] = {}
		}
	}
	if list == &state.presence {
		scene_moved()
	} else {
		state.dirty = true
	}
}

// Presence lines are "id" or "id\tcolor".
presence_color :: proc(id: string) -> (Color, bool) {
	lines := string(state.presence[:])
	for line in strings.split_lines_iterator(&lines) {
		line_id, _, color_text := strings.partition(line, "\t")
		if line_id != id do continue

		color := parse_color(color_text) or_else PRESENCE_COLOR
		return color, true
	}

	return {}, false
}

draw_highlights :: proc() {
	outline_nodes :: proc(ids: string, width: f32, color: Color) {
		ids := ids
		for id in strings.split_lines_iterator(&ids) {
			ref := node_ref(id) or_continue

			frame := &state.frames[ref.frame]
			node := &frame.nodes[ref.node]
			box, scale := node_overlay(frame, node)

			defer state.batch.space = DEVICE_SPACE
			stroke_w := width * state.pixel_ratio
			if state.batch.space.xform == MAT2_IDENTITY {
				pad := stroke_w + 1
				view_w := f32(state.css_w * state.pixel_ratio)
				view_h := f32(state.css_h * state.pixel_ratio)
				past_view := box.x - pad > view_w || box.y - pad > view_h
				before_view := box.x + box.w + pad < 0 || box.y + box.h + pad < 0
				if past_view || before_view {
					continue
				}
			}

			outline := Instance {
				rect   = {box.x, box.y, box.w, box.h},
				radii  = node.radius * scale,
				clip   = NO_CLIP,
				color1 = color,
				params = {stroke_w + 1, stroke_w, 0, 1},
				meta   = {
					u8(Instance_Kind.Rect),
					u8(Instance_Fill.None),
					0,
					u8(Stroke_Align.Outside),
				},
			}
			batch_push(&state.batch, outline)
		}
	}

	// An agent working on a frame: a ring a few px outside it with a soft halo, distinct
	// from the hover/selection outlines that sit on the edge.
	presence_rings :: proc() {
		lines := string(state.presence[:])
		for line in strings.split_lines_iterator(&lines) {
			id, _, color_text := strings.partition(line, "\t")
			ref := node_ref(id) or_continue

			color := parse_color(color_text) or_else PRESENCE_COLOR

			frame := &state.frames[ref.frame]
			node := &frame.nodes[ref.node]
			transform := frame_xform(frame)
			pixel_ratio := state.pixel_ratio
			node_box := xform_rect(transform, paint_box(frame, node))
			ring := rect_expand(node_box, 4 * pixel_ratio)
			ring_radius := node.radius * transform.scale + 4 * pixel_ratio

			for ring_pass in 0 ..< 2 {
				stroke_w := 2 * pixel_ratio
				stroke_color := color
				stroke_align := Stroke_Align.Center
				if ring_pass == 0 {
					stroke_w = 6 * pixel_ratio
					stroke_color = with_alpha(color, 0.22)
					stroke_align = .Outside
				}

				ring_instance := Instance {
					rect   = {ring.x, ring.y, ring.w, ring.h},
					radii  = ring_radius,
					clip   = NO_CLIP,
					color1 = stroke_color,
					params = {stroke_w + 1, stroke_w, 0, 1},
					meta   = {u8(Instance_Kind.Rect), u8(Instance_Fill.None), 0, u8(stroke_align)},
				}
				batch_push(&state.batch, ring_instance)
			}
		}
	}

	draw_flashes()
	draw_saving()
	presence_rings()

	outline_nodes(string(state.around[:]), 1, HOVER_COLOR)
	if !state.editor.measure || len(state.selection) == 0 {
		outline_nodes(string(state.hover[:]), 1, HOVER_COLOR)
	}

	outline_nodes(string(state.selection[:]), 1, SELECT_COLOR)

	draw_broken_runs()
	draw_text_edit()
	draw_editor()
}

// Sets the batch's space to draw over node where it paints, rotated with it; returns its box and
// scale there. Reset the space to DEVICE_SPACE after.
node_overlay :: proc(frame: ^Frame, node: ^Node) -> (box: Rect, scale: f32) {
	node_full_transform := xform_mul(frame_xform(frame), node.xform)
	node_transform, rotation := xform_split(node_full_transform)
	state.batch.space = {rotation, MAT2_IDENTITY, NO_CLIP, {}}
	return node_rect(node_transform, node), node_transform.scale
}
