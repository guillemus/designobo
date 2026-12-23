package design

import "core:fmt"
import "core:strings"

// In a note's text a list item is a line that starts with a marker: a bullet, or a number and a
// dot, then spaces. The text keeps the marker's characters, so it reads as a list anywhere.

BULLET :: "•"

Line_Marker :: struct {
	// length is the marker's bytes, the spaces around it included; 0 for a line without one.
	length:  int,
	// indent is the bytes of white space before it, and tail the ones after it.
	indent:  int,
	tail:    int,
	ordered: bool,
	number:  int,
}

MAX_LINE_NUMBER_DIGITS :: 6

line_marker :: proc(line: string) -> Line_Marker {
	marker: Line_Marker
	at := 0
	for at < len(line) && (line[at] == ' ' || line[at] == '\t') {
		at += 1
	}
	marker.indent = at

	rest := line[at:]
	switch {
	case strings.has_prefix(rest, BULLET):
		at += len(BULLET)
	case strings.has_prefix(rest, "-") || strings.has_prefix(rest, "*"):
		at += 1
	case:
		digits := 0
		for digits < len(rest) && rest[digits] >= '0' && rest[digits] <= '9' {
			marker.number = marker.number * 10 + int(rest[digits] - '0')
			digits += 1
			if digits > MAX_LINE_NUMBER_DIGITS do return {}
		}
		if digits == 0 || digits == len(rest) || rest[digits] != '.' {
			return {}
		}

		marker.ordered = true
		at += digits + 1
	}

	tail_start := at
	for at < len(line) && line[at] == ' ' {
		at += 1
	}
	marker.tail = at - tail_start
	if marker.tail == 0 do return {}

	marker.length = at
	return marker
}

// line_marker_text is the marker of an item numbered number that looks like the one of line.
line_marker_text :: proc(
	line: string,
	marker: Line_Marker,
	number: int,
	allocator := context.allocator,
) -> string {
	if !marker.ordered do return strings.clone(line[:marker.length], allocator)

	return fmt.aprintf(
		"%s%d.%s",
		line[:marker.indent],
		number,
		line[marker.length - marker.tail:marker.length],
		allocator = allocator,
	)
}

// Headings in a note's text are lines of a size that is a multiple of the text's own.
HEADING_LEVELS :: 3
HEADING_WEIGHT :: 650
BOLD_WEIGHT :: 700

@(rodata)
HEADING_SCALES := [HEADING_LEVELS]f64{2.4, 1.7, 1.25}

// heading_size is a heading's font size in a text of base_size; level counts from 1.
heading_size :: proc(level: int, base_size: f64) -> f64 {
	scaled := HEADING_SCALES[clamp(level, 1, HEADING_LEVELS) - 1] * base_size
	return f64(int(scaled + 0.5))
}

// heading_level is the level of a heading of size in a text of base_size, 0 for body text.
heading_level :: proc(size, base_size: f64) -> int {
	for level in 1 ..= HEADING_LEVELS {
		if size == heading_size(level, base_size) do return level
	}

	return 0
}
