package renderer

import "base:intrinsics"
import "base:runtime"
import "core:c"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
import hb "libs:dui/libs/harfbuzz"
import sb "libs:dui/libs/sheenbidi"
import "libs:dui/libs/unibreak"

// Shaping one paragraph (text between hard breaks) at a time: libunibreak finds line break
// opportunities (UAX #14) and grapheme clusters (UAX #29), SheenBidi the bidi levels (UAX #9) and
// script runs (UAX #24), each grapheme gets the first font of its span's fallback list that covers
// it, and HarfBuzz shapes every run of one font, level and script with the paragraph as context
// (ligatures, kerning, mark positioning, Arabic joining, Indic reordering). The result is the
// paragraph's glyphs in logical order with everything line layout needs, in em units, so it does
// not depend on the font size or the box width and is cached across layouts.

Shaped_Flag :: enum u8 {
	Space, // collapsible blank: hangs at line ends
	Break_Before, // a line may break before this glyph (UAX #14)
	Grapheme_Start, // first glyph of a user-perceived character (letter spacing goes after the last)
	Hidden, // nothing to draw (control characters, tabs, a glyph whose fallback is still loading)
	Word_Sep, // a space or no-break space: word-spacing goes after it
	Object, // U+FFFC, where an atomic inline sits: as wide as it (Atom)
}
Shaped_Flags :: bit_set[Shaped_Flag;u8]

Shaped_Glyph :: struct {
	id:                 u32, // glyph index in `font`
	cluster:            u32, // byte offset in the paragraph of the glyph's first codepoint
	advance:            f32, // em
	offset_x, offset_y: f32, // em, offset_y up
	font:               u16,
	level:              u8, // bidi embedding level: even is left to right
	flags:              Shaped_Flags,
}

// A paragraph's glyphs live in Shaper.pool.
Shaped :: struct {
	first, count: u32,
	base_level:   u8, // 1 when the paragraph is right to left
	pending:      bool, // a fallback font is still loading: glyphs that need it are hidden
}

Text_Dir :: enum u8 {
	Auto, // from the first strong character, like dir="auto"
	Ltr,
	Rtl,
}

// A byte range of the paragraph shaped with one font.
Shape_Run :: struct {
	from, to: int,
	font:     int,
	features: u16,
}

Shaper :: struct {
	buffer:       hb.Hb_Buffer,
	scripts:      rawptr, // SheenBidi script locator
	cache:        map[u64]Shaped,
	pool:         [dynamic]Shaped_Glyph,
	// Scratch, per byte of the paragraph: BF_* bits of the character starting there, its bidi
	// level, script and font.
	char_flags:   [dynamic]u8,
	levels:       [dynamic]u8,
	script:       [dynamic]u32,
	font:         [dynamic]i32,
	breaks:       [dynamic]u8,
	run:          [dynamic]Shaped_Glyph,
	families:     [dynamic]int, // a span's fallback fonts, best first
	features:     [dynamic]hb.Hb_Feature, // the paragraph's features, by byte range
	// Interned OpenType feature sets of text and spans; 0 is none.
	feature_sets: [dynamic][]hb.Hb_Feature,
	feature_ids:  map[string]u16,
}

BF_SOFT :: 1 // a line may break before the character (UAX #14)
BF_GRAPHEME :: 2 // the character starts a user-perceived character
BF_HIDDEN :: 4 // no loaded font covers the character yet

SHAPE_POOL_MAX :: 600_000 // glyphs; the cache restarts empty past this at the next frame

shaper_init :: proc(shaper: ^Shaper, allocator: runtime.Allocator) {
	shaping_only()

	shaper.buffer = hb.hb_buffer_create()
	shaper.scripts = sb.SBScriptLocatorCreate()

	shaper.cache = make(map[u64]Shaped, 1024, allocator)
	shaper.pool = make([dynamic]Shaped_Glyph, 0, 1 << 14, allocator)

	byte_arrays := []^[dynamic]u8{&shaper.char_flags, &shaper.levels, &shaper.breaks}
	for byte_array in byte_arrays {
		byte_array^ = make([dynamic]u8, 0, 256, allocator)
	}

	shaper.script = make([dynamic]u32, 0, 256, allocator)
	shaper.font = make([dynamic]i32, 0, 256, allocator)
	shaper.run = make([dynamic]Shaped_Glyph, 0, 256, allocator)
	shaper.families = make([dynamic]int, 0, 16, allocator)
	shaper.features = make([dynamic]hb.Hb_Feature, 0, 16, allocator)
	shaper.feature_sets = make([dynamic][]hb.Hb_Feature, 0, 16, allocator)
	append(&shaper.feature_sets, nil)
	shaper.feature_ids = make(map[string]u16, 16, allocator)
}

// Interns features as the document writes them, "tnum cv11=2 liga=0", for Node.features and
// Span.features. Sets are few and never freed, so their ids can key the shape cache.
feature_intern :: proc(text: string) -> u16 {
	shaper := &state.shaper
	if text == "" do return 0

	if id, ok := shaper.feature_ids[text]; ok {
		return id
	}

	fonts_learn_begin()
	defer fonts_write_end()

	if len(shaper.feature_sets) > int(max(u16)) {
		return 0
	}

	set := make([dynamic]hb.Hb_Feature, 0, 4, state.allocator)
	rest := text

	for part in strings.fields_iterator(&rest) {
		tag, _, value := strings.partition(part, "=")
		if len(tag) != 4 do continue

		feature_value: u32 = 1
		if value != "" {
			parsed := strconv.parse_uint(value, 10) or_continue

			feature_value = u32(parsed)
		}

		feature := hb.Hb_Feature{hb.hb_tag(tag), feature_value, 0, max(u32)}
		append(&set, feature)
	}

	id := u16(len(shaper.feature_sets))
	append(&shaper.feature_sets, set[:])
	shaper.feature_ids[strings.clone(text, state.allocator)] = id
	return id
}

shape_cache_clear :: proc() {
	clear(&state.shaper.cache)
	clear(&state.shaper.pool)
}

shape_cache_trim :: proc() {
	if len(state.shaper.pool) > SHAPE_POOL_MAX {
		shape_cache_clear()
	}
}

shaped_glyphs :: #force_inline proc(shaped: Shaped) -> []Shaped_Glyph {
	return shaper_here().pool[shaped.first:][:shaped.count]
}

// XXH64 constants and round; the final avalanche makes the key's distribution as strong as any
// 64-bit hash, so collisions stay improbable.
@(private = "file")
XXH_P1 :: 11400714785074694791

@(private = "file")
XXH_P2 :: 14029467366897019727

@(private = "file")
XXH_P3 :: 1609587929392839161

@(private = "file")
XXH_P4 :: 9650029242287828579

@(private = "file")
XXH_P5 :: 2870177450012600261

@(private = "file")
xxh_round :: #force_inline proc(acc, input: u64) -> u64 {
	h := acc + input * XXH_P2
	h = (h << 31) | (h >> 33)
	return h * XXH_P1
}

shape_key :: proc(
	text: string,
	runs: []Shape_Run,
	no_ligatures: bool,
	direction: Text_Dir,
) -> u64 {
	hash := XXH_P5 ~ (u64(len(text)) + XXH_P5)

	text_bytes := transmute([]u8)text
	i := 0
	for ; i + 8 <= len(text_bytes); i += 8 {
		word := intrinsics.unaligned_load((^u64)(&text_bytes[i]))
		hash = xxh_round(hash, word)
	}

	if i < len(text_bytes) {
		tail: u64
		shift: u64
		for ; i < len(text_bytes); i += 1 {
			tail |= u64(text_bytes[i]) << shift
			shift += 8
		}

		hash = xxh_round(hash, tail)
	}

	hash = xxh_round(hash, u64(len(runs)) * XXH_P4)
	for run in runs {
		hash = xxh_round(hash, u64(run.from) << 32 | u64(run.font))
		hash = xxh_round(hash, u64(run.features))
	}

	hash = xxh_round(hash, u64(direction) << 1 | u64(no_ligatures))
	hash ~= hash >> 33
	hash *= XXH_P2
	hash ~= hash >> 29
	hash *= XXH_P3
	hash ~= hash >> 32
	return hash
}

// shaper_forget_pending drops the paragraphs that were waiting for a font.
shaper_forget_pending :: proc(shaper: ^Shaper) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	stale := make([dynamic]u64, 0, 16, context.temp_allocator)

	for key, shaped in shaper.cache {
		if shaped.pending do append(&stale, key)
	}

	for key in stale {
		delete_key(&shaper.cache, key)
	}
}

// Shapes one paragraph. `runs` cover `text` from byte 0 to its end without gaps.
shape_paragraph :: proc(
	text: string,
	runs: []Shape_Run,
	no_ligatures: bool,
	direction: Text_Dir,
) -> Shaped {
	fonts_read()

	shaper := shaper_here()
	key := shape_key(text, runs, no_ligatures, direction)
	if cached, ok := shaper.cache[key]; ok {
		return cached
	}

	shaping_begin()
	defer shaping_end()

	result := Shaped {
		first = u32(len(shaper.pool)),
	}

	text_len := len(text)

	byte_arrays := []^[dynamic]u8{&shaper.char_flags, &shaper.levels, &shaper.breaks}
	for byte_array in byte_arrays {
		resize(byte_array, text_len + 1)
	}

	resize(&shaper.script, text_len + 1)
	resize(&shaper.font, text_len + 1)

	if text_len == 0 {
		shaper.cache[key] = result
		return result
	}

	bytes := raw_data(text)

	// Breaks: libunibreak marks the opportunity after each character's last byte.
	unibreak.set_linebreaks_utf8(bytes, c.size_t(text_len), nil, raw_data(shaper.breaks))

	for &char_flag in shaper.char_flags[:text_len] {
		char_flag = 0
	}

	for _, offset in text {
		if offset == 0 do continue

		break_after := shaper.breaks[offset - 1]
		if break_after == unibreak.LINEBREAK_ALLOWBREAK ||
		   break_after == unibreak.LINEBREAK_MUSTBREAK {
			shaper.char_flags[offset] |= BF_SOFT
		}
	}

	unibreak.set_graphemebreaks_utf8(bytes, c.size_t(text_len), nil, raw_data(shaper.breaks))
	for _, offset in text {
		if offset == 0 || shaper.breaks[offset - 1] == unibreak.GRAPHEMEBREAK_BREAK {
			shaper.char_flags[offset] |= BF_GRAPHEME
		}
	}

	// Bidi levels per byte. SheenBidi stops a paragraph at a separator other than '\n' (CR, U+2029):
	// the rest continues with the first paragraph's direction.
	sequence := sb.SB_Codepoint_Sequence{0, bytes, uint(text_len)}
	algorithm := sb.SBAlgorithmCreate(&sequence)
	base_level: u8 = sb.SB_LEVEL_DEFAULT_LTR

	switch direction {
	case .Auto:
	case .Ltr:
		base_level = 0
	case .Rtl:
		base_level = 1
	}

	for offset := 0; offset < text_len; {
		paragraph := sb.SBAlgorithmCreateParagraph(
			algorithm,
			uint(offset),
			uint(text_len - offset),
			base_level,
		)
		if paragraph == nil {
			fallback_level := base_level
			if base_level == sb.SB_LEVEL_DEFAULT_LTR do fallback_level = 0

			for &level in shaper.levels[offset:text_len] {
				level = fallback_level
			}

			break
		}

		if offset == 0 {
			result.base_level = sb.SBParagraphGetBaseLevel(paragraph)
			base_level = result.base_level
		}

		paragraph_len := int(sb.SBParagraphGetLength(paragraph))
		paragraph_levels := sb.SBParagraphGetLevelsPtr(paragraph)[:paragraph_len]
		copy(shaper.levels[offset:offset + paragraph_len], paragraph_levels)
		sb.SBParagraphRelease(paragraph)
		offset += max(paragraph_len, 1)
	}

	sb.SBAlgorithmRelease(algorithm)

	// Script runs, with common and inherited characters resolved to their neighbours'.
	sb.SBScriptLocatorLoadCodepoints(shaper.scripts, &sequence)
	for sb.SBScriptLocatorMoveNext(shaper.scripts) {
		agent := sb.SBScriptLocatorGetAgent(shaper.scripts)
		run_script := hb.hb_script_from_iso15924_tag(sb.SBScriptGetUnicodeTag(agent.script))
		for &byte_script in shaper.script[agent.offset:][:agent.length] {
			byte_script = run_script
		}
	}

	han := han_preference(text)
	for run in runs {
		assign_fonts(text, run, han, &result.pending)
	}

	// One HarfBuzz run per maximal range of the same font, level and script.
	clear(&shaper.features)

	if no_ligatures {
		no_liga := hb.Hb_Feature{hb.hb_tag("liga"), 0, 0, max(u32)}
		no_clig := hb.Hb_Feature{hb.hb_tag("clig"), 0, 0, max(u32)}
		append(&shaper.features, no_liga, no_clig)
	}

	// HarfBuzz matches the ranges against clusters, which are byte offsets of the paragraph.
	for run in runs {
		for feature in state.shaper.feature_sets[run.features] {
			ranged_feature := hb.Hb_Feature{feature.tag, feature.value, u32(run.from), u32(run.to)}
			append(&shaper.features, ranged_feature)
		}
	}

	from := 0
	for from < text_len {
		to := from + 1
		for to < text_len {
			same_font := shaper.font[to] == shaper.font[from]
			same_level := shaper.levels[to] == shaper.levels[from]
			same_script := shaper.script[to] == shaper.script[from]
			same_run := same_font && same_level && same_script
			if !same_run && utf8.rune_start(text[to]) {
				break
			}

			to += 1
		}

		shape_run(text, from, to, shaper.features[:], &result)
		from = to
	}

	result.count = u32(len(shaper.pool)) - result.first
	shaper.cache[key] = result
	return result
}

// Picks a face per grapheme of the span: the first, in the order below, that serves all of the
// grapheme's characters (in its slice's ranges and cmap), else one that has its first character,
// else the span's metrics face (.notdef). Faces are asked for as the text needs them.
@(private = "file")
assign_fonts :: proc(text: string, run: Shape_Run, han: Han_Pref, pending: ^bool) {
	shaper := shaper_here()
	primary := font_primary(run.font)
	drawable := font_drawable(primary)
	if !drawable || state.styles[primary].state != .Ready {
		// Still loading, or the default font failed too: nothing to draw with yet.
		pending^ = pending^ || !drawable
		for i in run.from ..< run.to {
			shaper.font[i] = NO_FACE
			shaper.char_flags[i] |= BF_HIDDEN
		}

		return
	}

	grapheme_start := run.from
	for grapheme_start < run.to {
		grapheme_end := grapheme_start + 1
		for grapheme_end < run.to && shaper.char_flags[grapheme_end] & BF_GRAPHEME == 0 {
			grapheme_end += 1
		}

		grapheme := text[grapheme_start:grapheme_end]
		font, hidden := pick_face(grapheme, primary, han, pending)
		for i in grapheme_start ..< grapheme_end {
			shaper.font[i] = i32(font)
			if hidden {
				shaper.char_flags[i] |= BF_HIDDEN
			}
		}

		grapheme_start = grapheme_end
	}
}

NO_FACE :: -1

// Characters every face can stand in for: controls and invisible format characters.
@(private = "file")
ignorable :: #force_inline proc(codepoint: rune) -> bool {
	return codepoint < 0x20 || is_invisible(codepoint)
}

@(private = "file")
font_covers :: proc(font: ^Font, grapheme: string) -> bool {
	for codepoint in grapheme {
		if !ignorable(codepoint) && !font_has(font, codepoint) {
			return false
		}
	}

	return true
}

@(private = "file")
Pick :: struct {
	grapheme: string,
	first:    rune,
	blocked:  bool, // a face (or manifest) before the current one is still loading
	base:     int, // the first ready face with the first character
}

// Like Chrome with unicode-range faces: a face is only tried, and fetched, when its ranges
// serve a character of the grapheme, and only once every face before it is known not to cover
// the grapheme, so a page downloads no slice it ends up not drawing with. Manifests are asked
// for eagerly (they are small) so the next face is known when its turn comes.
@(private = "file")
pick_in :: proc(pick: ^Pick, style: int) -> (face: int, found: bool) {
	font_style := &state.styles[style]
	if font_style.state == .Idle do style_request(style)

	switch font_style.state {
	case .Idle, .Loading:
		pick.blocked = true
		return 0, false
	case .Failed:
		return 0, false
	case .Ready:
	}

	for font_id in font_style.faces {
		font := &state.fonts[font_id]
		font_file := &state.files[font.file]
		if !serves_any(font_file, pick.grapheme) do continue

		if font.state == .Idle && !pick.blocked {
			face_request(int(font_id))
		}

		switch font.state {
		case .Idle, .Loading:
			pick.blocked = true
		case .Failed:
		case .Ready:
			if font_covers(font, pick.grapheme) do return int(font_id), true

			if pick.base < 0 && font_has(font, pick.first) {
				pick.base = int(font_id)
			}
		}
	}

	return 0, false
}

@(private = "file")
serves_any :: proc(file: ^Font_File, grapheme: string) -> bool {
	for codepoint in grapheme {
		if !ignorable(codepoint) && file_has(file, codepoint) {
			return true
		}
	}

	return false
}

// The face for one grapheme, trying in order: the span's style (after the color emoji font for
// VS16, skin tones and tag sequences), Noto Sans, script faces and symbol faces for what the
// span lacks, then the emoji fonts (VS15 puts the monochrome one first). `hidden` while a face
// that comes first is still loading.
@(private = "file")
pick_face :: proc(
	grapheme: string,
	primary: int,
	han: Han_Pref,
	pending: ^bool,
) -> (
	font: int,
	hidden: bool,
) {
	shaper := shaper_here()
	weight := state.styles[primary].weight
	italic := state.styles[primary].italic

	pick := Pick {
		grapheme = grapheme,
		first    = -1,
		base     = -1,
	}

	for codepoint in grapheme {
		if !ignorable(codepoint) {
			pick.first = codepoint
			break
		}
	}

	if pick.first < 0 do return notdef_face(primary), false

	presentation := grapheme_presentation(grapheme)

	// Interning grows state.styles: no pointers into it are held across these.
	color_emoji := font_intern_lazy(EMOJI_FAMILY, 400)
	mono_emoji := font_intern_lazy(TEXT_EMOJI_FAMILY, weight)

	clear(&shaper.families)

	if presentation == .Emoji do append(&shaper.families, color_emoji)

	append(&shaper.families, primary)

	for style in shaper.families {
		face, found := pick_in(&pick, style)
		if found || pick.blocked {
			return settle(pick, face, found, primary, pending)
		}
	}

	// What the span's faces lack, by fallback rank.
	for rank in 0 ..= 2 {
		for codepoint in grapheme {
			if ignorable(codepoint) || style_has(primary, codepoint) {
				continue
			}

			for family in fallback_families(codepoint, han) {
				if family_rank(family) != rank {
					continue
				}

				style := font_intern_lazy(family, weight, italic)
				if !contains_int(shaper.families[:], style) {
					append(&shaper.families, style)
				}
			}
		}
	}

	if presentation == .Emoji || may_be_emoji(pick.first) {
		emoji_styles := [2]int{color_emoji, mono_emoji}
		if presentation == .Text {
			emoji_styles = {mono_emoji, color_emoji}
		}

		for style in emoji_styles {
			if !contains_int(shaper.families[:], style) {
				append(&shaper.families, style)
			}
		}
	}

	// Past a loading face the walk goes on only to ask for manifests.
	already_tried := 1
	if presentation == .Emoji do already_tried = 2

	for style in shaper.families[already_tried:] {
		if face, found := pick_in(&pick, style); found {
			return settle(pick, face, true, primary, pending)
		}
	}

	return settle(pick, NO_FACE, false, primary, pending)
}

@(private = "file")
settle :: proc(pick: Pick, face: int, found: bool, primary: int, pending: ^bool) -> (int, bool) {
	if pick.blocked {
		pending^ = true
		return NO_FACE, true
	}

	if found do return face, false

	if pick.base >= 0 do return pick.base, false

	return notdef_face(primary), false
}

// The face that draws what no face has: the style's metrics face, as Chrome draws .notdef with
// its first available font.
@(private = "file")
notdef_face :: proc(style: int) -> int {
	font_style := &state.styles[style]
	if font_style.metrics >= 0 && state.fonts[font_style.metrics].state == .Ready {
		return font_style.metrics
	}

	return NO_FACE
}

// Whether a ready face of the style serves the character.
@(private = "file")
style_has :: proc(style: int, codepoint: rune) -> bool {
	for font_id in state.styles[style].faces {
		font := &state.fonts[font_id]
		if font.state == .Ready && font_has(font, codepoint) {
			return true
		}
	}

	return false
}

@(private = "file")
contains_int :: proc(list: []int, value: int) -> bool {
	for item in list {
		if item == value do return true
	}

	return false
}

// Priority among fallbacks: the general face, then scripts, then symbols, then emoji.
@(private = "file")
family_rank :: proc(family: string) -> int {
	switch family {
	case "Noto Sans":
		return 0
	case "Noto Sans Symbols", "Noto Sans Symbols 2", "Noto Sans Math":
		return 2
	case EMOJI_FAMILY, TEXT_EMOJI_FAMILY:
		return 3
	}

	return 1
}

han_preference :: proc(text: string) -> Han_Pref {
	preference := Han_Pref.Simplified
	for codepoint in text {
		switch codepoint {
		case 0x3040 ..= 0x30FF:
			return .Japanese
		case 0x1100 ..= 0x11FF, 0xAC00 ..= 0xD7AF, 0x3130 ..= 0x318F:
			preference = .Korean
		}
	}

	return preference
}

// Shapes text[from:to] with its font, level and script, the whole paragraph as context, and
// appends the glyphs to the pool in logical order.
@(private = "file")
shape_run :: proc(text: string, from, to: int, features: []hb.Hb_Feature, result: ^Shaped) {
	shaping_only()

	shaper := shaper_here()
	font_idx := int(shaper.font[from])

	font: ^Font = nil
	if font_idx != NO_FACE {
		font = &state.fonts[font_idx]
	}

	level := shaper.levels[from]
	rtl := level & 1 == 1

	clear(&shaper.run)
	if font != nil && font.state == .Ready {
		buffer := shaper.buffer
		hb.hb_buffer_clear_contents(buffer)
		hb.hb_buffer_add_utf8(
			buffer,
			raw_data(text),
			c.int(len(text)),
			c.uint(from),
			c.int(to - from),
		)

		direction: c.int = hb.HB_DIRECTION_LTR
		if rtl do direction = hb.HB_DIRECTION_RTL

		hb.hb_buffer_set_direction(buffer, direction)
		hb.hb_buffer_set_script(buffer, shaper.script[from])

		flags: u32
		if from == 0 do flags |= hb.HB_BUFFER_FLAG_BOT

		if to == len(text) do flags |= hb.HB_BUFFER_FLAG_EOT

		hb.hb_buffer_set_flags(buffer, flags)
		hb.hb_shape(font.harfbuzz_font, buffer, raw_data(features), c.uint(len(features)))

		count: c.uint
		glyph_infos := hb.hb_buffer_get_glyph_infos(buffer, &count)
		positions := hb.hb_buffer_get_glyph_positions(buffer, &count)

		for i in 0 ..< int(count) {
			info := glyph_infos[i]
			position := positions[i]
			glyph := Shaped_Glyph {
				id       = info.codepoint,
				cluster  = info.cluster,
				advance  = f32(position.x_advance) * font.em_per_unit,
				offset_x = f32(position.x_offset) * font.em_per_unit,
				offset_y = f32(position.y_offset) * font.em_per_unit,
				font     = u16(font_idx),
				level    = level,
			}
			append(&shaper.run, glyph)
		}

		// HarfBuzz returns right-to-left runs in visual order.
		if rtl {
			run_len := len(shaper.run)
			for i in 0 ..< run_len / 2 {
				mirror := run_len - 1 - i
				shaper.run[i], shaper.run[mirror] = shaper.run[mirror], shaper.run[i]
			}
		}
	} else {
		// No usable face: one hidden glyph per character keeps clusters and breaks.
		for _, offset in text[from:to] {
			hidden_glyph := Shaped_Glyph {
				cluster = u32(from + offset),
				font    = u16(font_idx),
				level   = level,
				flags   = {.Hidden},
			}
			append(&shaper.run, hidden_glyph)
		}
	}

	previous_cluster := -1
	for &glyph in shaper.run {
		cluster := int(glyph.cluster)
		codepoint, _ := utf8.decode_rune(text[cluster:])
		char_flags := shaper.char_flags[cluster]

		if cluster != previous_cluster {
			if char_flags & BF_SOFT != 0 {
				glyph.flags += {.Break_Before}
			}

			if char_flags & BF_GRAPHEME != 0 {
				glyph.flags += {.Grapheme_Start}
			}
		}

		previous_cluster = cluster

		switch {
		case codepoint == ' ':
			glyph.flags += {.Space, .Word_Sep}
		case codepoint == 0xA0:
			glyph.flags += {.Word_Sep}
		case codepoint == '\t':
			glyph.flags += {.Space, .Hidden}
			glyph.advance = 0
			if font != nil do glyph.advance = font.space_advance
		case codepoint == 0xFFFC:
			glyph.flags += {.Hidden, .Object}
			glyph.advance = 0
			glyph.offset_x = 0
			glyph.offset_y = 0
		case is_invisible(codepoint) || codepoint < 0x20:
			glyph.flags += {.Hidden}
			glyph.advance = 0
			glyph.offset_x = 0
			glyph.offset_y = 0
		case char_flags & BF_HIDDEN != 0:
			glyph.flags += {.Hidden}
		}

		append(&shaper.pool, glyph)
	}
}

// One-line text in one font, e.g. a frame label or an ellipsis.
shape_plain :: proc(font: int, text: string) -> Shaped {
	runs := [1]Shape_Run{{0, len(text), font, 0}}
	return shape_paragraph(text, runs[:], false, .Auto)
}

// Visual order of a line (UAX #9 rule L2): reverses every run at or above each odd level, highest
// first. `order` receives indices into `levels`.
visual_order :: proc(levels: []u8, order: []int) {
	highest: u8 = 0
	lowest_odd: u8 = 255

	for level, i in levels {
		order[i] = i
		highest = max(highest, level)
		if level & 1 == 1 do lowest_odd = min(lowest_odd, level)
	}

	if highest == 0 do return

	for level := highest; level >= lowest_odd && level > 0; level -= 1 {
		run_start := 0
		for run_start < len(order) {
			if levels[order[run_start]] < level {
				run_start += 1
				continue
			}

			run_end := run_start
			for run_end < len(order) && levels[order[run_end]] >= level {
				run_end += 1
			}

			left := run_start
			right := run_end - 1
			for left < right {
				order[left], order[right] = order[right], order[left]
				left += 1
				right -= 1
			}

			run_start = run_end
		}
	}
}
