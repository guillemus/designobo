package renderer

import "app:design"
import "base:runtime"
import "core:mem"
import "core:mem/virtual"
import "core:strings"

// Frames made off the main thread. A parse thread owns a Frame_Maker: frame_make_from flattens a
// document and lays it out there, and the main thread only puts the result on the canvas
// (put_made).
//
// Fonts, images and svgs belong to the main thread. A made frame names the ones it uses in its
// Frame_Refs and put_made looks them up. Laying out needs the fonts themselves, so the main thread
// changes them, and calls HarfBuzz, only between fonts_write_begin and fonts_write_end, while
// makers read them between fonts_read_begin and fonts_read_end (threads.odin). A maker never
// changes them: a frame that needs a font nobody asked for yet comes without its layout, and once
// the main thread has asked, a maker lays it out again (made_wants_maker, frame_make_again).

Frame_Maker :: struct {
	// frame's arrays are kept from one document to the next; the made frame is a copy that fits.
	frame:         Frame,
	refs:          Frame_Refs,
	shaper:        Shaper,
	text:          Text_Scratch,
	fonts_gen:     u64,
	fonts_arrived: u64,
	needs_main:    bool,
}

// What a frame shares with the others. Until put_made or fonts_find, its nodes, fills, texts and
// spans hold places in these lists instead of ids.
Frame_Refs :: struct {
	fonts:       [dynamic]Font_Ref,
	features:    [dynamic]string,
	images:      [dynamic]string,
	svgs:        [dynamic]Svg_Ref,
	// asset_nodes are the nodes with an image or an svg.
	asset_nodes: [dynamic]u32,
}

Font_Ref :: struct {
	family: string,
	weight: i32,
	italic: bool,
}

Svg_Ref :: struct {
	markup: string,
	color:  Color,
}

Made_Frame :: struct {
	frame:         Frame,
	refs:          Frame_Refs,
	fonts_gen:     u64,
	fonts_arrived: u64,
	fonts_known:   u64,
	fonts_found:   bool,
	laid_out:      bool,
	tries:         int,
}

// The maker of this thread; the main thread has none.
@(private, thread_local)
frame_maker: ^Frame_Maker

MAKER_POOL_MAX :: 100_000 // glyphs a maker keeps shaped
MADE_TRIES_MAX :: 4
MADE_STRING_SPARE :: 256 // for the root's id and name, which put_made adds

frame_maker_open :: proc() -> ^Frame_Maker {
	context.allocator = runtime.heap_allocator()

	maker := new(Frame_Maker)
	frame_maker = maker
	{
		// Its buffer is HarfBuzz's.
		fonts_read_begin()
		defer fonts_read_end()
		shaping_begin()
		defer shaping_end()

		shaper_init(&maker.shaper, context.allocator)
	}
	text_scratch_init(&maker.text, context.allocator)
	frame_arrays_init(&maker.frame, context.allocator)
	refs_init(&maker.refs, context.allocator)

	return maker
}

@(private = "file")
refs_init :: proc(refs: ^Frame_Refs, allocator: runtime.Allocator) {
	refs.fonts = make([dynamic]Font_Ref, allocator)
	refs.features = make([dynamic]string, allocator)
	refs.images = make([dynamic]string, allocator)
	refs.svgs = make([dynamic]Svg_Ref, allocator)
	refs.asset_nodes = make([dynamic]u32, allocator)
}

// frame_make_from makes doc's frame on this thread, which has a maker. What the frame names goes
// on allocator.
frame_make_from :: proc(doc: design.Document, allocator: runtime.Allocator) -> Made_Frame {
	maker := frame_maker
	frame_arrays_clear(&maker.frame)
	clear(&maker.refs.fonts)
	clear(&maker.refs.features)
	clear(&maker.refs.images)
	clear(&maker.refs.svgs)
	clear(&maker.refs.asset_nodes)

	context.allocator = runtime.heap_allocator()
	frame := &maker.frame
	frame_from_document(doc, frame)
	for &node, node_idx in frame.nodes {
		if node.image >= 0 || node.svg >= 0 {
			append(&maker.refs.asset_nodes, u32(node_idx))
		}
	}

	made: Made_Frame
	made.fonts_found = maker_layout(maker, &made, false)
	made.frame = frame_pack(frame)
	made.refs = refs_pack(&maker.refs, made.fonts_found, allocator)
	return made
}

// frame_make_again lays out a made frame on this thread, which has a maker, now that the main
// thread knows its fonts.
frame_make_again :: proc(made: ^Made_Frame) {
	maker := frame_maker
	context.allocator = runtime.heap_allocator()
	frame_arrays_clear(&maker.frame)
	frame_arrays_append(&maker.frame, &made.frame)
	frame_destroy(&made.frame)

	maker_layout(maker, made, true)
	made.frame = frame_pack(&maker.frame)
}

@(private = "file")
maker_layout :: proc(maker: ^Frame_Maker, made: ^Made_Frame, fonts_set: bool) -> bool {
	fonts_read_begin()
	defer fonts_read_end()

	if maker.fonts_gen != fonts_gen || len(maker.shaper.pool) > MAKER_POOL_MAX {
		clear(&maker.shaper.cache)
		clear(&maker.shaper.pool)
	} else if maker.fonts_arrived != fonts_arrived {
		shaper_forget_pending(&maker.shaper)
	}
	maker.fonts_gen = fonts_gen
	maker.fonts_arrived = fonts_arrived

	made.fonts_gen = fonts_gen
	made.fonts_arrived = fonts_arrived
	made.fonts_known = fonts_known
	made.laid_out = false
	made.tries += 1
	if !fonts_set && !fonts_find(maker) do return false

	maker.needs_main = false
	layout_frame(&maker.frame)
	made.laid_out = !maker.needs_main
	if !made.laid_out {
		frame_layout_clear(&maker.frame)
		// The next frame with these paragraphs has to ask for their fonts too.
		shaper_forget_pending(&maker.shaper)
	}

	return true
}

// fonts_find gives the maker's frame the ids of its fonts and features, if the main thread has
// them all.
@(private = "file")
fonts_find :: proc(maker: ^Frame_Maker) -> bool {
	font_ids := make([]u16, len(maker.refs.fonts), context.temp_allocator)
	for ref, i in maker.refs.fonts {
		buf: [256]u8
		key := font_key(buf[:], generic_family(ref.family), ref.weight, ref.italic)
		id := state.style_ids[key] or_return
		if !state.styles[id].primary do return false

		font_ids[i] = u16(id)
	}

	feature_ids := make([]u16, len(maker.refs.features), context.temp_allocator)
	for name, i in maker.refs.features {
		feature_ids[i] = state.shaper.feature_ids[name] or_return
	}

	fonts_set(&maker.frame, font_ids, feature_ids)
	return true
}

@(private = "file")
fonts_set :: proc(frame: ^Frame, font_ids, feature_ids: []u16) {
	for &text in frame.texts {
		text.font = font_ids[text.font]
		if text.features > 0 do text.features = feature_ids[text.features - 1]
	}

	for &span in frame.spans {
		span.font = font_ids[span.font]
		if span.features > 0 do span.features = feature_ids[span.features - 1]
	}
}

@(private = "file")
made_stands :: proc(made: ^Made_Frame) -> bool {
	if !made.laid_out || made.fonts_gen != fonts_gen do return false

	return !made.frame.text_pending || made.fonts_arrived == fonts_arrived
}

// made_wants_maker asks for the fonts a made frame lacks, and reports whether a maker can lay it
// out again with what the main thread knows now.
made_wants_maker :: proc(made: ^Made_Frame) -> bool {
	main_only()

	if made_stands(made) || made.frame.arena == nil || made.tries >= MADE_TRIES_MAX {
		return false
	}

	if !made.fonts_found {
		made_fonts_intern(made, &made.frame)
		return true
	}

	return made.fonts_known != fonts_known
}

@(private = "file")
made_fonts_intern :: proc(made: ^Made_Frame, frame: ^Frame) {
	context.allocator = runtime.default_allocator()

	font_ids := make([]u16, len(made.refs.fonts), context.temp_allocator)
	for ref, i in made.refs.fonts {
		font_ids[i] = u16(font_intern(ref.family, ref.weight, ref.italic))
	}

	feature_ids := make([]u16, len(made.refs.features), context.temp_allocator)
	for name, i in made.refs.features {
		feature_ids[i] = feature_intern(name)
	}

	fonts_set(frame, font_ids, feature_ids)
	made.fonts_found = true
}

// put_made puts a made frame on the canvas as root, like put_frame. One the maker couldn't lay
// out, or whose fonts changed since, is left dirty for layout_one.
put_made :: proc(made: ^Made_Frame, root: Frame_Root) -> int {
	main_only()

	context.allocator = runtime.default_allocator()

	// The layout of a text being typed in also places its caret, which only the main thread does.
	layout_stands := made_stands(made) && !state.text_edit.active
	frame := made.frame
	made.frame = {}
	refs := &made.refs

	if len(refs.images) > 0 || len(refs.svgs) > 0 {
		image_ids := make([]i32, len(refs.images), context.temp_allocator)
		for src, i in refs.images {
			image_ids[i] = i32(image_intern(src))
		}

		svg_ids := make([]i32, len(refs.svgs), context.temp_allocator)
		for svg, i in refs.svgs {
			svg_ids[i] = i32(svg_intern(svg.markup, svg.color))
		}
		mem.dynamic_arena_reset(&state.parse_arena)

		for node_idx in refs.asset_nodes {
			node := &frame.nodes[node_idx]
			if node.image >= 0 do node.image = image_ids[node.image]
			if node.svg >= 0 do node.svg = svg_ids[node.svg]
		}
		for &layer in frame.fills {
			if layer.image >= 0 do layer.image = image_ids[layer.image]
		}
	}

	if !made.fonts_found do made_fonts_intern(made, &frame)

	frame.dirty = !layout_stands
	if layout_stands do frame.gen = 1

	frame.garbage += int(frame.nodes[0].id.len)
	frame.nodes[0].id = str_put(&frame, root.id)
	frame.name = str_put(&frame, root.name)
	frame.x = root.x
	frame.y = root.y
	frame.version = root.version
	frame.lazy = root.lazy

	return install_frame(frame)
}

made_frame_destroy :: proc(made: ^Made_Frame) {
	if made.frame.arena != nil do frame_destroy(&made.frame)
	made.frame = {}
}

// --- What document.odin looks up: an id on the main thread, a place in the refs on a maker's.

@(private)
font_ref :: proc(family: string, weight: i32, italic: bool) -> u16 {
	if frame_maker == nil do return u16(font_intern(family, weight, italic))

	fonts := &frame_maker.refs.fonts
	for ref, i in fonts {
		if ref.weight == weight && ref.italic == italic && ref.family == family {
			return u16(i)
		}
	}

	append(fonts, Font_Ref{family, weight, italic})
	return u16(len(fonts) - 1)
}

// 0 is no features on both.
@(private)
feature_ref :: proc(text: string) -> u16 {
	if frame_maker == nil do return feature_intern(text)
	if text == "" do return 0

	features := &frame_maker.refs.features
	for name, i in features {
		if name == text do return u16(i + 1)
	}

	append(features, text)
	return u16(len(features))
}

@(private)
image_ref :: proc(src: string) -> i32 {
	if frame_maker == nil do return i32(image_intern(src))

	images := &frame_maker.refs.images
	for existing, i in images {
		if existing == src do return i32(i)
	}

	append(images, src)
	return i32(len(images) - 1)
}

@(private)
svg_ref :: proc(markup: string, color: Color) -> i32 {
	if frame_maker == nil do return i32(svg_intern(markup, color))

	svgs := &frame_maker.refs.svgs
	for existing, i in svgs {
		if existing.color == color && existing.markup == markup do return i32(i)
	}

	append(svgs, Svg_Ref{markup, color})
	return i32(len(svgs) - 1)
}

// --- Copies that outlive the maker's.

@(private = "file")
frame_arrays_init :: proc(frame: ^Frame, allocator: runtime.Allocator) {
	frame.nodes = make([dynamic]Node, allocator)
	frame.strings = make([dynamic]u8, allocator)
	frame.fills = make([dynamic]Fill_Layer, allocator)
	frame.shadows = make([dynamic]Shadow, allocator)
	frame.corners = make([dynamic]Corners, allocator)
	frame.percents = make([dynamic]Percents, allocator)
	frame.transforms = make([dynamic]Transform_Fn, allocator)
	frame.spans = make([dynamic]Span, allocator)
	frame.texts = make([dynamic]Text_Info, allocator)
	frame.grids = make([dynamic]Grid_Info, allocator)
	frame.effects = make([dynamic]Effect, allocator)
	frame.clip_points = make([dynamic][2]Len, allocator)
	frame.tracks = make([dynamic]Track, allocator)
	frame.glyphs = make([dynamic]Glyph, allocator)
	frame.lines = make([dynamic]Text_Line, allocator)
	frame.decorations = make([dynamic]Decoration_Rect, allocator)
	frame.warps = make([dynamic]Warp, allocator)
	frame.paint = make([dynamic]u32, allocator)
	frame.paint_pos = make([dynamic]u32, allocator)
	frame.grid = make([dynamic]f32, allocator)
}

@(private = "file")
frame_arrays_clear :: proc(frame: ^Frame) {
	clear(&frame.nodes)
	clear(&frame.strings)
	clear(&frame.fills)
	clear(&frame.shadows)
	clear(&frame.corners)
	clear(&frame.percents)
	clear(&frame.transforms)
	clear(&frame.spans)
	clear(&frame.texts)
	clear(&frame.grids)
	clear(&frame.effects)
	clear(&frame.clip_points)
	clear(&frame.tracks)
	frame_layout_clear(frame)
	frame.garbage = 0
	frame.has_video = false
}

@(private = "file")
frame_arrays_append :: proc(to, from: ^Frame) {
	append(&to.nodes, ..from.nodes[:])
	append(&to.strings, ..from.strings[:])
	append(&to.fills, ..from.fills[:])
	append(&to.shadows, ..from.shadows[:])
	append(&to.corners, ..from.corners[:])
	append(&to.percents, ..from.percents[:])
	append(&to.transforms, ..from.transforms[:])
	append(&to.spans, ..from.spans[:])
	append(&to.texts, ..from.texts[:])
	append(&to.grids, ..from.grids[:])
	append(&to.effects, ..from.effects[:])
	append(&to.clip_points, ..from.clip_points[:])
	append(&to.tracks, ..from.tracks[:])
	to.has_video = from.has_video
}

@(private = "file")
frame_layout_clear :: proc(frame: ^Frame) {
	clear(&frame.glyphs)
	clear(&frame.lines)
	clear(&frame.decorations)
	clear(&frame.warps)
	clear(&frame.paint)
	clear(&frame.paint_pos)
	clear(&frame.grid)
	frame.text_pending = false
}

@(private = "file")
frame_pack :: proc(from: ^Frame) -> Frame {
	needed :=
		size_of(virtual.Arena) +
		len(from.nodes) * size_of(Node) +
		len(from.strings) +
		MADE_STRING_SPARE +
		len(from.fills) * size_of(Fill_Layer) +
		len(from.shadows) * size_of(Shadow) +
		len(from.corners) * size_of(Corners) +
		len(from.percents) * size_of(Percents) +
		len(from.transforms) * size_of(Transform_Fn) +
		len(from.spans) * size_of(Span) +
		len(from.texts) * size_of(Text_Info) +
		len(from.grids) * size_of(Grid_Info) +
		len(from.effects) * size_of(Effect) +
		len(from.clip_points) * size_of([2]Len) +
		len(from.tracks) * size_of(Track) +
		len(from.glyphs) * size_of(Glyph) +
		len(from.lines) * size_of(Text_Line) +
		len(from.decorations) * size_of(Decoration_Rect) +
		len(from.warps) * size_of(Warp) +
		len(from.paint) * size_of(u32) +
		len(from.paint_pos) * size_of(u32) +
		len(from.grid) * size_of(f32) +
		4096 // alignment and the block's header
	arena := frame_arena(uint(needed))
	allocator := virtual.arena_allocator(arena)

	return Frame {
		arena = arena,
		nodes = array_pack(from.nodes[:], allocator),
		strings = array_pack(from.strings[:], allocator, MADE_STRING_SPARE),
		fills = array_pack(from.fills[:], allocator),
		shadows = array_pack(from.shadows[:], allocator),
		corners = array_pack(from.corners[:], allocator),
		percents = array_pack(from.percents[:], allocator),
		transforms = array_pack(from.transforms[:], allocator),
		spans = array_pack(from.spans[:], allocator),
		texts = array_pack(from.texts[:], allocator),
		grids = array_pack(from.grids[:], allocator),
		effects = array_pack(from.effects[:], allocator),
		clip_points = array_pack(from.clip_points[:], allocator),
		tracks = array_pack(from.tracks[:], allocator),
		glyphs = array_pack(from.glyphs[:], allocator),
		lines = array_pack(from.lines[:], allocator),
		decorations = array_pack(from.decorations[:], allocator),
		warps = array_pack(from.warps[:], allocator),
		paint = array_pack(from.paint[:], allocator),
		paint_pos = array_pack(from.paint_pos[:], allocator),
		grid = array_pack(from.grid[:], allocator),
		text_pending = from.text_pending,
		has_video = from.has_video,
		garbage = from.garbage,
		dirty = true,
	}
}

@(private = "file")
array_pack :: proc(from: []$T, allocator: runtime.Allocator, spare := 0) -> [dynamic]T {
	packed := make([dynamic]T, 0, len(from) + spare, allocator)
	append(&packed, ..from)
	return packed
}

@(private = "file")
refs_pack :: proc(
	from: ^Frame_Refs,
	fonts_found: bool,
	allocator: runtime.Allocator,
) -> Frame_Refs {
	refs: Frame_Refs
	refs_init(&refs, allocator)
	append(&refs.asset_nodes, ..from.asset_nodes[:])

	for src in from.images {
		append(&refs.images, strings.clone(src, allocator))
	}
	for svg in from.svgs {
		append(&refs.svgs, Svg_Ref{strings.clone(svg.markup, allocator), svg.color})
	}
	if fonts_found do return refs

	for font in from.fonts {
		append(
			&refs.fonts,
			Font_Ref{strings.clone(font.family, allocator), font.weight, font.italic},
		)
	}
	for name in from.features {
		append(&refs.features, strings.clone(name, allocator))
	}

	return refs
}

// --- What changed about the fonts. threads.odin says who may touch them.

// Goes up when any text may come out different, as when a font went away.
@(private)
fonts_gen: u64 = 1

// Goes up when a font arrived or failed, which only changes text that was waiting for one.
@(private)
fonts_arrived: u64

// Goes up with everything the main thread learns about fonts, as when one is first asked for.
@(private)
fonts_known: u64

@(private)
fonts_learn_begin :: proc(loc := #caller_location) {
	fonts_write_begin(loc)
	fonts_known += 1
}

// fonts_yield lets the main thread in between two paragraphs, so it never waits for a whole
// frame's layout.
@(private)
fonts_yield :: proc() {
	if frame_maker == nil || !fonts_are_wanted() do return

	fonts_read_end()
	fonts_read_begin()
	changed := frame_maker.fonts_gen != fonts_gen || frame_maker.fonts_arrived != fonts_arrived
	if changed do frame_maker.needs_main = true
}

// maker_stops reports that this is a maker's thread, which may not do what the caller is about to.
@(private)
maker_stops :: proc() -> bool {
	if frame_maker == nil do return false

	frame_maker.needs_main = true
	return true
}

@(private)
shaper_here :: #force_inline proc() -> ^Shaper {
	if frame_maker != nil do return &frame_maker.shaper
	return &state.shaper
}

@(private)
text_scratch_here :: #force_inline proc() -> ^Text_Scratch {
	if frame_maker != nil do return &frame_maker.text
	return &state.text
}
