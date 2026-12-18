package dui

import "core:strconv"
import "core:strings"

SVG_DEFAULT_SIZE :: 100

svg_size :: proc(markup: string) -> (Vec2, bool) {
	tag, found := svg_root_tag(markup)
	if !found do return {}, false

	width, has_width := svg_length(svg_attribute(tag, "width"))
	height, has_height := svg_length(svg_attribute(tag, "height"))
	view_box, has_view_box := svg_view_box(svg_attribute(tag, "viewBox"))

	size := Vec2{SVG_DEFAULT_SIZE, SVG_DEFAULT_SIZE}
	switch {
	case has_width && has_height:
		size = {width, height}
	case has_view_box && has_width:
		size = {width, width * view_box.y / view_box.x}
	case has_view_box && has_height:
		size = {height * view_box.x / view_box.y, height}
	case has_view_box:
		size = view_box
	case has_width:
		size = {width, SVG_DEFAULT_SIZE}
	case has_height:
		size = {SVG_DEFAULT_SIZE, height}
	}

	// The aspect of extreme sizes can still overflow or come to nothing.
	if !svg_positive(size.x) || !svg_positive(size.y) {
		return {SVG_DEFAULT_SIZE, SVG_DEFAULT_SIZE}, true
	}
	return size, true
}

// NaN, infinite or not above zero: a size no picture can have.
@(private)
svg_positive :: proc(number: f32) -> bool {
	return number > 0 && number <= max(f32)
}

@(private)
svg_root_tag :: proc(markup: string) -> (string, bool) {
	rest := markup
	for {
		open := strings.index_byte(rest, '<')
		if open < 0 do return "", false

		rest = rest[open:]

		switch {
		case strings.has_prefix(rest, "<!--"):
			close := strings.index(rest, "-->")
			if close < 0 do return "", false

			rest = rest[close + 3:]
		case strings.has_prefix(rest, "<?") || strings.has_prefix(rest, "<!"):
			close := strings.index_byte(rest, '>')
			if close < 0 do return "", false

			rest = rest[close + 1:]
		case:
			name_end := 1
			for name_end < len(rest) &&
			    !svg_space(rest[name_end]) &&
			    rest[name_end] != '>' &&
			    rest[name_end] != '/' {
				name_end += 1
			}

			name := rest[1:name_end]
			if colon := strings.last_index_byte(name, ':'); colon >= 0 {
				name = name[colon + 1:]
			}
			if name != "svg" do return "", false

			close := strings.index_byte(rest, '>')
			if close < 0 do return "", false

			return rest[name_end:close], true
		}
	}
}

@(private)
svg_space :: proc(c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\n' || c == '\r'
}

@(private)
svg_attribute :: proc(tag: string, name: string) -> string {
	rest := tag
	for len(rest) > 0 {
		name_idx := strings.index(rest, name)
		if name_idx < 0 do return ""

		starts_word := name_idx == 0 || svg_space(rest[name_idx - 1])
		after_name := rest[name_idx + len(name):]
		after := strings.trim_left(after_name, " \t\r\n")
		rest = after_name
		if !starts_word || len(after) == 0 || after[0] != '=' do continue

		value := strings.trim_left(after[1:], " \t\r\n")
		if len(value) == 0 || (value[0] != '"' && value[0] != '\'') {
			return ""
		}

		quoted := value[1:]
		close := strings.index_byte(quoted, value[0])
		if close < 0 do return ""

		return quoted[:close]
	}

	return ""
}

@(private)
svg_length :: proc(value: string) -> (f32, bool) {
	text := strings.trim_space(value)
	text = strings.trim_suffix(text, "px")
	number, ok := strconv.parse_f32(strings.trim_space(text))
	if !ok || !svg_positive(number) do return 0, false

	return number, true
}

@(private)
svg_view_box :: proc(value: string) -> (Vec2, bool) {
	numbers: [4]f32
	count := 0
	rest := value
	for count < 4 {
		rest = strings.trim_left(rest, " \t\r\n,")
		if len(rest) == 0 do break

		end := 0
		for end < len(rest) && !svg_space(rest[end]) && rest[end] != ',' {
			end += 1
		}

		number, ok := strconv.parse_f32(rest[:end])
		if !ok do return {}, false

		numbers[count] = number
		count += 1
		rest = rest[end:]
	}

	if count < 4 || !svg_positive(numbers[2]) || !svg_positive(numbers[3]) {
		return {}, false
	}

	return {numbers[2], numbers[3]}, true
}

@(private)
fit_svg :: proc(rect: Rect, size: Vec2) -> Rect {
	if size.x <= 0 || size.y <= 0 || rect.w <= 0 || rect.h <= 0 {
		return rect
	}

	dest, _ := fit_image(rect, size, .Contain)
	return dest
}

draw_svg :: proc(ui: ^UI, rect: Rect, markup: string, color: Color) {
	size, ok := svg_size(markup)
	if !ok do return

	command := Command {
		kind    = .Svg,
		rect    = fit_svg(rect, size),
		text    = markup,
		color   = color,
		opacity = ui_alpha(ui),
	}
	append(&ui.commands, command)
}

Svg_Options :: struct {
	width, height: Size,
	color:         Color,
	alt:           string,
	key:           u64,
}

svg :: proc(
	ui: ^UI,
	markup: string,
	options: Svg_Options = {},
	loc := #caller_location,
) -> Result {
	id := make_id(ui, loc, options.key)
	box := Box {
		width  = options.width,
		height = options.height,
		svg    = markup,
	}
	box.text.color = options.color
	if options.alt != "" {
		box.role = .Image
		box.label = options.alt
	}

	new_node_idx := add_node(ui, id, .Box, box, {.Intrinsic})
	ui.last_id = id
	ui.last_node = new_node_idx
	return interact(ui, id)
}
