package freetype

import "core:c"

FT_Error :: c.int
FT_Library :: distinct rawptr

FT_Vector :: struct {
	x, y: c.long,
}

FT_Matrix :: struct {
	xx, xy, yx, yy: c.long,
}

FT_Outline :: struct {
	n_contours: u16,
	n_points:   u16,
	points:     [^]FT_Vector,
	tags:       [^]u8,
	contours:   [^]u16,
	flags:      c.int,
}

FT_Bitmap :: struct {
	rows:         c.uint,
	width:        c.uint,
	pitch:        c.int,
	buffer:       [^]u8,
	num_grays:    u16,
	pixel_mode:   u8,
	palette_mode: u8,
	palette:      rawptr,
}

FT_Glyph_Slot :: struct {
	library, face, next: rawptr,
	glyph_index:         c.uint,
	generic:             [2]rawptr,
	metrics:             [8]c.long,
	linear_hori_advance: c.long,
	linear_vert_advance: c.long,
	advance:             FT_Vector,
	format:              u32,
	bitmap:              FT_Bitmap,
	bitmap_left:         c.int,
	bitmap_top:          c.int,
	outline:             FT_Outline,
}

FT_Face_Rec :: struct {
	num_faces, face_index, face_flags, style_flags, num_glyphs: c.long,
	family_name, style_name:                                    cstring,
	num_fixed_sizes:                                            c.int,
	available_sizes:                                            rawptr,
	num_charmaps:                                               c.int,
	charmaps:                                                   rawptr,
	generic:                                                    [2]rawptr,
	bbox:                                                       [4]c.long,
	units_per_em:                                               u16,
	ascender, descender, height:                                i16,
	max_advance_width, max_advance_height:                      i16,
	underline_position, underline_thickness:                    i16,
	glyph:                                                      ^FT_Glyph_Slot,
}
FT_Face :: ^FT_Face_Rec

FT_Outline_Funcs :: struct {
	move_to:  proc "c" (to: ^FT_Vector, user: rawptr) -> c.int,
	line_to:  proc "c" (to: ^FT_Vector, user: rawptr) -> c.int,
	conic_to: proc "c" (control, to: ^FT_Vector, user: rawptr) -> c.int,
	cubic_to: proc "c" (control1, control2, to: ^FT_Vector, user: rawptr) -> c.int,
	shift:    c.int,
	delta:    c.long,
}

FT_Raster_Params :: struct {
	target:      ^FT_Bitmap,
	source:      rawptr,
	flags:       c.int,
	gray_spans:  rawptr,
	black_spans: rawptr,
	bit_test:    rawptr,
	bit_set_:    rawptr,
	user:        rawptr,
	clip_box:    [4]c.long,
}

FT_LOAD_NO_SCALE :: 1 << 0
FT_LOAD_NO_HINTING :: 1 << 1
FT_LOAD_NO_BITMAP :: 1 << 3
FT_LOAD_IGNORE_TRANSFORM :: 1 << 11
FT_FACE_FLAG_MULTIPLE_MASTERS :: 1 << 8

FT_Var_Axis :: struct {
	name:                  cstring,
	minimum, def, maximum: c.long,
	tag:                   c.ulong,
	strid:                 c.uint,
}

FT_MM_Var :: struct {
	num_axis, num_designs, num_namedstyles: c.uint,
	axis:                                   [^]FT_Var_Axis,
	namedstyle:                             rawptr,
}
FT_PIXEL_MODE_GRAY :: 2
FT_RASTER_FLAG_AA :: 1

@(default_calling_convention = "c")
foreign _ {
	FT_Init_FreeType :: proc(library: ^FT_Library) -> FT_Error ---
	FT_New_Memory_Face :: proc(library: FT_Library, base: [^]byte, size: c.long, index: c.long, face: ^FT_Face) -> FT_Error ---
	FT_Done_Face :: proc(face: FT_Face) -> FT_Error ---
	FT_Done_FreeType :: proc(library: FT_Library) -> FT_Error ---
	FT_Get_MM_Var :: proc(face: FT_Face, master: ^^FT_MM_Var) -> FT_Error ---
	FT_Done_MM_Var :: proc(library: FT_Library, master: ^FT_MM_Var) -> FT_Error ---
	FT_Set_Var_Design_Coordinates :: proc(face: FT_Face, num_coords: c.uint, coords: [^]c.long) -> FT_Error ---
	FT_Load_Glyph :: proc(face: FT_Face, glyph: c.uint, flags: i32) -> FT_Error ---
	FT_Outline_EmboldenXY :: proc(outline: ^FT_Outline, xstrength, ystrength: c.long) -> FT_Error ---
	FT_Outline_Translate :: proc(outline: ^FT_Outline, x_offset, y_offset: c.long) ---
	FT_Outline_Transform :: proc(outline: ^FT_Outline, matrix_: ^FT_Matrix) ---
	FT_Outline_Decompose :: proc(outline: ^FT_Outline, funcs: ^FT_Outline_Funcs, user: rawptr) -> FT_Error ---
	FT_Outline_Render :: proc(library: FT_Library, outline: ^FT_Outline, params: ^FT_Raster_Params) -> FT_Error ---
	FT_Load_Sfnt_Table :: proc(face: FT_Face, tag: c.ulong, offset: c.long, buffer: [^]byte, length: ^c.ulong) -> FT_Error ---
	FT_Palette_Data_Get :: proc(face: FT_Face, data: ^FT_Palette_Data) -> FT_Error ---
	FT_Palette_Select :: proc(face: FT_Face, palette_index: u16, palette: ^[^]FT_Color) -> FT_Error ---
	FT_Get_Color_Glyph_Paint :: proc(face: FT_Face, base_glyph: c.uint, root_transform: c.int, paint: ^FT_Opaque_Paint) -> b8 ---
	FT_Get_Color_Glyph_ClipBox :: proc(face: FT_Face, base_glyph: c.uint, clip_box: ^[4]FT_Vector) -> b8 ---
	FT_Get_Color_Glyph_Layer :: proc(face: FT_Face, base_glyph: c.uint, glyph_index: ^c.uint, color_index: ^c.uint, iterator: ^FT_Layer_Iterator) -> b8 ---
	FT_Get_Paint_Layers :: proc(face: FT_Face, iterator: ^FT_Layer_Iterator, paint: ^FT_Opaque_Paint) -> b8 ---
	FT_Get_Colorline_Stops :: proc(face: FT_Face, stop: ^FT_Color_Stop, iterator: ^FT_Color_Stop_Iterator) -> b8 ---
	FT_Get_Paint :: proc(face: FT_Face, opaque: FT_Opaque_Paint, paint: ^FT_COLR_Paint) -> b8 ---
	FT_Set_Pixel_Sizes :: proc(face: FT_Face, width, height: c.uint) -> FT_Error ---
}

FT_Color :: struct {
	b, g, r, a: u8,
}

FT_Palette_Data :: struct {
	num_palettes:           u16,
	palette_name_ids:       rawptr,
	palette_flags:          rawptr,
	num_palette_entries:    u16,
	palette_entry_name_ids: rawptr,
}

FT_Opaque_Paint :: struct {
	p:                     rawptr,
	insert_root_transform: b8,
}

FT_Layer_Iterator :: struct {
	num_layers, layer: c.uint,
	p:                 rawptr,
}

FT_Color_Stop_Iterator :: struct {
	num_color_stops, current_color_stop: c.uint,
	p:                                   rawptr,
	read_variable:                       b8,
}

FT_Color_Index :: struct {
	palette_index: u16,
	alpha:         i16,
}

FT_Color_Stop :: struct {
	stop_offset: c.long,
	color:       FT_Color_Index,
}

FT_Color_Line :: struct {
	extend: c.int,
	stops:  FT_Color_Stop_Iterator,
}

FT_Affine23 :: struct {
	xx, xy, dx, yx, yy, dy: c.long,
}

FT_COLR_PAINTFORMAT_COLR_LAYERS :: 1
FT_COLR_PAINTFORMAT_SOLID :: 2
FT_COLR_PAINTFORMAT_LINEAR_GRADIENT :: 4
FT_COLR_PAINTFORMAT_RADIAL_GRADIENT :: 6
FT_COLR_PAINTFORMAT_SWEEP_GRADIENT :: 8
FT_COLR_PAINTFORMAT_GLYPH :: 10
FT_COLR_PAINTFORMAT_COLR_GLYPH :: 11
FT_COLR_PAINTFORMAT_TRANSFORM :: 12
FT_COLR_PAINTFORMAT_TRANSLATE :: 14
FT_COLR_PAINTFORMAT_SCALE :: 16
FT_COLR_PAINTFORMAT_ROTATE :: 24
FT_COLR_PAINTFORMAT_SKEW :: 28
FT_COLR_PAINTFORMAT_COMPOSITE :: 32
FT_COLOR_NO_ROOT_TRANSFORM :: 1

FT_COLR_Paint :: struct {
	format:  c.int,
	using u: struct #raw_union {
		layers:     FT_Layer_Iterator,
		glyph:      struct {
			paint: FT_Opaque_Paint,
			id:    c.uint,
		},
		solid:      FT_Color_Index,
		linear:     struct {
			line:       FT_Color_Line,
			p0, p1, p2: FT_Vector,
		},
		radial:     struct {
			line: FT_Color_Line,
			c0:   FT_Vector,
			r0:   c.long,
			c1:   FT_Vector,
			r1:   c.long,
		},
		sweep:      struct {
			line:       FT_Color_Line,
			center:     FT_Vector,
			start, end: c.long,
		},
		transform:  struct {
			paint:  FT_Opaque_Paint,
			affine: FT_Affine23,
		},
		translate:  struct {
			paint:  FT_Opaque_Paint,
			dx, dy: c.long,
		},
		scale:      struct {
			paint:                      FT_Opaque_Paint,
			sx, sy, center_x, center_y: c.long,
		},
		rotate:     struct {
			paint:                     FT_Opaque_Paint,
			angle, center_x, center_y: c.long,
		},
		skew:       struct {
			paint:                      FT_Opaque_Paint,
			ax, ay, center_x, center_y: c.long,
		},
		composite:  struct {
			source:   FT_Opaque_Paint,
			mode:     c.int,
			backdrop: FT_Opaque_Paint,
		},
		colr_glyph: c.uint,
	},
}

#assert(size_of(FT_Palette_Data) == 40 && size_of(FT_Outline) == 40 && size_of(FT_Bitmap) == 40)
#assert(size_of(FT_Color_Line) == 32 && size_of(FT_Opaque_Paint) == 16)
// FreeType's longs (positions, fixed point) are 32-bit on Windows and 64-bit elsewhere.
when ODIN_OS == .Windows {
	#assert(
		offset_of(FT_Face_Rec, glyph) == 120 &&
		offset_of(FT_Glyph_Slot, format) == 96 &&
		offset_of(FT_Glyph_Slot, outline) == 152,
	)
	#assert(
		size_of(FT_Raster_Params) == 80 &&
		size_of(FT_Outline_Funcs) == 40 &&
		size_of(FT_COLR_Paint) == 64 &&
		size_of(FT_Color_Stop) == 8,
	)
} else {
	#assert(
		offset_of(FT_Face_Rec, glyph) == 152 &&
		offset_of(FT_Glyph_Slot, format) == 144 &&
		offset_of(FT_Glyph_Slot, outline) == 200,
	)
	#assert(
		size_of(FT_Raster_Params) == 96 &&
		size_of(FT_Outline_Funcs) == 48 &&
		size_of(FT_COLR_Paint) == 88 &&
		size_of(FT_Color_Stop) == 16,
	)
}
