package renderer

import "core:c"

// SheenBidi (UAX #9 bidi levels, UAX #24 script runs) and libunibreak (UAX #14 line breaks,
// UAX #29 grapheme clusters and words), linking the static libraries lib/build.nu builds.
foreign import sheenbidi "../../build/lib/libsheenbidi.a"
foreign import unibreak "../../build/lib/libunibreak.a"

SB_Codepoint_Sequence :: struct {
	encoding: u32, // 0 = UTF-8
	buffer:   rawptr,
	length:   uint,
}

SB_Script_Agent :: struct {
	offset: uint,
	length: uint,
	script: u8,
}

SB_LEVEL_DEFAULT_LTR :: 0xFE

@(default_calling_convention = "c")
foreign sheenbidi {
	SBAlgorithmCreate :: proc(seq: ^SB_Codepoint_Sequence) -> rawptr ---
	SBAlgorithmRelease :: proc(algorithm: rawptr) ---
	SBAlgorithmCreateParagraph :: proc(algorithm: rawptr, offset, length: uint, base_level: u8) -> rawptr ---
	SBParagraphGetLength :: proc(paragraph: rawptr) -> uint ---
	SBParagraphGetBaseLevel :: proc(paragraph: rawptr) -> u8 ---
	SBParagraphGetLevelsPtr :: proc(paragraph: rawptr) -> [^]u8 ---
	SBParagraphRelease :: proc(paragraph: rawptr) ---
	SBScriptLocatorCreate :: proc() -> rawptr ---
	SBScriptLocatorLoadCodepoints :: proc(locator: rawptr, seq: ^SB_Codepoint_Sequence) ---
	SBScriptLocatorMoveNext :: proc(locator: rawptr) -> b8 ---
	SBScriptLocatorGetAgent :: proc(locator: rawptr) -> ^SB_Script_Agent ---
	SBScriptGetUnicodeTag :: proc(script: u8) -> u32 ---
}

LINEBREAK_MUSTBREAK :: 0
LINEBREAK_ALLOWBREAK :: 1
GRAPHEMEBREAK_BREAK :: 0

@(default_calling_convention = "c")
foreign unibreak {
	set_linebreaks_utf8 :: proc(s: [^]u8, len: c.size_t, lang: cstring, brks: [^]u8) ---
	set_graphemebreaks_utf8 :: proc(s: [^]u8, len: c.size_t, lang: cstring, brks: [^]u8) ---
	set_wordbreaks_utf8 :: proc(s: [^]u8, len: c.size_t, lang: cstring, brks: [^]u8) ---
}
