#+feature dynamic-literals
package design

import "core:fmt"
import "core:strings"
import "core:unicode"

// Styles is a CSS property map as agents send it: camelCase or kebab-case keys; string or number
// values (numbers are px where CSS needs a length, like React); null or "" removes the property.
Styles :: map[string]Json

// strs is a heap copy of its arguments, for returning a list.
strs :: proc(s: ..string) -> []string {
	out := make([]string, len(s))
	copy(out, s)
	return out
}

// normalize_prop turns camelCase (React style) names into CSS names.
normalize_prop :: proc(key: string) -> string {
	key := trim_space(key)
	has_upper := false
	for r in key do if unicode.is_upper(r) do has_upper = true
	if !has_upper do return lower(key)
	s := strings.builder_make()
	for r, i in key {
		if unicode.is_upper(r) {
			if i > 0 do strings.write_byte(&s, '-')
			strings.write_rune(&s, unicode.to_lower(r))
			continue
		}
		strings.write_rune(&s, r)
	}
	name := strings.to_string(s)
	for vendor in ([]string{"webkit-", "moz-", "ms-"}) {
		if has_prefix(name, vendor) do return concat("-", name)
	}
	return name
}

UNITLESS_PROPS := map[string]bool {
	"opacity"            = true,
	"font-weight"        = true,
	"line-height"        = true,
	"flex"               = true,
	"flex-grow"          = true,
	"flex-shrink"        = true,
	"z-index"            = true,
	"order"              = true,
	"aspect-ratio"       = true,
	"-webkit-line-clamp" = true,
	"line-clamp"         = true,
}

style_value :: proc(prop: string, value: Json) -> (string, string) {
	switch v in value {
	case nil, Json_Null:
		return "", ""
	case string:
		return trim_space(v), ""
	case Json_Number:
		return number_value(prop, v.value), ""
	case bool:
		return "", errf("style %s must be a string or a number, not bool", prop)
	case ^Json_Array:
		return "", errf("style %s must be a string or a number, not []interface {}", prop)
	case ^Json_Object:
		return "", errf("style %s must be a string or a number, not map[string]interface {}", prop)
	}
	return "", ""
}

number_value :: proc(prop: string, v: f64) -> string {
	if UNITLESS_PROPS[prop] do return format_float(v)
	return px(v)
}

border_longhands :: proc(side: string) -> []string {
	return strs(concat("border-", side, "-width"), concat("border-", side, "-style"), concat("border-", side, "-color"))
}

// longhands_of lists what a property sets, so removing a shorthand removes all of it.
longhands_of :: proc(prop: string) -> []string {
	each :: proc(prefix, suffix: string, names: [4]string) -> []string {
		out := make([]string, 4)
		for name, i in names do out[i] = concat(prefix, name, suffix)
		return out
	}
	switch prop {
	case "padding":
		return each("padding-", "", SIDES)
	case "padding-inline":
		return strs("padding-left", "padding-right")
	case "padding-block":
		return strs("padding-top", "padding-bottom")
	case "padding-inline-start":
		return strs("padding-left")
	case "padding-inline-end":
		return strs("padding-right")
	case "padding-block-start":
		return strs("padding-top")
	case "padding-block-end":
		return strs("padding-bottom")
	case "margin":
		return each("margin-", "", SIDES)
	case "margin-inline":
		return strs("margin-left", "margin-right")
	case "margin-block":
		return strs("margin-top", "margin-bottom")
	case "margin-inline-start":
		return strs("margin-left")
	case "margin-inline-end":
		return strs("margin-right")
	case "margin-block-start":
		return strs("margin-top")
	case "margin-block-end":
		return strs("margin-bottom")
	case "border":
		out: [dynamic]string
		for side in SIDES do append(&out, ..border_longhands(side))
		return out[:]
	case "border-top", "border-right", "border-bottom", "border-left":
		return border_longhands(trim_prefix(prop, "border-"))
	case "border-width", "border-style", "border-color":
		return each("border-", concat("-", trim_prefix(prop, "border-")), SIDES)
	case "border-radius":
		return each("border-", "-radius", CORNERS)
	case "background":
		return strs("background-color", "background-image", "background-size", "background-position", "background-repeat")
	case "font":
		return strs("font-style", "font-weight", "font-size", "line-height", "font-family")
	case "flex":
		return strs("flex-grow", "flex-shrink", "flex-basis")
	case "flex-flow":
		return strs("flex-direction", "flex-wrap")
	case "gap":
		return strs("row-gap", "column-gap")
	case "inset":
		return strs("top", "right", "bottom", "left")
	case "overflow":
		return strs("overflow-x", "overflow-y")
	case "text-decoration":
		return strs("text-decoration-line", "text-decoration-style", "text-decoration-color", "text-decoration-thickness")
	case "outline":
		return strs("outline-width", "outline-style", "outline-color")
	case "place-items":
		return strs("align-items", "justify-items")
	case "place-content":
		return strs("align-content", "justify-content")
	case "place-self":
		return strs("align-self", "justify-self")
	case "grid-column", "grid-row":
		return strs(concat(prop, "-start"), concat(prop, "-end"))
	case "grid-area":
		return strs("grid-row-start", "grid-column-start", "grid-row-end", "grid-column-end")
	case "grid-gap":
		return strs("row-gap", "column-gap")
	case "grid-row-gap":
		return strs("row-gap")
	case "grid-column-gap":
		return strs("column-gap")
	case "-webkit-line-clamp":
		return strs("line-clamp")
	case "list-style":
		return strs("list-style-type")
	}
	out := make([]string, 1)
	out[0] = prop
	return out
}

// expand turns shorthands into the longhands compute_style reads. Order is kept, so a later
// longhand overrides an earlier shorthand as in CSS.
expand :: proc(decls: []Decl, sc: Scope) -> [dynamic]Decl {
	out: [dynamic]Decl
	for d in decls do append(&out, ..expand_one(d, sc)[:])
	return out
}

@(private = "file")
set_decls :: proc(props: []string, values: []string) -> [dynamic]Decl {
	out: [dynamic]Decl
	for prop, i in props do append(&out, Decl{prop, values[i]})
	return out
}

@(private = "file")
same_decls :: proc(props: []string, value: string) -> [dynamic]Decl {
	out: [dynamic]Decl
	for prop in props do append(&out, Decl{prop, value})
	return out
}

@(private = "file")
pair :: proc(parts: [dynamic]string) -> [dynamic]string {
	parts := parts
	if len(parts) == 1 do append(&parts, parts[0])
	return parts
}

expand_one :: proc(d: Decl, sc: Scope) -> [dynamic]Decl {
	invalid :: proc(d: Decl, sc: Scope, suggestion: string) -> [dynamic]Decl {
		warn(sc, d.prop, d.value, "invalid value, ignored", suggestion)
		return nil
	}
	value := d.value
	switch d.prop {
	case "padding", "margin", "border-width", "border-style", "border-color", "inset":
		values, ok := boxes(split_top(value, ' ')[:])
		if !ok do return invalid(d, sc, "use 1 to 4 values")
		return set_decls(longhands_of(d.prop), values[:])
	case "padding-inline", "padding-block", "margin-inline", "margin-block":
		parts := pair(split_top(value, ' '))
		if len(parts) != 2 do return invalid(d, sc, "use 1 or 2 values")
		return set_decls(longhands_of(d.prop), parts[:])
	case "padding-inline-start", "padding-inline-end", "padding-block-start", "padding-block-end", "margin-inline-start", "margin-inline-end", "margin-block-start", "margin-block-end":
		return same_decls(longhands_of(d.prop), value)
	case "border", "border-top", "border-right", "border-bottom", "border-left":
		width, style, color, ok := border_parts(value)
		if !ok do return invalid(d, sc, "write it as width style colour, such as 1px solid #e5e7eb")
		targets := SIDES[:]
		if d.prop != "border" do targets = []string{trim_prefix(d.prop, "border-")}
		out: [dynamic]Decl
		for side in targets do append(&out, ..set_decls(border_longhands(side), []string{width, style, color})[:])
		return out
	case "outline":
		width, style, color, ok := border_parts(value)
		if !ok do return invalid(d, sc, "write it as width style colour")
		return set_decls(longhands_of(d.prop), []string{width, style, color})
	case "border-radius":
		horizontal, _, elliptical := cut_top(value, '/')
		if elliptical do warn(sc, d.prop, value, "elliptical corners are not supported; the horizontal radii are used", "")
		values, ok := boxes(split_top(horizontal, ' ')[:])
		if !ok do return invalid(d, sc, "use 1 to 4 values")
		return set_decls(longhands_of(d.prop), values[:])
	case "background":
		return expand_background(d, sc)
	case "font":
		return expand_font(d, sc)
	case "flex":
		grow, shrink, basis, ok := flex_parts(value)
		if !ok do return invalid(d, sc, "use flex: 1 to fill the free space")
		return set_decls(longhands_of(d.prop), []string{grow, shrink, basis})
	case "flex-flow":
		out: [dynamic]Decl
		for part in split_top(value, ' ') {
			if contains(part, "wrap") {
				append(&out, Decl{"flex-wrap", part})
				continue
			}
			append(&out, Decl{"flex-direction", part})
		}
		return out
	case "gap", "grid-gap":
		parts := pair(split_top(value, ' '))
		if len(parts) != 2 do return invalid(d, sc, "use 1 or 2 lengths")
		return set_decls(longhands_of("gap"), parts[:])
	case "overflow":
		parts := pair(split_top(value, ' '))
		if len(parts) != 2 do return invalid(d, sc, "use hidden")
		return set_decls(longhands_of(d.prop), parts[:])
	case "text-decoration":
		// The shorthand resets the longhands it leaves out.
		lines: [dynamic]string
		style, color, thickness := "solid", "currentcolor", "auto"
		for part in split_top(value, ' ') {
			p := lower(part)
			is_line := p == "none"
			for name in DECORATION_LINE_NAMES do if name == p do is_line = true
			is_style := false
			for name in DECORATION_STYLE_NAMES do if name == p do is_style = true
			switch {
			case is_line:
				append(&lines, p)
			case is_style:
				style = p
			case p == "auto" || p == "from-font" || is_length(p):
				thickness = part
			case:
				color = part
			}
		}
		if len(lines) == 0 do append(&lines, "none")
		out: [dynamic]Decl
		append(&out, Decl{"text-decoration-line", join(lines[:], " ")}, Decl{"text-decoration-style", style}, Decl{"text-decoration-color", color}, Decl{"text-decoration-thickness", thickness})
		return out
	case "place-items", "place-content", "place-self":
		parts := pair(split_top(value, ' '))
		if len(parts) != 2 do return invalid(d, sc, "use 1 or 2 values, such as center")
		return set_decls(longhands_of(d.prop), parts[:])
	case "grid-column", "grid-row":
		return expand_grid_place(d.prop, value)
	case "grid-area":
		return expand_grid_area(d, sc)
	case "grid-row-gap", "grid-column-gap", "-webkit-line-clamp":
		return same_decls(longhands_of(d.prop), value)
	case "list-style":
		for part in split_top(value, ' ') {
			if equal_fold(part, "none") do return same_decls(longhands_of(d.prop), "none")
		}
		return same_decls(longhands_of(d.prop), value)
	}
	out: [dynamic]Decl
	append(&out, d)
	return out
}

border_parts :: proc(value: string) -> (width, style, color: string, ok: bool) {
	width, style, color = "medium", "none", "currentcolor"
	for part in split_top(value, ' ') {
		low := lower(part)
		switch {
		case low == "none":
			style = "none"
		case low == "0":
			width = "0"
		case BORDER_STYLES[low]:
			style = low
		case low == "thin" || low == "medium" || low == "thick":
			width = low
		case is_length(low):
			width = low
		case:
			// A var() is taken as the colour, its usual place.
			if _, is_color := parse_color(low); !is_color && low != "currentcolor" && !has_prefix(low, "var(") {
				return "", "", "", false
			}
			color = part
		}
	}
	return width, style, color, true
}

BORDER_STYLES := map[string]bool {
	"none"   = true,
	"hidden" = true,
	"solid"  = true,
	"dashed" = true,
	"dotted" = true,
	"double" = true,
	"groove" = true,
	"ridge"  = true,
	"inset"  = true,
	"outset" = true,
}

is_length :: proc(value: string) -> bool {
	_, ok := lengths_px(Lengths{font_size = 16, viewport = Dimensions{w = 100, h = 100}, percent = 100.0}, value)
	return ok
}

flex_parts :: proc(value: string) -> (grow, shrink, basis: string, ok: bool) {
	parts := split_top(lower(value), ' ')
	switch {
	case len(parts) == 1 && parts[0] == "none":
		return "0", "0", "auto", true
	case len(parts) == 1 && parts[0] == "auto":
		return "1", "1", "auto", true
	case len(parts) == 1 && parts[0] == "initial":
		return "0", "1", "auto", true
	}
	grow, shrink, basis = "1", "1", "0%"
	numbers := 0
	for part in parts {
		if _, is_number := parse_number(part); is_number {
			switch numbers {
			case 0:
				grow = part
			case 1:
				shrink = part
			case:
				return "", "", "", false
			}
			numbers += 1
			continue
		}
		basis = part
	}
	if len(parts) == 0 || len(parts) > 3 do return "", "", "", false
	return grow, shrink, basis, true
}

expand_background :: proc(d: Decl, sc: Scope) -> [dynamic]Decl {
	layers := split_top(d.value, ',')
	if len(layers) == 0 do return nil
	color, image, size, position, repeat_ := "transparent", "none", "auto", "0% 0%", "repeat"
	if len(layers) > 1 do warn(sc, d.prop, d.value, "nodes have one fill, so only the top background layer is kept", "")

	for layer, i in layers {
		top, last := i == 0, i == len(layers) - 1
		if !top && !last do continue
		before, after, has_size := cut_top(layer, '/')
		position_words: [dynamic]string
		for part in split_top(before, ' ') {
			low := lower(part)
			switch {
			case has_prefix(low, "url(") || contains(low, "gradient("):
				if top do image = part
			case low == "none":
			case contains(low, "repeat") || low == "space" || low == "round":
				if top do repeat_ = low
			case low == "center" || low == "left" || low == "right" || low == "top" || low == "bottom" || is_length(low):
				append(&position_words, low)
			case:
				if _, ok := parse_color(low); ok || low == "currentcolor" || has_prefix(low, "var(") {
					if last do color = part
					continue
				}
				warn(sc, d.prop, d.value, fmt.aprintf("%s is not supported in background", quote(part)), "")
			}
		}
		if has_size && top {
			rest: [dynamic]string
			for word in split_top(after, ' ') {
				if contains(lower(word), "repeat") {
					repeat_ = lower(word)
					continue
				}
				append(&rest, word)
			}
			size = join(rest[:], " ")
		}
		if len(position_words) > 0 && top do position = join(position_words[:], " ")
	}
	out: [dynamic]Decl
	append(&out, Decl{"background-color", color}, Decl{"background-image", image}, Decl{"background-size", size}, Decl{"background-position", position}, Decl{"background-repeat", repeat_})
	return out
}

expand_font :: proc(d: Decl, sc: Scope) -> [dynamic]Decl {
	parts := split_top(d.value, ' ')
	style, weight := "normal", "normal"
	for part, i in parts {
		low := lower(part)
		switch {
		case low == "italic" || low == "oblique":
			style = low
		case low == "normal" || low == "small-caps" || has_suffix(low, "condensed") || has_suffix(low, "expanded"):
		case low == "bold" || low == "bolder" || low == "lighter" || is_weight(low):
			weight = low
		case:
			size, line_height, has_line_height := cut(part, "/")
			if !has_line_height do line_height = "normal"
			family := join(parts[i + 1:], " ")
			if family == "" {
				warn(sc, d.prop, d.value, "font needs a size and a family", "such as 600 16px/1.5 Inter")
				return nil
			}
			out: [dynamic]Decl
			append(&out, Decl{"font-style", style}, Decl{"font-weight", weight}, Decl{"font-size", size}, Decl{"line-height", line_height}, Decl{"font-family", family})
			return out
		}
	}
	warn(sc, d.prop, d.value, "font needs a size and a family", "such as 600 16px/1.5 Inter")
	return nil
}

is_weight :: proc(s: string) -> bool {
	v, ok := atoi(s)
	return ok && v >= 1 && v <= 1000
}

// generic_font maps CSS generic and system families to Google Fonts the renderer can load.
generic_font :: proc(family: string) -> (string, bool) {
	switch family {
	case "sans-serif", "system-ui", "-apple-system", "blinkmacsystemfont", "ui-sans-serif", "segoe ui", "helvetica", "helvetica neue", "arial", "sf pro", "sf pro display", "sf pro text", "verdana", "tahoma", "trebuchet ms", "lucida grande", "fantasy":
		return "Inter", true
	case "serif", "ui-serif", "georgia", "times", "times new roman":
		return "Noto Serif", true
	case "monospace", "ui-monospace", "sfmono-regular", "menlo", "monaco", "consolas", "courier", "courier new":
		return "Roboto Mono", true
	case "cursive":
		return "Caveat", true
	case "apple color emoji", "segoe ui emoji", "segoe ui symbol", "noto color emoji":
		return "", true
	}
	return "", false
}

GENERIC_KEYWORDS := map[string]bool {
	"sans-serif"    = true,
	"serif"         = true,
	"monospace"     = true,
	"system-ui"     = true,
	"cursive"       = true,
	"fantasy"       = true,
	"ui-sans-serif" = true,
	"ui-serif"      = true,
	"ui-monospace"  = true,
	"ui-rounded"    = true,
}

// pick_family chooses the first family of a font-family list that is a Google Font, as the
// renderer loads fonts from Google Fonts only.
pick_family :: proc(value: string, sc: Scope) -> (string, bool) {
	fallback: string
	missing: [dynamic]string
	for part in split_top(value, ',') {
		family := trim(trim_space(part), `"'`)
		if family == "" || has_prefix(family, "var(") do continue
		if font, ok := lookup_font(family); ok {
			if len(missing) > 0 do warn(sc, "font-family", value, concat(join(missing[:], ", "), " is not a Google Font"), concat("using ", font.family))
			return font.family, true
		}
		if generic, ok := generic_font(lower(family)); ok {
			if !GENERIC_KEYWORDS[lower(family)] && fallback == "" && len(missing) == 0 do append(&missing, family)
			if fallback == "" && generic != "" do fallback = generic
			continue
		}
		append(&missing, family)
	}
	if fallback == "" {
		fallback = "Inter"
		if len(missing) == 0 do return "", false
	}
	if len(missing) > 0 {
		suggestion := concat("using ", fallback, "; pick a family from Google Fonts")
		if nearest := nearest_fonts(missing[0], 3); len(nearest) > 0 do suggestion = concat(suggestion, ", such as ", join(nearest[:], ", "))
		warn(sc, "font-family", value, concat(join(missing[:], ", "), " is not a Google Font"), suggestion)
	}
	return fallback, true
}

// check_font_face reports a weight or italic the family does not ship.
check_font_face :: proc(t: Typography, sc: Scope) {
	font, ok := lookup_font(t.font_family)
	if !ok do return
	available := t.italic ? font.italics : font.weights
	if len(font.wght) == 2 && t.font_weight >= int(font.wght[0]) && t.font_weight <= int(font.wght[1]) do return
	for w in available do if w == t.font_weight do return
	weights := make([]string, len(available))
	for w, i in available do weights[i] = itoa(w)
	face := concat("weight ", itoa(t.font_weight))
	if t.italic do face = concat("italic ", face)
	warn(sc, "font-weight", itoa(t.font_weight), concat(font.family, " has no ", face), concat("available: ", join(weights, ", ")))
}

decls :: proc(d: ..Decl) -> []Decl {
	out := make([]Decl, len(d))
	copy(out, d)
	return out
}
