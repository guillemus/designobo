#+feature dynamic-literals
package design

import "core:fmt"
import "core:strings"
import "core:unicode"

// Styles is a CSS property map: camelCase or kebab-case keys; "" removes the property.
Styles :: map[string]string

// string_list is a heap copy of its arguments, for returning a list.
string_list :: proc(items: ..string) -> []string {
	out := make([]string, len(items))
	copy(out, items)
	return out
}

// normalize_prop turns camelCase (React style) names into CSS names.
normalize_prop :: proc(key: string) -> string {
	key := strings.trim_space(key)

	has_upper := false
	for r in key {
		if unicode.is_upper(r) do has_upper = true
	}
	if !has_upper do return lower(key)

	builder := strings.builder_make()
	for r, i in key {
		if unicode.is_upper(r) {
			if i > 0 do strings.write_byte(&builder, '-')
			strings.write_rune(&builder, unicode.to_lower(r))
			continue
		}
		strings.write_rune(&builder, r)
	}

	name := strings.to_string(builder)
	for vendor in ([]string{"webkit-", "moz-", "ms-"}) {
		if strings.has_prefix(name, vendor) {
			return strings.concatenate({"-", name})
		}
	}

	return name
}


// longhands_of lists what a property sets, so removing a shorthand removes all of it.
longhands_of :: proc(prop: string) -> []string {
	if longhands, ok := LONGHANDS[prop]; ok {
		return longhands
	}

	out := make([]string, 1)
	out[0] = prop
	return out
}

@(private = "file")
LONGHANDS := map[string][]string {
	"padding"                   = {
		"padding-top",
		"padding-right",
		"padding-bottom",
		"padding-left",
	},
	"padding-inline"            = {"padding-left", "padding-right"},
	"padding-block"             = {"padding-top", "padding-bottom"},
	"padding-inline-start"      = {"padding-left"},
	"padding-inline-end"        = {"padding-right"},
	"padding-block-start"       = {"padding-top"},
	"padding-block-end"         = {"padding-bottom"},
	"margin"                    = {"margin-top", "margin-right", "margin-bottom", "margin-left"},
	"margin-inline"             = {"margin-left", "margin-right"},
	"margin-block"              = {"margin-top", "margin-bottom"},
	"margin-inline-start"       = {"margin-left"},
	"margin-inline-end"         = {"margin-right"},
	"margin-block-start"        = {"margin-top"},
	"margin-block-end"          = {"margin-bottom"},
	"inset-inline"              = {"left", "right"},
	"inset-block"               = {"top", "bottom"},
	"inset-inline-start"        = {"left"},
	"inset-inline-end"          = {"right"},
	"inset-block-start"         = {"top"},
	"inset-block-end"           = {"bottom"},
	"inline-size"               = {"width"},
	"block-size"                = {"height"},
	"min-inline-size"           = {"min-width"},
	"min-block-size"            = {"min-height"},
	"max-inline-size"           = {"max-width"},
	"max-block-size"            = {"max-height"},
	"border-inline"             = {
		"border-left-width",
		"border-left-style",
		"border-left-color",
		"border-right-width",
		"border-right-style",
		"border-right-color",
	},
	"border-block"              = {
		"border-top-width",
		"border-top-style",
		"border-top-color",
		"border-bottom-width",
		"border-bottom-style",
		"border-bottom-color",
	},
	"border-inline-start"       = {"border-left-width", "border-left-style", "border-left-color"},
	"border-inline-end"         = {
		"border-right-width",
		"border-right-style",
		"border-right-color",
	},
	"border-block-start"        = {"border-top-width", "border-top-style", "border-top-color"},
	"border-block-end"          = {
		"border-bottom-width",
		"border-bottom-style",
		"border-bottom-color",
	},
	"border"                    = {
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
	"border-top"                = {"border-top-width", "border-top-style", "border-top-color"},
	"border-right"              = {
		"border-right-width",
		"border-right-style",
		"border-right-color",
	},
	"border-bottom"             = {
		"border-bottom-width",
		"border-bottom-style",
		"border-bottom-color",
	},
	"border-left"               = {"border-left-width", "border-left-style", "border-left-color"},
	"border-width"              = {
		"border-top-width",
		"border-right-width",
		"border-bottom-width",
		"border-left-width",
	},
	"border-style"              = {
		"border-top-style",
		"border-right-style",
		"border-bottom-style",
		"border-left-style",
	},
	"border-color"              = {
		"border-top-color",
		"border-right-color",
		"border-bottom-color",
		"border-left-color",
	},
	"border-start-start-radius" = {"border-top-left-radius"},
	"border-start-end-radius"   = {"border-top-right-radius"},
	"border-end-end-radius"     = {"border-bottom-right-radius"},
	"border-end-start-radius"   = {"border-bottom-left-radius"},
	"border-radius"             = {
		"border-top-left-radius",
		"border-top-right-radius",
		"border-bottom-right-radius",
		"border-bottom-left-radius",
	},
	"background"                = {
		"background-color",
		"background-image",
		"background-size",
		"background-position",
		"background-repeat",
		"background-origin",
		"background-clip",
	},
	"font"                      = {
		"font-style",
		"font-weight",
		"font-size",
		"line-height",
		"font-family",
	},
	"flex"                      = {"flex-grow", "flex-shrink", "flex-basis"},
	"flex-flow"                 = {"flex-direction", "flex-wrap"},
	"gap"                       = {"row-gap", "column-gap"},
	"inset"                     = {"top", "right", "bottom", "left"},
	"overflow"                  = {"overflow-x", "overflow-y"},
	"text-decoration"           = {
		"text-decoration-line",
		"text-decoration-style",
		"text-decoration-color",
		"text-decoration-thickness",
	},
	"-webkit-text-stroke"       = {"-webkit-text-stroke-width", "-webkit-text-stroke-color"},
	"font-variant"              = {"font-variant-numeric"},
	"text-box"                  = {"text-box-trim", "text-box-edge"},
	"outline"                   = {"outline-width", "outline-style", "outline-color"},
	"place-items"               = {"align-items", "justify-items"},
	"place-content"             = {"align-content", "justify-content"},
	"place-self"                = {"align-self", "justify-self"},
	"grid-column"               = {"grid-column-start", "grid-column-end"},
	"grid-row"                  = {"grid-row-start", "grid-row-end"},
	"grid-area"                 = {
		"grid-row-start",
		"grid-column-start",
		"grid-row-end",
		"grid-column-end",
	},
	"grid-template"             = {
		"grid-template-rows",
		"grid-template-columns",
		"grid-template-areas",
	},
	"grid"                      = {
		"grid-template-rows",
		"grid-template-columns",
		"grid-template-areas",
		"grid-auto-rows",
		"grid-auto-columns",
		"grid-auto-flow",
	},
	"grid-gap"                  = {"row-gap", "column-gap"},
	"grid-row-gap"              = {"row-gap"},
	"grid-column-gap"           = {"column-gap"},
	"-webkit-line-clamp"        = {"line-clamp"},
	"list-style"                = {"list-style-type", "list-style-position", "list-style-image"},
}

// expand turns shorthands into the longhands compute_style reads. Order is kept, so a later
// longhand overrides an earlier shorthand as in CSS.
expand :: proc(decls: []Decl, scope: Scope) -> [dynamic]Decl {
	out := make([dynamic]Decl, 0, len(decls) + 8)
	expand_into(&out, decls, scope)
	return out
}

expand_into :: proc(out: ^[dynamic]Decl, decls: []Decl, scope: Scope) {
	for decl in decls {
		keep := expand_one(out, decl, scope)
		if keep do append(out, decl)
	}
}

@(private = "file")
set_decls :: proc(out: ^[dynamic]Decl, props: []string, values: []string) {
	for prop, i in props {
		append(out, Decl{prop, values[i]})
	}
}

@(private = "file")
// expand_list_style splits list-style into its longhands, which take their initial values when
// left out. A none is the image when a type is also given, and else both.
expand_list_style :: proc(value: string) -> [dynamic]Decl {
	type, position, image: string
	nones := 0
	rest := value
	for part in next_top(&rest, ' ') {
		word := strings.to_lower(part, context.temp_allocator)
		switch {
		case word == "none":
			nones += 1
		case word == "inside" || word == "outside":
			position = part
		case strings.has_prefix(word, "url(") || strings.contains(word, "gradient("):
			image = part
		case:
			type = part
		}
	}

	if nones > 0 && type == "" do type = "none"
	if type == "" do type = "disc"
	if position == "" do position = "outside"
	if image == "" do image = "none"

	longhands := make([dynamic]Decl, 0, 3)
	append(&longhands, Decl{"list-style-type", type})
	append(&longhands, Decl{"list-style-position", position})
	append(&longhands, Decl{"list-style-image", image})
	return longhands
}

same_decls :: proc(out: ^[dynamic]Decl, props: []string, value: string) {
	for prop in props {
		append(out, Decl{prop, value})
	}
}

// top_parts fills out with the parts of value split on spaces outside quotes and parentheses;
// ok is false when there are more.
@(private = "file")
top_parts :: proc(value: string, out: []string) -> (int, bool) {
	count := 0
	rest := value
	for part in next_top(&rest, ' ') {
		if count == len(out) do return count, false

		out[count] = part
		count += 1
	}
	return count, true
}

// pair is one or two values, the one repeated.
@(private = "file")
pair :: proc(value: string) -> ([2]string, bool) {
	parts: [2]string
	count, ok := top_parts(value, parts[:])
	if !ok || count == 0 do return {}, false

	if count == 1 do parts[1] = parts[0]
	return parts, true
}

// box_values is one to four values, spread over the sides like CSS.
@(private = "file")
box_values :: proc(value: string) -> ([4]string, bool) {
	parts: [4]string
	count, ok := top_parts(value, parts[:])
	if !ok do return {}, false

	return boxes(parts[:count])
}

// expand_one appends what decl sets to out, or reports that decl is kept as it is.
expand_one :: proc(out: ^[dynamic]Decl, decl: Decl, scope: Scope) -> (keep: bool) {
	warn_invalid :: proc(decl: Decl, scope: Scope, suggestion: string) -> bool {
		warn(scope, decl.prop, decl.value, "invalid value, ignored", suggestion)
		return false
	}

	value := decl.value

	switch decl.prop {
	case "padding", "margin", "border-width", "border-style", "border-color", "inset":
		values, ok := box_values(value)
		if !ok do return warn_invalid(decl, scope, "use 1 to 4 values")

		set_decls(out, longhands_of(decl.prop), values[:])
		return false

	case "padding-inline",
	     "padding-block",
	     "margin-inline",
	     "margin-block",
	     "inset-inline",
	     "inset-block":
		parts, ok := pair(value)
		if !ok do return warn_invalid(decl, scope, "use 1 or 2 values")

		set_decls(out, longhands_of(decl.prop), parts[:])
		return false

	case "border-start-start-radius",
	     "border-start-end-radius",
	     "border-end-end-radius",
	     "border-end-start-radius",
	     "padding-inline-start",
	     "padding-inline-end",
	     "padding-block-start",
	     "padding-block-end",
	     "margin-inline-start",
	     "margin-inline-end",
	     "margin-block-start",
	     "margin-block-end",
	     "inset-inline-start",
	     "inset-inline-end",
	     "inset-block-start",
	     "inset-block-end",
	     "inline-size",
	     "block-size",
	     "min-inline-size",
	     "min-block-size",
	     "max-inline-size",
	     "max-block-size":
		same_decls(out, longhands_of(decl.prop), value)
		return false

	case "border",
	     "border-top",
	     "border-right",
	     "border-bottom",
	     "border-left",
	     "border-inline",
	     "border-block",
	     "border-inline-start",
	     "border-inline-end",
	     "border-block-start",
	     "border-block-end":
		width, style, color, ok := border_parts(value)
		if !ok {
			return warn_invalid(
				decl,
				scope,
				"write it as width style colour, such as 1px solid #e5e7eb",
			)
		}

		parts := [3]string{width, style, color}
		for prop, i in longhands_of(decl.prop) {
			append(out, Decl{prop, parts[i % 3]})
		}
		return false

	case "outline":
		width, style, color, ok := border_parts(value)
		if !ok do return warn_invalid(decl, scope, "write it as width style colour")

		set_decls(out, longhands_of(decl.prop), []string{width, style, color})
		return false

	case "border-radius":
		horizontal, vertical, elliptical := cut_top(value, '/')
		values, ok := box_values(strings.trim_space(horizontal))
		if !ok do return warn_invalid(decl, scope, "use 1 to 4 values")

		if elliptical {
			vertical_values, vertical_ok := box_values(strings.trim_space(vertical))
			if !vertical_ok {
				return warn_invalid(decl, scope, "use 1 to 4 values on each side of /")
			}

			for i in 0 ..< 4 {
				values[i] = strings.concatenate({values[i], " ", vertical_values[i]})
			}
		}
		set_decls(out, longhands_of(decl.prop), values[:])
		return false
	case "-webkit-text-stroke":
		width, _, color, ok := border_parts(value)
		if !ok do return warn_invalid(decl, scope, "write it as width colour, such as 1px red")

		set_decls(out, longhands_of(decl.prop), []string{width, color})
		return false

	case "font-variant":
		numeric := lower(value)
		if numeric == "none" do numeric = "normal"
		if numeric != "normal" {
			for word in strings.fields(numeric) {
				if _, ok := numeric_tag(word); ok do continue

				return warn_invalid(
					decl,
					scope,
					"use normal or numeric values, such as tabular-nums",
				)
			}
		}
		append(out, Decl{"font-variant-numeric", numeric})
		return false

	case "text-box":
		trim := "none"
		edges: [dynamic]string
		if lower(value) != "normal" {
			trim = "trim-both"
			for word in strings.fields(lower(value)) {
				if word == "none" || strings.has_prefix(word, "trim-") {
					trim = word
				} else {
					append(&edges, word)
				}
			}
		}
		edge := "auto"
		if len(edges) > 0 do edge = strings.join(edges[:], " ")
		append(out, Decl{"text-box-trim", trim}, Decl{"text-box-edge", edge})
		return false

	case "background":
		append(out, ..expand_background(decl, scope)[:])
		return false
	case "font":
		append(out, ..expand_font(decl, scope)[:])
		return false

	case "flex":
		grow, shrink, basis, ok := flex_parts(value)
		if !ok {
			return warn_invalid(decl, scope, "use flex: 1 to fill the free space")
		}

		set_decls(out, longhands_of(decl.prop), []string{grow, shrink, basis})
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
		if !ok do return warn_invalid(decl, scope, "use 1 or 2 lengths")

		set_decls(out, longhands_of("gap"), parts[:])
		return false

	case "overflow":
		parts, ok := pair(value)
		if !ok do return warn_invalid(decl, scope, "use hidden")

		set_decls(out, longhands_of(decl.prop), parts[:])
		return false

	case "text-decoration":
		// The shorthand resets the longhands it leaves out.
		lines: [dynamic]string

		style := "solid"
		color := "currentcolor"
		thickness := "auto"

		for part in split_top(value, ' ') {
			word := lower(part)

			is_line := word == "none"
			for name in DECORATION_LINE_NAMES {
				if name == word do is_line = true
			}

			is_style := false
			for name in DECORATION_STYLE_NAMES {
				if name == word do is_style = true
			}

			switch {
			case is_line:
				append(&lines, word)
			case is_style:
				style = word
			case word == "auto" || word == "from-font" || is_length(word):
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
		if !ok {
			return warn_invalid(decl, scope, "use 1 or 2 values, such as center")
		}

		set_decls(out, longhands_of(decl.prop), parts[:])
		return false
	case "grid", "grid-template":
		made, ok := expand_grid(decl.prop, value)
		if !ok {
			return warn_invalid(decl, scope, "write it as rows / columns, such as auto / 1fr 2fr")
		}

		append(out, ..made[:])
		return false
	case "grid-column", "grid-row":
		append(out, ..expand_grid_place(decl.prop, value)[:])
		return false
	case "grid-area":
		append(out, ..expand_grid_area(decl, scope)[:])
		return false
	case "grid-row-gap", "grid-column-gap", "-webkit-line-clamp":
		same_decls(out, longhands_of(decl.prop), value)
		return false

	case "list-style":
		append(out, ..expand_list_style(value)[:])
		return false
	}

	return true
}

border_parts :: proc(value: string) -> (width, style, color: string, ok: bool) {
	width = "medium"
	style = "none"
	color = "currentcolor"

	for part in split_top(value, ' ') {
		lowered := lower(part)
		switch {
		case lowered == "none":
			style = "none"
		case lowered == "0":
			width = "0"
		case BORDER_STYLES[lowered]:
			style = lowered
		case lowered == "thin" || lowered == "medium" || lowered == "thick":
			width = lowered
		case is_length(lowered):
			width = lowered

		case:
			// A var() is taken as the colour, its usual place.
			_, is_color := parse_color(lowered)
			is_var := strings.has_prefix(lowered, "var(")
			if !is_color && lowered != "currentcolor" && !is_var {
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
	lengths := Lengths {
		font_size = 16,
		viewport = Dimensions{w = 100, h = 100},
		percent = 100.0,
	}
	_, ok := lengths_px(lengths, value)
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

	grow = "1"
	shrink = "1"
	basis = "0%"
	numbers := 0

	for part in parts {
		_, is_number := css_number(part)
		if is_number && numbers < 2 {
			if numbers == 0 {
				grow = part
			} else {
				shrink = part
			}
			numbers += 1
			continue
		}
		if is_number && part != "0" do return "", "", "", false

		basis = part
	}

	if len(parts) == 0 || len(parts) > 3 {
		return "", "", "", false
	}

	return grow, shrink, basis, true
}

// expand_background reads the layers of the background shorthand, or of mask, which takes the same.
expand_background :: proc(decl: Decl, scope: Scope) -> [dynamic]Decl {
	layers := split_top(decl.value, ',')
	if len(layers) == 0 do return nil

	color := "transparent"
	images, sizes, positions, repeats, origins, clips: [dynamic]string

	for layer, i in layers {
		is_last := i == len(layers) - 1
		image := "none"
		size := "auto"
		position := "0% 0%"
		repeat_ := "repeat"
		origin := "padding-box"
		clip := "border-box"
		boxes := 0

		before, after, has_size := cut_top(layer, '/')
		position_words: [dynamic]string
		words := split_top(before, ' ')
		size_words: [dynamic]string
		if has_size {
			for word in split_top(after, ' ') {
				lowered := lower(word)
				sized := len(size_words) < 2 && (is_length(lowered) || lowered == "auto")
				cover := len(size_words) == 0 && (lowered == "cover" || lowered == "contain")
				if sized || cover {
					append(&size_words, word)
				} else {
					append(&words, word)
				}
			}
			size = strings.join(size_words[:], " ")
		}

		for part in words {
			lowered := lower(part)
			switch {
			case strings.has_prefix(lowered, "url(") || strings.contains(lowered, "gradient("):
				image = part
			case lowered == "none":

			case strings.contains(lowered, "repeat") || lowered == "space" || lowered == "round":
				repeat_ = lowered

			case strings.has_suffix(lowered, "-box"):
				if boxes == 0 do origin = lowered
				clip = lowered
				boxes += 1

			case lowered == "text":
				clip = lowered

			case lowered == "scroll" || lowered == "local":

			case lowered == "center" ||
			     lowered == "left" ||
			     lowered == "right" ||
			     lowered == "top" ||
			     lowered == "bottom" ||
			     is_length(lowered):
				append(&position_words, lowered)

			case:
				_, is_color := parse_color(lowered)
				is_var := strings.has_prefix(lowered, "var(")
				if is_color || lowered == "currentcolor" || is_var {
					if is_last do color = part
					continue
				}
				warn(
					scope,
					decl.prop,
					decl.value,
					fmt.aprintf("%q is not supported in background", part),
					"",
				)
			}
		}

		if len(position_words) > 0 {
			position = strings.join(position_words[:], " ")
		}

		append(&images, image)
		append(&sizes, size)
		append(&positions, position)
		append(&repeats, repeat_)
		append(&origins, origin)
		append(&clips, clip)
	}

	out: [dynamic]Decl
	append(
		&out,
		Decl{"background-color", color},
		Decl{"background-image", strings.join(images[:], ", ")},
		Decl{"background-size", strings.join(sizes[:], ", ")},
		Decl{"background-position", strings.join(positions[:], ", ")},
		Decl{"background-repeat", strings.join(repeats[:], ", ")},
		Decl{"background-origin", strings.join(origins[:], ", ")},
		Decl{"background-clip", strings.join(clips[:], ", ")},
	)
	return out
}

expand_font :: proc(decl: Decl, scope: Scope) -> [dynamic]Decl {
	parts := split_top(decl.value, ' ')
	style := "normal"
	weight := "normal"
	small_caps := false

	for part, i in parts {
		lowered := lower(part)
		switch {
		case lowered == "italic" || lowered == "oblique":
			style = lowered
		case lowered == "small-caps":
			small_caps = true
		case lowered == "normal" ||
		     strings.has_suffix(lowered, "condensed") ||
		     strings.has_suffix(lowered, "expanded"):
		case lowered == "bold" ||
		     lowered == "bolder" ||
		     lowered == "lighter" ||
		     is_weight(lowered):
			weight = lowered
		case:
			size, line_height, has_line_height := cut(part, "/")
			if !has_line_height do line_height = "normal"

			family := strings.join(parts[i + 1:], " ")
			if family == "" {
				warn(
					scope,
					decl.prop,
					decl.value,
					"font needs a size and a family",
					"such as 600 16px/1.5 Inter",
				)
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
			if small_caps do append(&out, Decl{"font-variant", "small-caps"})
			return out
		}
	}

	warn(
		scope,
		decl.prop,
		decl.value,
		"font needs a size and a family",
		"such as 600 16px/1.5 Inter",
	)
	return nil
}

is_weight :: proc(value: string) -> bool {
	weight, ok := css_int(value)
	return ok && weight >= 1 && weight <= 1000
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
	case "monospace",
	     "ui-monospace",
	     "sfmono-regular",
	     "menlo",
	     "monaco",
	     "consolas",
	     "courier",
	     "courier new":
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
pick_family :: proc(value: string, scope: Scope) -> (string, bool) {
	fallback: string
	missing: [dynamic]string

	for part in split_top(value, ',') {
		family := strings.trim(strings.trim_space(part), `"'`)
		if family == "" || strings.has_prefix(family, "var(") {
			continue
		}

		if font, ok := lookup_font(family); ok {
			if len(missing) > 0 {
				missing_names := strings.join(missing[:], ", ")
				problem := strings.concatenate({missing_names, " is not a Google Font"})
				suggestion := strings.concatenate({"using ", font.family})
				warn(scope, "font-family", value, problem, suggestion)
			}
			return font.family, true
		}

		lowered_family := lower(family)
		if generic, ok := generic_font(lowered_family); ok {
			is_keyword := GENERIC_KEYWORDS[lowered_family]
			first_missing := !is_keyword && fallback == "" && len(missing) == 0
			if first_missing {
				append(&missing, family)
			}
			if fallback == "" && generic != "" {
				fallback = generic
			}
			continue
		}

		append(&missing, family)
	}

	if fallback == "" {
		fallback = "Inter"
		if len(missing) == 0 do return "", false
	}

	if len(missing) > 0 && !is_discard(scope) {
		suggestion := strings.concatenate(
			{"using ", fallback, "; pick a family from Google Fonts"},
		)
		nearest := nearest_fonts(missing[0], 3)
		if len(nearest) > 0 {
			nearest_names := strings.join(nearest[:], ", ")
			suggestion = strings.concatenate({suggestion, ", such as ", nearest_names})
		}

		missing_names := strings.join(missing[:], ", ")
		problem := strings.concatenate({missing_names, " is not a Google Font"})
		warn(scope, "font-family", value, problem, suggestion)
	}

	return fallback, true
}

// check_font_face reports a weight or italic the family does not ship.
check_font_face :: proc(typography: Typography, scope: Scope) {
	font, ok := lookup_font(typography.font_family)
	if !ok do return

	available := font.weights
	if typography.italic do available = font.italics

	if len(font.wght) == 2 {
		min_weight := int(font.wght[0])
		max_weight := int(font.wght[1])
		if typography.font_weight >= min_weight && typography.font_weight <= max_weight {
			return
		}
	}

	for available_weight in available {
		if available_weight == typography.font_weight do return
	}

	weight_names := make([]string, len(available))
	for available_weight, i in available {
		weight_names[i] = fmt.aprintf("%d", available_weight)
	}

	face := strings.concatenate({"weight ", fmt.aprintf("%d", typography.font_weight)})
	if typography.italic {
		face = strings.concatenate({"italic ", face})
	}

	warn(
		scope,
		"font-weight",
		fmt.aprintf("%d", typography.font_weight),
		strings.concatenate({font.family, " has no ", face}),
		strings.concatenate({"available: ", strings.join(weight_names, ", ")}),
	)
}

decls :: proc(items: ..Decl) -> []Decl {
	out := make([]Decl, len(items))
	copy(out, items)
	return out
}
