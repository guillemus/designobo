package renderer

import "base:runtime"
import "core:math"
import "core:strings"

plain_frames: map[string]bool

set_plain :: proc(keys: []string) {
	same := len(keys) == len(plain_frames)
	if same {
		for key in keys {
			if key not_in plain_frames {
				same = false
				break
			}
		}
	}

	if same {
		return
	}

	for key in plain_frames {
		delete(key, runtime.default_allocator())
	}
	clear(&plain_frames)
	if plain_frames == nil {
		plain_frames = make(map[string]bool, runtime.default_allocator())
	}

	for key in keys {
		plain_frames[strings.clone(key, runtime.default_allocator())] = true
	}

	scene_changed()
}

frame_plain :: proc(frame: ^Frame) -> bool {
	return len(plain_frames) > 0 && len(frame.nodes) > 0 && frame_id(frame) in plain_frames
}

Arrow_Draw :: struct {
	points:     [][2]f64,
	color:      Color,
	dashed:     bool,
	head_start: bool,
	head_end:   bool,
	dot_end:    bool,
}

ARROW_PX :: 1.5
ARROW_HEAD_PX :: 9.0
ARROW_HEAD_HALF_PX :: 4.5
ARROW_HEAD_PULL :: 0.8
ARROW_DOT_RADIUS_PX :: 3.5
ARROW_DASH_PX :: 6.0
ARROW_GAP_PX :: 4.0
ARROW_LABEL_PX :: 12.0
ARROW_LABEL_H :: 18.0
ARROW_LABEL_PAD_PX :: 6.0

draw_arrow :: proc(arrow: Arrow_Draw) {
	if len(arrow.points) < 2 {
		return
	}

	pixel_ratio := state.pixel_ratio
	line_width := max(ARROW_PX * pixel_ratio, 1)

	device_points := make([][2]f32, len(arrow.points), context.temp_allocator)
	for point, i in arrow.points {
		device_points[i] = {device_x(point.x), device_y(point.y)}
	}

	head := ARROW_HEAD_PX * pixel_ratio
	last := len(device_points) - 1
	if arrow.head_end {
		device_points[last] = pull_back(
			device_points[last - 1],
			device_points[last],
			head * ARROW_HEAD_PULL,
		)
	}
	if arrow.head_start {
		device_points[0] = pull_back(device_points[1], device_points[0], head * ARROW_HEAD_PULL)
	}

	carry: f32
	for i in 0 ..< len(device_points) - 1 {
		carry = arrow_segment(
			device_points[i],
			device_points[i + 1],
			line_width,
			arrow.color,
			arrow.dashed,
			carry,
		)
	}

	first_point := arrow.points[0]
	second_point := arrow.points[1]
	last_point := arrow.points[len(arrow.points) - 1]
	before_last_point := arrow.points[len(arrow.points) - 2]
	if arrow.head_end {
		arrow_head(before_last_point, last_point, arrow.color)
	}
	if arrow.head_start {
		arrow_head(second_point, first_point, arrow.color)
	}
	if arrow.dot_end {
		arrow_dot(last_point, arrow.color)
	}
}

@(private = "file")
arrow_dot :: proc(at: [2]f64, color: Color) {
	center := [2]f32{device_x(at.x), device_y(at.y)}
	radius := ARROW_DOT_RADIUS_PX * state.pixel_ratio
	dot_rect := Rect{center.x - radius, center.y - radius, 2 * radius, 2 * radius}
	fill_rect(dot_rect, color, radius)
}

@(private = "file")
pull_back :: proc(from, to: [2]f32, by: f32) -> [2]f32 {
	dx := to.x - from.x
	dy := to.y - from.y
	distance := math.sqrt(dx * dx + dy * dy)
	if distance <= by {
		return from
	}

	return {to.x - dx / distance * by, to.y - dy / distance * by}
}

@(private = "file")
arrow_segment :: proc(a, b: [2]f32, w: f32, color: Color, dashed: bool, carry: f32) -> f32 {
	horizontal := abs(b.y - a.y) < abs(b.x - a.x)
	segment_length := abs(b.y - a.y)
	if horizontal {
		segment_length = abs(b.x - a.x)
	}

	if !dashed {
		piece(a, b, horizontal, 0, segment_length, w, color)
		return 0
	}

	dash := ARROW_DASH_PX * state.pixel_ratio
	gap := ARROW_GAP_PX * state.pixel_ratio
	period := dash + gap
	for t := -carry; t < segment_length; t += period {
		dash_start := max(t, 0)
		dash_end := min(t + dash, segment_length)
		if dash_end > dash_start {
			piece(a, b, horizontal, dash_start, dash_end, w, color)
		}
	}

	return math.mod(carry + segment_length, period)
}

@(private = "file")
piece :: proc(a, b: [2]f32, horizontal: bool, start, end, w: f32, color: Color) {
	if horizontal {
		dir: f32 = -1
		if b.x >= a.x {
			dir = 1
		}

		x0 := a.x + dir * start
		x1 := a.x + dir * end
		piece_rect := Rect{min(x0, x1) - w * 0.5, a.y - w * 0.5, abs(x1 - x0) + w, w}
		fill_gapped(piece_rect, true, color)
	} else {
		dir: f32 = -1
		if b.y >= a.y {
			dir = 1
		}

		y0 := a.y + dir * start
		y1 := a.y + dir * end
		piece_rect := Rect{a.x - w * 0.5, min(y0, y1) - w * 0.5, w, abs(y1 - y0) + w}
		fill_gapped(piece_rect, false, color)
	}
}

label_gaps: [dynamic]Rect

arrow_gaps_begin :: proc() {
	if label_gaps == nil {
		label_gaps = make([dynamic]Rect, runtime.default_allocator())
	}
	clear(&label_gaps)

	pixel_ratio := state.pixel_ratio
	pad := 6 * pixel_ratio
	screen_w := state.css_w * pixel_ratio
	screen_h := state.css_h * pixel_ratio
	for _, frame_idx in state.frames {
		band := label_box(frame_idx) or_continue

		x0 := device_x(band.x0) - pad
		x1 := device_x(band.x1) + pad
		bottom := device_y(band.y1) - 6 * pixel_ratio
		top := bottom - (LABEL_PX + 6) * pixel_ratio
		off_screen := x1 < 0 || x0 > screen_w || bottom < 0 || top > screen_h
		if off_screen {
			continue
		}

		if !label_clear(frame_idx, band) {
			continue
		}

		append(&label_gaps, Rect{x0, top, x1 - x0, bottom - top})
	}
}

fill_gapped :: proc(rect: Rect, horizontal: bool, color: Color, first_gap := 0) {
	for gap_idx in first_gap ..< len(label_gaps) {
		gap := label_gaps[gap_idx]
		apart_x := gap.x >= rect.x + rect.w || rect.x >= gap.x + gap.w
		apart_y := gap.y >= rect.y + rect.h || rect.y >= gap.y + gap.h
		if apart_x || apart_y {
			continue
		}

		next_gap := gap_idx + 1
		if horizontal {
			if gap.x > rect.x {
				fill_gapped({rect.x, rect.y, gap.x - rect.x, rect.h}, true, color, next_gap)
			}
			if gap_right := gap.x + gap.w; gap_right < rect.x + rect.w {
				fill_gapped(
					{gap_right, rect.y, rect.x + rect.w - gap_right, rect.h},
					true,
					color,
					next_gap,
				)
			}
		} else {
			if gap.y > rect.y {
				fill_gapped({rect.x, rect.y, rect.w, gap.y - rect.y}, false, color, next_gap)
			}
			if gap_bottom := gap.y + gap.h; gap_bottom < rect.y + rect.h {
				fill_gapped(
					{rect.x, gap_bottom, rect.w, rect.y + rect.h - gap_bottom},
					false,
					color,
					next_gap,
				)
			}
		}

		return
	}

	fill_rect(rect, color)
}

@(private = "file")
arrow_head :: proc(from, to: [2]f64, color: Color) {
	pixel_ratio := state.pixel_ratio
	tip := [2]f32{device_x(to.x), device_y(to.y)}
	dx := f32(to.x - from.x)
	dy := f32(to.y - from.y)
	head_length := ARROW_HEAD_PX * pixel_ratio
	half := ARROW_HEAD_HALF_PX * pixel_ratio
	step := max(pixel_ratio * 0.5, 0.5)

	if abs(dx) >= abs(dy) {
		dir: f32 = -1
		if dx >= 0 {
			dir = 1
		}

		for t: f32 = 0; t < head_length; t += step {
			half_width := half * t / head_length
			x := tip.x - dir * t
			fill_rect({x - step * 0.5, tip.y - half_width, step + 0.5, 2 * half_width}, color)
		}
	} else {
		dir: f32 = -1
		if dy >= 0 {
			dir = 1
		}

		for t: f32 = 0; t < head_length; t += step {
			half_width := half * t / head_length
			y := tip.y - dir * t
			fill_rect({tip.x - half_width, y - step * 0.5, 2 * half_width, step + 0.5}, color)
		}
	}
}

@(private = "file")
ARROW_LABEL_WRAP :: 20
ARROW_LABEL_LINE :: 16.0

label_lines :: proc(text: string) -> []string {
	lines := make([dynamic]string, context.temp_allocator)
	line := ""
	for word in strings.fields(text, context.temp_allocator) {
		if line != "" && len(line) + 1 + len(word) > ARROW_LABEL_WRAP {
			append(&lines, line)
			line = ""
		}

		if line == "" {
			line = word
		} else {
			line = strings.concatenate({line, " ", word}, context.temp_allocator)
		}
	}

	if line != "" {
		append(&lines, line)
	}

	return lines[:]
}

arrow_label_rect :: proc(text: string, cx, cy: f32) -> Rect {
	pixel_ratio := state.pixel_ratio
	px := ARROW_LABEL_PX * pixel_ratio
	text_width: f32
	for line in label_lines(text) {
		text_width = max(text_width, ui_text_width(line, px))
	}

	line_step := f32(ARROW_LABEL_LINE) * pixel_ratio
	label_h := ARROW_LABEL_H * pixel_ratio + line_step * f32(len(label_lines(text)) - 1)
	pad := ARROW_LABEL_PAD_PX * pixel_ratio
	return {cx - text_width * 0.5 - pad, cy - label_h * 0.5, text_width + 2 * pad, label_h}
}

arrow_label_gap :: proc(text: string, cx, cy: f32) {
	if !font_drawable(state.ui_font) {
		return
	}

	append(&label_gaps, arrow_label_rect(text, cx, cy))
}

arrow_label :: proc(text: string, cx, cy: f32, color: Color) {
	if !font_drawable(state.ui_font) {
		return
	}

	pixel_ratio := state.pixel_ratio
	px := ARROW_LABEL_PX * pixel_ratio
	line_step := f32(ARROW_LABEL_LINE) * pixel_ratio
	label_rect := arrow_label_rect(text, cx, cy)
	clip_frame := Clip_Frame {
		clip    = NO_CLIP,
		opacity = 1,
	}

	for line, i in label_lines(text) {
		line_width := ui_text_width(line, px)
		x := math.round(cx - line_width * 0.5)
		first_baseline := label_rect.y + ARROW_LABEL_H * pixel_ratio * 0.5 + px * 0.36
		baseline := math.round(first_baseline + line_step * f32(i))
		shaped_line := shape_plain(state.ui_font, line)
		for glyph in shaped_glyphs(shaped_line) {
			if .Hidden not_in glyph.flags && .Space not_in glyph.flags {
				glyph_x := x + glyph.offset_x * px
				glyph_y := baseline - glyph.offset_y * px
				push_glyph(int(glyph.font), glyph.id, px, glyph_x, glyph_y, color, &clip_frame, 1)
			}

			x += glyph.advance * px
		}
	}
}

arrow_label_w :: proc(text: string) -> f64 {
	if text == "" || !font_drawable(state.ui_font) {
		return 0
	}

	widest: f32
	for line in label_lines(text) {
		widest = max(widest, ui_text_width(line, ARROW_LABEL_PX))
	}

	return f64(widest + 2 * ARROW_LABEL_PAD_PX)
}

arrow_label_h :: proc(text: string) -> f64 {
	line_count := max(len(label_lines(text)), 1)
	return ARROW_LABEL_H + ARROW_LABEL_LINE * f64(line_count - 1)
}

LIGHT_CANVAS_LUMA :: 140

canvas_light :: proc() -> bool {
	background := state.background
	luma := 0.299 * f32(background.r) + 0.587 * f32(background.g) + 0.114 * f32(background.b)
	return luma > LIGHT_CANVAS_LUMA
}

frame_text_px :: proc(key: string) -> (lo, hi: f32) {
	frame_idx := frame_slot(key)
	if frame_idx < 0 {
		return 0, 0
	}

	for text in state.frames[frame_idx].texts {
		if text.font_size <= 0 {
			continue
		}

		if lo == 0 {
			lo = text.font_size
		} else {
			lo = min(lo, text.font_size)
		}
		hi = max(hi, text.font_size)
	}

	return lo, hi
}

frame_label_shown :: proc(key: string) -> bool {
	frame_idx := frame_slot(key)
	if frame_idx < 0 {
		return false
	}

	_, shown := label_band(frame_idx)
	return shown
}

frame_label_span :: proc(key: string) -> (Span4, bool) {
	frame_idx := frame_slot(key)
	if frame_idx < 0 {
		return {}, false
	}

	return label_box(frame_idx)
}

frame_content_extent :: proc(key: string) -> (top, bottom, height: f64, cropped, ok: bool) {
	frame_idx := frame_slot(key)
	if frame_idx < 0 {
		return 0, 0, 0, false, false
	}

	layout_dirty_frames()
	frame := &state.frames[frame_idx]
	if len(frame.nodes) < 2 {
		return 0, 0, 0, false, false
	}

	cropped = frame.nodes[0].written_clip
	root_end := int(frame.nodes[0].end)
	for child := 1; child < root_end; child = int(frame.nodes[child].end) {
		child_box := paint_box(&frame.nodes[child])
		if child_box.x < -1 || child_box.y < -1 {
			cropped = true
		}
	}

	height = f64(paint_box(&frame.nodes[0]).h)
	top = math.F64_MAX
	bottom = -math.F64_MAX
	for node_idx := 1; node_idx < len(frame.nodes); {
		node := &frame.nodes[node_idx]
		node_box := paint_box(node)
		if node_box.w > 0 && node_box.h > 0 {
			top = min(top, f64(node_box.y))
			bottom = max(bottom, f64(node_box.y + node_box.h))
		}

		if node.clip {
			node_idx = int(node.end)
		} else {
			node_idx += 1
		}
	}

	ok = bottom > top
	return top, bottom, height, cropped, ok
}
