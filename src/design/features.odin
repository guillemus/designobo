#+feature dynamic-literals
package design

import "core:slice"
import "core:strings"

// Font_Features are OpenType features as HarfBuzz writes them, sorted by tag and space
// separated: "cv11=2 liga=0 tnum". Empty is the font's defaults.
Font_Features :: distinct string

Font_Feature :: struct {
	tag:   string,
	value: int,
}

// NUMERIC_KEYWORDS are font-variant-numeric's values. Stored features from them are the tag with
// value 1; every other feature came from font-feature-settings.
NUMERIC_KEYWORDS := [][2]string {
	{"lining-nums", "lnum"},
	{"oldstyle-nums", "onum"},
	{"proportional-nums", "pnum"},
	{"tabular-nums", "tnum"},
	{"diagonal-fractions", "frac"},
	{"stacked-fractions", "afrc"},
	{"ordinal", "ordn"},
	{"slashed-zero", "zero"},
}

MAX_FONT_FEATURES :: 32

numeric_tag :: proc(word: string) -> (string, bool) {
	for kv in NUMERIC_KEYWORDS do if kv[0] == word do return kv[1], true
	return "", false
}

feature_numeric :: proc(f: Font_Feature) -> bool {
	if f.value != 1 do return false
	for kv in NUMERIC_KEYWORDS do if kv[1] == f.tag do return true
	return false
}

features_list :: proc(ff: Font_Features) -> [dynamic]Font_Feature {
	out: [dynamic]Font_Feature
	for part in fields(string(ff)) {
		tag, value, has_value := cut(part, "=")
		f := Font_Feature{tag, 1}
		if has_value {
			f.value, _ = atoi(value)
		}
		append(&out, f)
	}
	return out
}

features_of :: proc(list: []Font_Feature) -> Font_Features {
	list := slice.clone(list)
	slice.stable_sort_by(list, proc(a, b: Font_Feature) -> bool {return a.tag < b.tag})
	compact: [dynamic]Font_Feature
	for f in list {
		if len(compact) > 0 && compact[len(compact) - 1].tag == f.tag do continue
		append(&compact, f)
	}
	parts: [dynamic]string
	for f in compact {
		if f.value == 1 do append(&parts, f.tag)
		else do append(&parts, concat(f.tag, "=", itoa(f.value)))
	}
	return Font_Features(strings.join(parts[:], " "))
}

// features_split separates what font-variant-numeric and font-feature-settings each set.
features_split :: proc(ff: Font_Features) -> (numeric, settings: [dynamic]Font_Feature) {
	for f in features_list(ff) {
		if feature_numeric(f) do append(&numeric, f)
		else do append(&settings, f)
	}
	return
}

// features_valid reports features as features_of writes them, so the renderer can read them.
features_valid :: proc(ff: Font_Features) -> bool {
	list := features_list(ff)
	if len(list) > MAX_FONT_FEATURES || features_of(list[:]) != ff do return false
	for f in list do if !valid_tag(f.tag) || f.value < 0 do return false
	return true
}

valid_tag :: proc(tag: string) -> bool {
	if len(tag) != 4 do return false
	for r in tag {
		if r < 0x20 || r > 0x7e || r == ' ' || r == '=' || r == '"' || r == '\'' do return false
	}
	return true
}

// features_with_numeric applies font-variant-numeric over inherited features: it replaces what
// font-variant-numeric set before and keeps font-feature-settings.
features_with_numeric :: proc(ff: Font_Features, value: string) -> (Font_Features, bool) {
	set: [dynamic]Font_Feature
	if value != "normal" {
		for word in fields(value) {
			tag, ok := numeric_tag(word)
			if !ok do return "", false
			append(&set, Font_Feature{tag, 1})
		}
	}
	_, settings := features_split(ff)
	// Settings win over the variant, as in CSS.
	append(&settings, ..set[:])
	return features_of(settings[:]), true
}

// features_with_settings applies font-feature-settings over inherited features, such as "tnum",
// "ss01" on, "cv11" 2 or "liga" 0.
features_with_settings :: proc(ff: Font_Features, value: string) -> (Font_Features, bool) {
	numeric, _ := features_split(ff)
	if equal_fold(value, "normal") do return features_of(numeric[:]), true

	set: [dynamic]Font_Feature
	for part in split_top(value, ',') {
		words := fields(part)
		if len(words) == 0 || len(words) > 2 do return "", false
		tag := trim(words[0], `"'`)
		if !valid_tag(tag) do return "", false
		f := Font_Feature{tag, 1}
		if len(words) == 2 {
			switch words[1] {
			case "on":
			case "off":
				f.value = 0
			case:
				n, ok := atoi(words[1])
				if !ok || n < 0 || n > 99 do return "", false
				f.value = n
			}
		}
		append(&set, f)
	}
	if len(set) > MAX_FONT_FEATURES do return "", false
	// The last of a tag wins; settings win over the variant.
	slice.reverse(set[:])
	append(&set, ..numeric[:])
	return features_of(set[:]), true
}

features_equal :: proc(a, b: []Font_Feature) -> bool {
	if len(a) != len(b) do return false
	for f, i in a do if f != b[i] do return false
	return true
}

// features_css writes ff as the declarations that turn parent into it.
features_css :: proc(ff, parent: Font_Features) -> [dynamic]Decl {
	numeric, settings := features_split(ff)
	parent_numeric, parent_settings := features_split(parent)
	decls: [dynamic]Decl
	if !features_equal(numeric[:], parent_numeric[:]) {
		words: [dynamic]string
		for f in numeric {
			// Go ranges over a map here; every tag has one keyword, so order follows numeric.
			for kv in NUMERIC_KEYWORDS do if kv[1] == f.tag do append(&words, kv[0])
		}
		v := strings.join(words[:], " ")
		if v == "" do v = "normal"
		append(&decls, Decl{"font-variant-numeric", v})
	}
	if !features_equal(settings[:], parent_settings[:]) {
		parts: [dynamic]string
		for f in settings {
			if f.value == 1 do append(&parts, quote(f.tag))
			else do append(&parts, concat(quote(f.tag), " ", itoa(f.value)))
		}
		v := strings.join(parts[:], ", ")
		if v == "" do v = "normal"
		append(&decls, Decl{"font-feature-settings", v})
	}
	return decls
}
