package look

import "app:platform"
import "app:render"
import "app:theme"
import "core:strings"
import "core:unicode/utf8"

Variant :: enum u8 {
	Body,
	Meta,
	Label,
	Compact,
	Emphasis,
	Title,
	Heading,
	Display,
}

Tone :: enum u8 {
	Ink,
	Secondary,
	Muted,
	Faint,
	Accent,
	Danger,
	Warning,
	On_Accent,
	Inverse,
}

Weight :: enum u8 {
	Regular,
	Medium,
	Semibold,
	Heading,
	Bold,
}

Text :: struct {
	variant: Variant,
	weight:  Weight,
	tone:    Tone,
	color:   Color,
	size:    f32,
}

Style :: struct {
	size, line: f32,
	weight:     Weight,
	color:      Color,
}

TYPE := [Variant]theme.Type {
	.Body     = theme.TYPE_BODY,
	.Meta     = theme.TYPE_META,
	.Label    = theme.TYPE_LABEL,
	.Compact  = theme.TYPE_COMPACT,
	.Emphasis = theme.TYPE_EMPHASIS,
	.Title    = theme.TYPE_TITLE,
	.Heading  = theme.TYPE_HEADING,
	.Display  = theme.TYPE_DISPLAY,
}

WEIGHTS := [Weight]i32 {
	.Regular  = theme.WEIGHT_REGULAR,
	.Medium   = theme.WEIGHT_MEDIUM,
	.Semibold = theme.WEIGHT_SEMIBOLD,
	.Heading  = theme.WEIGHT_HEADING,
	.Bold     = theme.WEIGHT_BOLD,
}

ELLIPSIS :: "…"

tone_color :: proc(tone: Tone) -> Color {
	switch tone {
	case .Ink:
		return theme.INK
	case .Secondary:
		return theme.INK_SECONDARY
	case .Muted:
		return theme.MUTED
	case .Faint:
		return theme.FAINT
	case .Accent:
		return theme.ACCENT
	case .Danger:
		return theme.DANGER
	case .Warning:
		return theme.WARNING
	case .On_Accent:
		return theme.WHITE
	case .Inverse:
		return theme.CANVAS
	}
	return theme.INK
}

resolve :: proc(text_style: Text) -> Style {
	variant_type := TYPE[text_style.variant]
	color := tone_color(text_style.tone)
	if text_style.color.a > 0 {
		color = text_style.color
	}

	style := Style {
		size   = variant_type.size,
		line   = variant_type.line_height,
		weight = text_style.weight,
		color  = color,
	}
	if text_style.size > 0 {
		style.line = text_style.size * variant_type.line_height / variant_type.size
		style.size = text_style.size
	}

	return style
}

font_of :: proc(weight: Weight) -> int {
	return render.font_intern(theme.FONT, WEIGHTS[weight], false)
}

measure :: proc(content: string, text_style := Text{}) -> f32 {
	if content == "" {
		return 0
	}

	style := resolve(text_style)
	shaped := render.shape_plain(font_of(style.weight), content)
	width: f32
	for glyph in render.shaped_glyphs(shaped) {
		width += glyph.advance
	}

	return width * style.size
}

fit_text :: proc(content: string, max_w: f32, text_style := Text{}) -> string {
	if measure(content, text_style) <= max_w {
		return content
	}

	ellipsis_w := measure(ELLIPSIS, text_style)
	kept := len(content)
	for kept > 0 {
		_, rune_size := utf8.decode_last_rune_in_string(content[:kept])
		kept -= rune_size
		if measure(content[:kept], text_style) + ellipsis_w <= max_w {
			break
		}
	}

	trimmed := strings.trim_right_space(content[:kept])
	return strings.concatenate({trimmed, ELLIPSIS}, platform.tick_alloc())
}
