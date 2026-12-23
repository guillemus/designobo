package dui

import "core:fmt"
import "core:math"
import "core:strconv"

Range_Slider :: struct {
	min:        f32,
	max:        f32,
	step:       f32,
	width:      Size,
	disabled:   bool,
	label:      string,
	low_label:  string,
	high_label: string,
	key:        u64,
	style:      ^Slider_Style,
}

@(private)
Range_State :: struct {
	thumb: int,
	grab:  f32,
}

@(private)
Range_Draw :: struct {
	t:        [2]f32,
	ring:     [2]bool,
	low_last: bool,
	style:    Slider_Style,
}

@(private)
range_draw :: proc(ui: ^UI, node: ^Node) {
	data := (^Range_Draw)(ui.node_extras[node.extra_idx].draw_data)
	style := &data.style
	rect := node_rect(node)
	thumb_size := style.thumb_size
	track_height := style.track_height
	track_y := rect.y + (rect.h - track_height) / 2
	draw_rect(ui, {rect.x, track_y, rect.w, track_height}, style.track, style.track_radius)

	thumb_xs: [2]f32
	for t, idx in data.t {
		thumb_xs[idx] = rect.x + t * (rect.w - thumb_size)
	}

	draw_rect(
		ui,
		{thumb_xs[0] + thumb_size / 2, track_y, thumb_xs[1] - thumb_xs[0], track_height},
		style.fill,
		style.track_radius,
	)

	order := [2]int{0, 1}
	if data.low_last do order = [2]int{1, 0}

	thumb_y := rect.y + (rect.h - thumb_size) / 2
	for idx in order {
		thumb_x := thumb_xs[idx]
		if data.ring[idx] {
			spread := style.ring_spread
			draw_rect(
				ui,
				{
					thumb_x - spread,
					thumb_y - spread,
					thumb_size + spread * 2,
					thumb_size + spread * 2,
				},
				style.ring,
				style.thumb_radius + spread,
			)
		}

		thumb_rect := Rect{thumb_x, thumb_y, thumb_size, thumb_size}
		if style.thumb_shadow != {} {
			draw_shadow(ui, thumb_rect, style.thumb_radius, style.thumb_shadow)
		}
		draw_rect(
			ui,
			thumb_rect,
			style.thumb,
			style.thumb_radius,
			style.thumb_border,
			style.thumb_border_width,
		)
	}
}

// A slider with two thumbs that can't cross. Each thumb is its own Tab stop.
range_slider :: proc(
	ui: ^UI,
	low, high: ^f32,
	options: Range_Slider = {min = 0, max = 100, step = 1},
	loc := #caller_location,
) -> Result {
	style := options.style
	if style == nil {
		style = &ui.styles.slider
	}

	id := make_id(ui, loc, options.key)
	thumb_ids := [2]Id{sub_id(id, 1), sub_id(id, 2)}
	state, _ := get_state(ui, sub_id(id, 3), Range_State)
	result := interact(ui, id)
	thumbs := [2]Result{interact(ui, thumb_ids[0]), interact(ui, thumb_ids[1])}

	range_min := options.min
	range_max := options.max
	if range_max <= range_min do range_max = range_min + max(1, abs(range_min) * math.F32_EPSILON * 2)

	step := (range_max - range_min) / 100
	if options.step > 0 do step = options.step

	values := [2]f32{clamp(low^, range_min, range_max), clamp(high^, range_min, range_max)}
	values[0] = min(values[0], values[1])
	old_values := [2]f32{low^, high^}

	size := style.thumb_size
	track_width := max(1, result.rect.w - size)
	value_offset :: proc(value, range_min, range_max, track_width: f32) -> f32 {
		return (value - range_min) / (range_max - range_min) * track_width
	}
	snap_value :: proc(value, range_min, step: f32) -> f32 {
		return range_min + math.round((value - range_min) / step) * step
	}

	if !options.disabled {
		pointer_x: f32
		if ui.pointer.down[.Left] do pointer_x = pointer_local(ui, result.id).x - result.rect.x - size / 2
		if ui.pointer.pressed[.Left] {
			for thumb_id, idx in thumb_ids {
				if ui.active == thumb_id {
					state.thumb = idx
					state.grab =
						pointer_x - value_offset(values[idx], range_min, range_max, track_width)
				}
			}

			if ui.active == id && result.rect.w > 0 {
				low_offset := value_offset(values[0], range_min, range_max, track_width)
				high_offset := value_offset(values[1], range_min, range_max, track_width)
				near := [2]f32{abs(pointer_x - low_offset), abs(pointer_x - high_offset)}

				state.thumb = 1
				if near[0] < near[1] do state.thumb = 0

				if near[0] == near[1] {
					state.thumb = 1
					if pointer_x < low_offset do state.thumb = 0
				}

				state.grab = 0
				set_focus(ui, thumb_ids[state.thumb], false)
			}
		}

		dragging :=
			ui.pointer.down[.Left] &&
			(ui.active == id || ui.active == thumb_ids[0] || ui.active == thumb_ids[1])
		if dragging && result.rect.w > 0 {
			append(&ui.rect_reads, Rect_Read{id, result.rect})
			dragged_idx := state.thumb
			fraction := clamp((pointer_x - state.grab) / track_width, 0, 1)
			dragged_value := range_min + fraction * (range_max - range_min)
			values[dragged_idx] = snap_value(dragged_value, range_min, step)
			if dragged_idx == 0 {
				values[dragged_idx] = min(values[dragged_idx], values[1])
			} else {
				values[dragged_idx] = max(values[dragged_idx], values[0])
			}
		}

		for &thumb, idx in thumbs {
			floor := values[0]
			ceil := range_max
			if idx == 0 {
				floor = range_min
				ceil = values[1]
			}

			value := values[idx]
			if thumb.focused {
				big_step := max(step, (range_max - range_min) / 10)
				if key_pressed(ui, .Right) || key_pressed(ui, .Up) do value += step
				if key_pressed(ui, .Left) || key_pressed(ui, .Down) do value -= step
				if key_pressed(ui, .Page_Up) do value += big_step
				if key_pressed(ui, .Page_Down) do value -= big_step
				if key_pressed(ui, .Home) do value = floor
				if key_pressed(ui, .End) do value = ceil
			}

			if ui.a11y_value_id == thumb_ids[idx] {
				if wanted, ok := strconv.parse_f32(ui.a11y_value); ok {
					value = snap_value(clamp(wanted, floor, ceil), range_min, step)
				}
				ui.a11y_value_id = 0
			}
			if ui.a11y_step_id == thumb_ids[idx] {
				value += f32(ui.a11y_step) * step
				ui.a11y_step_id = 0
			}

			values[idx] = clamp(value, floor, ceil)
		}
	}

	// Written to hold for a NaN the app passed in.
	invariant(!(values[0] > values[1]), "dui: range slider thumbs crossed")
	invariant(!(values[0] < range_min) && !(values[1] > range_max), "dui: range slider value is outside its range")

	if values != old_values {
		low^ = values[0]
		high^ = values[1]
		result.changed = true
		ui.dirty = true
	}

	width := options.width
	if width == {} do width = grow()

	track_idx := enter_node(
		ui,
		id,
		{
			width = width,
			height = fixed(style.height),
			clickable = true,
			disabled = options.disabled,
			role = .Group,
			label = options.label,
			cursor = .Pointer,
			key = options.key,
		},
	)

	hit_size := max(size, 24)
	labels := [2]string{options.low_label, options.high_label}
	if labels[0] == "" do labels[0] = "Minimum"
	if labels[1] == "" do labels[1] = "Maximum"

	for thumb_id, idx in thumb_ids {
		// By the track's own width, which this build may change.
		along := value_offset(values[idx], range_min, range_max, 1)
		thumb_box := Box {
			position  = .Absolute,
			anchor    = {along, 0},
			offset    = {-along * size - (hit_size - size) / 2, (style.height - hit_size) / 2},
			width     = fixed(hit_size),
			height    = fixed(hit_size),
			clickable = true,
			focusable = true,
			disabled  = options.disabled,
			role      = .Slider,
			label     = labels[idx],
			cursor    = .Pointer,
		}
		thumb_idx := add_node(ui, thumb_id, .Box, thumb_box)

		thumb_a11y := node_a11y_mut(ui, &ui.nodes[thumb_idx])
		thumb_a11y.num = f64(values[idx])

		min_value := values[0]
		max_value := range_max
		if idx == 0 {
			min_value = range_min
			max_value = values[1]
		}

		thumb_a11y.min = f64(min_value)
		thumb_a11y.max = f64(max_value)
		thumb_a11y.value = fmt.aprint(values[idx], allocator = ui.temp)
	}
	leave(ui)

	data := new(Range_Draw, ui.temp)
	data^ = {
		t        = {
			(values[0] - range_min) / (range_max - range_min),
			(values[1] - range_min) / (range_max - range_min),
		},
		ring     = {thumbs[0].focus_visible, thumbs[1].focus_visible},
		low_last = values[0] >= range_max,
		style    = style^,
	}
	node_set_draw(ui, track_idx, range_draw, data)

	ui.last_id = id
	ui.last_node = track_idx
	return result
}
