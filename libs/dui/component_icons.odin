package dui

import "core:math"

Icon :: enum u8 {
	None,
	Check,
	Chevron_Down,
	Chevron_Up,
	Chevron_Left,
	Chevron_Right,
	Close,
	Plus,
	Minus,
	More,
	Dot,
	Search,
	Grip,
	Sun,
	Moon,
}

// Lucide's moon, with the line the other icons have.
@(private = "file")
MOON_SVG :: `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.67" stroke-linecap="round" stroke-linejoin="round"><path d="M12 3a6 6 0 0 0 9 9 9 9 0 1 1-9-9Z"/></svg>`

@(private)
Icon_Draw :: struct {
	icon:  Icon,
	color: Color,
}

draw_icon :: proc(ui: ^UI, icon: Icon, rect: Rect, color: Color) {
	size := min(rect.w, rect.h)
	origin_x := rect.x + (rect.w - size) / 2
	origin_y := rect.y + (rect.h - size) / 2

	P :: proc(origin_x, origin_y, size, x, y: f32) -> Vec2 {
		return {origin_x + x * size, origin_y + y * size}
	}

	line_width := max(1.5, size / 9)

	switch icon {
	case .None:
	case .Check:
		draw_line(
			ui,
			P(origin_x, origin_y, size, 0.22, 0.52),
			P(origin_x, origin_y, size, 0.42, 0.72),
			line_width,
			color,
		)
		draw_line(
			ui,
			P(origin_x, origin_y, size, 0.42, 0.72),
			P(origin_x, origin_y, size, 0.8, 0.3),
			line_width,
			color,
		)
	case .Chevron_Down:
		draw_line(
			ui,
			P(origin_x, origin_y, size, 0.28, 0.4),
			P(origin_x, origin_y, size, 0.5, 0.62),
			line_width,
			color,
		)
		draw_line(
			ui,
			P(origin_x, origin_y, size, 0.5, 0.62),
			P(origin_x, origin_y, size, 0.72, 0.4),
			line_width,
			color,
		)
	case .Chevron_Up:
		draw_line(
			ui,
			P(origin_x, origin_y, size, 0.28, 0.6),
			P(origin_x, origin_y, size, 0.5, 0.38),
			line_width,
			color,
		)
		draw_line(
			ui,
			P(origin_x, origin_y, size, 0.5, 0.38),
			P(origin_x, origin_y, size, 0.72, 0.6),
			line_width,
			color,
		)
	case .Chevron_Right:
		draw_line(
			ui,
			P(origin_x, origin_y, size, 0.4, 0.28),
			P(origin_x, origin_y, size, 0.62, 0.5),
			line_width,
			color,
		)
		draw_line(
			ui,
			P(origin_x, origin_y, size, 0.62, 0.5),
			P(origin_x, origin_y, size, 0.4, 0.72),
			line_width,
			color,
		)
	case .Chevron_Left:
		draw_line(
			ui,
			P(origin_x, origin_y, size, 0.6, 0.28),
			P(origin_x, origin_y, size, 0.38, 0.5),
			line_width,
			color,
		)
		draw_line(
			ui,
			P(origin_x, origin_y, size, 0.38, 0.5),
			P(origin_x, origin_y, size, 0.6, 0.72),
			line_width,
			color,
		)
	case .Close:
		draw_line(
			ui,
			P(origin_x, origin_y, size, 0.28, 0.28),
			P(origin_x, origin_y, size, 0.72, 0.72),
			line_width,
			color,
		)
		draw_line(
			ui,
			P(origin_x, origin_y, size, 0.72, 0.28),
			P(origin_x, origin_y, size, 0.28, 0.72),
			line_width,
			color,
		)
	case .Plus:
		draw_line(
			ui,
			P(origin_x, origin_y, size, 0.5, 0.22),
			P(origin_x, origin_y, size, 0.5, 0.78),
			line_width,
			color,
		)
		draw_line(
			ui,
			P(origin_x, origin_y, size, 0.22, 0.5),
			P(origin_x, origin_y, size, 0.78, 0.5),
			line_width,
			color,
		)
	case .Minus:
		draw_line(
			ui,
			P(origin_x, origin_y, size, 0.24, 0.5),
			P(origin_x, origin_y, size, 0.76, 0.5),
			line_width,
			color,
		)
	case .More:
		dot := size * 0.14
		for k in 0 ..< 3 {
			center := P(origin_x, origin_y, size, 0.22 + f32(k) * 0.28, 0.5)
			draw_rect(ui, {center.x - dot / 2, center.y - dot / 2, dot, dot}, color, dot / 2)
		}
	case .Dot:
		dot := size * 0.45
		draw_rect(
			ui,
			{origin_x + (size - dot) / 2, origin_y + (size - dot) / 2, dot, dot},
			color,
			dot / 2,
		)
	case .Search:
		lens := size * 0.5
		draw_rect(
			ui,
			{origin_x + size * 0.16, origin_y + size * 0.16, lens, lens},
			{},
			lens / 2,
			color,
			line_width,
		)
		draw_line(
			ui,
			P(origin_x, origin_y, size, 0.6, 0.6),
			P(origin_x, origin_y, size, 0.82, 0.82),
			line_width,
			color,
		)
	case .Grip:
		dot := size * 0.12
		for row in 0 ..< 3 {
			for col in 0 ..< 2 {
				center := P(
					origin_x,
					origin_y,
					size,
					0.38 + f32(col) * 0.24,
					0.26 + f32(row) * 0.24,
				)
				draw_rect(ui, {center.x - dot / 2, center.y - dot / 2, dot, dot}, color, dot / 2)
			}
		}
	case .Sun:
		disc := size * 0.36
		draw_rect(
			ui,
			{origin_x + (size - disc) / 2, origin_y + (size - disc) / 2, disc, disc},
			{},
			disc / 2,
			color,
			line_width,
		)
		for k in 0 ..< 8 {
			angle := f32(k) * math.PI / 4
			center := Vec2{origin_x + size / 2, origin_y + size / 2}
			ray_dir := Vec2{math.cos(angle), math.sin(angle)}
			draw_line(
				ui,
				center + ray_dir * size * 0.32,
				center + ray_dir * size * 0.44,
				line_width * 0.8,
				color,
			)
		}
	case .Moon:
		draw_svg(ui, {origin_x, origin_y, size, size}, MOON_SVG, color)
	}
}

@(private)
icon_node_draw :: proc(ui: ^UI, node: ^Node) {
	icon_draw := (^Icon_Draw)(ui.node_extras[node.extra_idx].draw_data)

	color := icon_draw.color
	if color.a == 0 {
		color = node_style(ui, node).color
	}

	draw_icon(ui, icon_draw.icon, node_rect(node), color)
}

icon :: proc(ui: ^UI, icon: Icon, size: f32 = 0, color: Color = {}, loc := #caller_location) {
	id := make_id(ui, loc)

	size := size
	if size <= 0 {
		size = ui.styles.icon_size
	}

	icon_box := Box {
		width  = fixed(size),
		height = fixed(size),
	}
	new_node_idx := add_node(ui, id, .Box, icon_box)

	icon_draw := new(Icon_Draw, ui.temp)
	icon_draw^ = {icon, color}

	node_set_draw(ui, new_node_idx, icon_node_draw, icon_draw)
}

@(private)
icon_child :: proc(ui: ^UI, parent: Id, tag: u64, icon: Icon, size: f32, color: Color = {}) {
	icon_box := Box {
		width  = fixed(size),
		height = fixed(size),
	}
	new_node_idx := add_node(ui, sub_id(parent, tag), .Box, icon_box)

	icon_draw := new(Icon_Draw, ui.temp)
	icon_draw^ = {icon, color}

	node_set_draw(ui, new_node_idx, icon_node_draw, icon_draw)
}

@(private)
icon_source :: proc(
	ui: ^UI,
	parent: Id,
	tag: u64,
	icon: Icon,
	svg: string,
	image: string,
	size: f32,
	color: Color = {},
) -> bool {
	switch {
	case svg != "":
		svg_box := Box {
			width  = fixed(size),
			height = fixed(size),
			svg    = svg,
		}
		svg_box.text.color = color
		add_node(ui, sub_id(parent, tag), .Box, svg_box)
	case image != "":
		add_node(
			ui,
			sub_id(parent, tag),
			.Box,
			{width = fixed(size), height = fixed(size), image = image, fit = .Contain},
		)
	case icon != .None:
		icon_child(ui, parent, tag, icon, size, color)
	case:
		return false
	}

	return true
}
