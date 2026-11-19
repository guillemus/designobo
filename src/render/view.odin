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
	if len(head) < VIEW_HEAD do return false
	h: View_Header
	n: Node
	mem.copy(&h, raw_data(head), size_of(h))
	if h.magic != VIEW_MAGIC || h.nodes == 0 do return false
	mem.copy(&n, &head[size_of(h)], size_of(n))
	return put_stub(n, h.nodes > 1, root)
}

view_has_root :: proc(bytes: []u8) -> bool {
	if len(bytes) < VIEW_HEAD do return false
	n: Node
	mem.copy(&n, &bytes[size_of(View_Header)], size_of(n))
	return n.bounds.w > 0 && n.bounds.h > 0
}

view_set_root :: proc(bytes: []u8, ai: int) {
	if len(bytes) < VIEW_HEAD || ai < 0 || ai >= len(st.frames) do return
	h: View_Header
	n: Node
	mem.copy(&h, raw_data(bytes), size_of(h))
	if h.magic != VIEW_MAGIC || h.nodes == 0 do return
	mem.copy(&n, &bytes[size_of(h)], size_of(n))
	root := &st.frames[ai].nodes[0]
	n.box, n.bounds = root.box, root.bounds
	mem.copy(&bytes[size_of(h)], &n, size_of(n))
}

@(private = "file")
put_raw :: proc(out: ^[dynamic]u8, data: []$T) {
	append(out, ..mem.slice_to_bytes(data))
}

@(private = "file")
put_str :: proc(out: ^[dynamic]u8, s: string) {
	n := u32(len(s))
	append(out, ..mem.ptr_to_bytes(&n))
	append(out, s)
}

@(private = "file")
local :: proc(ids: ^[dynamic]i32, id: i32) -> i32 {
	if id < 0 do return -1
	for v, i in ids do if v == id do return i32(i)
	append(ids, id)
	return i32(len(ids) - 1)
}

frame_encode :: proc(ai: int, allocator := context.allocator) -> []u8 {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	fr := &st.frames[ai]
	ta := context.temp_allocator

	nodes := make([]Node, len(fr.nodes), ta)
	copy(nodes, fr.nodes[:])
	texts := make([]Text_Info, len(fr.texts), ta)
	copy(texts, fr.texts[:])
	spans := make([]Span, len(fr.spans), ta)
	copy(spans, fr.spans[:])

	fonts := make([dynamic]i32, ta)
	feats := make([dynamic]i32, ta)
	images := make([dynamic]i32, ta)
	svgs := make([dynamic]i32, ta)

	for &n in nodes {
		n.image = local(&images, n.image)
		n.svg = local(&svgs, n.svg)
	}
	for &t in texts {
		t.font = u16(local(&fonts, i32(t.font)))
		t.features = u16(local(&feats, i32(t.features)))
	}
	for &s in spans {
		s.font = u16(local(&fonts, i32(s.font)))
		s.features = u16(local(&feats, i32(s.features)))
	}

	feature_names := make([]string, len(st.shaper.feature_sets), ta)
	for name, id in st.shaper.feature_ids do feature_names[id] = name

	h := View_Header {
		magic      = VIEW_MAGIC,
		nodes      = u32(len(nodes)),
		strings    = u32(len(fr.strings)),
		gradients  = u32(len(fr.gradients)),
		shadows    = u32(len(fr.shadows)),
		transforms = u32(len(fr.transforms)),
		spans      = u32(len(spans)),
		tracks     = u32(len(fr.tracks)),
		texts      = u32(len(texts)),
		grids      = u32(len(fr.grids)),
		styles     = u32(len(fonts)),
		features   = u32(len(feats)),
		images     = u32(len(images)),
		svgs       = u32(len(svgs)),
	}

	out := make([dynamic]u8, 0, size_of(h) + len(nodes) * size_of(Node) + len(fr.strings) + 4096, allocator)
	append(&out, ..mem.ptr_to_bytes(&h))
	put_raw(&out, nodes)
	put_raw(&out, fr.strings[:])
	put_raw(&out, fr.gradients[:])
	put_raw(&out, fr.shadows[:])
	put_raw(&out, fr.transforms[:])
	put_raw(&out, spans)
	put_raw(&out, fr.tracks[:])
	put_raw(&out, texts)
	put_raw(&out, fr.grids[:])

	for id in fonts {
		s := &st.styles[id]
		w, italic := s.weight, u8(s.italic)
		append(&out, ..mem.ptr_to_bytes(&w))
		append(&out, italic)
		put_str(&out, s.family)
	}
	for id in feats do put_str(&out, feature_names[id])
	for id in images do put_str(&out, st.images[id].url)
	for id in svgs do put_str(&out, st.svgs[id].key)

	return out[:]
}

@(private = "file")
Reader :: struct {
	b:   []u8,
	at:  int,
	bad: bool,
}

@(private = "file")
take :: proc(r: ^Reader, n: int) -> []u8 {
	if r.bad || n < 0 || r.at + n > len(r.b) {
		r.bad = true
		return nil
	}
	out := r.b[r.at:][:n]
	r.at += n
	return out
}

@(private = "file")
take_into :: proc(r: ^Reader, dst: ^[dynamic]$T, n: u32) {
	bytes := take(r, int(n) * size_of(T))
	if r.bad do return
	resize(dst, int(n))
	if n > 0 do mem.copy(raw_data(dst^), raw_data(bytes), len(bytes))
}

@(private = "file")
take_u32 :: proc(r: ^Reader) -> u32 {
	v: u32
	if b := take(r, 4); !r.bad do mem.copy(&v, raw_data(b), 4)
	return v
}

@(private = "file")
take_str :: proc(r: ^Reader) -> string {
	return string(take(r, int(take_u32(r))))
}

frame_decode :: proc(bytes: []u8, root: Frame_Root) -> bool {
	r := Reader {
		b = bytes,
	}
	h: View_Header
	if hb := take(&r, size_of(h)); !r.bad do mem.copy(&h, raw_data(hb), size_of(h))
	if r.bad || h.magic != VIEW_MAGIC || h.nodes == 0 do return false

	t0 := host_now()
	defer mem.dynamic_arena_reset(&st.parse_arena)
	context.allocator = runtime.default_allocator()

	fr := frame_make()
	take_into(&r, &fr.nodes, h.nodes)
	take_into(&r, &fr.strings, h.strings)
	take_into(&r, &fr.gradients, h.gradients)
	take_into(&r, &fr.shadows, h.shadows)
	take_into(&r, &fr.transforms, h.transforms)
	take_into(&r, &fr.spans, h.spans)
	take_into(&r, &fr.tracks, h.tracks)
	take_into(&r, &fr.texts, h.texts)
	take_into(&r, &fr.grids, h.grids)

	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ta := context.temp_allocator
	fonts := make([]u16, h.styles, ta)
	feats := make([]u16, h.features, ta)
	images := make([]i32, h.images, ta)
	svgs := make([]i32, h.svgs, ta)

	for &id in fonts {
		w: i32
		if b := take(&r, 4); !r.bad do mem.copy(&w, raw_data(b), 4)
		italic := take(&r, 1)
		family := take_str(&r)
		if r.bad do break
		id = u16(font_intern(family, w, italic[0] != 0))
	}
	for &id in feats {
		s := take_str(&r)
		if r.bad do break
		id = feature_intern(s)
	}
	for &id in images {
		s := take_str(&r)
		if r.bad do break
		id = i32(image_intern(s))
	}
	for &id in svgs {
		key := take_str(&r)
		if r.bad || len(key) < 5 do break
		c := key[len(key) - 4:]
		id = i32(svg_intern(key[:len(key) - 5], Color{c[0], c[1], c[2], c[3]}))
	}

	ok := !r.bad && r.at == len(bytes)
	if ok {
		for &n in fr.nodes {
			ok &&= int(n.image) < len(images) && int(n.svg) < len(svgs)
			ok &&= int(n.text_ix) <= len(fr.texts) && int(n.grid_ix) <= len(fr.grids)
			if !ok do break
			if n.image >= 0 do n.image = images[n.image]
			if n.svg >= 0 do n.svg = svgs[n.svg]
		}
		for &t in fr.texts {
			ok &&= int(t.font) < len(fonts) && int(t.features) < len(feats)
			if !ok do break
			t.font, t.features = fonts[t.font], feats[t.features]
		}
		for &s in fr.spans {
			ok &&= int(s.font) < len(fonts) && int(s.features) < len(feats)
			if !ok do break
			s.font, s.features = fonts[s.font], feats[s.features]
		}
	}

	if !ok {
		frame_destroy(&fr)
		return false
	}

	old := fr.nodes[0].id
	fr.nodes[0].id = str_put(&fr, root.id)
	fr.name = str_put(&fr, root.name)
	fr.garbage = int(old.len)
	fr.x, fr.y = root.x, root.y
	fr.version = root.version

	install_frame(fr)
	st.stats.parse_ms = f32(host_now() - t0)
	return true
}
