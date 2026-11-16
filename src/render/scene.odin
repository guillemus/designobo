package renderer

import "core:mem"
import "core:strings"

Color :: [4]u8

Node_Kind :: enum u8 {
	Box,
	Rect,
	Text,
	Image,
	Svg,
}

Size_Mode :: enum u8 {
	Fixed,
	Hug,
	Fill,
}

Layout_Mode :: enum u8 {
	None,
	Row,
	Column,
	Grid,
}

// A grid column or row, as CSS minmax(min, max); a lone size has min == max (grid.odin).
Track :: struct {
	min, max: Track_Size,
	repeat:   Track_Repeat,
}

Track_Size :: struct {
	unit: Track_Unit,
	v:    f32, // px, a percentage as a fraction, or an fr factor
}

Track_Unit :: enum u8 {
	Auto,
	Px,
	Percent,
	Fr,
	Min_Content,
	Max_Content,
}

// repeat(auto-fill, track) or repeat(auto-fit, track): as many as fit the grid's width.
Track_Repeat :: enum u8 {
	None,
	Fill,
	Fit,
}

// A node's tracks in fr.tracks.
Track_Range :: struct {
	first, count: u32,
}

Align :: enum u8 {
	Start,
	Center,
	End,
	Stretch,
	Baseline, // first text baselines line up (CSS align-items: baseline)
}

Justify :: enum u8 {
	Start,
	Center,
	End,
	Space_Between,
	Space_Around,
	Space_Evenly,
}

// Auto defers to the parent's `align`; the rest map onto Align by subtracting one.
Align_Self :: enum u8 {
	Auto,
	Start,
	Center,
	End,
	Stretch,
	Baseline,
}

// Which edges an absolute child is anchored to (CSS left/top/right/bottom).
Anchor :: enum u8 {
	Left,
	Top,
	Right,
	Bottom,
}

Decoration :: enum u8 {
	Underline,
	Line_Through,
	Overline,
}

Deco_Style :: enum u8 {
	Solid,
	Double,
	Dotted,
	Dashed,
	Wavy,
}

// A CSS text-decoration: no color is the text's, zero thickness the font's.
Text_Deco :: struct {
	lines:     bit_set[Decoration;u8],
	style:     Deco_Style,
	has_color: bool,
	color:     Color,
	thickness: f32,
}

Text_Align :: enum u8 {
	Left,
	Center,
	Right,
}

Stroke_Align :: enum u8 {
	Inside,
	Center,
	Outside,
}

Stroke_Style :: enum u8 {
	Solid,
	Dashed,
	Dotted,
}

Image_Fit :: enum u8 {
	Cover,
	Contain,
	Fill,
}

Transform_Kind :: enum u8 {
	Translate,
	Scale,
	Rotate,
	Skew,
}

// One CSS transform function. Translate is in px, or a fraction of the node's own box on an
// axis in pct; scale is a factor per axis; rotate (v[0]) and skew are degrees.
Transform_Fn :: struct {
	kind: Transform_Kind,
	pct:  bit_set[0 ..< 2;u8],
	v:    [2]f32,
}

Fill_Kind :: enum u8 {
	None,
	Solid,
	Gradient,
	Image,
}

// Offset into the owning frame's string pool. Offsets instead of slices so the pool can grow
// and be compacted without fixing up pointers.
Str :: struct {
	off, len: u32,
}

Rect :: struct {
	x, y, w, h: f32,
}

Node :: struct {
	id:                Str,
	// Not drawn: the inspector shows them as the document has them (selection_info).
	name:              Str,
	family:            Str, // fontFamily as written, before generic families map to Noto
	source:            Str, // the text before textTransform; empty when it is the text
	end:               u32, // index one past the last descendant (nodes are stored in pre-order)
	parent:            u32, // index of the parent node (the root's is 0), set by layout
	kind:              Node_Kind,
	w_mode, h_mode:    Size_Mode,
	layout:            Layout_Mode,
	align:             Align,
	justify:           Justify,
	wrap:              bool,
	absolute:          bool,
	clip:              bool,
	fill_kind:         Fill_Kind,
	stroke_align:      Stroke_Align,
	stroke_sides:      bool, // stroke_widths differ per side (CSS border-*), always inside
	stroke_multi:      bool, // stroke_colors differ per side; implies stroke_sides
	stroke_style:      Stroke_Style,
	text_align:        Text_Align,
	fit:               Image_Fit,
	align_self:        Align_Self,
	anchors:           bit_set[Anchor;u8],
	decoration:        Text_Deco,
	frozen:            bool, // layout scratch: fill size pinned by a min/max constraint
	lifted:            bool, // dragged: drawn under the pointer instead of in its place (drag.odin)
	nowrap:            bool, // text stays on one line and overflows, without an ellipsis
	min_w_set:         bool, // minW was given, which replaces CSS's automatic minimum of flex items
	late_stroke:       bool, // a child reaches into the stroke band, so the stroke paints after the subtree
	z_set:             bool, // z is CSS z-index; without it, auto
	// Not a stacking context and has negative z-index children, which CSS paints under its box:
	// it paints after them (box_late_at).
	box_late:          bool,
	isolate:           bool, // CSS isolation: isolate, a stacking context
	justify_items:     Align, // a grid's inline-axis alignment of its items in their cells
	justify_self:      Align_Self,
	align_content:     Justify, // a grid's rows in its free height, when align_content_set
	// Without align-content (CSS normal), a grid stretches its auto rows over its free height.
	align_content_set: bool,
	max_lines:         u16,
	x, y, w, h:        f32,
	right, bottom:     f32,
	min_w, max_w:      f32,
	min_h, max_h:      f32,
	gap:               f32,
	grow:              f32, // a fill's weight against its siblings that fill, as CSS flex-grow; 0 is 1
	// A percentage of the parent's content box as a fraction, 0 for none: layout turns it into a
	// fixed size once it knows the parent's, and hugs until then.
	pct_w, pct_h:      f32,
	padding:           [4]f32, // top, right, bottom, left
	// CSS margin outside the box, top, right, bottom, left; an auto side is 0 here and takes free
	// space on its axis.
	margin:            [4]f32,
	margin_auto:       bit_set[0 ..< 4;u8],
	z:                 i32,
	// CSS transform functions in fr.transforms, in the order they apply; paint only.
	transform_first:   u32,
	transform_count:   u32,
	origin:            [2]f32, // transform-origin, px or a fraction of the box on an axis in origin_pct
	origin_pct:        bit_set[0 ..< 2;u8],
	// A grid's tracks and its gap between rows (gap is between columns); a grid item's CSS
	// grid-column and grid-row as start line, end line and span, 0 for auto.
	cols, rows:        Track_Range,
	auto_row:          Track,
	row_gap:           f32,
	grid_col:          [3]i16,
	grid_row:          [3]i16,
	fill:              Color,
	gradient:          u32,
	stroke:            Color,
	stroke_colors:     [4]Color, // top, right, bottom, left, when stroke_multi
	stroke_width:      f32, // the widest side
	stroke_widths:     [4]f32, // top, right, bottom, left
	radius:            [4]f32, // tl, tr, br, bl
	opacity:           f32,
	shadow_first:      u32,
	shadow_count:      u32,
	text:              Str,
	span_first:        u32, // rich text runs in fr.spans; none means one run in the node's style
	span_count:        u32,
	font:              u16,
	font_size:         f32,
	line_height:       f32, // multiple of font_size
	letter_spacing:    f32,
	direction:         Text_Dir,
	features:          u16, // OpenType feature set (feature_intern), 0 for the font's defaults
	image:             i32, // image node source or image fill, -1 = none
	image_pos:         [2]f32, // CSS object-/background-position as fractions of the free space
	svg:               i32, // -1 = none

	// Layout output, relative to the frame origin.
	box:               Rect,
	bounds:            Rect, // painted area of the node and its subtree
	content_w:         f32,
	min_content:       f32, // min-content width: narrowest the content gets without overflowing
	content_h:         f32,
	glyph_first:       u32,
	glyph_count:       u32,
	line_first:        u32,
	line_count:        u32,
	deco_first:        u32,
	deco_count:        u32,
	// Where the node paints: frame units of its layout box to frame units on screen, its
	// ancestors' transforms included. Hit testing and highlights follow it (paint_box).
	xf:                Xform,
	// A grid item's cell: column, row, column span, row span. A grid's track sizes in
	// fr.grid, its columns then its rows.
	cell:              [4]u16,
	grid_first:        u32,
	grid_cols:         u16,
	grid_rows:         u16,
}

MAX_STOPS :: 8

Gradient :: struct {
	angle: f32, // CSS degrees: 0 = to top, 90 = to right
	count: u32,
	stops: [MAX_STOPS]Gradient_Stop,
}

Gradient_Stop :: struct {
	pos:   f32,
	color: Color,
}

// A CSS box-shadow. Outer ones show only outside the border box; inset ones inside the padding
// box, over the fill.
Shadow :: struct {
	x, y, blur, spread: f32,
	color:              Color,
	inset:              bool,
}

Glyph :: struct {
	x, y: f32, // glyph origin (pen plus shaping offset), relative to the text node box
	id:   u32, // glyph index in `font`
	font: u16, // the face actually used, which may be a fallback
	span: u16, // index into the node's spans (0 when it has none)
}

// A run of rich text: a byte range of the node's text with its own font, color and decoration.
Span :: struct {
	start, end: u32, // relative to the node's text
	font:       u16,
	decoration: Text_Deco,
	color:      Color,
	features:   u16,
}

// One decoration line, laid out with the text (relative to the node box). h is its thickness; a
// double line is two, and a wavy one runs between y and y + (1 + 2 * WAVE_AMPLITUDE) * h.
Deco :: struct {
	x, y, w, h: f32,
	color:      Color,
	style:      Deco_Style,
}

Text_Line :: struct {
	x, y, w, h:  f32, // line box relative to the text node box
	baseline:    f32,
	glyph_first: u32,
	glyph_count: u32,
	start, end:  u32, // logical byte range of the node's text on this line (SVG export)
	ellipsis:    bool, // the line ends in "…"
	rtl:         bool, // the paragraph's base direction
}

// A frame owns all of its memory, so replacing or removing one frees exactly what it used.
Frame :: struct {
	name:         Str,
	x, y:         f64, // world position; f64 so far-away frames stay precise at 6400%
	nodes:        [dynamic]Node, // nodes[0] is the frame's root box
	strings:      [dynamic]u8,
	garbage:      int, // pool bytes no node references any more
	gradients:    [dynamic]Gradient,
	shadows:      [dynamic]Shadow,
	transforms:   [dynamic]Transform_Fn,
	spans:        [dynamic]Span,
	glyphs:       [dynamic]Glyph, // layout output
	lines:        [dynamic]Text_Line, // layout output
	decos:        [dynamic]Deco, // layout output
	dirty:        bool,
	// Paint order as node indices when z-index or positioning reorders siblings (paint_order);
	// empty when it is the array order. paint_pos is each node's place in it.
	paint:        [dynamic]u32,
	paint_pos:    [dynamic]u32,
	tracks:       [dynamic]Track,
	grid:         [dynamic]f32, // layout output: grid track sizes
	// Some text waits for a font: laid out again when one arrives (fonts_changed).
	text_pending: bool,
}

frame_make :: proc(allocator: mem.Allocator) -> Frame {
	return Frame {
		nodes = make([dynamic]Node, 0, 64, allocator),
		strings = make([dynamic]u8, 0, 1024, allocator),
		gradients = make([dynamic]Gradient, 0, 4, allocator),
		shadows = make([dynamic]Shadow, 0, 8, allocator),
		transforms = make([dynamic]Transform_Fn, 0, 0, allocator),
		spans = make([dynamic]Span, 0, 0, allocator),
		glyphs = make([dynamic]Glyph, 0, 256, allocator),
		lines = make([dynamic]Text_Line, 0, 32, allocator),
		decos = make([dynamic]Deco, 0, 0, allocator),
		paint = make([dynamic]u32, 0, 0, allocator),
		paint_pos = make([dynamic]u32, 0, 0, allocator),
		tracks = make([dynamic]Track, 0, 0, allocator),
		grid = make([dynamic]f32, 0, 0, allocator),
		dirty = true,
	}
}

frame_destroy :: proc(fr: ^Frame) {
	delete(fr.nodes)
	delete(fr.strings)
	delete(fr.gradients)
	delete(fr.shadows)
	delete(fr.transforms)
	delete(fr.spans)
	delete(fr.glyphs)
	delete(fr.lines)
	delete(fr.decos)
	delete(fr.paint)
	delete(fr.paint_pos)
	delete(fr.tracks)
	delete(fr.grid)
}

frame_bytes :: proc(fr: ^Frame) -> int {
	return(
		cap(fr.nodes) * size_of(Node) +
		cap(fr.strings) +
		cap(fr.gradients) * size_of(Gradient) +
		cap(fr.shadows) * size_of(Shadow) +
		cap(fr.transforms) * size_of(Transform_Fn) +
		cap(fr.spans) * size_of(Span) +
		cap(fr.glyphs) * size_of(Glyph) +
		cap(fr.lines) * size_of(Text_Line) +
		cap(fr.decos) * size_of(Deco) +
		(cap(fr.paint) + cap(fr.paint_pos)) * size_of(u32) +
		cap(fr.tracks) * size_of(Track) +
		cap(fr.grid) * size_of(f32) \
	)
}

str_get :: #force_inline proc(fr: ^Frame, s: Str) -> string {
	return string(fr.strings[s.off:][:s.len])
}

str_put :: proc(fr: ^Frame, s: string) -> Str {
	off := len(fr.strings)
	append(&fr.strings, s)
	return {u32(off), u32(len(s))}
}

frame_id :: proc(fr: ^Frame) -> string {
	return str_get(fr, fr.nodes[0].id)
}

find_frame :: proc(id: string) -> int {
	for &fr, i in st.frames {
		if frame_id(&fr) == id {
			return i
		}
	}
	return -1
}

// find_frame through the node index, for root ids.
frame_slot :: proc(id: string) -> int {
	if ref, ok := st.node_ids[id]; ok && ref.node == 0 {
		return int(ref.frame)
	}
	return find_frame(id)
}

load_scene :: proc(json: string) -> string {
	t0 := host_now()
	defer mem.dynamic_arena_reset(&st.parse_arena)
	// Parsing interns images and svgs even when it fails; the next frame releases strays.
	st.sweep = true

	parsed := make([dynamic]Frame, 0, 16, context.allocator)
	background := st.background
	if err := parse_scene(json, &parsed, &background); err != "" {
		for &fr in parsed {
			frame_destroy(&fr)
		}
		delete(parsed)
		return err
	}

	node_drag_forget(-1)
	for &fr in st.frames {
		frame_destroy(&fr)
	}
	delete(st.frames)
	st.frames = parsed
	st.background = background
	ramps_reset(&st.ramps)
	rebuild_node_ids()
	retry_failed_resources()
	st.dirty = true
	st.stats.parse_ms = f32(host_now() - t0)
	return ""
}

upsert_frame :: proc(json: string) -> string {
	return put_frame(json, nil)
}

// What the host says about a frame's root instead of the document's own fields.
Frame_Root :: struct {
	id, name: string,
	x, y:     f64,
}

put_frame :: proc(json: string, root: Maybe(Frame_Root)) -> string {
	t0 := host_now()
	armed := flash_armed
	flash_armed = false
	defer mem.dynamic_arena_reset(&st.parse_arena)
	st.sweep = true

	fr := frame_make(context.allocator)
	if err := parse_frame_json(json, &fr); err != "" {
		frame_destroy(&fr)
		return err
	}
	if root, ok := root.?; ok {
		n := &fr.nodes[0]
		n.id = str_put(&fr, root.id)
		n.x, n.y = 0, 0
		n.anchors += {.Left, .Top}
		fr.name = str_put(&fr, root.name)
		fr.x, fr.y = root.x, root.y
	}
	i := find_frame(frame_id(&fr))
	if i >= 0 && armed {
		flash_diff(&st.frames[i], &fr)
	}
	if i >= 0 {
		node_drag_forget(i)
		unindex_frame(i)
		frame_destroy(&st.frames[i])
		st.frames[i] = fr
	} else {
		i = len(st.frames)
		append(&st.frames, fr)
	}
	index_frame(i)
	retry_failed_resources()
	st.dirty = true
	st.stats.parse_ms = f32(host_now() - t0)
	return ""
}

move_frame :: proc(id: string, x, y: f64) -> bool {
	i := find_frame(id)
	if i < 0 {
		return false
	}
	st.frames[i].x, st.frames[i].y = x, y
	st.dirty = true
	return true
}

// Removes the frames with these root ids ('\n' separated) and returns how many there were.
// Linear in the nodes of the removed frames and of those that slide down: leaving a page drops
// hundreds at once, and re-indexing every node per frame took about a second.
remove_frames :: proc(ids: string) -> int {
	gone := make(map[int]struct{}, 16, context.temp_allocator)
	defer free_all(context.temp_allocator)
	rest := ids
	for id in strings.split_lines_iterator(&rest) {
		if i := frame_slot(id); i >= 0 {
			gone[i] = {}
		}
	}
	if len(gone) == 0 {
		return 0
	}
	if len(gone) == len(st.frames) {
		for &fr in st.frames {
			frame_destroy(&fr)
		}
		clear(&st.frames)
		rebuild_node_ids()
	} else {
		kept := 0
		for i in 0 ..< len(st.frames) {
			if i in gone {
				unindex_frame(i)
				frame_destroy(&st.frames[i])
				continue
			}
			if kept != i {
				st.frames[kept] = st.frames[i]
				reindex_frame(kept, i)
			}
			kept += 1
		}
		resize(&st.frames, kept)
		st.stats.frames = u32(kept)
	}
	st.sweep = true
	st.dirty = true
	return len(gone)
}

// Points the index entries of the frame that moved from slot `from` to slot `to`.
reindex_frame :: proc(to, from: int) {
	fr := &st.frames[to]
	for &n in fr.nodes {
		if r, ok := &st.node_ids[str_get(fr, n.id)]; ok && r.frame == u32(from) {
			r.frame = u32(to)
		}
	}
}

// Moves a parsed subtree's strings and side arrays into the frame's pools. Its ends stay
// relative to its first node.
home_subtree :: proc(fr: ^Frame, tmp: ^Frame) -> []Node {
	nodes := tmp.nodes[:]
	for &n in nodes {
		n.id = str_put(fr, str_get(tmp, n.id))
		n.text = str_put(fr, str_get(tmp, n.text))
		n.name = str_put(fr, str_get(tmp, n.name))
		n.family = str_put(fr, str_get(tmp, n.family))
		n.source = str_put(fr, str_get(tmp, n.source))
		if n.shadow_count > 0 {
			first := len(fr.shadows)
			append(&fr.shadows, ..tmp.shadows[n.shadow_first:][:n.shadow_count])
			n.shadow_first = u32(first)
		}
		if n.transform_count > 0 {
			first := len(fr.transforms)
			append(&fr.transforms, ..tmp.transforms[n.transform_first:][:n.transform_count])
			n.transform_first = u32(first)
		}
		if n.fill_kind == .Gradient {
			append(&fr.gradients, tmp.gradients[n.gradient])
			n.gradient = u32(len(fr.gradients) - 1)
		}
		if n.span_count > 0 {
			first := len(fr.spans)
			append(&fr.spans, ..tmp.spans[n.span_first:][:n.span_count])
			n.span_first = u32(first)
		}
		n.cols = move_tracks(&fr.tracks, tmp, n.cols)
		n.rows = move_tracks(&fr.tracks, tmp, n.rows)
	}
	return nodes
}

// Splices the new subtree over the old one inside the same frame. The old subtree's strings
// stay in the pool as garbage until compaction, which bounds memory under repeated edits.
replace_node :: proc(json: string) -> string {
	t0 := host_now()
	defer mem.dynamic_arena_reset(&st.parse_arena)
	st.sweep = true

	tmp := frame_make(mem.dynamic_arena_allocator(&st.parse_arena))
	if err := parse_node_json(json, &tmp); err != "" {
		return err
	}
	id := str_get(&tmp, tmp.nodes[0].id)
	ref, found := st.node_ids[id]
	if !found {
		return "node_replace: unknown node id"
	}
	fr := &st.frames[ref.frame]
	at := int(ref.node)
	if at == 0 {
		return "node_replace: use frame_upsert to replace a frame root"
	}

	node_drag_forget(int(ref.frame))
	old_end := int(fr.nodes[at].end)
	old_count := old_end - at
	for i in at ..< old_end {
		n := &fr.nodes[i]
		fr.garbage += node_string_bytes(n)
		if n.kind == .Text {
			st.stats.text_nodes -= 1
		}
		if r, ok := st.node_ids[str_get(fr, n.id)]; ok && r == {ref.frame, u32(i)} {
			key, _ := delete_key(&st.node_ids, str_get(fr, n.id))
			delete(key)
		}
	}

	new_nodes := home_subtree(fr, &tmp)

	delta := len(new_nodes) - old_count
	for i in 0 ..< at {
		if int(fr.nodes[i].end) >= old_end {
			fr.nodes[i].end = u32(int(fr.nodes[i].end) + delta)
		}
	}
	for &n in new_nodes {
		n.end = u32(int(n.end) + at)
	}
	tail := len(fr.nodes) - old_end
	if delta > 0 {
		resize(&fr.nodes, len(fr.nodes) + delta)
	}
	if tail > 0 && delta != 0 {
		copy(fr.nodes[old_end + delta:][:tail], fr.nodes[old_end:][:tail])
		for i in old_end + delta ..< old_end + delta + tail {
			fr.nodes[i].end = u32(int(fr.nodes[i].end) + delta)
		}
	}
	if delta < 0 {
		resize(&fr.nodes, len(fr.nodes) + delta)
	}
	copy(fr.nodes[at:][:len(new_nodes)], new_nodes)

	if fr.garbage > 64 * 1024 && fr.garbage > len(fr.strings) / 2 {
		compact_frame(fr)
	}

	// Only this frame's index entries move: drop the old subtree's ids (above), shift the
	// nodes after it, then add the new subtree.
	for i in at + len(new_nodes) ..< len(fr.nodes) {
		if r, ok := &st.node_ids[str_get(fr, fr.nodes[i].id)]; ok && r^ == {ref.frame, u32(i - delta)} {
			r.node = u32(i)
		}
	}
	for i in at ..< at + len(new_nodes) {
		n := &fr.nodes[i]
		if n.kind == .Text {
			st.stats.text_nodes += 1
		}
		id := str_get(fr, n.id)
		if id != "" && id not_in st.node_ids {
			st.node_ids[strings.clone(id)] = {ref.frame, u32(i)}
		}
	}
	st.stats.nodes = u32(int(st.stats.nodes) + delta)
	retry_failed_resources()
	fr.dirty = true
	st.dirty = true
	st.stats.parse_ms = f32(host_now() - t0)
	return ""
}

// Pool bytes a node leaves behind when it is replaced (strings and side arrays).
node_string_bytes :: proc(n: ^Node) -> int {
	return(
		int(n.id.len + n.text.len + n.name.len + n.family.len + n.source.len) +
		int(n.span_count) * size_of(Span) +
		int(n.shadow_count) * size_of(Shadow) +
		int(n.transform_count) * size_of(Transform_Fn) +
		int(n.cols.count + n.rows.count) * size_of(Track) \
	)
}

// Copies live strings, shadows and gradients into fresh arrays and drops the old ones.
compact_frame :: proc(fr: ^Frame) {
	strs := make([dynamic]u8, 0, len(fr.strings) - fr.garbage + 64, context.allocator)
	shadows := make([dynamic]Shadow, 0, len(fr.shadows), context.allocator)
	transforms := make([dynamic]Transform_Fn, 0, len(fr.transforms), context.allocator)
	gradients := make([dynamic]Gradient, 0, len(fr.gradients), context.allocator)
	spans := make([dynamic]Span, 0, len(fr.spans), context.allocator)
	tracks := make([dynamic]Track, 0, len(fr.tracks), context.allocator)

	move :: proc(dst: ^[dynamic]u8, fr: ^Frame, s: Str) -> Str {
		off := len(dst)
		append(dst, str_get(fr, s))
		return {u32(off), s.len}
	}
	fr.name = move(&strs, fr, fr.name)
	for &n in fr.nodes {
		n.id = move(&strs, fr, n.id)
		n.text = move(&strs, fr, n.text)
		n.name = move(&strs, fr, n.name)
		n.family = move(&strs, fr, n.family)
		n.source = move(&strs, fr, n.source)
		if n.shadow_count > 0 {
			first := len(shadows)
			append(&shadows, ..fr.shadows[n.shadow_first:][:n.shadow_count])
			n.shadow_first = u32(first)
		}
		if n.transform_count > 0 {
			first := len(transforms)
			append(&transforms, ..fr.transforms[n.transform_first:][:n.transform_count])
			n.transform_first = u32(first)
		}
		if n.fill_kind == .Gradient {
			append(&gradients, fr.gradients[n.gradient])
			n.gradient = u32(len(gradients) - 1)
		}
		if n.span_count > 0 {
			first := len(spans)
			append(&spans, ..fr.spans[n.span_first:][:n.span_count])
			n.span_first = u32(first)
		}
		n.cols = move_tracks(&tracks, fr, n.cols)
		n.rows = move_tracks(&tracks, fr, n.rows)
	}
	delete(fr.strings)
	delete(fr.shadows)
	delete(fr.transforms)
	delete(fr.gradients)
	delete(fr.spans)
	fr.strings, fr.shadows, fr.gradients, fr.spans = strs, shadows, gradients, spans
	delete(fr.tracks)
	fr.transforms, fr.tracks = transforms, tracks
	fr.garbage = 0
}

move_tracks :: proc(dst: ^[dynamic]Track, from: ^Frame, r: Track_Range) -> Track_Range {
	if r.count == 0 {
		return {}
	}
	first := len(dst)
	append(dst, ..from.tracks[r.first:][:r.count])
	return {u32(first), r.count}
}

rebuild_node_ids :: proc() {
	for key in st.node_ids {
		delete(key)
	}
	clear(&st.node_ids)
	st.stats.nodes, st.stats.text_nodes, st.stats.scene_bytes = 0, 0, 0
	for _, ai in st.frames {
		index_frame(ai)
	}
}

// Adds a frame's ids to the index and its counts to the stats. An id another frame
// already holds keeps pointing there. Per frame, so loading n frames one by one stays
// linear in their nodes.
index_frame :: proc(ai: int) {
	fr := &st.frames[ai]
	reserve(&st.node_ids, len(st.node_ids) + len(fr.nodes))
	texts := 0
	for &n, ni in fr.nodes {
		if n.kind == .Text {
			texts += 1
		}
		id := str_get(fr, n.id)
		if id == "" {
			continue
		}
		key, ref, inserted, _ := map_entry(&st.node_ids, id)
		if inserted {
			key^ = strings.clone(id)
			ref^ = {u32(ai), u32(ni)}
		}
	}
	st.stats.frames = u32(len(st.frames))
	st.stats.nodes += u32(len(fr.nodes))
	st.stats.text_nodes += u32(texts)
	st.stats.scene_bytes += u32(frame_bytes(fr))
}

// Takes a frame's ids out of the index and its counts out of the stats.
unindex_frame :: proc(ai: int) {
	fr := &st.frames[ai]
	texts := 0
	for &n in fr.nodes {
		if n.kind == .Text {
			texts += 1
		}
		id := str_get(fr, n.id)
		if r, ok := st.node_ids[id]; ok && r.frame == u32(ai) {
			key, _ := delete_key(&st.node_ids, id)
			delete(key)
		}
	}
	st.stats.nodes -= min(st.stats.nodes, u32(len(fr.nodes)))
	st.stats.text_nodes -= min(st.stats.text_nodes, u32(texts))
	st.stats.scene_bytes -= min(st.stats.scene_bytes, u32(frame_bytes(fr)))
}

layout_dirty_frames :: proc() {
	any_dirty := false
	t0 := host_now()
	bytes := 0
	for &fr in st.frames {
		if fr.dirty {
			layout_frame(&fr)
			link_parents(&fr)
			fr.dirty = false
			any_dirty = true
		}
		bytes += frame_bytes(&fr)
	}
	if any_dirty {
		st.stats.layout_ms = f32(host_now() - t0)
		st.stats.scene_bytes = u32(bytes)
	}
}

mark_all_dirty :: proc() {
	for &fr in st.frames {
		fr.dirty = true
	}
	st.dirty = true
}
