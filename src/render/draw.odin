package renderer

import "../prof"
import "core:math"
import "core:strings"

GREEK_PX :: 4.0 // below this em size (device px) text lines are drawn as bars
LABEL_PX :: 11.0
LABEL_COLOR :: Color{110, 113, 122, 255}
HOVER_COLOR :: Color{13, 153, 255, 255}
SELECT_COLOR :: Color{13, 153, 255, 255}
PRESENCE_COLOR :: Color{168, 85, 247, 255}
PLACEHOLDER_COLOR :: Color{226, 232, 240, 255}

Clip_Frame :: struct {
	end:     u32, // paint position one past the subtree
	clip:    [4]f32,
	radii:   [4]f32,
	clip_xf: Mat2, // device to the clip's space: a rotated box clips in its own space
	outer:   [4]f32, // device clip rect of ancestors' clips in another space (Instance.outer)
	opacity: f32,
	stroke:  i32, // box whose stroke is drawn when its subtree ends, -1 = none
}

// Which instances push_box emits. A box whose children reach into its stroke paints the stroke
// after the subtree so content never covers it (in CSS content cannot overlap a border either);
// otherwise fill and stroke stay one instance.
Box_Part :: enum u8 {
	All,
	Fill,
	Stroke,
}

clip_rect :: #force_inline proc(c: [4]f32) -> Rect {
	return {c[0], c[1], c[2], c[3]}
}

rect_overlaps :: #force_inline proc(a, b: Rect) -> bool {
	return a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h
}

rect_intersect :: proc(a, b: Rect) -> Rect {
	x0, y0 := max(a.x, b.x), max(a.y, b.y)
	x1, y1 := min(a.x + a.w, b.x + b.w), min(a.y + a.h, b.y + b.h)
	return {x0, y0, max(x1 - x0, 0), max(y1 - y0, 0)}
}

draw_scene :: proc(view: Rect) {
	prof.zone("draw scene")
	solo := -1
	if len(st.solo) > 0 {
		if ref, ok := node_ref(string(st.solo[:])); ok {
			solo = int(ref.frame)
		}
	}

	if solo < 0 do previews_centre_first(view)
	for pass in 0 ..< 2 {
		for &fr, ai in st.frames {
			if fr.raised != (pass == 1) || (solo >= 0 && ai != solo) do continue
			draw_scene_frame(&fr, ai, view)
		}
	}
}

draw_scene_frame :: proc(fr: ^Frame, ai: int, view: Rect) {
	if len(fr.nodes) == 0 || frame_hidden(fr) {
		return
	}

	t := frame_xform(fr)
	root := &fr.nodes[0]

	rb := xform_rect(t, root.bounds)
	if !rect_overlaps(rb, view) {
		return
	}

	if rb.w < 3 && rb.h < 3 {
		batch_push(
			&st.batch,
			Instance {
				rect = {rb.x, rb.y, max(rb.w, 0.5), max(rb.h, 0.5)},
				clip = NO_CLIP,
				color0 = root.fill,
				params = {1, 0, 0, 1},
				meta = {u8(Instance_Kind.Rect), u8(Instance_Fill.Solid), 0, 0},
			},
		)
		if probe.on do probe_note(fr, ai, rb, .Dot)
		return
	}

	live := !preview_draw(fr, rb)
	if live && len(fr.nodes) > 1 && !st.preview.off && (len(morphs) == 0 || morph_of(frame_id(fr)) == nil) {
		batch_close(&st.batch)
		probe.kind = .Live
		fallback := preview_fallback(fr, rb)
		batch_close(&st.batch)
		live_ref(fr, ai, rb, fallback)
		if c := st.cache.refs[len(st.cache.refs) - 1]; c.entry >= 0 do probe.kind = .Live
		if probe.on do probe_note(fr, ai, rb, probe.kind)
	} else {
		if live do draw_card(fr, t, view)
		if probe.on do probe_note(fr, ai, rb, live ? .Live : probe.kind)
	}
	if pad := outline_pad(fr); pad > 0 {
		draw_outline(outline_rect(t, root.box, pad), t.scale, view)
	}
}

// Frames without a fill get a dashed, rounded outline a little outside their edges, like
// Figma's component sets: editor chrome only, so a transparent component shows where it is on
// any canvas color. World units; the frame's label sits above the outline.
OUTLINE_PAD :: 12.0
OUTLINE_RADIUS :: 6.0
OUTLINE_COLOR :: Color{151, 71, 255, 255}

outline_pad :: proc(fr: ^Frame) -> f32 {
	if len(fr.nodes) == 0 || .Hide_Labels in st.options || frame_plain(fr) {
		return 0
	}

	root := &fr.nodes[0]
	unfilled := root.fill_kind == .None || (root.fill_kind == .Solid && root.fill.a == 0)
	return unfilled ? OUTLINE_PAD : 0
}

outline_rect :: proc(t: Xform, box: Rect, pad: f32) -> Rect {
	r := xform_rect(t, box)
	p := pad * t.scale
	return {r.x - p, r.y - p, r.w + 2 * p, r.h + 2 * p}
}

draw_outline :: proc(r: Rect, scale: f32, view: Rect) {
	if !rect_overlaps(r, view) {
		return
	}

	radius := OUTLINE_RADIUS * scale
	batch_push(
		&st.batch,
		Instance {
			rect = {r.x, r.y, r.w, r.h},
			radii = radius,
			clip = NO_CLIP,
			color1 = with_alpha(OUTLINE_COLOR, 0.9),
			params = {st.dpr + 1, st.dpr, 0, 1},
			meta = {u8(Instance_Kind.Rect), u8(Instance_Fill.None), 0, u8(Stroke_Align.Center)},
			extra = {0, u16(Stroke_Style.Dashed) | STROKE_THIN},
		},
	)
}

// Draws the nodes in [first, last), a subtree or one node; last < 0 means to the end. They
// paint in the frame's paint order (paint_order), where the subtree is as many positions long.
// clip and radii confine the frame to a device rect, as the app's cards draw it.
draw_frame :: proc(
	fr: ^Frame,
	t: Xform,
	view: Rect,
	first := 0,
	last := -1,
	opacity: f32 = 1,
	clip := NO_CLIP,
	radii := [4]f32{},
	clip_xf := MAT2_IDENTITY,
) {
	clear(&st.clip_stack)
	cur := Clip_Frame {
		end     = max(u32),
		clip    = clip,
		radii   = radii,
		clip_xf = clip_xf,
		outer   = NO_CLIP,
		opacity = opacity,
		stroke  = -1,
	}

	defer st.batch.space = DEVICE_SPACE
	cull := view

	// Boxes painting after their negative z children (box_late), the innermost last.
	Late_Box :: struct {
		node, at, depth: int,
		cur:             Clip_Frame,
		op:              f32,
		cull:            Rect,
		part:            Box_Part,
	}

	late := make([dynamic]Late_Box, 0, 4, context.temp_allocator)

	paint_late :: proc(fr: ^Frame, t: Xform, l: ^Late_Box) {
		n := &fr.nodes[l.node]
		tn, _ := node_space(t, n, l.cur)
		draw_node(fr, n, tn, xform_rect(tn, n.box), &l.cur, l.op, l.cull, l.part)
	}

	p := paint_index(fr, first)
	stop := last < 0 ? len(fr.nodes) : p + last - first
	for p < stop {
		for {
			if len(late) > 0 && p >= late[len(late) - 1].at && len(st.clip_stack) <= late[len(late) - 1].depth + 1 {
				paint_late(fr, t, &late[len(late) - 1])
				pop(&late)
				continue
			}

			if len(st.clip_stack) == 0 || u32(p) < cur.end {
				break
			}

			cur = end_subtree(fr, t, cur)
			cull = rect_intersect(view, clip_device_rect(cur))
		}

		i := paint_node(fr, p)
		n := &fr.nodes[i]
		span := int(n.end) - i

		if n.lifted && i != first {
			p += span
			continue
		}

		st.stats.nodes_visited += 1
		b := xform_rect(t, n.bounds)
		op := cur.opacity * n.opacity

		if !rect_overlaps(b, cull) || (b.w < 0.25 && b.h < 0.25) || op <= 0.002 {
			p += span
			continue
		}

		tn, m := node_space(t, n, cur)
		box := xform_rect(tn, n.box)

		node_cull := cull
		if m != MAT2_IDENTITY {
			inv, _ := xform_inverse(mat2_xform(m))
			node_cull = xform_rect(inv, cull)
		}

		has_children := int(n.end) > i + 1
		late_stroke := has_children && n.kind == .Box && n.late_stroke
		part: Box_Part = late_stroke ? .Fill : .All

		if n.box_late {
			append(&late, Late_Box{i, box_late_at(fr, i, p), len(st.clip_stack), cur, op, node_cull, part})
		} else {
			draw_node(fr, n, tn, box, &cur, op, node_cull, part)
		}

		if has_children {
			append(&st.clip_stack, cur)
			next := cur
			next.end = u32(p + span)
			next.opacity = op
			next.stroke = late_stroke ? i32(i) : -1

			if n.clip {
				clip_to(&next, cur, box, n.radius * tn.scale, m)
				cull = rect_intersect(view, clip_device_rect(next))
			}

			cur = next
		}

		p += 1
	}

	for {
		if len(late) > 0 && len(st.clip_stack) <= late[len(late) - 1].depth + 1 {
			paint_late(fr, t, &late[len(late) - 1])
			pop(&late)
			continue
		}

		if len(st.clip_stack) == 0 {
			break
		}

		cur = end_subtree(fr, t, cur)
	}
}

// Leaves a subtree: restores the parent's clip state and paints the box's deferred stroke.
end_subtree :: proc(fr: ^Frame, t: Xform, done: Clip_Frame) -> Clip_Frame {
	parent := pop(&st.clip_stack)
	if done.stroke >= 0 {
		n := &fr.nodes[done.stroke]
		tn, _ := node_space(t, n, parent)
		push_box(fr, n, xform_rect(tn, n.box), n.radius * tn.scale, &parent, done.opacity, tn.scale, .Stroke)
	}

	return parent
}

// Sets the batch's space for drawing node n under the clip cur and returns the node's plain
// transform in that space, and the space's rotation.
node_space :: proc(t: Xform, n: ^Node, cur: Clip_Frame) -> (Xform, Mat2) {
	tn, m := xform_split(xform_mul(t, n.xf))
	st.batch.space = {m, cur.clip_xf, cur.outer}
	return tn, m
}

// Narrows next, a copy of the parent's clip state cur, to box, which is in the space m maps to
// device px. Clips in one space intersect into one rounded rect; across spaces the parent's
// clip becomes the outer device rect, around its corners.
clip_to :: proc(next: ^Clip_Frame, cur: Clip_Frame, box: Rect, radii: [4]f32, m: Mat2) {
	inv, _ := xform_inverse(mat2_xform(m))
	clip_xf := xform_mat2(inv)

	if mat2_near(clip_xf, cur.clip_xf) {
		next.clip, next.radii = intersect_clip(cur, box, radii)
		return
	}

	if cur.clip[2] < 1e8 {
		next.outer = rect_to_clip(clip_device_rect(cur))
	}

	next.clip, next.radii, next.clip_xf = rect_to_clip(box), radii, clip_xf
}

mat2_near :: #force_inline proc(a, b: Mat2) -> bool {
	d := a - b
	return abs(d[0]) < 1e-4 && abs(d[1]) < 1e-4 && abs(d[2]) < 1e-4 && abs(d[3]) < 1e-4
}

rect_to_clip :: #force_inline proc(r: Rect) -> [4]f32 {
	return {r.x, r.y, r.w, r.h}
}

// The device px a clip state lets through, as a bounding box.
clip_device_rect :: proc(c: Clip_Frame) -> Rect {
	r := clip_rect(c.clip)
	if c.clip_xf != MAT2_IDENTITY && c.clip[2] < 1e8 {
		to_device, _ := xform_inverse(mat2_xform(c.clip_xf))
		r = xform_rect(to_device, r)
	}

	return rect_intersect(r, clip_rect(c.outer))
}

// Nested rounded clips are approximated by one rounded rect: the intersection of both rects,
// keeping the radius of whichever rect owns each corner. A corner set inside the parent's rounded
// one, as a child inside a border is, keeps that curve shrunk by the inset, as CSS's inner radius.
intersect_clip :: proc(parent: Clip_Frame, box: Rect, radii: [4]f32) -> (clip: [4]f32, out_radii: [4]f32) {
	p := clip_rect(parent.clip)
	r := rect_intersect(p, box)
	clip = {r.x, r.y, r.w, r.h}
	corners := [4][2]f32{{r.x, r.y}, {r.x + r.w, r.y}, {r.x + r.w, r.y + r.h}, {r.x, r.y + r.h}}
	own := [4][2]f32{{box.x, box.y}, {box.x + box.w, box.y}, {box.x + box.w, box.y + box.h}, {box.x, box.y + box.h}}
	par := [4][2]f32{{p.x, p.y}, {p.x + p.w, p.y}, {p.x + p.w, p.y + p.h}, {p.x, p.y + p.h}}

	for k in 0 ..< 4 {
		if abs(corners[k].x - own[k].x) < 0.5 && abs(corners[k].y - own[k].y) < 0.5 {
			out_radii[k] = max(out_radii[k], radii[k])
		}

		inset := max(abs(corners[k].x - par[k].x), abs(corners[k].y - par[k].y))
		out_radii[k] = max(out_radii[k], parent.radii[k] - inset)
	}

	return
}

draw_node :: proc(fr: ^Frame, n: ^Node, t: Xform, box: Rect, cur: ^Clip_Frame, op: f32, cull: Rect, part: Box_Part) {
	sc := t.scale
	radii := n.radius * sc

	// CSS paints the first shadow on top.
	#reverse for s in fr.shadows[n.shadow_first:][:n.shadow_count] {
		if s.inset {
			continue
		}

		spread := s.spread * sc
		sigma := s.blur * 0.5 * sc
		r := Rect{box.x + s.x * sc - spread, box.y + s.y * sc - spread, box.w + 2 * spread, box.h + 2 * spread}
		if r.w <= 0 || r.h <= 0 {
			continue
		}

		batch_push(
			&st.batch,
			Instance {
				rect = {r.x, r.y, r.w, r.h},
				radii = radii,
				clip = cur.clip,
				clip_radii = cur.radii,
				uv = {box.x, box.y, box.w, box.h},
				color0 = s.color,
				params = {3 * sigma + 1, spread, sigma, op},
				meta = {u8(Instance_Kind.Shadow), 0, 0, 0},
			},
		)
	}

	switch n.kind {
	case .Box, .Rect:
		if n.fill_kind != .None || n.stroke_width > 0 {
			push_box(fr, n, box, radii, cur, op, sc, part)
		}

		draw_inset_shadows(fr, n, box, radii, cur, op, sc, part)

	case .Image:
		// Under the picture, which is the image's content.
		draw_inset_shadows(fr, n, box, radii, cur, op, sc, part)
		push_box(fr, n, box, radii, cur, op, sc, part)

	case .Svg:
		if n.fill_kind != .None || n.stroke_width > 0 {
			push_box(fr, n, box, radii, cur, op, sc, part)
		}

		draw_inset_shadows(fr, n, box, radii, cur, op, sc, part)
		draw_svg(n, box, cur, op)

	case .Text:
		draw_text(fr, n, t, box, cur, op, cull)
	}
}

// Inset shadows paint over the fill and under the children and the border, inside the padding box.
draw_inset_shadows :: proc(
	fr: ^Frame,
	n: ^Node,
	box: Rect,
	radii: [4]f32,
	cur: ^Clip_Frame,
	op: f32,
	sc: f32,
	part: Box_Part,
) {
	if part == .Stroke || n.shadow_count == 0 {
		return
	}

	pad, pad_r := padding_box(n, box, radii, sc)
	if pad.w <= 0 || pad.h <= 0 {
		return
	}

	#reverse for s in fr.shadows[n.shadow_first:][:n.shadow_count] {
		if !s.inset {
			continue
		}

		spread := s.spread * sc
		sigma := s.blur * 0.5 * sc
		hole := Rect{pad.x + s.x * sc + spread, pad.y + s.y * sc + spread, pad.w - 2 * spread, pad.h - 2 * spread}

		batch_push(
			&st.batch,
			Instance {
				rect = {pad.x, pad.y, pad.w, pad.h},
				radii = pad_r,
				clip = cur.clip,
				clip_radii = cur.radii,
				uv = {hole.x, hole.y, max(hole.w, 0), max(hole.h, 0)},
				color0 = s.color,
				params = {1, -spread, sigma, op},
				meta = {u8(Instance_Kind.Shadow), 0, 0, 1},
			},
		)
	}
}

// The box inside its inside stroke (CSS's padding box), with corner radii shrunk by the stroke.
padding_box :: proc(n: ^Node, box: Rect, radii: [4]f32, sc: f32) -> (Rect, [4]f32) {
	if n.stroke_width <= 0 || n.stroke_align != .Inside {
		return box, radii
	}
	w := n.stroke_widths * sc
	inner := Rect{box.x + w[3], box.y + w[0], box.w - w[1] - w[3], box.h - w[0] - w[2]}
	return inner, {
		max(radii[0] - max(w[0], w[3]), 0),
		max(radii[1] - max(w[0], w[1]), 0),
		max(radii[2] - max(w[2], w[1]), 0),
		max(radii[3] - max(w[2], w[3]), 0),
	}
}

push_box :: proc(fr: ^Frame, n: ^Node, box: Rect, radii: [4]f32, cur: ^Clip_Frame, op: f32, sc: f32, part: Box_Part) {
	sw := part == .Fill ? 0 : n.stroke_width * sc
	outside: f32

	switch n.stroke_align {
	case .Inside:
	case .Center:
		outside = sw * 0.5
	case .Outside:
		outside = sw
	}

	inst := Instance {
		rect       = {box.x, box.y, box.w, box.h},
		radii      = radii,
		clip       = cur.clip,
		clip_radii = cur.radii,
		color0     = n.fill,
		color1     = n.stroke,
		params     = {outside + 1, sw, 0, op},
		meta       = {u8(Instance_Kind.Rect), u8(Instance_Fill.None), 0, u8(n.stroke_align)},
	}

	if n.stroke_style != .Solid {
		inst.extra[1] = u16(n.stroke_style) | (n.stroke_width < 3 ? STROKE_THIN : 0)
	}

	if part == .Stroke {
		// Fill already drawn before the children.
	} else if n.kind == .Image || n.fill_kind == .Image {
		ready := false
		if n.image >= 0 {
			img := image_request(int(n.image), box.w, box.h, n.fit)
			if img.state == .Ready {
				inst.meta[2] = batch_slot(&st.batch, img.texture)
				inst.meta[1] = u8(Instance_Fill.Image)
				inst.uv = fit_uv(n.fit, n.image_pos, n.box.w, n.box.h, img.w, img.h)
				if !batch_rotated(&st.batch) {
					snap_image(&inst, img.w, img.h)
				}
				ready = true
			}
		}

		if !ready {
			st.unready += 1
			inst.meta[1] = u8(Instance_Fill.Solid)
			inst.color0 = PLACEHOLDER_COLOR
		}
	} else {
		switch n.fill_kind {
		case .None, .Image:
		case .Solid:
			inst.meta[1] = u8(Instance_Fill.Solid)
		case .Gradient:
			g := &fr.gradients[n.gradient]
			inst.meta[1] = u8(Instance_Fill.Gradient)
			inst.extra[0] = ramp_row(&st.ramps, g)
			inst.uv = gradient_line(g.angle, box.w, box.h)
		}
	}

	if n.stroke_sides && sw > 0 {
		// Per-side widths travel in the uv slot; when the fill needs it too, the border is a
		// second quad.
		if inst.meta[1] == u8(Instance_Fill.Gradient) || inst.meta[1] == u8(Instance_Fill.Image) {
			fill := inst
			fill.params.y = 0
			batch_push(&st.batch, fill)
			inst.meta[1] = u8(Instance_Fill.None)
		}

		inst.uv = n.stroke_widths * sc
		inst.meta[3] = STROKE_SIDES

		if n.stroke_multi {
			// One quad per colour, each drawing only its sides of the ring.
			if inst.meta[1] != u8(Instance_Fill.None) {
				fill := inst
				fill.params.y = 0
				fill.meta[3] = 0
				batch_push(&st.batch, fill)
				inst.meta[1] = u8(Instance_Fill.None)
			}

			done: bit_set[0 ..< 4;u8]
			for k in 0 ..< 4 {
				if k in done || n.stroke_widths[k] <= 0 {
					continue
				}

				mask: u16
				for j in k ..< 4 {
					if n.stroke_widths[j] > 0 && n.stroke_colors[j] == n.stroke_colors[k] {
						mask |= 1 << u16(j)
						done += {j}
					}
				}

				side := inst
				side.color1 = n.stroke_colors[k]
				side.extra[1] |= mask << 8
				batch_push(&st.batch, side)
			}

			return
		}
	}

	if inst.meta[1] == u8(Instance_Fill.None) && sw <= 0 {
		return
	}

	batch_push(&st.batch, inst)
}

// Stroke style flag: under 3 CSS px, where Chrome's dashes are longer and its dots square.
STROKE_THIN :: 4

// Stroke align value telling the shader that uv holds [t, r, b, l] inside border widths.
STROKE_SIDES :: 3

draw_text :: proc(fr: ^Frame, n: ^Node, t: Xform, box: Rect, cur: ^Clip_Frame, op: f32, cull: Rect) {
	ti := text_of(fr, n)
	sc := t.scale
	em := ti.font_size * sc
	lines := fr.lines[ti.line_first:][:ti.line_count]

	if em < GREEK_PX {
		if !font_drawable(int(ti.font)) {
			return
		}

		bar_color := with_alpha(n.fill, 0.45)
		for line in lines {
			if line.w <= 0 {
				continue
			}

			h := max(ti.font_size * 0.55 * sc, 0.5)
			batch_push(
				&st.batch,
				Instance {
					rect = {box.x + line.x * sc, box.y + line.baseline * sc - h, line.w * sc, h},
					clip = cur.clip,
					clip_radii = cur.radii,
					color0 = bar_color,
					params = {1, 0, 0, op},
					meta = {u8(Instance_Kind.Rect), u8(Instance_Fill.Solid), 0, 0},
				},
			)
		}

		return
	}

	spans := fr.spans[ti.span_first:][:ti.span_count]
	node_ready := font_drawable(int(ti.font))
	sy := t.scale_y

	for line in lines {
		baseline := box.y + line.baseline * sy
		if baseline + em * 0.6 < cull.y || baseline - em * 1.3 > cull.y + cull.h {
			continue
		}

		for g in fr.glyphs[line.glyph_first:][:line.glyph_count] {
			pen_x := box.x + g.x * sc
			if pen_x > cull.x + cull.w || pen_x + em * 1.5 < cull.x {
				continue
			}

			color := len(spans) == 0 ? n.fill : spans[g.span].color
			push_glyph(int(g.font), g.id, em, pen_x, box.y + g.y * sy, color, cur, op)
		}
	}

	if !node_ready {
		return
	}
	for d in fr.decos[ti.deco_first:][:ti.deco_count] {
		h := max(d.h * sy, 1)
		y := box.y + d.y * sy
		if h < 3 {
			y = math.round(y)
		}
		x, w := box.x + d.x * sc, d.w * sc

		bar :: proc(r: [4]f32, round: f32, color: Color, cur: ^Clip_Frame, op: f32) {
			batch_push(
				&st.batch,
				Instance {
					rect = r,
					radii = round,
					clip = cur.clip,
					clip_radii = cur.radii,
					color0 = color,
					params = {1, 0, 0, op},
					meta = {u8(Instance_Kind.Rect), u8(Instance_Fill.Solid), 0, 0},
				},
			)
		}

		switch d.style {
		case .Solid, .Double:
			bar({x, y, w, h}, 0, d.color, cur, op)
		case .Dotted, .Dashed:
			dash := d.style == .Dotted ? h : 2 * h
			for at: f32 = 0; at < w; at += dash + h {
				bar({x + at, y, min(dash, w - at), h}, 0, d.color, cur, op)
			}

		case .Wavy:
			// A chain of overlapping dots along the wave strokes it h thick.
			amp, length := WAVE_AMPLITUDE * h, WAVE_LENGTH * h
			step := max(h * 0.3, 0.5, w / 4000)
			mid := y + h * 0.5 + amp

			for at: f32 = 0; at <= w; at += step {
				cy := mid + amp * math.sin(at / length * math.TAU)
				bar({x + at - h * 0.5, cy - h * 0.5, h, h}, h * 0.5, d.color, cur, op)
			}
		}
	}
}

// Small glyphs come from the bitmap atlas (Chrome-like coverage, subpixel bins), large and rotated
// ones from their curves. Color glyphs (COLR v1 emoji) are one quad running their paint program at any size.
push_glyph :: proc(font: int, glyph: u32, em, pen_x, baseline: f32, color: Color, cur: ^Clip_Frame, op: f32) {
	if font >= len(st.fonts) {
		return
	}

	rotated := batch_rotated(&st.batch)
	if st.fonts[font].colr {
		cg, ok, pending := color_glyph(&st.glyph_store, font, glyph)
		if pending {
			st.unready += 1
			return
		}

		if ok {
			st.stats.glyphs_drawn += 1
			x, y := math.round(pen_x), math.round(baseline)

			if em < COLOR_CELL_MAX_EM && !rotated {
				if e, has := color_cell(&st.color_atlas, font, glyph, cg, em, color); has {
					ratio := em / e.size
					if st.recording do note_cell(em, e.size)
					page := &st.color_atlas.pages[e.page]
					slot := batch_slot(&st.batch, page.texture)
					inv: f32 = 1.0 / COLOR_PAGE_SIZE

					batch_push(
						&st.batch,
						Instance {
							rect = {x + f32(e.ox) * ratio, y + f32(e.oy) * ratio, f32(e.w) * ratio, f32(e.h) * ratio},
							clip = cur.clip,
							clip_radii = cur.radii,
							uv = {f32(e.x) * inv, f32(e.y) * inv, f32(e.x + e.w) * inv, f32(e.y + e.h) * inv},
							color0 = color,
							params = {0, 0, 0, op},
							meta = {u8(Instance_Kind.Color_Cell), 0, slot, 0},
						},
					)
					return
				}
			}

			b := cg.bbox
			batch_push(
				&st.batch,
				Instance {
					rect = {x + b[0] * em, y - b[3] * em, (b[2] - b[0]) * em, (b[3] - b[1]) * em},
					clip = cur.clip,
					clip_radii = cur.radii,
					uv = {b[0], b[3], b[2], b[1]},
					color0 = color,
					params = {1, 0, 0, op},
					meta = {u8(Instance_Kind.Color), 0, 0, 0},
					extra = {u16(cg.base), u16(cg.base >> 16)},
				},
			)
			return
		}
	}

	if em >= VECTOR_MIN_EM || rotated {
		vg, ok, pending := vector_glyph(&st.glyph_store, font, glyph)
		if ok {
			st.stats.glyphs_drawn += 1
			st.stats.glyphs_vector += 1
			b := vg.bbox

			// Whole-pixel baselines like the bitmaps below SUBPIXEL_MAX, so crossing the threshold
			// moves nothing; x stays exact (the bitmaps' quarter-pixel bins are within 1/8 px).
			y := em <= SUBPIXEL_MAX && !rotated ? math.round(baseline) : baseline

			batch_push(
				&st.batch,
				Instance {
					rect = {pen_x + b[0] * em, y - b[3] * em, (b[2] - b[0]) * em, (b[3] - b[1]) * em},
					clip = cur.clip,
					clip_radii = cur.radii,
					uv = {b[0], b[3], b[2], b[1]},
					color0 = color,
					params = {1, 0, 0, op},
					meta = {u8(Instance_Kind.Vector), 0, 0, 0},
					extra = {u16(vg.base), u16(vg.base >> 16)},
				},
			)
			return
		}

		if !pending {
			return
		}
	}

	bin: u32
	x, y := pen_x, baseline

	if em <= SUBPIXEL_MAX {
		// Nearest of the subpixel positions, like Chrome; the last one rounds up to the next pixel.
		fx := math.floor(pen_x)
		b := u32((pen_x - fx) * SUBPIXEL_BINS)
		if b == SUBPIXEL_BINS {
			fx, b = fx + 1, 0
		}

		bin = b
		x = fx
		y = math.round(baseline)
	}

	e, ok := atlas_glyph(&st.atlas, font, glyph, em, bin)
	if !ok {
		return
	}

	ratio := em / e.size
	if st.recording do note_cell(em, e.size)
	page := &st.atlas.pages[e.page]
	slot := batch_slot(&st.batch, page.texture)
	inv: f32 = 1.0 / ATLAS_SIZE
	st.stats.glyphs_drawn += 1

	batch_push(
		&st.batch,
		Instance {
			rect = {x + f32(e.ox) * ratio, y + f32(e.oy) * ratio, f32(e.w) * ratio, f32(e.h) * ratio},
			clip = cur.clip,
			clip_radii = cur.radii,
			uv = {f32(e.x) * inv, f32(e.y) * inv, f32(e.x + e.w) * inv, f32(e.y + e.h) * inv},
			color0 = color,
			params = {0, 0, ratio > 1.05 ? ratio : 0, op},
			meta = {u8(Instance_Kind.Glyph), 0, slot, 0},
		},
	)
}

draw_labels :: proc(view: Rect) {
	if .Hide_Labels in st.options do return
	solo := -1
	if len(st.solo) > 0 {
		if ref, ok := node_ref(string(st.solo[:])); ok do solo = int(ref.frame)
	}
	for &fr, ai in st.frames {
		if len(fr.nodes) == 0 || frame_hidden(&fr) || (solo >= 0 && ai != solo) do continue
		draw_label(ai, frame_xform(&fr), view)
	}
}

// The frame's name above its top-left corner, cut with an ellipsis at the frame's width
// and hidden when it has no room (label_band).
draw_label :: proc(ai: int, t: Xform, view: Rect) {
	fr := &st.frames[ai]
	color := outline_pad(fr) > 0 ? OUTLINE_COLOR : LABEL_COLOR
	gap: f32 = 8
	if c, ok := presence_color(frame_id(fr)); ok {
		color = c
		gap = 16 // clear of the presence ring and halo
	}

	if !font_drawable(st.ui_font) {
		return
	}

	rb := outline_rect(t, fr.nodes[0].box, outline_pad(fr))
	px := LABEL_PX * st.dpr
	baseline := rb.y - gap * st.dpr
	if baseline < view.y || baseline - px > view.y + view.h || rb.x > view.x + view.w || rb.x + rb.w < view.x {
		return
	}

	if _, shown := label_band(ai); !shown {
		return
	}

	cur := Clip_Frame {
		clip    = {rb.x, view.y, rb.w, view.h},
		opacity = 1,
	}

	shaped := shape_plain(st.ui_font, frame_label(fr))
	glyphs := shaped_glyphs(shaped)
	levels := &st.text.levels
	order := &st.text.order
	resize(levels, len(glyphs))
	resize(order, len(glyphs))

	width: f32
	for g, i in glyphs {
		levels[i] = g.level
		width += g.adv * px
	}

	visual_order(levels[:], order[:])
	ellipsis := shaped_glyphs(shape_plain(st.ui_font, "…"))
	room := rb.x + rb.w
	if width > rb.w {
		for g in ellipsis {
			room -= g.adv * px
		}
	}

	x := rb.x
	for oi in order {
		g := glyphs[oi]
		if width > rb.w && x + g.adv * px > room {
			for e in ellipsis {
				push_glyph(int(e.font), e.id, px, x + e.ox * px, baseline - e.oy * px, color, &cur, 1)
				x += e.adv * px
			}
			break
		}

		if .Hidden not_in g.flags && .Space not_in g.flags {
			push_glyph(int(g.font), g.id, px, x + g.ox * px, baseline - g.oy * px, color, &cur, 1)
		}

		x += g.adv * px
	}
}

set_highlight_ids :: proc(kind: int, ids: string) {
	list: ^[dynamic]u8
	switch kind {
	case 0:
		list = &st.hover
	case 1:
		list = &st.selection
	case 3:
		list = &st.saving
	case:
		list = &st.presence
	}

	clear(list)
	append(list, ids)
	if list == &st.presence {
		scene_moved()
	} else {
		st.dirty = true
	}
}

// Presence lines are "id" or "id\tcolor".
presence_color :: proc(id: string) -> (Color, bool) {
	lines := string(st.presence[:])
	for line in strings.split_lines_iterator(&lines) {
		pid, _, color := strings.partition(line, "\t")
		if pid != id {
			continue
		}

		if c, ok := parse_color(color); ok {
			return c, true
		}
		return PRESENCE_COLOR, true
	}

	return {}, false
}

draw_highlights :: proc() {
	outline :: proc(ids: string, width: f32, color: Color) {
		ids := ids
		for id in strings.split_lines_iterator(&ids) {
			ref, ok := node_ref(id)
			if !ok {
				continue
			}

			fr := &st.frames[ref.frame]
			box, _ := node_overlay(fr, &fr.nodes[ref.node], lift_offset(fr, int(ref.node)))

			defer st.batch.space = DEVICE_SPACE
			w := width * st.dpr

			batch_push(
				&st.batch,
				Instance {
					rect = {box.x, box.y, box.w, box.h},
					clip = NO_CLIP,
					color1 = color,
					params = {w + 1, w, 0, 1},
					meta = {u8(Instance_Kind.Rect), u8(Instance_Fill.None), 0, u8(Stroke_Align.Outside)},
				},
			)
		}
	}

	// An agent working on a frame: a ring a few px outside it with a soft halo, distinct
	// from the hover/selection outlines that sit on the edge.
	presence :: proc() {
		lines := string(st.presence[:])
		for line in strings.split_lines_iterator(&lines) {
			id, _, color_s := strings.partition(line, "\t")
			ref, ok := node_ref(id)
			if !ok {
				continue
			}

			color, valid := parse_color(color_s)
			if !valid {
				color = PRESENCE_COLOR
			}

			fr := &st.frames[ref.frame]
			n := &fr.nodes[ref.node]
			t := frame_xform(fr)
			d := st.dpr
			ring := rect_expand(xform_rect(t, paint_box(n)), 4 * d)
			r := n.radius * t.scale + 4 * d

			for k in 0 ..< 2 {
				w := k == 0 ? 6 * d : 2 * d
				c := k == 0 ? with_alpha(color, 0.22) : color

				batch_push(
					&st.batch,
					Instance {
						rect = {ring.x, ring.y, ring.w, ring.h},
						radii = r,
						clip = NO_CLIP,
						color1 = c,
						params = {w + 1, w, 0, 1},
						meta = {
							u8(Instance_Kind.Rect),
							u8(Instance_Fill.None),
							0,
							u8(Stroke_Align.Outside if k == 0 else Stroke_Align.Center),
						},
					},
				)
			}
		}
	}

	draw_flashes()
	draw_saving()
	presence()
	draw_node_drag()

	if !st.ed.measure || len(st.selection) == 0 {
		outline(string(st.hover[:]), 1, HOVER_COLOR)
	}

	// Thin, square and just outside the node, so it never reads as the node's own border.
	outline(string(st.selection[:]), 1, SELECT_COLOR)

	draw_text_edit()
	draw_editor()
}

// Sets the batch's space to draw over node n where it paints, moved by lift frame units, rotated
// with it; returns its box and scale there. Reset the space to DEVICE_SPACE after.
node_overlay :: proc(fr: ^Frame, n: ^Node, lift: [2]f32 = {}) -> (box: Rect, scale: f32) {
	t := xform_mul(xform_mul(frame_xform(fr), xform_translate(lift.x, lift.y)), n.xf)
	tn, m := xform_split(t)
	st.batch.space = {m, MAT2_IDENTITY, NO_CLIP}
	return xform_rect(tn, n.box), tn.scale
}
