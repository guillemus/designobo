package renderer

import "core:c"
import "core:slice"
import "core:strings"
import ft "libs:dui/libs/freetype"
import hb "libs:dui/libs/harfbuzz"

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

// One family file at one weight. Shaping and glyph caches refer to faces by index in state.fonts.
Font :: struct {
	file:          int,
	wght:          f32, // the variable 'wght' axis value, 0 = the file's default
	synth_italic:  bool, // italic asked for but the file is upright: outlines are sheared
	state:         Font_State, // Ready once the file arrived and opened
	face:          ft.FT_Face,
	harfbuzz_font: hb.Hb_Font, // font units: HarfBuzz's default scale is the em
	em_per_unit:   f32, // em per font unit
	ascent:        f32, // em, hhea
	descent:       f32,
	line_gap:      f32,
	space_advance: f32, // em; tabs and blanks without a glyph use it
	x_height:      f32, // em, the top of the 'x' glyph
	cap_height:    f32, // em, the top of the 'H' glyph
	colr:          bool, // has COLR v1 color glyphs (colr.odin)
}

Font_File :: struct {
	state:     Font_State,
	retrying:  bool,
	failed_at: f64,
	data:      []byte, // sfnt bytes (WOFF2 is decoded on arrival)
	ranges:    []Codepoint_Range, // sorted; the characters this slice serves
}

Codepoint_Range :: struct {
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

	for generic in generics {
		generic_name := generic[0]
		noto_family := generic[1]
		if strings.equal_fold(family, generic_name) do return noto_family
	}

	return family
}

DEFAULT_FAMILY :: "Noto Sans"

DEFAULT_ASCENT :: 0.9
DEFAULT_DESCENT :: 0.25
DEFAULT_X_HEIGHT :: 0.5
DEFAULT_CAP_HEIGHT :: 0.7

@(private = "file")
MAX_FONT_FILE_ID :: 1 << 20

// A style text is set in: its metrics face is loaded with it.
font_intern :: proc(family: string, weight: i32, italic: bool) -> int {
	id := font_intern_lazy(family, weight, italic)
	style := &state.styles[id]

	if !style.primary {
		if maker_stops() do return id

		fonts_learn_begin()
		defer fonts_write_end()

		style.primary = true
		if style.state == .Ready && style.metrics >= 0 {
			face_request(style.metrics)
		}
	}

	if style.state == .Idle do style_request(id)

	return id
}

// Interns a style without asking for it (state Idle until style_request): fallback families.
font_intern_lazy :: proc(family: string, weight: i32, italic := false) -> int {
	fonts_read()

	family := generic_family(family)

	buf: [256]u8
	key := font_key(buf[:], family, weight, italic)
	if id, ok := state.style_ids[key]; ok {
		return id
	}

	if maker_stops() do return 0

	fonts_learn_begin()
	defer fonts_write_end()

	id := len(state.styles)
	new_style := Font_Style {
		family  = strings.clone(family, state.allocator),
		weight  = weight,
		italic  = italic,
		metrics = -1,
	}
	append(&state.styles, new_style)
	state.style_ids[strings.clone(key, state.allocator)] = id

	return id
}

// font_key is what style_ids knows a style by, written in buf.
font_key :: proc(buf: []u8, family: string, weight: i32, italic: bool) -> string {
	slant: u8 = 'n'
	if italic do slant = 'i'

	key_builder := strings.builder_from_bytes(buf)
	strings.write_string(&key_builder, family)
	strings.write_byte(&key_builder, '|')
	strings.write_int(&key_builder, int(weight))
	strings.write_byte(&key_builder, slant)
	return strings.to_string(key_builder)
}

style_request :: proc(id: int) {
	if maker_stops() do return

	fonts_learn_begin()
	defer fonts_write_end()

	style := &state.styles[id]
	style.state = .Loading
	host_font_load(i32(id), style.family, style.weight, b32(style.italic))
}

face_request :: proc(id: int) {
	font := &state.fonts[id]
	if font.state != .Idle || maker_stops() do return

	fonts_learn_begin()
	defer fonts_write_end()

	font.state = .Loading
	file := &state.files[font.file]

	switch file.state {
	case .Idle:
		file.state = .Loading
		host_font_file(i32(font.file))
	case .Ready:
		face_open(id)
		fonts_changed()
	case .Failed:
		font.state = .Failed
	case .Loading:
	}
}

// The host matched the style against its family's faces. `words` (u32): flags (bit 0 synthetic
// italic), the wght value (f32 bits, 0 = default), the slice count, then per slice its file id,
// range count and that many [lo, hi] pairs, in the order CSS checks them. nil: no such family,
// or the manifest could not be fetched.
on_font_style :: proc(id: int, words: []u32) {
	fonts_learn_begin()
	defer fonts_write_end()

	if id < 0 || id >= len(state.styles) {
		return
	}

	style := &state.styles[id]
	style.retrying = false
	was_failed := style.state == .Failed

	faces, ok := parse_style(words)
	if !ok {
		style.failed_at = host_now()
		style.state = .Failed
		fonts_changed()
		return
	}

	delete(style.faces)
	style.faces = faces
	style.metrics = -1

	for face_id in faces {
		face_file := &state.files[state.fonts[face_id].file]
		if file_has(face_file, ' ') {
			style.metrics = int(face_id)
			break
		}
	}

	style.state = .Ready
	if style.primary && style.metrics >= 0 {
		face_request(style.metrics)
	}

	if was_failed {
		font_invalidate()
	} else {
		fonts_changed()
	}
}

// The host is fetching the style's family: text waits for it, as for a face still loading.
font_loading :: proc(id: int) {
	fonts_learn_begin()
	defer fonts_write_end()

	state.styles[id].state = .Loading
}

font_family_arrived :: proc(family: string) {
	fonts_learn_begin()
	defer fonts_write_end()

	for &style, style_idx in state.styles {
		waiting := style.state == .Loading || (style.state == .Failed && !style.retrying)
		if waiting && strings.equal_fold(style.family, family) {
			style.retrying = true
			host_font_load(i32(style_idx), style.family, style.weight, b32(style.italic))
		}
	}

	scene_changed()
}

// A fetch of the family failed: its waiting styles fail, and text draws without them until
// fonts_retry_failed asks again.
font_family_failed :: proc(family: string) {
	fonts_learn_begin()
	defer fonts_write_end()

	for &style in state.styles {
		if style.state == .Loading && strings.equal_fold(style.family, family) {
			style.state = .Failed
			style.retrying = false
			style.failed_at = host_now()
		}
	}

	fonts_changed()
}

font_family_gone :: proc(family: string) {
	fonts_learn_begin()
	defer fonts_write_end()

	for &style, style_idx in state.styles {
		if strings.equal_fold(style.family, family) {
			style.state = .Failed
			style.retrying = true
			style.failed_at = host_now()
			host_font_load(i32(style_idx), style.family, style.weight, b32(style.italic))
		}
	}

	font_invalidate()
	scene_changed()
}

@(private = "file")
parse_style :: proc(words: []u32) -> (faces: []u16, ok: bool) {
	if len(words) < 3 do return nil, false

	synth_italic := words[0] & 1 != 0
	wght := transmute(f32)words[1]
	slice_count := int(words[2])
	face_ids := make([dynamic]u16, 0, slice_count)
	word_idx := 3

	for _ in 0 ..< slice_count {
		if word_idx + 2 > len(words) {
			delete(face_ids)
			return nil, false
		}

		file_id := int(words[word_idx])
		range_count := int(words[word_idx + 1])
		word_idx += 2

		file_id_valid := file_id >= 0 && file_id <= MAX_FONT_FILE_ID
		ranges_fit := word_idx + 2 * range_count <= len(words)
		if !file_id_valid || !ranges_fit {
			delete(face_ids)
			return nil, false
		}

		if file_id >= len(state.files) {
			resize(&state.files, file_id + 1)
		}

		file := &state.files[file_id]
		if file.ranges == nil {
			ranges := make([]Codepoint_Range, max(range_count, 1))
			ranges[0] = {0, 0x10FFFF}
			for i in 0 ..< range_count {
				ranges[i] = {rune(words[word_idx + 2 * i]), rune(words[word_idx + 2 * i + 1])}
			}

			slice.sort_by(ranges, proc(a, b: Codepoint_Range) -> bool {
				return a.lo < b.lo
			})
			file.ranges = ranges
		}

		word_idx += 2 * range_count
		face_id := face_intern(file_id, wght, synth_italic)
		append(&face_ids, u16(face_id))
	}

	return face_ids[:], true
}

// One face per file, weight and slant, whichever styles share it.
@(private = "file")
face_intern :: proc(file: int, wght: f32, synth_italic: bool) -> int {
	for &font, font_idx in state.fonts {
		if font.file == file && font.wght == wght && font.synth_italic == synth_italic {
			return font_idx
		}
	}

	new_font := Font {
		file         = file,
		wght         = wght,
		synth_italic = synth_italic,
		ascent       = DEFAULT_ASCENT,
		descent      = DEFAULT_DESCENT,
		x_height     = DEFAULT_X_HEIGHT,
		cap_height   = DEFAULT_CAP_HEIGHT,
	}
	append(&state.fonts, new_font)
	id := len(state.fonts) - 1

	if state.files[file].state == .Ready {
		face_open(id)
	}

	return id
}

// The host has a file: `data` is sfnt bytes that stay valid while the renderer runs (embedded
// fonts), nil when it failed. Returns whether it opened.
on_font_file :: proc(id: int, data: [^]byte, size: int) -> bool {
	fonts_learn_begin()
	defer fonts_write_end()

	if id < 0 || id >= len(state.files) {
		return false
	}

	file := &state.files[id]
	retried := file.retrying
	file.retrying = false

	bytes: []byte
	if data != nil do bytes = data[:size]

	ok := bytes != nil
	if ok {
		file.data = bytes
		file.state = .Ready

		for &font, font_idx in state.fonts {
			if font.file == id && font.state == .Loading {
				ok = face_open(font_idx) && ok
			}
		}
	} else {
		file.state = .Failed
		file.failed_at = host_now()

		for &font in state.fonts {
			if font.file == id && font.state == .Loading {
				font.state = .Failed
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
	shaping_only()
	freetype_only()

	font := &state.fonts[id]
	data := state.files[font.file].data
	face: ft.FT_Face

	open_error := ft.FT_New_Memory_Face(
		state.freetype,
		raw_data(data),
		c.long(len(data)),
		0,
		&face,
	)
	if open_error != 0 || face.units_per_em == 0 {
		font.state = .Failed
		return false
	}

	blob := hb.hb_blob_create(
		raw_data(data),
		c.uint(len(data)),
		hb.HB_MEMORY_MODE_READONLY,
		nil,
		nil,
	)
	hb_face := hb.hb_face_create(blob, 0)
	harfbuzz_font := hb.hb_font_create(hb_face)
	hb.hb_face_destroy(hb_face)
	hb.hb_blob_destroy(blob)
	if font.wght != 0 {
		face_set_weight(face, harfbuzz_font, font.wght)
	}

	font.face = face
	font.harfbuzz_font = harfbuzz_font
	font.em_per_unit = 1 / f32(face.units_per_em)

	// hhea, else OS/2 typo, else win metrics (FreeType's choice, the same as the browsers').
	font.ascent = f32(face.ascender) * font.em_per_unit
	font.descent = f32(-face.descender) * font.em_per_unit
	line_gap_units := i32(face.height) - i32(face.ascender) + i32(face.descender)
	font.line_gap = max(f32(line_gap_units) * font.em_per_unit, 0)

	space_glyph: u32
	_ = hb.hb_font_get_nominal_glyph(harfbuzz_font, ' ', &space_glyph)
	font.space_advance =
		f32(hb.hb_font_get_glyph_h_advance(harfbuzz_font, space_glyph)) * font.em_per_unit

	if top, ok := glyph_top(font, 'x'); ok do font.x_height = top
	if top, ok := glyph_top(font, 'H'); ok do font.cap_height = top

	font.colr = font_has_colr(font)
	font.state = .Ready

	return true
}

// Sets a variable font's weight axis, as Chrome does with a face whose font-weight is a range:
// the other axes keep their defaults.
@(private = "file")
face_set_weight :: proc(face: ft.FT_Face, harfbuzz_font: hb.Hb_Font, wght: f32) {
	shaping_only()
	freetype_only()

	if face.face_flags & ft.FT_FACE_FLAG_MULTIPLE_MASTERS == 0 {
		return
	}

	mm_var: ^ft.FT_MM_Var
	if ft.FT_Get_MM_Var(face, &mm_var) != 0 {
		return
	}

	defer ft.FT_Done_MM_Var(state.freetype, mm_var)

	coords: [16]c.long
	axis_count := min(int(mm_var.num_axis), len(coords))
	found := false

	for i in 0 ..< axis_count {
		axis := &mm_var.axis[i]
		coords[i] = axis.def
		if axis.tag == c.ulong(hb.hb_tag("wght")) {
			coords[i] = clamp(c.long(wght * 65536), axis.minimum, axis.maximum)
			found = true
		}
	}

	if !found do return

	_ = ft.FT_Set_Var_Design_Coordinates(face, c.uint(axis_count), raw_data(coords[:]))
	variation := hb.Hb_Variation{hb.hb_tag("wght"), wght}
	hb.hb_font_set_variations(harfbuzz_font, &variation, 1)
}

// Whether the face serves `codepoint`: in its slice's ranges (CSS unicode-range) and in its cmap.
font_has :: proc(font: ^Font, codepoint: rune) -> bool {
	shaping_only()

	if !file_has(&state.files[font.file], codepoint) {
		return false
	}

	glyph: u32
	return bool(hb.hb_font_get_nominal_glyph(font.harfbuzz_font, codepoint, &glyph))
}

file_has :: proc(file: ^Font_File, codepoint: rune) -> bool {
	ranges := file.ranges
	lo := 0
	hi := len(ranges)

	for lo < hi {
		mid := (lo + hi) / 2
		if ranges[mid].hi < codepoint {
			lo = mid + 1
		} else {
			hi = mid
		}
	}

	return lo < len(ranges) && ranges[lo].lo <= codepoint
}

// A font arrived or failed: paragraphs that were waiting for one are shaped again. Paragraphs
// that settled do not change, since a grapheme only settles once every face before its choice
// is known.
fonts_changed :: proc() {
	fonts_learn_begin()
	defer fonts_write_end()

	fonts_arrived += 1
	state.loads += 1
	shaper_forget_pending(&state.shaper)

	for &frame in state.frames {
		if frame.text_pending do frame.dirty = true
	}

	scene_changed()
}

// Everything shaped, measured or rasterised is stale.
font_invalidate :: proc() {
	fonts_learn_begin()
	defer fonts_write_end()

	fonts_gen += 1
	shape_cache_clear()
	mark_all_dirty()
}

FONT_RETRY_MS :: 3000

// Asks the host again for styles and files that failed, e.g. after a network blip (at most every
// few seconds, so a family that does not exist is not requested on every edit). Text keeps using
// the default font meanwhile.
fonts_retry_failed :: proc() {
	fonts_learn_begin()
	defer fonts_write_end()

	now := host_now()

	for &style, style_idx in state.styles {
		if style.state == .Failed && !style.retrying && now - style.failed_at > FONT_RETRY_MS {
			style.retrying = true
			host_font_load(i32(style_idx), style.family, style.weight, b32(style.italic))
		}
	}

	for &file, file_idx in state.files {
		if file.state == .Failed && !file.retrying && now - file.failed_at > FONT_RETRY_MS {
			file.retrying = true

			for &font in state.fonts {
				if font.file == file_idx && font.state == .Failed {
					font.state = .Loading
				}
			}

			host_font_file(i32(file_idx))
		}
	}
}

// The style text is laid out with: itself, or the default family at its weight when it (or its
// metrics face) failed.
font_primary :: proc(id: int) -> int {
	fonts_read()

	style := &state.styles[id]
	metrics_face_missing := style.metrics < 0 || state.fonts[style.metrics].state == .Failed
	ready_without_metrics := style.state == .Ready && metrics_face_missing
	if style.state != .Failed && !ready_without_metrics {
		return id
	}

	if style.family == DEFAULT_FAMILY do return id

	return font_intern(DEFAULT_FAMILY, style.weight, style.italic)
}

// The file and 'wght' (0: as designed) of the face a style's text is set in, for drawing it with
// another renderer. done is false while it loads; then data is nil if the style has no face.
font_face_bytes :: proc(id: int) -> (file: int, data: []u8, wght: f32, done: bool) {
	if !font_drawable(id) do return -1, nil, 0, false

	style := &state.styles[font_primary(id)]
	if style.metrics < 0 || state.fonts[style.metrics].state != .Ready {
		return -1, nil, 0, true
	}

	font := &state.fonts[style.metrics]
	return font.file, state.files[font.file].data, font.wght, true
}

// Whether the style's text is laid out for good: its metrics face arrived, or it failed and the
// default family stands in.
font_drawable :: proc(id: int) -> bool {
	primary := font_primary(id)
	style := &state.styles[primary]

	switch style.state {
	case .Idle, .Loading:
		return false
	case .Failed:
		return true
	case .Ready:
	}

	return style.metrics < 0 || state.fonts[style.metrics].state != .Loading
}

// glyph_top is how high a letter's glyph reaches, em.
@(private = "file")
glyph_top :: proc(font: ^Font, letter: rune) -> (f32, bool) {
	glyph: u32
	_ = hb.hb_font_get_nominal_glyph(font.harfbuzz_font, letter, &glyph)
	outline, ok := glyph_outline(font, glyph)
	if !ok do return 0, false

	top: f32
	for point in outline.outline.points[:outline.outline.n_points] {
		top = max(top, f32(point.y))
	}
	return top * font.em_per_unit, true
}

// The cap height in em of the style's metrics face.
cap_height :: proc(id: int) -> f32 {
	primary := font_primary(id)
	style := &state.styles[primary]
	if style.state == .Ready && style.metrics >= 0 && state.fonts[style.metrics].state == .Ready {
		return state.fonts[style.metrics].cap_height
	}

	return DEFAULT_CAP_HEIGHT
}

// The x-height in em of the style's metrics face.
x_height :: proc(id: int) -> f32 {
	primary := font_primary(id)
	style := &state.styles[primary]
	if style.state == .Ready && style.metrics >= 0 && state.fonts[style.metrics].state == .Ready {
		return state.fonts[style.metrics].x_height
	}

	return DEFAULT_X_HEIGHT
}

// Ascent, descent and line gap in em of the style's metrics face.
font_metrics :: proc(id: int) -> (ascent, descent, line_gap: f32) {
	primary := font_primary(id)
	style := &state.styles[primary]
	if style.state == .Ready && style.metrics >= 0 && state.fonts[style.metrics].state == .Ready {
		metrics_font := &state.fonts[style.metrics]
		return metrics_font.ascent, metrics_font.descent, metrics_font.line_gap
	}

	return DEFAULT_ASCENT, DEFAULT_DESCENT, 0
}
