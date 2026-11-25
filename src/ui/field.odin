package ui

import "../platform"
import "../render"
import "../theme"
import "core:math"
import "core:strings"
import "core:unicode/utf8"
import sdl "vendor:sdl3"

Field_Style :: enum u8 {
	Ghost,
	Boxed,
	Bare,
	Filled,
}

Field :: struct {
	name:         string,
	style:        Field_Style,
	prefix:       string,
	prefix_icon:  Icon,
	swatch:       Maybe(Color),
	fill:         Color,
	placeholder:  string,
	label:        string,
	weight:       Weight,
	variant:      Variant,
	size:         f32,
	pad:          Maybe(f32),
	align_right:  bool,
	keep_on_blur: bool,
	width:        Size,
	height:       Size,
}

field_buf: [dynamic]u8

@(private)
field_state: struct {
	caret, anchor: int,
	scroll:        f32,
	origin:        f32,
	drag:          bool,
	since:         u64,
}

field_text :: proc() -> string {
	return string(field_buf[:])
}

focus_field :: proc(name: string, value: string) {
	focus_id(id(name), value)
}

focus_id :: proc(field_id: u64, value: string) {
	focus = field_id
	clear(&field_buf)
	append(&field_buf, value)

	field_state.anchor = 0
	field_state.caret = len(field_buf)
	field_state.scroll = 0
	field_state.drag = false
	field_state.since = tick_count
	caret_time = time
}

blur :: proc() {
	focus = 0
}

focused :: proc(name: string) -> bool {
	return focus != 0 && focus == id(name)
}

@(private)
Field_Paint :: struct {
	shown:       string,
	placeholder: string,
	style:       Text,
	align_right: bool,
	focused:     bool,
	pad:         f32,
}

field :: proc(value: string, options: Field = {}, loc := #caller_location) -> (string, bool) {
	pad := options.pad.? or_else 8
	text_style := Text {
		variant = options.variant,
		weight  = options.weight,
		size    = options.size,
	}

	width := options.width
	if width == {} {
		width = grow()
	}
	height := options.height
	if height == {} {
		height = fixed(32)
	}

	lead := pad
	if options.align_right {
		lead = 0
	}
	if options.prefix != "" || options.prefix_icon != .None {
		lead = 8
	}
	if _, has_swatch := options.swatch.?; has_swatch {
		lead = 6
	}

	content_gap: f32 = 6
	if options.prefix != "" || options.prefix_icon != .None {
		content_gap = 8
	}

	field_label := value
	if options.label != "" {
		field_label = options.label
	} else if options.placeholder != "" {
		field_label = options.placeholder
	}

	field_box := Element {
		name = options.name,
		width = width,
		height = height,
		dir = .Row,
		align = .Center,
		padding = {left = lead, right = pad},
		gap = content_gap,
		radius = theme.RADIUS_MD,
		role = "field",
		label = field_label,
		cursor = .Text,
	}
	field_id := enter(field_box, loc)
	defer leave()

	is_focused := focus == field_id
	if pressed() {
		if !is_focused {
			focus_id(field_id, value)
			is_focused = true
		} else {
			mouse_x := platform.state.mouse.x - field_state.origin
			clicked_at := field_hit(field_text(), mouse_x, text_style)
			switch {
			case platform.state.clicks >= 3:
				field_state.anchor = 0
				field_state.caret = len(field_buf)
			case platform.state.clicks == 2:
				field_state.anchor = word_left(field_text(), clicked_at)
				field_state.caret = word_right(field_text(), clicked_at)
			case:
				if .Shift not_in platform.state.mods {
					field_state.anchor = clicked_at
				}
				field_state.caret = clicked_at
				field_state.drag = true
			}
			caret_time = time
		}
	}
	hot_now := is_hot()

	committed := false
	if is_focused {
		if field_state.drag {
			if platform.state.down {
				mouse_x := platform.state.mouse.x - field_state.origin
				field_state.caret = field_hit(field_text(), mouse_x, text_style)
				caret_time = time
				want_cursor = .Text
			} else {
				field_state.drag = false
			}
		}

		committed = field_keys(&is_focused)

		just_focused := field_state.since == tick_count
		pressed_anywhere := platform.state.pressed || platform.state.right_pressed
		pressed_outside := pressed_anywhere && !in_chain(field_id)
		if is_focused && !committed && !just_focused && pressed_outside {
			if options.keep_on_blur {
				focus = 0
				is_focused = false
			} else {
				committed = true
			}
		}
	}

	switch options.style {
	case .Ghost:
		ghost_fill: Color
		ghost_line: Color
		if is_focused {
			ghost_fill = theme.CANVAS
			ghost_line = theme.ACCENT
		} else if hot_now {
			ghost_fill = theme.SURFACE_RAISED
			ghost_line = theme.LINE
		}
		fill(ghost_fill)
		line(ghost_line)
	case .Boxed:
		boxed_line := theme.LINE
		if is_focused {
			boxed_line = theme.ACCENT
		}
		fill(theme.CANVAS)
		line(boxed_line)
	case .Bare:
	case .Filled:
		filled_line: Color
		if is_focused {
			filled_line = theme.ACCENT
		} else if hot_now {
			filled_line = theme.LINE
		}
		fill(theme.SURFACE_RAISED)
		line(filled_line)
	}
	if options.fill.a > 0 {
		fill(options.fill)
	}

	if options.prefix != "" {
		if open({width = fit(12), justify = .Center, align = .Center}) {
			label(options.prefix, {variant = .Label, weight = .Medium, tone = .Muted})
		}
	}
	if options.prefix_icon != .None {
		icon(options.prefix_icon, theme.MUTED, 14)
	}
	if swatch_color, has_swatch := options.swatch.?; has_swatch {
		paint({width = fixed(20), height = fixed(20)}, swatch_color, swatch_paint)
	}

	shown := value
	if is_focused {
		shown = field_text()
	}
	paint_data := Field_Paint {
		shown       = shown,
		placeholder = options.placeholder,
		style       = text_style,
		align_right = options.align_right,
		focused     = is_focused,
		pad         = pad,
	}
	paint({width = grow(), height = grow()}, paint_data, field_paint)

	if committed {
		focus = 0
		return strings.clone(field_text(), tick_alloc()), true
	}
	return "", false
}

@(private)
field_keys :: proc(is_focused: ^bool) -> bool {
	committed := false
	for &event in platform.state.events {
		if event.used {
			continue
		}
		if event.kind == .Text {
			field_replace(event.text)
			event.used = true
			continue
		}

		keycode := event.key
		mods := event.mods
		shift := .Shift in mods
		move_mods := mods - {.Shift}
		is_move := move_mods == {} || move_mods == {.Alt} || move_mods == {.Cmd}
		used := true
		content := field_text()
		switch {
		case keycode == sdl.K_LEFT && is_move:
			selection_start, selection_end := field_selection()
			target: int
			if move_mods == {.Cmd} {
				target = 0
			} else if move_mods == {.Alt} {
				target = word_left(content, field_state.caret)
			} else if !shift && selection_start != selection_end {
				target = selection_start
			} else {
				target = prev_rune(field_buf[:], field_state.caret)
			}
			field_move(target, shift)
		case keycode == sdl.K_RIGHT && is_move:
			selection_start, selection_end := field_selection()
			target: int
			if move_mods == {.Cmd} {
				target = len(field_buf)
			} else if move_mods == {.Alt} {
				target = word_right(content, field_state.caret)
			} else if !shift && selection_start != selection_end {
				target = selection_end
			} else {
				target = next_rune(field_buf[:], field_state.caret)
			}
			field_move(target, shift)
		case keycode == sdl.K_HOME:
			field_move(0, shift)
		case keycode == sdl.K_END:
			field_move(len(field_buf), shift)
		case keycode == sdl.K_BACKSPACE || keycode == sdl.K_DELETE:
			selection_start, selection_end := field_selection()
			if selection_start == selection_end {
				caret := field_state.caret
				switch {
				case keycode == sdl.K_BACKSPACE && move_mods == {.Cmd}:
					field_state.anchor = 0
				case keycode == sdl.K_BACKSPACE && move_mods == {.Alt}:
					field_state.anchor = word_left(content, caret)
				case keycode == sdl.K_BACKSPACE:
					field_state.anchor = prev_rune(field_buf[:], caret)
				case move_mods == {.Alt}:
					field_state.anchor = word_right(content, caret)
				case:
					field_state.anchor = next_rune(field_buf[:], caret)
				}
			}
			field_replace("")
		case keycode == sdl.K_A && mods == {.Cmd}:
			field_state.anchor = 0
			field_state.caret = len(field_buf)
			caret_time = time
		case (keycode == sdl.K_C || keycode == sdl.K_X) && mods == {.Cmd}:
			selection_start, selection_end := field_selection()
			if selection_start < selection_end {
				clipboard_set(string(field_buf[selection_start:selection_end]))
				if keycode == sdl.K_X {
					field_replace("")
				}
			}
		case keycode == sdl.K_V && mods == {.Cmd}:
			field_replace(clipboard_get(tick_alloc()))
		case keycode == sdl.K_RETURN || keycode == sdl.K_TAB:
			committed = true
		case keycode == sdl.K_ESCAPE:
			focus = 0
			is_focused^ = false
		case:
			used = mods == {} || mods == {.Shift}
		}
		event.used = used
	}

	return committed
}

@(private)
CARET_BLINK_PERIOD :: 1.0

@(private)
CARET_VISIBLE_FOR :: 0.6

@(private)
CARET_WAKE_INTERVAL :: 0.3

@(private)
field_paint :: proc(area: Rect, data: ^Field_Paint) {
	style := resolve(data.style)
	saved_clip := paint_clip
	paint_clip = intersect(saved_clip, {area.x - 1, area.y, area.w + data.pad, area.h})
	defer paint_clip = saved_clip

	text_w := measure(data.shown, data.style)
	x := area.x
	if data.align_right {
		x = area.x + area.w - text_w
	}
	center_y := area.y + area.h / 2

	if data.focused {
		caret_end := clamp(field_state.caret, 0, len(data.shown))
		caret_x := measure(data.shown[:caret_end], data.style)
		if text_w <= area.w || data.align_right {
			field_state.scroll = 0
		} else {
			field_state.scroll = clamp(field_state.scroll, caret_x - area.w + 2, caret_x)
			field_state.scroll = clamp(field_state.scroll, 0, text_w - area.w + 2)
		}
		x -= field_state.scroll
		field_state.origin = x

		selection_start, selection_end := field_selection()
		if selection_start < selection_end {
			start_x := measure(data.shown[:selection_start], data.style)
			end_x := measure(data.shown[:selection_end], data.style)
			highlight := Rect{x + start_x - 1, center_y - style.size * 0.7, end_x - start_x + 2, style.size * 1.4}
			paint_rect(highlight, theme.ACCENT_SOFT, 2)
		}

		caret_on := math.mod(time - caret_time, CARET_BLINK_PERIOD) < CARET_VISIBLE_FOR
		if selection_start == selection_end && caret_on {
			caret_rect := Rect{x + caret_x, center_y - style.size * 0.6, 1, style.size * 1.2}
			paint_rect(caret_rect, theme.INK)
		}
		wake_in(CARET_WAKE_INTERVAL)
	}

	if data.shown == "" && data.placeholder != "" {
		placeholder_style := data.style
		placeholder_style.tone = .Muted
		placeholder_style.weight = .Regular
		paint_text(x, center_y, data.placeholder, placeholder_style)
	}
	paint_text(x, center_y, data.shown, data.style)
}

@(private)
field_selection :: proc() -> (selection_start, selection_end: int) {
	field_state.caret = clamp(field_state.caret, 0, len(field_buf))
	field_state.anchor = clamp(field_state.anchor, 0, len(field_buf))
	return min(field_state.caret, field_state.anchor), max(field_state.caret, field_state.anchor)
}

@(private)
field_move :: proc(target: int, extend: bool) {
	field_state.caret = clamp(target, 0, len(field_buf))
	if !extend {
		field_state.anchor = field_state.caret
	}
	caret_time = time
}

@(private)
field_replace :: proc(inserted: string) {
	selection_start, selection_end := field_selection()
	remove_range(&field_buf, selection_start, selection_end)
	inject_at(&field_buf, selection_start, ..transmute([]u8)inserted)

	field_state.caret = selection_start + len(inserted)
	field_state.anchor = field_state.caret
	caret_time = time
}

field_hit :: proc(content: string, x: f32, text_style: Text) -> int {
	if x <= 0 {
		return 0
	}

	prev_w: f32
	offset := 0
	for offset < len(content) {
		_, rune_size := utf8.decode_rune_in_string(content[offset:])
		next_offset := offset + max(rune_size, 1)
		next_w := measure(content[:next_offset], text_style)
		if x < (prev_w + next_w) / 2 {
			return offset
		}

		prev_w = next_w
		offset = next_offset
	}

	return len(content)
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
	checker_clip := [4]f32{visible.x * ratio, visible.y * ratio, visible.w * ratio, visible.h * ratio}

	for column in 0 ..< columns {
		for row in 0 ..< rows {
			if (column + row) % 2 != 0 {
				continue
			}

			cell_rect := Rect{area.x + f32(column) * cell, area.y + f32(row) * cell, cell, cell}
			instance := render.Instance {
				rect       = {cell_rect.x * ratio, cell_rect.y * ratio, cell_rect.w * ratio, cell_rect.h * ratio},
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
