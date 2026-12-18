#+build !js
#+private
package dui

import "core:c"
import "core:strings"
import freetype "libs/freetype"
import harfbuzz "libs/harfbuzz"

SYNTHETIC_SKEW :: 0.25
SYNTHETIC_BOLD :: 1.0 / 24
AS_DESIGNED :: 0
REGULAR_WEIGHT :: 400
BOLD_WEIGHT :: 700
SYNTHETIC_MIN_STEP :: 50

DEFAULT_ASCENT :: 0.9
DEFAULT_DESCENT :: 0.25

ASCII_MIN :: 0x20
ASCII_MAX :: 0x7e
ASCII_COUNT :: ASCII_MAX - ASCII_MIN + 1

Face_Ascii :: struct {
	ok:          bool,
	has_kern:    bool,
	has_complex: bool,
	space_blank: bool,
	covered:     [ASCII_COUNT]bool,
	glyph:       [ASCII_COUNT]u32,
	advance:     [ASCII_COUNT]f32,
	kern:        [ASCII_COUNT][ASCII_COUNT]f32,
	complex:     [ASCII_COUNT][2]u64,
	// The ink of all covered glyphs, em from the pen and baseline: x0, y0, x1, y1, y up.
	ink:         [4]f32,
}

Font_File :: struct {
	path:     string,
	data:     []u8,
	mapped:   bool,
	borrowed: bool, // the app's bytes, which it keeps alive
}

Face :: struct {
	file:          int,
	weight:        u16,
	italic:        bool,
	face:          freetype.FT_Face,
	harfbuzz_font: harfbuzz.Hb_Font,
	em_per_unit:   f32,
	ascent:        f32,
	descent:       f32,
	line_gap:      f32,
	space_advance: f32,
	embolden:      f32,
	// The ink of all the face's glyphs, em from the pen and baseline: x0, y0, x1, y1, y up.
	ink:           [4]f32,
	colr:          bool,
	png:           bool,
	ascii:         ^Face_Ascii,
}

Fonts :: struct {
	library:   freetype.FT_Library,
	files:     [dynamic]Font_File,
	faces:     [dynamic]Face,
	fonts:     [dynamic]int,
	fallbacks: [dynamic]int,
	variants:  map[u64]int,
}

NO_FACE :: -1

fonts_init :: proc(fonts: ^Fonts) -> bool {
	return freetype.FT_Init_FreeType(&fonts.library) == 0
}

fonts_destroy :: proc(fonts: ^Fonts) {
	for &face in fonts.faces {
		free(face.ascii)
		if face.harfbuzz_font != nil {
			harfbuzz.hb_font_destroy(face.harfbuzz_font)
		}
		if face.face != nil {
			_ = freetype.FT_Done_Face(face.face)
		}
	}
	if fonts.library != nil {
		_ = freetype.FT_Done_FreeType(fonts.library)
	}
	for file in fonts.files {
		delete(file.path)
		if !file.borrowed do font_file_free(file.data, file.mapped)
	}

	delete(fonts.files)
	delete(fonts.faces)
	delete(fonts.fonts)
	delete(fonts.fallbacks)
	delete(fonts.variants)
}

@(private)
file_intern :: proc(fonts: ^Fonts, path: cstring) -> int {
	for file, file_idx in fonts.files {
		if file.path == string(path) do return file_idx
	}

	data, mapped := font_file_read(path)
	new_file := Font_File {
		path   = strings.clone(string(path)),
		data   = data,
		mapped = mapped,
	}
	append(&fonts.files, new_file)
	return len(fonts.files) - 1
}

@(private)
file_intern_bytes :: proc(fonts: ^Fonts, key: string, data: []u8) -> int {
	for file, file_idx in fonts.files {
		if file.path == key do return file_idx
	}

	append(&fonts.files, Font_File{path = strings.clone(key), data = data, borrowed = true})
	return len(fonts.files) - 1
}

@(private)
face_intern :: proc(fonts: ^Fonts, file: int, weight: u16, italic: bool) -> int {
	key := u64(file) << 17 | u64(weight) << 1 | u64(italic)
	if face_idx, ok := fonts.variants[key]; ok {
		return face_idx
	}

	face_idx := face_open(fonts, file, weight, italic)
	fonts.variants[key] = face_idx
	return face_idx
}

@(private)
face_open :: proc(fonts: ^Fonts, file: int, weight: u16, italic: bool) -> int {
	data := fonts.files[file].data
	if len(data) == 0 do return NO_FACE

	ft_face: freetype.FT_Face
	open_error := freetype.FT_New_Memory_Face(
		fonts.library,
		raw_data(data),
		c.long(len(data)),
		0,
		&ft_face,
	)
	if open_error != 0 do return NO_FACE

	if ft_face.units_per_em == 0 {
		_ = freetype.FT_Done_Face(ft_face)
		return NO_FACE
	}

	blob := harfbuzz.hb_blob_create(
		raw_data(data),
		c.uint(len(data)),
		harfbuzz.HB_MEMORY_MODE_READONLY,
		nil,
		nil,
	)
	hb_face := harfbuzz.hb_face_create(blob, 0)
	harfbuzz_font := harfbuzz.hb_font_create(hb_face)
	harfbuzz.hb_face_destroy(hb_face)
	harfbuzz.hb_blob_destroy(blob)

	face := Face {
		file          = file,
		weight        = weight,
		italic        = italic,
		face          = ft_face,
		harfbuzz_font = harfbuzz_font,
		em_per_unit   = 1 / f32(ft_face.units_per_em),
	}
	face.colr = face_has_colr(&face)
	face.png = bool(harfbuzz.hb_ot_color_has_png(harfbuzz.hb_font_get_face(harfbuzz_font)))

	colored := face.colr || face.png
	if weight == AS_DESIGNED {
		face.weight = face_file_weight(ft_face)
	} else if !colored && !face_set_weight(fonts, ft_face, harfbuzz_font, f32(weight)) {
		step := i32(weight) - i32(face_file_weight(ft_face))
		if step >= SYNTHETIC_MIN_STEP {
			face.embolden =
				SYNTHETIC_BOLD *
				f32(step) /
				(BOLD_WEIGHT - REGULAR_WEIGHT) *
				f32(ft_face.units_per_em)
		}
	}

	face.ascent = f32(ft_face.ascender) * face.em_per_unit
	face.descent = f32(-ft_face.descender) * face.em_per_unit
	face.ink = face_ink(face, ft_face)
	line_gap_units := i32(ft_face.height) - i32(ft_face.ascender) + i32(ft_face.descender)
	face.line_gap = max(f32(line_gap_units) * face.em_per_unit, 0)
	if face.ascent <= 0 && face.descent <= 0 {
		face.ascent = DEFAULT_ASCENT
		face.descent = DEFAULT_DESCENT
	}

	space_glyph: u32
	_ = harfbuzz.hb_font_get_nominal_glyph(harfbuzz_font, ' ', &space_glyph)
	space_units :=
		f32(harfbuzz.hb_font_get_glyph_h_advance(harfbuzz_font, space_glyph)) + face.embolden
	face.space_advance = space_units * face.em_per_unit

	append(&fonts.faces, face)
	return len(fonts.faces) - 1
}

// From the font's bounding box, which covers every glyph's outline. Synthetic bold and another
// weight of a variable font draw a little past it; colour bitmaps may not be in it at all.
@(private)
face_ink :: proc(face: Face, ft_face: freetype.FT_Face) -> [4]f32 {
	bbox := ft_face.bbox
	ink := [4]f32{f32(bbox[0]), f32(bbox[1]), f32(bbox[2]), f32(bbox[3])} * face.em_per_unit
	bolder := face.embolden * face.em_per_unit + 0.05
	ink += {-bolder, -bolder, bolder, bolder}
	if face.png {
		BITMAP_INK :: [4]f32{-0.25, -0.5, 1.5, 1.5}
		ink = {
			min(ink[0], BITMAP_INK[0]),
			min(ink[1], BITMAP_INK[1]),
			max(ink[2], BITMAP_INK[2]),
			max(ink[3], BITMAP_INK[3]),
		}
	}
	return ink
}

@(private)
face_set_weight :: proc(
	fonts: ^Fonts,
	face: freetype.FT_Face,
	harfbuzz_font: harfbuzz.Hb_Font,
	wght: f32,
) -> bool {
	if face.face_flags & freetype.FT_FACE_FLAG_MULTIPLE_MASTERS == 0 {
		return false
	}

	mm_var: ^freetype.FT_MM_Var
	if freetype.FT_Get_MM_Var(face, &mm_var) != 0 {
		return false
	}
	defer freetype.FT_Done_MM_Var(fonts.library, mm_var)

	coords: [16]c.long
	axis_count := min(int(mm_var.num_axis), len(coords))
	found := false
	moved := false
	for axis_idx in 0 ..< axis_count {
		axis := &mm_var.axis[axis_idx]
		coords[axis_idx] = axis.def
		if axis.tag == c.ulong(harfbuzz.hb_tag("wght")) {
			coords[axis_idx] = clamp(c.long(wght * 65536), axis.minimum, axis.maximum)
			found = true
			moved = coords[axis_idx] != axis.def
		}
	}
	if !found do return false
	if !moved do return true

	_ = freetype.FT_Set_Var_Design_Coordinates(face, c.uint(axis_count), raw_data(coords[:]))
	variation := harfbuzz.Hb_Variation{harfbuzz.hb_tag("wght"), wght}
	harfbuzz.hb_font_set_variations(harfbuzz_font, &variation, 1)
	return true
}

@(private)
face_file_weight :: proc(face: freetype.FT_Face) -> u16 {
	head: [6]byte
	head_size := c.ulong(len(head))
	if freetype.FT_Load_Sfnt_Table(
		   face,
		   c.ulong(harfbuzz.hb_tag("OS/2")),
		   0,
		   raw_data(head[:]),
		   &head_size,
	   ) !=
	   0 {
		return REGULAR_WEIGHT
	}

	weight := u16(head[4]) << 8 | u16(head[5])
	if weight == 0 do return REGULAR_WEIGHT

	return weight
}

face_has :: proc(face: ^Face, codepoint: rune) -> bool {
	glyph: u32
	return bool(harfbuzz.hb_font_get_nominal_glyph(face.harfbuzz_font, codepoint, &glyph))
}

add_font :: proc(
	renderer: ^Renderer,
	path: cstring,
	weight: u16 = REGULAR_WEIGHT,
	italic := false,
) -> Font {
	fonts := &renderer.fonts
	file := file_intern(fonts, path)
	append(&fonts.fonts, face_intern(fonts, file, weight, italic))
	return Font(len(fonts.fonts) - 1)
}

add_fallback :: proc(renderer: ^Renderer, path: cstring) {
	fonts := &renderer.fonts
	file := file_intern(fonts, path)
	if len(fonts.files[file].data) > 0 {
		append(&fonts.fallbacks, file)
	}
}

@(private)
primary_face :: proc(fonts: ^Fonts, font: Font) -> int {
	font_idx := int(font)
	if font_idx < 0 || font_idx >= len(fonts.fonts) || fonts.fonts[font_idx] == NO_FACE {
		font_idx = 0
	}
	if font_idx >= len(fonts.fonts) do return NO_FACE

	return fonts.fonts[font_idx]
}

// Ascent, descent and line gap in em.
font_metrics :: proc(fonts: ^Fonts, font: Font) -> (ascent, descent, line_gap: f32) {
	face := primary_face(fonts, font)
	if face == NO_FACE do return DEFAULT_ASCENT, DEFAULT_DESCENT, 0

	return fonts.faces[face].ascent, fonts.faces[face].descent, fonts.faces[face].line_gap
}

@(private)
face_ascii :: proc(face: ^Face, buffer: harfbuzz.Hb_Buffer) -> ^Face_Ascii {
	if face.ascii != nil do return face.ascii
	return face_build_ascii(face, buffer)
}

@(private = "file")
face_build_ascii :: proc(face: ^Face, buffer: harfbuzz.Hb_Buffer) -> ^Face_Ascii {
	tbl := new(Face_Ascii)
	face.ascii = tbl
	if face.colr || face.png || face.harfbuzz_font == nil || buffer == nil {
		return tbl
	}

	hb := face.harfbuzz_font
	latn := harfbuzz.hb_script_from_iso15924_tag(harfbuzz.hb_tag("Latn"))
	zyyy := harfbuzz.hb_script_from_iso15924_tag(harfbuzz.hb_tag("Zyyy"))
	adv_units: [ASCII_COUNT]i32
	ink_units: [4]i32

	// Step 1: verify each single printable ASCII char under both Latn and Zyyy scripts.
	for i in 0 ..< ASCII_COUNT {
		ch := u8(ASCII_MIN + i)
		nom: u32
		if !harfbuzz.hb_font_get_nominal_glyph(hb, rune(ch), &nom) || nom == 0 do continue

		one := [1]u8{ch}
		harfbuzz.hb_buffer_clear_contents(buffer)
		harfbuzz.hb_buffer_add_utf8(buffer, &one[0], 1, 0, 1)
		harfbuzz.hb_buffer_set_direction(buffer, harfbuzz.HB_DIRECTION_LTR)
		harfbuzz.hb_buffer_set_script(buffer, latn)
		harfbuzz.hb_buffer_set_flags(
			buffer,
			harfbuzz.HB_BUFFER_FLAG_BOT | harfbuzz.HB_BUFFER_FLAG_EOT,
		)
		harfbuzz.hb_shape(hb, buffer, nil, 0)

		count: c.uint
		infos := harfbuzz.hb_buffer_get_glyph_infos(buffer, &count)
		pos := harfbuzz.hb_buffer_get_glyph_positions(buffer, &count)
		if count != 1 || pos[0].x_offset != 0 || pos[0].y_offset != 0 do continue

		gid := infos[0].codepoint
		adv := pos[0].x_advance

		harfbuzz.hb_buffer_clear_contents(buffer)
		harfbuzz.hb_buffer_add_utf8(buffer, &one[0], 1, 0, 1)
		harfbuzz.hb_buffer_set_direction(buffer, harfbuzz.HB_DIRECTION_LTR)
		harfbuzz.hb_buffer_set_script(buffer, zyyy)
		harfbuzz.hb_buffer_set_flags(
			buffer,
			harfbuzz.HB_BUFFER_FLAG_BOT | harfbuzz.HB_BUFFER_FLAG_EOT,
		)
		harfbuzz.hb_shape(hb, buffer, nil, 0)

		count2: c.uint
		infos2 := harfbuzz.hb_buffer_get_glyph_infos(buffer, &count2)
		pos2 := harfbuzz.hb_buffer_get_glyph_positions(buffer, &count2)
		if count2 != 1 ||
		   infos2[0].codepoint != gid ||
		   pos2[0].x_advance != adv ||
		   pos2[0].x_offset != 0 ||
		   pos2[0].y_offset != 0 {
			continue
		}

		tbl.covered[i] = true
		tbl.glyph[i] = gid
		adv_units[i] = adv
		extents: harfbuzz.Hb_Glyph_Extents
		if harfbuzz.hb_font_get_glyph_extents(hb, gid, &extents) {
			glyph_ink := [4]i32 {
				extents.x_bearing,
				extents.y_bearing + extents.height,
				extents.x_bearing + extents.width,
				extents.y_bearing,
			}
			for edge in 0 ..< 2 {
				ink_units[edge] = min(ink_units[edge], glyph_ink[edge])
				ink_units[edge + 2] = max(ink_units[edge + 2], glyph_ink[edge + 2])
			}
		}
		units := f32(adv)
		if units > 0 do units += face.embolden
		tbl.advance[i] = units * face.em_per_unit
	}

	if tbl.covered[0] {
		_, has_space_outline := glyph_outline(face, tbl.glyph[0])
		tbl.space_blank = !has_space_outline
	}

	// Step 2: check all 95x95 pairs in 95 batched hb_shape calls (separated by U+FFFC).
	pair_buf: [ASCII_COUNT * 5]u8
	b_map: [ASCII_COUNT]u8
	for a in 0 ..< ASCII_COUNT {
		if !tbl.covered[a] do continue
		slot_count := 0
		for b in 0 ..< ASCII_COUNT {
			if !tbl.covered[b] do continue
			off := slot_count * 5
			pair_buf[off] = u8(ASCII_MIN + a)
			pair_buf[off + 1] = u8(ASCII_MIN + b)
			pair_buf[off + 2] = 0xEF
			pair_buf[off + 3] = 0xBF
			pair_buf[off + 4] = 0xBC
			b_map[slot_count] = u8(b)
			slot_count += 1
		}
		if slot_count == 0 do continue

		harfbuzz.hb_buffer_clear_contents(buffer)
		harfbuzz.hb_buffer_add_utf8(
			buffer,
			&pair_buf[0],
			c.int(slot_count * 5),
			0,
			c.int(slot_count * 5),
		)
		harfbuzz.hb_buffer_set_direction(buffer, harfbuzz.HB_DIRECTION_LTR)
		harfbuzz.hb_buffer_set_script(buffer, latn)
		harfbuzz.hb_buffer_set_flags(buffer, 0)
		harfbuzz.hb_shape(hb, buffer, nil, 0)

		g_total: c.uint
		infos := harfbuzz.hb_buffer_get_glyph_infos(buffer, &g_total)
		pos := harfbuzz.hb_buffer_get_glyph_positions(buffer, &g_total)
		gi := 0
		n_glyphs := int(g_total)
		for s in 0 ..< slot_count {
			slot_start := u32(s * 5)
			delim_cluster := slot_start + 2
			slot_end := slot_start + 5
			g_start := gi
			for gi < n_glyphs && infos[gi].cluster < delim_cluster {
				gi += 1
			}
			g_count := gi - g_start
			for gi < n_glyphs && infos[gi].cluster < slot_end {
				gi += 1
			}

			b := int(b_map[s])
			simple :=
				g_count == 2 &&
				infos[g_start].codepoint == tbl.glyph[a] &&
				infos[g_start + 1].codepoint == tbl.glyph[b] &&
				pos[g_start].x_offset == 0 &&
				pos[g_start].y_offset == 0 &&
				pos[g_start + 1].x_offset == 0 &&
				pos[g_start + 1].y_offset == 0 &&
				pos[g_start + 1].x_advance == adv_units[b] &&
				((pos[g_start].x_advance > 0) == (adv_units[a] > 0))
			if !simple {
				tbl.complex[a][b >> 6] |= u64(1) << u64(b & 63)
				tbl.has_complex = true
			} else if pos[g_start].x_advance != adv_units[a] {
				tbl.kern[a][b] = f32(pos[g_start].x_advance - adv_units[a]) * face.em_per_unit
				tbl.has_kern = true
			}
		}
	}

	// Step 2b: verify common non-letter pairs match under Zyyy (for pure numeric/punct strings).
	COMMON_CHARS :: "0123456789.,-+ /:$%()"
	common_len :: len(COMMON_CHARS)
	common_bytes := COMMON_CHARS
	for ai in 0 ..< common_len {
		a := int(common_bytes[ai]) - ASCII_MIN
		if !tbl.covered[a] do continue
		slot_count := 0
		for bi in 0 ..< common_len {
			b := int(common_bytes[bi]) - ASCII_MIN
			if !tbl.covered[b] do continue
			if tbl.complex[a][b >> 6] & (u64(1) << u64(b & 63)) != 0 do continue
			off := slot_count * 5
			pair_buf[off] = common_bytes[ai]
			pair_buf[off + 1] = common_bytes[bi]
			pair_buf[off + 2] = 0xEF
			pair_buf[off + 3] = 0xBF
			pair_buf[off + 4] = 0xBC
			b_map[slot_count] = u8(b)
			slot_count += 1
		}
		if slot_count == 0 do continue

		harfbuzz.hb_buffer_clear_contents(buffer)
		harfbuzz.hb_buffer_add_utf8(
			buffer,
			&pair_buf[0],
			c.int(slot_count * 5),
			0,
			c.int(slot_count * 5),
		)
		harfbuzz.hb_buffer_set_direction(buffer, harfbuzz.HB_DIRECTION_LTR)
		harfbuzz.hb_buffer_set_script(buffer, zyyy)
		harfbuzz.hb_buffer_set_flags(buffer, 0)
		harfbuzz.hb_shape(hb, buffer, nil, 0)

		g_total: c.uint
		infos := harfbuzz.hb_buffer_get_glyph_infos(buffer, &g_total)
		pos := harfbuzz.hb_buffer_get_glyph_positions(buffer, &g_total)
		gi := 0
		n_glyphs := int(g_total)
		for s in 0 ..< slot_count {
			slot_start := u32(s * 5)
			delim_cluster := slot_start + 2
			slot_end := slot_start + 5
			g_start := gi
			for gi < n_glyphs && infos[gi].cluster < delim_cluster {
				gi += 1
			}
			g_count := gi - g_start
			for gi < n_glyphs && infos[gi].cluster < slot_end {
				gi += 1
			}

			b := int(b_map[s])
			expected_adv := f32(adv_units[a]) + tbl.kern[a][b] / face.em_per_unit
			adv_diff := f32(pos[g_start].x_advance) - expected_adv
			if adv_diff < 0 do adv_diff = -adv_diff
			simple :=
				g_count == 2 &&
				infos[g_start].codepoint == tbl.glyph[a] &&
				infos[g_start + 1].codepoint == tbl.glyph[b] &&
				pos[g_start].x_offset == 0 &&
				pos[g_start].y_offset == 0 &&
				pos[g_start + 1].x_offset == 0 &&
				pos[g_start + 1].y_offset == 0 &&
				pos[g_start + 1].x_advance == adv_units[b] &&
				adv_diff < 0.5
			if !simple {
				tbl.complex[a][b >> 6] |= u64(1) << u64(b & 63)
				tbl.has_complex = true
			}
		}
	}

	// Step 3: check 3-character contextual alternates / ligatures (e.g. SFNS "0:0", Fira "-->").
	// If any triple deviates from the pair table, mark its middle char uncovered so HarfBuzz handles it.
	triples := [?]string {
		"0:0",
		"1:2",
		"9:0",
		"0-0",
		"0+0",
		"0*0",
		"0x0",
		"0/0",
		"0=0",
		"0.0",
		"0,0",
		"A-A",
		"A:A",
		"A+A",
		"A/A",
		"a-a",
		"(A)",
		"[A]",
		"{A}",
		"(0)",
		"[0]",
		"{0}",
		"---",
		"...",
		"===",
		"!==",
		"-->",
		"<--",
		"==>",
		"<==",
		"<=>",
		":::",
		"///",
		"***",
		"ffi",
		"ffl",
	}
	triple_buf: [len(triples) * 6]u8
	for script in ([2]u32{latn, zyyy}) {
		slot_count := 0
		slot_triples: [len(triples)]int
		for t, ti in triples {
			c0 := int(t[0]) - ASCII_MIN
			c1 := int(t[1]) - ASCII_MIN
			c2 := int(t[2]) - ASCII_MIN
			if !tbl.covered[c0] || !tbl.covered[c1] || !tbl.covered[c2] do continue
			if tbl.complex[c0][c1 >> 6] & (u64(1) << u64(c1 & 63)) != 0 do continue
			if tbl.complex[c1][c2 >> 6] & (u64(1) << u64(c2 & 63)) != 0 do continue
			off := slot_count * 6
			triple_buf[off] = t[0]
			triple_buf[off + 1] = t[1]
			triple_buf[off + 2] = t[2]
			triple_buf[off + 3] = 0xEF
			triple_buf[off + 4] = 0xBF
			triple_buf[off + 5] = 0xBC
			slot_triples[slot_count] = ti
			slot_count += 1
		}
		if slot_count == 0 do continue

		harfbuzz.hb_buffer_clear_contents(buffer)
		harfbuzz.hb_buffer_add_utf8(
			buffer,
			&triple_buf[0],
			c.int(slot_count * 6),
			0,
			c.int(slot_count * 6),
		)
		harfbuzz.hb_buffer_set_direction(buffer, harfbuzz.HB_DIRECTION_LTR)
		harfbuzz.hb_buffer_set_script(buffer, script)
		harfbuzz.hb_buffer_set_flags(buffer, 0)
		harfbuzz.hb_shape(hb, buffer, nil, 0)

		g_total: c.uint
		infos := harfbuzz.hb_buffer_get_glyph_infos(buffer, &g_total)
		pos := harfbuzz.hb_buffer_get_glyph_positions(buffer, &g_total)
		gi := 0
		n_glyphs := int(g_total)
		for s in 0 ..< slot_count {
			slot_start := u32(s * 6)
			delim_cluster := slot_start + 3
			slot_end := slot_start + 6
			g_start := gi
			for gi < n_glyphs && infos[gi].cluster < delim_cluster {
				gi += 1
			}
			g_count := gi - g_start
			for gi < n_glyphs && infos[gi].cluster < slot_end {
				gi += 1
			}

			t := triples[slot_triples[s]]
			c0 := int(t[0]) - ASCII_MIN
			c1 := int(t[1]) - ASCII_MIN
			c2 := int(t[2]) - ASCII_MIN
			exp0 := f32(adv_units[c0]) + tbl.kern[c0][c1] / face.em_per_unit
			exp1 := f32(adv_units[c1]) + tbl.kern[c1][c2] / face.em_per_unit
			d0 := f32(pos[g_start].x_advance) - exp0 if g_count == 3 else 10
			d1 := f32(pos[g_start + 1].x_advance) - exp1 if g_count == 3 else 10
			if d0 < 0 do d0 = -d0
			if d1 < 0 do d1 = -d1
			ok :=
				g_count == 3 &&
				infos[g_start].codepoint == tbl.glyph[c0] &&
				infos[g_start + 1].codepoint == tbl.glyph[c1] &&
				infos[g_start + 2].codepoint == tbl.glyph[c2] &&
				pos[g_start].x_offset == 0 &&
				pos[g_start].y_offset == 0 &&
				pos[g_start + 1].x_offset == 0 &&
				pos[g_start + 1].y_offset == 0 &&
				pos[g_start + 2].x_offset == 0 &&
				pos[g_start + 2].y_offset == 0 &&
				d0 < 0.5 &&
				d1 < 0.5 &&
				pos[g_start + 2].x_advance == adv_units[c2]
			if !ok {
				tbl.covered[c1] = false
			}
		}
	}

	tbl.ok = true
	bolder := face.embolden * face.em_per_unit + 0.05
	tbl.ink = [4]f32{f32(ink_units[0]), f32(ink_units[1]), f32(ink_units[2]), f32(ink_units[3])}
	tbl.ink = tbl.ink * face.em_per_unit + {-bolder, -bolder, bolder, bolder}
	return tbl
}

@(private)
face_ascii_can_fast :: #force_inline proc(tbl: ^Face_Ascii, text: string) -> bool {
	if !tbl.ok do return false
	bytes := transmute([]u8)text
	n := len(bytes)
	if n == 0 do return true
	if !tbl.has_complex {
		for i in 0 ..< n {
			u := bytes[i] - ASCII_MIN
			if u >= ASCII_COUNT || !tbl.covered[u] do return false
		}
		return true
	}
	prev := bytes[0] - ASCII_MIN
	if prev >= ASCII_COUNT || !tbl.covered[prev] do return false
	for i in 1 ..< n {
		cur := bytes[i] - ASCII_MIN
		if cur >= ASCII_COUNT || !tbl.covered[cur] do return false
		if tbl.complex[prev][cur >> 6] & (u64(1) << u64(cur & 63)) != 0 do return false
		prev = cur
	}
	return true
}
