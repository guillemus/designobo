package renderer

import "core:math"

// Borders that aren't one plain ring: double, groove and ridge are two, one inside the other, and
// inset and outset are one with two of its sides darker. Widths and shades are Chrome's.

STROKE_RINGS :: bit_set[Stroke_Style]{.Double, .Groove, .Ridge}

// Which sides a style darkens in its outer half: the top and left ones, or the other two.
STROKE_SUNKEN :: bit_set[Stroke_Style]{.Inset, .Groove}

// stroke_shade turns a node's inset and outset sides into plain ones of the colours they show, and
// thin double, groove and ridge ones into the plain ones they look like.
stroke_shade :: proc(node: ^Node, widths: [4]f32) {
	for side in 0 ..< 4 {
		style := &node.stroke_styles[side]
		switch style^ {
		case .Solid, .Dashed, .Dotted:
			continue

		case .Double:
			if widths[side] < 3 do style^ = .Solid

		case .Groove, .Ridge:
			if widths[side] <= 1 {
				style^ = .Solid
			}

		case .Inset, .Outset:
			node.stroke_colors[side] = side_shade(node.stroke_colors[side], side, style^ == .Inset)
			style^ = .Solid
		}
		node.stroke_multi = true
	}
}

// MIN_SHADE_CONTRAST is how much a colour must differ from its dark shade to be shaded with it.
@(private = "file")
MIN_SHADE_CONTRAST :: 1.25

// side_shade is what a side of a sunken or raised box looks like: a dark shade of its colour or a
// light one. A colour too dark for that takes two light ones.
side_shade :: proc(color: Color, side: int, sunken: bool) -> Color {
	shade := color
	dark := color_dark(color)
	too_dark := contrast_ratio(color, dark) < MIN_SHADE_CONTRAST
	if too_dark do shade = color_light(color)

	top_left := side == 0 || side == 3
	if top_left != sunken do return color_light(shade)
	if too_dark do return shade

	return dark
}

// color_dark and color_light are Chrome's Color::Dark and Color::Light.
color_dark :: proc(color: Color) -> Color {
	if color.rgb == {255, 255, 255} do return {171, 171, 171, color.a}

	highest := f32(max(color.r, color.g, color.b)) / 255
	if highest == 0 do return color
	return color_scaled(color, max((highest - 0.33) / highest, 0))
}

color_light :: proc(color: Color) -> Color {
	if color.rgb == {0, 0, 0} do return {84, 84, 84, color.a}

	highest := f32(max(color.r, color.g, color.b)) / 255
	return color_scaled(color, min(highest + 0.33, 1) / highest)
}

@(private = "file")
color_scaled :: proc(color: Color, factor: f32) -> Color {
	scaled := color
	for i in 0 ..< 3 {
		scaled[i] = u8(min(f32(color[i]) / 255 * factor * 255.999, 255))
	}
	return scaled
}

@(private = "file")
contrast_ratio :: proc(a, b: Color) -> f32 {
	luminance :: proc(color: Color) -> f32 {
		linear: [3]f32
		for i in 0 ..< 3 {
			channel := f32(color[i]) / 255
			linear[i] = channel / 12.92
			if channel > 0.04045 do linear[i] = math.pow((channel + 0.055) / 1.055, 2.4)
		}
		return linear.r * 0.2126 + linear.g * 0.7152 + linear.b * 0.0722
	}

	first := luminance(a)
	second := luminance(b)
	return (max(first, second) + 0.05) / (min(first, second) + 0.05)
}

// stroke_has_rings is whether any of a node's sides is drawn as two rings.
stroke_has_rings :: proc(node: ^Node) -> bool {
	if !node.stroke_multi || node.stroke_width <= 0 do return false

	for style, side in node.stroke_styles {
		if style in STROKE_RINGS && node.stroke_widths[side] > 0 do return true
	}

	return false
}

// push_rings draws a border some of whose sides are double, groove or ridge: first the sides that
// aren't, then the outer ring of those that are, and then their inner one.
push_rings :: proc(
	frame: ^Frame,
	node: ^Node,
	box: Rect,
	radii: [4]f32,
	clip_frame: ^Clip_Frame,
	opacity: f32,
	scale: f32,
) {
	density := state.edge_density
	if density <= 0 do density = scale

	for pass in 0 ..< 3 {
		inset, widths: [4]f32
		ring := Node {
			kind         = .Box,
			box          = node.box,
			radius_y     = node.radius_y,
			stroke_align = .Inside,
			stroke_multi = true,
			stroke_sides = true,
		}

		shown := false
		for style, side in node.stroke_styles {
			width := node.stroke_widths[side]
			rings := style in STROKE_RINGS
			ring.stroke_widths[side] = width
			if pass > 0 {
				// The two halves meet at a whole px, the later one of a middle that isn't.
				half := width * density / 2
				first := math.ceil(half - 0.01)
				if side == 1 || side == 2 do first = math.floor(half + 0.01)
				first /= density
				second := first
				if style == .Double {
					first = math.round(width * density / 3) / density
					second = width - first
				}
				inset[side] = 0 if pass == 1 else second
				ring.stroke_widths[side] = first if pass == 1 else width - second
			}
			widths[side] = ring.stroke_widths[side]
			if width <= 0 || rings != (pass > 0) do continue

			shown = true
			ring.stroke_colors[side] = node.stroke_colors[side]
			if !rings {
				ring.stroke_styles[side] = style
				continue
			}
			if style != .Double {
				sunken := (style == .Groove) == (pass == 1)
				ring.stroke_colors[side] = side_shade(node.stroke_colors[side], side, sunken)
			}
		}
		if !shown do continue

		ring_box := box
		ring_radii := radii
		if pass == 2 {
			outer := ring
			outer.stroke_widths = inset
			outer.stroke_width = max(inset[0], inset[1], inset[2], inset[3])
			ring_box, ring_radii = padding_box(&outer, box, radii, scale)
			if node.radius_y != {} {
				ring.radius_y = inset_radii_y(node.radius_y * scale, inset * scale) / scale
			}
		}
		ring.stroke_width = max(widths[0], widths[1], widths[2], widths[3])
		push_box(frame, &ring, ring_box, ring_radii, clip_frame, opacity, scale, .Stroke)
	}
}

// push_collapsed draws the sides a collapsed cell paints, each a line centred on the cell's edge.
// Where lines cross, the strongest one covers the joint and the others stop at it (Node.joints).
push_collapsed :: proc(
	frame: ^Frame,
	node: ^Node,
	box: Rect,
	clip_frame: ^Clip_Frame,
	opacity: f32,
	scale: f32,
) {
	// line_start is how far before an edge a line centred on it starts, snapped as boxes are.
	line_start :: proc(edge, width, scale: f32) -> f32 {
		return (edge_snapped(edge - width / 2) - edge_snapped(edge)) * scale
	}

	near := [2]f32{node.box.x, node.box.y}
	far := near + {node.box.w, node.box.h}
	drawn_near := [2]f32{box.x, box.y}
	drawn_far := drawn_near + {box.w, box.h}

	for width, side in node.stroke_widths {
		if width <= 0 do continue

		along := 0
		if side == 1 || side == 3 do along = 1
		across := 1 - along

		at := drawn_near[across] + line_start(near[across], width, scale)
		if side == 1 || side == 2 {
			at = drawn_far[across] + line_start(far[across], width, scale)
		}

		first_joint := node.joints[side][0]
		last_joint := node.joints[side][1]
		start := drawn_near[along] + line_start(near[along], abs(first_joint), scale)
		end := drawn_far[along] + line_start(far[along], abs(last_joint), scale)
		if first_joint < 0 do start -= first_joint * scale
		if last_joint > 0 do end += last_joint * scale
		if end <= start do continue

		line_box := Rect{start, at, end - start, width * scale}
		if along == 1 do line_box = {at, start, width * scale, end - start}

		line := Node {
			kind = .Box,
			box  = {0, 0, line_box.w / scale, line_box.h / scale},
		}
		if node.stroke_styles[side] == .Solid {
			line.fill_kind = .Solid
			line.fill = node.stroke_colors[side]
		} else {
			line.stroke_align = .Inside
			line.stroke_sides = true
			line.stroke_multi = true
			line.stroke_width = width
			line.stroke_widths[side] = width
			line.stroke_colors[side] = node.stroke_colors[side]
			line.stroke_styles[side] = node.stroke_styles[side]
		}
		push_box(frame, &line, line_box, {}, clip_frame, opacity, scale, .All)
	}
}
