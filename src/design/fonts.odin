package design

import "base:runtime"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:unicode/utf8"

// The Google Fonts families the renderer can load, which font-family values are checked against.

Font :: struct {
	family:       string,
	// In lower case, to search by. Only Google Fonts have it.
	lower_family: string,
	category:     string,
	weights:      []int,
	italics:      []int,
	wght:         []f64,
	symbols:      bool,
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

	parse_ints :: proc(text: string) -> []int {
		parts := strings.split(text, ",")
		numbers := make([dynamic]int)
		for part in parts {
			if number, ok := strconv.parse_int(part, 10); ok {
				append(&numbers, number)
			}
		}

		return numbers[:]
	}

	rest := GOOGLE_FONTS
	for line in strings.split_lines_iterator(&rest) {
		if line == "" || line[0] == '#' {
			continue
		}

		columns := strings.split(line, "	")
		if len(columns) < 5 do continue

		font := Font {
			family   = columns[0],
			category = columns[1],
			weights  = parse_ints(columns[2]),
			italics  = parse_ints(columns[3]),
			symbols  = len(columns) > 5 && columns[5] == "1",
		}

		axis_weights := parse_ints(columns[4])
		font.wght = make([]f64, len(axis_weights))
		for weight, i in axis_weights {
			font.wght[i] = f64(weight)
		}

		font.lower_family = lower(font.family)
		font_indexes[font.lower_family] = len(google_fonts)
		append(&google_fonts, font)
	}
}

@(private = "file")
custom_fonts: ^map[string]Font

lookup_font :: proc(family: string) -> (Font, bool) {
	if fonts := sync.atomic_load_explicit(&custom_fonts, .Acquire); fonts != nil {
		if font, ok := fonts[lower(family)]; ok {
			return font, true
		}
	}

	if font, ok := lookup_google_font(family); ok {
		return font, true
	}

	return lookup_installed_font(family)
}

@(private = "file")
installed_fonts: ^map[string]Font

lookup_installed_font :: proc(family: string) -> (Font, bool) {
	if fonts := sync.atomic_load_explicit(&installed_fonts, .Acquire); fonts != nil {
		if font, ok := fonts[lower(family)]; ok {
			return font, true
		}
	}

	return {}, false
}

set_installed_fonts :: proc(list: []Font) {
	context.allocator = runtime.heap_allocator()
	next_fonts := new(map[string]Font)
	next_fonts^ = make(map[string]Font)
	for font in list {
		registered := font
		registered.family = strings.clone(font.family)
		registered.category = strings.clone(font.category)
		registered.weights = slice.clone(font.weights)
		registered.italics = slice.clone(font.italics)
		registered.wght = slice.clone(font.wght)
		next_fonts[lower(registered.family)] = registered
	}

	sync.atomic_store_explicit(&installed_fonts, next_fonts, .Release)
}

installed_font_list :: proc(allocator := context.allocator) -> [dynamic]Font {
	list := make([dynamic]Font, allocator)
	if fonts := sync.atomic_load_explicit(&installed_fonts, .Acquire); fonts != nil {
		for _, font in fonts {
			append(&list, font)
		}
	}

	slice.sort_by(list[:], proc(a, b: Font) -> bool {
		return(
			strings.to_lower(a.family, context.temp_allocator) <
			strings.to_lower(b.family, context.temp_allocator) \
		)
	})
	return list
}

lookup_google_font :: proc(family: string) -> (Font, bool) {
	load_fonts()
	index, ok := font_indexes[lower(family)]
	if !ok do return {}, false

	return google_fonts[index], true
}

register_font :: proc(font: Font) {
	context.allocator = runtime.heap_allocator()
	registered := font
	registered.family = strings.clone(font.family)
	registered.category = strings.clone(font.category)
	registered.weights = slice.clone(font.weights)
	registered.italics = slice.clone(font.italics)
	registered.wght = slice.clone(font.wght)

	next_fonts := new(map[string]Font)
	next_fonts^ = make(map[string]Font)
	if old_fonts := sync.atomic_load_explicit(&custom_fonts, .Acquire); old_fonts != nil {
		for family_key, old_font in old_fonts {
			next_fonts[family_key] = old_font
		}
	}

	next_fonts[lower(registered.family)] = registered
	sync.atomic_store_explicit(&custom_fonts, next_fonts, .Release)
}

unregister_font :: proc(family: string) {
	context.allocator = runtime.heap_allocator()
	next_fonts := new(map[string]Font)
	next_fonts^ = make(map[string]Font)
	if old_fonts := sync.atomic_load_explicit(&custom_fonts, .Acquire); old_fonts != nil {
		for family_key, old_font in old_fonts {
			if family_key != lower(family) {
				next_fonts[family_key] = old_font
			}
		}
	}

	sync.atomic_store_explicit(&custom_fonts, next_fonts, .Release)
}

google_font_list :: proc() -> []Font {
	load_fonts()
	return google_fonts[:]
}

custom_font_list :: proc(allocator := context.allocator) -> [dynamic]Font {
	list := make([dynamic]Font, allocator)
	if fonts := sync.atomic_load_explicit(&custom_fonts, .Acquire); fonts != nil {
		for _, font in fonts {
			append(&list, font)
		}
	}

	slice.sort_by(list[:], proc(a, b: Font) -> bool {
		allocator := context.temp_allocator
		return strings.to_lower(a.family, allocator) < strings.to_lower(b.family, allocator)
	})
	return list
}

custom_font_families :: proc(allocator := context.allocator) -> [dynamic]string {
	families := make([dynamic]string, allocator)
	if fonts := sync.atomic_load_explicit(&custom_fonts, .Acquire); fonts != nil {
		for _, font in fonts {
			append(&families, font.family)
		}
	}

	slice.sort(families[:])
	return families
}

match_fonts :: proc(indexes: []int, query: string) -> [dynamic]int {
	query_words := strings.fields(query)
	joined_query := strings.join(query_words[:], " ")
	query := lower(joined_query)

	matches: [dynamic]int
	if query == "" {
		append(&matches, ..indexes)
		return matches
	}

	starts_with_query: [dynamic]int
	word_starts_with_query: [dynamic]int
	contains_query: [dynamic]int

	query_as_word := strings.concatenate({" ", query})
	for index in indexes {
		family := google_fonts[index].lower_family
		switch {
		case strings.has_prefix(family, query):
			append(&starts_with_query, index)
		case strings.contains(family, query_as_word):
			append(&word_starts_with_query, index)
		case strings.contains(family, query):
			append(&contains_query, index)
		}
	}

	append(&matches, ..starts_with_query[:])
	append(&matches, ..word_starts_with_query[:])
	append(&matches, ..contains_query[:])
	return matches
}

// Edit distance is quadratic; no family is this long.
MAX_FONT_QUERY :: 64
MIN_FIRST_WORD_LENGTH :: 4

// nearest_fonts suggests up to max_count Google Fonts families for a name that is not one: those it
// starts or contains first, then the closest by edit distance, popular families first on ties.
nearest_fonts :: proc(name: string, max_count: int) -> [dynamic]string {
	load_fonts()
	name_words := strings.fields(name)
	joined_name := strings.join(name_words[:], " ")
	query := lower(joined_name)
	if query == "" || max_count <= 0 {
		return nil
	}

	all_indexes := make([]int, len(google_fonts))
	for i in 0 ..< len(all_indexes) {
		all_indexes[i] = i
	}
	matched := match_fonts(all_indexes, query)

	Scored :: struct {
		index, distance: int,
	}
	close_fonts: [dynamic]Scored
	max_distance := max(2, len(query) / 3)
	query_length := utf8.rune_count(query)

	for font, index in google_fonts {
		if len(query) > MAX_FONT_QUERY do break

		// Names this unlike in length are at least that far apart.
		length_difference := abs(utf8.rune_count(font.lower_family) - query_length)
		if length_difference > max_distance do continue

		distance := edit_distance(query, font.lower_family)
		if distance <= max_distance {
			append(&close_fonts, Scored{index, distance})
		}
	}

	by_distance :: proc(a, b: Scored) -> bool {
		return a.distance < b.distance
	}
	slice.stable_sort_by(close_fonts[:], by_distance)

	names: [dynamic]string
	add_family :: proc(names: ^[dynamic]string, max_count, index: int) {
		family := google_fonts[index].family
		if len(names) < max_count && !slice.contains(names[:], family) {
			append(names, family)
		}
	}

	for scored in close_fonts {
		if scored.distance <= 1 {
			add_family(&names, max_count, scored.index)
		}
	}
	for index in matched {
		add_family(&names, max_count, index)
	}
	for scored in close_fonts {
		add_family(&names, max_count, scored.index)
	}

	// "Geist Sans" is no family, but "Geist" is.
	first_word, _, found := cut(query, " ")
	if found && len(first_word) >= MIN_FIRST_WORD_LENGTH {
		first_word_matches := match_fonts(all_indexes, first_word)
		for index in first_word_matches {
			family := google_fonts[index].lower_family
			if strings.has_prefix(family, first_word) {
				add_family(&names, max_count, index)
			}
		}
	}

	return names
}

edit_distance :: proc(a, b: string) -> int {
	a_runes := utf8_runes(a)
	b_runes := utf8_runes(b)

	previous_row := make([]int, len(b_runes) + 1)
	for j in 0 ..< len(previous_row) {
		previous_row[j] = j
	}

	current_row := make([]int, len(b_runes) + 1)
	for i in 1 ..= len(a_runes) {
		current_row[0] = i
		for j in 1 ..= len(b_runes) {
			cost := 1
			if a_runes[i - 1] == b_runes[j - 1] {
				cost = 0
			}

			current_row[j] = min(
				previous_row[j] + 1,
				current_row[j - 1] + 1,
				previous_row[j - 1] + cost,
			)
		}

		previous_row, current_row = current_row, previous_row
	}

	return previous_row[len(b_runes)]
}

utf8_runes :: proc(text: string) -> []rune {
	runes := make([]rune, utf8.rune_count(text))
	i := 0
	for r in text {
		runes[i] = r
		i += 1
	}

	return runes
}

_ :: strings
