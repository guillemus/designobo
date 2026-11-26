package renderer

import ft "../../vendor/doui/vendor/freetype"
import hb "../../vendor/doui/vendor/harfbuzz"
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

font_file_info :: proc(bytes: []u8, allocator := context.allocator) -> (Font_Info, bool) {
	SFNT_HEADER_SIZE :: 12
	FT_FIXED_ONE :: 65536

	info: Font_Info
	if len(bytes) < SFNT_HEADER_SIZE {
		return info, false
	}

	library: ft.FT_Library
	if ft.FT_Init_FreeType(&library) != 0 {
		return info, false
	}
	defer ft.FT_Done_FreeType(library)

	face: ft.FT_Face
	if ft.FT_New_Memory_Face(library, raw_data(bytes), c.long(len(bytes)), 0, &face) != 0 {
		return info, false
	}
	defer ft.FT_Done_Face(face)

	if face.family_name == nil || face.units_per_em == 0 {
		return info, false
	}

	family := strings.trim_space(string(face.family_name))
	info.family = strings.clone(family, allocator)
	if info.family == "" {
		return info, false
	}

	info.italic = face.style_flags & FT_STYLE_FLAG_ITALIC != 0
	info.weight = 400
	if face.style_flags & FT_STYLE_FLAG_BOLD != 0 {
		info.weight = 700
	}

	os2_head: [6]u8
	os2_read_size := c.ulong(len(os2_head))
	os2_status := ft.FT_Load_Sfnt_Table(face, c.ulong(hb.hb_tag("OS/2")), 0, raw_data(os2_head[:]), &os2_read_size)
	if os2_status == 0 && os2_read_size >= 6 {
		weight_class := int(os2_head[4]) << 8 | int(os2_head[5])
		if weight_class >= 1 && weight_class <= 1000 {
			info.weight = weight_class
		}
	}

	if face.face_flags & ft.FT_FACE_FLAG_MULTIPLE_MASTERS != 0 {
		variation: ^ft.FT_MM_Var
		if ft.FT_Get_MM_Var(face, &variation) == 0 {
			for i in 0 ..< int(variation.num_axis) {
				axis := &variation.axis[i]
				if axis.tag == c.ulong(hb.hb_tag("wght")) {
					info.variable = true
					info.wght = {f32(axis.minimum) / FT_FIXED_ONE, f32(axis.maximum) / FT_FIXED_ONE}
					info.weight = int(f32(axis.def) / FT_FIXED_ONE)
				}
			}
			ft.FT_Done_MM_Var(library, variation)
		}
	}

	return info, true
}
