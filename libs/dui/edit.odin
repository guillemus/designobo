package dui

import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

next_grapheme :: proc(text: string, offset: int) -> int {
	if offset >= len(text) do return len(text)
	if text[offset] == '\n' do return offset + 1

	// An ASCII character before another is a grapheme of its own, but for CR LF.
	ascii_pair := text[offset] < 0x80 && (offset + 1 == len(text) || text[offset + 1] < 0x80)
	if ascii_pair && text[offset] != '\r' {
		when DUI_ASSERTS {
			iterator := utf8.decode_grapheme_iterator_make(text[offset:])
			grapheme, _, _ := utf8.decode_grapheme_iterate(&iterator)
			invariant(len(grapheme) == 1, "dui: an ASCII character joins the next in a grapheme")
		}
		return offset + 1
	}

	iterator := utf8.decode_grapheme_iterator_make(text[offset:])
	grapheme, _, ok := utf8.decode_grapheme_iterate(&iterator)
	if !ok || len(grapheme) == 0 {
		return min(len(text), offset + 1)
	}

	grapheme_end := offset + len(grapheme)
	for k in offset ..< grapheme_end {
		if text[k] == '\n' do return max(k, offset + 1)
	}
	return grapheme_end
}

prev_grapheme :: proc(text: string, offset: int) -> int {
	if offset <= 0 do return 0
	if text[offset - 1] == '\n' do return offset - 1

	line_start := offset - 1
	for line_start > 0 && text[line_start - 1] != '\n' {
		line_start -= 1
	}

	last := line_start
	cursor := line_start
	for cursor < offset {
		next := next_grapheme(text, cursor)
		if next >= offset do break

		last = next
		cursor = next
	}
	return last
}

Char_Class :: enum u8 {
	Space,
	Word,
	Punct,
	Han,
	Hiragana,
	Katakana,
}

class_of :: proc(r: rune) -> Char_Class {
	switch {
	case r == ' ' || r == '\t' || r == '\n' || unicode.is_space(r):
		return .Space
	case r >= 0x3040 && r <= 0x309f:
		return .Hiragana
	case (r >= 0x30a0 && r <= 0x30ff) || (r >= 0xff66 && r <= 0xff9f):
		return .Katakana
	case (r >= 0x3400 && r <= 0x4dbf) ||
	     (r >= 0x4e00 && r <= 0x9fff) ||
	     (r >= 0xf900 && r <= 0xfaff) ||
	     (r >= 0x20000 && r <= 0x3134f):
		return .Han
	case unicode.is_letter(r) || unicode.is_digit(r) || r == '_' || unicode.is_combining(r):
		return .Word
	}
	return .Punct
}

// Like class_of, but an apostrophe or period between letters, or a comma between digits, joins the word (UAX #29).
// Double-click passes dots = false: on mac it splits a.b at the dot while word moves skip it.
class_at :: proc(text: string, offset: int, dots := true) -> Char_Class {
	codepoint, size := rune_at(text, offset)
	class := class_of(codepoint)
	if class != .Punct do return class

	joins :=
		codepoint == '\'' || codepoint == 0x2019 || codepoint == ',' || (dots && codepoint == '.')
	if !joins do return class

	before, _ := rune_before(text, offset)
	after, _ := rune_at(text, offset + size)
	if codepoint == ',' {
		if unicode.is_digit(before) && unicode.is_digit(after) {
			return .Word
		}
		return class
	}
	if class_of(before) == .Word && class_of(after) == .Word {
		return .Word
	}
	return class
}

@(private)
is_word_class :: proc(class: Char_Class) -> bool {
	return class != .Space && class != .Punct
}

// Han and kana are one word stop per character for word moves; double-click groups them by script.
@(private)
is_cjk_class :: proc(class: Char_Class) -> bool {
	return class == .Han || class == .Hiragana || class == .Katakana
}

@(private)
rune_at :: proc(text: string, offset: int) -> (rune, int) {
	if offset >= len(text) do return 0, 0

	return utf8.decode_rune_in_string(text[offset:])
}

@(private)
rune_before :: proc(text: string, offset: int) -> (rune, int) {
	if offset <= 0 do return 0, 0

	return utf8.decode_last_rune_in_string(text[:offset])
}

word_right :: proc(text: string, offset: int) -> int {
	cursor := offset
	for cursor < len(text) {
		if is_word_class(class_at(text, cursor)) do break

		_, size := rune_at(text, cursor)
		cursor += size
	}

	if cursor < len(text) && is_cjk_class(class_at(text, cursor)) {
		_, size := rune_at(text, cursor)
		return cursor + size
	}
	for cursor < len(text) {
		if class_at(text, cursor) != .Word do break

		_, size := rune_at(text, cursor)
		cursor += size
	}
	return cursor
}

word_left :: proc(text: string, offset: int) -> int {
	cursor := offset
	for cursor > 0 {
		_, size := rune_before(text, cursor)
		if is_word_class(class_at(text, cursor - size)) do break

		cursor -= size
	}

	if cursor > 0 {
		_, size := rune_before(text, cursor)
		if is_cjk_class(class_at(text, cursor - size)) {
			return cursor - size
		}
	}
	for cursor > 0 {
		_, size := rune_before(text, cursor)
		if class_at(text, cursor - size) != .Word do break

		cursor -= size
	}
	return cursor
}

word_at :: proc(text: string, offset: int) -> (int, int) {
	if len(text) == 0 do return 0, 0

	at := min(offset, len(text))
	r, _ := rune_at(text, at)
	if at >= len(text) || r == '\n' {
		if at > 0 {
			previous_rune, previous_size := rune_before(text, at)
			if previous_rune == '\n' do return at, at

			at -= previous_size
			r, _ = rune_at(text, at)
		} else {
			return 0, 0
		}
	}

	class := class_at(text, at, false)

	word_start := at
	for word_start > 0 {
		previous_rune, previous_size := rune_before(text, word_start)
		if previous_rune == '\n' || class_at(text, word_start - previous_size, false) != class {
			break
		}

		word_start -= previous_size
	}

	word_end := at
	for word_end < len(text) {
		next_rune, next_size := rune_at(text, word_end)
		if next_rune == '\n' || class_at(text, word_end, false) != class {
			break
		}

		word_end += next_size
	}
	return word_start, word_end
}

para_start :: proc(text: string, offset: int) -> int {
	cursor := min(offset, len(text))
	for cursor > 0 && text[cursor - 1] != '\n' {
		cursor -= 1
	}
	return cursor
}

para_end :: proc(text: string, offset: int) -> int {
	cursor := max(0, offset)
	for cursor < len(text) && text[cursor] != '\n' {
		cursor += 1
	}
	return cursor
}

visual_line_bounds :: proc(text_layout: ^Text_Layout, head: int, upstream := false) -> (int, int) {
	line_idx := line_of_affine(text_layout, head, upstream)
	line := line_at(text_layout, line_idx)
	invariant(line.start <= head && head <= line.end, "dui: the caret is outside its visual line")

	end := line.end
	if line.soft && end > line.start && is_break_space(text_layout.text[end - 1]) {
		end -= 1
	}
	return line.start, end
}

MASK_CHAR :: "•"

mask_text :: proc(ui: ^UI, text: string) -> string {
	builder := strings.builder_make(ui.temp)
	for offset := 0; offset < len(text); offset = next_grapheme(text, offset) {
		strings.write_string(&builder, MASK_CHAR)
	}
	return strings.to_string(builder)
}

mask_offset :: proc(text: string, offset: int) -> int {
	grapheme_count := 0
	for cursor := 0; cursor < offset && cursor < len(text); cursor = next_grapheme(text, cursor) {
		grapheme_count += 1
	}
	return grapheme_count * len(MASK_CHAR)
}

unmask_offset :: proc(text: string, masked_offset: int) -> int {
	cursor := 0
	for _ in 0 ..< masked_offset / len(MASK_CHAR) {
		if cursor >= len(text) do break

		cursor = next_grapheme(text, cursor)
	}
	return cursor
}

buf_replace :: proc(buf: ^[dynamic]u8, lo, hi: int, insert: string) {
	old_len := len(buf)
	invariant(lo >= 0 && lo <= hi && hi <= old_len, "dui: text replacement range is out of bounds")
	delta := len(insert) - (hi - lo)
	if delta > 0 {
		resize(buf, old_len + delta)
		copy(buf[hi + delta:], buf[hi:old_len])
	} else if delta < 0 {
		copy(buf[hi + delta:], buf[hi:old_len])
		resize(buf, old_len + delta)
	}
	copy(buf[lo:], insert)
}

@(private)
word_next_start :: proc(text: string, offset: int) -> int {
	cursor := offset
	if cursor < len(text) && text[cursor] == '\n' {
		return cursor + 1
	}

	class := class_at(text, cursor)
	if class != .Space {
		for cursor < len(text) {
			_, size := rune_at(text, cursor)
			if class_at(text, cursor) != class do break

			cursor += size
		}
	}

	for cursor < len(text) && text[cursor] != '\n' {
		_, size := rune_at(text, cursor)
		if class_at(text, cursor) != .Space do break

		cursor += size
	}
	return cursor
}

@(private)
rune_floor :: proc(text: string, offset: int) -> int {
	at := clamp(offset, 0, len(text))
	for at > 0 && at < len(text) && (text[at] & 0xC0) == 0x80 {
		at -= 1
	}
	return at
}

@(private)
utf16_len :: proc(text: string) -> int {
	count := 0
	for codepoint in text {
		units := 1
		if codepoint >= 0x10000 {
			units = 2
		}
		count += units
	}
	return count
}

// The longest run of whole graphemes that fits in units UTF-16 code units.
@(private)
utf16_prefix :: proc(text: string, units: int) -> string {
	offset := 0
	used := 0
	for offset < len(text) {
		next := next_grapheme(text, offset)
		used += utf16_len(text[offset:next])
		if used > units do break

		offset = next
	}
	return text[:offset]
}

// Text as dui's fields take it in: CRLF and CR become LF, other control characters except tab go.
clean_text :: proc(text: string, allocator := context.temp_allocator) -> string {
	return strip_controls(normalize_newlines(text, allocator), allocator)
}

// Drops NUL and other control characters; keeps tab and newline.
@(private)
strip_controls :: proc(text: string, allocator := context.temp_allocator) -> string {
	clean := true
	for codepoint in text {
		if is_stripped_control(codepoint) {
			clean = false
			break
		}
	}
	if clean do return text

	builder := strings.builder_make(0, len(text), allocator)
	for codepoint in text {
		if !is_stripped_control(codepoint) {
			strings.write_rune(&builder, codepoint)
		}
	}
	return strings.to_string(builder)
}

@(private)
is_stripped_control :: proc(codepoint: rune) -> bool {
	return (codepoint < 0x20 && codepoint != '\n' && codepoint != '\t') || codepoint == 0x7f
}

// Plain text of an HTML clipboard fragment: tags dropped, block breaks kept, common entities decoded.
html_to_text :: proc(html: string, allocator := context.allocator) -> string {
	builder := strings.builder_make(0, len(html), allocator)
	byte_idx := 0
	skip_until := ""
	for byte_idx < len(html) {
		char := html[byte_idx]
		if char == '<' {
			end := strings.index_byte(html[byte_idx:], '>')
			if end < 0 do break

			tag := strings.to_lower(html[byte_idx + 1:byte_idx + end], context.temp_allocator)
			name := tag
			if space := strings.index_any(name, " \t\n/"); space > 0 {
				name = name[:space]
			}
			byte_idx += end + 1
			if skip_until != "" {
				if name == skip_until {
					skip_until = ""
				}
				continue
			}
			switch name {
			case "script", "style", "head":
				skip_until = strings.concatenate({"/", name}, context.temp_allocator)
			case "br", "/p", "/div", "/li", "/tr", "/h1", "/h2", "/h3", "/h4", "/h5", "/h6":
				strings.write_byte(&builder, '\n')
			}
			continue
		}
		if skip_until != "" {
			byte_idx += 1
			continue
		}
		if char == '&' {
			semi := strings.index_byte(html[byte_idx:], ';')
			if semi > 0 && semi < 10 {
				entity := html[byte_idx + 1:byte_idx + semi]
				decoded := ""
				switch entity {
				case "amp":
					decoded = "&"
				case "lt":
					decoded = "<"
				case "gt":
					decoded = ">"
				case "quot":
					decoded = "\""
				case "apos", "#39":
					decoded = "'"
				case "nbsp":
					decoded = " "
				}
				if decoded != "" {
					strings.write_string(&builder, decoded)
					byte_idx += semi + 1
					continue
				}
			}
		}
		if char == '\r' || char == '\n' || char == '\t' {
			char = ' '
		}
		strings.write_byte(&builder, char)
		byte_idx += 1
	}
	return strings.trim_space(strings.to_string(builder))
}

@(private)
grapheme_count :: proc(text: string) -> int {
	count := 0
	for offset := 0; offset < len(text); offset = next_grapheme(text, offset) {
		count += 1
	}
	return count
}

@(private)
grapheme_prefix :: proc(text: string, count: int) -> string {
	offset := 0
	for _ in 0 ..< count {
		if offset >= len(text) do break

		offset = next_grapheme(text, offset)
	}
	return text[:offset]
}

@(private)
normalize_newlines :: proc(text: string, allocator := context.temp_allocator) -> string {
	if !strings.contains_rune(text, '\r') do return text

	builder := strings.builder_make(0, len(text), allocator)
	for i := 0; i < len(text); i += 1 {
		if text[i] != '\r' {
			strings.write_byte(&builder, text[i])
			continue
		}
		strings.write_byte(&builder, '\n')
		if i + 1 < len(text) && text[i + 1] == '\n' {
			i += 1
		}
	}
	return strings.to_string(builder)
}

// Latin letters and the letter left after removing their last combining mark (NFD minus one mark).
@(private)
LATIN_DECOMPOSE := [?][2]u16 {
	{0xC0, 0x41},
	{0xC1, 0x41},
	{0xC2, 0x41},
	{0xC3, 0x41},
	{0xC4, 0x41},
	{0xC5, 0x41},
	{0xC7, 0x43},
	{0xC8, 0x45},
	{0xC9, 0x45},
	{0xCA, 0x45},
	{0xCB, 0x45},
	{0xCC, 0x49},
	{0xCD, 0x49},
	{0xCE, 0x49},
	{0xCF, 0x49},
	{0xD1, 0x4E},
	{0xD2, 0x4F},
	{0xD3, 0x4F},
	{0xD4, 0x4F},
	{0xD5, 0x4F},
	{0xD6, 0x4F},
	{0xD9, 0x55},
	{0xDA, 0x55},
	{0xDB, 0x55},
	{0xDC, 0x55},
	{0xDD, 0x59},
	{0xE0, 0x61},
	{0xE1, 0x61},
	{0xE2, 0x61},
	{0xE3, 0x61},
	{0xE4, 0x61},
	{0xE5, 0x61},
	{0xE7, 0x63},
	{0xE8, 0x65},
	{0xE9, 0x65},
	{0xEA, 0x65},
	{0xEB, 0x65},
	{0xEC, 0x69},
	{0xED, 0x69},
	{0xEE, 0x69},
	{0xEF, 0x69},
	{0xF1, 0x6E},
	{0xF2, 0x6F},
	{0xF3, 0x6F},
	{0xF4, 0x6F},
	{0xF5, 0x6F},
	{0xF6, 0x6F},
	{0xF9, 0x75},
	{0xFA, 0x75},
	{0xFB, 0x75},
	{0xFC, 0x75},
	{0xFD, 0x79},
	{0xFF, 0x79},
	{0x100, 0x41},
	{0x101, 0x61},
	{0x102, 0x41},
	{0x103, 0x61},
	{0x104, 0x41},
	{0x105, 0x61},
	{0x106, 0x43},
	{0x107, 0x63},
	{0x108, 0x43},
	{0x109, 0x63},
	{0x10A, 0x43},
	{0x10B, 0x63},
	{0x10C, 0x43},
	{0x10D, 0x63},
	{0x10E, 0x44},
	{0x10F, 0x64},
	{0x112, 0x45},
	{0x113, 0x65},
	{0x114, 0x45},
	{0x115, 0x65},
	{0x116, 0x45},
	{0x117, 0x65},
	{0x118, 0x45},
	{0x119, 0x65},
	{0x11A, 0x45},
	{0x11B, 0x65},
	{0x11C, 0x47},
	{0x11D, 0x67},
	{0x11E, 0x47},
	{0x11F, 0x67},
	{0x120, 0x47},
	{0x121, 0x67},
	{0x122, 0x47},
	{0x123, 0x67},
	{0x124, 0x48},
	{0x125, 0x68},
	{0x128, 0x49},
	{0x129, 0x69},
	{0x12A, 0x49},
	{0x12B, 0x69},
	{0x12C, 0x49},
	{0x12D, 0x69},
	{0x12E, 0x49},
	{0x12F, 0x69},
	{0x130, 0x49},
	{0x134, 0x4A},
	{0x135, 0x6A},
	{0x136, 0x4B},
	{0x137, 0x6B},
	{0x139, 0x4C},
	{0x13A, 0x6C},
	{0x13B, 0x4C},
	{0x13C, 0x6C},
	{0x13D, 0x4C},
	{0x13E, 0x6C},
	{0x143, 0x4E},
	{0x144, 0x6E},
	{0x145, 0x4E},
	{0x146, 0x6E},
	{0x147, 0x4E},
	{0x148, 0x6E},
	{0x14C, 0x4F},
	{0x14D, 0x6F},
	{0x14E, 0x4F},
	{0x14F, 0x6F},
	{0x150, 0x4F},
	{0x151, 0x6F},
	{0x154, 0x52},
	{0x155, 0x72},
	{0x156, 0x52},
	{0x157, 0x72},
	{0x158, 0x52},
	{0x159, 0x72},
	{0x15A, 0x53},
	{0x15B, 0x73},
	{0x15C, 0x53},
	{0x15D, 0x73},
	{0x15E, 0x53},
	{0x15F, 0x73},
	{0x160, 0x53},
	{0x161, 0x73},
	{0x162, 0x54},
	{0x163, 0x74},
	{0x164, 0x54},
	{0x165, 0x74},
	{0x168, 0x55},
	{0x169, 0x75},
	{0x16A, 0x55},
	{0x16B, 0x75},
	{0x16C, 0x55},
	{0x16D, 0x75},
	{0x16E, 0x55},
	{0x16F, 0x75},
	{0x170, 0x55},
	{0x171, 0x75},
	{0x172, 0x55},
	{0x173, 0x75},
	{0x174, 0x57},
	{0x175, 0x77},
	{0x176, 0x59},
	{0x177, 0x79},
	{0x178, 0x59},
	{0x179, 0x5A},
	{0x17A, 0x7A},
	{0x17B, 0x5A},
	{0x17C, 0x7A},
	{0x17D, 0x5A},
	{0x17E, 0x7A},
	{0x1A0, 0x4F},
	{0x1A1, 0x6F},
	{0x1AF, 0x55},
	{0x1B0, 0x75},
	{0x1CD, 0x41},
	{0x1CE, 0x61},
	{0x1CF, 0x49},
	{0x1D0, 0x69},
	{0x1D1, 0x4F},
	{0x1D2, 0x6F},
	{0x1D3, 0x55},
	{0x1D4, 0x75},
	{0x1D5, 0xDC},
	{0x1D6, 0xFC},
	{0x1D7, 0xDC},
	{0x1D8, 0xFC},
	{0x1D9, 0xDC},
	{0x1DA, 0xFC},
	{0x1DB, 0xDC},
	{0x1DC, 0xFC},
	{0x1DE, 0xC4},
	{0x1DF, 0xE4},
	{0x1E0, 0x226},
	{0x1E1, 0x227},
	{0x1E2, 0xC6},
	{0x1E3, 0xE6},
	{0x1E6, 0x47},
	{0x1E7, 0x67},
	{0x1E8, 0x4B},
	{0x1E9, 0x6B},
	{0x1EA, 0x4F},
	{0x1EB, 0x6F},
	{0x1EC, 0x1EA},
	{0x1ED, 0x1EB},
	{0x1EE, 0x1B7},
	{0x1EF, 0x292},
	{0x1F0, 0x6A},
	{0x1F4, 0x47},
	{0x1F5, 0x67},
	{0x1F8, 0x4E},
	{0x1F9, 0x6E},
	{0x1FA, 0xC5},
	{0x1FB, 0xE5},
	{0x1FC, 0xC6},
	{0x1FD, 0xE6},
	{0x1FE, 0xD8},
	{0x1FF, 0xF8},
	{0x200, 0x41},
	{0x201, 0x61},
	{0x202, 0x41},
	{0x203, 0x61},
	{0x204, 0x45},
	{0x205, 0x65},
	{0x206, 0x45},
	{0x207, 0x65},
	{0x208, 0x49},
	{0x209, 0x69},
	{0x20A, 0x49},
	{0x20B, 0x69},
	{0x20C, 0x4F},
	{0x20D, 0x6F},
	{0x20E, 0x4F},
	{0x20F, 0x6F},
	{0x210, 0x52},
	{0x211, 0x72},
	{0x212, 0x52},
	{0x213, 0x72},
	{0x214, 0x55},
	{0x215, 0x75},
	{0x216, 0x55},
	{0x217, 0x75},
	{0x218, 0x53},
	{0x219, 0x73},
	{0x21A, 0x54},
	{0x21B, 0x74},
	{0x21E, 0x48},
	{0x21F, 0x68},
	{0x226, 0x41},
	{0x227, 0x61},
	{0x228, 0x45},
	{0x229, 0x65},
	{0x22A, 0xD6},
	{0x22B, 0xF6},
	{0x22C, 0xD5},
	{0x22D, 0xF5},
	{0x22E, 0x4F},
	{0x22F, 0x6F},
	{0x230, 0x22E},
	{0x231, 0x22F},
	{0x232, 0x59},
	{0x233, 0x79},
}

@(private)
decompose_last :: proc(codepoint: rune) -> (rune, bool) {
	for pair in LATIN_DECOMPOSE {
		if rune(pair[0]) == codepoint {
			return rune(pair[1]), true
		}
	}
	return codepoint, false
}
