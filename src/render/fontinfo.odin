package renderer

import "core:c"
import "core:strings"

Font_Info :: struct {
	family:   string,
	weight:   int,
	italic:   bool,
	wght:     [2]f32,
	variable: bool,
}

FT_STYLE_FLAG_ITALIC :: 1
FT_STYLE_FLAG_BOLD :: 2

font_file_info :: proc(bytes: []u8, allocator := context.allocator) -> (info: Font_Info, ok: bool) {
	if len(bytes) < 12 do return

	lib: FT_Library
	if FT_Init_FreeType(&lib) != 0 do return
	defer FT_Done_FreeType(lib)

	face: FT_Face
	if FT_New_Memory_Face(lib, raw_data(bytes), c.long(len(bytes)), 0, &face) != 0 do return
	defer FT_Done_Face(face)

	if face.family_name == nil || face.units_per_em == 0 do return
	info.family = strings.clone(strings.trim_space(string(face.family_name)), allocator)
	if info.family == "" do return
	info.italic = face.style_flags & FT_STYLE_FLAG_ITALIC != 0
	info.weight = face.style_flags & FT_STYLE_FLAG_BOLD != 0 ? 700 : 400

	os2: [6]u8
	n := c.ulong(len(os2))
	if FT_Load_Sfnt_Table(face, c.ulong(hb_tag("OS/2")), 0, raw_data(os2[:]), &n) == 0 && n >= 6 {
		if w := int(os2[4]) << 8 | int(os2[5]); w >= 1 && w <= 1000 do info.weight = w
	}

	if face.face_flags & FT_FACE_FLAG_MULTIPLE_MASTERS != 0 {
		mm: ^FT_MM_Var
		if FT_Get_MM_Var(face, &mm) == 0 {
			for i in 0 ..< int(mm.num_axis) {
				axis := &mm.axis[i]
				if axis.tag == c.ulong(hb_tag("wght")) {
					info.variable = true
					info.wght = {f32(axis.minimum) / 65536, f32(axis.maximum) / 65536}
					info.weight = int(f32(axis.def) / 65536)
				}
			}
			FT_Done_MM_Var(lib, mm)
		}
	}

	return info, true
}
