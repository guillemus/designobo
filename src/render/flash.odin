package renderer

import ar "../arena"
import "core:mem"
import "core:mem/virtual"
import "core:strings"

// Watching someone else work: when a live update replaces a frame (an agent's or another
// tab's write), the nodes whose own content changed glow for a moment. The host arms it before
// handing over such a document (flash_next); the user's own edits never flash.

FLASH_MS :: 200
// Past this many changed nodes the frame itself flashes instead, as when it is rewritten whole.
FLASH_MAX_NODES :: 200

Flash :: struct {
	id:    string,
	start: f64,
}

flash_armed: bool
flashes: [dynamic]Flash
flash_arena: virtual.Arena

// The content hash of each node by id, in the temp allocator, for flash_changed once the
// frame has changed.
node_hashes :: proc(fr: ^Frame) -> map[string]u64 {
	hashes := make(map[string]u64, len(fr.nodes), context.temp_allocator)
	for &n in fr.nodes {
		hashes[strings.clone(str_get(fr, n.id), context.temp_allocator)] = node_hash(fr, &n)
	}
	return hashes
}

// Flashes the nodes of next that are new or differ from before.
flash_changed :: proc(before: map[string]u64, next: ^Frame) {
	context.allocator = st.alloc
	if cap(flashes) == 0 {
		flashes = make([dynamic]Flash, 0, 64, st.alloc)
	}

	changed := make([dynamic]string, 0, 16, context.temp_allocator)
	for &n, i in next.nodes {
		id := str_get(next, n.id)
		h, found := before[id]
		if i > 0 && (!found || h != node_hash(next, &n)) {
			append(&changed, id)
		}
	}

	if len(changed) == 0 {
		return
	}

	if len(changed) > FLASH_MAX_NODES {
		clear(&changed)
		append(&changed, str_get(next, next.nodes[0].id))
	}

	now := host_now()
	for id in changed {
		append(&flashes, Flash{strings.clone(id, virtual.arena_allocator(&flash_arena)), now})
	}
	scene_changed()
}

// A hash of what a node draws by itself: not its children, ids, pool offsets or layout output,
// which differ between two parses of the same content.
node_hash :: proc(fr: ^Frame, n: ^Node) -> u64 {
	h := u64(14695981039346656037)
	mix :: proc(h: ^u64, data: []byte) {
		for c in data {
			h^ = (h^ ~ u64(c)) * 1099511628211
		}
	}

	c := n^
	c.id, c.name = {}, {}
	c.end, c.parent, c.gradient, c.shadow_first = 0, 0, 0, 0
	c.text_ix, c.grid_ix = 0, 0
	c.frozen, c.late_stroke = false, false
	c.box, c.bounds, c.xf = {}, {}, {}
	c.transform_first = 0
	c.content_w, c.min_content, c.content_h = 0, 0, 0
	mix(&h, mem.ptr_to_bytes(&c))

	ti := text_of(fr, n)
	tc := ti^
	tc.text, tc.family, tc.source, tc.span_first = {}, {}, {}, 0
	tc.glyph_first, tc.glyph_count, tc.line_first, tc.line_count, tc.deco_first, tc.deco_count = 0, 0, 0, 0, 0, 0
	mix(&h, mem.ptr_to_bytes(&tc))
	mix(&h, transmute([]byte)str_get(fr, ti.text))
	mix(&h, transmute([]byte)str_get(fr, ti.family))
	mix(&h, transmute([]byte)str_get(fr, ti.source))

	gi := grid_of(fr, n)
	gc := gi^
	gc.cols.first, gc.rows.first, gc.cell, gc.grid_first, gc.grid_cols, gc.grid_rows = 0, 0, {}, 0, 0, 0
	mix(&h, mem.ptr_to_bytes(&gc))

	if n.fill_kind == .Gradient {
		g := fr.gradients[n.gradient]
		mix(&h, mem.ptr_to_bytes(&g))
	}

	for k in 0 ..< int(n.shadow_count) {
		s := fr.shadows[int(n.shadow_first) + k]
		mix(&h, mem.ptr_to_bytes(&s))
	}

	for k in 0 ..< int(n.transform_count) {
		f := fr.transforms[int(n.transform_first) + k]
		mix(&h, mem.ptr_to_bytes(&f))
	}

	for k in 0 ..< int(ti.span_count) {
		s := fr.spans[int(ti.span_first) + k]
		mix(&h, mem.ptr_to_bytes(&s))
	}

	for r in ([2]Track_Range{gi.cols, gi.rows}) {
		for t in fr.tracks[r.first:][:r.count] {
			t := t
			mix(&h, mem.ptr_to_bytes(&t))
		}
	}

	return h
}

// A fading tint and ring on each changed node; asks for frames until they are gone.
draw_flashes :: proc() {
	if len(flashes) == 0 {
		return
	}

	now := host_now()
	d := st.dpr
	kept := 0

	for f in flashes {
		t := (now - f.start) / FLASH_MS
		if t >= 1 {
			continue
		}

		flashes[kept] = f
		kept += 1

		ref, ok := st.node_ids[f.id]
		if !ok {
			continue
		}

		fr := &st.frames[ref.frame]
		n := &fr.nodes[ref.node]
		box, sc := node_overlay(fr, n)

		fade := f32(1 - t * t)
		batch_push(
			&st.batch,
			Instance {
				rect = {box.x, box.y, box.w, box.h},
				radii = n.radius * sc,
				clip = NO_CLIP,
				color0 = with_alpha(PRESENCE_COLOR, 0.14 * fade),
				color1 = with_alpha(PRESENCE_COLOR, fade),
				params = {2 * d + 1, 2 * d, 0, 1},
				meta = {u8(Instance_Kind.Rect), u8(Instance_Fill.Solid), 0, u8(Stroke_Align.Center)},
			},
		)
	}

	st.batch.space = DEVICE_SPACE
	resize(&flashes, kept)

	if kept == 0 {
		ar.reset(&flash_arena)
	}

	st.more_frames = true
}
