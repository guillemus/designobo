#+feature dynamic-literals
package design

import "base:runtime"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:unicode/utf8"

// The Google Fonts families the renderer can load, which font-family values are checked against.

Font :: struct {
	family:   string,
	category: string,
	weights:  []int,
	italics:  []int,
	wght:     []f64,
}

GOOGLE_FONTS :: #load("google_fonts.tsv", string)

@(private = "file")
fonts_once: sync.Once
@(private = "file")
google_fonts: [dynamic]Font
@(private = "file")
font_indexes: map[string]int

@(private = "file")
load_fonts :: proc() {
	sync.once_do(&fonts_once, read_fonts)
}

// read_fonts builds the table once for the whole process, so it is never on a caller's allocator.
@(private = "file")
read_fonts :: proc() {
	context.allocator = runtime.heap_allocator()
	font_indexes = make(map[string]int)

	ints :: proc(s: string) -> []int {
		parts := strings.split(s, ",")
		out := make([dynamic]int)
		for p in parts do if n, ok := strconv.parse_int(p, 10); ok do append(&out, n)
		return out[:]
	}

	rest := GOOGLE_FONTS
	for line in strings.split_lines_iterator(&rest) {
		if line == "" || line[0] == '#' do continue
		cols := strings.split(line, "	")
		if len(cols) < 5 do continue

		font := Font {
			family   = cols[0],
			category = cols[1],
			weights  = ints(cols[2]),
			italics  = ints(cols[3]),
		}

		wght := ints(cols[4])
		font.wght = make([]f64, len(wght))
		for w, i in wght do font.wght[i] = f64(w)

		font_indexes[lower(font.family)] = len(google_fonts)
		append(&google_fonts, font)
	}
}

@(private = "file")
custom_fonts: ^map[string]Font

lookup_font :: proc(family: string) -> (Font, bool) {
	if fonts := sync.atomic_load_explicit(&custom_fonts, .Acquire); fonts != nil {
		if font, ok := fonts[lower(family)]; ok do return font, true
	}
	return lookup_google_font(family)
}

lookup_google_font :: proc(family: string) -> (Font, bool) {
	load_fonts()
	index, ok := font_indexes[lower(family)]
	if !ok do return {}, false
	return google_fonts[index], true
}

register_font :: proc(font: Font) {
	context.allocator = runtime.heap_allocator()
	f := font
	f.family = strings.clone(font.family)
	f.category = strings.clone(font.category)
	f.weights = slice.clone(font.weights)
	f.italics = slice.clone(font.italics)
	f.wght = slice.clone(font.wght)

	next := new(map[string]Font)
	next^ = make(map[string]Font)
	if old := sync.atomic_load_explicit(&custom_fonts, .Acquire); old != nil {
		for k, v in old do next[k] = v
	}
	next[lower(f.family)] = f
	sync.atomic_store_explicit(&custom_fonts, next, .Release)
}

custom_font_families :: proc(allocator := context.allocator) -> [dynamic]string {
	out := make([dynamic]string, allocator)
	if fonts := sync.atomic_load_explicit(&custom_fonts, .Acquire); fonts != nil {
		for _, f in fonts do append(&out, f.family)
	}
	slice.sort(out[:])
	return out
}

match_fonts :: proc(indexes: []int, query: string) -> [dynamic]int {
	query := lower(strings.join(strings.fields(query)[:], " "))
	out: [dynamic]int
	if query == "" {
		append(&out, ..indexes)
		return out
	}

	starts, words, contains_: [dynamic]int

	for index in indexes {
		family := lower(google_fonts[index].family)
		switch {
		case strings.has_prefix(family, query):
			append(&starts, index)
		case strings.contains(family, strings.concatenate({" ", query})):
			append(&words, index)
		case strings.contains(family, query):
			append(&contains_, index)
		}
	}

	append(&out, ..starts[:])
	append(&out, ..words[:])
	append(&out, ..contains_[:])
	return out
}

// Edit distance is quadratic; no family is this long.
MAX_FONT_QUERY :: 64

// nearest_fonts suggests up to n Google Fonts families for a name that is not one: those it
// starts or contains first, then the closest by edit distance, popular families first on ties.
nearest_fonts :: proc(name: string, n: int) -> [dynamic]string {
	load_fonts()
	query := lower(strings.join(strings.fields(name)[:], " "))
	if query == "" || n <= 0 do return nil

	all := make([]int, len(google_fonts))
	for i in 0 ..< len(all) do all[i] = i
	matched := match_fonts(all, query)

	Scored :: struct {
		index, distance: int,
	}
	close: [dynamic]Scored
	limit := max(2, len(query) / 3)

	for font, index in google_fonts {
		if len(query) > MAX_FONT_QUERY do break
		if d := edit_distance(query, lower(font.family)); d <= limit do append(&close, Scored{index, d})
	}

	slice.stable_sort_by(close[:], proc(a, b: Scored) -> bool {return a.distance < b.distance})

	names: [dynamic]string
	add :: proc(names: ^[dynamic]string, n, index: int) {
		family := google_fonts[index].family
		if len(names) < n && !slice.contains(names[:], family) do append(names, family)
	}

	for c in close do if c.distance <= 1 do add(&names, n, c.index)
	for index in matched do add(&names, n, index)
	for c in close do add(&names, n, c.index)

	// "Geist Sans" is no family, but "Geist" is.
	if first, _, found := cut(query, " "); found && len(first) >= 4 {
		for index in match_fonts(all, first) {
			if strings.has_prefix(lower(google_fonts[index].family), first) do add(&names, n, index)
		}
	}

	return names
}

edit_distance :: proc(a, b: string) -> int {
	ar := utf8_runes(a)
	br := utf8_runes(b)

	prev := make([]int, len(br) + 1)
	for j in 0 ..< len(prev) do prev[j] = j

	for i in 1 ..= len(ar) {
		cur := make([]int, len(br) + 1)
		cur[0] = i
		for j in 1 ..= len(br) {
			cost := ar[i - 1] == br[j - 1] ? 0 : 1
			cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
		}
		prev = cur
	}

	return prev[len(br)]
}

utf8_runes :: proc(s: string) -> []rune {
	out := make([]rune, utf8.rune_count(s))
	i := 0
	for r in s {
		out[i] = r
		i += 1
	}
	return out
}

_ :: strings
