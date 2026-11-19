package renderer

import "base:runtime"
import "core:c"
import "core:slice"
import "core:strings"

// Fonts load like Chrome loads Google Fonts. A node or span asks for a style (family, weight,
// italic); the host answers with the family's @font-face match for it: WOFF2 slices, each a file
// with the unicode ranges it serves, plus the weight a variable file is set to. A slice is only
// downloaded when text needs a character in its ranges, and when the style's metrics need it
// (the slice with U+0020, CSS's "first available font").
//
//   Font_Style  what the scene asks for; its slices are faces, in the order CSS checks them
//   Font        a face: one file opened at one weight (glyphs, shaping and caches use these ids)
//   Font_File   one downloaded file, shared by the faces of every style it serves

Font_State :: enum u8 {
	Idle, // known, not asked for yet
	Loading,
	Ready,
	Failed, // the family does not exist or the fetch failed; text uses the default font instead
}

Font_Style :: struct {
	family:    string,
	weight:    i32,
	italic:    bool,
	state:     Font_State, // of the manifest match
	retrying:  bool,
	failed_at: f64,
	primary:   bool, // a node or span asks for it, so it needs its metrics face
	faces:     []u16, // in the order CSS checks them (last declared first)
	metrics:   int, // the face with U+0020, -1 without one
}

// One family file at one weight. Shaping and glyph caches refer to faces by index in st.fonts.
Font :: struct {
	file:         int,
	wght:         f32, // the variable 'wght' axis value, 0 = the file's default
	synth_italic: bool, // italic asked for but the file is upright: outlines are sheared
	state:        Font_State, // Ready once the file arrived and opened
	face:         FT_Face,
	hb:           Hb_Font, // font units: HarfBuzz's default scale is the em
	inv_upem:     f32, // em per font unit
	ascent:       f32, // em, hhea
	descent:      f32,
	line_gap:     f32,
	space_adv:    f32, // em; tabs and blanks without a glyph use it
	colr:         bool, // has COLR v1 color glyphs (colr.odin)
}

Font_File :: struct {
	state:     Font_State,
	retrying:  bool,
	failed_at: f64,
	data:      []byte, // sfnt bytes (WOFF2 is decoded on arrival)
	ranges:    []Cp_Range, // sorted; the characters this slice serves
}

Cp_Range :: struct {
	lo, hi: rune,
}

// Browsers draw the fonts a page falls back to for these CSS generic names; there is no system
// font here, so they map to Noto.
generic_family :: proc(family: string) -> string {
	// Runs for every text node a scene parses, so it compares without allocating a lowercase copy.
	generics := [?][2]string {
		{"sans-serif", "Noto Sans"},
		{"system-ui", "Noto Sans"},
		{"ui-sans-serif", "Noto Sans"},
		{"-apple-system", "Noto Sans"},
		{"blinkmacsystemfont", "Noto Sans"},
		{"cursive", "Noto Sans"},
		{"fantasy", "Noto Sans"},
		{"serif", "Noto Serif"},
		{"ui-serif", "Noto Serif"},
		{"monospace", "Noto Sans Mono"},
		{"ui-monospace", "Noto Sans Mono"},
	}

	for g in generics {
		if strings.equal_fold(family, g[0]) {
			return g[1]
		}
	}

	return family
}

DEFAULT_FAMILY :: "Noto Sans"

// A style text is set in: its metrics face is loaded with it.
font_intern :: proc(family: string, weight: i32, italic: bool) -> int {
	id := font_intern_lazy(family, weight, italic)
	s := &st.styles[id]

	if !s.primary {
		s.primary = true
		if s.state == .Ready && s.metrics >= 0 {
			face_request(s.metrics)
		}
	}

	if s.state == .Idle {
		style_request(id)
	}

	return id
}

// Interns a style without asking for it (state Idle until style_request): fallback families.
font_intern_lazy :: proc(family: string, weight: i32, italic := false) -> int {
	family := generic_family(family)

	buf: [256]u8
	b := strings.builder_from_bytes(buf[:])
	strings.write_string(&b, family)
	strings.write_byte(&b, '|')
	strings.write_int(&b, int(weight))
	strings.write_byte(&b, italic ? 'i' : 'n')
	key := strings.to_string(b)
	if id, ok := st.style_ids[key]; ok {
		return id
	}

	id := len(st.styles)
	append(
		&st.styles,
		Font_Style{family = strings.clone(family, st.alloc), weight = weight, italic = italic, metrics = -1},
	)
	st.style_ids[strings.clone(key, st.alloc)] = id
	return id
}

style_request :: proc(id: int) {
	s := &st.styles[id]
	s.state = .Loading
	host_font_load(i32(id), s.family, s.weight, b32(s.italic))
}

face_request :: proc(id: int) {
	f := &st.fonts[id]
	if f.state != .Idle {
		return
	}

	f.state = .Loading
	file := &st.files[f.file]

	switch file.state {
	case .Idle:
		file.state = .Loading
		host_font_file(i32(f.file))
	case .Ready:
		face_open(id)
		fonts_changed()
	case .Failed:
		f.state = .Failed
	case .Loading:
	}
}

// The host matched the style against its family's faces. `words` (u32): flags (bit 0 synthetic
// italic), the wght value (f32 bits, 0 = default), the slice count, then per slice its file id,
// range count and that many [lo, hi] pairs, in the order CSS checks them. nil: no such family,
// or the manifest could not be fetched.
on_font_style :: proc(id: int, words: []u32) {
	if id < 0 || id >= len(st.styles) {
		return
	}

	s := &st.styles[id]
	s.retrying = false
	was_failed := s.state == .Failed

	faces, ok := parse_style(words)
	if !ok {
		s.failed_at = host_now()
		s.state = .Failed
		fonts_changed()
		return
	}

	delete(s.faces)
	s.faces = faces
	s.metrics = -1

	for f in faces {
		if file_has(&st.files[st.fonts[f].file], ' ') {
			s.metrics = int(f)
			break
		}
	}

	s.state = .Ready
	if s.primary && s.metrics >= 0 {
		face_request(s.metrics)
	}

	if was_failed {
		font_invalidate()
	} else {
		fonts_changed()
	}
}

font_family_arrived :: proc(family: string) {
	for &s, i in st.styles {
		if s.state == .Failed && !s.retrying && strings.equal_fold(s.family, family) {
			s.retrying = true
			host_font_load(i32(i), s.family, s.weight, b32(s.italic))
		}
	}

	scene_changed()
}

@(private = "file")
parse_style :: proc(words: []u32) -> (faces: []u16, ok: bool) {
	if len(words) < 3 {
		return nil, false
	}

	synth := words[0] & 1 != 0
	wght := transmute(f32)words[1]
	n := int(words[2])
	out := make([dynamic]u16, 0, n)
	at := 3

	for _ in 0 ..< n {
		if at + 2 > len(words) {
			delete(out)
			return nil, false
		}

		file_id, count := int(words[at]), int(words[at + 1])
		at += 2
		if file_id < 0 || file_id > 1 << 20 || at + 2 * count > len(words) {
			delete(out)
			return nil, false
		}

		if file_id >= len(st.files) {
			resize(&st.files, file_id + 1)
		}

		file := &st.files[file_id]
		if file.ranges == nil {
			ranges := make([]Cp_Range, max(count, 1))
			ranges[0] = {0, 0x10FFFF}
			for i in 0 ..< count {
				ranges[i] = {rune(words[at + 2 * i]), rune(words[at + 2 * i + 1])}
			}
			slice.sort_by(ranges, proc(a, b: Cp_Range) -> bool {return a.lo < b.lo})
			file.ranges = ranges
		}

		at += 2 * count
		append(&out, u16(face_intern(file_id, wght, synth)))
	}

	return out[:], true
}

// One face per file, weight and slant, whichever styles share it.
@(private = "file")
face_intern :: proc(file: int, wght: f32, synth_italic: bool) -> int {
	for &f, i in st.fonts {
		if f.file == file && f.wght == wght && f.synth_italic == synth_italic {
			return i
		}
	}

	append(&st.fonts, Font{file = file, wght = wght, synth_italic = synth_italic, ascent = 0.9, descent = 0.25})
	id := len(st.fonts) - 1

	if st.files[file].state == .Ready {
		face_open(id)
	}

	return id
}

// The host has a file: `data` is sfnt bytes that stay valid while the renderer runs (embedded
// fonts), nil when it failed. Returns whether it opened.
on_font_file :: proc(id: int, data: [^]byte, size: int) -> bool {
	if id < 0 || id >= len(st.files) {
		return false
	}

	file := &st.files[id]
	retried := file.retrying
	file.retrying = false
	bytes := data[:size] if data != nil else nil

	ok := bytes != nil
	if ok {
		file.data = bytes
		file.state = .Ready

		for &f, i in st.fonts {
			if f.file == id && f.state == .Loading {
				ok = face_open(i) && ok
			}
		}
	} else {
		file.state = .Failed
		file.failed_at = host_now()

		for &f in st.fonts {
			if f.file == id && f.state == .Loading {
				f.state = .Failed
			}
		}
	}

	// A file that failed before may now change text that settled on other faces meanwhile.
	if retried && ok {
		font_invalidate()
	} else {
		fonts_changed()
	}

	return ok
}

@(private = "file")
face_open :: proc(id: int) -> bool {
	f := &st.fonts[id]
	data := st.files[f.file].data
	face: FT_Face

	if FT_New_Memory_Face(st.ft, raw_data(data), c.long(len(data)), 0, &face) != 0 || face.units_per_em == 0 {
		f.state = .Failed
		return false
	}

	blob := hb_blob_create(raw_data(data), c.uint(len(data)), HB_MEMORY_MODE_READONLY, nil, nil)
	hb_face := hb_face_create(blob, 0)
	hb := hb_font_create(hb_face)
	hb_face_destroy(hb_face)
	hb_blob_destroy(blob)
	if f.wght != 0 {
		face_set_weight(face, hb, f.wght)
	}

	f.face, f.hb = face, hb
	f.inv_upem = 1 / f32(face.units_per_em)

	// hhea, else OS/2 typo, else win metrics (FreeType's choice, the same as the browsers').
	f.ascent, f.descent = f32(face.ascender) * f.inv_upem, f32(-face.descender) * f.inv_upem
	f.line_gap = max(f32(i32(face.height) - i32(face.ascender) + i32(face.descender)) * f.inv_upem, 0)

	space: u32
	_ = hb_font_get_nominal_glyph(hb, ' ', &space)
	f.space_adv = f32(hb_font_get_glyph_h_advance(hb, space)) * f.inv_upem
	f.colr = font_has_colr(f)
	f.state = .Ready
	return true
}

// Sets a variable font's weight axis, as Chrome does with a face whose font-weight is a range:
// the other axes keep their defaults.
@(private = "file")
face_set_weight :: proc(face: FT_Face, hb: Hb_Font, wght: f32) {
	if face.face_flags & FT_FACE_FLAG_MULTIPLE_MASTERS == 0 {
		return
	}

	mm: ^FT_MM_Var
	if FT_Get_MM_Var(face, &mm) != 0 {
		return
	}

	defer FT_Done_MM_Var(st.ft, mm)

	coords: [16]c.long
	n := min(int(mm.num_axis), len(coords))
	found := false

	for i in 0 ..< n {
		axis := &mm.axis[i]
		coords[i] = axis.def
		if axis.tag == c.ulong(hb_tag("wght")) {
			coords[i] = clamp(c.long(wght * 65536), axis.minimum, axis.maximum)
			found = true
		}
	}

	if !found {
		return
	}

	_ = FT_Set_Var_Design_Coordinates(face, c.uint(n), raw_data(coords[:]))
	v := Hb_Variation{hb_tag("wght"), wght}
	hb_font_set_variations(hb, &v, 1)
}

// Whether the face serves `cp`: in its slice's ranges (CSS unicode-range) and in its cmap.
font_has :: proc(f: ^Font, cp: rune) -> bool {
	if !file_has(&st.files[f.file], cp) {
		return false
	}

	g: u32
	return bool(hb_font_get_nominal_glyph(f.hb, cp, &g))
}

file_has :: proc(file: ^Font_File, cp: rune) -> bool {
	r := file.ranges
	lo, hi := 0, len(r)

	for lo < hi {
		mid := (lo + hi) / 2
		if r[mid].hi < cp {
			lo = mid + 1
		} else {
			hi = mid
		}
	}

	return lo < len(r) && r[lo].lo <= cp
}

// A font arrived or failed: paragraphs that were waiting for one are shaped again. Paragraphs
// that settled do not change, since a grapheme only settles once every face before its choice
// is known.
fonts_changed :: proc() {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	st.loads += 1

	sh := &st.shaper
	stale := make([dynamic]u64, 0, 16, context.temp_allocator)

	for key, s in sh.cache {
		if s.pending {
			append(&stale, key)
		}
	}

	for key in stale {
		delete_key(&sh.cache, key)
	}

	for &fr in st.frames {
		if fr.text_pending {
			fr.dirty = true
		}
	}

	scene_changed()
}

// Everything shaped, measured or rasterised is stale.
font_invalidate :: proc() {
	shape_cache_clear()
	mark_all_dirty()
}

FONT_RETRY_MS :: 3000

// Asks the host again for styles and files that failed, e.g. after a network blip (at most every
// few seconds, so a family that does not exist is not requested on every edit). Text keeps using
// the default font meanwhile.
fonts_retry_failed :: proc() {
	now := host_now()

	for &s, i in st.styles {
		if s.state == .Failed && !s.retrying && now - s.failed_at > FONT_RETRY_MS {
			s.retrying = true
			host_font_load(i32(i), s.family, s.weight, b32(s.italic))
		}
	}

	for &file, i in st.files {
		if file.state == .Failed && !file.retrying && now - file.failed_at > FONT_RETRY_MS {
			file.retrying = true

			for &f in st.fonts {
				if f.file == i && f.state == .Failed {
					f.state = .Loading
				}
			}

			host_font_file(i32(i))
		}
	}
}

// The style text is laid out with: itself, or the default family at its weight when it (or its
// metrics face) failed.
font_primary :: proc(id: int) -> int {
	s := &st.styles[id]
	if s.state != .Failed && !(s.state == .Ready && (s.metrics < 0 || st.fonts[s.metrics].state == .Failed)) {
		return id
	}
	if s.family == DEFAULT_FAMILY {
		return id
	}
	return font_intern(DEFAULT_FAMILY, s.weight, s.italic)
}

// Whether the style's text is laid out for good: its metrics face arrived, or it failed and the
// default family stands in.
font_drawable :: proc(id: int) -> bool {
	s := &st.styles[font_primary(id)]

	switch s.state {
	case .Idle, .Loading:
		return false
	case .Failed:
		return true
	case .Ready:
	}

	return s.metrics < 0 || st.fonts[s.metrics].state != .Loading
}

// Ascent, descent and line gap in em of the style's metrics face.
font_metrics :: proc(id: int) -> (ascent, descent, line_gap: f32) {
	s := &st.styles[font_primary(id)]
	if s.state == .Ready && s.metrics >= 0 && st.fonts[s.metrics].state == .Ready {
		f := &st.fonts[s.metrics]
		return f.ascent, f.descent, f.line_gap
	}
	return 0.9, 0.25, 0
}
