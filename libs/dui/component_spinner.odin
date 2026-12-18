package dui

import "core:math"

Spinner :: struct {
	// 0 is 16.
	size:  f32,
	// Zero follows the muted text colour.
	color: Color,
	// "Loading" by default.
	label: string,
	key:   u64,
}

@(private = "file")
SPINNER_STROKES :: 12

// An indeterminate progress indicator like macOS's: twelve strokes fading behind a head that
// steps around once a second. Screen readers get a busy progress bar.
spinner :: proc(ui: ^UI, options: Spinner = {}, loc := #caller_location) -> Result {
	size := options.size > 0 ? options.size : 16
	color := options.color
	if color == {} do color = ui.styles.muted.color
	label := options.label != "" ? options.label : "Loading"

	draw :: proc(ui: ^UI, rect: Rect, color: ^Color) {
		steps := math.floor(ui.time * SPINNER_STROKES)
		head := f32(math.mod(steps, SPINNER_STROKES)) / SPINNER_STROKES
		wake(ui, (steps + 1) / SPINNER_STROKES)

		center := Vec2{rect.x + rect.w / 2, rect.y + rect.h / 2}
		radius := min(rect.w, rect.h) / 2
		for stroke in 0 ..< SPINNER_STROKES {
			along := f32(stroke) / SPINNER_STROKES
			angle := along * 2 * math.PI - math.PI / 2
			direction := Vec2{math.cos(angle), math.sin(angle)}
			behind := head - along
			if behind < 0 do behind += 1
			faded := color^
			faded.a = u8(f32(color.a) * (1 - behind * 0.8))
			draw_line(
				ui,
				center + direction * radius * 0.5,
				center + direction * radius,
				radius * 0.2,
				faded,
			)
		}
	}

	paint := new_clone(color, ui.temp)
	box := Box {
		width  = fixed(size),
		height = fixed(size),
		role   = .Progress_Bar,
		label  = label,
		key    = options.key,
	}
	result := custom(ui, box, draw, paint, loc)
	invariant(ui.nodes[ui.last_node].id == ui.last_id, "dui: spinner's last node is not the spinner")
	info := node_a11y_mut(ui, &ui.nodes[ui.last_node])
	info.max = 1
	info.indeterminate = true
	info.states += {.Busy}
	return result
}
