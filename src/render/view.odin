package renderer

import "app:prof"
import "base:runtime"
import "core:mem"
import "core:mem/virtual"
import "core:slice"

VIEW_MAGIC :: u32(0x31574956)

VIEW_SIZES :: [?]int {
	size_of(Node),
	size_of(Span),
	size_of(Fill_Layer),
	size_of(Shadow),
	size_of(Transform_Fn),
	size_of(Track),
	size_of(Text_Info),
	size_of(Grid_Info),
}

VIEW_VERSION :: i64(
	ODIN_COMPILE_TIMESTAMP ~
	size_of(Glyph) << 52 ~
	size_of(Text_Line) << 56 ~
	size_of(Decoration_Rect) << 44 ~
	VIEW_SIZES[6] << 40 ~
	VIEW_SIZES[7] << 32 ~
	VIEW_SIZES[0] << 36 ~
	VIEW_SIZES[1] << 28 ~
	VIEW_SIZES[2] << 20 ~
	VIEW_SIZES[3] << 12 ~
	VIEW_SIZES[4] << 6 ~
	VIEW_SIZES[5],
)

View_Header :: struct {
	magic:                            u32,
	nodes, strings, fills, shadows:   u32,
	transforms, spans, tracks:        u32,
	texts, grids, effects:            u32,
	styles, features, images, svgs:   u32,
	laid_out:                         u32,
	glyphs, lines, decorations, grid: u32,
	paint, paint_pos, faces:          u32,
	warps:                            u32,
}

VIEW_HEAD :: size_of(View_Header) + size_of(Node)
VIEW_CARD :: VIEW_HEAD + size_of(Node)

stub_from_view :: proc(head: []u8, root: Frame_Root) -> bool {
	if len(head) < VIEW_HEAD do return false

	header: View_Header
	mem.copy(&header, raw_data(head), size_of(header))
	if header.magic != VIEW_MAGIC || header.nodes == 0 {
		return false
	}

	root_node: Node
	mem.copy(&root_node, &head[size_of(header)], size_of(root_node))
	has_children := header.nodes > 1

	return put_stub(root_node, has_children, root)
}

view_has_root :: proc(bytes: []u8) -> bool {
	if len(bytes) < VIEW_HEAD do return false

	root_node: Node
	mem.copy(&root_node, &bytes[size_of(View_Header)], size_of(root_node))

	return root_node.bounds.w > 0 && root_node.bounds.h > 0
}

@(private = "file")
put_raw :: proc(out: ^[dynamic]u8, data: []$T) {
	append(out, ..mem.slice_to_bytes(data))
}

@(private = "file")
put_str :: proc(out: ^[dynamic]u8, text: string) {
	text_len := u32(len(text))
	append(out, ..mem.ptr_to_bytes(&text_len))
	append(out, text)
}

@(private = "file")
local :: proc(ids: ^[dynamic]i32, id: i32) -> i32 {
	if id < 0 do return -1

	for existing_id, i in ids {
		if existing_id == id do return i32(i)
	}

	append(ids, id)

	return i32(len(ids) - 1)
}

// frame_encode saves the frame with its layout when the layout is settled: every font it asks for
// arrived and no text waits for one. laid_out says which.
frame_encode :: proc(
	frame_idx: int,
	allocator := context.allocator,
) -> (
	bytes: []u8,
	laid_out: bool,
) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	frame := &state.frames[frame_idx]
	temp_allocator := context.temp_allocator
	face_places := make([dynamic]Face_Place, temp_allocator)
	glyphs: []Glyph
	laid_out = frame_layout_state(frame) == .Settled
	if laid_out {
		glyphs = make([]Glyph, len(frame.glyphs), temp_allocator)
		copy(glyphs, frame.glyphs[:])
		faces := make([dynamic]i32, temp_allocator)
		for &glyph in glyphs {
			glyph.font = u16(local(&faces, i32(glyph.font)))
		}

		for face_id in faces {
			place, found := face_place(int(face_id))
			if !found {
				laid_out = false
				break
			}
			append(&face_places, place)
		}
	}

	if !laid_out {
		glyphs = nil
		clear(&face_places)
	}

	nodes := make([]Node, len(frame.nodes), temp_allocator)
	copy(nodes, frame.nodes[:])
	texts := make([]Text_Info, len(frame.texts), temp_allocator)
	copy(texts, frame.texts[:])
	spans := make([]Span, len(frame.spans), temp_allocator)
	copy(spans, frame.spans[:])

	fonts := make([dynamic]i32, temp_allocator)
	features := make([dynamic]i32, temp_allocator)
	images := make([dynamic]i32, temp_allocator)
	svgs := make([dynamic]i32, temp_allocator)

	for &node in nodes {
		node.image = local(&images, node.image)
		node.svg = local(&svgs, node.svg)
	}

	fills := slice.clone(frame.fills[:], temp_allocator)
	for &layer in fills {
		layer.image = local(&images, layer.image)
	}

	for &text in texts {
		text.font = u16(local(&fonts, i32(text.font)))
		text.features = u16(local(&features, i32(text.features)))
	}

	for &span in spans {
		span.font = u16(local(&fonts, i32(span.font)))
		span.features = u16(local(&features, i32(span.features)))
	}

	feature_names := make([]string, len(state.shaper.feature_sets), temp_allocator)
	for name, id in state.shaper.feature_ids {
		feature_names[id] = name
	}

	header := View_Header {
		magic      = VIEW_MAGIC,
		nodes      = u32(len(nodes)),
		strings    = u32(len(frame.strings)),
		fills      = u32(len(frame.fills)),
		shadows    = u32(len(frame.shadows)),
		transforms = u32(len(frame.transforms)),
		spans      = u32(len(spans)),
		tracks     = u32(len(frame.tracks)),
		texts      = u32(len(texts)),
		grids      = u32(len(frame.grids)),
		effects    = u32(len(frame.effects)),
		styles     = u32(len(fonts)),
		features   = u32(len(features)),
		images     = u32(len(images)),
		svgs       = u32(len(svgs)),
	}

	if laid_out {
		header.laid_out = 1
		header.glyphs = u32(len(glyphs))
		header.lines = u32(len(frame.lines))
		header.decorations = u32(len(frame.decorations))
		header.grid = u32(len(frame.grid))
		header.paint = u32(len(frame.paint))
		header.paint_pos = u32(len(frame.paint_pos))
		header.warps = u32(len(frame.warps))
		header.faces = u32(len(face_places))
	}

	initial_capacity := size_of(header) + len(nodes) * size_of(Node) + len(frame.strings) + 4096
	out := make([dynamic]u8, 0, initial_capacity, allocator)
	append(&out, ..mem.ptr_to_bytes(&header))
	put_raw(&out, nodes)
	put_raw(&out, frame.strings[:])
	put_raw(&out, fills[:])
	put_raw(&out, frame.shadows[:])
	put_raw(&out, frame.transforms[:])
	put_raw(&out, spans)
	put_raw(&out, frame.tracks[:])
	put_raw(&out, texts)
	put_raw(&out, frame.grids[:])
	put_raw(&out, frame.effects[:])
	if laid_out {
		put_raw(&out, glyphs)
		put_raw(&out, frame.lines[:])
		put_raw(&out, frame.decorations[:])
		put_raw(&out, frame.grid[:])
		put_raw(&out, frame.paint[:])
		put_raw(&out, frame.paint_pos[:])
		put_raw(&out, frame.warps[:])
	}

	for id in fonts {
		style := &state.styles[id]
		weight := style.weight
		italic := u8(style.italic)
		append(&out, ..mem.ptr_to_bytes(&weight))
		append(&out, italic)
		put_str(&out, style.family)
	}

	for id in features {
		put_str(&out, feature_names[id])
	}

	for id in images {
		put_str(&out, state.images.list[id].src)
	}

	for id in svgs {
		put_str(&out, state.svgs[id].key)
	}

	for place in face_places {
		style := &state.styles[place.style]
		weight := style.weight
		italic := u8(style.italic)
		position := place.position
		append(&out, ..mem.ptr_to_bytes(&weight))
		append(&out, italic)
		put_str(&out, style.family)
		append(&out, ..mem.ptr_to_bytes(&position))
	}

	return out[:], laid_out
}

@(private = "file")
Face_Place :: struct {
	style:    int,
	position: u32,
}

// Where a face sits among the faces of a style that has it, which a later session can find again.
@(private = "file")
face_place :: proc(face_id: int) -> (Face_Place, bool) {
	if face_id < 0 || face_id >= len(state.fonts) || state.fonts[face_id].state != .Ready {
		return {}, false
	}

	for &style, style_id in state.styles {
		if style.state != .Ready do continue

		for style_face, position in style.faces {
			if int(style_face) == face_id {
				return {style_id, u32(position)}, true
			}
		}
	}

	return {}, false
}

Layout_State :: enum u8 {
	Settled,
	Waiting, // text waits for a font
	Unsure, // a font the frame asks for failed: its fallback may only stand in for it this session
}

layout_state :: proc(slot: int) -> Layout_State {
	if slot < 0 || slot >= len(state.frames) {
		return .Unsure
	}

	return frame_layout_state(&state.frames[slot])
}

@(private = "file")
frame_layout_state :: proc(frame: ^Frame) -> Layout_State {
	if frame.stub do return .Unsure

	style_states: bit_set[Font_State]
	for text in frame.texts {
		style_states += {state.styles[text.font].state}
	}

	for span in frame.spans {
		style_states += {state.styles[span.font].state}
	}

	if .Failed in style_states do return .Unsure

	waiting := frame.dirty || frame.text_pending || frame.gen == 0
	if waiting || style_states - {.Ready} != {} {
		return .Waiting
	}

	return .Settled
}

@(private = "file")
Reader :: struct {
	bytes: []u8,
	at:    int,
	bad:   bool,
}

@(private = "file")
take :: proc(reader: ^Reader, count: int) -> []u8 {
	if reader.bad || count < 0 || reader.at + count > len(reader.bytes) {
		reader.bad = true
		return nil
	}

	out := reader.bytes[reader.at:][:count]
	reader.at += count

	return out
}

@(private = "file")
take_into :: proc(reader: ^Reader, dst: ^[dynamic]$T, count: u32) {
	bytes := take(reader, int(count) * size_of(T))
	if reader.bad do return

	non_zero_resize(dst, int(count))
	if count > 0 {
		mem.copy(raw_data(dst^), raw_data(bytes), len(bytes))
	}
}

@(private = "file")
take_u32 :: proc(reader: ^Reader) -> u32 {
	value: u32
	if bytes := take(reader, 4); !reader.bad {
		mem.copy(&value, raw_data(bytes), 4)
	}

	return value
}

@(private = "file")
take_str :: proc(reader: ^Reader) -> string {
	text_len := int(take_u32(reader))
	return string(take(reader, text_len))
}

@(private = "file")
VIEW_STRING_SPARE :: 1024

View_Decode :: struct {
	frame:  Frame,
	header: View_Header,
	at:     int,
	ok:     bool,
}

@(private = "file")
view_arrays_bytes :: proc(header: View_Header) -> u64 {
	return(
		u64(header.nodes) * size_of(Node) +
		u64(header.strings) +
		u64(header.fills) * size_of(Fill_Layer) +
		u64(header.shadows) * size_of(Shadow) +
		u64(header.transforms) * size_of(Transform_Fn) +
		u64(header.spans) * size_of(Span) +
		u64(header.tracks) * size_of(Track) +
		u64(header.texts) * size_of(Text_Info) +
		u64(header.grids) * size_of(Grid_Info) +
		u64(header.effects) * size_of(Effect) +
		u64(header.glyphs) * size_of(Glyph) +
		u64(header.lines) * size_of(Text_Line) +
		u64(header.decorations) * size_of(Decoration_Rect) +
		u64(header.grid) * size_of(f32) +
		u64(header.paint) * size_of(u32) +
		u64(header.paint_pos) * size_of(u32) +
		u64(header.warps) * size_of(Warp) \
	)
}

@(private = "file")
view_arrays_fit :: proc(header: View_Header, available: int) -> bool {
	if available < 0 do return false

	return view_arrays_bytes(header) <= u64(available)
}

@(private = "file")
view_frame_make :: proc(header: View_Header) -> Frame {
	needed := view_arrays_bytes(header) + VIEW_STRING_SPARE + size_of(virtual.Arena) + 4096
	block: uint = FRAME_BLOCK
	if needed > u64(block) do block = uint(needed)

	arena := frame_arena(block)
	allocator := virtual.arena_allocator(arena)

	return Frame {
		arena = arena,
		nodes = non_zero_make([dynamic]Node, 0, int(header.nodes), allocator),
		strings = non_zero_make(
			[dynamic]u8,
			0,
			int(header.strings) + VIEW_STRING_SPARE,
			allocator,
		),
		fills = non_zero_make([dynamic]Fill_Layer, 0, int(header.fills), allocator),
		shadows = non_zero_make([dynamic]Shadow, 0, int(header.shadows), allocator),
		transforms = non_zero_make([dynamic]Transform_Fn, 0, int(header.transforms), allocator),
		spans = non_zero_make([dynamic]Span, 0, int(header.spans), allocator),
		texts = non_zero_make([dynamic]Text_Info, 0, int(header.texts), allocator),
		grids = non_zero_make([dynamic]Grid_Info, 0, int(header.grids), allocator),
		effects = non_zero_make([dynamic]Effect, 0, int(header.effects), allocator),
		glyphs = non_zero_make([dynamic]Glyph, 0, int(header.glyphs), allocator),
		lines = non_zero_make([dynamic]Text_Line, 0, int(header.lines), allocator),
		decorations = non_zero_make(
			[dynamic]Decoration_Rect,
			0,
			int(header.decorations),
			allocator,
		),
		warps = non_zero_make([dynamic]Warp, 0, int(header.warps), allocator),
		paint = non_zero_make([dynamic]u32, 0, int(header.paint), allocator),
		paint_pos = non_zero_make([dynamic]u32, 0, int(header.paint_pos), allocator),
		tracks = non_zero_make([dynamic]Track, 0, int(header.tracks), allocator),
		grid = non_zero_make([dynamic]f32, 0, int(header.grid), allocator),
		dirty = true,
	}
}

view_decode_prepare :: proc(bytes: []u8) -> View_Decode {
	reader := Reader {
		bytes = bytes,
	}

	header: View_Header
	if header_bytes := take(&reader, size_of(header)); !reader.bad {
		mem.copy(&header, raw_data(header_bytes), size_of(header))
	}

	if reader.bad || header.magic != VIEW_MAGIC || header.nodes == 0 {
		return {}
	}
	if !view_arrays_fit(header, len(bytes) - reader.at) {
		return {}
	}

	frame := view_frame_make(header)
	{
		prof.zone("view copy")
		take_into(&reader, &frame.nodes, header.nodes)
		take_into(&reader, &frame.strings, header.strings)
		take_into(&reader, &frame.fills, header.fills)
		take_into(&reader, &frame.shadows, header.shadows)
		take_into(&reader, &frame.transforms, header.transforms)
		take_into(&reader, &frame.spans, header.spans)
		take_into(&reader, &frame.tracks, header.tracks)
		take_into(&reader, &frame.texts, header.texts)
		take_into(&reader, &frame.grids, header.grids)
		take_into(&reader, &frame.effects, header.effects)
		take_into(&reader, &frame.glyphs, header.glyphs)
		take_into(&reader, &frame.lines, header.lines)
		take_into(&reader, &frame.decorations, header.decorations)
		take_into(&reader, &frame.grid, header.grid)
		take_into(&reader, &frame.paint, header.paint)
		take_into(&reader, &frame.paint_pos, header.paint_pos)
		take_into(&reader, &frame.warps, header.warps)
	}

	if spare := cap(frame.strings) - len(frame.strings); spare > 0 {
		mem.zero_slice(raw_data(frame.strings)[len(frame.strings):][:spare])
	}

	return View_Decode{frame = frame, header = header, at = reader.at, ok = !reader.bad}
}

view_decode_free :: proc(decoded: ^View_Decode) {
	if decoded.frame.arena == nil do return

	frame_destroy(&decoded.frame)
	decoded.frame = {}
	decoded.ok = false
}

view_decode_finish :: proc(
	decoded: ^View_Decode,
	bytes: []u8,
	root: Frame_Root,
	started_at: f64,
) -> bool {
	if !decoded.ok || decoded.frame.arena == nil {
		view_decode_free(decoded)
		return false
	}

	frame := decoded.frame
	header := decoded.header
	reader := Reader {
		bytes = bytes,
		at    = decoded.at,
	}
	decoded.frame = {}
	decoded.ok = false

	defer mem.dynamic_arena_reset(&state.parse_arena)
	context.allocator = runtime.default_allocator()

	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	temp_allocator := context.temp_allocator
	fonts := make([]u16, header.styles, temp_allocator)
	features := make([]u16, header.features, temp_allocator)
	images := make([]i32, header.images, temp_allocator)
	svgs := make([]i32, header.svgs, temp_allocator)
	faces := make([]u16, header.faces, temp_allocator)

	for &font_id in fonts {
		weight: i32
		if weight_bytes := take(&reader, 4); !reader.bad {
			mem.copy(&weight, raw_data(weight_bytes), 4)
		}

		italic := take(&reader, 1)
		family := take_str(&reader)
		if reader.bad do break

		font_id = u16(font_intern(family, weight, italic[0] != 0))
	}

	for &feature_id in features {
		feature_name := take_str(&reader)
		if reader.bad do break

		feature_id = feature_intern(feature_name)
	}

	for &image_id in images {
		url := take_str(&reader)
		if reader.bad do break

		image_id = i32(image_intern(url))
	}

	for &svg_id in svgs {
		key := take_str(&reader)
		if reader.bad || len(key) < SVG_KEY_TAIL {
			break
		}

		color_bytes := key[len(key) - 4:]
		color := Color{color_bytes[0], color_bytes[1], color_bytes[2], color_bytes[3]}
		markup := key[:len(key) - SVG_KEY_TAIL]
		svg_id = i32(svg_intern(markup, color))
	}

	faces_found := true
	for &face_id in faces {
		weight: i32
		if weight_bytes := take(&reader, 4); !reader.bad {
			mem.copy(&weight, raw_data(weight_bytes), 4)
		}

		italic := take(&reader, 1)
		family := take_str(&reader)
		position := take_u32(&reader)
		if reader.bad do break

		style_id := font_intern_lazy(family, weight, italic[0] != 0)
		style := &state.styles[style_id]
		if style.state != .Ready || int(position) >= len(style.faces) {
			faces_found = false
			continue
		}

		face_id = style.faces[position]
		faces_found &&= state.fonts[face_id].state == .Ready
	}

	ok := !reader.bad && reader.at == len(bytes)
	if ok {
		for &node in frame.nodes {
			assets_in_range := int(node.image) < len(images) && int(node.svg) < len(svgs)
			ok &&= assets_in_range
			ok &&=
				int(node.text_index) <= len(frame.texts) &&
				int(node.grid_index) <= len(frame.grids)
			if !ok do break

			if node.image >= 0 {
				node.image = images[node.image]
			}

			if node.svg >= 0 {
				node.svg = svgs[node.svg]
			}
		}

		for &layer in frame.fills {
			ok &&= int(layer.image) < len(images)
			if !ok do break

			if layer.image >= 0 {
				layer.image = images[layer.image]
			}
		}

		for &text in frame.texts {
			ok &&= int(text.font) < len(fonts) && int(text.features) < len(features)
			if !ok do break

			text.font = fonts[text.font]
			text.features = features[text.features]
		}

		for &span in frame.spans {
			ok &&= int(span.font) < len(fonts) && int(span.features) < len(features)
			if !ok do break

			span.font = fonts[span.font]
			span.features = features[span.features]
		}

		for &glyph in frame.glyphs {
			if !faces_found do break

			ok &&= int(glyph.font) < len(faces)
			if !ok do break

			glyph.font = faces[glyph.font]
		}
	}

	if ok && header.laid_out != 0 && faces_found && layout_in_range(&frame) {
		frame.dirty = false
		frame.gen = 1
	} else {
		clear(&frame.glyphs)
		clear(&frame.lines)
		clear(&frame.decorations)
		clear(&frame.grid)
		clear(&frame.paint)
		clear(&frame.paint_pos)
		clear(&frame.warps)
		for &node in frame.nodes {
			node.warp_index = 0
			node.projection_index = 0
		}
		for &text in frame.texts {
			text.glyph_first = 0
			text.glyph_count = 0
			text.line_first = 0
			text.line_count = 0
			text.decoration_first = 0
			text.decoration_count = 0
		}

		for &grid in frame.grids {
			grid.grid_first = 0
			grid.grid_columns = 0
			grid.grid_rows = 0
		}
	}

	if !ok {
		frame_destroy(&frame)
		return false
	}

	old_root_id := frame.nodes[0].id
	frame.nodes[0].id = str_put(&frame, root.id)
	frame.name = str_put(&frame, root.name)
	frame.garbage = int(old_root_id.len)
	frame.x = root.x
	frame.y = root.y
	frame.version = root.version
	frame.lazy = root.lazy

	{
		prof.zone("view install frame")
		install_frame(frame)
	}
	state.stats.parse_ms = f32(host_now() - started_at)

	return true
}

frame_decode :: proc(bytes: []u8, root: Frame_Root) -> bool {
	started_at := host_now()
	decoded := view_decode_prepare(bytes)
	defer view_decode_free(&decoded)
	return view_decode_finish(&decoded, bytes, root, started_at)
}

@(private = "file")
layout_in_range :: proc(frame: ^Frame) -> bool {
	for text in frame.texts {
		glyphs_fit := int(text.glyph_first) + int(text.glyph_count) <= len(frame.glyphs)
		lines_fit := int(text.line_first) + int(text.line_count) <= len(frame.lines)
		decorations_fit :=
			int(text.decoration_first) + int(text.decoration_count) <= len(frame.decorations)
		if !glyphs_fit || !lines_fit || !decorations_fit {
			return false
		}
	}

	for grid in frame.grids {
		if int(grid.grid_first) + int(grid.grid_columns) + int(grid.grid_rows) > len(frame.grid) {
			return false
		}
	}

	for node_idx in frame.paint {
		if int(node_idx) >= len(frame.nodes) {
			return false
		}
	}

	for &node in frame.nodes {
		if int(node.warp_index) > len(frame.warps) ||
		   int(node.projection_index) > len(frame.warps) {
			return false
		}
	}

	for &line in frame.lines {
		if int(line.glyph_first) + int(line.glyph_count) > len(frame.glyphs) {
			return false
		}
	}

	return true
}
