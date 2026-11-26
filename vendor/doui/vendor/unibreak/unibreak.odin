package unibreak

import "core:c"

LINEBREAK_MUSTBREAK :: 0
LINEBREAK_ALLOWBREAK :: 1
GRAPHEMEBREAK_BREAK :: 0

@(default_calling_convention = "c")
foreign _ {
	set_linebreaks_utf8 :: proc(s: [^]u8, len: c.size_t, lang: cstring, brks: [^]u8) ---
	set_graphemebreaks_utf8 :: proc(s: [^]u8, len: c.size_t, lang: cstring, brks: [^]u8) ---
	set_wordbreaks_utf8 :: proc(s: [^]u8, len: c.size_t, lang: cstring, brks: [^]u8) ---
}
