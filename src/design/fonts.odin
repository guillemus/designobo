#+feature dynamic-literals
package design

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:sync"

// The Google Fonts families the renderer can load, which font-family values are checked against.

Font :: struct {
	family:   string,
	category: string,
	weights:  []int,
	italics:  []int,
	wght:     []f64,
}

GOOGLE_FONTS_JSON :: #load("google_fonts.json", string)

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
	v, err := json_parse(GOOGLE_FONTS_JSON)
	if err != "" do panic("design: read google_fonts.json")
	list, _ := v.(^Json_Array)
	font_indexes = make(map[string]int)
	ints :: proc(v: Json) -> []int {
		a, _ := v.(^Json_Array)
		if a == nil do return nil
		out := make([]int, len(a.items))
		for item, i in a.items {
			n, _ := item.(Json_Number)
			out[i] = int(n.value)
		}
		return out
	}
	for item in list.items {
		o, _ := item.(^Json_Object)
		font := Font {
			family   = wire_str(o, "family"),
			category = wire_str(o, "category"),
		}
		if w, ok := json_get(o, "weights"); ok do font.weights = ints(w)
		if w, ok := json_get(o, "italics"); ok do font.italics = ints(w)
		if w, ok := json_get(o, "wght"); ok {
			a, _ := w.(^Json_Array)
			if a != nil {
				font.wght = make([]f64, len(a.items))
				for x, i in a.items {
					n, _ := x.(Json_Number)
					font.wght[i] = n.value
				}
			}
		}
		font_indexes[lower(font.family)] = len(google_fonts)
		append(&google_fonts, font)
	}
}

lookup_font :: proc(family: string) -> (Font, bool) {
	load_fonts()
	index, ok := font_indexes[lower(family)]
	if !ok do return {}, false
	return google_fonts[index], true
}

match_fonts :: proc(indexes: []int, query: string) -> [dynamic]int {
	query := lower(join(fields(query)[:], " "))
	out: [dynamic]int
	if query == "" {
		append(&out, ..indexes)
		return out
	}
	starts, words, contains_: [dynamic]int
	for index in indexes {
		family := lower(google_fonts[index].family)
		switch {
		case has_prefix(family, query):
			append(&starts, index)
		case contains(family, concat(" ", query)):
			append(&words, index)
		case contains(family, query):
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
	query := lower(join(fields(name)[:], " "))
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
			if has_prefix(lower(google_fonts[index].family), first) do add(&names, n, index)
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
	out: [dynamic]rune
	for r in s do append(&out, r)
	return out[:]
}

_ :: strings
