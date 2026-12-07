package renderer

import "core:strings"

// The bundled fonts, as file ids: Funnel Display (the app's own font) for that family, Inter for
// every other, each with the emoji font behind it.
FONT_UPRIGHT :: 0
FONT_ITALIC :: 1
FONT_EMOJI :: 2
FONT_FUNNEL :: 3

// The app's answer for other families (Google Fonts, installed fonts).
family_source: proc(
	family: string,
	weight: i32,
	italic: bool,
) -> (
	key: string,
	synth_italic: bool,
	ok: bool,
	loading: bool,
)

// loading: the family's file is being fetched, so no words; its style stays loading until it arrives.
families_resolve :: proc(request: Font_Request, words: ^[dynamic]u32) -> (loading: bool) {
	italic_flag: u32 = 0
	upright_or_italic: u32 = FONT_UPRIGHT
	if request.italic {
		italic_flag = 1
		upright_or_italic = FONT_ITALIC
	}

	is_emoji_family := strings.equal_fold(request.family, "Noto Color Emoji")
	is_funnel_family := strings.equal_fold(request.family, "Funnel Display")
	is_inter_family := strings.equal_fold(request.family, "Inter")
	is_default_family := strings.equal_fold(request.family, DEFAULT_FAMILY)
	has_own_file := family_source != nil && !is_inter_family && !is_default_family

	if is_emoji_family {
		append(words, 0, 0, 1, FONT_EMOJI, 0)
	} else if is_funnel_family {
		weight_word := transmute(u32)f32(clamp(request.weight, 300, 800))
		append(words, italic_flag, weight_word, 3, FONT_FUNNEL, 0, FONT_UPRIGHT, 0, FONT_EMOJI, 0)
	} else if has_own_file {
		key, synth_italic, ok, pending := family_source(
			request.family,
			request.weight,
			request.italic,
		)
		if pending do return true

		file: i32 = -1
		if ok do file = host_font_id(key)

		if file >= 0 {
			weight_word := transmute(u32)f32(clamp(request.weight, 1, 1000))
			synth_flag: u32 = 0
			if synth_italic do synth_flag = 1

			append(
				words,
				synth_flag,
				weight_word,
				3,
				u32(file),
				0,
				upright_or_italic,
				0,
				FONT_EMOJI,
				0,
			)
		}
	} else {
		weight_word := transmute(u32)f32(clamp(request.weight, 100, 900))
		append(words, 0, weight_word, 2, upright_or_italic, 0, FONT_EMOJI, 0)
	}

	return false
}
