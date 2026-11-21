package renderer

import design "../design"
import "base:runtime"
import "core:mem"
import "core:mem/virtual"
import "core:slice"
import "core:strings"

Color :: [4]u8

Node_Kind :: enum u8 {
	Box,
	Rect,
	Text,
	Image,
	Svg,
}

NODE_KIND_NAMES := [Node_Kind]string {
	.Box   = "box",
	.Rect  = "rect",
	.Text  = "text",
	.Image = "image",
	.Svg   = "svg",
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
	margin_auto:       bit_set[0 ..< 4;u8],
	origin_pct:        bit_set[0 ..< 2;u8],
	direction:         Text_Dir,
	max_lines:         u16,
	text_ix:           u32, // 1 + its index in fr.texts, 0 for none (text_of)
	grid_ix:           u32, // 1 + its index in fr.grids, 0 for none (grid_of)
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
	z:                 i32,
	// CSS transform functions in fr.transforms, in the order they apply; paint only.
	transform_first:   u32,
	transform_count:   u32,
	origin:            [2]f32, // transform-origin, px or a fraction of the box on an axis in origin_pct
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
	image:             i32, // image node source or image fill, -1 = none
	image_pos:         [2]f32, // CSS object-/background-position as fractions of the free space
	svg:               i32, // -1 = none

	// Layout output, relative to the frame origin.
	box:               Rect,
	bounds:            Rect, // painted area of the node and its subtree
	content_w:         f32,
	min_content:       f32, // min-content width: narrowest the content gets without overflowing
	content_h:         f32,
	// Where the node paints: frame units of its layout box to frame units on screen, its
	// ancestors' transforms included. Hit testing and highlights follow it (paint_box).
	xf:                Xform,
}

Text_Info :: struct {
	text:           Str,
	family:         Str, // fontFamily as written, before generic families map to Noto
	source:         Str, // the text before textTransform; empty when it is the text
	span_first:     u32, // rich text runs in fr.spans; none means one run in the node's style
	span_count:     u32,
	font_size:      f32,
	line_height:    f32, // multiple of font_size
	letter_spacing: f32,
	decoration:     Text_Deco,
	font:           u16,
	features:       u16, // OpenType feature set (feature_intern), 0 for the font's defaults
	// Layout output.
	glyph_first:    u32,
	glyph_count:    u32,
	line_first:     u32,
	line_count:     u32,
	deco_first:     u32,
	deco_count:     u32,
}

Grid_Info :: struct {
	// A grid's tracks and its gap between rows (gap is between columns); a grid item's CSS
	// grid-column and grid-row as start line, end line and span, 0 for auto.
	cols, rows: Track_Range,
	auto_row:   Track,
	row_gap:    f32,
	grid_col:   [3]i16,
	grid_row:   [3]i16,
	// Layout output. A grid item's cell: column, row, column span, row span. A grid's track
	// sizes in fr.grid, its columns then its rows.
	cell:       [4]u16,
	grid_first: u32,
	grid_cols:  u16,
	grid_rows:  u16,
}

@(rodata)
NO_TEXT := Text_Info{}

@(rodata)
NO_GRID := Grid_Info{}

text_of :: #force_inline proc(fr: ^Frame, n: ^Node) -> ^Text_Info {
	return n.text_ix == 0 ? &NO_TEXT : &fr.texts[n.text_ix - 1]
}

grid_of :: #force_inline proc(fr: ^Frame, n: ^Node) -> ^Grid_Info {
	return n.grid_ix == 0 ? &NO_GRID : &fr.grids[n.grid_ix - 1]
}

text_add :: proc(fr: ^Frame, n: ^Node) -> ^Text_Info {
	if n.text_ix == 0 {
		append(&fr.texts, Text_Info{font_size = 16})
		n.text_ix = u32(len(fr.texts))
	}
	return &fr.texts[n.text_ix - 1]
}

grid_add :: proc(fr: ^Frame, n: ^Node) -> ^Grid_Info {
	if n.grid_ix == 0 {
		append(&fr.grids, Grid_Info{})
		n.grid_ix = u32(len(fr.grids))
	}
	return &fr.grids[n.grid_ix - 1]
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

Frame :: struct {
	arena:        ^virtual.Arena,
	name:         Str,
	x, y:         f64, // world position; f64 so far-away frames stay precise at 6400%
	nodes:        [dynamic]Node, // nodes[0] is the frame's root box
	strings:      [dynamic]u8,
	garbage:      int, // pool bytes no node references any more
	gradients:    [dynamic]Gradient,
	shadows:      [dynamic]Shadow,
	transforms:   [dynamic]Transform_Fn,
	spans:        [dynamic]Span,
	texts:        [dynamic]Text_Info,
	grids:        [dynamic]Grid_Info,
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
	raised:       bool,
	uid:          u64,
	gen:          u32,
	edits:        u32,
	version:      u64,
	pic:          i32,
	stub:         bool,
	stub_kids:    bool,
	lazy:         bool,
	strip:        bool,
	heap:         bool,
}

raise_frames :: proc(ids: []string, on: bool) {
	for &fr in st.frames do fr.raised = false
	if on {
		for id in ids {
			if ref, ok := node_ref(id); ok do st.frames[ref.frame].raised = true
		}
	}
	scene_moved()
}

frame_arena :: proc(block: uint = FRAME_BLOCK) -> ^virtual.Arena {
	arena, _ := virtual.arena_growing_bootstrap_new_by_offset(virtual.Arena, 0, block)
	return arena
}

frame_make :: proc(small := false) -> Frame {
	arena := frame_arena(small ? SMALL_FRAME_BLOCK : FRAME_BLOCK)
	allocator := virtual.arena_allocator(arena)
	big := small ? 0 : 1

	return Frame {
		arena = arena,
		nodes = make([dynamic]Node, 0, small ? 1 : 64, allocator),
		strings = make([dynamic]u8, 0, small ? 64 : 1024, allocator),
		gradients = make([dynamic]Gradient, 0, 4 * big, allocator),
		shadows = make([dynamic]Shadow, 0, 8 * big, allocator),
		transforms = make([dynamic]Transform_Fn, 0, 0, allocator),
		spans = make([dynamic]Span, 0, 0, allocator),
		texts = make([dynamic]Text_Info, 0, 0, allocator),
		grids = make([dynamic]Grid_Info, 0, 0, allocator),
		glyphs = make([dynamic]Glyph, 0, 256 * big, allocator),
		lines = make([dynamic]Text_Line, 0, 32 * big, allocator),
		decos = make([dynamic]Deco, 0, 0, allocator),
		paint = make([dynamic]u32, 0, 0, allocator),
		paint_pos = make([dynamic]u32, 0, 0, allocator),
		tracks = make([dynamic]Track, 0, 0, allocator),
		grid = make([dynamic]f32, 0, 0, allocator),
		dirty = true,
	}
}

FRAME_BLOCK :: 256 << 10
SMALL_FRAME_BLOCK :: 4 << 10

frame_destroy :: proc(fr: ^Frame) {
	if fr.heap {
		delete(fr.nodes)
		delete(fr.strings)
		fr.nodes, fr.strings = nil, nil
		fr.heap = false
		return
	}
	if fr.arena == nil {
		return
	}
	bury(fr.arena)
	fr.arena = nil
}

frame_bytes :: proc(fr: ^Frame) -> int {
	if fr.arena == nil do return cap(fr.nodes) * size_of(Node) + cap(fr.strings)
	return int(fr.arena.total_used)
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
	return frame_slot(id)
}

// The frame whose root id is id, through the node index, where roots always hold their ids.
frame_slot :: proc(id: string) -> int {
	if ref, ok := node_ref(id); ok && ref.node == 0 {
		return int(ref.frame)
	}
	return -1
}

// Where the host puts a frame and what it calls it.
Frame_Root :: struct {
	id, name: string,
	x, y:     f64,
	version:  u64,
}

// put_frame draws doc, already expanded, as the frame with root's id, replacing the one there.
put_frame :: proc(doc: design.Document, root: Frame_Root) -> int {
	t0 := host_now()
	defer mem.dynamic_arena_reset(&st.parse_arena)

	// The frame and the fonts, images and features it interns outlive the caller's allocator.
	context.allocator = runtime.default_allocator()

	fr := frame_make()
	frame_from_document(doc, &fr)
	fr.nodes[0].id = str_put(&fr, root.id)
	fr.name = str_put(&fr, root.name)
	fr.x, fr.y = root.x, root.y
	fr.version = root.version

	i := install_frame(fr)
	st.stats.parse_ms = f32(host_now() - t0)
	return i
}

install_frame :: proc(fr: Frame) -> int {
	fr := fr
	armed := flash_armed
	flash_armed = false
	st.sweep = true

	if fr.uid == 0 {
		st.next_uid += 1
		fr.uid = st.next_uid
	}
	if fr.version == 0 do fr.version = fresh_version()
	fr.pic = screen_attach(frame_id(&fr))

	i := frame_slot(frame_id(&fr))
	if i >= 0 && armed {
		before := st.frames[i].stub ? make(map[string]u64, context.temp_allocator) : node_hashes(&st.frames[i])
		flash_changed(before, &fr)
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
	sweep_mark(&st.frames[i])
	if !fr.stub do retry_failed_resources()
	scene_moved()
	return i
}

swap_frame :: proc(i: int, fr: Frame) {
	node_drag_forget(i)
	unindex_frame(i)
	frame_destroy(&st.frames[i])
	st.frames[i] = fr
	index_frame(i)
	sweep_mark(&st.frames[i])
	st.sweep = true
}

// clear_frames removes every frame, as when leaving a project.
clear_frames :: proc() {
	node_drag_forget(-1)
	doomed := make([dynamic]^virtual.Arena, 0, len(st.frames), context.temp_allocator)
	for &fr in st.frames {
		screen_detach(fr.pic)
		if !fr.heap && fr.arena != nil {
			append(&doomed, fr.arena)
			fr.arena = nil
		} else {
			frame_destroy(&fr)
		}
	}
	bury_all(doomed[:])
	clear(&st.frames)
	sweep_restart()
	ramps_reset(&st.ramps)
	rebuild_node_ids()
	scene_moved()
}

// Puts the frames with these root ids in this paint order, in the slots they hold; others stay.
order_frames :: proc(ids: []string) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	from := make([dynamic]int, 0, len(ids), context.temp_allocator)
	for id in ids do if i := frame_slot(id); i >= 0 do append(&from, i)
	if slice.is_sorted(from[:]) do return

	to := slice.clone(from[:], context.temp_allocator)
	slice.sort(to)
	old := make([]Frame, len(from), context.temp_allocator)
	for i, k in from do old[k] = st.frames[i]
	for k in 0 ..< len(from) {
		st.frames[to[k]] = old[k]
		reindex_frame(to[k], from[k])
	}

	clear(&st.label_spans)
	scene_moved()
}

move_frame :: proc(id: string, x, y: f64) -> bool {
	i := find_frame(id)
	if i < 0 {
		return false
	}
	st.frames[i].x, st.frames[i].y = x, y
	scene_moved()
	return true
}

// Removes the frames with these root ids ('\n' separated) and returns how many there were.
// Linear in the nodes of the removed frames and of those that slide down: leaving a page drops
// hundreds at once, and re-indexing every node per frame took about a second.
remove_frames :: proc(ids: string) -> int {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	gone := make(map[int]struct{}, 16, context.temp_allocator)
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
			screen_detach(fr.pic)
			frame_destroy(&fr)
		}
		clear(&st.frames)
		rebuild_node_ids()
	} else {
		kept := 0
		for i in 0 ..< len(st.frames) {
			if i in gone {
				unindex_frame(i)
				screen_detach(st.frames[i].pic)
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

	sweep_restart()
	st.sweep = true
	scene_moved()
	return len(gone)
}

// Points the index entries of the frame that moved from slot `from` to slot `to`.
reindex_frame :: proc(to, from: int) {
	fr := &st.frames[to]
	for &n in fr.nodes {
		if r, ok := node_ref_ptr(str_get(fr, n.id)); ok && r.frame == u32(from) {
			r.frame = u32(to)
		}
	}
}

// Copies live strings, shadows and gradients into a fresh arena and drops the old one.
compact_frame :: proc(fr: ^Frame) {
	arena := frame_arena()
	a := virtual.arena_allocator(arena)
	strs := make([dynamic]u8, 0, len(fr.strings) - fr.garbage + 64, a)
	shadows := make([dynamic]Shadow, 0, len(fr.shadows), a)
	transforms := make([dynamic]Transform_Fn, 0, len(fr.transforms), a)
	gradients := make([dynamic]Gradient, 0, len(fr.gradients), a)
	spans := make([dynamic]Span, 0, len(fr.spans), a)
	tracks := make([dynamic]Track, 0, len(fr.tracks), a)
	texts := make([dynamic]Text_Info, 0, len(fr.texts), a)
	grids := make([dynamic]Grid_Info, 0, len(fr.grids), a)

	move :: proc(dst: ^[dynamic]u8, fr: ^Frame, s: Str) -> Str {
		off := len(dst)
		append(dst, str_get(fr, s))
		return {u32(off), s.len}
	}

	fr.name = move(&strs, fr, fr.name)
	for &n in fr.nodes {
		n.id = move(&strs, fr, n.id)
		n.name = move(&strs, fr, n.name)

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

		if n.text_ix > 0 {
			t := fr.texts[n.text_ix - 1]
			t.text = move(&strs, fr, t.text)
			t.family = move(&strs, fr, t.family)
			t.source = move(&strs, fr, t.source)
			if t.span_count > 0 {
				first := len(spans)
				append(&spans, ..fr.spans[t.span_first:][:t.span_count])
				t.span_first = u32(first)
			}
			append(&texts, t)
			n.text_ix = u32(len(texts))
		}

		if n.grid_ix > 0 {
			g := fr.grids[n.grid_ix - 1]
			g.cols = move_tracks(&tracks, fr, g.cols)
			g.rows = move_tracks(&tracks, fr, g.rows)
			append(&grids, g)
			n.grid_ix = u32(len(grids))
		}
	}

	moved := fr^
	moved.arena = arena
	moved.strings, moved.shadows, moved.gradients, moved.spans = strs, shadows, gradients, spans
	moved.transforms, moved.tracks = transforms, tracks
	moved.texts, moved.grids = texts, grids

	moved.nodes = copy_into(fr.nodes, a)
	moved.glyphs = copy_into(fr.glyphs, a)
	moved.lines = copy_into(fr.lines, a)
	moved.decos = copy_into(fr.decos, a)
	moved.paint = copy_into(fr.paint, a)
	moved.paint_pos = copy_into(fr.paint_pos, a)
	moved.grid = copy_into(fr.grid, a)
	moved.garbage = 0

	frame_destroy(fr)
	fr^ = moved
}

copy_into :: proc(src: [dynamic]$T, a: mem.Allocator) -> [dynamic]T {
	out := make([dynamic]T, len(src), max(len(src), 1), a)
	copy(out[:], src[:])
	return out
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
	old := st.node_ids
	st.node_ids = ids_make(st.alloc)
	for m in old.shards do bury_ids(m)
	st.stats.frames, st.stats.nodes, st.stats.text_nodes, st.stats.scene_bytes = 0, 0, 0, 0

	for _, ai in st.frames {
		index_frame(ai)
	}
}

// Adds a frame's ids to the index and its counts to the stats. An id another frame
// already holds keeps pointing there, unless it is this frame's root id. Per frame, so
// loading n frames one by one stays linear in their nodes.
index_frame :: proc(ai: int) {
	fr := &st.frames[ai]
	texts := 0

	for &n, ni in fr.nodes {
		if n.kind == .Text {
			texts += 1
		}

		id := str_get(fr, n.id)
		if id == "" {
			continue
		}

		key, ref, inserted := ids_entry(&st.node_ids, id)
		if inserted {
			key^ = strings.clone(id, runtime.heap_allocator())
			ref^ = {u32(ai), u32(ni)}
		} else if ni == 0 {
			ref^ = {u32(ai), 0}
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
		if r, ok := node_ref(id); ok && r.frame == u32(ai) {
			key := ids_delete(&st.node_ids, id)
			delete(key, runtime.heap_allocator())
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
		if fr.dirty && fr.stub {
			fr.dirty = false
		} else if fr.dirty {
			layout_frame(&fr)
			link_parents(&fr)
			fr.dirty = false
			if fr.gen > 0 do fr.version = fresh_version()
			fr.gen += 1
			any_dirty = true
		}
		bytes += frame_bytes(&fr)
	}

	if any_dirty {
		st.scene_gen += 1
		st.stats.layout_ms = f32(host_now() - t0)
		st.stats.scene_bytes = u32(bytes)
	}
}

layout_one :: proc(i: int) {
	if i < 0 || i >= len(st.frames) do return
	fr := &st.frames[i]
	if !fr.dirty do return
	fr.dirty = false
	if fr.stub do return
	layout_frame(fr)
	link_parents(fr)
	if fr.gen > 0 do fr.version = fresh_version()
	fr.gen += 1
	st.scene_gen += 1
}

mark_all_dirty :: proc() {
	for &fr in st.frames {
		fr.dirty = true
	}
	scene_changed()
}
