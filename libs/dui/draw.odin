package dui

import "core:fmt"
import "core:mem"
import "core:slice"

Command_Kind :: enum u8 {
	Rect,
	Line,
	Text,
	Clip,
	Shadow,
	Host,
	Group_Begin,
	Group_End,
	Image,
	Svg,
	Gpu, // a region drawn by the app's own GPU work (region_gpu)
	// What follows up to the matching Transform_End draws through `mat` (Box.transform), from
	// the coordinates before it to those after. rect is what it covers before.
	Transform_Begin,
	Transform_End,
}

Command :: struct {
	rect:         Rect,
	color:        Color,
	radius:       f32,
	opacity:      f32,
	width:        f32,
	kind:         Command_Kind,
	border_style: Border_Style,
	rtl:          bool,
	_:            u8,
	using _:      struct #raw_union {
		using _rect:  struct {
			gradient:     ^Gradient,
			border_sides: Pad,
			border:       Color,
			border_width: f32,
		},
		using _text:  struct {
			text: string,
			font: Font,
			size: f32,
		},
		using _image: struct {
			image: string,
			uv:    Rect,
		},
		using _line:  struct {
			a, b: Vec2,
		},
		using _gpu:   struct {
			user:     rawptr,
			callback: rawptr,
			id:       Id,
		},
		using _mat:   struct {
			mat: Mat3,
		},
		// Top left, top right, bottom right, bottom left.
		using _clip:  struct {
			clip_radii: [4]f32,
		},
	},
}

#assert(size_of(Command) == 80)

@(private)
Paint_State :: struct {
	clip:  Rect,
	alpha: f32,
}

@(private)
fade :: #force_inline proc(ui: ^UI, color: Color) -> Color {
	alpha := ui_alpha(ui)
	if alpha >= 1 do return color

	return {color.r, color.g, color.b, u8(f32(color.a) * alpha)}
}

@(private)
ui_alpha :: #force_inline proc(ui: ^UI) -> f32 {
	if ui.paint_alpha <= 0 do return 1

	return ui.paint_alpha
}

@(private)
cmd_alloc :: #force_inline proc(ui: ^UI) -> ^Command {
	n := len(ui.commands)
	if n == cap(ui.commands) {
		reserve(&ui.commands, max(cap(ui.commands) * 2, 256))
	}
	non_zero_resize(&ui.commands, n + 1)
	return &ui.commands[n]
}

draw_rect :: proc(
	ui: ^UI,
	rect: Rect,
	fill: Color,
	radius: f32 = 0,
	border: Color = {},
	border_width: f32 = 0,
	border_sides: Pad = {},
	border_style := Border_Style.Solid,
	gradient: ^Gradient = nil,
) {
	has_border := border.a != 0 && (border_width > 0 || border_sides != {})
	has_gradient := gradient != nil && gradient.count > 0
	if fill.a == 0 && !has_gradient && !has_border {
		return
	}

	dst := cmd_alloc(ui)
	dst.rect = rect
	dst.color = fade(ui, fill)
	dst.radius = radius
	dst.opacity = 0
	dst.width = 0
	dst.kind = .Rect
	dst.border_style = border_style
	dst.rtl = false
	dst.border = fade(ui, border)
	dst.border_width = border_width
	dst.border_sides = border_sides
	dst.gradient = nil
	if has_gradient {
		faded := gradient^
		for &stop in faded.stops[:faded.count] {
			stop.color = fade(ui, stop.color)
		}
		dst.gradient = new_clone(faded, ui.temp)
	}
}

draw_line :: proc(ui: ^UI, a, b: Vec2, width: f32, color: Color) {
	dst := cmd_alloc(ui)
	dst^ = Command {
		kind  = .Line,
		a     = a,
		b     = b,
		width = width,
		color = fade(ui, color),
	}
}

draw_text :: proc(
	ui: ^UI,
	pos: Vec2,
	text: string,
	font: Font,
	size: f32,
	color: Color,
	rtl := false,
	bounds := Vec2{},
) {
	if len(text) == 0 do return

	dst := cmd_alloc(ui)
	dst.rect = {pos.x, pos.y, bounds.x, bounds.y}
	dst.color = fade(ui, color)
	dst.radius = 0
	dst.opacity = 0
	dst.width = 0
	dst.kind = .Text
	dst.border_style = .Solid
	dst.rtl = rtl
	dst.text = text
	dst.font = font
	dst.size = size
}

draw_shadow :: proc(ui: ^UI, rect: Rect, radius: f32, shadow: Shadow) {
	if shadow.color.a == 0 do return

	shadow_rect := Rect {
		rect.x + shadow.offset.x - shadow.spread,
		rect.y + shadow.offset.y - shadow.spread,
		rect.w + 2 * shadow.spread,
		rect.h + 2 * shadow.spread,
	}
	command := Command {
		kind   = .Shadow,
		rect   = shadow_rect,
		uv     = rect,
		radius = radius + shadow.spread,
		width  = shadow.blur,
		color  = fade(ui, shadow.color),
	}
	append(&ui.commands, command)
}

// Calls Config.draw_host (Renderer.draw_host) with user here in paint order, e.g. in a region's
// draw.
draw_host :: proc(ui: ^UI, rect: Rect, user: rawptr) {
	append(&ui.commands, Command{kind = .Host, rect = rect, user = user})
}

// Clips what is drawn after it to rect with rounded corners, within the clip already there, until
// the matching draw_clip_end: a canvas's save, clip(roundRect) and restore.
draw_clip_begin :: proc(ui: ^UI, rect: Rect, radius: f32 = 0) {
	append(&ui.draw_clips, Saved_Clip{ui.paint_clip, ui.paint_clip_radii})

	corner_radius := min(radius, rect.w / 2, rect.h / 2)
	ui.paint_clip, ui.paint_clip_radii = clip_within(ui, rect, corner_radius, ui.paint_clip)
	set_clip(ui, ui.paint_clip, true, ui.paint_clip_radii)
}

// Puts back the clip from before the matching draw_clip_begin.
draw_clip_end :: proc(ui: ^UI) {
	assert(len(ui.draw_clips) > 0, "dui: draw_clip_end without draw_clip_begin")

	saved := pop(&ui.draw_clips)
	ui.paint_clip = saved.rect
	ui.paint_clip_radii = saved.radii
	restore_clip(ui, saved.rect)
}

@(private)
Saved_Clip :: struct {
	rect:  Rect,
	radii: [4]f32,
}

// After an app's draw: closes the clips it left open, so they don't cut what paints after it.
@(private)
draw_clips_close :: proc(ui: ^UI) {
	open_count := len(ui.draw_clips)
	for len(ui.draw_clips) > 0 {
		draw_clip_end(ui)
	}
	fmt.assertf(open_count == 0, "dui: %d draw_clip_begin(s) without draw_clip_end", open_count)
}

@(private)
set_clip :: proc(ui: ^UI, rect: Rect, on: bool, radii: [4]f32 = {}) {
	command := Command {
		kind = .Clip,
		rect = {0, 0, -1, -1},
	}
	if on {
		command.rect = rect
		command.clip_radii = radii
	}

	command_count := len(ui.commands)
	if command_count > 0 && ui.commands[command_count - 1].kind == .Clip {
		ui.commands[command_count - 1] = command
		return
	}
	append(&ui.commands, command)
}

// Back to clip, the one around the box that set its own.
@(private)
restore_clip :: proc(ui: ^UI, clip: Rect) {
	on := clip != ui.full_clip || ui.paint_clip_radii != {}
	set_clip(ui, clip, on, ui.paint_clip_radii)
}

// What clip's rounded corners leave of inner's, a rect within it.
@(private)
clip_radii_inside :: proc(clip: Rect, radii: [4]f32, inner: Rect) -> [4]f32 {
	if radii == {} do return {}

	left := inner.x - clip.x
	top := inner.y - clip.y
	right := clip.x + clip.w - inner.x - inner.w
	bottom := clip.y + clip.h - inner.y - inner.h
	return {
		max(radii[0] - max(left, top), 0),
		max(radii[1] - max(right, top), 0),
		max(radii[2] - max(right, bottom), 0),
		max(radii[3] - max(left, bottom), 0),
	}
}

// How far the border covers the boxes in it on each side.
@(private)
node_border :: proc(ui: ^UI, node: ^Node) -> Pad {
	if node.border.a == 0 || .Border_Above in node.bits do return {}

	if .Has_Border_Sides in node.bits {
		sides := ui.node_extras[node.extra_idx].border_sides
		if sides != {} do return sides
	}
	return all(node.border_width)
}

// What a clipping box shows of the boxes in it, within clip: the inside of its border, corners
// included, as CSS overflow does.
@(private)
node_clip :: proc(ui: ^UI, node: ^Node, clip: Rect) -> (Rect, [4]f32) {
	rect := node_rect(node)
	border := node_border(ui, node)
	inside := Rect {
		rect.x + border.left,
		rect.y + border.top,
		max(rect.w - border.left - border.right, 0),
		max(rect.h - border.top - border.bottom, 0),
	}
	radius := min(node.radius, rect.w / 2, rect.h / 2)
	inside_radii := clip_radii_inside(rect, radius, inside)
	return clip_within(ui, inside, inside_radii, clip)
}

// What a rounded rect shows within clip, the clip paint is in: their overlap, with the corners of
// both.
@(private)
clip_within :: proc(ui: ^UI, rect: Rect, radii: [4]f32, clip: Rect) -> (Rect, [4]f32) {
	shown := rect_intersect(rect, clip)
	own := clip_radii_inside(rect, radii, shown)
	around := clip_radii_inside(clip, ui.paint_clip_radii, shown)
	shown_radii: [4]f32
	for corner in 0 ..< 4 {
		shown_radii[corner] = max(own[corner], around[corner])
	}
	return shown, shown_radii
}

text_origin :: #force_inline proc(text_layout: ^Text_Layout, line: Line, x, y: f32) -> Vec2 {
	glyph_height := text_layout.ascent + text_layout.descent
	return {x, y + line.y + (text_layout.line_h - glyph_height) / 2}
}

@(private)
LONG_LINE :: 4096

// The part of a long left-to-right line inside the current clip, with a few ems of context on each
// side, so a huge pasted line costs the renderer what fits on screen rather than all of it.
@(private)
visible_span :: proc(
	ui: ^UI,
	text_layout: ^Text_Layout,
	line: Line,
	x: f32,
) -> (
	start, end: int,
	start_x: f32,
) {
	start, end, start_x = line.start, line.end, x
	if line.shape == nil || line.shape.rtl do return

	clip := Rect{0, 0, -1, -1}
	for command_idx := len(ui.commands) - 1; command_idx >= 0; command_idx -= 1 {
		if ui.commands[command_idx].kind == .Clip {
			clip = ui.commands[command_idx].rect
			break
		}
	}
	if clip.w < 0 do return

	clusters := line.shape.clusters[:]
	when DUI_ASSERTS {
		for i in 1 ..< len(clusters) {
			invariant(clusters[i - 1].x <= clusters[i].x, "dui: left-to-right clusters are not sorted by x")
		}
	}
	rel_start := line.start - line.para_start
	rel_end := line.end - line.para_start
	margin := 8 * text_layout.size
	left := clip.x - x + line.x0 - margin
	right := clip.x + clip.w - x + line.x0 + margin

	first_visible, _ := slice.binary_search_by(
		clusters,
		left,
		proc(cluster: Cluster, at: f32) -> slice.Ordering {
			return .Less if cluster.x + cluster.w <= at else .Greater
		},
	)
	past_visible, _ := slice.binary_search_by(
		clusters,
		right,
		proc(cluster: Cluster, at: f32) -> slice.Ordering {
			return .Less if cluster.x < at else .Greater
		},
	)
	// Past 2^24 em, f32 positions stop advancing and every cluster lands on the same x.
	most := int((right - left) / (0.05 * max(text_layout.size, 1))) + 64
	past_visible = min(past_visible, first_visible + most)

	lo := rel_start
	if first_visible < len(clusters) do lo = clamp(int(clusters[first_visible].offset), rel_start, rel_end)
	hi := rel_end
	if past_visible < len(clusters) do hi = clamp(int(clusters[past_visible].offset), lo, rel_end)

	start_x = x + cluster_x(line.shape, lo) - line.x0
	return line.para_start + lo, line.para_start + hi, start_x
}

// Every line, for draw_layout and draw_selection.
@(private)
ALL_ROWS :: [2]int{0, max(int)}

// The rows of text_layout, drawn at y, that show between top and bottom, and a few more, as glyphs
// reach past their line.
@(private)
rows_between :: proc(text_layout: ^Text_Layout, y, top, bottom: f32) -> [2]int {
	EXTRA :: 3
	line_h := max(1, text_layout.line_h)
	count := line_count(text_layout)
	first := clamp((top - y) / line_h - EXTRA, 0, f32(count))
	last := clamp((bottom - y) / line_h + EXTRA, 0, f32(count))
	return {int(first), max(int(first), int(last))}
}

draw_layout :: proc(
	ui: ^UI,
	text_layout: ^Text_Layout,
	x, y, w: f32,
	align: Align,
	color: Color,
	rows := ALL_ROWS,
) {
	lines := text_layout.lines
	if len(lines) == 1 {
		line := &lines[0]
		if line.end <= line.start do return
		if !is_bidi(line^) {
			lx: f32
			switch align {
			case .Start, .Stretch:
				lx = 0
			case .Center:
				lx = (w - line.width) / 2
			case .End:
				lx = w - line.width
			}
			line.x = lx
			origin := text_origin(text_layout, line^, x + lx, y)
			start, end := line.start, line.end
			if end - start > LONG_LINE do start, end, origin.x = visible_span(ui, text_layout, line^, origin.x)
			draw_text(
				ui,
				origin,
				text_layout.text[start:end],
				text_layout.font,
				text_layout.size,
				color,
				bounds = {line.width, text_layout.line_h},
			)
			return
		}
	}

	align_text(text_layout, w, align)
	for line_idx in rows[0] ..< min(rows[1], line_count(text_layout)) {
		line := line_at(text_layout, line_idx)
		if line.end <= line.start do continue

		origin := text_origin(text_layout, line, x + line.x, y)
		if !is_bidi(line) {
			start, end := line.start, line.end
			if end - start > LONG_LINE do start, end, origin.x = visible_span(ui, text_layout, line, origin.x)
			draw_text(
				ui,
				origin,
				text_layout.text[start:end],
				text_layout.font,
				text_layout.size,
				color,
				bounds = {line.width, text_layout.line_h},
			)
			continue
		}

		for run in line.runs {
			run_text := text_layout.text[run.start:run.end]
			draw_text(
				ui,
				{origin.x + run.x, origin.y},
				run_text,
				text_layout.font,
				text_layout.size,
				color,
				run.level & 1 == 1,
				bounds = {run.w, text_layout.line_h},
			)
		}
	}
}

draw_selection :: proc(
	ui: ^UI,
	text_layout: ^Text_Layout,
	x, y: f32,
	a, b: int,
	color: Color,
	radius: f32 = 0,
	pad: f32 = 0,
	rows := ALL_ROWS,
) {
	low := min(a, b)
	high := max(a, b)
	if low == high do return

	// High contrast shows every text selection in the system highlight, whatever the app's colours.
	color := color
	if ui.system.forced_colors do color = FORCED_HIGHLIGHT

	first := max(rows[0], line_of(text_layout, low) - 1)
	last := min(rows[1], line_of(text_layout, high) + 1)
	for line_idx in first ..< last {
		line := line_at(text_layout, line_idx)
		start := max(low, line.start)
		end := min(high, line.end)

		continues_below := high > line.end && line_idx + 1 < line_count(text_layout)
		if start > end || (start == end && !continues_below) {
			continue
		}

		if is_bidi(line) {
			for span in range_spans(text_layout, line_idx, start, end, ui.temp) {
				draw_rect(
					ui,
					{
						x + span[0] - pad,
						y + line.y,
						span[1] - span[0] + pad * 2,
						text_layout.line_h,
					},
					color,
					radius,
				)
			}
			if continues_below && !line.soft {
				mark := text_layout.size * 0.35
				mark_x := line.x + line.width
				if line.rtl do mark_x = line.x - mark

				draw_rect(ui, {x + mark_x, y + line.y, mark, text_layout.line_h}, color, radius)
			}
			continue
		}

		x0 := line_x(text_layout, line_idx, start)
		x1 := line_x(text_layout, line_idx, end)
		if continues_below && !line.soft {
			x1 += text_layout.size * 0.35
		}
		if x1 <= x0 do continue

		draw_rect(
			ui,
			{x + x0 - pad, y + line.y, x1 - x0 + pad * 2, text_layout.line_h},
			color,
			radius,
		)
	}
}

// The clip inside a transformed box until a box in it clips: the transform's frame starts unclipped,
// and the renderer keeps the clip from outside it.
@(private)
UNCLIPPED :: Rect{-1e7, -1e7, 2e7, 2e7}

@(private)
paint_node :: proc(ui: ^UI, node_idx: i32, clip: Rect, parent: Id) {
	node := &ui.nodes[node_idx]
	rect := node_rect(node)
	clip := clip
	bits := node.bits
	flags := node.flags
	if .Memo_Hit in bits {
		_ = memo_replay_paint(ui, node_idx, rect, clip, parent)
		return
	}
	// Recorded already by paint_unseen, from the node that holds it, or stopped where that did.
	in_unseen := node_idx > ui.paint_unseen[0] && node_idx < ui.paint_unseen[1]
	if in_unseen && node.end < ui.paint_unseen[1] {
		invariant(ui.current[node_idx].id == node.id, "dui: an unseen node was not recorded")
		return
	}
	if !in_unseen {
		seen := rect_intersect(rect, clip)
		if (seen.w <= 0 || seen.h <= 0) && paint_unseen(ui, node_idx, clip, parent) do return
	}
	is_memo_rec := .Memo_Record in bits
	memo_cmd_start := len(ui.commands) if is_memo_rec else 0
	memo_hit_start := len(ui.hits) if is_memo_rec else 0
	special := bits & SPECIAL_PAINT_BITS != {}

	around_radii := ui.paint_clip_radii
	around_clip := clip
	// From before the transform, so a hidden source takes its Transform_Begin with its Transform_End.
	is_drag_source := ui.drag.active && node.id == ui.drag.source
	if is_drag_source {
		ui.drag_command_start = len(ui.commands)
		ui.drag.painted = rect
	}
	transformed := false
	saved_world: Mat3
	saved_frame: i32
	// The web host draws no transforms yet, so input there mustn't follow them either.
	if ODIN_OS != .JS && .Has_Transform in bits {
		ex := &ui.node_extras[node.extra_idx]
		local, back := transform_matrix(ex.transform, rect)
		world := mat3_mul(ui.paint_world, local)
		inverse, ok := mat3_inverse(world)
		if back || !ok {
			invariant(node.end >= node_idx, "dui: node ends before it starts")
			invariant(int(node.end) < len(ui.nodes), "dui: node end is past the tree")
			for skip in node_idx ..= node.end {
				ui.current[skip] = {}
			}
			return
		}

		saved_world, saved_frame = ui.paint_world, ui.paint_frame
		append(
			&ui.frames,
			Hit_Frame{inverse = inverse, clip = screen_clip(ui, clip), world = world},
		)
		ui.paint_frame = i32(len(ui.frames) - 1)
		ui.paint_world = world
		append(
			&ui.commands,
			Command{kind = .Transform_Begin, mat = local, rect = paint_bounds(ui, node_idx)},
		)
		clip = UNCLIPPED
		ui.paint_clip_radii = {}
		transformed = true
	}

	// Faded once, by the outermost box disabled.
	parent_disabled := node.parent >= 0 && .Disabled in ui.nodes[node.parent].flags
	alpha_changed := .Disabled in flags && .Has_Disabled_Look not_in bits && !parent_disabled
	saved_alpha: f32
	if alpha_changed {
		saved_alpha = ui.paint_alpha
		ui.paint_alpha = ui_alpha(ui) * 0.5
	}
	grouped := .Has_Opacity in bits
	if grouped {
		gbounds := paint_bounds(ui, node_idx)
		gbounds = {gbounds.x - 4, gbounds.y - 4, gbounds.w + 8, gbounds.h + 8}
		if clip != UNCLIPPED {
			gbounds = rect_intersect(gbounds, clip)
		}
		if gbounds.w <= 0 || gbounds.h <= 0 {
			gbounds = {-1, -1, -1, -1}
		}
		append(
			&ui.commands,
			Command {
				kind = .Group_Begin,
				rect = gbounds,
				opacity = ui.node_extras[node.extra_idx].opacity,
			},
		)
	}

	visible_rect := rect_intersect(rect, clip)
	visible := visible_rect.w > 0 && visible_rect.h > 0
	// A look that moves the box still takes the pointer where the box rests, or the box would
	// leave a pointer at its edge, lose the look, come back, and so on.
	hit_rect := visible_rect
	hit_radius := node.radius
	if .Hit in flags && node.extra_idx >= 0 {
		extra := &ui.node_extras[node.extra_idx]
		if extra.look_shift != {} {
			rest := Rect{rect.x - extra.look_shift.x, rect.y - extra.look_shift.y, rect.w, rect.h}
			hit_rect = rect_intersect(rect_union(rect, rest), clip)
		}
		hit_radius -= extra.look_round
	}
	if .Hit in flags && hit_rect.w > 0 && hit_rect.h > 0 {
		append(
			&ui.hits,
			Hit {
				id = node.id,
				rect = hit_rect,
				flags = flags,
				radius = hit_radius,
				frame = ui.paint_frame,
			},
		)
	}

	parent_width := node.w
	if node.parent >= 0 {
		invariant(node.parent < node_idx, "dui: node parent is not earlier in the tree")
		parent_width = ui.nodes[node.parent].w
	}
	ui.current[node_idx] = Prev {
		id            = node.id,
		parent        = parent,
		scroller      = ui.paint_scroller,
		rect          = rect,
		clip          = clip,
		scroll_offset = ui.paint_scroll,
		parent_width  = parent_width,
		flags         = flags,
		frame         = ui.paint_frame,
		cursor        = node.cursor,
		snapped       = node.snapped,
	}
	if .Culled in flags {
		remember_culled_run(ui, node, rect, clip, parent_width)
	}

	if visible || .Layer in flags {
		if !special {
			if node.fill.a != 0 || (node.border.a != 0 && node.border_width > 0) {
				draw_rect(ui, rect, node.fill, node.radius, node.border, node.border_width)
			}
		} else {
			ex := node_extra(ui, node)
			if .Has_Shadow in bits {
				draw_shadow(ui, rect, node.radius, ex.shadow)
			}

			gradient: ^Gradient
			if .Has_Gradient in bits do gradient = &ex.gradient
			fill := node.fill
			if ui.see_through && .Has_Material in bits {
				fill = {}
			}

			if .Has_Image in bits {
				draw_rect(ui, rect, fill, node.radius, gradient = gradient)
				draw_image(ui, rect, ex.image, ex.fit, node.radius)
				if .Border_Above not_in bits {
					paint_border(ui, node, rect)
				}
			} else if .Border_Above in bits {
				draw_rect(ui, rect, fill, node.radius, gradient = gradient)
			} else {
				border_sides: Pad
				border_style := Border_Style.Solid
				if .Has_Border_Sides in bits {
					border_sides = ex.border_sides
					border_style = ex.border_style
				}
				draw_rect(
					ui,
					rect,
					fill,
					node.radius,
					node.border,
					node.border_width,
					border_sides,
					border_style,
					gradient,
				)
			}
			if .Has_Svg in bits {
				padding := node.pad
				content := Rect {
					rect.x + padding.left,
					rect.y + padding.top,
					rect.w - padding.left - padding.right,
					rect.h - padding.top - padding.bottom,
				}
				draw_svg(ui, content, ex.svg, ex.style.color)
			}
			if .Has_Tint in bits {
				draw_rect(ui, rect, ex.tint, node.radius)
			}
		}

		if node.kind == .Text && node.text_idx >= 0 {
			nt := &ui.node_texts[node.text_idx]
			content_x := node.x + node.pad.left
			content_y := node.y + node.pad.top
			content_w := node.w - node.pad.left - node.pad.right

			if nt.layout != nil {
				if .Selectable in bits || nt.sel_hi > nt.sel_lo {
					align_text(nt.layout, content_w, node.text_align)
					if .Selectable in bits {
						paint_text_selection(ui, node, content_x, content_y)
					}
					if nt.sel_hi > nt.sel_lo {
						draw_selection(
							ui,
							nt.layout,
							content_x,
							content_y,
							int(nt.sel_lo),
							int(nt.sel_hi),
							ui.styles.selection,
						)
					}
				}
				draw_layout(
					ui,
					nt.layout,
					content_x,
					content_y,
					content_w,
					node.text_align,
					nt.style.color,
				)
			}

			if nt.rich != nil {
				if nt.sel_hi > nt.sel_lo {
					draw_rich_selection(
						ui,
						nt.rich,
						content_x,
						content_y,
						content_w,
						node.text_align,
						nt.sel_lo,
						nt.sel_hi,
						ui.styles.selection,
					)
				}
				draw_rich(ui, nt.rich, content_x, content_y, content_w, node.text_align, clip)
			}
		}

		if .Has_Draw in bits {
			ui.paint_clip = clip
			ui.node_extras[node.extra_idx].draw(ui, node)
		}
	}

	clipped := .Clip in flags
	if node.first >= 0 {
		child_clip := clip
		clip_radii := ui.paint_clip_radii
		if clipped {
			child_clip, ui.paint_clip_radii = node_clip(ui, node, clip)
			set_clip(ui, child_clip, true, ui.paint_clip_radii)
		}

		scroll_changed := .Scroll_Y in flags
		saved_scroller: Id
		saved_scroll: Vec2
		if scroll_changed {
			saved_scroller = ui.paint_scroller
			saved_scroll = ui.paint_scroll
			ui.paint_scroller = node.id
			if node.extra_idx >= 0 {
				ui.paint_scroll = ui.node_extras[node.extra_idx].scroll
			} else {
				ui.paint_scroll = {}
			}
		}

		// Sticky children paint over the siblings that scroll under them.
		stuck := false
		for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
			child := &ui.nodes[child_idx]
			if .Layer in child.flags do continue

			if child.position == .Sticky {
				stuck = true
				continue
			}

			paint_node(ui, child_idx, child_clip, node.id)
		}
		if stuck {
			for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
				child := &ui.nodes[child_idx]
				if .Layer not_in child.flags && child.position == .Sticky {
					paint_node(ui, child_idx, child_clip, node.id)
				}
			}
		}
		if scroll_changed {
			ui.paint_scroller = saved_scroller
			ui.paint_scroll = saved_scroll
		}
		if clipped {
			ui.paint_clip_radii = clip_radii
			restore_clip(ui, clip)
		}
	}

	if .Border_Above in bits && (visible || .Layer in flags) {
		paint_border(ui, &ui.nodes[node_idx], rect)
	}

	if node.id == ui.focus &&
	   ui.focus_visible &&
	   ui.window_focused &&
	   .Focusable in flags &&
	   .Has_Focus_Look not_in bits {
		draws_own_focus := .Text_Input in flags || .Selectable in flags
		if !draws_own_focus {
			ring := ui.styles.focus_ring
			ring_rect := Rect {
				rect.x - ring.offset,
				rect.y - ring.offset,
				rect.w + ring.offset * 2,
				rect.h + ring.offset * 2,
			}
			draw_rect(ui, ring_rect, {}, node.radius + ring.offset, ring.color, ring.width)
		}
	}

	if grouped {
		append(&ui.commands, Command{kind = .Group_End})
	}
	if transformed {
		append(&ui.commands, Command{kind = .Transform_End})
		ui.paint_world, ui.paint_frame = saved_world, saved_frame
	}
	if is_drag_source {
		ui.drag_command_end = len(ui.commands)
		invariant(ui.drag_command_start >= 0, "dui: drag command start was not set")
		invariant(ui.drag_command_end >= ui.drag_command_start, "dui: drag command span is not ordered")
		when DUI_ASSERTS {
			drag_span := ui.commands[ui.drag_command_start:ui.drag_command_end]
			invariant(commands_nest(drag_span, ui.temp), "dui: drag preview splits a group or transform")
		}
		if ui.drag.hide {
			ui.drag_saved = make(
				[dynamic]Command,
				0,
				ui.drag_command_end - ui.drag_command_start,
				ui.temp,
			)
			append(&ui.drag_saved, ..ui.commands[ui.drag_command_start:ui.drag_command_end])
			resize(&ui.commands, ui.drag_command_start)
			ui.paint_clip_radii = around_radii
			restore_clip(ui, around_clip)
		}
	}
	if alpha_changed {
		ui.paint_alpha = saved_alpha
	}
	if is_memo_rec {
		invariant(memo_cmd_start <= len(ui.commands), "dui: memo command span is out of range")
		invariant(memo_hit_start <= len(ui.hits), "dui: memo hit span is out of range")
		memo_record_paint(ui, node_idx, rect, clip, memo_cmd_start, memo_hit_start)
	}
	ui.paint_clip_radii = around_radii
}

@(private)
UNSEEN_STOP_BITS :: Node_Bits{.Memo_Hit, .Memo_Record, .Has_Transform, .Has_Opacity}
@(private)
UNSEEN_STOP_FLAGS :: Node_Flags{.Layer, .Clip, .Scroll_Y, .Culled}

// A part out of the clip that paints nothing anywhere only records where each node is, in one
// pass over the nodes. false: something in it is seen or paints, so it is painted node by node.
@(private)
paint_unseen :: proc(ui: ^UI, node_idx: i32, clip: Rect, parent: Id) -> bool {
	if ui.drag.active || ui.check_skips do return false

	end := ui.nodes[node_idx].end
	invariant(end >= node_idx && int(end) < len(ui.nodes), "dui: node end is outside the tree")
	old := ui.previous[:]
	same_ids := int(end) < len(old)
	for at in node_idx ..= end {
		node := &ui.nodes[at]
		stops := node.bits & UNSEEN_STOP_BITS != {} || node.flags & UNSEEN_STOP_FLAGS != {}
		// Where it rests, it may be seen.
		looked := node.extra_idx >= 0 && ui.node_extras[node.extra_idx].look_shift != {}
		if stops || looked || node.position == .Sticky || node.id == ui.focus {
			ui.paint_unseen = {node_idx, at}
			return false
		}
		rect := node_rect(node)
		seen := rect_intersect(rect, clip)
		if seen.w > 0 && seen.h > 0 {
			ui.paint_unseen = {node_idx, at}
			return false
		}

		parent_id := parent
		parent_width := node.w
		if node.parent >= 0 {
			parent_node := &ui.nodes[node.parent]
			parent_width = parent_node.w
			if at != node_idx do parent_id = parent_node.id
		}
		ui.current[at] = Prev {
			id            = node.id,
			parent        = parent_id,
			scroller      = ui.paint_scroller,
			rect          = rect,
			clip          = clip,
			scroll_offset = ui.paint_scroll,
			parent_width  = parent_width,
			flags         = node.flags,
			frame         = ui.paint_frame,
			cursor        = node.cursor,
			snapped       = node.snapped,
		}
		if same_ids {
			same_ids = old[at].id == node.id && .Culled not_in old[at].flags
		}
	}
	if same_ids do append(&ui.prev_same, [2]int{int(node_idx), int(end) + 1})
	return true
}

// clip, in the current transform's frame, as upright bounds on screen within the frames around it.
@(private)
screen_clip :: proc(ui: ^UI, clip: Rect) -> Rect {
	if ui.paint_frame == 0 do return clip
	invariant(ui.frames[ui.paint_frame].world == ui.paint_world, "dui: paint world differs from its frame")

	outer := ui.frames[ui.paint_frame].clip
	if clip == UNCLIPPED do return outer

	bounds, ok := mat3_bounds(ui.paint_world, clip)
	if !ok do return outer

	return rect_intersect(outer, bounds)
}

// What a box and the boxes in it may paint over, before its own transform: shadows, focus rings
// and transformed children included.
@(private)
paint_bounds :: proc(ui: ^UI, node_idx: i32) -> Rect {
	node := &ui.nodes[node_idx]
	bounds := node_rect(node)
	if .Has_Shadow in node.bits {
		shadow := ui.node_extras[node.extra_idx].shadow
		reach := 1.5 * shadow.blur + max(shadow.spread, 0) + 1
		cast_by := Rect {
			bounds.x + shadow.offset.x - reach,
			bounds.y + shadow.offset.y - reach,
			bounds.w + reach * 2,
			bounds.h + reach * 2,
		}
		bounds = rect_union(bounds, cast_by)
	}
	ring := ui.styles.focus_ring.offset + ui.styles.focus_ring.width
	bounds = {bounds.x - ring, bounds.y - ring, bounds.w + ring * 2, bounds.h + ring * 2}
	if .Clip in node.flags do return bounds

	for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
		child := &ui.nodes[child_idx]
		if .Layer in child.flags do continue

		inside := paint_bounds(ui, child_idx)
		if .Has_Transform in child.bits {
			local, _ := transform_matrix(
				ui.node_extras[child.extra_idx].transform,
				node_rect(child),
			)
			if moved, ok := mat3_bounds(local, inside); ok do inside = moved
		}
		bounds = rect_union(bounds, inside)
	}
	return bounds
}

@(private)
paint_border :: proc(ui: ^UI, node: ^Node, rect: Rect) {
	border_sides: Pad
	border_style := Border_Style.Solid
	if .Has_Border_Sides in node.bits {
		ex := &ui.node_extras[node.extra_idx]
		border_sides = ex.border_sides
		border_style = ex.border_style
	}
	draw_rect(
		ui,
		rect,
		{},
		node.radius,
		node.border,
		node.border_width,
		border_sides,
		border_style,
	)
}

@(private)
layer_parent :: proc(ui: ^UI, node_idx: i32) -> Id {
	parent_idx := ui.nodes[node_idx].parent
	if parent_idx < 0 do return 0

	return ui.nodes[parent_idx].id
}

@(private)
remember_culled_run :: proc(ui: ^UI, node: ^Node, rect: Rect, clip: Rect, parent_width: f32) {
	invariant(node.extra_idx >= 0, "dui: culled node has no extras")
	ex := &ui.node_extras[node.extra_idx]
	invariant(ex.cull_count > 0, "dui: culled node has an empty run")
	invariant(int(ex.cull_first + ex.cull_count) <= len(ui.cull_items), "dui: culled run is past the cull items")
	run := ui.cull_items[ex.cull_first:][:ex.cull_count]
	parent_resized := cull_resized(ui, parent_width, ex.cull_width)
	if parent_resized {
		for item in run {
			rem_delete_idx(ui, item.rem_idx, item.id)
		}
		return
	}

	run_moved := abs(rect.y - run[0].rect.y) > 0.5 || abs(rect.x - run[0].rect.x) > 0.5
	if !run_moved do return

	gap: f32 = 0
	align := Align.Start
	if node.parent >= 0 {
		gap = ui.nodes[node.parent].gap
		align = ui.nodes[node.parent].align
	}

	grp := Remembered_Group {
		clip          = clip,
		scroll_offset = ui.paint_scroll,
		scroller      = ui.paint_scroller,
		parent_width  = parent_width,
	}
	gidx := rem_group_add(ui, grp)

	item_y := rect.y
	for item in run {
		item_rect := run_item_rect(
			ex.grid_run > 0,
			rect,
			run[0],
			item,
			&item_y,
			gap,
			align,
			ui.rtl,
		)
		if item.rem_idx >= 0 &&
		   int(item.rem_idx) < len(ui.rem_items) &&
		   ui.rem_items[item.rem_idx].id == item.id {
			ui.rem_items[item.rem_idx].rect = item_rect
			ui.rem_items[item.rem_idx].group = gidx
		} else {
			_ = rem_put(ui, item.id, item_rect, grp)
		}
	}
}

REMEMBERED_LIMIT :: 1 << 21

paint_all :: proc(ui: ^UI) {
	zone(.Paint)

	clear(&ui.commands)
	clear(&ui.hits)
	non_zero_resize(&ui.current, len(ui.nodes))

	ui.paint_alpha = 1
	clear(&ui.frames)
	append(&ui.frames, Hit_Frame{inverse = MAT3_IDENTITY, clip = UNCLIPPED, world = MAT3_IDENTITY})
	ui.paint_frame = 0
	ui.paint_world = MAT3_IDENTITY
	ui.paint_scroller = 0
	ui.paint_scroll = {}
	ui.paint_clip_radii = {}
	ui.paint_unseen = {}
	clear(&ui.draw_clips)
	rem_compact(ui)
	ui.full_clip = {0, 0, ui.size.x, ui.size.y}
	ui.drag_command_start = -1
	ui.drag_command_end = -1
	ui.drag_saved = nil
	if len(ui.nodes) == 0 do return

	paint_backdrop(ui)
	paint_node(ui, 0, ui.full_clip, 0)

	sorted_layers := make([dynamic]Layer, 0, len(ui.layers), ui.temp)
	for layer in ui.layers {
		append(&sorted_layers, layer)
	}

	for a in 1 ..< len(sorted_layers) {
		for b := a; b > 0 && sorted_layers[b].order < sorted_layers[b - 1].order; b -= 1 {
			sorted_layers[b], sorted_layers[b - 1] = sorted_layers[b - 1], sorted_layers[b]
		}
	}

	for layer in sorted_layers {
		paint_node(ui, layer.node, ui.full_clip, layer_parent(ui, layer.node))
		// Culling goes by where a box is, so the boxes a layer is in stay built wherever they are.
		for at := ui.nodes[layer.node].parent; at > 0; at = ui.nodes[at].parent {
			ui.current[at].flags += {.Holds_Layer}
		}
	}

	paint_drag_preview(ui)
	invariant(ui.paint_frame == 0, "dui: paint frame was not restored")
	invariant(ui.paint_world == MAT3_IDENTITY, "dui: paint world was not restored")
	invariant(ui.paint_alpha == 1, "dui: paint alpha was not restored")
	invariant(ui.paint_scroller == 0, "dui: paint scroller was not restored")
	invariant(ui.paint_scroll == {}, "dui: paint scroll was not restored")
	invariant(ui.paint_clip_radii == {}, "dui: paint clip radii were not restored")
	invariant(len(ui.draw_clips) == 0, "dui: draw clips left open")

	when DUI_ASSERTS {
		nested := commands_nest(ui.commands[:], ui.temp)
		invariant(nested, "dui: a group or transform ends one it didn't begin")
	}
}

// Whether each Group_End and Transform_End closes the begin of its own kind opened last, and
// nothing is left open.
@(private)
commands_nest :: proc(commands: []Command, allocator: mem.Allocator) -> bool {
	open := make([dynamic]Command_Kind, 0, 8, allocator)
	for command in commands {
		#partial switch command.kind {
		case .Group_Begin, .Transform_Begin:
			append(&open, command.kind)
		case .Group_End:
			if len(open) == 0 || pop(&open) != .Group_Begin do return false
		case .Transform_End:
			if len(open) == 0 || pop(&open) != .Transform_Begin do return false
		}
	}
	return len(open) == 0
}

// Over a see-through window, paints the window background everywhere but the material boxes,
// which then show the system material behind the window.
@(private)
paint_backdrop :: proc(ui: ^UI) {
	ui.see_through = false
	if !ui.vibrancy || ui.system.reduce_transparency || ui.system.forced_colors {
		return
	}

	open := make([dynamic]Rect, 0, 8, ui.temp)
	append(&open, ui.full_clip)
	for &node in ui.nodes {
		if .Has_Material not_in node.bits || .Culled in node.flags || .Layer in node.flags {
			continue
		}

		cut := rect_intersect(node_rect(&node), ui.full_clip)
		if cut.w <= 0 || cut.h <= 0 {
			continue
		}

		ui.see_through = true
		pieces := make([dynamic]Rect, 0, len(open) * 4, ui.temp)
		for piece in open {
			hit := rect_intersect(piece, cut)
			if hit.w <= 0 || hit.h <= 0 {
				append(&pieces, piece)
				continue
			}

			right := piece.x + piece.w
			bottom := piece.y + piece.h
			append(&pieces, Rect{piece.x, piece.y, piece.w, hit.y - piece.y})
			append(&pieces, Rect{piece.x, hit.y + hit.h, piece.w, bottom - hit.y - hit.h})
			append(&pieces, Rect{piece.x, hit.y, hit.x - piece.x, hit.h})
			append(&pieces, Rect{hit.x + hit.w, hit.y, right - hit.x - hit.w, hit.h})
		}
		open = pieces
	}
	if !ui.see_through do return

	for piece in open {
		if piece.w > 0 && piece.h > 0 {
			draw_rect(ui, piece, ui.styles.background, 0)
		}
	}
}

@(private)
hash_svg :: #force_inline proc(hash: u64, command: ^Command) -> u64 {
	xy := u64(transmute(u32)command.rect.x) | (u64(transmute(u32)command.rect.y) << 32)
	wh := u64(transmute(u32)command.rect.w) | (u64(transmute(u32)command.rect.h) << 32)
	co := u64(transmute(u32)command.color) | (u64(transmute(u32)command.opacity) << 32)
	h := mix(hash ~ 0x909, xy)
	return mix(h ~ wh, co ~ hash_string(command.text))
}

@(private)
hash_commands :: proc(ui: ^UI) -> u64 {
	zone(.Hash)

	hash: u64 = 1469598103934665603
	for &command in ui.commands {
		kind := command.kind
		#partial switch kind {
		case .Rect:
			xy := u64(transmute(u32)command.rect.x) | (u64(transmute(u32)command.rect.y) << 32)
			wh := u64(transmute(u32)command.rect.w) | (u64(transmute(u32)command.rect.h) << 32)
			cb := u64(transmute(u32)command.color) | (u64(transmute(u32)command.border) << 32)
			rb :=
				u64(transmute(u32)command.radius) | (u64(transmute(u32)command.border_width) << 32)
			hash = mix(hash ~ 0x101, xy)
			hash = mix(hash ~ wh, cb)
			hash = mix(hash, rb)
			if command.border_style != .Solid || command.border_sides != {} {
				s1 :=
					u64(transmute(u32)command.border_sides.left) |
					(u64(transmute(u32)command.border_sides.top) << 32)
				s2 :=
					u64(transmute(u32)command.border_sides.right) |
					(u64(transmute(u32)command.border_sides.bottom) << 32)
				hash = mix(hash ~ u64(command.border_style), s1)
				hash = mix(hash, s2)
			}
			if command.gradient != nil {
				g := command.gradient
				hash = mix(hash, u64(transmute(u32)g.angle) | (u64(g.count) << 32))
				for stop in g.stops[:g.count] {
					hash = mix(
						hash,
						u64(transmute(u32)stop.pos) | (u64(transmute(u32)stop.color) << 32),
					)
				}
			}
		case .Text:
			xy := u64(transmute(u32)command.rect.x) | (u64(transmute(u32)command.rect.y) << 32)
			cs := u64(transmute(u32)command.color) | (u64(transmute(u32)command.size) << 32)
			fr := u64(command.font) | (u64(command.rtl) << 32)
			hash = mix(hash ~ 0x202, xy)
			hash = mix(hash ~ cs, fr ~ hash_string(command.text))
		case .Clip:
			xy := u64(transmute(u32)command.rect.x) | (u64(transmute(u32)command.rect.y) << 32)
			wh := u64(transmute(u32)command.rect.w) | (u64(transmute(u32)command.rect.h) << 32)
			hash = mix(hash ~ 0x303, xy)
			hash = mix(hash, wh)
			if command.clip_radii != {} {
				radii := command.clip_radii
				top := u64(transmute(u32)radii[0]) | (u64(transmute(u32)radii[1]) << 32)
				bottom := u64(transmute(u32)radii[2]) | (u64(transmute(u32)radii[3]) << 32)
				hash = mix(hash ~ top, bottom)
			}
		case .Line:
			aa := u64(transmute(u32)command.a.x) | (u64(transmute(u32)command.a.y) << 32)
			bb := u64(transmute(u32)command.b.x) | (u64(transmute(u32)command.b.y) << 32)
			wc := u64(transmute(u32)command.width) | (u64(transmute(u32)command.color) << 32)
			hash = mix(hash ~ 0x404, aa)
			hash = mix(hash ~ bb, wc)
		case .Shadow:
			xy := u64(transmute(u32)command.rect.x) | (u64(transmute(u32)command.rect.y) << 32)
			wh := u64(transmute(u32)command.rect.w) | (u64(transmute(u32)command.rect.h) << 32)
			uv1 := u64(transmute(u32)command.uv.x) | (u64(transmute(u32)command.uv.y) << 32)
			uv2 := u64(transmute(u32)command.uv.w) | (u64(transmute(u32)command.uv.h) << 32)
			rw := u64(transmute(u32)command.radius) | (u64(transmute(u32)command.width) << 32)
			hash = mix(hash ~ 0x505, xy)
			hash = mix(hash ~ wh, uv1)
			hash = mix(hash ~ uv2, rw ~ u64(transmute(u32)command.color))
		case .Group_Begin:
			hash = mix(hash ~ 0x606, u64(transmute(u32)command.opacity))
		case .Group_End, .Transform_End:
			hash = mix(hash, u64(kind) + 0x707)
		case .Image:
			xy := u64(transmute(u32)command.rect.x) | (u64(transmute(u32)command.rect.y) << 32)
			wh := u64(transmute(u32)command.rect.w) | (u64(transmute(u32)command.rect.h) << 32)
			uv1 := u64(transmute(u32)command.uv.x) | (u64(transmute(u32)command.uv.y) << 32)
			uv2 := u64(transmute(u32)command.uv.w) | (u64(transmute(u32)command.uv.h) << 32)
			ro := u64(transmute(u32)command.radius) | (u64(transmute(u32)command.opacity) << 32)
			hash = mix(hash ~ 0x808, xy)
			hash = mix(hash ~ wh, uv1)
			hash = mix(hash ~ uv2, ro ~ u64(transmute(u32)command.color))
			hash = mix(hash, hash_string(command.image))
		case .Svg:
			hash = hash_svg(hash, &command)
		case .Host:
			xy := u64(transmute(u32)command.rect.x) | (u64(transmute(u32)command.rect.y) << 32)
			wh := u64(transmute(u32)command.rect.w) | (u64(transmute(u32)command.rect.h) << 32)
			hash = mix(hash ~ 0xa0a, xy)
			hash = mix(hash ~ wh, u64(uintptr(command.user)))
		case .Gpu:
			xy := u64(transmute(u32)command.rect.x) | (u64(transmute(u32)command.rect.y) << 32)
			wh := u64(transmute(u32)command.rect.w) | (u64(transmute(u32)command.rect.h) << 32)
			hash = mix(hash ~ 0xb0b, xy)
			hash = mix(hash ~ wh, u64(uintptr(command.user)))
			hash = mix(hash, u64(uintptr(command.callback)) ~ u64(command.id))
		case .Transform_Begin:
			xy := u64(transmute(u32)command.rect.x) | (u64(transmute(u32)command.rect.y) << 32)
			wh := u64(transmute(u32)command.rect.w) | (u64(transmute(u32)command.rect.h) << 32)
			hash = mix(hash ~ 0xc0c, xy)
			hash = mix(hash, wh)
			for value in command.mat {
				hash = mix(hash, u64(transmute(u32)value))
			}
		}
	}
	return hash
}
