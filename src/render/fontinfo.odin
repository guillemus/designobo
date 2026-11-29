package renderer

import "core:c"
import "core:strings"
import ft "libs:dui/libs/freetype"
import hb "libs:dui/libs/harfbuzz"

Font_Info :: struct {
	family:   string,
	weight:   int,
	italic:   bool,
	wght:     [2]f32,
	variable: bool,
	width:    int,
	index:    int,
}

FT_STYLE_FLAG_ITALIC :: 1
FT_STYLE_FLAG_BOLD :: 2

font_file_info :: proc(bytes: []u8, allocator := context.allocator) -> (Font_Info, bool) {
	SFNT_HEADER_SIZE :: 12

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

	return face_info(library, face, allocator)
}

@(private = "file")
face_info :: proc(
	library: ft.FT_Library,
	face: ft.FT_Face,
	allocator := context.allocator,
) -> (
	Font_Info,
	bool,
) {
	FT_FIXED_ONE :: 65536

	info: Font_Info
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

	os2_head: [8]u8
	os2_read_size := c.ulong(len(os2_head))
	os2_status := ft.FT_Load_Sfnt_Table(
		face,
		c.ulong(hb.hb_tag("OS/2")),
		0,
		raw_data(os2_head[:]),
		&os2_read_size,
	)
	if os2_status == 0 && os2_read_size >= 6 {
		weight_class := int(os2_head[4]) << 8 | int(os2_head[5])
		if weight_class >= 1 && weight_class <= 1000 {
			info.weight = weight_class
		}
	}
	info.width = 5
	if os2_status == 0 && os2_read_size >= 8 {
		info.width = int(os2_head[6]) << 8 | int(os2_head[7])
	}

	if face.face_flags & ft.FT_FACE_FLAG_MULTIPLE_MASTERS != 0 {
		variation: ^ft.FT_MM_Var
		if ft.FT_Get_MM_Var(face, &variation) == 0 {
			for i in 0 ..< int(variation.num_axis) {
				axis := &variation.axis[i]
				if axis.tag == c.ulong(hb.hb_tag("wght")) {
					info.variable = true
					info.wght = {
						f32(axis.minimum) / FT_FIXED_ONE,
						f32(axis.maximum) / FT_FIXED_ONE,
					}
					info.weight = int(f32(axis.def) / FT_FIXED_ONE)
				}
			}
			ft.FT_Done_MM_Var(library, variation)
		}
	}

	return info, true
}

// The faces of a font file on disk, one per font in a collection, read without loading the file.
font_faces :: proc(bytes: []u8, allocator := context.allocator) -> [dynamic]Font_Info {
	faces := make([dynamic]Font_Info, allocator)

	library: ft.FT_Library
	if ft.FT_Init_FreeType(&library) != 0 {
		return faces
	}
	defer ft.FT_Done_FreeType(library)

	count := 1
	for index := 0; index < count; index += 1 {
		face: ft.FT_Face
		if ft.FT_New_Memory_Face(
			   library,
			   raw_data(bytes),
			   c.long(len(bytes)),
			   c.long(index),
			   &face,
		   ) !=
		   0 {
			break
		}
		count = int(face.num_faces)
		info, ok := face_info(library, face, allocator)
		ft.FT_Done_Face(face)
		if ok {
			info.index = index
			append(&faces, info)
		}
	}

	return faces
}

// One font of a TrueType collection (.ttc) as a font file of its own.
collection_font :: proc(bytes: []u8, index: int, allocator := context.allocator) -> []u8 {
	read_u32 :: proc(bytes: []u8, at: int) -> int {
		if at + 4 > len(bytes) {
			return -1
		}
		return(
			int(bytes[at]) << 24 |
			int(bytes[at + 1]) << 16 |
			int(bytes[at + 2]) << 8 |
			int(bytes[at + 3]) \
		)
	}
	write_u32 :: proc(out: []u8, at: int, value: int) {
		out[at] = u8(value >> 24)
		out[at + 1] = u8(value >> 16)
		out[at + 2] = u8(value >> 8)
		out[at + 3] = u8(value)
	}

	if len(bytes) < 12 || string(bytes[:4]) != "ttcf" {
		return nil
	}
	font_count := read_u32(bytes, 8)
	if index < 0 || index >= font_count {
		return nil
	}

	start := read_u32(bytes, 12 + index * 4)
	if start < 0 || start + 12 > len(bytes) {
		return nil
	}
	table_count := int(bytes[start + 4]) << 8 | int(bytes[start + 5])
	header_size := 12 + table_count * 16
	if start + header_size > len(bytes) {
		return nil
	}

	total := header_size
	for i in 0 ..< table_count {
		record := start + 12 + i * 16
		offset := read_u32(bytes, record + 8)
		length := read_u32(bytes, record + 12)
		if offset < 0 || length < 0 || offset + length > len(bytes) {
			return nil
		}
		total += (length + 3) & ~int(3)
	}

	out := make([]u8, total, allocator)
	copy(out[:header_size], bytes[start:start + header_size])
	at := header_size
	for i in 0 ..< table_count {
		record := 12 + i * 16
		offset := read_u32(bytes, start + record + 8)
		length := read_u32(bytes, start + record + 12)
		copy(out[at:at + length], bytes[offset:offset + length])
		write_u32(out, record + 8, at)
		at += (length + 3) & ~int(3)
	}

	return out
}
