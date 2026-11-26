#+build !js
#+private
package doui

import "core:c"
import "core:slice"
import "core:unicode/utf8"
import harfbuzz "vendor/harfbuzz"
import sheenbidi "vendor/sheenbidi"
import unibreak "vendor/unibreak"

Text_Glyph :: struct {
	id:       u32,
	cluster:  u32,
	advance:  f32,
	offset_x: f32,
	offset_y: f32,
	face:     i32,
	hidden:   bool,
}

Shaped_Text :: struct {
	glyphs:  []Text_Glyph,
	width:   f32,
	ascent:  f32,
	descent: f32,
	frame:   u64,
}

Shaper :: struct {
	buffer:     harfbuzz.Hb_Buffer,
	scripts:    rawptr,
	cache:      map[u64]Shaped_Text,
	breaks:     [dynamic]u8,
	graphemes:  [dynamic]bool,
	script:     [dynamic]u32,
	face:       [dynamic]i32,
	run:        [dynamic]Text_Glyph,
	glyphs:     [dynamic]Text_Glyph,
	candidates: [dynamic]int,
	segments:   [dynamic][2]int,
}

GPU_SHAPE_EVICT_EVERY :: 120
SHAPE_EVICT_MIN :: 512
SHAPE_EVICT_AFTER :: 240

shaper_init :: proc(shaper: ^Shaper) {
	shaper.buffer = harfbuzz.hb_buffer_create()
	shaper.scripts = sheenbidi.SBScriptLocatorCreate()
	shaper.cache = make(map[u64]Shaped_Text, 1024)
}

shaper_destroy :: proc(shaper: ^Shaper) {
	for _, shaped in shaper.cache {
		delete(shaped.glyphs)
	}
	delete(shaper.cache)
	delete(shaper.breaks)
	delete(shaper.graphemes)
	delete(shaper.script)
	delete(shaper.face)
	delete(shaper.run)
	delete(shaper.glyphs)
	delete(shaper.candidates)
	delete(shaper.segments)
	if shaper.buffer != nil {
		harfbuzz.hb_buffer_destroy(shaper.buffer)
	}
	if shaper.scripts != nil {
		sheenbidi.SBScriptLocatorRelease(shaper.scripts)
	}
}

shaper_evict :: proc(shaper: ^Shaper, frame: u64) {
	if frame % GPU_SHAPE_EVICT_EVERY != 0 || len(shaper.cache) < SHAPE_EVICT_MIN do return

	stale_keys := make([dynamic]u64, 0, 64, context.temp_allocator)
	for key, shaped in shaper.cache {
		if shaped.frame + SHAPE_EVICT_AFTER < frame {
			append(&stale_keys, key)
		}
	}

	for key in stale_keys {
		delete(shaper.cache[key].glyphs)
		delete_key(&shaper.cache, key)
	}
}

shaper_clear :: proc(shaper: ^Shaper) {
	for _, shaped in shaper.cache {
		delete(shaped.glyphs)
	}
	clear(&shaper.cache)
}

shape_text :: proc(renderer: ^Renderer, font: Font, text: string, rtl := false) -> ^Shaped_Text {
	shaper := &renderer.shaper
	key := mix(hash_string(text), u64(font) + 1) ~ u64(len(text))
	if rtl {
		key = mix(key, 0x7a1)
	}
	if cached, ok := &shaper.cache[key]; ok {
		cached.frame = renderer.frame
		return cached
	}

	fonts := &renderer.fonts
	primary := primary_face(fonts, font)
	if primary == NO_FACE {
		return nil
	}

	count(.Text_Misses)
	clear(&shaper.glyphs)
	if len(text) > 0 {
		shape_runs(renderer, text, primary, rtl)
	}

	primary_font := &fonts.faces[primary]
	shaped := Shaped_Text {
		glyphs  = make([]Text_Glyph, len(shaper.glyphs)),
		ascent  = primary_font.ascent,
		descent = primary_font.descent,
		frame   = renderer.frame,
	}
	copy(shaped.glyphs, shaper.glyphs[:])
	for glyph in shaped.glyphs {
		shaped.width += glyph.advance
	}

	shaper.cache[key] = shaped
	return &shaper.cache[key]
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

@(private)
face_covers :: proc(face: ^Face, grapheme: string) -> bool {
	for codepoint in grapheme {
		if !ignorable(codepoint) && !face_has(face, codepoint) {
			return false
		}
	}
	return true
}

@(private)
wants_emoji :: proc(grapheme: string) -> bool {
	for codepoint in grapheme {
		switch codepoint {
		case 0xFE0E:
			return false
		case 0xFE0F, 0x200D, 0x20E3, 0x1F1E6 ..= 0x1F1FF, 0x1F3FB ..= 0x1F3FF, 0x1F300 ..= 0x1FAFF:
			return true
		}
	}
	return false
}

@(private)
fallback_face :: proc(fonts: ^Fonts, file: int, primary: Face) -> int {
	plain := face_intern(fonts, file, REGULAR_WEIGHT, false)
	if plain == NO_FACE || fonts.faces[plain].png || fonts.faces[plain].colr {
		return plain
	}
	return face_intern(fonts, file, primary.weight, primary.italic)
}

@(private)
pick_emoji_face :: proc(renderer: ^Renderer, grapheme: string, primary: int) -> int {
	fonts := &renderer.fonts
	primary_font := fonts.faces[primary]
	for file in fonts.fallbacks {
		face_idx := fallback_face(fonts, file, primary_font)
		if face_idx == NO_FACE do continue

		face := &fonts.faces[face_idx]
		if (face.png || face.colr) && face_covers(face, grapheme) {
			return face_idx
		}
	}
	return NO_FACE
}

@(private)
pick_face :: proc(renderer: ^Renderer, grapheme: string, primary: int) -> int {
	fonts := &renderer.fonts
	primary_colored := fonts.faces[primary].png || fonts.faces[primary].colr
	if !primary_colored && wants_emoji(grapheme) {
		if emoji_face := pick_emoji_face(renderer, grapheme, primary); emoji_face != NO_FACE {
			return emoji_face
		}
	}
	if face_covers(&fonts.faces[primary], grapheme) {
		return primary
	}

	first: rune = -1
	for codepoint in grapheme {
		if !ignorable(codepoint) {
			first = codepoint
			break
		}
	}
	if first < 0 {
		return primary
	}

	base := NO_FACE
	primary_font := fonts.faces[primary]
	for file in fonts.fallbacks {
		face_idx := fallback_face(fonts, file, primary_font)
		if face_idx == NO_FACE do continue

		face := &fonts.faces[face_idx]
		if face_covers(face, grapheme) {
			return face_idx
		}
		if base == NO_FACE && face_has(face, first) {
			base = face_idx
		}
	}

	if base != NO_FACE {
		return base
	}
	return primary
}

@(private)
shape_runs :: proc(renderer: ^Renderer, text: string, primary: int, rtl: bool) {
	shaper := &renderer.shaper
	text_len := len(text)
	bytes := raw_data(text)

	resize(&shaper.breaks, text_len + 1)
	resize(&shaper.graphemes, text_len + 1)
	resize(&shaper.script, text_len + 1)
	resize(&shaper.face, text_len + 1)

	unibreak.set_graphemebreaks_utf8(bytes, c.size_t(text_len), nil, raw_data(shaper.breaks))
	for &starts in shaper.graphemes[:text_len] {
		starts = false
	}
	for _, offset in text {
		if offset == 0 || shaper.breaks[offset - 1] == unibreak.GRAPHEMEBREAK_BREAK {
			shaper.graphemes[offset] = true
		}
	}

	for &script in shaper.script[:text_len] {
		script = 0
	}
	sequence := sheenbidi.SB_Codepoint_Sequence{0, bytes, uint(text_len)}
	sheenbidi.SBScriptLocatorLoadCodepoints(shaper.scripts, &sequence)
	for sheenbidi.SBScriptLocatorMoveNext(shaper.scripts) {
		agent := sheenbidi.SBScriptLocatorGetAgent(shaper.scripts)
		run_script := harfbuzz.hb_script_from_iso15924_tag(sheenbidi.SBScriptGetUnicodeTag(agent.script))
		for &byte_script in shaper.script[agent.offset:][:agent.length] {
			byte_script = run_script
		}
	}

	grapheme_start := 0
	for grapheme_start < text_len {
		grapheme_end := grapheme_start + 1
		for grapheme_end < text_len && !shaper.graphemes[grapheme_end] {
			grapheme_end += 1
		}

		face := pick_face(renderer, text[grapheme_start:grapheme_end], primary)
		for byte_idx in grapheme_start ..< grapheme_end {
			shaper.face[byte_idx] = i32(face)
		}
		grapheme_start = grapheme_end
	}

	clear(&shaper.segments)
	from := 0
	for from < text_len {
		to := from + 1
		for to < text_len {
			same_run := shaper.face[to] == shaper.face[from] && shaper.script[to] == shaper.script[from]
			if !same_run && utf8.rune_start(text[to]) do break

			to += 1
		}

		append(&shaper.segments, [2]int{from, to})
		from = to
	}

	for segment_idx in 0 ..< len(shaper.segments) {
		segment := shaper.segments[segment_idx]
		if rtl {
			segment = shaper.segments[len(shaper.segments) - 1 - segment_idx]
		}
		shape_run(renderer, text, segment[0], segment[1], rtl)
	}
}

@(private)
shape_run :: proc(renderer: ^Renderer, text: string, from, to: int, rtl: bool) {
	shaper := &renderer.shaper
	face_idx := int(shaper.face[from])
	face := &renderer.fonts.faces[face_idx]

	buffer := shaper.buffer
	harfbuzz.hb_buffer_clear_contents(buffer)
	harfbuzz.hb_buffer_add_utf8(buffer, raw_data(text), c.int(len(text)), c.uint(from), c.int(to - from))
	harfbuzz.hb_buffer_set_direction(buffer, rtl ? harfbuzz.HB_DIRECTION_RTL : harfbuzz.HB_DIRECTION_LTR)
	if shaper.script[from] != 0 {
		harfbuzz.hb_buffer_set_script(buffer, shaper.script[from])
	}

	flags: u32
	if from == 0 {
		flags |= harfbuzz.HB_BUFFER_FLAG_BOT
	}
	if to == len(text) {
		flags |= harfbuzz.HB_BUFFER_FLAG_EOT
	}
	harfbuzz.hb_buffer_set_flags(buffer, flags)
	harfbuzz.hb_shape(face.harfbuzz_font, buffer, nil, 0)

	count: c.uint
	glyph_infos := harfbuzz.hb_buffer_get_glyph_infos(buffer, &count)
	positions := harfbuzz.hb_buffer_get_glyph_positions(buffer, &count)

	for glyph_idx in 0 ..< int(count) {
		info := glyph_infos[glyph_idx]
		position := positions[glyph_idx]
		advance_units := f32(position.x_advance)
		if advance_units > 0 {
			advance_units += face.embolden
		}

		glyph := Text_Glyph {
			id       = info.codepoint,
			cluster  = info.cluster,
			advance  = advance_units * face.em_per_unit,
			offset_x = f32(position.x_offset) * face.em_per_unit,
			offset_y = f32(position.y_offset) * face.em_per_unit,
			face     = i32(face_idx),
		}

		codepoint, _ := utf8.decode_rune(text[glyph.cluster:])
		switch {
		case codepoint == '\t':
			glyph.hidden = true
			glyph.advance = face.space_advance
		case ignorable(codepoint):
			glyph.hidden = true
			glyph.advance = 0
			glyph.offset_x = 0
			glyph.offset_y = 0
		}
		append(&shaper.glyphs, glyph)
	}
}

gpu_shape :: proc(user: rawptr, font: Font, size: f32, text: string, rtl: bool, out: ^Shaped) {
	renderer := (^Renderer)(user)
	shaped := shape_text(renderer, font, text, rtl)
	if shaped == nil {
		fallback_shape(size, text, out, rtl)
		return
	}

	out.ascent = shaped.ascent * size
	out.descent = shaped.descent * size
	out.width = shaped.width * size

	pen: f32 = 0
	current: i32 = -1
	for glyph in shaped.glyphs {
		starts := i32(glyph.cluster) > current
		if rtl {
			starts = current < 0 || i32(glyph.cluster) < current
		}
		if starts {
			current = i32(glyph.cluster)
			append(&out.clusters, Cluster{offset = current, x = pen * size})
		}
		pen += glyph.advance
	}

	for cluster_idx in 0 ..< len(out.clusters) {
		cluster_end := out.width
		if cluster_idx + 1 < len(out.clusters) {
			cluster_end = out.clusters[cluster_idx + 1].x
		}
		cluster := &out.clusters[cluster_idx]
		cluster.w = max(cluster_end - cluster.x, 0)
	}
	if rtl {
		slice.reverse(out.clusters[:])
	}
}
