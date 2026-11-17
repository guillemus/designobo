#+feature dynamic-literals
package design

import "core:fmt"
import "core:strings"
import "core:unicode"

// Styles is a CSS property map: camelCase or kebab-case keys; "" removes the property.
Styles :: map[string]string

// strs is a heap copy of its arguments, for returning a list.
strs :: proc(s: ..string) -> []string {
	out := make([]string, len(s))
	copy(out, s)
	return out
}

// normalize_prop turns camelCase (React style) names into CSS names.
normalize_prop :: proc(key: string) -> string {
	key := strings.trim_space(key)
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
		if strings.has_prefix(name, vendor) do return strings.concatenate({"-", name})
	}

	return name
}


// longhands_of lists what a property sets, so removing a shorthand removes all of it.
longhands_of :: proc(prop: string) -> []string {
	if longhands, ok := LONGHANDS[prop]; ok do return longhands
	out := make([]string, 1)
	out[0] = prop
	return out
}

@(private = "file")
LONGHANDS := map[string][]string {
	"padding"              = {"padding-top", "padding-right", "padding-bottom", "padding-left"},
	"padding-inline"       = {"padding-left", "padding-right"},
	"padding-block"        = {"padding-top", "padding-bottom"},
	"padding-inline-start" = {"padding-left"},
	"padding-inline-end"   = {"padding-right"},
	"padding-block-start"  = {"padding-top"},
	"padding-block-end"    = {"padding-bottom"},
	"margin"               = {"margin-top", "margin-right", "margin-bottom", "margin-left"},
	"margin-inline"        = {"margin-left", "margin-right"},
	"margin-block"         = {"margin-top", "margin-bottom"},
	"margin-inline-start"  = {"margin-left"},
	"margin-inline-end"    = {"margin-right"},
	"margin-block-start"   = {"margin-top"},
	"margin-block-end"     = {"margin-bottom"},
	"border"               = {
		"border-top-width",
		"border-top-style",
		"border-top-color",
		"border-right-width",
		"border-right-style",
		"border-right-color",
		"border-bottom-width",
		"border-bottom-style",
		"border-bottom-color",
		"border-left-width",
		"border-left-style",
		"border-left-color",
	},
	"border-top"           = {"border-top-width", "border-top-style", "border-top-color"},
	"border-right"         = {"border-right-width", "border-right-style", "border-right-color"},
	"border-bottom"        = {"border-bottom-width", "border-bottom-style", "border-bottom-color"},
	"border-left"          = {"border-left-width", "border-left-style", "border-left-color"},
	"border-width"         = {"border-top-width", "border-right-width", "border-bottom-width", "border-left-width"},
	"border-style"         = {"border-top-style", "border-right-style", "border-bottom-style", "border-left-style"},
	"border-color"         = {"border-top-color", "border-right-color", "border-bottom-color", "border-left-color"},
	"border-radius"        = {
		"border-top-left-radius",
		"border-top-right-radius",
		"border-bottom-right-radius",
		"border-bottom-left-radius",
	},
	"background"           = {
		"background-color",
		"background-image",
		"background-size",
		"background-position",
		"background-repeat",
	},
	"font"                 = {"font-style", "font-weight", "font-size", "line-height", "font-family"},
	"flex"                 = {"flex-grow", "flex-shrink", "flex-basis"},
	"flex-flow"            = {"flex-direction", "flex-wrap"},
	"gap"                  = {"row-gap", "column-gap"},
	"inset"                = {"top", "right", "bottom", "left"},
	"overflow"             = {"overflow-x", "overflow-y"},
	"text-decoration"      = {
		"text-decoration-line",
		"text-decoration-style",
		"text-decoration-color",
		"text-decoration-thickness",
	},
	"outline"              = {"outline-width", "outline-style", "outline-color"},
	"place-items"          = {"align-items", "justify-items"},
	"place-content"        = {"align-content", "justify-content"},
	"place-self"           = {"align-self", "justify-self"},
	"grid-column"          = {"grid-column-start", "grid-column-end"},
	"grid-row"             = {"grid-row-start", "grid-row-end"},
	"grid-area"            = {"grid-row-start", "grid-column-start", "grid-row-end", "grid-column-end"},
	"grid-gap"             = {"row-gap", "column-gap"},
	"grid-row-gap"         = {"row-gap"},
	"grid-column-gap"      = {"column-gap"},
	"-webkit-line-clamp"   = {"line-clamp"},
	"list-style"           = {"list-style-type"},
}

// expand turns shorthands into the longhands compute_style reads. Order is kept, so a later
// longhand overrides an earlier shorthand as in CSS.
expand :: proc(decls: []Decl, sc: Scope) -> [dynamic]Decl {
	out := make([dynamic]Decl, 0, len(decls) + 8)
	expand_into(&out, decls, sc)
	return out
}

expand_into :: proc(out: ^[dynamic]Decl, decls: []Decl, sc: Scope) {
	for d in decls do if expand_one(out, d, sc) do append(out, d)
}

@(private = "file")
set_decls :: proc(out: ^[dynamic]Decl, props: []string, values: []string) {
	for prop, i in props do append(out, Decl{prop, values[i]})
}

@(private = "file")
same_decls :: proc(out: ^[dynamic]Decl, props: []string, value: string) {
	for prop in props do append(out, Decl{prop, value})
}

// top_parts fills out with the parts of value split on spaces outside quotes and parentheses;
// ok is false when there are more.
@(private = "file")
top_parts :: proc(value: string, out: []string) -> (n: int, ok: bool) {
	rest := value
	for part in next_top(&rest, ' ') {
		if n == len(out) do return n, false
		out[n] = part
		n += 1
	}
	return n, true
}

// pair is one or two values, the one repeated.
@(private = "file")
pair :: proc(value: string) -> ([2]string, bool) {
	parts: [2]string
	n, ok := top_parts(value, parts[:])
	if !ok || n == 0 do return {}, false
	if n == 1 do parts[1] = parts[0]
	return parts, true
}

// box_values is one to four values, spread over the sides like CSS.
@(private = "file")
box_values :: proc(value: string) -> ([4]string, bool) {
	parts: [4]string
	n, ok := top_parts(value, parts[:])
	if !ok do return {}, false
	return boxes(parts[:n])
}

// expand_one appends what d sets to out, or reports that d is kept as it is.
expand_one :: proc(out: ^[dynamic]Decl, d: Decl, sc: Scope) -> (keep: bool) {
	invalid :: proc(d: Decl, sc: Scope, suggestion: string) -> bool {
		warn(sc, d.prop, d.value, "invalid value, ignored", suggestion)
		return false
	}

	value := d.value

	switch d.prop {
	case "padding", "margin", "border-width", "border-style", "border-color", "inset":
		values, ok := box_values(value)
		if !ok do return invalid(d, sc, "use 1 to 4 values")
		set_decls(out, longhands_of(d.prop), values[:])
		return false

	case "padding-inline", "padding-block", "margin-inline", "margin-block":
		parts, ok := pair(value)
		if !ok do return invalid(d, sc, "use 1 or 2 values")
		set_decls(out, longhands_of(d.prop), parts[:])
		return false

	case "padding-inline-start",
	     "padding-inline-end",
	     "padding-block-start",
	     "padding-block-end",
	     "margin-inline-start",
	     "margin-inline-end",
	     "margin-block-start",
	     "margin-block-end":
		same_decls(out, longhands_of(d.prop), value)
		return false

	case "border", "border-top", "border-right", "border-bottom", "border-left":
		width, style, color, ok := border_parts(value)
		if !ok do return invalid(d, sc, "write it as width style colour, such as 1px solid #e5e7eb")

		parts := [3]string{width, style, color}
		for prop, i in longhands_of(d.prop) do append(out, Decl{prop, parts[i % 3]})
		return false

	case "outline":
		width, style, color, ok := border_parts(value)
		if !ok do return invalid(d, sc, "write it as width style colour")
		set_decls(out, longhands_of(d.prop), []string{width, style, color})
		return false

	case "border-radius":
		horizontal, _, elliptical := cut_top(value, '/')
		if elliptical do warn(sc, d.prop, value, "elliptical corners are not supported; the horizontal radii are used", "")
		values, ok := box_values(horizontal)
		if !ok do return invalid(d, sc, "use 1 to 4 values")
		set_decls(out, longhands_of(d.prop), values[:])
		return false
	case "background":
		append(out, ..expand_background(d, sc)[:])
		return false
	case "font":
		append(out, ..expand_font(d, sc)[:])
		return false

	case "flex":
		grow, shrink, basis, ok := flex_parts(value)
		if !ok do return invalid(d, sc, "use flex: 1 to fill the free space")
		set_decls(out, longhands_of(d.prop), []string{grow, shrink, basis})
		return false

	case "flex-flow":
		rest := value
		for part in next_top(&rest, ' ') {
			if strings.contains(part, "wrap") {
				append(out, Decl{"flex-wrap", part})
				continue
			}
			append(out, Decl{"flex-direction", part})
		}

		return false

	case "gap", "grid-gap":
		parts, ok := pair(value)
		if !ok do return invalid(d, sc, "use 1 or 2 lengths")
		set_decls(out, longhands_of("gap"), parts[:])
		return false

	case "overflow":
		parts, ok := pair(value)
		if !ok do return invalid(d, sc, "use hidden")
		set_decls(out, longhands_of(d.prop), parts[:])
		return false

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

		append(
			out,
			Decl{"text-decoration-line", strings.join(lines[:], " ")},
			Decl{"text-decoration-style", style},
			Decl{"text-decoration-color", color},
			Decl{"text-decoration-thickness", thickness},
		)

		return false

	case "place-items", "place-content", "place-self":
		parts, ok := pair(value)
		if !ok do return invalid(d, sc, "use 1 or 2 values, such as center")
		set_decls(out, longhands_of(d.prop), parts[:])
		return false
	case "grid-column", "grid-row":
		append(out, ..expand_grid_place(d.prop, value)[:])
		return false
	case "grid-area":
		append(out, ..expand_grid_area(d, sc)[:])
		return false
	case "grid-row-gap", "grid-column-gap", "-webkit-line-clamp":
		same_decls(out, longhands_of(d.prop), value)
		return false

	case "list-style":
		rest := value
		for part in next_top(&rest, ' ') {
			if strings.equal_fold(part, "none") {
				same_decls(out, longhands_of(d.prop), "none")
				return false
			}
		}

		same_decls(out, longhands_of(d.prop), value)
		return false
	}

	return true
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
			if _, is_color := parse_color(low);
			   !is_color && low != "currentcolor" && !strings.has_prefix(low, "var(") {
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
		if _, is_number := css_number(part); is_number {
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
			case strings.has_prefix(low, "url(") || strings.contains(low, "gradient("):
				if top do image = part
			case low == "none":

			case strings.contains(low, "repeat") || low == "space" || low == "round":
				if top do repeat_ = low

			case low == "center" ||
			     low == "left" ||
			     low == "right" ||
			     low == "top" ||
			     low == "bottom" ||
			     is_length(low):
				append(&position_words, low)

			case:
				if _, ok := parse_color(low); ok || low == "currentcolor" || strings.has_prefix(low, "var(") {
					if last do color = part
					continue
				}
				warn(sc, d.prop, d.value, fmt.aprintf("%q is not supported in background", part), "")
			}
		}

		if has_size && top {
			rest: [dynamic]string
			for word in split_top(after, ' ') {
				if strings.contains(lower(word), "repeat") {
					repeat_ = lower(word)
					continue
				}
				append(&rest, word)
			}
			size = strings.join(rest[:], " ")
		}

		if len(position_words) > 0 && top do position = strings.join(position_words[:], " ")
	}

	out: [dynamic]Decl
	append(
		&out,
		Decl{"background-color", color},
		Decl{"background-image", image},
		Decl{"background-size", size},
		Decl{"background-position", position},
		Decl{"background-repeat", repeat_},
	)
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
		case low == "normal" ||
		     low == "small-caps" ||
		     strings.has_suffix(low, "condensed") ||
		     strings.has_suffix(low, "expanded"):
		case low == "bold" || low == "bolder" || low == "lighter" || is_weight(low):
			weight = low
		case:
			size, line_height, has_line_height := cut(part, "/")
			if !has_line_height do line_height = "normal"
			family := strings.join(parts[i + 1:], " ")

			if family == "" {
				warn(sc, d.prop, d.value, "font needs a size and a family", "such as 600 16px/1.5 Inter")
				return nil
			}

			out: [dynamic]Decl
			append(
				&out,
				Decl{"font-style", style},
				Decl{"font-weight", weight},
				Decl{"font-size", size},
				Decl{"line-height", line_height},
				Decl{"font-family", family},
			)
			return out
		}
	}

	warn(sc, d.prop, d.value, "font needs a size and a family", "such as 600 16px/1.5 Inter")
	return nil
}

is_weight :: proc(s: string) -> bool {
	v, ok := css_int(s)
	return ok && v >= 1 && v <= 1000
}

// generic_font maps CSS generic and system families to Google Fonts the renderer can load.
generic_font :: proc(family: string) -> (string, bool) {
	switch family {
	case "sans-serif",
	     "system-ui",
	     "-apple-system",
	     "blinkmacsystemfont",
	     "ui-sans-serif",
	     "segoe ui",
	     "helvetica",
	     "helvetica neue",
	     "arial",
	     "sf pro",
	     "sf pro display",
	     "sf pro text",
	     "verdana",
	     "tahoma",
	     "trebuchet ms",
	     "lucida grande",
	     "fantasy":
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
		family := strings.trim(strings.trim_space(part), `"'`)
		if family == "" || strings.has_prefix(family, "var(") do continue

		if font, ok := lookup_font(family); ok {
			if len(missing) > 0 do warn(sc, "font-family", value, strings.concatenate({strings.join(missing[:], ", "), " is not a Google Font"}), strings.concatenate({"using ", font.family}))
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
		suggestion := strings.concatenate({"using ", fallback, "; pick a family from Google Fonts"})
		if nearest := nearest_fonts(missing[0], 3); len(nearest) > 0 do suggestion = strings.concatenate({suggestion, ", such as ", strings.join(nearest[:], ", ")})
		warn(
			sc,
			"font-family",
			value,
			strings.concatenate({strings.join(missing[:], ", "), " is not a Google Font"}),
			suggestion,
		)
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
	for w, i in available do weights[i] = fmt.aprintf("%d", w)
	face := strings.concatenate({"weight ", fmt.aprintf("%d", t.font_weight)})
	if t.italic do face = strings.concatenate({"italic ", face})

	warn(
		sc,
		"font-weight",
		fmt.aprintf("%d", t.font_weight),
		strings.concatenate({font.family, " has no ", face}),
		strings.concatenate({"available: ", strings.join(weights, ", ")}),
	)
}

decls :: proc(d: ..Decl) -> []Decl {
	out := make([]Decl, len(d))
	copy(out, d)
	return out
}
