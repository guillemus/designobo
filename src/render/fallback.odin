package renderer

// Font fallback: when the font a run asks for lacks a codepoint, Noto faces fill in, loaded on
// demand by the host like any other font (the server serves them from Google Fonts). The table
// maps Unicode blocks to the family that covers them; the shaper pushes the ones a paragraph needs
// as fallbacks of the requested font and, per grapheme, the first face that has it is used.

Han_Pref :: enum u8 {
	Simplified,
	Japanese,
	Korean,
}

Fallback_Range :: struct {
	lo, hi:   rune,
	families: []string,
}

LATIN :: []string{"Noto Sans"}
SYMBOLS :: []string{"Noto Sans Symbols", "Noto Sans Symbols 2", "Noto Sans Math"}
MATH :: []string{"Noto Sans Math", "Noto Sans Symbols 2", "Noto Sans Symbols"}

// Sorted by `lo`; the first range containing the codepoint wins.
FALLBACK_RANGES := [?]Fallback_Range {
	{0x0000, 0x052F, LATIN}, // Latin, Greek, Cyrillic
	{0x0530, 0x058F, {"Noto Sans Armenian"}},
	{0x0590, 0x05FF, {"Noto Sans Hebrew"}},
	{0x0600, 0x06FF, {"Noto Sans Arabic"}},
	{0x0700, 0x074F, {"Noto Sans Syriac"}},
	{0x0750, 0x077F, {"Noto Sans Arabic"}},
	{0x0780, 0x07BF, {"Noto Sans Thaana"}},
	{0x07C0, 0x07FF, {"Noto Sans NKo"}},
	{0x08A0, 0x08FF, {"Noto Sans Arabic"}},
	{0x0900, 0x097F, {"Noto Sans Devanagari"}},
	{0x0980, 0x09FF, {"Noto Sans Bengali"}},
	{0x0A00, 0x0A7F, {"Noto Sans Gurmukhi"}},
	{0x0A80, 0x0AFF, {"Noto Sans Gujarati"}},
	{0x0B00, 0x0B7F, {"Noto Sans Oriya"}},
	{0x0B80, 0x0BFF, {"Noto Sans Tamil"}},
	{0x0C00, 0x0C7F, {"Noto Sans Telugu"}},
	{0x0C80, 0x0CFF, {"Noto Sans Kannada"}},
	{0x0D00, 0x0D7F, {"Noto Sans Malayalam"}},
	{0x0D80, 0x0DFF, {"Noto Sans Sinhala"}},
	{0x0E00, 0x0E7F, {"Noto Sans Thai"}},
	{0x0E80, 0x0EFF, {"Noto Sans Lao"}},
	{0x0F00, 0x0FFF, {"Noto Serif Tibetan"}},
	{0x1000, 0x109F, {"Noto Sans Myanmar"}},
	{0x10A0, 0x10FF, {"Noto Sans Georgian"}},
	{0x1100, 0x11FF, {"Noto Sans KR"}},
	{0x1200, 0x139F, {"Noto Sans Ethiopic"}},
	{0x13A0, 0x13FF, {"Noto Sans Cherokee"}},
	{0x1400, 0x167F, {"Noto Sans Canadian Aboriginal"}},
	{0x1780, 0x17FF, {"Noto Sans Khmer"}},
	{0x1800, 0x18AF, {"Noto Sans Mongolian"}},
	{0x1C90, 0x1CBF, {"Noto Sans Georgian"}},
	{0x1D00, 0x1FFF, LATIN}, // phonetic extensions, Latin Extended Additional, Greek Extended
	{0x2000, 0x206F, LATIN}, // general punctuation
	{0x2070, 0x209F, LATIN},
	{0x20A0, 0x20CF, LATIN}, // currency
	{0x20D0, 0x20FF, SYMBOLS},
	{0x2100, 0x218F, LATIN}, // letterlike symbols, number forms
	{0x2190, 0x21FF, SYMBOLS}, // arrows
	{0x2200, 0x22FF, MATH},
	{0x2300, 0x23FF, SYMBOLS}, // miscellaneous technical
	{0x2400, 0x27BF, SYMBOLS}, // control pictures, box drawing, shapes, dingbats
	{0x27C0, 0x2AFF, MATH},
	{0x2B00, 0x2BFF, SYMBOLS},
	{0x2C00, 0x2DFF, LATIN},
	{0x2E00, 0x2E7F, LATIN},
	{0x2E80, 0x2FDF, {"Noto Sans SC"}}, // CJK radicals; the paragraph's Han preference replaces it
	{0x3000, 0x303F, {"Noto Sans SC"}}, // CJK punctuation
	{0x3040, 0x30FF, {"Noto Sans JP"}}, // kana
	{0x3100, 0x312F, {"Noto Sans TC"}}, // bopomofo
	{0x3130, 0x318F, {"Noto Sans KR"}}, // compatibility jamo
	{0x31F0, 0x31FF, {"Noto Sans JP"}},
	{0x3200, 0x4DBF, {"Noto Sans SC"}},
	{0x4E00, 0x9FFF, {"Noto Sans SC"}},
	{0xA000, 0xA4CF, {"Noto Sans Yi"}},
	{0xA8E0, 0xA8FF, {"Noto Sans Devanagari"}},
	{0xAC00, 0xD7FF, {"Noto Sans KR"}},
	{0xF900, 0xFAFF, {"Noto Sans SC"}},
	{0xFB1D, 0xFB4F, {"Noto Sans Hebrew"}},
	{0xFB50, 0xFDFF, {"Noto Sans Arabic"}},
	{0xFE70, 0xFEFF, {"Noto Sans Arabic"}},
	{0xFF00, 0xFFEF, {"Noto Sans SC"}}, // fullwidth forms
	{0x1F000, 0x1FAFF, {"Noto Emoji"}},
	{0x20000, 0x2FFFF, {"Noto Sans SC"}},
}

// Families that can show `codepoint`, best first. Han and CJK punctuation follow the paragraph's
// preference (kana makes it Japanese, Hangul Korean).
fallback_families :: proc(codepoint: rune, han: Han_Pref) -> []string {
	if is_emoji(codepoint) do return EMOJI_LIST[:]

	for fallback_range in FALLBACK_RANGES {
		if codepoint < fallback_range.lo do break

		if codepoint <= fallback_range.hi {
			is_han_family := fallback_range.families[0] == "Noto Sans SC"
			if han != .Simplified && is_han_family {
				if han == .Japanese {
					return JAPANESE_LIST[:]
				}

				return KOREAN_LIST[:]
			}

			return fallback_range.families
		}
	}

	return ANY_LIST[:]
}

@(private = "file")
EMOJI_LIST := [?]string{EMOJI_FAMILY, TEXT_EMOJI_FAMILY}
@(private = "file")
JAPANESE_LIST := [?]string{"Noto Sans JP"}
@(private = "file")
KOREAN_LIST := [?]string{"Noto Sans KR"}
@(private = "file")
ANY_LIST := [?]string{"Noto Sans", "Noto Sans Symbols 2", "Noto Sans Symbols", "Noto Sans Math"}

// Emoji come from the COLR v1 Noto Color Emoji (one weight, served by /fontfile like any family;
// colr.odin draws it). The monochrome Noto Emoji draws text presentation (VS15, U+FE0E) and
// anything the color font lacks.
EMOJI_FAMILY :: "Noto Color Emoji"
TEXT_EMOJI_FAMILY :: "Noto Emoji"

Presentation :: enum u8 {
	Default, // the fonts in fallback order
	Text, // VS15: monochrome before color
	Emoji, // VS16, skin tones, tag sequences: the color font before any other
}

// Like Chrome, which keeps the font-family order but honours explicit variation selectors.
grapheme_presentation :: proc(grapheme: string) -> Presentation {
	for codepoint in grapheme {
		switch codepoint {
		case 0xFE0E:
			return .Text
		case 0xFE0F, 0x1F3FB ..= 0x1F3FF, 0xE0020 ..= 0xE007F:
			return .Emoji
		}
	}
	return .Default
}

// Characters an emoji font may be the only one to have. The emoji fonts are asked for only
// for these, so a character no font covers does not download them.
may_be_emoji :: proc(codepoint: rune) -> bool {
	switch codepoint {
	case '#',
	     '*',
	     '0' ..=
	     '9',
	     0x00A9,
	     0x00AE,
	     0x203C,
	     0x2049,
	     0x2122,
	     0x2139,
	     0x2194 ..=
	     0x21AA,
	     0x2300 ..=
	     0x2BFF,
	     0x3030,
	     0x303D,
	     0x3297,
	     0x3299,
	     0x1F000 ..=
	     0x1FAFF:
		return true
	}
	return false
}

is_emoji :: proc(codepoint: rune) -> bool {
	switch codepoint {
	case 0x1F300 ..=
	     0x1F64F,
	     0x1F680 ..=
	     0x1F6FF,
	     0x1F900 ..=
	     0x1F9FF,
	     0x1FA70 ..=
	     0x1FAFF,
	     0x1F1E6 ..=
	     0x1F1FF:
		return true
	case 0x231A ..=
	     0x231B,
	     0x23E9 ..=
	     0x23EC,
	     0x23F0,
	     0x23F3,
	     0x25FD ..=
	     0x25FE,
	     0x2614 ..=
	     0x2615,
	     0x2648 ..=
	     0x2653,
	     0x267F,
	     0x2693,
	     0x26A1,
	     0x26AA ..=
	     0x26AB,
	     0x26BD ..=
	     0x26BE,
	     0x26C4 ..=
	     0x26C5,
	     0x26CE,
	     0x26D4,
	     0x26EA,
	     0x26F2 ..=
	     0x26F3,
	     0x26F5,
	     0x26FA,
	     0x26FD,
	     0x2705,
	     0x270A ..=
	     0x270B,
	     0x2728,
	     0x274C,
	     0x274E,
	     0x2753 ..=
	     0x2755,
	     0x2757,
	     0x2795 ..=
	     0x2797,
	     0x27B0,
	     0x27BF,
	     0x2B1B ..=
	     0x2B1C,
	     0x2B50,
	     0x2B55,
	     0x1F004,
	     0x1F0CF,
	     0x1F18E,
	     0x1F191 ..=
	     0x1F19A,
	     0x1F201,
	     0x1F21A,
	     0x1F22F,
	     0x1F232 ..=
	     0x1F236,
	     0x1F238 ..=
	     0x1F23A,
	     0x1F250 ..=
	     0x1F251:
		return true
	}
	return false
}

// Characters that shape to nothing visible: they stay in the glyph run (kb keeps them for
// cluster bookkeeping) with no advance.
is_invisible :: proc(codepoint: rune) -> bool {
	switch codepoint {
	case 0x00AD,
	     0x200B ..=
	     0x200F,
	     0x2028 ..=
	     0x202E,
	     0x2060 ..=
	     0x206F,
	     0xFE00 ..=
	     0xFE0F,
	     0xFEFF,
	     0xFFFC,
	     0xE0000 ..=
	     0xE0FFF:
		return true
	}
	return false
}
