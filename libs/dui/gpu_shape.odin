#+build !js
#+private
package dui

import "core:c"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
import harfbuzz "libs/harfbuzz"
import sheenbidi "libs/sheenbidi"
import unibreak "libs/unibreak"

// Shapes one paragraph (text between hard breaks) at a time: libunibreak finds line break
// opportunities (UAX #14) and grapheme clusters (UAX #29), SheenBidi the bidi levels (UAX #9) and
// script runs (UAX #24), each grapheme gets the first face of its run's fallback list that covers
// it, and HarfBuzz shapes every run of one face, level and script with the paragraph as context.
// The result is the paragraph's glyphs in logical order in em units, cached across layouts.

BF_SOFT :: 1
BF_GRAPHEME :: 2

SHAPE_POOL_MAX :: 200_000
SHAPE_SCRATCH_MAX :: 1 << 20

Shaper :: struct {
	buffer:       harfbuzz.Hb_Buffer,
	scripts:      rawptr,
	cache:        map[u64]Shaped_Text,
	pool:         [dynamic]Shaped_Glyph,
	char_flags:   [dynamic]u8,
	levels:       [dynamic]u8,
	script:       [dynamic]u32,
	face:         [dynamic]i32,
	breaks:       [dynamic]u8,
	run:          [dynamic]Shaped_Glyph,
	features:     [dynamic]harfbuzz.Hb_Feature,
	feature_sets: [dynamic][]harfbuzz.Hb_Feature,
	feature_ids:  map[string]u16,
}

shaper_init :: proc(shaper: ^Shaper) {
	shaper.buffer = harfbuzz.hb_buffer_create()
	shaper.scripts = sheenbidi.SBScriptLocatorCreate()
	shaper.cache = make(map[u64]Shaped_Text, 64)
	shaper.pool = make([dynamic]Shaped_Glyph, 0, 256)
	append(&shaper.feature_sets, nil)
}

shaper_destroy :: proc(shaper: ^Shaper) {
	delete(shaper.cache)
	delete(shaper.pool)
	delete(shaper.char_flags)
	delete(shaper.levels)
	delete(shaper.script)
	delete(shaper.face)
	delete(shaper.breaks)
	delete(shaper.run)
	delete(shaper.features)
	for set in shaper.feature_sets {
		delete(set)
	}
	delete(shaper.feature_sets)
	for key in shaper.feature_ids {
		delete(key)
	}
	delete(shaper.feature_ids)
	if shaper.buffer != nil do harfbuzz.hb_buffer_destroy(shaper.buffer)
	if shaper.scripts != nil do sheenbidi.SBScriptLocatorRelease(shaper.scripts)
}

shape_cache_clear :: proc(shaper: ^Shaper) {
	clear(&shaper.cache)
	clear(&shaper.pool)
}

// Between frames only: shaped results index the pool.
shape_cache_trim :: proc(shaper: ^Shaper) {
	if len(shaper.pool) > SHAPE_POOL_MAX do shape_cache_clear(shaper)

	// A huge paragraph leaves its scratch behind; give it back once it is no longer read.
	if cap(shaper.pool) > 2 * SHAPE_POOL_MAX do shrink(&shaper.pool, len(shaper.pool))
	if cap(shaper.char_flags) > SHAPE_SCRATCH_MAX {
		for byte_array in ([]^[dynamic]u8{&shaper.char_flags, &shaper.levels, &shaper.breaks}) {
			clear(byte_array)
			shrink(byte_array)
		}
		clear(&shaper.script)
		shrink(&shaper.script)
		clear(&shaper.face)
		shrink(&shaper.face)
	}
}

// Interns OpenType features written as "tnum cv11=2 liga=0"; 0 is none. Sets are never freed, so
// their ids can key the cache.
feature_intern :: proc(shaper: ^Shaper, text: string) -> u16 {
	if text == "" do return 0
	if id, ok := shaper.feature_ids[text]; ok do return id
	if len(shaper.feature_sets) > int(max(u16)) do return 0

	set := make([dynamic]harfbuzz.Hb_Feature, 0, 4)
	rest := text
	for part in strings.fields_iterator(&rest) {
		tag, _, value := strings.partition(part, "=")
		if len(tag) != 4 do continue

		feature_value: u32 = 1
		if value != "" {
			parsed := strconv.parse_uint(value, 10) or_continue
			feature_value = u32(parsed)
		}
		append(&set, harfbuzz.Hb_Feature{harfbuzz.hb_tag(tag), feature_value, 0, max(u32)})
	}

	id := u16(len(shaper.feature_sets))
	append(&shaper.feature_sets, set[:])
	shaper.feature_ids[strings.clone(text)] = id
	return id
}

@(private = "file")
shape_key :: proc(text: string, runs: []Shape_Run, options: Shape_Options) -> u64 {
	hash := hash_string(text)
	for run in runs {
		hash = mix(hash, u64(run.from) << 32 | u64(run.font))
		if run.features != 0 {
			hash = mix(hash, u64(run.features))
		}
	}
	flags := u64(options.direction) << 2 | u64(options.no_ligatures) << 1 | u64(options.no_bidi)
	return mix(hash, flags)
}

// Shapes one paragraph. `runs` cover `text` from byte 0 to its end without gaps.
shape_paragraph :: proc(
	renderer: ^Renderer,
	text: string,
	runs: []Shape_Run,
	options: Shape_Options,
) -> Shaped_Text {
	shaper := &renderer.shaper
	key := shape_key(text, runs, options)
	if cached, ok := shaper.cache[key]; ok {
		invariant(int(cached.first) + int(cached.count) <= len(shaper.pool), "dui: shaped text range is outside the pool")
		return cached
	}

	count(.Text_Misses)
	result := Shaped_Text {
		first = u32(len(shaper.pool)),
	}

	text_len := len(text)
	for byte_array in ([]^[dynamic]u8{&shaper.char_flags, &shaper.levels, &shaper.breaks}) {
		resize(byte_array, text_len + 1)
	}
	resize(&shaper.script, text_len + 1)
	resize(&shaper.face, text_len + 1)

	if text_len == 0 || len(runs) == 0 {
		shaper.cache[key] = result
		return result
	}

	bytes := raw_data(text)

	// libunibreak marks the opportunity after each character's last byte.
	unibreak.set_linebreaks_utf8(bytes, c.size_t(text_len), nil, raw_data(shaper.breaks))
	slice.zero(shaper.char_flags[:text_len])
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

	sequence := sheenbidi.SB_Codepoint_Sequence{0, bytes, uint(text_len)}
	if options.no_bidi {
		level: u8 = 1 if options.direction == .RTL else 0
		slice.fill(shaper.levels[:text_len], level)
		result.base_level = level
	} else {
		bidi_levels(shaper, text, &sequence, options.direction, &result)
	}

	sheenbidi.SBScriptLocatorLoadCodepoints(shaper.scripts, &sequence)
	slice.zero(shaper.script[:text_len])
	for sheenbidi.SBScriptLocatorMoveNext(shaper.scripts) {
		agent := sheenbidi.SBScriptLocatorGetAgent(shaper.scripts)
		run_script := harfbuzz.hb_script_from_iso15924_tag(
			sheenbidi.SBScriptGetUnicodeTag(agent.script),
		)
		slice.fill(shaper.script[agent.offset:][:agent.length], run_script)
	}

	for run in runs {
		assign_faces(renderer, text, run)
	}

	clear(&shaper.features)
	if options.no_ligatures {
		no_liga := harfbuzz.Hb_Feature{harfbuzz.hb_tag("liga"), 0, 0, max(u32)}
		no_clig := harfbuzz.Hb_Feature{harfbuzz.hb_tag("clig"), 0, 0, max(u32)}
		append(&shaper.features, no_liga, no_clig)
	}
	// HarfBuzz matches the ranges against clusters, which are byte offsets of the paragraph.
	for run in runs {
		if int(run.features) >= len(shaper.feature_sets) do continue

		for feature in shaper.feature_sets[run.features] {
			append(
				&shaper.features,
				harfbuzz.Hb_Feature{feature.tag, feature.value, u32(run.from), u32(run.to)},
			)
		}
	}

	from := 0
	for from < text_len {
		to := from + 1
		for to < text_len {
			same_run :=
				shaper.face[to] == shaper.face[from] &&
				shaper.levels[to] == shaper.levels[from] &&
				shaper.script[to] == shaper.script[from]
			if !same_run && utf8.rune_start(text[to]) do break

			to += 1
		}

		shape_run(renderer, text, from, to)
		from = to
	}

	result.count = u32(len(shaper.pool)) - result.first
	shaper.cache[key] = result
	return result
}

// SheenBidi ends a paragraph at a separator other than '\n' (CR, U+2029): the rest continues with
// the first paragraph's direction.
@(private = "file")
bidi_levels :: proc(
	shaper: ^Shaper,
	text: string,
	sequence: ^sheenbidi.SB_Codepoint_Sequence,
	direction: Text_Dir,
	result: ^Shaped_Text,
) {
	text_len := len(text)
	algorithm := sheenbidi.SBAlgorithmCreate(sequence)
	defer sheenbidi.SBAlgorithmRelease(algorithm)

	base_level: u8 = sheenbidi.SB_LEVEL_DEFAULT_LTR
	switch direction {
	case .Auto:
	case .LTR:
		base_level = 0
	case .RTL:
		base_level = 1
	}

	for offset := 0; offset < text_len; {
		paragraph := sheenbidi.SBAlgorithmCreateParagraph(
			algorithm,
			uint(offset),
			uint(text_len - offset),
			base_level,
		)
		if paragraph == nil {
			fallback_level := base_level
			if base_level == sheenbidi.SB_LEVEL_DEFAULT_LTR do fallback_level = 0
			slice.fill(shaper.levels[offset:text_len], fallback_level)
			break
		}

		if offset == 0 {
			result.base_level = sheenbidi.SBParagraphGetBaseLevel(paragraph)
			base_level = result.base_level
		}

		paragraph_len := int(sheenbidi.SBParagraphGetLength(paragraph))
		paragraph_levels := sheenbidi.SBParagraphGetLevelsPtr(paragraph)[:paragraph_len]
		copy(shaper.levels[offset:offset + paragraph_len], paragraph_levels)
		sheenbidi.SBParagraphRelease(paragraph)
		offset += max(paragraph_len, 1)
	}
}

// Picks a face per grapheme of the run (see pick_face).
@(private = "file")
assign_faces :: proc(renderer: ^Renderer, text: string, run: Shape_Run) {
	shaper := &renderer.shaper
	primary := primary_face(&renderer.fonts, run.font)
	if primary == NO_FACE {
		slice.fill(shaper.face[run.from:run.to], NO_FACE)
		return
	}

	grapheme_start := run.from
	for grapheme_start < run.to {
		grapheme_end := grapheme_start + 1
		for grapheme_end < run.to && shaper.char_flags[grapheme_end] & BF_GRAPHEME == 0 {
			grapheme_end += 1
		}

		face := pick_face(renderer, text[grapheme_start:grapheme_end], primary)
		slice.fill(shaper.face[grapheme_start:grapheme_end], i32(face))
		grapheme_start = grapheme_end
	}
}

@(private)
ignorable :: #force_inline proc(codepoint: rune) -> bool {
	return codepoint < 0x20 || is_invisible(codepoint)
}

@(private)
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
	     0xE0000 ..=
	     0xE0FFF:
		return true
	}
	return false
}

@(private = "file")
face_covers :: proc(face: ^Face, grapheme: string) -> bool {
	for codepoint in grapheme {
		if !ignorable(codepoint) && !face_has(face, codepoint) do return false
	}
	return true
}

// Graphemes drawn in color when a color font has them: VS16, keycaps, flags, skin tones, ZWJ
// sequences and the emoji blocks. VS15 asks for text.
@(private)
wants_emoji :: proc(grapheme: string) -> bool {
	for codepoint in grapheme {
		switch codepoint {
		case 0xFE0E:
			return false
		case 0xFE0F,
		     0x200D,
		     0x20E3,
		     0x1F1E6 ..=
		     0x1F1FF,
		     0x1F3FB ..=
		     0x1F3FF,
		     0x1F300 ..=
		     0x1FAFF,
		     0xE0020 ..=
		     0xE007F:
			return true
		}
	}
	return false
}

// A fallback file at the primary's weight and slant, or as designed when it draws in color.
@(private = "file")
fallback_face :: proc(fonts: ^Fonts, file: int, primary: Face) -> int {
	plain := face_intern(fonts, file, REGULAR_WEIGHT, false)
	if plain == NO_FACE || fonts.faces[plain].png || fonts.faces[plain].colr do return plain

	return face_intern(fonts, file, primary.weight, primary.italic)
}

// The face for one grapheme: a color fallback for emoji, then the run's face, then the first
// fallback that covers it, else one that has its first character.
@(private = "file")
pick_face :: proc(renderer: ^Renderer, grapheme: string, primary: int) -> int {
	fonts := &renderer.fonts
	primary_font := fonts.faces[primary]
	if !(primary_font.png || primary_font.colr) && wants_emoji(grapheme) {
		for file in fonts.fallbacks {
			face_idx := fallback_face(fonts, file, primary_font)
			if face_idx == NO_FACE do continue

			face := &fonts.faces[face_idx]
			if (face.png || face.colr) && face_covers(face, grapheme) do return face_idx
		}
	}
	if face_covers(&fonts.faces[primary], grapheme) do return primary

	first: rune = -1
	for codepoint in grapheme {
		if !ignorable(codepoint) {
			first = codepoint
			break
		}
	}
	if first < 0 do return primary

	base := NO_FACE
	for file in fonts.fallbacks {
		face_idx := fallback_face(fonts, file, primary_font)
		if face_idx == NO_FACE do continue

		face := &fonts.faces[face_idx]
		if face_covers(face, grapheme) do return face_idx

		if base == NO_FACE && face_has(face, first) do base = face_idx
	}
	if base != NO_FACE do return base

	return primary
}

// Shapes text[from:to] with its face, level and script, the whole paragraph as context, and
// appends the glyphs to the pool in logical order.
@(private = "file")
shape_run :: proc(renderer: ^Renderer, text: string, from, to: int) {
	shaper := &renderer.shaper
	face_idx := int(shaper.face[from])
	face: ^Face
	if face_idx != NO_FACE do face = &renderer.fonts.faces[face_idx]

	level := shaper.levels[from]
	rtl := level & 1 == 1

	clear(&shaper.run)
	if face != nil {
		buffer := shaper.buffer
		harfbuzz.hb_buffer_clear_contents(buffer)
		harfbuzz.hb_buffer_add_utf8(
			buffer,
			raw_data(text),
			c.int(len(text)),
			c.uint(from),
			c.int(to - from),
		)
		direction: c.int = harfbuzz.HB_DIRECTION_RTL if rtl else harfbuzz.HB_DIRECTION_LTR
		harfbuzz.hb_buffer_set_direction(buffer, direction)
		if shaper.script[from] != 0 do harfbuzz.hb_buffer_set_script(buffer, shaper.script[from])

		flags: u32
		if from == 0 do flags |= harfbuzz.HB_BUFFER_FLAG_BOT
		if to == len(text) do flags |= harfbuzz.HB_BUFFER_FLAG_EOT
		harfbuzz.hb_buffer_set_flags(buffer, flags)
		harfbuzz.hb_shape(
			face.harfbuzz_font,
			buffer,
			raw_data(shaper.features),
			c.uint(len(shaper.features)),
		)

		glyph_count: c.uint
		glyph_infos := harfbuzz.hb_buffer_get_glyph_infos(buffer, &glyph_count)
		positions := harfbuzz.hb_buffer_get_glyph_positions(buffer, &glyph_count)
		for glyph_idx in 0 ..< int(glyph_count) {
			info := glyph_infos[glyph_idx]
			position := positions[glyph_idx]
			advance_units := f32(position.x_advance)
			if advance_units > 0 do advance_units += face.embolden

			glyph := Shaped_Glyph {
				id       = info.codepoint,
				cluster  = info.cluster,
				advance  = advance_units * face.em_per_unit,
				offset_x = f32(position.x_offset) * face.em_per_unit,
				offset_y = f32(position.y_offset) * face.em_per_unit,
				face     = u16(face_idx),
				level    = level,
			}
			append(&shaper.run, glyph)
		}

		// HarfBuzz returns right-to-left runs in visual order.
		if rtl do slice.reverse(shaper.run[:])
	} else {
		// No usable face: one hidden glyph per character keeps clusters and breaks.
		for _, offset in text[from:to] {
			hidden := Shaped_Glyph {
				cluster = u32(from + offset),
				face    = u16(face_idx),
				level   = level,
				flags   = {.Hidden},
			}
			append(&shaper.run, hidden)
		}
	}

	previous_cluster := -1
	for &glyph in shaper.run {
		cluster := int(glyph.cluster)
		codepoint, _ := utf8.decode_rune(text[cluster:])
		char_flags := shaper.char_flags[cluster]
		if cluster != previous_cluster {
			if char_flags & BF_SOFT != 0 do glyph.flags += {.Break_Before}
			if char_flags & BF_GRAPHEME != 0 do glyph.flags += {.Grapheme_Start}
		}
		previous_cluster = cluster

		switch {
		case codepoint == ' ':
			glyph.flags += {.Space}
		case codepoint == '\t':
			glyph.flags += {.Space, .Hidden}
			glyph.advance = face.space_advance if face != nil else 0
		case ignorable(codepoint):
			glyph.flags += {.Hidden}
			glyph.advance = 0
			glyph.offset_x = 0
			glyph.offset_y = 0
		}
		append(&shaper.pool, glyph)
	}
}

pool_glyphs :: #force_inline proc(shaper: ^Shaper, shaped: Shaped_Text) -> []Shaped_Glyph {
	invariant(int(shaped.first) + int(shaped.count) <= len(shaper.pool), "dui: shaped text range is outside the pool")
	return shaper.pool[shaped.first:][:shaped.count]
}

// One line in one font and direction, without bidi: what the UI asks for (it splits bidi runs
// itself).
shape_line :: proc(renderer: ^Renderer, font: Font, text: string, rtl: bool) -> Shaped_Text {
	runs := [1]Shape_Run{{0, len(text), font, 0}}
	options := Shape_Options {
		direction = .RTL if rtl else .LTR,
		no_bidi   = true,
	}
	return shape_paragraph(renderer, text, runs[:], options)
}

// Visual order of a line (UAX #9 rule L2): reverses every run at or above each odd level, highest
// first. `order` receives indices into `levels`.
visual_order :: proc(levels: []u8, order: []int) {
	highest: u8 = 0
	lowest_odd: u8 = 255
	for level, level_idx in levels {
		order[level_idx] = level_idx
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
			slice.reverse(order[run_start:run_end])
			run_start = run_end
		}
	}
}

gpu_shape :: proc(user: rawptr, font: Font, size: f32, text: string, rtl: bool, out: ^Shaped) {
	renderer := (^Renderer)(user)
	fonts := &renderer.fonts
	face_idx := primary_face(fonts, font)
	if face_idx == NO_FACE {
		fallback_shape(size, text, out, rtl)
		return
	}

	face := &fonts.faces[face_idx]
	out.ascent = face.ascent * size
	out.descent = face.descent * size

	if len(text) == 0 {
		out.width = 0
		return
	}

	// Fast ASCII path: exact HarfBuzz-verified advances and kerning with zero HarfBuzz/libunibreak/SheenBidi calls.
	if !rtl {
		tbl := face_ascii(face, renderer.shaper.buffer)
		if face_ascii_can_fast(tbl, text) {
			bytes := transmute([]u8)text
			n := len(bytes)
			non_zero_resize(&out.clusters, n)
			pen_em: f32 = 0
			x: f32 = 0
			if !tbl.has_kern {
				for i in 0 ..< n {
					pen_em += tbl.advance[bytes[i] - ASCII_MIN]
					next_x := pen_em * size
					out.clusters[i] = {
						offset = i32(i),
						x      = x,
						w      = max(next_x - x, 0),
					}
					x = next_x
				}
			} else {
				cur := bytes[0] - ASCII_MIN
				for i in 0 ..< n {
					adv_em := tbl.advance[cur]
					if i + 1 < n {
						next_c := bytes[i + 1] - ASCII_MIN
						adv_em += tbl.kern[cur][next_c]
						cur = next_c
					}
					pen_em += adv_em
					next_x := pen_em * size
					out.clusters[i] = {
						offset = i32(i),
						x      = x,
						w      = max(next_x - x, 0),
					}
					x = next_x
				}
			}
			out.width = x
			return
		}
	}

	shaped := shape_line(renderer, font, text, rtl)
	glyphs := pool_glyphs(&renderer.shaper, shaped)

	width: f32
	for glyph in glyphs {
		width += glyph.advance
	}
	out.width = width * size

	// Clusters in visual order, then back to logical for right-to-left text.
	pen: f32 = 0
	current: i32 = -1
	for visual_idx in 0 ..< len(glyphs) {
		glyph := glyphs[len(glyphs) - 1 - visual_idx] if rtl else glyphs[visual_idx]
		starts := i32(glyph.cluster) > current
		if rtl do starts = current < 0 || i32(glyph.cluster) < current
		if starts {
			current = i32(glyph.cluster)
			append(&out.clusters, Cluster{offset = current, x = pen * size})
		}
		pen += glyph.advance
	}

	for cluster_idx in 0 ..< len(out.clusters) {
		cluster_end := out.width
		if cluster_idx + 1 < len(out.clusters) do cluster_end = out.clusters[cluster_idx + 1].x
		cluster := &out.clusters[cluster_idx]
		cluster.w = max(cluster_end - cluster.x, 0)
	}
	if rtl do slice.reverse(out.clusters[:])
}
