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

decoration_css :: proc(d: Decoration) -> string {
	if d.lines == {} do return "none"

	parts: [dynamic]string
	for line in Decoration_Line {
		if line in d.lines do append(&parts, DECORATION_LINE_NAMES[line])
	}
	if d.style != .Solid do append(&parts, DECORATION_STYLE_NAMES[d.style])
	if c, ok := d.color.?; ok do append(&parts, color_css(c))
	if d.thickness > 0 do append(&parts, css_px(round2(d.thickness)))

	return strings.join(parts[:], " ")
}
