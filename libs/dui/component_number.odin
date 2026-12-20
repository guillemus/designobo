package dui

import "core:math"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

SPIN_TAG :: 0x5b1e
SPIN_REPEAT_DELAY :: 0.4
SPIN_REPEAT_EVERY :: 0.05
SPIN_SCRUB_PX :: 4
SPIN_SCRUB_SLOP :: 3

Spin :: struct {
	min:       f64,
	max:       f64,
	step:      f64,
	big_step:  f64,
	label:     string,
	unit:      string,
	width:     Size,
	disabled:  bool,
	read_only: bool,
	no_label:  bool,
	key:       u64,
	style:     ^Field_Style,
}

Number_Format :: struct {
	decimal: string,
	group:   string,
}

@(private)
Spin_State :: struct {
	text:       strings.Builder,
	shown:      f64,
	synced:     bool,
	locale:     string,
	repeat_at:  f64,
	scrub_from: f64,
	scrubbed:   bool,
}

@(private)
Spin_Ctx :: struct {
	ui:      ^UI,
	value:   ^f64,
	spin:    ^Spin_State,
	edit:    Edit_Ctx,
	options: Spin,
	lo, hi:  f64,
	bounded: bool,
	step:    f64,
}

@(private)
spin_destroy :: proc(ui: ^UI, data: rawptr) {
	strings.builder_destroy(&(^Spin_State)(data).text)
}

number_format :: proc(ui: ^UI) -> Number_Format {
	if ui.host.number.decimal != "" {
		return ui.host.number
	}

	return {decimal = ui.locale.decimal, group = ui.locale.group}
}

format_number :: proc(
	ui: ^UI,
	value: f64,
	unit := "",
	allocator := context.temp_allocator,
) -> string {
	number_fmt := number_format(ui)
	rounded := math.round(value * 1e6) / 1e6

	buf: [64]u8
	digits := strconv.write_float(buf[:], abs(rounded), 'f', 6, 64)
	digits = strings.trim_prefix(digits, "+")
	digits = strings.trim_right(strings.trim_right(digits, "0"), ".")
	whole, _, frac := strings.partition(digits, ".")

	builder := strings.builder_make(allocator)
	if rounded < 0 do strings.write_byte(&builder, '-')

	for i in 0 ..< len(whole) {
		if i > 0 && (len(whole) - i) % 3 == 0 {
			strings.write_string(&builder, number_fmt.group)
		}
		strings.write_byte(&builder, whole[i])
	}

	if frac != "" {
		strings.write_string(&builder, number_fmt.decimal)
		strings.write_string(&builder, frac)
	}
	if unit != "" {
		strings.write_byte(&builder, ' ')
		strings.write_string(&builder, unit)
	}

	return strings.to_string(builder)
}

parse_number :: proc(ui: ^UI, text: string, unit := "") -> (f64, bool) {
	number_fmt := number_format(ui)
	trimmed := strings.trim_space(text)
	if unit != "" {
		trimmed = strings.trim_space(strings.trim_suffix(trimmed, unit))
	}
	if trimmed == "" do return 0, false

	plain, _ := strings.replace_all(trimmed, number_fmt.group, "", context.temp_allocator)
	if number_fmt.decimal != "." {
		plain, _ = strings.replace_all(plain, number_fmt.decimal, ".", context.temp_allocator)
	}

	return strconv.parse_f64(plain)
}

@(private)
number_char :: proc(number_fmt: Number_Format, r: rune) -> bool {
	switch r {
	case '0' ..= '9', '-', '+', 'e', 'E':
		return true
	}

	return(
		strings.contains_rune(number_fmt.decimal, r) ||
		strings.contains_rune(number_fmt.group, r) \
	)
}

@(private)
spin_text :: proc(spin_ctx: ^Spin_Ctx) -> string {
	return strings.to_string(spin_ctx.spin.text)
}

@(private)
spin_parsed :: proc(spin_ctx: ^Spin_Ctx) -> (f64, bool) {
	return parse_number(spin_ctx.ui, spin_text(spin_ctx), spin_ctx.options.unit)
}

@(private)
spin_set :: proc(spin_ctx: ^Spin_Ctx, next: f64, undo: bool) {
	if spin_ctx.bounded {
		invariant(!(next < spin_ctx.lo) && !(next > spin_ctx.hi), "dui: number field set a value outside its bounds")
	}
	state := spin_ctx.edit.state
	text := format_number(spin_ctx.ui, next, spin_ctx.options.unit)

	sel_lo, sel_hi := sel_range(state)
	all_selected := sel_lo == 0 && sel_hi == len(spin_ctx.edit.buffer) && sel_hi > 0
	anchor := state.anchor
	head := state.head

	if undo {
		ec_replace(&spin_ctx.edit, 0, len(spin_ctx.edit.buffer), text, .Other)
	} else {
		buf_replace(spin_ctx.edit.buffer, 0, len(spin_ctx.edit.buffer), text)
	}

	state.anchor = clamp(anchor, 0, len(text))
	state.head = clamp(head, 0, len(text))
	if all_selected {
		state.anchor = 0
		state.head = len(text)
	}

	spin_ctx.value^ = next
	spin_ctx.spin.shown = next
	spin_ctx.ui.dirty = true
}

@(private)
spin_clamp :: proc(spin_ctx: ^Spin_Ctx, value: f64) -> f64 {
	next := math.round(value * 1e9) / 1e9
	if spin_ctx.bounded {
		next = clamp(next, spin_ctx.lo, spin_ctx.hi)
	}

	return next
}

@(private)
spin_base :: proc(spin_ctx: ^Spin_Ctx) -> (f64, bool) {
	if now, ok := spin_parsed(spin_ctx); ok {
		return now, true
	}

	if strings.trim_space(spin_text(spin_ctx)) == "" {
		fallback: f64 = 0
		if spin_ctx.bounded do fallback = spin_ctx.lo

		return fallback, false
	}

	return spin_ctx.value^, true
}

@(private)
spin_step :: proc(spin_ctx: ^Spin_Ctx, delta: f64) {
	base, ok := spin_base(spin_ctx)
	if !ok {
		spin_set(spin_ctx, base, true)
		return
	}

	next := spin_clamp(spin_ctx, base + delta)
	spin_set(spin_ctx, next, true)
}

@(private)
STEPPER_SIZE :: 24

@(private)
Stepper_Draw :: struct {
	icon:  Icon,
	color: Color,
}

@(private)
stepper_draw :: proc(ui: ^UI, node: ^Node) {
	stepper := (^Stepper_Draw)(ui.node_extras[node.extra_idx].draw_data)
	icon_rect := rect_inset(node_rect(node), 6)
	draw_icon(ui, stepper.icon, icon_rect, stepper.color)
}

@(private)
spin_keys :: proc(spin_ctx: ^Spin_Ctx) {
	ui := spin_ctx.ui
	number_fmt := number_format(ui)
	big_step := spin_ctx.step * 10
	if spin_ctx.options.big_step > 0 {
		big_step = spin_ctx.options.big_step
	}

	for &event in ui.events {
		if event.handled do continue

		#partial switch event.kind {
		case .Key:
			delta: f64
			target: Maybe(f64)
			#partial switch event.key {
			case .Up, .Down:
				sign: f64 = -1
				if event.key == .Up do sign = 1

				switch event.mods {
				case {}:
					delta = sign * spin_ctx.step
				case {.Shift}:
					delta = sign * spin_ctx.step * 10
				case {.Alt}:
					delta = sign * spin_ctx.step / 10
				}
			case .Page_Up, .Page_Down:
				if event.mods == {} {
					page_sign: f64 = -1
					if event.key == .Page_Up do page_sign = 1

					delta = page_sign * big_step
				}
			case .Home, .End:
				if event.mods == {} && spin_ctx.bounded {
					target = spin_ctx.hi
					if event.key == .Home {
						target = spin_ctx.lo
					}
				}
			}
			if delta == 0 && target == nil do continue

			event.handled = true
			if goal, ok := target.?; ok {
				spin_set(spin_ctx, goal, true)
			} else {
				spin_step(spin_ctx, delta)
			}
		case .Text:
			kept := make([dynamic]u8, 0, len(event.text), ui.temp)
			for r in event.text {
				if number_char(number_fmt, r) {
					bytes, size := utf8.encode_rune(r)
					append(&kept, ..bytes[:size])
				}
			}

			if len(kept) == 0 {
				event.handled = true
			} else {
				event.text = string(kept[:])
			}
		}
	}
}

@(private)
spin_stepper :: proc(spin_ctx: ^Spin_Ctx, stepper_id: Id, delta: f64) {
	ui := spin_ctx.ui
	spin := spin_ctx.spin

	fire := false
	if ui.pointer.pressed[.Left] {
		fire = true
		spin.repeat_at = ui.time + SPIN_REPEAT_DELAY
	} else if ui.pointer.down[.Left] && pointer_over(ui, stepper_id) {
		if ui.time >= spin.repeat_at {
			fire = true
			spin.repeat_at = ui.time + SPIN_REPEAT_EVERY
		}
	}

	if fire do spin_step(spin_ctx, delta)
	if ui.pointer.down[.Left] {
		wake(ui, spin.repeat_at)
	}
}

@(private)
spin_scrub :: proc(spin_ctx: ^Spin_Ctx, id: Id) {
	ui := spin_ctx.ui
	spin := spin_ctx.spin
	state := spin_ctx.edit.state

	if ui.pointer.pressed[.Left] {
		spin.scrub_from, _ = spin_base(spin_ctx)
		spin.scrubbed = false
		if ui.focus != id {
			set_focus(ui, id, false)
		}
		// The press took the focus away a moment ago: a field that had it keeps what it held
		// before the edit, or the edit would never commit.
		if !state.was_focused {
			state.was_focused = true
			field_snapshot(state, spin_text(spin_ctx))
		}
		state.anchor = len(spin.text.buf)
		state.head = state.anchor
	} else if ui.pointer.down[.Left] && pointer_moved(ui) {
		drag_x := f64(pointer_pos(ui).x - ui.pointer.press_pos.x)
		if spin.scrubbed || abs(drag_x) >= SPIN_SCRUB_SLOP {
			scrub_value := spin.scrub_from + math.round(drag_x / SPIN_SCRUB_PX) * spin_ctx.step
			next := spin_clamp(spin_ctx, scrub_value)
			if next != spin_ctx.value^ || !spin.scrubbed {
				spin_set(spin_ctx, next, !spin.scrubbed)
			}

			spin.scrubbed = true
			state.anchor = len(spin.text.buf)
			state.head = state.anchor
		}
	} else if ui.pointer.released[.Left] && !spin.scrubbed {
		state.anchor = 0
		state.head = len(spin.text.buf)
		ui.dirty = true
	}
}

spin_button :: proc(
	ui: ^UI,
	value: ^f64,
	options: Spin = {min = 0, max = 100, step = 1},
	loc := #caller_location,
) -> Result {
	field_style := options.style
	if field_style == nil {
		field_style = &ui.styles.field
	}

	id := make_id(ui, loc, options.key)
	spin, _ := get_state(ui, sub_id(id, SPIN_TAG), Spin_State, spin_destroy)
	edit_state, edit_fresh := get_state(ui, sub_id(id, EDIT_STATE_TAG), Edit_State, edit_destroy)

	step_size: f64 = 1
	if options.step > 0 do step_size = options.step

	spin_ctx := Spin_Ctx {
		ui = ui,
		value = value,
		spin = spin,
		edit = {ui = ui, state = edit_state, buffer = &spin.text.buf},
		options = options,
		lo = options.min,
		hi = options.max,
		bounded = options.max > options.min,
		step = step_size,
	}

	editable := !options.disabled && !options.read_only

	if !spin.synced || value^ != spin.shown || spin.locale != ui.locale.tag {
		strings.builder_reset(&spin.text)
		strings.write_string(&spin.text, format_number(ui, value^, options.unit))
		spin.shown = value^
		spin.synced = true
		spin.locale = ui.locale.tag
		edit_fresh = true
	}

	if edit_fresh {
		edit_state.anchor = len(spin.text.buf)
		edit_state.head = edit_state.anchor
	}

	if editable {
		if ui.focus == id {
			spin_keys(&spin_ctx)
			if ui.wheel_target == id && ui.pointer.wheel.y != 0 {
				wheel_step := -spin_ctx.step
				if ui.pointer.wheel.y > 0 do wheel_step = spin_ctx.step

				spin_step(&spin_ctx, wheel_step)
				ui.pointer.wheel = {}
			}
		}

		if ui.a11y_step_id == id {
			spin_step(&spin_ctx, f64(ui.a11y_step) * spin_ctx.step)
			ui.a11y_step_id = 0
		}
	} else if ui.focus == id {
		for key in ([4]Key{.Up, .Down, .Page_Up, .Page_Down}) {
			for key_pressed(ui, key) {}
		}
	}

	inc_id := sub_id(id, 2)
	dec_id := sub_id(id, 3)

	now, now_ok := spin_parsed(&spin_ctx)
	at_max := spin_ctx.bounded && now_ok && now >= spin_ctx.hi
	at_min := spin_ctx.bounded && now_ok && now <= spin_ctx.lo

	if editable && ui.active == inc_id && !at_max {
		spin_stepper(&spin_ctx, inc_id, spin_ctx.step)
	}
	if editable && ui.active == dec_id && !at_min {
		spin_stepper(&spin_ctx, dec_id, -spin_ctx.step)
	}

	now, now_ok = spin_parsed(&spin_ctx)
	at_max = spin_ctx.bounded && now_ok && now >= spin_ctx.hi
	at_min = spin_ctx.bounded && now_ok && now <= spin_ctx.lo

	labelled := !options.no_label && options.label != ""
	if labelled {
		enter_node(ui, sub_id(id, 4), {dir = .Row, align = .Center, gap = field_style.gap * 2})

		label_id := sub_id(id, 1)
		label_result := interact(ui, label_id)
		if ui.active == label_id && editable {
			spin_scrub(&spin_ctx, id)
		} else if label_result.clicked && !options.disabled {
			set_focus(ui, id, false)
		}

		label_cursor: Cursor = .Default
		if editable do label_cursor = .Resize_EW

		label_idx := add_node(
			ui,
			label_id,
			.Text,
			{clickable = !options.disabled, cursor = label_cursor, text = ui.styles.label},
		)
		set_text(ui, label_idx, options.label)
		ui.nodes[label_idx].bits -= {.Wrap}
	}

	field_width: Size = options.width
	if options.width == {} do field_width = fixed(150)

	field_options := Field {
		id               = id,
		label            = options.label,
		width            = field_width,
		disabled         = options.disabled,
		read_only        = options.read_only,
		revert_on_escape = true,
		style            = field_style,
	}

	frame_idx := i32(len(ui.nodes))
	result := field_begin(ui, &spin.text, field_options, loc)
	field_text(ui)

	enter_node(ui, sub_id(id, 5), {dir = .Row, align = .Center})

	color := field_style.placeholder
	if field_style.adornment.a > 0 {
		color = field_style.adornment
	}

	for stepper_id in ([2]Id{dec_id, inc_id}) {
		is_inc := stepper_id == inc_id

		at_limit := at_min
		if is_inc do at_limit = at_max

		disabled := !editable || at_limit

		stepper_label := "Decrease"
		if is_inc do stepper_label = "Increase"

		node_idx := add_node(
			ui,
			stepper_id,
			.Box,
			{
				width = fixed(STEPPER_SIZE),
				height = fixed(STEPPER_SIZE),
				radius = 4,
				clickable = true,
				disabled = disabled,
				role = .Button,
				label = stepper_label,
				hover = {fill = field_style.border},
				pressed = {fill = field_style.focus_border},
			},
		)

		icon_color := color
		if disabled do icon_color.a /= 3

		stepper_icon: Icon = .Minus
		if is_inc do stepper_icon = .Plus

		node_set_draw(
			ui,
			node_idx,
			stepper_draw,
			new_clone(Stepper_Draw{stepper_icon, icon_color}, ui.temp),
		)
	}
	leave(ui)
	field_end(ui)

	frame := &ui.nodes[frame_idx]
	invariant(frame.id == id, "dui: number field frame is not the field's node")
	frame_a11y := node_a11y_mut(ui, frame)
	frame_a11y.role = .Spin_Button
	if ui.focus == id && editable {
		frame.flags += {.Region}
	}

	frame_a11y.num = value^
	if now_ok {
		frame_a11y.num = now
	}

	if spin_ctx.bounded {
		frame_a11y.min = spin_ctx.lo
		frame_a11y.max = spin_ctx.hi
	}

	if labelled do leave(ui)

	text := spin_text(&spin_ctx)
	if result.changed {
		if typed, ok := spin_parsed(&spin_ctx); ok {
			value^ = typed
			if spin_ctx.bounded {
				value^ = clamp(typed, spin_ctx.lo, spin_ctx.hi)
			}

			spin.shown = value^
		}
	}

	if editable && (result.submitted || result.committed) {
		if typed, ok := spin_parsed(&spin_ctx); ok {
			next := typed
			if spin_ctx.bounded {
				snapped :=
					spin_ctx.lo + math.round((typed - spin_ctx.lo) / spin_ctx.step) * spin_ctx.step
				next = clamp(snapped, spin_ctx.lo, spin_ctx.hi)
			}
			value^ = spin_clamp(&spin_ctx, next)
		}

		spin.shown = value^
		normal := format_number(ui, value^, options.unit)
		if normal != text {
			buf_replace(&spin.text.buf, 0, len(spin.text.buf), normal)
			edit_state.anchor = len(normal)
			edit_state.head = len(normal)
			ui.dirty = true
		}

		field_snapshot(edit_state, normal)
		result.changed = true
	}

	invariant(spin.shown == value^ || math.is_nan(value^), "dui: number field shows a value other than the app's")
	ui.last_id = id
	ui.last_node = frame_idx
	return result
}
