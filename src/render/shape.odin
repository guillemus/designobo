package renderer

import "core:c"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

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
}
Shaped_Flags :: bit_set[Shaped_Flag;u8]

Shaped_Glyph :: struct {
	id:      u32, // glyph index in `font`
	cluster: u32, // byte offset in the paragraph of the glyph's first codepoint
	adv:     f32, // em
	ox, oy:  f32, // em, oy up
	font:    u16,
	level:   u8, // bidi embedding level: even is left to right
	flags:   Shaped_Flags,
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
	buf:          Hb_Buffer,
	scripts:      rawptr, // SheenBidi script locator
	cache:        map[u64]Shaped,
	pool:         [dynamic]Shaped_Glyph,
	// Scratch, per byte of the paragraph: BF_* bits of the character starting there, its bidi
	// level, script and font.
	bf:           [dynamic]u8,
	levels:       [dynamic]u8,
	script:       [dynamic]u32,
	font:         [dynamic]i32,
	brks:         [dynamic]u8,
	run:          [dynamic]Shaped_Glyph,
	families:     [dynamic]int, // a span's fallback fonts, best first
	feats:        [dynamic]Hb_Feature, // the paragraph's features, by byte range
	// Interned OpenType feature sets of text and spans; 0 is none.
	feature_sets: [dynamic][]Hb_Feature,
	feature_ids:  map[string]u16,
}

BF_SOFT :: 1 // a line may break before the character (UAX #14)
BF_GRAPHEME :: 2 // the character starts a user-perceived character
BF_HIDDEN :: 4 // no loaded font covers the character yet

SHAPE_POOL_MAX :: 600_000 // glyphs; the cache restarts empty past this at the next frame

shaper_init :: proc(sh: ^Shaper) {
	sh.buf = hb_buffer_create()
	sh.scripts = SBScriptLocatorCreate()

	sh.cache = make(map[u64]Shaped, 1024, st.alloc)
	sh.pool = make([dynamic]Shaped_Glyph, 0, 1 << 14, st.alloc)

	for arr in ([]^[dynamic]u8{&sh.bf, &sh.levels, &sh.brks}) {
		arr^ = make([dynamic]u8, 0, 256, st.alloc)
	}

	sh.script = make([dynamic]u32, 0, 256, st.alloc)
	sh.font = make([dynamic]i32, 0, 256, st.alloc)
	sh.run = make([dynamic]Shaped_Glyph, 0, 256, st.alloc)
	sh.families = make([dynamic]int, 0, 16, st.alloc)
	sh.feats = make([dynamic]Hb_Feature, 0, 16, st.alloc)
	sh.feature_sets = make([dynamic][]Hb_Feature, 0, 16, st.alloc)
	append(&sh.feature_sets, nil)
	sh.feature_ids = make(map[string]u16, 16, st.alloc)
}

// Interns features as the document writes them, "tnum cv11=2 liga=0", for Node.features and
// Span.features. Sets are few and never freed, so their ids can key the shape cache.
feature_intern :: proc(s: string) -> u16 {
	sh := &st.shaper
	if s == "" {
		return 0
	}
	if id, ok := sh.feature_ids[s]; ok {
		return id
	}
	if len(sh.feature_sets) > int(max(u16)) {
		return 0
	}

	set := make([dynamic]Hb_Feature, 0, 4, st.alloc)
	rest := s

	for part in strings.fields_iterator(&rest) {
		tag, _, value := strings.partition(part, "=")
		if len(tag) != 4 {
			continue
		}

		v: u32 = 1
		if value != "" {
			n, ok := strconv.parse_uint(value, 10)
			if !ok {
				continue
			}
			v = u32(n)
		}

		append(&set, Hb_Feature{hb_tag(tag), v, 0, max(u32)})
	}

	id := u16(len(sh.feature_sets))
	append(&sh.feature_sets, set[:])
	sh.feature_ids[strings.clone(s, st.alloc)] = id
	return id
}

shape_cache_clear :: proc() {
	clear(&st.shaper.cache)
	clear(&st.shaper.pool)
}

shape_cache_trim :: proc() {
	if len(st.shaper.pool) > SHAPE_POOL_MAX {
		shape_cache_clear()
	}
}

shaped_glyphs :: #force_inline proc(s: Shaped) -> []Shaped_Glyph {
	return st.shaper.pool[s.first:][:s.count]
}

@(private = "file")
fnv :: #force_inline proc(h: u64, v: u64) -> u64 {
	return (h ~ v) * 0x100000001b3
}

shape_key :: proc(text: string, runs: []Shape_Run, no_ligatures: bool, dir: Text_Dir) -> u64 {
	h: u64 = 0xcbf29ce484222325

	for b in transmute([]u8)text {
		h = fnv(h, u64(b))
	}

	for r in runs {
		h = fnv(h, u64(r.from) << 32 | u64(r.font))
		h = fnv(h, u64(r.features))
	}

	return fnv(h, u64(dir) << 1 | u64(no_ligatures))
}

// Shapes one paragraph. `runs` cover `text` from byte 0 to its end without gaps.
shape_paragraph :: proc(text: string, runs: []Shape_Run, no_ligatures: bool, dir: Text_Dir) -> Shaped {
	sh := &st.shaper
	key := shape_key(text, runs, no_ligatures, dir)
	if s, ok := sh.cache[key]; ok {
		return s
	}

	result := Shaped {
		first = u32(len(sh.pool)),
	}

	n := len(text)

	for arr in ([]^[dynamic]u8{&sh.bf, &sh.levels, &sh.brks}) {
		resize(arr, n + 1)
	}
	resize(&sh.script, n + 1)
	resize(&sh.font, n + 1)

	if n == 0 {
		sh.cache[key] = result
		return result
	}

	bytes := raw_data(text)

	// Breaks: libunibreak marks the opportunity after each character's last byte.
	set_linebreaks_utf8(bytes, c.size_t(n), nil, raw_data(sh.brks))

	for &b in sh.bf[:n] {
		b = 0
	}

	for _, off in text {
		if off > 0 && (sh.brks[off - 1] == LINEBREAK_ALLOWBREAK || sh.brks[off - 1] == LINEBREAK_MUSTBREAK) {
			sh.bf[off] |= BF_SOFT
		}
	}

	set_graphemebreaks_utf8(bytes, c.size_t(n), nil, raw_data(sh.brks))
	for _, off in text {
		if off == 0 || sh.brks[off - 1] == GRAPHEMEBREAK_BREAK {
			sh.bf[off] |= BF_GRAPHEME
		}
	}

	// Bidi levels per byte. SheenBidi stops a paragraph at a separator other than '\n' (CR, U+2029):
	// the rest continues with the first paragraph's direction.
	seq := SB_Codepoint_Sequence{0, bytes, uint(n)}
	algo := SBAlgorithmCreate(&seq)
	base: u8 = SB_LEVEL_DEFAULT_LTR

	switch dir {
	case .Auto:
	case .Ltr:
		base = 0
	case .Rtl:
		base = 1
	}

	for off := 0; off < n; {
		para := SBAlgorithmCreateParagraph(algo, uint(off), uint(n - off), base)
		if para == nil {
			for &l in sh.levels[off:n] {
				l = base == SB_LEVEL_DEFAULT_LTR ? 0 : base
			}
			break
		}

		if off == 0 {
			result.base_level = SBParagraphGetBaseLevel(para)
			base = result.base_level
		}

		plen := int(SBParagraphGetLength(para))
		copy(sh.levels[off:off + plen], SBParagraphGetLevelsPtr(para)[:plen])
		SBParagraphRelease(para)
		off += max(plen, 1)
	}

	SBAlgorithmRelease(algo)

	// Script runs, with common and inherited characters resolved to their neighbours'.
	SBScriptLocatorLoadCodepoints(sh.scripts, &seq)
	for SBScriptLocatorMoveNext(sh.scripts) {
		agent := SBScriptLocatorGetAgent(sh.scripts)
		script := hb_script_from_iso15924_tag(SBScriptGetUnicodeTag(agent.script))
		for &s in sh.script[agent.offset:][:agent.length] {
			s = script
		}
	}

	han := han_preference(text)
	for r in runs {
		assign_fonts(text, r, han, &result.pending)
	}

	// One HarfBuzz run per maximal range of the same font, level and script.
	clear(&sh.feats)

	if no_ligatures {
		append(&sh.feats, Hb_Feature{hb_tag("liga"), 0, 0, max(u32)}, Hb_Feature{hb_tag("clig"), 0, 0, max(u32)})
	}

	// HarfBuzz matches the ranges against clusters, which are byte offsets of the paragraph.
	for r in runs {
		for f in sh.feature_sets[r.features] {
			append(&sh.feats, Hb_Feature{f.tag, f.value, u32(r.from), u32(r.to)})
		}
	}

	from := 0
	for from < n {
		to := from + 1
		for to < n &&
		    (sh.font[to] == sh.font[from] && sh.levels[to] == sh.levels[from] && sh.script[to] == sh.script[from] ||
				    !utf8.rune_start(text[to])) {
			to += 1
		}

		shape_run(text, from, to, sh.feats[:], &result)
		from = to
	}

	result.count = u32(len(sh.pool)) - result.first
	sh.cache[key] = result
	return result
}

// Picks a face per grapheme of the span: the first, in the order below, that serves all of the
// grapheme's characters (in its slice's ranges and cmap), else one that has its first character,
// else the span's metrics face (.notdef). Faces are asked for as the text needs them.
@(private = "file")
assign_fonts :: proc(text: string, r: Shape_Run, han: Han_Pref, pending: ^bool) {
	sh := &st.shaper
	primary := font_primary(r.font)
	if !font_drawable(primary) || st.styles[primary].state != .Ready {
		// Still loading, or the default font failed too: nothing to draw with yet.
		pending^ = pending^ || !font_drawable(primary)
		for i in r.from ..< r.to {
			sh.font[i] = NO_FACE
			sh.bf[i] |= BF_HIDDEN
		}
		return
	}

	g := r.from
	for g < r.to {
		end := g + 1
		for end < r.to && sh.bf[end] & BF_GRAPHEME == 0 {
			end += 1
		}
		font, hidden := pick_face(text[g:end], primary, han, pending)
		for i in g ..< end {
			sh.font[i] = i32(font)
			if hidden {
				sh.bf[i] |= BF_HIDDEN
			}
		}
		g = end
	}
}

NO_FACE :: -1

// Characters every face can stand in for: controls and invisible format characters.
@(private = "file")
ignorable :: #force_inline proc(cp: rune) -> bool {
	return cp < 0x20 || is_invisible(cp)
}

@(private = "file")
font_covers :: proc(f: ^Font, grapheme: string) -> bool {
	for cp in grapheme {
		if !ignorable(cp) && !font_has(f, cp) {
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
pick_in :: proc(p: ^Pick, style: int) -> (face: int, found: bool) {
	s := &st.styles[style]
	if s.state == .Idle {
		style_request(style)
	}

	switch s.state {
	case .Idle, .Loading:
		p.blocked = true
		return
	case .Failed:
		return
	case .Ready:
	}

	for id in s.faces {
		f := &st.fonts[id]
		if !serves_any(&st.files[f.file], p.grapheme) {
			continue
		}

		if f.state == .Idle && !p.blocked {
			face_request(int(id))
		}

		switch f.state {
		case .Idle, .Loading:
			p.blocked = true
		case .Failed:
		case .Ready:
			if font_covers(f, p.grapheme) {
				return int(id), true
			}
			if p.base < 0 && font_has(f, p.first) {
				p.base = int(id)
			}
		}
	}

	return
}

@(private = "file")
serves_any :: proc(file: ^Font_File, grapheme: string) -> bool {
	for cp in grapheme {
		if !ignorable(cp) && file_has(file, cp) {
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
pick_face :: proc(grapheme: string, primary: int, han: Han_Pref, pending: ^bool) -> (font: int, hidden: bool) {
	sh := &st.shaper
	weight, italic := st.styles[primary].weight, st.styles[primary].italic

	p := Pick {
		grapheme = grapheme,
		first    = -1,
		base     = -1,
	}

	for cp in grapheme {
		if !ignorable(cp) {
			p.first = cp
			break
		}
	}

	if p.first < 0 {
		return notdef_face(primary), false
	}
	presentation := grapheme_presentation(grapheme)

	// Interning grows st.styles: no pointers into it are held across these.
	color := font_intern_lazy(EMOJI_FAMILY, 400)
	mono := font_intern_lazy(TEXT_EMOJI_FAMILY, weight)

	clear(&sh.families)

	if presentation == .Emoji {
		append(&sh.families, color)
	}
	append(&sh.families, primary)

	for id in sh.families {
		if face, found := pick_in(&p, id); found || p.blocked {
			return settle(p, face, found, primary, pending)
		}
	}

	// What the span's faces lack, by fallback rank.
	for rank in 0 ..= 2 {
		for cp in grapheme {
			if ignorable(cp) || style_has(primary, cp) {
				continue
			}
			for family in fallback_families(cp, han) {
				if family_rank(family) != rank {
					continue
				}
				id := font_intern_lazy(family, weight, italic)
				if !contains_int(sh.families[:], id) {
					append(&sh.families, id)
				}
			}
		}
	}

	if presentation == .Emoji || may_be_emoji(p.first) {
		tail := presentation == .Text ? [2]int{mono, color} : [2]int{color, mono}
		for id in tail {
			if !contains_int(sh.families[:], id) {
				append(&sh.families, id)
			}
		}
	}

	// Past a loading face the walk goes on only to ask for manifests.
	for id in sh.families[presentation == .Emoji ? 2 : 1:] {
		if face, found := pick_in(&p, id); found {
			return settle(p, face, true, primary, pending)
		}
	}

	return settle(p, NO_FACE, false, primary, pending)
}

@(private = "file")
settle :: proc(p: Pick, face: int, found: bool, primary: int, pending: ^bool) -> (int, bool) {
	if p.blocked {
		pending^ = true
		return NO_FACE, true
	}
	if found {
		return face, false
	}
	return p.base >= 0 ? p.base : notdef_face(primary), false
}

// The face that draws what no face has: the style's metrics face, as Chrome draws .notdef with
// its first available font.
@(private = "file")
notdef_face :: proc(style: int) -> int {
	s := &st.styles[style]
	if s.metrics >= 0 && st.fonts[s.metrics].state == .Ready {
		return s.metrics
	}
	return NO_FACE
}

// Whether a ready face of the style serves the character.
@(private = "file")
style_has :: proc(style: int, cp: rune) -> bool {
	for id in st.styles[style].faces {
		f := &st.fonts[id]
		if f.state == .Ready && font_has(f, cp) {
			return true
		}
	}
	return false
}

@(private = "file")
contains_int :: proc(list: []int, v: int) -> bool {
	for x in list {
		if x == v {
			return true
		}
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
	pref := Han_Pref.Simplified
	for r in text {
		switch r {
		case 0x3040 ..= 0x30FF:
			return .Japanese
		case 0x1100 ..= 0x11FF, 0xAC00 ..= 0xD7AF, 0x3130 ..= 0x318F:
			pref = .Korean
		}
	}
	return pref
}

// Shapes text[from:to] with its font, level and script, the whole paragraph as context, and
// appends the glyphs to the pool in logical order.
@(private = "file")
shape_run :: proc(text: string, from, to: int, features: []Hb_Feature, result: ^Shaped) {
	sh := &st.shaper
	font := int(sh.font[from])
	f := &st.fonts[font] if font != NO_FACE else nil
	rtl := sh.levels[from] & 1 == 1

	clear(&sh.run)
	if f != nil && f.state == .Ready {
		buf := sh.buf
		hb_buffer_clear_contents(buf)
		hb_buffer_add_utf8(buf, raw_data(text), c.int(len(text)), c.uint(from), c.int(to - from))
		hb_buffer_set_direction(buf, rtl ? HB_DIRECTION_RTL : HB_DIRECTION_LTR)
		hb_buffer_set_script(buf, sh.script[from])

		flags: u32
		if from == 0 {
			flags |= HB_BUFFER_FLAG_BOT
		}
		if to == len(text) {
			flags |= HB_BUFFER_FLAG_EOT
		}

		hb_buffer_set_flags(buf, flags)
		hb_shape(f.hb, buf, raw_data(features), c.uint(len(features)))

		count: c.uint
		infos := hb_buffer_get_glyph_infos(buf, &count)
		pos := hb_buffer_get_glyph_positions(buf, &count)

		for i in 0 ..< int(count) {
			append(
				&sh.run,
				Shaped_Glyph {
					id = infos[i].codepoint,
					cluster = infos[i].cluster,
					adv = f32(pos[i].x_advance) * f.inv_upem,
					ox = f32(pos[i].x_offset) * f.inv_upem,
					oy = f32(pos[i].y_offset) * f.inv_upem,
					font = u16(font),
					level = sh.levels[from],
				},
			)
		}

		// HarfBuzz returns right-to-left runs in visual order.
		if rtl {
			for i in 0 ..< len(sh.run) / 2 {
				sh.run[i], sh.run[len(sh.run) - 1 - i] = sh.run[len(sh.run) - 1 - i], sh.run[i]
			}
		}
	} else {
		// No usable face: one hidden glyph per character keeps clusters and breaks.
		for _, off in text[from:to] {
			append(
				&sh.run,
				Shaped_Glyph{cluster = u32(from + off), font = u16(font), level = sh.levels[from], flags = {.Hidden}},
			)
		}
	}

	prev := -1
	for &g in sh.run {
		at := int(g.cluster)
		cp, _ := utf8.decode_rune(text[at:])
		bits := sh.bf[at]

		if at != prev {
			if bits & BF_SOFT != 0 {
				g.flags += {.Break_Before}
			}
			if bits & BF_GRAPHEME != 0 {
				g.flags += {.Grapheme_Start}
			}
		}

		prev = at

		switch {
		case cp == ' ':
			g.flags += {.Space}
		case cp == '\t':
			g.flags += {.Space, .Hidden}
			g.adv = f.space_adv if f != nil else 0
		case is_invisible(cp) || cp < 0x20:
			g.flags += {.Hidden}
			g.adv, g.ox, g.oy = 0, 0, 0
		case bits & BF_HIDDEN != 0:
			g.flags += {.Hidden}
		}

		append(&sh.pool, g)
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
	hi, lo_odd: u8 = 0, 255

	for lvl, i in levels {
		order[i] = i
		hi = max(hi, lvl)
		if lvl & 1 == 1 {
			lo_odd = min(lo_odd, lvl)
		}
	}

	if hi == 0 {
		return
	}

	for lvl := hi; lvl >= lo_odd && lvl > 0; lvl -= 1 {
		i := 0
		for i < len(order) {
			if levels[order[i]] < lvl {
				i += 1
				continue
			}

			j := i
			for j < len(order) && levels[order[j]] >= lvl {
				j += 1
			}

			for x, y := i, j - 1; x < y; x, y = x + 1, y - 1 {
				order[x], order[y] = order[y], order[x]
			}

			i = j
		}
	}
}
