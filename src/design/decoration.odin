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

// decoration_decls writes text-decoration and the longhands it does not reset.
decoration_decls :: proc(decls: ^[dynamic]Decl, decoration: Decoration) {
	append(decls, Decl{"text-decoration", decoration_css(decoration)})
	if offset, ok := decoration.underline_offset.?; ok {
		append(decls, Decl{"text-underline-offset", css_px(offset)})
	}
	if skip_ink, ok := decoration.skip_ink.?; ok && !skip_ink {
		append(decls, Decl{"text-decoration-skip-ink", "none"})
	}
}

decoration_css :: proc(decoration: Decoration) -> string {
	if decoration.lines == {} {
		return "none"
	}

	parts: [dynamic]string
	for line in Decoration_Line {
		if line in decoration.lines {
			append(&parts, DECORATION_LINE_NAMES[line])
		}
	}

	if decoration.style != .Solid {
		append(&parts, DECORATION_STYLE_NAMES[decoration.style])
	}
	if color, ok := decoration.color.?; ok {
		append(&parts, color_css(color))
	}
	if decoration.thickness > 0 {
		append(&parts, css_px(round2(decoration.thickness)))
	}

	return strings.join(parts[:], " ")
}
