#+feature dynamic-literals
package design

import "core:strings"

DECORATION_LINE_NAMES := [Decoration_Line]string {
	.Underline    = "underline",
	.Line_Through = "line-through",
	.Overline     = "overline",
}
DECORATION_STYLE_NAMES := [Decoration_Style]string {
	.Solid  = "solid",
	.Double = "double",
	.Dotted = "dotted",
	.Dashed = "dashed",
	.Wavy   = "wavy",
}

// decoration_css is the text-decoration shorthand.
decoration_css :: proc(d: Decoration) -> string {return decoration_format(d, color_css)}

// The stored form is the shorthand with a hex colour, which the renderer reads.
decoration_wire :: proc(d: Decoration) -> string {return decoration_format(d, color_hex)}

decoration_format :: proc(d: Decoration, color: proc(c: Color) -> string) -> string {
	if d.lines == {} do return "none"
	parts: [dynamic]string
	for line in Decoration_Line {
		if line in d.lines do append(&parts, DECORATION_LINE_NAMES[line])
	}
	if d.style != .Solid do append(&parts, DECORATION_STYLE_NAMES[d.style])
	if c, ok := d.color.?; ok do append(&parts, color(c))
	if d.thickness > 0 do append(&parts, px(round2(d.thickness)))
	return strings.join(parts[:], " ")
}

wire_decoration :: proc(s, field: string) -> (Decoration, string) {
	d: Decoration
	for part in fields(s) {
		if part == "none" do continue
		found := false
		for line in Decoration_Line {
			if DECORATION_LINE_NAMES[line] == part {
				d.lines += {line}
				found = true
			}
		}
		if found do continue
		for style in Decoration_Style {
			if DECORATION_STYLE_NAMES[style] == part {
				d.style = style
				found = true
			}
		}
		if found do continue
		if v, ok := cut_suffix(part, "px"); ok {
			th, tok := parse_float(v)
			if !tok || th < 0 do return {}, errf("%s thickness %s is not a length", field, quote(part))
			d.thickness = th
			continue
		}
		c, err := wire_color(part, field)
		if err != "" do return {}, err
		d.color = c
	}
	if d.lines == {} do return {}, ""
	return d, ""
}
