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
	colr:          bool,
	png:           bool,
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
