package renderer

import "base:runtime"
import "core:math"
import "core:strings"

// A frame shows one of its cards at a time: its own, or one of its states', all drawn at the same
// place. The canvas hides the others (set_hidden), which then neither draw nor take clicks. Every
// card of a frame has the same layers under the same ids, a state's ending in "@<state>", so
// switching cards animates each layer both have from where it was to where it goes (smart
// animate): its box, colors, corners and opacity. Layers only the old card has fade out, and
// layers only the new one has fade in. Each frame switches on its own, so many can move at once.

Morph :: struct {
	from:       string, // root id of the card it moves from
	to:         string, // root id of the card it moves to
	start:      f64,
	duration:   f64,
	// The layer each layer of the new card matches in the old one, -1 for none, and whether each
	// layer of the old card has a match.
	match:      [dynamic]i32,
	kept:       [dynamic]bool,
	// Whether each layer, or one inside it, has a match: a layer that fades but holds layers
	// that move fades only its own paint, so they don't fade with it or draw twice.
	to_holds:   [dynamic]bool,
	from_holds: [dynamic]bool,
}

morphs: [dynamic]Morph
morph_scratch: [dynamic]Node
hidden: map[string]bool

frame_hidden :: proc(fr: ^Frame) -> bool {
	return len(hidden) > 0 && len(fr.nodes) > 0 && frame_id(fr) in hidden
}

// Ids name the same layer on every card of a frame without the state.
layer_key :: proc(id: string) -> string {
	if at := strings.index_byte(id, '@'); at >= 0 {
		return id[:at]
	}
	return id
}

// morph_start animates card `to` from card `from` over duration ms, replacing any move of
// either card.
morph_start :: proc(from, to: string, duration: f64, pose: []Node = nil) -> bool {
	from_at, to_at := frame_slot(from), frame_slot(to)
	if from_at < 0 || to_at < 0 || from == to {
		return false
	}
	for i := len(morphs) - 1; i >= 0; i -= 1 {
		m := &morphs[i]
		if m.to == to || m.to == from || m.from == to {
			morph_destroy(m)
			ordered_remove(&morphs, i)
		}
	}
	if duration <= 0 {
		scene_changed()
		return true
	}
	context.allocator = runtime.default_allocator()
	layout_dirty_frames()
	if fr := &st.frames[from_at]; len(pose) == len(fr.nodes) {
		for &n, i in fr.nodes {
			p := &pose[i]
			n.box, n.xf, n.bounds, n.opacity, n.radius = p.box, p.xf, p.bounds, p.opacity, p.radius
			n.fill_kind, n.fill, n.stroke = p.fill_kind, p.fill, p.stroke
			n.stroke_width, n.stroke_widths = p.stroke_width, p.stroke_widths
		}
	}
	m := Morph {
		from     = strings.clone(from),
		to       = strings.clone(to),
		start    = host_now(),
		duration = duration,
	}
	match_layers(&m, &st.frames[from_at], &st.frames[to_at])
	append(&morphs, m)
	scene_changed()
	return true
}

// match_layers pairs the layers of the old and new cards by id. Text whose words changed
// cross-fades rather than moving.
match_layers :: proc(m: ^Morph, from, to: ^Frame) {
	index := make(map[string]int, len(from.nodes), context.temp_allocator)
	for &n, i in from.nodes {
		index[layer_key(str_get(from, n.id))] = i
	}
	resize(&m.kept, len(from.nodes))
	for &k in m.kept {
		k = false
	}
	for &n in to.nodes {
		j, ok := index[layer_key(str_get(to, n.id))]
		if ok {
			o := &from.nodes[j]
			same :=
				o.kind == n.kind &&
				(n.kind != .Text || str_get(from, text_of(from, o).text) == str_get(to, text_of(to, &n).text))
			if same {
				append(&m.match, i32(j))
				m.kept[j] = true
				continue
			}
		}
		append(&m.match, -1)
	}
	holding(&m.to_holds, to, m.match[:], nil)
	holding(&m.from_holds, from, nil, m.kept[:])
}

// holding marks the layers that are matched or hold a matched layer.
holding :: proc(out: ^[dynamic]bool, fr: ^Frame, match: []i32, kept: []bool) {
	resize(out, len(fr.nodes))
	for i := len(fr.nodes) - 1; i >= 0; i -= 1 {
		out[i] = match != nil ? match[i] >= 0 : kept[i]
		for c := i + 1; c < int(fr.nodes[i].end); c = int(fr.nodes[c].end) {
			out[i] = out[i] || out[c]
		}
	}
}

hide_frame :: proc(id: string, on: bool) {
	context.allocator = runtime.default_allocator()
	if on {
		if id not_in hidden do hidden[strings.clone(id)] = true
	} else if k, _ := delete_key(&hidden, id); k != "" {
		delete(k)
	}
	scene_changed()
}

morph_destroy :: proc(m: ^Morph) {
	delete(m.from)
	delete(m.to)
	delete(m.match)
	delete(m.kept)
	delete(m.to_holds)
	delete(m.from_holds)
}

// morph_of is the move card `to` is in, or nil; a finished or stale one is dropped.
morph_of :: proc(to: string) -> ^Morph {
	for i in 0 ..< len(morphs) {
		m := &morphs[i]
		if m.to != to {
			continue
		}

		to_at, from_at := frame_slot(m.to), frame_slot(m.from)
		done := host_now() - m.start >= m.duration
		if done ||
		   to_at < 0 ||
		   from_at < 0 ||
		   len(m.match) != len(st.frames[to_at].nodes) ||
		   len(m.kept) != len(st.frames[from_at].nodes) {
			morph_destroy(m)
			ordered_remove(&morphs, i)
			return nil
		}
		return m
	}
	return nil
}

ease_out :: proc(t: f32) -> f32 {
	u := 1 - clamp(t, 0, 1)
	return 1 - u * u * u
}

lerp_rect :: proc(a, b: Rect, e: f32) -> Rect {
	return {math.lerp(a.x, b.x, e), math.lerp(a.y, b.y, e), math.lerp(a.w, b.w, e), math.lerp(a.h, b.h, e)}
}

lerp_color :: proc(a, b: Color, e: f32) -> Color {
	return {
		u8(math.lerp(f32(a.r), f32(b.r), e) + 0.5),
		u8(math.lerp(f32(a.g), f32(b.g), e) + 0.5),
		u8(math.lerp(f32(a.b), f32(b.b), e) + 0.5),
		u8(math.lerp(f32(a.a), f32(b.a), e) + 0.5),
	}
}

// draw_card draws a shown card, or its move from the card it was.
draw_card :: proc(to: ^Frame, t: Xform, view: Rect) {
	m := morph_of(frame_id(to)) if len(morphs) > 0 else nil
	if m == nil {
		draw_frame(to, t, view)
		return
	}

	st.more_frames = true
	st.scene_live = true
	from := &st.frames[frame_slot(m.from)]
	e := ease_out(f32((host_now() - m.start) / m.duration))

	// Layers the new card doesn't have fade out where they were, under the ones it has; one
	// holding layers that move draws alone.
	for i := 1; i < len(from.nodes); {
		n := &from.nodes[i]
		if m.kept[i] {
			i += 1
			continue
		}
		if m.from_holds[i] {
			draw_frame(from, t, view, i, i + 1, 1 - e)
			i += 1
			continue
		}
		if p := int(n.parent); m.kept[p] || m.from_holds[p] {
			draw_frame(from, t, view, i, int(n.end), 1 - e)
		}
		i = int(n.end)
	}

	resize(&morph_scratch, len(to.nodes))
	morph_nodes(m, from, to, e, morph_scratch[:])

	saved := to.nodes
	to.nodes = morph_scratch
	draw_frame(to, t, view)
	to.nodes = saved
}

morph_nodes :: proc(m: ^Morph, from, to: ^Frame, e: f32, out: []Node) {
	copy(out, to.nodes[:])
	for &n, i in out {
		j := m.match[i]
		if j < 0 {
			if m.to_holds[i] {
				n.fill = with_alpha(n.fill, e)
				n.stroke = with_alpha(n.stroke, e)
			} else if i == 0 || m.to_holds[n.parent] {
				// Only the outermost new layer fades in: opacity multiplies down the tree.
				n.opacity *= e
			}
			continue
		}

		o := &from.nodes[j]
		n.box = lerp_rect(o.box, n.box, e)

		n.xf = {
			math.lerp(o.xf.ox, n.xf.ox, e),
			math.lerp(o.xf.oy, n.xf.oy, e),
			math.lerp(o.xf.scale, n.xf.scale, e),
			math.lerp(o.xf.scale_y, n.xf.scale_y, e),
			math.lerp(o.xf.xy, n.xf.xy, e),
			math.lerp(o.xf.yx, n.xf.yx, e),
		}

		n.bounds = rect_union(rect_union(o.bounds, n.bounds), paint_box(&n))
		n.opacity = math.lerp(o.opacity, n.opacity, e)

		n.radius = {
			math.lerp(o.radius[0], n.radius[0], e),
			math.lerp(o.radius[1], n.radius[1], e),
			math.lerp(o.radius[2], n.radius[2], e),
			math.lerp(o.radius[3], n.radius[3], e),
		}

		if o.fill_kind == .Solid && n.fill_kind == .Solid {
			n.fill = lerp_color(o.fill, n.fill, e)
		} else if o.fill_kind == .Solid && n.fill_kind == .None {
			n.fill_kind, n.fill = .Solid, with_alpha(o.fill, 1 - e)
		} else if o.fill_kind == .None && n.fill_kind == .Solid {
			n.fill = with_alpha(n.fill, e)
		}

		if o.stroke_width > 0 || n.stroke_width > 0 {
			n.stroke = lerp_color(
				o.stroke_width > 0 ? o.stroke : with_alpha(n.stroke, 0),
				n.stroke_width > 0 ? n.stroke : with_alpha(o.stroke, 0),
				e,
			)
			n.stroke_width = math.lerp(o.stroke_width, n.stroke_width, e)
			n.stroke_widths = {
				math.lerp(o.stroke_widths[0], n.stroke_widths[0], e),
				math.lerp(o.stroke_widths[1], n.stroke_widths[1], e),
				math.lerp(o.stroke_widths[2], n.stroke_widths[2], e),
				math.lerp(o.stroke_widths[3], n.stroke_widths[3], e),
			}
		}
	}
}

morph_pose :: proc(to: string) -> []Node {
	m := morph_of(to) if len(morphs) > 0 else nil
	if m == nil do return nil
	fr := &st.frames[frame_slot(m.to)]
	out := make([]Node, len(fr.nodes), context.temp_allocator)
	morph_nodes(m, &st.frames[frame_slot(m.from)], fr, ease_out(f32((host_now() - m.start) / m.duration)), out)
	return out
}
