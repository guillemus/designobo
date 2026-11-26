package harfbuzz

import "core:c"

Hb_Blob :: distinct rawptr
Hb_Face :: distinct rawptr
Hb_Font :: distinct rawptr
Hb_Buffer :: distinct rawptr

Hb_Glyph_Info :: struct {
	codepoint: u32,
	mask:      u32,
	cluster:   u32,
	var1:      u32,
	var2:      u32,
}

Hb_Glyph_Position :: struct {
	x_advance, y_advance: i32,
	x_offset, y_offset:   i32,
	var:                  u32,
}

Hb_Feature :: struct {
	tag, value, start, end: u32,
}

Hb_Variation :: struct {
	tag:   u32,
	value: f32,
}

Hb_Glyph_Extents :: struct {
	x_bearing, y_bearing: i32,
	width, height:        i32,
}

HB_MEMORY_MODE_READONLY :: 1
HB_DIRECTION_LTR :: 4
HB_DIRECTION_RTL :: 5
HB_BUFFER_FLAG_BOT :: 1
HB_BUFFER_FLAG_EOT :: 2

hb_tag :: #force_inline proc "contextless" (tag: string) -> u32 {
	return u32(tag[0]) << 24 | u32(tag[1]) << 16 | u32(tag[2]) << 8 | u32(tag[3])
}

@(default_calling_convention = "c")
foreign _ {
	hb_blob_create :: proc(data: [^]byte, length: c.uint, mode: c.int, user_data: rawptr, destroy: rawptr) -> Hb_Blob ---
	hb_blob_destroy :: proc(blob: Hb_Blob) ---
	hb_blob_get_data :: proc(blob: Hb_Blob, length: ^c.uint) -> [^]u8 ---
	hb_face_create :: proc(blob: Hb_Blob, index: c.uint) -> Hb_Face ---
	hb_face_destroy :: proc(face: Hb_Face) ---
	hb_font_create :: proc(face: Hb_Face) -> Hb_Font ---
	hb_font_destroy :: proc(font: Hb_Font) ---
	hb_font_get_face :: proc(font: Hb_Font) -> Hb_Face ---
	hb_font_set_ppem :: proc(font: Hb_Font, x_ppem, y_ppem: c.uint) ---
	hb_font_get_glyph_extents :: proc(font: Hb_Font, glyph: u32, extents: ^Hb_Glyph_Extents) -> b32 ---
	hb_ot_color_has_png :: proc(face: Hb_Face) -> b32 ---
	hb_ot_color_glyph_reference_png :: proc(font: Hb_Font, glyph: u32) -> Hb_Blob ---
	hb_font_set_variations :: proc(font: Hb_Font, variations: ^Hb_Variation, count: c.uint) ---
	hb_font_get_nominal_glyph :: proc(font: Hb_Font, unicode: rune, glyph: ^u32) -> b32 ---
	hb_font_get_glyph_h_advance :: proc(font: Hb_Font, glyph: u32) -> i32 ---
	hb_buffer_create :: proc() -> Hb_Buffer ---
	hb_buffer_destroy :: proc(buffer: Hb_Buffer) ---
	hb_buffer_clear_contents :: proc(buffer: Hb_Buffer) ---
	hb_buffer_add_utf8 :: proc(buffer: Hb_Buffer, text: [^]u8, text_length: c.int, item_offset: c.uint, item_length: c.int) ---
	hb_buffer_set_direction :: proc(buffer: Hb_Buffer, direction: c.int) ---
	hb_buffer_set_script :: proc(buffer: Hb_Buffer, script: u32) ---
	hb_buffer_set_flags :: proc(buffer: Hb_Buffer, flags: u32) ---
	hb_buffer_get_glyph_infos :: proc(buffer: Hb_Buffer, length: ^c.uint) -> [^]Hb_Glyph_Info ---
	hb_buffer_get_glyph_positions :: proc(buffer: Hb_Buffer, length: ^c.uint) -> [^]Hb_Glyph_Position ---
	hb_script_from_iso15924_tag :: proc(tag: u32) -> u32 ---
	hb_shape :: proc(font: Hb_Font, buffer: Hb_Buffer, features: [^]Hb_Feature, num_features: c.uint) ---
}
