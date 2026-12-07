package look

import "app:platform"
import "app:render"
import "app:theme"
import "core:math"

Rect :: platform.Rect
Color :: render.Color

NO_CLIP :: Rect{-1e9, -1e9, 2e9, 2e9}

@(private)
UNCLIPPED_MIN_W :: 1e8

BASELINE_OFFSET :: 0.36

paint_clip := NO_CLIP

pixel_ratio :: #force_inline proc() -> f32 {
	return render.state.pixel_ratio
}

rgb :: proc(hex: u32, alpha: u8 = 255) -> Color {
	return {u8(hex >> 16), u8(hex >> 8), u8(hex), alpha}
}

shade :: proc(color: Color, alpha: u8) -> Color {
	return {color.r, color.g, color.b, alpha}
}

fade :: proc(color: Color, amount: f32) -> Color {
	faded_alpha := u8(f32(color.a) * clamp(amount, 0, 1))
	return {color.r, color.g, color.b, faded_alpha}
}

inset :: proc(area: Rect, amount: f32) -> Rect {
	return {area.x + amount, area.y + amount, area.w - 2 * amount, area.h - 2 * amount}
}

intersect :: render.rect_intersect

device_clip :: proc() -> [4]f32 {
	clip := paint_clip
	if clip.w >= UNCLIPPED_MIN_W do return render.NO_CLIP

	ratio := pixel_ratio()
	return {clip.x * ratio, clip.y * ratio, clip.w * ratio, clip.h * ratio}
}

paint_rect :: proc(area: Rect, color: Color, radius: f32 = 0) {
	if color.a == 0 do return

	ratio := pixel_ratio()
	instance := render.Instance {
		rect   = {area.x * ratio, area.y * ratio, area.w * ratio, area.h * ratio},
		radii  = radius * ratio,
		clip   = device_clip(),
		color0 = color,
		params = {1, 0, 0, 1},
		meta   = {u8(render.Instance_Kind.Rect), u8(render.Instance_Fill.Solid), 0, 0},
	}
	render.batch_push(&render.state.batch, instance)
}

paint_stroke :: proc(area: Rect, color: Color, radius: f32 = 0, width: f32 = 1) {
	if color.a == 0 do return

	ratio := pixel_ratio()
	instance := render.Instance {
		rect   = {area.x * ratio, area.y * ratio, area.w * ratio, area.h * ratio},
		radii  = radius * ratio,
		clip   = device_clip(),
		color1 = color,
		params = {1, width * ratio, 0, 1},
		meta   = {
			u8(render.Instance_Kind.Rect),
			u8(render.Instance_Fill.None),
			0,
			u8(render.Stroke_Align.Inside),
		},
	}
	render.batch_push(&render.state.batch, instance)
}

paint_dashed :: proc(area: Rect, color: Color, radius: f32 = 8, width: f32 = 1.5) {
	if color.a == 0 do return

	ratio := pixel_ratio()
	instance := render.Instance {
		rect   = {area.x * ratio, area.y * ratio, area.w * ratio, area.h * ratio},
		radii  = radius * ratio,
		clip   = device_clip(),
		color1 = color,
		params = {1, width * ratio, 0, 1},
		meta   = {
			u8(render.Instance_Kind.Rect),
			u8(render.Instance_Fill.None),
			0,
			u8(render.Stroke_Align.Inside),
		},
		extra  = {0, u16(render.Stroke_Style.Dashed) | render.STROKE_THIN},
	}
	render.batch_push(&render.state.batch, instance)
}

paint_shadow :: proc(area: Rect, shadow: theme.Shadow, radius: f32 = 0) {
	if shadow.color.a == 0 || shadow.blur <= 0 {
		return
	}

	ratio := pixel_ratio()
	sigma := shadow.blur * 0.5 * ratio
	shadow_box := [4]f32{area.x * ratio, area.y * ratio, area.w * ratio, area.h * ratio}
	shadow_rect := [4]f32 {
		shadow_box.x + shadow.offset.x * ratio,
		shadow_box.y + shadow.offset.y * ratio,
		shadow_box.z,
		shadow_box.w,
	}

	instance := render.Instance {
		rect   = shadow_rect,
		radii  = radius * ratio,
		clip   = device_clip(),
		uv     = shadow_box,
		color0 = shadow.color,
		params = {3 * sigma + 1, 0, sigma, 1},
		meta   = {u8(render.Instance_Kind.Shadow), 0, 0, 0},
	}
	render.batch_push(&render.state.batch, instance)
}

paint_hline :: proc(x0, x1, y: f32, color: Color) {
	paint_rect({x0, y, x1 - x0, 1 / pixel_ratio()}, color)
}

paint_icon :: proc(icon_kind: Icon, area: Rect, color: Color) {
	if icon_kind == .None do return

	svg_id := render.svg_intern(ICON_SVG[icon_kind], color)
	render.state.svgs[svg_id].pinned = true

	ratio := pixel_ratio()
	clip_frame := render.Clip_Frame {
		clip    = device_clip(),
		opacity = 1,
	}
	device_rect := render.Rect{area.x * ratio, area.y * ratio, area.w * ratio, area.h * ratio}
	render.draw_svg_id(svg_id, device_rect, &clip_frame, 1)
}

paint_icon_in :: proc(icon_kind: Icon, area: Rect, color: Color, size: f32 = 16) {
	icon_x := area.x + (area.w - size) / 2
	icon_y := area.y + (area.h - size) / 2
	paint_icon(icon_kind, {icon_x, icon_y, size, size}, color)
}

paint_glyphs :: proc(
	font: int,
	shaped: render.Shaped,
	from, to: int,
	x, baseline, size: f32,
	color: Color,
	spacing: f32 = 0,
) -> f32 {
	ratio := pixel_ratio()
	size_px := size * ratio
	clip_frame := render.Clip_Frame {
		clip    = device_clip(),
		opacity = 1,
	}

	pen := math.round(x * ratio)
	baseline_px := math.round(baseline * ratio)
	pen_start := pen
	glyphs := render.shaped_glyphs(shaped)
	for glyph in glyphs[from:to] {
		if .Hidden not_in glyph.flags && .Space not_in glyph.flags {
			glyph_x := pen + glyph.offset_x * size_px
			glyph_y := baseline_px - glyph.offset_y * size_px
			render.push_glyph(
				int(glyph.font),
				glyph.id,
				size_px,
				glyph_x,
				glyph_y,
				color,
				&clip_frame,
				1,
			)
		}
		pen += glyph.advance * size_px + spacing * ratio
	}

	return (pen - pen_start) / ratio
}

paint_text :: proc(
	x, center_y: f32,
	content: string,
	text_style := Text{},
) -> (
	width: f32,
	ready: bool,
) {
	if content == "" do return 0, true

	style := resolve(text_style)
	font := font_of(style.weight)
	shaped := render.shape_plain(font, content)
	if !render.font_drawable(font) do return measure(content, text_style), false

	baseline := center_y + style.size * BASELINE_OFFSET
	width = paint_glyphs(font, shaped, 0, int(shaped.count), x, baseline, style.size, style.color)
	return width, !shaped.pending
}

paint_gradient :: proc(area: Rect, from, to: Color, radius: f32 = 0, angle: f32 = 90) {
	ratio := pixel_ratio()
	gradient := render.Gradient {
		angle = angle,
		count = 2,
	}
	gradient.stops[0] = {
		pos   = 0,
		color = from,
	}
	gradient.stops[1] = {
		pos   = 1,
		color = to,
	}

	w := area.w * ratio
	h := area.h * ratio
	instance := render.Instance {
		rect   = {area.x * ratio, area.y * ratio, w, h},
		radii  = radius * ratio,
		clip   = device_clip(),
		params = {1, 0, 0, 1},
		uv     = render.gradient_line(angle, w, h),
		extra  = {render.ramp_row(&render.state.ramps, &gradient), 0},
		meta   = {u8(render.Instance_Kind.Rect), u8(render.Instance_Fill.Gradient), 0, 0},
	}
	render.batch_push(&render.state.batch, instance)
}

swatch_paint :: proc(area: Rect, color: ^Color) {
	checker(area)
	paint_rect(area, color^, theme.RADIUS_SM)
	paint_stroke(area, theme.LINE, theme.RADIUS_SM)
}

checker :: proc(area: Rect, cell: f32 = 5) {
	paint_rect(area, theme.CANVAS, theme.RADIUS_SM)

	columns := int(area.w / cell + 0.5)
	rows := int(area.h / cell + 0.5)
	ratio := pixel_ratio()
	visible := intersect(area, paint_clip)
	checker_clip := [4]f32 {
		visible.x * ratio,
		visible.y * ratio,
		visible.w * ratio,
		visible.h * ratio,
	}

	for column in 0 ..< columns {
		for row in 0 ..< rows {
			if (column + row) % 2 != 0 {
				continue
			}

			cell_rect := Rect{area.x + f32(column) * cell, area.y + f32(row) * cell, cell, cell}
			instance := render.Instance {
				rect       = {
					cell_rect.x * ratio,
					cell_rect.y * ratio,
					cell_rect.w * ratio,
					cell_rect.h * ratio,
				},
				clip       = checker_clip,
				clip_radii = theme.RADIUS_SM * ratio,
				color0     = theme.CHECKER,
				params     = {1, 0, 0, 1},
				meta       = {u8(render.Instance_Kind.Rect), u8(render.Instance_Fill.Solid), 0, 0},
			}
			render.batch_push(&render.state.batch, instance)
		}
	}
}
