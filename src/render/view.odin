package renderer

import "base:runtime"
import "core:mem"

VIEW_MAGIC :: u32(0x31574956)

VIEW_SIZES :: [?]int {
	size_of(Node),
	size_of(Span),
	size_of(Gradient),
	size_of(Shadow),
	size_of(Transform_Fn),
	size_of(Track),
	size_of(Text_Info),
	size_of(Grid_Info),
}

VIEW_VERSION :: i64(
	3 << 48 ~
	VIEW_SIZES[6] << 40 ~
	VIEW_SIZES[7] << 32 |
	VIEW_SIZES[0] << 36 |
	VIEW_SIZES[1] << 28 |
	VIEW_SIZES[2] << 20 |
	VIEW_SIZES[3] << 12 |
	VIEW_SIZES[4] << 6 |
	VIEW_SIZES[5],
)

@(private)
View_Header :: struct {
	magic:                              u32,
	nodes, strings, gradients, shadows: u32,
	transforms, spans, tracks:          u32,
	texts, grids:                       u32,
	styles, features, images, svgs:     u32,
}

VIEW_HEAD :: size_of(View_Header) + size_of(Node)

stub_from_view :: proc(head: []u8, root: Frame_Root) -> bool {
	if len(head) < VIEW_HEAD {
		return false
	}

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
	if len(bytes) < VIEW_HEAD {
		return false
	}

	root_node: Node
	mem.copy(&root_node, &bytes[size_of(View_Header)], size_of(root_node))

	return root_node.bounds.w > 0 && root_node.bounds.h > 0
}

view_set_root :: proc(bytes: []u8, frame_idx: int) {
	if len(bytes) < VIEW_HEAD || frame_idx < 0 || frame_idx >= len(state.frames) {
		return
	}

	header: View_Header
	mem.copy(&header, raw_data(bytes), size_of(header))
	if header.magic != VIEW_MAGIC || header.nodes == 0 {
		return
	}

	root_node: Node
	mem.copy(&root_node, &bytes[size_of(header)], size_of(root_node))

	live_root := &state.frames[frame_idx].nodes[0]
	root_node.box = live_root.box
	root_node.bounds = live_root.bounds
	mem.copy(&bytes[size_of(header)], &root_node, size_of(root_node))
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
	if id < 0 {
		return -1
	}

	for existing_id, i in ids {
		if existing_id == id {
			return i32(i)
		}
	}

	append(ids, id)

	return i32(len(ids) - 1)
}

frame_encode :: proc(frame_idx: int, allocator := context.allocator) -> []u8 {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	frame := &state.frames[frame_idx]
	temp_allocator := context.temp_allocator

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
		gradients  = u32(len(frame.gradients)),
		shadows    = u32(len(frame.shadows)),
		transforms = u32(len(frame.transforms)),
		spans      = u32(len(spans)),
		tracks     = u32(len(frame.tracks)),
		texts      = u32(len(texts)),
		grids      = u32(len(frame.grids)),
		styles     = u32(len(fonts)),
		features   = u32(len(features)),
		images     = u32(len(images)),
		svgs       = u32(len(svgs)),
	}

	initial_capacity := size_of(header) + len(nodes) * size_of(Node) + len(frame.strings) + 4096
	out := make([dynamic]u8, 0, initial_capacity, allocator)
	append(&out, ..mem.ptr_to_bytes(&header))
	put_raw(&out, nodes)
	put_raw(&out, frame.strings[:])
	put_raw(&out, frame.gradients[:])
	put_raw(&out, frame.shadows[:])
	put_raw(&out, frame.transforms[:])
	put_raw(&out, spans)
	put_raw(&out, frame.tracks[:])
	put_raw(&out, texts)
	put_raw(&out, frame.grids[:])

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
		put_str(&out, state.images[id].url)
	}

	for id in svgs {
		put_str(&out, state.svgs[id].key)
	}

	return out[:]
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
	if reader.bad {
		return
	}

	resize(dst, int(count))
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

frame_decode :: proc(bytes: []u8, root: Frame_Root) -> bool {
	reader := Reader {
		bytes = bytes,
	}

	header: View_Header
	if header_bytes := take(&reader, size_of(header)); !reader.bad {
		mem.copy(&header, raw_data(header_bytes), size_of(header))
	}

	if reader.bad || header.magic != VIEW_MAGIC || header.nodes == 0 {
		return false
	}

	start_time := host_now()
	defer mem.dynamic_arena_reset(&state.parse_arena)
	context.allocator = runtime.default_allocator()

	frame := frame_make()
	take_into(&reader, &frame.nodes, header.nodes)
	take_into(&reader, &frame.strings, header.strings)
	take_into(&reader, &frame.gradients, header.gradients)
	take_into(&reader, &frame.shadows, header.shadows)
	take_into(&reader, &frame.transforms, header.transforms)
	take_into(&reader, &frame.spans, header.spans)
	take_into(&reader, &frame.tracks, header.tracks)
	take_into(&reader, &frame.texts, header.texts)
	take_into(&reader, &frame.grids, header.grids)

	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	temp_allocator := context.temp_allocator
	fonts := make([]u16, header.styles, temp_allocator)
	features := make([]u16, header.features, temp_allocator)
	images := make([]i32, header.images, temp_allocator)
	svgs := make([]i32, header.svgs, temp_allocator)

	for &font_id in fonts {
		weight: i32
		if weight_bytes := take(&reader, 4); !reader.bad {
			mem.copy(&weight, raw_data(weight_bytes), 4)
		}

		italic := take(&reader, 1)
		family := take_str(&reader)
		if reader.bad {
			break
		}

		font_id = u16(font_intern(family, weight, italic[0] != 0))
	}

	for &feature_id in features {
		feature_name := take_str(&reader)
		if reader.bad {
			break
		}

		feature_id = feature_intern(feature_name)
	}

	for &image_id in images {
		url := take_str(&reader)
		if reader.bad {
			break
		}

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

	ok := !reader.bad && reader.at == len(bytes)
	if ok {
		for &node in frame.nodes {
			assets_in_range := int(node.image) < len(images) && int(node.svg) < len(svgs)
			ok &&= assets_in_range
			ok &&= int(node.text_index) <= len(frame.texts) && int(node.grid_index) <= len(frame.grids)
			if !ok {
				break
			}

			if node.image >= 0 {
				node.image = images[node.image]
			}

			if node.svg >= 0 {
				node.svg = svgs[node.svg]
			}
		}

		for &text in frame.texts {
			ok &&= int(text.font) < len(fonts) && int(text.features) < len(features)
			if !ok {
				break
			}

			text.font = fonts[text.font]
			text.features = features[text.features]
		}

		for &span in frame.spans {
			ok &&= int(span.font) < len(fonts) && int(span.features) < len(features)
			if !ok {
				break
			}

			span.font = fonts[span.font]
			span.features = features[span.features]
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

	install_frame(frame)
	state.stats.parse_ms = f32(host_now() - start_time)

	return true
}
