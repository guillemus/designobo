package doui

import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

next_grapheme :: proc(text: string, offset: int) -> int {
	if offset >= len(text) {
		return len(text)
	}
	if text[offset] == '\n' {
		return offset + 1
	}

	iterator := utf8.decode_grapheme_iterator_make(text[offset:])
	grapheme, _, ok := utf8.decode_grapheme_iterate(&iterator)
	if !ok || len(grapheme) == 0 {
		return min(len(text), offset + 1)
	}

	grapheme_end := offset + len(grapheme)
	for k in offset ..< grapheme_end {
		if text[k] == '\n' {
			return max(k, offset + 1)
		}
	}
	return grapheme_end
}

prev_grapheme :: proc(text: string, offset: int) -> int {
	if offset <= 0 {
		return 0
	}
	if text[offset - 1] == '\n' {
		return offset - 1
	}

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
}

class_of :: proc(r: rune) -> Char_Class {
	if r == ' ' || r == '\t' || r == '\n' || unicode.is_space(r) {
		return .Space
	}
	if unicode.is_letter(r) || unicode.is_digit(r) || r == '_' || r == '\'' {
		return .Word
	}
	return .Punct
}

@(private)
rune_at :: proc(text: string, offset: int) -> (rune, int) {
	if offset >= len(text) {
		return 0, 0
	}
	return utf8.decode_rune_in_string(text[offset:])
}

@(private)
rune_before :: proc(text: string, offset: int) -> (rune, int) {
	if offset <= 0 {
		return 0, 0
	}
	return utf8.decode_last_rune_in_string(text[:offset])
}

word_right :: proc(text: string, offset: int) -> int {
	cursor := offset
	for cursor < len(text) {
		r, size := rune_at(text, cursor)
		if class_of(r) == .Word do break

		cursor += size
	}

	for cursor < len(text) {
		r, size := rune_at(text, cursor)
		if class_of(r) != .Word do break

		cursor += size
	}
	return cursor
}

word_left :: proc(text: string, offset: int) -> int {
	cursor := offset
	for cursor > 0 {
		r, size := rune_before(text, cursor)
		if class_of(r) == .Word do break

		cursor -= size
	}

	for cursor > 0 {
		r, size := rune_before(text, cursor)
		if class_of(r) != .Word do break

		cursor -= size
	}
	return cursor
}

word_at :: proc(text: string, offset: int) -> (int, int) {
	if len(text) == 0 {
		return 0, 0
	}

	at := min(offset, len(text))
	r, _ := rune_at(text, at)
	if at >= len(text) || r == '\n' {
		if at > 0 {
			previous_rune, previous_size := rune_before(text, at)
			if previous_rune == '\n' {
				return at, at
			}
			at -= previous_size
			r, _ = rune_at(text, at)
		} else {
			return 0, 0
		}
	}

	class := class_of(r)

	word_start := at
	for word_start > 0 {
		previous_rune, previous_size := rune_before(text, word_start)
		if previous_rune == '\n' || class_of(previous_rune) != class do break

		word_start -= previous_size
	}

	word_end := at
	for word_end < len(text) {
		next_rune, next_size := rune_at(text, word_end)
		if next_rune == '\n' || class_of(next_rune) != class do break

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
	line := text_layout.lines[line_idx]

	end := line.end
	if line.soft && end > line.start && is_break_space(text_layout.text[end - 1]) {
		end -= 1
	}
	return line.start, end
}

MASK_CHAR :: "•"

mask_text :: proc(ui: ^Context, text: string) -> string {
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

	r, _ := rune_at(text, cursor)
	class := class_of(r)
	if class != .Space {
		for cursor < len(text) {
			next_rune, size := rune_at(text, cursor)
			if class_of(next_rune) != class do break

			cursor += size
		}
	}

	for cursor < len(text) && text[cursor] != '\n' {
		next_rune, size := rune_at(text, cursor)
		if class_of(next_rune) != .Space do break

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
	if !strings.contains_rune(text, '\r') {
		return text
	}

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
