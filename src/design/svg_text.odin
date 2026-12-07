package design

import "core:math"
import "core:strconv"
import "core:strings"

Svg_Anchor :: enum u8 {
	Start,
	Middle,
	End,
}

Svg_Baseline :: enum u8 {
	Auto,
	Middle,
	Central,
	Hanging,
	Text_Top,
	Text_Bottom,
}

// Svg_Label is a run of svg text, placed in the root's user units; the renderer draws it with the
// app's fonts, as resvg is built without text.
Svg_Label :: struct {
	text:           string,
	x, y:           f64, // baseline start; when follows, x is an offset from where the last label ended
	follows:        bool, // continues the previous label's line
	size:           f64,
	letter_spacing: f64,
	anchor:         Svg_Anchor,
	baseline:       Svg_Baseline,
	family:         string,
	weight:         int,
	italic:         bool,
	color:          Maybe(Color), // nil is currentColor
	opacity:        f64,
	skewed:         bool, // a rotate or skew transform, drawn without it
}

@(private = "file")
Text_State :: struct {
	m:              [6]f64, // a b c d e f
	fill:           Maybe(Color),
	no_fill:        bool,
	fill_opacity:   f64,
	opacity:        f64,
	size:           f64,
	letter_spacing: f64,
	anchor:         Svg_Anchor,
	baseline:       Svg_Baseline,
	family:         string,
	weight:         int,
	italic:         bool,
}

@(private = "file")
Text_Walk :: struct {
	labels: [dynamic]Svg_Label,
	pen:    [2]f64, // the current text position, in the text element's units
	in_run: bool,
	space:  bool, // the text so far ends in a space, or there is none yet
}

// svg_labels reads the text of sanitised svg markup (svg_markup's output).
svg_labels :: proc(root: ^Html_Node) -> [dynamic]Svg_Label {
	walk: Text_Walk
	start := Text_State {
		m            = {1, 0, 0, 1, 0, 0},
		fill_opacity = 1,
		opacity      = 1,
		size         = 16,
		weight       = 400,
		family       = "Inter",
	}
	text_state(&start, root)
	walk_text(&walk, root, start)
	return walk.labels
}

// Svg_Text is an svg's labels and how its user units map onto its box.
Svg_Text :: struct {
	labels:  [dynamic]Svg_Label,
	view:    [4]f64, // viewBox x, y, w, h; w is 0 without one
	size:    [2]f64, // width and height the markup was written for
	align:   [2]f64, // preserveAspectRatio, 0 to 1 on each axis
	slice:   bool,
	stretch: bool, // preserveAspectRatio="none"
}

svg_text :: proc(markup: string) -> (result: Svg_Text) {
	if !strings.contains(markup, "<text") do return

	nodes, err := html_parse_fragment(markup)
	if err != "" do return

	root: ^Html_Node
	for node in nodes {
		if node.type == .Element && node.data == "svg" do root = node
	}
	if root == nil do return

	result.labels = svg_labels(root)
	result.align = {0.5, 0.5}
	result.size[0] = attr_length(root, "width").? or_else 0
	result.size[1] = attr_length(root, "height").? or_else 0
	if view, ok := view_box(root); ok {
		parts := strings.fields_proc(html_attr(root, "viewBox") or_else "", is_list_separator)
		origin_x, _ := svg_number(parts[0])
		origin_y, _ := svg_number(parts[1])
		result.view = {origin_x, origin_y, view.w, view.h}
	}

	aspect := strings.fields(html_attr(root, "preserveAspectRatio") or_else "")
	if len(aspect) > 0 {
		value := aspect[0]
		if value == "none" {
			result.stretch = true
		} else if len(value) == 8 {
			fraction :: proc(name: string) -> f64 {
				switch name {
				case "Min":
					return 0
				case "Max":
					return 1
				}
				return 0.5
			}
			result.align = {fraction(value[1:4]), fraction(value[5:8])}
		}
		result.slice = len(aspect) > 1 && aspect[1] == "slice"
	}
	return
}

@(private = "file")
walk_text :: proc(walk: ^Text_Walk, parent: ^Html_Node, state: Text_State) {
	for child := parent.first_child; child != nil; child = child.next_sibling {
		if child.type != .Element do continue

		switch child.data {
		case "defs",
		     "clipPath",
		     "mask",
		     "symbol",
		     "marker",
		     "pattern",
		     "linearGradient",
		     "radialGradient":
			continue
		case "text":
			child_state := state
			text_state(&child_state, child)
			walk.pen = {0, 0}
			walk.in_run = false
			walk.space = true
			first := len(walk.labels)
			text_run(walk, child, child_state)

			for len(walk.labels) > first {
				label := &walk.labels[len(walk.labels) - 1]
				label.text = strings.trim_right(label.text, " ")
				if label.text != "" do break
				pop(&walk.labels)
			}
		case:
			if attr_is(child, "display", "none") do continue

			child_state := state
			text_state(&child_state, child)
			walk_text(walk, child, child_state)
		}
	}
}

// text_run walks a text element or tspan: text nodes become labels at the pen, x and y move it.
@(private = "file")
text_run :: proc(walk: ^Text_Walk, element: ^Html_Node, state: Text_State) {
	moved := false
	if x, ok := first_length(element, "x", state.size); ok {
		walk.pen.x = x
		moved = true
	}
	if y, ok := first_length(element, "y", state.size); ok {
		walk.pen.y = y
		moved = true
	}
	shift: f64
	if dx, ok := first_length(element, "dx", state.size); ok {
		shift = dx
	}
	if dy, ok := first_length(element, "dy", state.size); ok {
		walk.pen.y += dy
		moved = true
	}
	if moved {
		walk.pen.x += shift
		shift = 0
		walk.in_run = false
	}

	for child := element.first_child; child != nil; child = child.next_sibling {
		switch {
		case child.type == .Text:
			text := collapse_svg_space(walk, child.data)
			if text == "" do continue

			add_label(walk, text, shift, state)
			shift = 0

		case child.type == .Element && child.data == "tspan":
			if attr_is(child, "display", "none") do continue

			child_state := state
			text_state(&child_state, child)
			text_run(walk, child, child_state)
		}
	}
}

@(private = "file")
add_label :: proc(walk: ^Text_Walk, text: string, shift: f64, state: Text_State) {
	if state.no_fill do return

	m := state.m
	label := Svg_Label {
		text           = text,
		follows        = walk.in_run,
		size           = state.size * math.sqrt(abs(m[0] * m[3] - m[1] * m[2])),
		letter_spacing = state.letter_spacing * math.sqrt(abs(m[0] * m[3] - m[1] * m[2])),
		anchor         = state.anchor,
		baseline       = state.baseline,
		family         = state.family,
		weight         = state.weight,
		italic         = state.italic,
		color          = state.fill,
		opacity        = state.opacity * state.fill_opacity,
		skewed         = m[1] != 0 || m[2] != 0,
	}

	if walk.in_run {
		label.x = shift * m[0]
		label.y = m[1] * walk.pen.x + m[3] * walk.pen.y + m[5]
	} else {
		label.x = m[0] * walk.pen.x + m[2] * walk.pen.y + m[4]
		label.y = m[1] * walk.pen.x + m[3] * walk.pen.y + m[5]
	}

	append(&walk.labels, label)
	walk.in_run = true
}

// collapse_svg_space is xml:space default: newlines go, and runs of spaces become one, also
// across tspans; the text's own start is trimmed.
@(private = "file")
collapse_svg_space :: proc(walk: ^Text_Walk, text: string) -> string {
	builder := strings.builder_make()
	for character in text {
		switch character {
		case '\n', '\r':
			continue
		case ' ', '\t':
			if !walk.space do strings.write_byte(&builder, ' ')
			walk.space = true
		case:
			strings.write_rune(&builder, character)
			walk.space = false
		}
	}
	return strings.to_string(builder)
}

@(private = "file")
attr_is :: proc(element: ^Html_Node, name, value: string) -> bool {
	attr, ok := html_attr(element, name)
	return ok && strings.trim_space(attr) == value
}

// text_state applies an element's presentation attributes to what its children inherit.
@(private = "file")
text_state :: proc(state: ^Text_State, element: ^Html_Node) {
	if transform, ok := html_attr(element, "transform"); ok {
		state.m = matrix_mul(state.m, parse_svg_transform(transform))
	}

	for attr in element.attrs {
		value := strings.trim_space(attr.value)
		switch attr.key {
		case "fill":
			lower_value := lower(value)
			switch {
			case lower_value == "none":
				state.no_fill = true
			case lower_value == "currentcolor":
				state.no_fill = false
				state.fill = nil
			case strings.has_prefix(lower_value, "url("):
				state.no_fill = false
				close_paren := strings.index_byte(value, ')')
				fallback := strings.trim_space(value[close_paren + 1:]) if close_paren >= 0 else ""
				color, color_ok := parse_color(fallback)
				state.fill = color if color_ok else BLACK
			case:
				if color, color_ok := parse_color(value); color_ok {
					state.no_fill = false
					state.fill = color
				}
			}
		case "fill-opacity":
			if number, ok := svg_fraction(value); ok do state.fill_opacity = number
		case "opacity":
			if number, ok := svg_fraction(value); ok do state.opacity *= number
		case "font-size":
			if size, ok := svg_length(value, state.size); ok && size > 0 do state.size = size
		case "letter-spacing":
			if value == "normal" {
				state.letter_spacing = 0
			} else if spacing, ok := svg_length(value, state.size); ok {
				state.letter_spacing = spacing
			}
		case "font-family":
			if family := first_family(value); family != "" do state.family = family
		case "font-weight":
			state.weight = svg_weight(value, state.weight)
		case "font-style":
			state.italic = value == "italic" || value == "oblique"
		case "text-anchor":
			switch value {
			case "start":
				state.anchor = .Start
			case "middle":
				state.anchor = .Middle
			case "end":
				state.anchor = .End
			}
		case "dominant-baseline":
			switch value {
			case "auto", "alphabetic":
				state.baseline = .Auto
			case "middle":
				state.baseline = .Middle
			case "central":
				state.baseline = .Central
			case "hanging":
				state.baseline = .Hanging
			case "text-top", "text-before-edge":
				state.baseline = .Text_Top
			case "text-bottom", "text-after-edge", "ideographic":
				state.baseline = .Text_Bottom
			}
		}
	}
}

@(private = "file")
first_family :: proc(value: string) -> string {
	family := value
	if comma := strings.index_byte(family, ','); comma >= 0 do family = family[:comma]
	return strings.trim(family, " \t\"'")
}

@(private = "file")
svg_weight :: proc(value: string, inherited: int) -> int {
	switch value {
	case "normal":
		return 400
	case "bold":
		return 700
	case "bolder":
		return 700 if inherited < 600 else 900
	case "lighter":
		return 100 if inherited < 600 else 400
	}
	if number, ok := strconv.parse_int(value); ok && number >= 1 && number <= 1000 do return number
	return inherited
}

@(private = "file")
svg_number :: proc(value: string) -> (f64, bool) {
	return css_number(strings.trim_suffix(strings.trim_space(value), "px"))
}

@(private = "file")
svg_fraction :: proc(value: string) -> (number: f64, ok: bool) {
	if percent, ok := cut_suffix(value, "%"); ok {
		number = css_number(percent) or_return
		return clamp(number / 100, 0, 1), true
	}
	number = css_number(value) or_return
	return clamp(number, 0, 1), true
}

@(private = "file")
svg_length :: proc(value: string, em: f64) -> (length: f64, ok: bool) {
	value := strings.trim_space(value)
	switch {
	case strings.has_suffix(value, "em"):
		number := css_number(value[:len(value) - 2]) or_return
		return number * em, true
	case strings.has_suffix(value, "%"):
		number := css_number(value[:len(value) - 1]) or_return
		return number * em / 100, true
	}
	return svg_number(value)
}

// first_length is the first of a list like x="10 20 30": per-glyph positions take only the first.
@(private = "file")
first_length :: proc(element: ^Html_Node, name: string, em: f64) -> (length: f64, ok: bool) {
	value := html_attr(element, name) or_return
	parts := strings.fields_proc(value, is_list_separator)
	if len(parts) == 0 do return 0, false
	return svg_length(parts[0], em)
}

@(private = "file")
matrix_mul :: proc(m, n: [6]f64) -> [6]f64 {
	return {
		m[0] * n[0] + m[2] * n[1],
		m[1] * n[0] + m[3] * n[1],
		m[0] * n[2] + m[2] * n[3],
		m[1] * n[2] + m[3] * n[3],
		m[0] * n[4] + m[2] * n[5] + m[4],
		m[1] * n[4] + m[3] * n[5] + m[5],
	}
}

// parse_svg_transform reads an svg transform list into one matrix.
parse_svg_transform :: proc(value: string) -> [6]f64 {
	result := [6]f64{1, 0, 0, 1, 0, 0}
	rest := value
	for {
		open := strings.index_byte(rest, '(')
		if open < 0 do break
		close := strings.index_byte(rest[open:], ')')
		if close < 0 do break

		name := strings.trim(rest[:open], " \t\n\r,")
		args: [6]f64
		count := 0
		for part in strings.fields_proc(rest[open + 1:][:close - 1], is_list_separator) {
			if count == len(args) do break
			args[count], _ = css_number(part)
			count += 1
		}
		rest = rest[open + close + 1:]

		step := [6]f64{1, 0, 0, 1, 0, 0}
		switch name {
		case "translate":
			step = {1, 0, 0, 1, args[0], args[1]}
		case "scale":
			sy := args[1] if count > 1 else args[0]
			step = {args[0], 0, 0, sy, 0, 0}
		case "matrix":
			if count == 6 do step = args
		case "rotate":
			angle := args[0] * math.PI / 180
			cos, sin := math.cos(angle), math.sin(angle)
			step = {cos, sin, -sin, cos, 0, 0}
			if count == 3 {
				step = matrix_mul({1, 0, 0, 1, args[1], args[2]}, step)
				step = matrix_mul(step, {1, 0, 0, 1, -args[1], -args[2]})
			}
		case "skewX":
			step = {1, 0, math.tan(args[0] * math.PI / 180), 1, 0, 0}
		case "skewY":
			step = {1, math.tan(args[0] * math.PI / 180), 0, 1, 0, 0}
		}
		result = matrix_mul(result, step)
	}
	return result
}

@(private = "file")
is_list_separator :: proc(character: rune) -> bool {
	return character == ',' || css_is_space(character)
}
