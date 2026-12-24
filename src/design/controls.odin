#+feature dynamic-literals
package design

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

// Form controls are boxes that draw what a browser draws for them by default. Their defaults are
// declarations before the element's style, so the style overrides them. The parts they draw from
// their state are built at render time (control_children), so they are never document nodes.
// Export writes the element and its state, and drops the declarations its defaults already give.

CONTROL_KINDS := map[string]Control_Kind {
	"button"   = .Button,
	"input"    = .Input,
	"textarea" = .Textarea,
	"select"   = .Select,
}

TEXT_INPUT_TYPES := [?]string{"search", "email", "password", "url", "tel", "number"}
BUTTON_INPUT_TYPES := [?]string{"submit", "reset", "button"}
CHECK_INPUT_TYPES := [?]string{"checkbox", "radio"}
UNDRAWN_INPUT_TYPES := [?]string {
	"range",
	"date",
	"datetime-local",
	"month",
	"week",
	"time",
	"color",
	"file",
	"image",
	"hidden",
}

TRANSPARENT :: Color{0, 0, 0, 0}
ACCENT :: Color{0, 117, 255, 255}
PLACEHOLDER_GRAY :: Color{117, 117, 117, 255}
DISABLED_ACCENT :: Color{209, 209, 209, 255}

CHECK_MARK :: `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 11 11" fill="none" stroke="#fff" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="M2.5 5.7 4.6 7.8 8.5 3.4"/></svg>`
ARROW_MARK :: `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 12 7" fill="#000"><path d="M1.75 .25 5 3.5 8.25 .25 9.75 1.75 5 6.5 .25 1.75Z"/></svg>`
ARROW_MARK_DISABLED :: `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 12 7" fill="#a6a6a6"><path d="M1.75 .25 5 3.5 8.25 .25 9.75 1.75 5 6.5 .25 1.75Z"/></svg>`

// accent_of is the accent-color a declaration list sets, if any.
accent_of :: proc(decls: []Decl) -> Maybe(Color) {
	found: Maybe(Color)
	for decl in decls {
		if decl.prop != "accent-color" do continue
		if color, ok := parse_color(decl.value); ok do found = color
	}

	return found
}

// input_type is the type an input is drawn as, and false when the design doesn't draw it. It's one
// of the constants, as documents keep it longer than what is parsed here.
input_type :: proc(el: ^Html_Node) -> (type: string, drawn: bool) {
	raw, _ := html_attr(el, "type")
	written := trim_lower(raw)
	for known in CHECK_INPUT_TYPES {
		if written == known do return known, true
	}
	for known in BUTTON_INPUT_TYPES {
		if written == known do return known, true
	}
	for known in TEXT_INPUT_TYPES {
		if written == known do return known, true
	}
	for known in UNDRAWN_INPUT_TYPES {
		if written == known do return known, false
	}
	return "text", true
}

is_button_input :: proc(type: string) -> bool {
	for known in BUTTON_INPUT_TYPES {
		if type == known do return true
	}

	return false
}

// styles_frame reports whether declarations set a background or a border, which takes a control
// out of its native look.
styles_frame :: proc(decls: []Decl) -> bool {
	for decl in decls {
		if strings.has_prefix(decl.prop, "background") do return true
		if strings.has_prefix(decl.prop, "border") && decl.prop != "border-radius" do return true
	}

	return false
}

// control_defaults are the declarations a browser gives a control of this kind before its style.
control_defaults :: proc(
	kind: Control_Kind,
	type: string,
	styled, checked, disabled: bool,
	accent: Color,
) -> [dynamic]Decl {
	decls: [dynamic]Decl
	append(
		&decls,
		Decl{"font-weight", "400"},
		Decl{"font-style", "normal"},
		Decl{"line-height", "normal"},
		Decl{"letter-spacing", "normal"},
		Decl{"word-spacing", "normal"},
		Decl{"text-transform", "none"},
		Decl{"text-indent", "0"},
		Decl{"text-shadow", "none"},
	)
	switch {
	case kind == .Button || is_button_input(type):
		fill, text, edge := "#efefef", "#000", "1px solid #767676"
		if disabled do fill, text, edge = "#eeeeee", "#ababab", "1px solid #cacaca"
		append(
			&decls,
			Decl{"color", text},
			Decl{"font-size", "13.3333px"},
			Decl{"text-align", "center"},
			Decl{"background", fill},
		)
		if styled {
			append(
				&decls,
				Decl{"padding", "1px 6px"},
				Decl{"border", "2px solid #767676"},
				Decl{"border-color", "#a8a8a8 #545454 #545454 #a8a8a8"},
			)
		} else {
			append(
				&decls,
				Decl{"padding", "2px 7px"},
				Decl{"border", edge},
				Decl{"border-radius", "3px"},
			)
		}
	case type == "checkbox" || type == "radio":
		fill, edge := "#fff", "1px solid #767676"
		if disabled do fill, edge = "#f8f8f8", "1px solid #d1d1d1"
		append(
			&decls,
			Decl{"position", "relative"},
			Decl{"background", fill},
			Decl{"padding", "0"},
			Decl{"width", "13px"},
			Decl{"height", "13px"},
			Decl{"border", edge},
		)
		if type == "checkbox" {
			append(&decls, Decl{"margin", "3px 3px 3px 4px"}, Decl{"border-radius", "3px"})
		} else {
			append(&decls, Decl{"margin", "3px 3px 0 5px"}, Decl{"border-radius", "50%"})
		}
		if checked {
			css := disabled ? "#d1d1d1" : color_css(accent)
			append(&decls, Decl{"border-color", css})
			if type == "checkbox" do append(&decls, Decl{"background", css})
		}
	case kind == .Input || kind == .Textarea:
		fill, text, edge := "#fff", "#000", "1px solid #767676"
		if disabled do fill, text, edge = "#f8f8f8", "#545454", "1px solid #d1d1d1"
		padding := "2px 3px"
		if kind == .Textarea do padding = "2px 12px 2px 2px" // Chrome reserves 10px past the columns
		append(
			&decls,
			Decl{"position", "relative"},
			Decl{"color", text},
			Decl{"font-size", "13.3333px"},
			Decl{"background", fill},
		)
		if kind == .Input && styled {
			append(
				&decls,
				Decl{"padding", "1px 2px"},
				Decl{"border", "2px solid #767676"},
				Decl{"border-color", "#545454 #a8a8a8 #a8a8a8 #545454"},
			)
		} else {
			append(&decls, Decl{"padding", padding}, Decl{"border", edge})
			if !styled do append(&decls, Decl{"border-radius", "3px"})
		}
	case kind == .Select:
		fill, text, edge := "#fff", "#000", "1px solid #767676"
		if disabled do fill, text, edge = "#fbfbfb", "#a6a6a6", "1px solid #dfdfdf"
		append(
			&decls,
			Decl{"position", "relative"},
			Decl{"color", text},
			Decl{"font-size", "13.3333px"},
			Decl{"background", fill},
			Decl{"padding", "1px 12px 1px 4px"}, // a select's arrow takes 12px
			Decl{"border", edge},
		)
		if !styled do append(&decls, Decl{"border-radius", "3px"})
	}

	return decls
}

// parse_control builds the box of a form element: its style, its state and, for a button, its
// content. The rest of what it draws comes from control_children.
parse_control :: proc(
	parser: ^Document_Parser,
	el: ^Html_Node,
	style: ^Style,
	parent: Parent_Context,
	depth: int,
	scope: Scope,
	kind: Control_Kind,
	type: string,
	styled, disabled: bool,
	accent: Maybe(Color),
) -> (
	^Box,
	bool,
) {
	control := new(Control)
	control.kind = kind
	control.type = type
	control.styled = styled
	control.disabled = disabled
	control.accent = accent
	control.size = 20
	control.rows = 2
	control.cols = 20

	value, _ := html_attr(el, "value")
	placeholder, _ := html_attr(el, "placeholder")
	_, control.checked = html_attr(el, "checked")
	control.placeholder = placeholder
	if size, ok := html_attr(el, "size"); ok {
		if n, parsed := strconv.parse_int(strings.trim_space(size)); parsed && n > 0 do control.size = n
	}
	if rows, ok := html_attr(el, "rows"); ok {
		if n, parsed := strconv.parse_int(strings.trim_space(rows)); parsed && n > 0 do control.rows = n
	}
	if cols, ok := html_attr(el, "cols"); ok {
		if n, parsed := strconv.parse_int(strings.trim_space(cols)); parsed && n > 0 do control.cols = n
	}
	control.value = value
	if kind == .Textarea do control.value = text_content(el)
	if kind == .Select do collect_options(el, control)

	box := new(Box)
	box.base = parser_base(parser, el, box_name(el.data))
	// A control is as wide as its content even as a block.
	if style.width == nil && parent.flow && !out_of_flow(style.position) {
		style.width = Size_Spec {
			size        = SIZE_HUG,
			fit_content = true,
		}
	}
	apply_box(style, box, parent, scope)
	box.control = control
	// A button centers what it holds, unless it lays it out itself.
	lays_out := style_is_flex(style) || style_is_grid(style)
	if kind == .Button && !lays_out {
		box.justify = .Center
		box.safe_justify = true
	}

	child := parser_child_context(box, style, parent)
	control.typography = inherited_typography(child.inherit)
	control.transform = child.inherit.transform

	if kind == .Button && type == "" {
		outer_holder := parser.holder
		parser.holder = box.id
		box.children = parse_content(parser, child_nodes(el), child, depth + 1, scope)
		parser.holder = outer_holder
	}

	return box, parser.err == ""
}

// collect_options reads a select's options, in its optgroups too, and the one it shows.
collect_options :: proc(el: ^Html_Node, control: ^Control) {
	for child in child_nodes(el) {
		if child.type != .Element do continue
		if child.data == "optgroup" {
			collect_options(child, control)
			continue
		}
		if child.data != "option" do continue

		if _, selected := html_attr(child, "selected"); selected && !control.has_selected {
			control.selected = len(control.options)
			control.has_selected = true
		}
		label, has_label := html_attr(child, "label")
		if !has_label do label = text_content(child)
		append(&control.options, strings.trim_space(label))
	}
}

// control_children are the children a control's box draws: a button's own content, else the parts
// its state draws. They are built in temporary memory, so they are never document nodes.
control_children :: proc(box: ^Box) -> []Node {
	control := box.control
	if control == nil || (control.kind == .Button && control.type == "") do return box.children[:]

	parts := make([dynamic]Node, 0, 3, context.temp_allocator)
	switch control.kind {
	case .Button:
		label := control.value
		if label == "" && control.type == "submit" do label = "Submit"
		if label == "" && control.type == "reset" do label = "Reset"
		if label != "" do append(&parts, part_text(box, control, "label", label, control.typography.color))
	case .Input:
		if control.type == "checkbox" || control.type == "radio" {
			if control.checked do append(&parts, checked_mark(box, control))
			break
		}
		append(&parts, size_text(box, control, width_probe(control.size)))
		append(&parts, shown_overlay(box, control, control.value, control.placeholder))
	case .Textarea:
		lines := make([dynamic]string, 0, control.rows, context.temp_allocator)
		for _ in 0 ..< control.rows do append(&lines, width_probe(control.cols))
		append(
			&parts,
			size_text(box, control, strings.join(lines[:], "\n", context.temp_allocator)),
		)
		append(&parts, shown_overlay(box, control, control.value, control.placeholder))
	case .Select:
		widest := ""
		for option in control.options {
			if len(option) > len(widest) do widest = option
		}
		size := part_text(box, control, "size", widest, TRANSPARENT)
		size.no_wrap = true
		size.round_up = true
		append(&parts, size)
		append(&parts, select_overlay(box, control))
		append(&parts, arrow_overlay(box, control))
	}

	return parts[:]
}

// part_id is the id of a part of a box, which the renderer gives its scene node.
part_id :: proc(box: ^Box, part: string) -> string {
	return strings.concatenate({box.id, "~", part}, context.temp_allocator)
}

// part_text is a text a control draws from its state.
part_text :: proc(box: ^Box, control: ^Control, part, value: string, color: Color) -> ^Text {
	text := new(Text, context.temp_allocator)
	text.id = part_id(box, part)
	text.name = part
	text.part = true
	text.w = SIZE_HUG
	text.h = SIZE_HUG
	text.typography = control.typography
	text.typography.color = color
	text.transform = control.transform
	text.text = value

	return text
}

// size_text is the text that sizes a field: it is as wide as its size or cols attribute says, and
// invisible.
size_text :: proc(box: ^Box, control: ^Control, value: string) -> ^Text {
	text := part_text(box, control, "size", value, TRANSPARENT)
	text.size_probe = true

	return text
}

// width_probe is n characters of average width, the last one the widest, which sizes a field.
width_probe :: proc(n: int) -> string {
	return strings.concatenate(
		{strings.repeat("a", n - 1, context.temp_allocator), "W"},
		context.temp_allocator,
	)
}

// part_overlay is a box over a control's content box, inside its border, which holds its shown
// parts so that they don't size it.
part_overlay :: proc(box: ^Box, part: string) -> ^Box {
	overlay := new(Box, context.temp_allocator)
	overlay.id = part_id(box, part)
	overlay.name = part
	overlay.part = true
	overlay.positioning = .Absolute
	overlay.w = SIZE_HUG
	overlay.h = SIZE_HUG
	overlay.x = box.padding[3]
	overlay.y = box.padding[0]
	overlay.right = box.padding[1]
	overlay.bottom = box.padding[2]
	overlay.layout = .Row
	overlay.align = .Center
	overlay.clip = true

	return overlay
}

// shown_overlay shows a text field's value, or its placeholder, or a textarea's text, wrapped.
shown_overlay :: proc(box: ^Box, control: ^Control, value, placeholder: string) -> ^Box {
	overlay := part_overlay(box, "shown")
	if control.kind == .Textarea {
		overlay.layout = .Column
		overlay.align = .Start
		overlay.justify = .Start
	}

	shown, color := value, control.typography.color
	if control.type == "password" {
		shown = strings.repeat("•", utf8.rune_count_in_string(shown), context.temp_allocator)
	}
	if shown == "" {
		shown, color = placeholder, PLACEHOLDER_GRAY
	}
	if shown != "" {
		append(&overlay.children, part_text(box, control, "shown-text", shown, color))
	}

	return overlay
}

// select_overlay shows a select's selected option.
select_overlay :: proc(box: ^Box, control: ^Control) -> ^Box {
	overlay := part_overlay(box, "shown")
	if control.selected < len(control.options) {
		option := control.options[control.selected]
		shown := part_text(box, control, "shown-text", option, control.typography.color)
		shown.no_wrap = true
		append(&overlay.children, shown)
	}

	return overlay
}

// arrow_overlay shows a select's arrow, which stays at the right edge whatever the padding.
arrow_overlay :: proc(box: ^Box, control: ^Control) -> ^Box {
	overlay := part_overlay(box, "arrow-box")
	overlay.justify = .End
	overlay.x = 0
	overlay.right = 0

	arrow := new(SVG, context.temp_allocator)
	arrow.id = part_id(box, "arrow")
	arrow.name = "arrow"
	arrow.part = true
	arrow.w = fixed(12)
	arrow.h = fixed(7)
	arrow.markup = ARROW_MARK_DISABLED if control.disabled else ARROW_MARK
	append(&overlay.children, arrow)

	return overlay
}

// checked_mark draws a checked checkbox's check mark, or a checked radio's gap and dot. The dot is
// 0.63 of the radio less 1.2px, which Chrome draws, and the white gap is what is left inside.
checked_mark :: proc(box: ^Box, control: ^Control) -> ^Box {
	overlay := part_overlay(box, "mark")
	overlay.justify = .Center

	if control.type == "checkbox" {
		mark := new(SVG, context.temp_allocator)
		mark.id = part_id(box, "check")
		mark.name = "check"
		mark.part = true
		mark.w = fixed(11)
		mark.h = fixed(11)
		mark.markup = CHECK_MARK
		append(&overlay.children, mark)
		return overlay
	}

	outer := box.w.px
	inner := outer - box.padding[1] - box.padding[3]
	dot := 0.63 * outer - 1.2

	gap := new(Box, context.temp_allocator)
	gap.id = part_id(box, "gap")
	gap.name = "gap"
	gap.part = true
	gap.w = fixed(inner)
	gap.h = fixed(inner)
	gap.paint.fill = Solid {
		color = WHITE,
	}
	gap.radius = {inner / 2, inner / 2, inner / 2, inner / 2}
	gap.layout = .Row
	gap.align = .Center
	gap.justify = .Center

	dot_color := control.accent.? or_else ACCENT
	if control.disabled do dot_color = DISABLED_ACCENT
	dot_rect := new(Rect, context.temp_allocator)
	dot_rect.id = part_id(box, "dot")
	dot_rect.name = "dot"
	dot_rect.part = true
	dot_rect.w = fixed(dot)
	dot_rect.h = fixed(dot)
	dot_rect.fill = Solid {
		color = dot_color,
	}
	dot_rect.radius = {dot / 2, dot / 2, dot / 2, dot / 2}
	append(&gap.children, dot_rect)

	append(&overlay.children, gap)
	return overlay
}

// control_export_decls drops the declarations of a control that its defaults already give, so the
// element written back carries only what its author set.
control_export_decls :: proc(box: ^Box, decls: []Decl, parent: Parent_Context) -> [dynamic]Decl {
	control := box.control
	defaults := control_defaults(
		control.kind,
		control.type,
		control.styled,
		control.checked,
		control.disabled,
		control.accent.? or_else ACCENT,
	)
	defer delete(defaults)

	style := compute_style(control_tag(control), defaults[:], parent, discard_scope())
	probe := Box{}
	apply_box(&style, &probe, parent, discard_scope())
	probed := css_of(&probe, parent)
	defer delete(probed)

	kept: [dynamic]Decl
	for decl in decls {
		if is_default_prop(decl.prop, defaults[:]) && has_decl(probed[:], decl) do continue
		append(&kept, decl)
	}

	return kept
}

control_tag :: proc(control: ^Control) -> string {
	switch control.kind {
	case .Button:
		return "input" if control.type != "" else "button"
	case .Input:
		return "input"
	case .Textarea:
		return "textarea"
	case .Select:
		return "select"
	}

	return ""
}

// is_default_prop reports whether prop is one of the defaults or a longhand of one.
is_default_prop :: proc(prop: string, defaults: []Decl) -> bool {
	for default in defaults {
		if strings.has_prefix(prop, default.prop) do return true
	}

	return false
}

has_decl :: proc(decls: []Decl, want: Decl) -> bool {
	for decl in decls {
		if decl.prop == want.prop && decl.value == want.value do return true
	}

	return false
}

// writer_control writes a form control as its element, with the attributes its state sets.
writer_control :: proc(
	writer: ^Html_Writer,
	box: ^Box,
	attrs: string,
	decls: []Decl,
	parent: Parent_Context,
	indent: int,
) {
	builder := &writer.builder
	control := box.control
	tag := control_tag(control)
	indentation := strings.repeat("  ", indent)

	extra: [dynamic]string
	switch {
	case control.kind == .Button && control.type != "":
		append(&extra, fmt_attr("type", control.type))
		if control.value != "" do append(&extra, fmt_attr("value", control.value))
	case control.kind == .Textarea:
		if control.rows != 2 do append(&extra, fmt_attr("rows", control.rows))
		if control.cols != 20 do append(&extra, fmt_attr("cols", control.cols))
	case control.kind == .Input:
		if control.type != "text" do append(&extra, fmt_attr("type", control.type))
		if control.type == "checkbox" || control.type == "radio" {
			if control.checked do append(&extra, " checked")
		} else {
			if control.size != 20 do append(&extra, fmt_attr("size", control.size))
			if control.value != "" do append(&extra, fmt_attr("value", control.value))
			if control.placeholder != "" do append(&extra, fmt_attr("placeholder", control.placeholder))
		}
	}
	if control.disabled do append(&extra, " disabled")

	written: [dynamic]Decl
	append(&written, ..decls)
	if accent, ok := control.accent.?; ok do append(&written, Decl{"accent-color", color_css(accent)})
	style_part := ""
	if style := style_attr(written[:]); style != "" {
		style_part = strings.concatenate({` style="`, escape_attr(style), `"`})
	}

	opening := strings.concatenate(
		{"<", tag, attrs, strings.concatenate(extra[:]), style_part, ">"},
	)
	strings.write_string(builder, opening)

	switch {
	case control.kind == .Button && control.type == "":
		if len(box.children) == 0 {
			strings.write_string(builder, "</button>\n")
			return
		}
		strings.write_string(builder, "\n")
		child_context := box_context(box, parent)
		for child in box.children {
			writer_node(writer, child, child_context, indent + 1, "")
		}
		strings.write_string(builder, strings.concatenate({indentation, "</button>\n"}))
	case control.kind == .Button || control.kind == .Input:
		strings.write_string(builder, "\n")
	case control.kind == .Textarea:
		strings.write_string(builder, escape_text(control.value))
		strings.write_string(builder, "</textarea>\n")
	case control.kind == .Select:
		strings.write_string(builder, "\n")
		for option, i in control.options {
			selected := " selected" if i == control.selected else ""
			strings.write_string(
				builder,
				strings.concatenate(
					{indentation, "  <option", selected, ">", escape_text(option), "</option>\n"},
				),
			)
		}
		strings.write_string(builder, strings.concatenate({indentation, "</select>\n"}))
	}
}

fmt_attr :: proc(name: string, value: $T) -> string {
	return strings.concatenate({" ", name, `="`, escape_attr(fmt.tprint(value)), `"`})
}
