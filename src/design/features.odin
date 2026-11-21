package design

import "core:fmt"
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

MAX_FEATURE_VALUE :: 99

numeric_tag :: proc(word: string) -> (string, bool) {
	for keyword in NUMERIC_KEYWORDS {
		if keyword[0] == word {
			return keyword[1], true
		}
	}
	return "", false
}

feature_numeric :: proc(feature: Font_Feature) -> bool {
	if feature.value != 1 {
		return false
	}

	for keyword in NUMERIC_KEYWORDS {
		if keyword[1] == feature.tag {
			return true
		}
	}
	return false
}

features_list :: proc(features: Font_Features) -> [dynamic]Font_Feature {
	out: [dynamic]Font_Feature
	for part in strings.fields(string(features)) {
		tag, value, has_value := cut(part, "=")
		feature := Font_Feature{tag, 1}
		if has_value {
			feature.value, _ = css_int(value)
		}
		append(&out, feature)
	}
	return out
}

features_of :: proc(list: []Font_Feature) -> Font_Features {
	list := slice.clone(list)
	slice.stable_sort_by(list, proc(a, b: Font_Feature) -> bool {return a.tag < b.tag})

	compact: [dynamic]Font_Feature
	for feature in list {
		if len(compact) > 0 {
			last := compact[len(compact) - 1]
			if last.tag == feature.tag {
				continue
			}
		}
		append(&compact, feature)
	}

	parts: [dynamic]string
	for feature in compact {
		if feature.value == 1 {
			append(&parts, feature.tag)
		} else {
			value := fmt.aprintf("%d", feature.value)
			append(&parts, strings.concatenate({feature.tag, "=", value}))
		}
	}

	return Font_Features(strings.join(parts[:], " "))
}

// features_split separates what font-variant-numeric and font-feature-settings each set.
features_split :: proc(features: Font_Features) -> ([dynamic]Font_Feature, [dynamic]Font_Feature) {
	numeric: [dynamic]Font_Feature
	settings: [dynamic]Font_Feature
	for feature in features_list(features) {
		if feature_numeric(feature) {
			append(&numeric, feature)
		} else {
			append(&settings, feature)
		}
	}
	return numeric, settings
}

valid_tag :: proc(tag: string) -> bool {
	if len(tag) != 4 {
		return false
	}

	for r in tag {
		printable := r >= 0x20 && r <= 0x7e
		reserved := r == ' ' || r == '=' || r == '"' || r == '\''
		if !printable || reserved {
			return false
		}
	}
	return true
}

// features_with_numeric applies font-variant-numeric over inherited features: it replaces what
// font-variant-numeric set before and keeps font-feature-settings.
features_with_numeric :: proc(features: Font_Features, value: string) -> (Font_Features, bool) {
	set: [dynamic]Font_Feature
	if value != "normal" {
		for word in strings.fields(value) {
			tag, ok := numeric_tag(word)
			if !ok {
				return "", false
			}
			append(&set, Font_Feature{tag, 1})
		}
	}

	_, settings := features_split(features)
	// Settings win over the variant, as in CSS.
	append(&settings, ..set[:])
	return features_of(settings[:]), true
}

// features_with_settings applies font-feature-settings over inherited features, such as "tnum",
// "ss01" on, "cv11" 2 or "liga" 0.
features_with_settings :: proc(features: Font_Features, value: string) -> (Font_Features, bool) {
	numeric, _ := features_split(features)
	if strings.equal_fold(value, "normal") {
		return features_of(numeric[:]), true
	}

	set: [dynamic]Font_Feature
	for part in split_top(value, ',') {
		words := strings.fields(part)
		if len(words) == 0 || len(words) > 2 {
			return "", false
		}

		tag := strings.trim(words[0], `"'`)
		if !valid_tag(tag) {
			return "", false
		}

		feature := Font_Feature{tag, 1}
		if len(words) == 2 {
			switch words[1] {
			case "on":
			case "off":
				feature.value = 0
			case:
				number, ok := css_int(words[1])
				if !ok || number < 0 || number > MAX_FEATURE_VALUE {
					return "", false
				}
				feature.value = number
			}
		}

		append(&set, feature)
	}

	if len(set) > MAX_FONT_FEATURES {
		return "", false
	}

	// The last of a tag wins; settings win over the variant.
	slice.reverse(set[:])
	append(&set, ..numeric[:])
	return features_of(set[:]), true
}

// features_css writes features as the declarations that turn parent into it.
features_css :: proc(features, parent: Font_Features) -> [dynamic]Decl {
	numeric, settings := features_split(features)
	parent_numeric, parent_settings := features_split(parent)
	decls: [dynamic]Decl

	if !slice.equal(numeric[:], parent_numeric[:]) {
		words: [dynamic]string
		for feature in numeric {
			// Go ranges over a map here; every tag has one keyword, so order follows numeric.
			for keyword in NUMERIC_KEYWORDS {
				if keyword[1] == feature.tag {
					append(&words, keyword[0])
				}
			}
		}

		value := strings.join(words[:], " ")
		if value == "" {
			value = "normal"
		}
		append(&decls, Decl{"font-variant-numeric", value})
	}

	if !slice.equal(settings[:], parent_settings[:]) {
		parts: [dynamic]string
		for feature in settings {
			if feature.value == 1 {
				append(&parts, fmt.aprintf("%q", feature.tag))
			} else {
				append(&parts, fmt.aprintf("%q %d", feature.tag, feature.value))
			}
		}

		value := strings.join(parts[:], ", ")
		if value == "" {
			value = "normal"
		}
		append(&decls, Decl{"font-feature-settings", value})
	}

	return decls
}
