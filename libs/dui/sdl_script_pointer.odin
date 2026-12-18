#+build !js
#+private
package dui

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import sdl "libs/sdl3"

GLIDE_STEPS :: 20
SWIPE_STEPS :: 10
MOMENTUM_MS :: 16
MOMENTUM_DECAY_PER_MS :: 0.998
MOMENTUM_STOP :: 20
TOUCH_ID :: sdl.TouchID(1)
FINGER_ID :: sdl.FingerID(1)
PEN_ID :: sdl.PenID(1)
DESKTOP_OFFSET :: 120

pointer_held: sdl.Keymod

Momentum :: struct {
	lock:     ^sdl.Mutex,
	gen:      u64,
	velocity: [2]f32,
	pos:      [2]f32,
	window:   sdl.WindowID,
	running:  bool,
	virtual:  bool,
	next_at:  f64,
}

pointer_momentum: Momentum

@(private)
script_pointer :: proc(host: ^Sdl_Host, command, arg: string) -> bool {
	script := &host.script
	switch command {
	case "press":
		pos, pos_ok := pointer_at(host, arg)
		if !pos_ok do return true

		momentum_stop()
		push_at(host, ev_move(host, pos), 0)
		push_at(host, ev_button(host, pos, sdl.BUTTON_LEFT, true), STEP_GAP)

	case "release":
		pos := host.ui.pointer.raw_pos
		push_at(host, ev_button(host, pos, sdl.BUTTON_LEFT, false), STEP_GAP)

	case "hold":
		want: sdl.Keymod
		if arg != "" {
			keycode, mods, ok := parse_key(arg, host.ui.host.platform)
			if !ok || keycode != 0 || mods == {} {
				report(host, false, fmt.tprintf("hold:%s", arg), "unknown modifiers")
				return true
			}

			want = mods
		}
		hold_mods(host, want)

	case "mclick", "aclick", "bclick":
		spec := arg
		button: u8 = sdl.BUTTON_MIDDLE
		switch command {
		case "aclick":
			button = sdl.BUTTON_LEFT
		case "bclick":
			parts := strings.split_n(arg, "|", 2, context.temp_allocator)
			number, number_ok := strconv.parse_int(parts[0])
			if len(parts) != 2 || !number_ok || number < 1 || number > 5 {
				report(host, false, fmt.tprintf("bclick:%s", arg), "want N|target with N 1..5")
				return true
			}

			button = u8(number)
			spec = parts[1]
		}

		pos, pos_ok := pointer_at(host, spec)
		if !pos_ok do return true

		momentum_stop()
		push_at(host, ev_move(host, pos), 0)
		if command == "aclick" {
			with_mod(host, {.LALT}, sdl.K_LALT, true)
		}
		push_at(host, ev_button(host, pos, button, true), STEP_GAP)
		push_at(host, ev_button(host, pos, button, false), STEP_GAP)
		if command == "aclick" {
			with_mod(host, {.LALT}, sdl.K_LALT, false)
		}

	case "leave":
		event: sdl.Event
		event.type = .WINDOW_MOUSE_LEAVE
		event.window.windowID = sdl.GetWindowID(host.window)
		push_at(host, event, STEP_GAP)

	case "glide":
		// glide:target[|ms] goes from where the pointer is, easing in and out, a move per 1/30 s.
		if !strings.contains_rune(arg, '>') {
			spec, _, ms_text := strings.partition(arg, "|")
			to_pos, to_ok := pointer_at(host, spec)
			if !to_ok do return true

			ms, ms_ok := strconv.parse_f64(ms_text)
			if !ms_ok do ms = 400
			glide_eased(host, host.ui.pointer.raw_pos, to_pos, ms)
			break
		}

		from_pos, to_pos, ends_ok := pointer_ends(host, command, arg)
		if !ends_ok do return true

		push_at(host, ev_move(host, from_pos), 0)
		for step_idx in 1 ..= GLIDE_STEPS {
			progress := f32(step_idx) / GLIDE_STEPS
			step_pos := from_pos + (to_pos - from_pos) * progress
			push_at(host, ev_move(host, step_pos), DRAG_STEP_GAP)
		}

	case "dragesc", "ddrag", "tdrag", "drag-out":
		from_pos, to_pos: [2]f32
		if command == "drag-out" {
			ends := strings.split(arg, ">", context.temp_allocator)
			if len(ends) != 2 || ends[1] != "desktop" {
				report(host, false, fmt.tprintf("drag-out:%s", arg), "want @target>desktop")
				return true
			}

			from_ok: bool
			from_pos, from_ok = pointer_at(host, ends[0])
			if !from_ok do return true

			to_pos = {-DESKTOP_OFFSET, from_pos.y}
		} else {
			ends_ok: bool
			from_pos, to_pos, ends_ok = pointer_ends(host, command, arg)
			if !ends_ok do return true
		}

		momentum_stop()

		presses := 1
		if command == "ddrag" do presses = 2
		if command == "tdrag" do presses = 3

		// A fresh multi-click: wait out the double-click time of an earlier press.
		since_press := host.ui.time - host.ui.pointer.last_press_time
		pause: f64 = 0
		if presses > 1 && since_press < DOUBLE_CLICK_TIME {
			pause = DOUBLE_CLICK_TIME - since_press
		}

		push_at(host, ev_move(host, from_pos), pause)
		for _ in 1 ..< presses {
			push_at(host, ev_button(host, from_pos, sdl.BUTTON_LEFT, true), STEP_GAP)
			push_at(host, ev_button(host, from_pos, sdl.BUTTON_LEFT, false), STEP_GAP)
		}
		push_at(host, ev_button(host, from_pos, sdl.BUTTON_LEFT, true), STEP_GAP)
		for step_idx in 1 ..= DRAG_STEPS {
			progress := f32(step_idx) / DRAG_STEPS
			step_pos := from_pos + (to_pos - from_pos) * progress
			push_at(host, ev_move(host, step_pos), DRAG_STEP_GAP)
		}
		if command == "dragesc" {
			push_at(host, ev_key(host, sdl.K_ESCAPE, {}, true), STEP_GAP)
			push_at(host, ev_key(host, sdl.K_ESCAPE, {}, false), STEP_GAP)
		}
		push_at(host, ev_button(host, to_pos, sdl.BUTTON_LEFT, false), STEP_GAP)

	case "flood":
		flood(host, arg)

	case "hwheel", "ctrlwheel":
		parts := strings.split(arg, "|", context.temp_allocator)
		if len(parts) != 2 {
			report(host, false, fmt.tprintf("%s:%s", command, arg), "want target|delta")
			return true
		}

		pos, pos_ok := pointer_at(host, parts[0])
		if !pos_ok do return true

		delta, _ := strconv.parse_f32(parts[1])
		push_at(host, ev_move(host, pos), 0)
		if command == "hwheel" {
			push_at(host, ev_wheel(host, pos, {delta, 0}), STEP_GAP)
		} else {
			with_mod(host, {.LCTRL}, sdl.K_LCTRL, true)
			push_at(host, ev_wheel(host, pos, {0, delta}), STEP_GAP)
			with_mod(host, {.LCTRL}, sdl.K_LCTRL, false)
		}

	case "pan-start":
		pos, pos_ok := pointer_at(host, arg)
		if !pos_ok do return true

		momentum_stop()
		push_at(host, ev_move(host, pos), 0)

	case "pan-by":
		// pan-by:dx|dy|ms spreads the pan over ms, a wheel delta per 1/30 s.
		delta_text, ms_text := arg, ""
		if parts := strings.split(arg, "|", context.temp_allocator); len(parts) == 3 {
			delta_text = strings.join(parts[:2], "|", context.temp_allocator)
			ms_text = parts[2]
		}
		delta, ok := pair(delta_text)
		if !ok {
			report(host, false, fmt.tprintf("pan-by:%s", arg), "want dx|dy[|ms]")
			return true
		}

		ms, _ := strconv.parse_f64(ms_text)
		steps := max(int(ms / 1000 * RECORD_FPS), 1)
		gap := STEP_GAP if steps == 1 else 1.0 / RECORD_FPS
		for _ in 0 ..< steps {
			push_at(host, ev_wheel(host, host.ui.pointer.raw_pos, delta / f32(steps)), gap)
		}

	case "pan-end":
		velocity, ok := pair(arg)
		if !ok {
			report(host, false, fmt.tprintf("pan-end:%s", arg), "want vx|vy")
			return true
		}

		if velocity != {} do momentum_start(host, velocity)

	case "pinch-begin", "pinch-end", "pinch-cancel":
		pos, pos_ok := pointer_at(host, arg)
		if !pos_ok do return true

		// SDL has no cancelled phase, so this goes in as AppKit's own cancelled magnify event.
		if command == "pinch-cancel" {
			if !script_magnify(host, 8) {
				report(
					host,
					false,
					fmt.tprintf("pinch-cancel:%s", arg),
					"no window listener to send the magnify event to",
				)
			}
			return true
		}

		push_at(host, ev_move(host, pos), 0)

		event: sdl.Event
		event.type = .PINCH_END
		if command == "pinch-begin" do event.type = .PINCH_BEGIN
		event.pinch.windowID = sdl.GetWindowID(host.window)
		event.pinch.scale = 1
		push_at(host, event, STEP_GAP)

	case "swipe":
		parts := strings.split(arg, "|", context.temp_allocator)
		if len(parts) != 2 {
			report(host, false, fmt.tprintf("swipe:%s", arg), "want target|dx")
			return true
		}

		pos, pos_ok := pointer_at(host, parts[0])
		if !pos_ok do return true

		dx, _ := strconv.parse_f32(parts[1])
		momentum_stop()
		push_at(host, ev_move(host, pos), 0)
		for _ in 0 ..< SWIPE_STEPS {
			push_at(host, ev_wheel(host, pos, {dx / SWIPE_STEPS, 0}), DRAG_STEP_GAP)
		}

	case "touch":
		pos, pos_ok := pointer_at(host, arg)
		if !pos_ok do return true

		momentum_stop()
		push_at(host, ev_finger(host, .FINGER_DOWN, pos, {}), STEP_GAP)
		push_at(host, ev_finger(host, .FINGER_UP, pos, {}), STEP_GAP)

	case "finger":
		from_pos, to_pos, ends_ok := pointer_ends(host, command, arg)
		if !ends_ok do return true

		momentum_stop()
		push_at(host, ev_finger(host, .FINGER_DOWN, from_pos, {}), STEP_GAP)
		last := from_pos
		for step_idx in 1 ..= DRAG_STEPS {
			progress := f32(step_idx) / DRAG_STEPS
			pos := from_pos + (to_pos - from_pos) * progress
			push_at(host, ev_finger(host, .FINGER_MOTION, pos, pos - last), DRAG_STEP_GAP)
			last = pos
		}
		push_at(host, ev_finger(host, .FINGER_UP, to_pos, {}), STEP_GAP)

	case "finger-hold":
		parts := strings.split(arg, "|", context.temp_allocator)
		if len(parts) != 2 {
			report(host, false, fmt.tprintf("finger-hold:%s", arg), "want target|ms")
			return true
		}

		pos, pos_ok := pointer_at(host, parts[0])
		if !pos_ok do return true

		ms, _ := strconv.parse_f64(parts[1])
		momentum_stop()
		push_at(host, ev_finger(host, .FINGER_DOWN, pos, {}), STEP_GAP)
		push_at(host, ev_finger(host, .FINGER_UP, pos, {}), ms / 1000)

	case "pen":
		pos, pos_ok := pointer_at(host, arg)
		if !pos_ok do return true

		pen_tap(host, pos)

	case "pointer-cancel":
		// macOS cancels a press by taking the window's focus mid-press, as a system alert or
		// Mission Control does; the mouse-up never comes.
		for kind in ([2]sdl.EventType{.WINDOW_FOCUS_LOST, .WINDOW_FOCUS_GAINED}) {
			event: sdl.Event
			event.type = kind
			event.window.windowID = sdl.GetWindowID(host.window)
			push_at(host, event, STEP_GAP)
		}

	case "autoclick":
		autoclick(host, arg)

	case "expect-cursor":
		got := strings.to_lower(fmt.tprint(host.out.cursor), context.temp_allocator)
		ok := got == arg
		if !ok && !cursor_known(arg) {
			got = fmt.tprintf("%s (dui has no %s cursor)", got, arg)
		}
		report(host, ok, fmt.tprintf("expect-cursor:%s", arg), got)

	case "expect-pointer":
		got := "hidden"
		if sdl.CursorVisible() do got = "shown"
		report(host, got == arg, fmt.tprintf("expect-pointer:%s", arg), got)

	case "drop-text", "drop-file", "drop-files":
		at_idx := strings.last_index_byte(arg, '@')
		if at_idx < 0 {
			report(host, false, fmt.tprintf("%s:%s", command, arg), "want data@target")
			return true
		}

		pos, pos_ok := pointer_at(host, arg[at_idx:])
		if !pos_ok do return true

		items: []string
		if command == "drop-text" {
			items = {unescape(arg[:at_idx])}
		} else {
			items = strings.split(arg[:at_idx], "|", context.temp_allocator)
		}
		push_at(host, ev_drop(host, .DROP_BEGIN, {}, ""), STEP_GAP)
		push_at(host, ev_drop(host, .DROP_POSITION, pos, ""), STEP_GAP)
		for item in items {
			if command == "drop-text" {
				push_at(host, ev_drop(host, .DROP_TEXT, pos, item), STEP_GAP)
			} else {
				path, _ := filepath.abs(item, context.temp_allocator)
				push_at(host, ev_drop(host, .DROP_FILE, pos, path), STEP_GAP)
			}
		}
		push_at(host, ev_drop(host, .DROP_COMPLETE, pos, ""), STEP_GAP)

	case "drag-over":
		parts := strings.split(arg, "|", context.temp_allocator)
		if len(parts) != 2 || (parts[0] != "text" && parts[0] != "file") {
			report(
				host,
				false,
				fmt.tprintf("drag-over:%s", arg),
				"want text|target or file|target",
			)
			return true
		}

		pos, pos_ok := pointer_at(host, parts[1])
		if !pos_ok do return true

		script_drag_over(host, parts[0], pos)

	case "drag-leave":
		script_drag_leave(host)
		push_at(host, ev_drop(host, .DROP_COMPLETE, {-1, -1}, ""), STEP_GAP)

	case "expect-drag", "expect-drag-end", "expect-drag-image", "expect-drag-types":
		script_drag_expect(host, command, arg)

	case "expect-drop-cursor":
		script_drop_cursor(host, arg)

	case "expect-drop-caret":
		step := fmt.tprintf("expect-drop-caret:%s", arg)
		parts := strings.split_n(arg, "|", 2, context.temp_allocator)
		view: Field_View
		found := false
		if len(parts) == 2 {
			view, found = find_field(host, parts[0])
		}
		if !found {
			report(host, false, step, "no such field")
			return true
		}

		got := "none"
		if view.draw.drop > 0 {
			got = fmt.tprint(view.draw.drop - 1)
		}
		report(host, got == parts[1], step, got)

	case:
		return false
	}

	script.wait_until = 0
	return true
}

@(private)
pointer_at :: proc(host: ^Sdl_Host, spec: string) -> ([2]f32, bool) {
	if spec == "@window" || spec == "window" {
		return host.ui.size / 2, true
	}

	pos, ok := target(host, spec)
	if !ok && !strings.has_prefix(spec, "@") {
		report(host, false, fmt.tprintf("target %s", spec), "not a target")
	}
	return pos, ok
}

@(private)
pointer_ends :: proc(
	host: ^Sdl_Host,
	command, arg: string,
) -> (
	from_pos, to_pos: [2]f32,
	ok: bool,
) {
	ends := strings.split(arg, ">", context.temp_allocator)
	if len(ends) != 2 {
		report(host, false, fmt.tprintf("%s:%s", command, arg), "want a>b")
		return from_pos, to_pos, false
	}

	from_pos = pointer_at(host, ends[0]) or_return
	to_pos = pointer_at(host, ends[1]) or_return
	return from_pos, to_pos, true
}

@(private)
pair :: proc(arg: string) -> ([2]f32, bool) {
	parts := strings.split(arg, "|", context.temp_allocator)
	if len(parts) != 2 do return {}, false

	x, x_ok := strconv.parse_f32(parts[0])
	y, y_ok := strconv.parse_f32(parts[1])
	return {x, y}, x_ok && y_ok
}

MOD_KEYS := [?]struct {
	mod: sdl.KeymodFlag,
	key: sdl.Keycode,
}{{.LGUI, sdl.K_LGUI}, {.LCTRL, sdl.K_LCTRL}, {.LALT, sdl.K_LALT}, {.LSHIFT, sdl.K_LSHIFT}}

@(private)
hold_mods :: proc(host: ^Sdl_Host, want: sdl.Keymod) {
	state := pointer_held
	for entry in MOD_KEYS {
		was := entry.mod in state
		now := entry.mod in want
		if was == now do continue

		if now {
			state += {entry.mod}
		} else {
			state -= {entry.mod}
		}
		push_at(host, ev_key(host, entry.key, state, now), TYPE_GAP)
	}
	pointer_held = want
	sdl.SetModState(want)
}

// Holds one extra modifier around the events pushed between the down and up calls, like sclick.
@(private)
with_mod :: proc(host: ^Sdl_Host, mod: sdl.Keymod, key: sdl.Keycode, down: bool) {
	if down {
		sdl.SetModState(pointer_held + mod)
		push_at(host, ev_key(host, key, pointer_held + mod, true), STEP_GAP)
	} else {
		push_at(host, ev_key(host, key, pointer_held, false), STEP_GAP)
		host.script.reset_mods = true
	}
}

// Points as notches of the host's wheel step (wheel_notch), which turns them back into these points.
@(private)
wheel_notches :: proc(host: ^Sdl_Host, delta: [2]f32) -> [2]f32 {
	notch := wheel_notch(&host.ui)
	if notch.x == 0 do notch.x = WHEEL_STEP
	if notch.y == 0 do notch.y = WHEEL_STEP
	return {-delta.x / notch.x, delta.y / notch.y}
}

@(private)
ev_wheel :: proc(host: ^Sdl_Host, pos: [2]f32, delta: [2]f32) -> sdl.Event {
	event: sdl.Event
	event.type = .MOUSE_WHEEL
	event.wheel.windowID = sdl.GetWindowID(host.window)
	notches := wheel_notches(host, delta)
	event.wheel.x = notches.x
	event.wheel.y = notches.y
	event.wheel.mouse_x = pos.x * window_units(host.window)
	event.wheel.mouse_y = pos.y * window_units(host.window)
	return event
}

@(private)
ev_finger :: proc(host: ^Sdl_Host, type: sdl.EventType, pos, delta: [2]f32) -> sdl.Event {
	size := host.ui.size
	event: sdl.Event
	event.type = type
	event.tfinger.windowID = sdl.GetWindowID(host.window)
	event.tfinger.touchID = TOUCH_ID
	event.tfinger.fingerID = FINGER_ID
	event.tfinger.x = pos.x / size.x
	event.tfinger.y = pos.y / size.y
	event.tfinger.dx = delta.x / size.x
	event.tfinger.dy = delta.y / size.y
	event.tfinger.pressure = 0
	if type != .FINGER_UP do event.tfinger.pressure = 1
	return event
}

@(private)
ev_drop :: proc(host: ^Sdl_Host, type: sdl.EventType, pos: [2]f32, data: string) -> sdl.Event {
	event: sdl.Event
	event.type = type
	event.drop.windowID = sdl.GetWindowID(host.window)
	event.drop.x = pos.x * window_units(host.window)
	event.drop.y = pos.y * window_units(host.window)
	if data != "" {
		data_cstring := strings.clone_to_cstring(data)
		append(&host.script.keep, data_cstring)
		event.drop.data = data_cstring
	}
	return event
}

// A pen tap as SDL delivers it: pen events, plus the mouse events SDL synthesizes for them
// unless SDL_HINT_PEN_MOUSE_EVENTS is off. PushEvent skips SDL's own synthesis, so add them here.
@(private)
pen_tap :: proc(host: ^Sdl_Host, pos: [2]f32) {
	window := sdl.GetWindowID(host.window)
	emulate := sdl.GetHintBoolean(sdl.HINT_PEN_MOUSE_EVENTS, true)

	event: sdl.Event
	event.type = .PEN_PROXIMITY_IN
	event.pproximity.windowID = window
	event.pproximity.which = PEN_ID
	push_at(host, event, 0)

	event = {}
	event.type = .PEN_MOTION
	event.pmotion.windowID = window
	event.pmotion.which = PEN_ID
	event.pmotion.x = pos.x
	event.pmotion.y = pos.y
	push_at(host, event, STEP_GAP)
	if emulate {
		move := ev_move(host, pos)
		move.motion.which = sdl.PEN_MOUSEID
		push_at(host, move, 0)
	}

	for down in ([?]bool{true, false}) {
		event = {}
		event.type = .PEN_UP
		if down do event.type = .PEN_DOWN
		event.ptouch.windowID = window
		event.ptouch.which = PEN_ID
		event.ptouch.x = pos.x
		event.ptouch.y = pos.y
		event.ptouch.down = down
		if down do event.ptouch.pen_state = {.DOWN}
		push_at(host, event, STEP_GAP)
		if emulate {
			button := ev_button(host, pos, sdl.BUTTON_LEFT, down)
			button.button.which = sdl.PEN_MOUSEID
			push_at(host, button, 0)
		}
	}

	event = {}
	event.type = .PEN_PROXIMITY_OUT
	event.pproximity.windowID = window
	event.pproximity.which = PEN_ID
	push_at(host, event, STEP_GAP)
}

// Sends N copies of one step's events straight to SDL, so one frame sees them all.
@(private)
flood :: proc(host: ^Sdl_Host, arg: string) {
	parts := strings.split_n(arg, "|", 2, context.temp_allocator)
	count, count_ok := strconv.parse_int(parts[0])
	step := fmt.tprintf("flood:%s", arg)
	if len(parts) != 2 || !count_ok || count < 1 {
		report(host, false, step, "want N|step")
		return
	}

	inner := parts[1]
	command := inner
	spec := ""
	if colon_idx := strings.index_byte(inner, ':'); colon_idx >= 0 {
		command = inner[:colon_idx]
		spec = inner[colon_idx + 1:]
	}

	events: [2]sdl.Event
	event_count := 0
	switch command {
	case "move", "hover":
		pos, pos_ok := pointer_at(host, spec)
		if !pos_ok do return

		events[0] = ev_move(host, pos)
		event_count = 1
	case "wheel", "hwheel":
		wheel := strings.split(spec, "|", context.temp_allocator)
		if len(wheel) != 2 {
			report(host, false, step, "want wheel:target|delta")
			return
		}

		pos, pos_ok := pointer_at(host, wheel[0])
		if !pos_ok do return

		delta, _ := strconv.parse_f32(wheel[1])
		wheel_delta := [2]f32{0, delta}
		if command == "hwheel" do wheel_delta = {delta, 0}

		events[0] = ev_move(host, pos)
		events[1] = ev_wheel(host, pos, wheel_delta)
		event_count = 2
	case:
		report(host, false, step, "flood takes move, hover, wheel or hwheel")
		return
	}

	for _ in 0 ..< count {
		for &event in events[:event_count] {
			_ = sdl.PushEvent(&event)
		}
	}
}

@(private)
autoclick :: proc(host: ^Sdl_Host, arg: string) {
	label := strings.trim_prefix(arg, "@")
	node, found := find_label(host.out.a11y, label)
	if !found {
		node, found = find_behind_modal(host, label)
	}
	if !found {
		report(host, false, fmt.tprintf("autoclick:%s", arg), "not found")
		return
	}

	rect := node.rect
	centre := Vec2{rect.x + rect.w / 2, rect.y + rect.h / 2}
	size := host.ui.size
	centre_visible := centre.x >= 0 && centre.y >= 0 && centre.x < size.x && centre.y < size.y
	on_screen := rect.w > 0 && rect.h > 0 && centre_visible

	hit: Id
	ui := &host.ui
	for hit_idx := len(ui.prev_hits) - 1; hit_idx >= 0; hit_idx -= 1 {
		prev_hit := ui.prev_hits[hit_idx]
		local := hit_local(ui, prev_hit, centre) or_continue
		if rect_contains(prev_hit.rect, local) {
			hit = prev_hit.id
			break
		}
	}

	if !on_screen || !is_inside(ui, hit, node.id) {
		out_printfln("autoclick: rejected %s, not the topmost element at its centre", arg)
		return
	}

	input_a11y(ui, node.id, .Press)
	wake_frame(host)
}

@(private)
cursor_known :: proc(name: string) -> bool {
	for cursor in Cursor {
		cursor_name := strings.to_lower(fmt.tprint(cursor), context.temp_allocator)
		if cursor_name == name do return true
	}
	return false
}

@(private)
momentum_tick :: proc "c" (userdata: rawptr, timer: sdl.TimerID, interval: u32) -> u32 {
	context = runtime.default_context()
	gen := u64(uintptr(userdata))
	momentum := &pointer_momentum

	sdl.LockMutex(momentum.lock)
	defer sdl.UnlockMutex(momentum.lock)
	if momentum.gen != gen || !momentum.running {
		return 0
	}

	momentum.velocity *= math.pow(f32(MOMENTUM_DECAY_PER_MS), MOMENTUM_MS)
	if abs(momentum.velocity.x) < MOMENTUM_STOP && abs(momentum.velocity.y) < MOMENTUM_STOP {
		momentum.running = false
		return 0
	}

	delta := momentum.velocity * MOMENTUM_MS / 1000
	event: sdl.Event
	event.type = .MOUSE_WHEEL
	event.wheel.windowID = momentum.window
	event.wheel.x = -delta.x / WHEEL_STEP
	event.wheel.y = delta.y / WHEEL_STEP
	event.wheel.mouse_x = momentum.pos.x
	event.wheel.mouse_y = momentum.pos.y
	_ = sdl.PushEvent(&event)
	return interval
}

// OS momentum after a trackpad pan: decaying wheel events from a timer thread, so later steps
// run while it scrolls, and a new touch stops it as the trackpad does.
@(private)
momentum_start :: proc(host: ^Sdl_Host, velocity: [2]f32) {
	momentum := &pointer_momentum
	if momentum.lock == nil {
		momentum.lock = sdl.CreateMutex()
	}

	sdl.LockMutex(momentum.lock)
	momentum.gen += 1
	momentum.velocity = velocity
	momentum.pos = host.ui.pointer.raw_pos * window_units(host.window)
	momentum.window = sdl.GetWindowID(host.window)
	momentum.running = true
	momentum.virtual = script_args.virtual
	momentum.next_at = now(host) + f64(MOMENTUM_MS) / 1000
	gen := momentum.gen
	use_virtual := momentum.virtual
	sdl.UnlockMutex(momentum.lock)

	if !use_virtual {
		_ = sdl.AddTimer(MOMENTUM_MS, momentum_tick, rawptr(uintptr(gen)))
	}
}

@(private)
momentum_virtual_tick :: proc(host: ^Sdl_Host) {
	momentum := &pointer_momentum
	if !momentum.running || !momentum.virtual do return
	current := now(host)
	if current < momentum.next_at do return

	momentum.velocity *= math.pow(f32(MOMENTUM_DECAY_PER_MS), MOMENTUM_MS)
	if abs(momentum.velocity.x) < MOMENTUM_STOP && abs(momentum.velocity.y) < MOMENTUM_STOP {
		momentum.running = false
		return
	}

	delta := momentum.velocity * MOMENTUM_MS / 1000
	event: sdl.Event
	event.type = .MOUSE_WHEEL
	event.wheel.windowID = momentum.window
	event.wheel.x = -delta.x / WHEEL_STEP
	event.wheel.y = delta.y / WHEEL_STEP
	event.wheel.mouse_x = momentum.pos.x
	event.wheel.mouse_y = momentum.pos.y
	_ = sdl.PushEvent(&event)
	momentum.next_at = max(momentum.next_at + f64(MOMENTUM_MS) / 1000, current + f64(MOMENTUM_MS) / 1000)
}

@(private)
momentum_virtual_timeout :: proc(current: f64) -> i32 {
	momentum := &pointer_momentum
	if !momentum.running || !momentum.virtual do return -1
	if current >= momentum.next_at do return 0
	return i32((momentum.next_at - current) * 1000) + 1
}

@(private)
momentum_real_running :: proc() -> bool {
	momentum := &pointer_momentum
	if momentum.lock == nil do return false

	sdl.LockMutex(momentum.lock)
	defer sdl.UnlockMutex(momentum.lock)
	return momentum.running && !momentum.virtual
}

@(private)
momentum_stop :: proc() {
	momentum := &pointer_momentum
	if momentum.lock == nil do return

	sdl.LockMutex(momentum.lock)
	momentum.gen += 1
	momentum.running = false
	// The timer may have queued more than the app has read, more so under load; the OS sends none
	// once a touch stops the glide.
	sdl.FlushEvent(.MOUSE_WHEEL)
	sdl.UnlockMutex(momentum.lock)
}

@(private)
momentum_running :: proc() -> bool {
	momentum := &pointer_momentum
	if momentum.lock == nil do return false

	sdl.LockMutex(momentum.lock)
	defer sdl.UnlockMutex(momentum.lock)
	return momentum.running
}
