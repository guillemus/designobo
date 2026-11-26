#+build !js
#+private
package doui

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import sdl "vendor/sdl3"

@(private)
Pending :: struct {
	event: sdl.Event,
	at:    f64,
}

Script :: struct {
	active:       bool,
	steps:        [dynamic]string,
	at:           int,
	queue:        [dynamic]Pending,
	wait_until:   f64,
	idle:         bool,
	idle_until:   f64,
	fails:        int,
	passes:       int,
	pending_shot: string,
	size:         [2]i32,
	keep:         [dynamic]cstring,
	pos:          [2]f32,
	reset_mods:   bool,
}

STEP_GAP :: 0.03
TYPE_GAP :: 0.01
DRAG_STEPS :: 10
DRAG_STEP_GAP :: 0.02
IDLE_SECONDS :: 3
RESIZE_SETTLE_SECONDS :: 0.1
SWEEP_HZ :: 120
SCROLLBAR_INSET :: 6

script_load :: proc(script: ^Script) {
	source := os.get_env("DOUI_DO", context.temp_allocator)

	size_spec := os.get_env("DOUI_SIZE", context.temp_allocator)
	if len(size_spec) > 0 {
		parts := strings.split(size_spec, "x", context.temp_allocator)
		if len(parts) == 2 {
			width, _ := strconv.parse_int(parts[0])
			height, _ := strconv.parse_int(parts[1])
			script.size = {i32(width), i32(height)}
		}
	}

	if len(source) == 0 do return

	script.active = true
	for part in strings.split(source, ";", context.temp_allocator) {
		step := strings.trim_space(part)
		if len(step) == 0 do continue

		append(&script.steps, strings.clone(step))
	}
}

script_free :: proc(script: ^Script) {
	for step in script.steps {
		delete(step)
	}
	delete(script.steps)
	delete(script.queue)

	for kept in script.keep {
		delete(kept)
	}
	delete(script.keep)

	if script.pending_shot != "" {
		delete(script.pending_shot)
	}
}

script_timeout :: proc(host: ^Sdl_Host) -> i32 {
	script := &host.script
	current := now(host)

	if len(script.queue) > 0 {
		until_next := i32((script.queue[0].at - current) * 1000)
		return clamp(until_next, 0, 50)
	}
	if current < script.wait_until {
		until_wait := i32((script.wait_until - current) * 1000) + 1
		return clamp(until_wait, 0, 1000)
	}
	if script.idle {
		return 20
	}
	return 0
}

@(private)
push_at :: proc(host: ^Sdl_Host, event: sdl.Event, delay: f64) {
	script := &host.script

	base := now(host)
	if len(script.queue) > 0 {
		last_pending := script.queue[len(script.queue) - 1]
		base = max(base, last_pending.at)
	}

	append(&script.queue, Pending{event, base + delay})
}

@(private)
ev_move :: proc(host: ^Sdl_Host, pos: [2]f32) -> sdl.Event {
	event: sdl.Event
	event.type = .MOUSE_MOTION
	event.motion.windowID = sdl.GetWindowID(host.window)
	event.motion.x = pos.x
	event.motion.y = pos.y
	return event
}

@(private)
ev_button :: proc(host: ^Sdl_Host, pos: [2]f32, button: u8, down: bool) -> sdl.Event {
	event: sdl.Event
	event.type = .MOUSE_BUTTON_UP
	if down {
		event.type = .MOUSE_BUTTON_DOWN
	}
	event.button.windowID = sdl.GetWindowID(host.window)
	event.button.button = button
	event.button.down = down
	event.button.clicks = 1
	event.button.x = pos.x
	event.button.y = pos.y
	return event
}

@(private)
ev_key :: proc(host: ^Sdl_Host, keycode: sdl.Keycode, keymod: sdl.Keymod, down: bool) -> sdl.Event {
	event: sdl.Event
	event.type = .KEY_UP
	if down {
		event.type = .KEY_DOWN
	}
	event.key.windowID = sdl.GetWindowID(host.window)
	event.key.key = keycode
	event.key.mod = keymod
	event.key.down = down
	return event
}

@(private)
ev_text :: proc(host: ^Sdl_Host, text: string, editing: bool) -> sdl.Event {
	ctext := strings.clone_to_cstring(text)
	append(&host.script.keep, ctext)

	event: sdl.Event
	if editing {
		event.type = .TEXT_EDITING
		event.edit.windowID = sdl.GetWindowID(host.window)
		event.edit.text = ctext
		event.edit.start = i32(strings.rune_count(text))
		event.edit.length = 0
	} else {
		event.type = .TEXT_INPUT
		event.text.windowID = sdl.GetWindowID(host.window)
		event.text.text = ctext
	}
	return event
}

@(private)
find_label :: proc(nodes: []A11y_Node, spec: string) -> (A11y_Node, bool) {
	label := spec
	want_role := ""
	if colon_idx := strings.index_byte(spec, ':'); colon_idx > 0 {
		want_role = spec[:colon_idx]
		label = spec[colon_idx + 1:]
	}

	role_matches :: proc(node: A11y_Node, want_role: string) -> bool {
		return want_role == "" || role_name(node) == want_role || role_name(node.role) == want_role
	}

	for node in nodes {
		if node.label == label && role_matches(node, want_role) && node.rect.w > 0 {
			return node, true
		}
	}

	for node in nodes {
		if strings.has_prefix(node.label, label) && role_matches(node, want_role) && node.rect.w > 0 {
			return node, true
		}
	}

	return {}, false
}

@(private)
target :: proc(host: ^Sdl_Host, spec: string) -> ([2]f32, bool) {
	if strings.has_prefix(spec, "@") {
		label := spec[1:]
		edge: u8
		dx: f32
		if edge_idx := strings.last_index_any(label, "^~"); edge_idx >= 0 {
			edge = label[edge_idx]
			dx, _ = strconv.parse_f32(label[edge_idx + 1:])
			label = label[:edge_idx]
		}

		node, ok := find_label(host.out.a11y, label)
		if !ok {
			fmt.println("FAIL target", spec, "not found")
			host.script.fails += 1
			return {}, false
		}

		rect := node.rect
		inset := min(rect.h / 2, 9)
		switch edge {
		case '^':
			return {rect.x + 3 + dx, rect.y + inset}, true
		case '~':
			return {rect.x + rect.w - 3 + dx, rect.y + rect.h - inset}, true
		}
		return {rect.x + rect.w / 2, rect.y + rect.h / 2}, true
	}

	parts := strings.split(spec, ",", context.temp_allocator)
	if len(parts) < 2 {
		return {}, false
	}

	x, _ := strconv.parse_f32(strings.trim_space(parts[0]))
	y, _ := strconv.parse_f32(strings.trim_space(parts[1]))
	return {x, y}, true
}

@(private)
parse_key :: proc(spec: string) -> (sdl.Keycode, sdl.Keymod) {
	keymod: sdl.Keymod
	keycode: sdl.Keycode

	lower_spec := strings.to_lower(spec, context.temp_allocator)
	for part in strings.split(lower_spec, "+", context.temp_allocator) {
		switch part {
		case "cmd":
			keymod += {.LGUI}
		case "mod":
			keymod += {.LGUI}
		case "word":
			keymod += {.LALT}
		case "shift":
			keymod += {.LSHIFT}
		case "alt", "opt":
			keymod += {.LALT}
		case "ctrl":
			keymod += {.LCTRL}
		case "enter", "return":
			keycode = sdl.K_RETURN
		case "esc", "escape":
			keycode = sdl.K_ESCAPE
		case "tab":
			keycode = sdl.K_TAB
		case "backspace":
			keycode = sdl.K_BACKSPACE
		case "delete":
			keycode = sdl.K_DELETE
		case "insert":
			keycode = sdl.K_INSERT
		case "top", "bottom":
			keycode = sdl.K_UP if part == "top" else sdl.K_DOWN
			keymod += {.LGUI}
		case "space":
			keycode = sdl.K_SPACE
		case "left":
			keycode = sdl.K_LEFT
		case "right":
			keycode = sdl.K_RIGHT
		case "up":
			keycode = sdl.K_UP
		case "down":
			keycode = sdl.K_DOWN
		case "home":
			keycode = sdl.K_HOME
		case "end":
			keycode = sdl.K_END
		case "pageup":
			keycode = sdl.K_PAGEUP
		case "pagedown":
			keycode = sdl.K_PAGEDOWN
		case "f10":
			keycode = sdl.K_F10
		case "menu", "application":
			keycode = sdl.K_APPLICATION
		case:
			if len(part) == 1 {
				keycode = sdl.Keycode(part[0])
			}
		}
	}
	return keycode, keymod
}

@(private)
snapshot :: proc(host: ^Sdl_Host) {
	depths := make([]int, len(host.out.a11y), context.temp_allocator)
	for node, node_idx in host.out.a11y {
		depth := 0
		if node.parent >= 0 {
			depth = depths[node.parent] + 1
		}
		depths[node_idx] = depth

		for _ in 0 ..< depth {
			fmt.print("  ")
		}
		fmt.printf("%s", role_name(node))
		if len(node.label) > 0 {
			fmt.printf(" %q", node.label)
		}
		if len(node.value) > 0 {
			fmt.printf(" value=%q", node.value)
		}
		for state in A11y_State {
			if state != .Focusable && state in node.states {
				fmt.printf(" %s", state_name(state))
			}
		}
		fmt.printfln(" @%.0f,%.0f", node.rect.x + node.rect.w / 2, node.rect.y + node.rect.h / 2)
	}
}

@(private)
check :: proc(host: ^Sdl_Host, want: string, negate: bool) {
	dump := a11y_dump(host.out.a11y, context.temp_allocator)
	found := strings.contains(dump, want)

	suffix := ""
	if negate {
		suffix = "-not"
	}

	if found != negate {
		fmt.printfln("ok   expect%s %s", suffix, want)
		host.script.passes += 1
	} else {
		fmt.printfln("FAIL expect%s %s\n%s", suffix, want, dump)
		host.script.fails += 1
	}
}

script_step :: proc(host: ^Sdl_Host) {
	script := &host.script
	current := now(host)

	if len(script.queue) > 0 {
		if script.queue[0].at <= current {
			event := script.queue[0].event
			ordered_remove(&script.queue, 0)
			_ = sdl.PushEvent(&event)
		}
		return
	}

	if script.reset_mods {
		sdl.SetModState({})
		script.reset_mods = false
	}
	if current < script.wait_until do return
	if host.out.rerun || host.ui.full_next do return

	if script.idle {
		if host.out.wake_at > 0 && current < script.idle_until do return

		script.idle = false
	}

	if script.at >= len(script.steps) {
		fmt.printfln(
			"done: %d ok, %d failed, %d frames, %d paints",
			script.passes,
			script.fails,
			host.frames,
			host.paints,
		)
		host.quit = true
		return
	}

	step := script.steps[script.at]
	script.at += 1

	command := step
	arg := ""
	if colon_idx := strings.index_byte(step, ':'); colon_idx >= 0 {
		command = step[:colon_idx]
		arg = step[colon_idx + 1:]
	}

	switch command {
	case "click", "dbl", "tpl", "sclick", "rclick", "hover", "move":
		pos, ok := target(host, arg)
		if !ok do return

		push_at(host, ev_move(host, pos), 0)
		if command == "hover" || command == "move" do return

		button: u8 = sdl.BUTTON_LEFT
		if command == "rclick" {
			button = sdl.BUTTON_RIGHT
		}

		click_count := 1
		if command == "dbl" {
			click_count = 2
		}
		if command == "tpl" {
			click_count = 3
		}

		if command == "sclick" {
			sdl.SetModState({.LSHIFT})
			push_at(host, ev_key(host, sdl.K_LSHIFT, {.LSHIFT}, true), STEP_GAP)
		}
		for _ in 0 ..< click_count {
			push_at(host, ev_button(host, pos, button, true), STEP_GAP)
			push_at(host, ev_button(host, pos, button, false), STEP_GAP)
		}
		if command == "sclick" {
			push_at(host, ev_key(host, sdl.K_LSHIFT, {}, false), STEP_GAP)
			script.reset_mods = true
		}
		script.wait_until = 0

	case "drag", "mdrag":
		ends := strings.split(arg, ">", context.temp_allocator)
		if len(ends) != 2 do return

		from, from_ok := target(host, ends[0])
		to, to_ok := target(host, ends[1])
		if !from_ok || !to_ok do return

		button: u8 = sdl.BUTTON_LEFT
		if command == "mdrag" {
			button = sdl.BUTTON_MIDDLE
		}

		push_at(host, ev_move(host, from), 0)
		push_at(host, ev_button(host, from, button, true), STEP_GAP)
		for step_idx in 1 ..= DRAG_STEPS {
			progress := f32(step_idx) / DRAG_STEPS
			push_at(host, ev_move(host, from + (to - from) * progress), DRAG_STEP_GAP)
		}
		push_at(host, ev_button(host, to, button, false), STEP_GAP)

	case "sweep":
		push_sweep(host, arg)

	case "wheel":
		parts := strings.split(arg, "|", context.temp_allocator)
		if len(parts) != 2 do return

		pos, ok := target(host, parts[0])
		if !ok do return

		delta_y, _ := strconv.parse_f32(parts[1])
		push_at(host, ev_move(host, pos), 0)

		event: sdl.Event
		event.type = .MOUSE_WHEEL
		event.wheel.windowID = sdl.GetWindowID(host.window)
		event.wheel.y = delta_y / WHEEL_STEP
		event.wheel.mouse_x = pos.x
		event.wheel.mouse_y = pos.y
		push_at(host, event, STEP_GAP)

	case "zoom":
		parts := strings.split(arg, "|", context.temp_allocator)
		if len(parts) != 2 do return

		pos, ok := target(host, parts[0])
		if !ok do return

		scale, _ := strconv.parse_f32(parts[1])
		push_at(host, ev_move(host, pos), 0)

		event: sdl.Event
		event.type = .PINCH_UPDATE
		event.pinch.windowID = sdl.GetWindowID(host.window)
		event.pinch.scale = scale
		push_at(host, event, STEP_GAP)

	case "type":
		for r in arg {
			encoded, byte_count := utf8_encode(r)
			push_at(host, ev_text(host, string(encoded[:byte_count]), false), TYPE_GAP)
		}

	case "paste":
		push_at(host, ev_text(host, arg, false), TYPE_GAP)

	case "compose":
		push_at(host, ev_text(host, arg, true), TYPE_GAP)

	case "key":
		keycode, keymod := parse_key(arg)
		push_at(host, ev_key(host, keycode, keymod, true), TYPE_GAP)
		push_at(host, ev_key(host, keycode, keymod, false), TYPE_GAP)

	case "wait":
		ms, _ := strconv.parse_int(arg)
		script.wait_until = current + f64(ms) / 1000

	case "idle":
		script.idle = true
		script.idle_until = current + IDLE_SECONDS

	case "shot":
		if script.pending_shot != "" {
			delete(script.pending_shot)
		}
		script.pending_shot = strings.clone(arg)
		host.painted = false
		wake_frame(host)

	case "snapshot":
		snapshot(host)

	case "expect":
		check(host, arg, false)

	case "expect-not":
		check(host, arg, true)

	case "clip":
		clip_set(host, unescape(arg))

	case "expect-clip":
		check_clip(host, unescape(arg))

	case "expect-sel":
		check_sel(host, arg)

	case "expect-visible", "expect-hidden":
		check_visible(host, arg, command == "expect-visible")

	case "focus":
		fmt.println("focus:", host.ui.focus)
		for node in host.out.a11y {
			if .Focused in node.states {
				fmt.printfln("focus: %s %q", role_name(node), node.label)
			}
		}

	case "log":
		fmt.println("log:", arg)

	case "motion":
		motion, _ := strconv.parse_f32(arg)
		host.ui.styles.motion = motion

	case "prefers-dark":
		host.ui.prefers_dark = arg != "off"
		wake_frame(host)

	case "size":
		parts := strings.split(arg, "x", context.temp_allocator)
		if len(parts) == 2 {
			width, _ := strconv.parse_int(parts[0])
			height, _ := strconv.parse_int(parts[1])
			_ = sdl.SetWindowSize(host.window, i32(width), i32(height))
			script.wait_until = current + RESIZE_SETTLE_SECONDS
		}

	case "a11y":
		parts := strings.split(arg, "|", context.temp_allocator)
		if len(parts) < 2 do return

		node, ok := find_label(host.out.a11y, strings.trim_prefix(parts[1], "@"))
		if !ok {
			fmt.println("FAIL a11y target", parts[1])
			script.fails += 1
			return
		}

		action: A11y_Action
		switch parts[0] {
		case "press":
			action = .Press
		case "focus":
			action = .Focus
		case "inc":
			action = .Increment
		case "dec":
			action = .Decrement
		case "set":
			action = .Set_Value
		}

		value := ""
		if len(parts) > 2 {
			value = parts[2]
		}
		input_a11y(&host.ui, node.id, action, value)
		wake_frame(host)

	case "quit":
		script.at = len(script.steps)

	case:
		fmt.println("FAIL unknown step", step)
		script.fails += 1
	}
}

@(private)
utf8_encode :: proc(r: rune) -> ([4]u8, int) {
	encoded: [4]u8
	code := u32(r)
	switch {
	case code < 0x80:
		encoded[0] = u8(code)
		return encoded, 1
	case code < 0x800:
		encoded[0] = u8(0xC0 | (code >> 6))
		encoded[1] = u8(0x80 | (code & 0x3F))
		return encoded, 2
	case code < 0x10000:
		encoded[0] = u8(0xE0 | (code >> 12))
		encoded[1] = u8(0x80 | ((code >> 6) & 0x3F))
		encoded[2] = u8(0x80 | (code & 0x3F))
		return encoded, 3
	}
	encoded[0] = u8(0xF0 | (code >> 18))
	encoded[1] = u8(0x80 | ((code >> 12) & 0x3F))
	encoded[2] = u8(0x80 | ((code >> 6) & 0x3F))
	encoded[3] = u8(0x80 | (code & 0x3F))
	return encoded, 4
}

@(private)
push_sweep :: proc(host: ^Sdl_Host, arg: string) {
	parts := strings.split(arg, "|", context.temp_allocator)
	if len(parts) != 3 {
		fmt.println("FAIL sweep wants @label|seconds|period")
		host.script.fails += 1
		return
	}

	label := strings.trim_prefix(parts[0], "@")
	area, found := find_label(host.out.a11y, label)
	if !found {
		fmt.println("FAIL sweep target", parts[0], "not found")
		host.script.fails += 1
		return
	}

	seconds, _ := strconv.parse_f32(parts[1])
	period, _ := strconv.parse_f32(parts[2])

	track_x := area.rect.x + area.rect.w - SCROLLBAR_INSET
	track_top := area.rect.y + 12
	track_bottom := area.rect.y + area.rect.h - 12
	track_span := track_bottom - track_top

	start := [2]f32{track_x, track_top}
	push_at(host, ev_move(host, start), 0)
	push_at(host, ev_button(host, start, sdl.BUTTON_LEFT, true), STEP_GAP)

	move_count := int(seconds * SWEEP_HZ)
	pos := start
	for move_idx in 1 ..= move_count {
		elapsed := f32(move_idx) / SWEEP_HZ
		cycles := elapsed / period
		phase := cycles - f32(int(cycles))
		triangle := phase * 2
		if phase > 0.5 {
			triangle = 2 - phase * 2
		}
		pos = {track_x, track_top + track_span * triangle}
		push_at(host, ev_move(host, pos), 1.0 / SWEEP_HZ)
	}

	push_at(host, ev_button(host, pos, sdl.BUTTON_LEFT, false), STEP_GAP)
}

@(private)
unescape :: proc(text: string) -> string {
	builder := strings.builder_make(context.temp_allocator)
	for i := 0; i < len(text); i += 1 {
		if text[i] != '\\' || i + 1 >= len(text) {
			strings.write_byte(&builder, text[i])
			continue
		}
		i += 1
		switch text[i] {
		case 'n':
			strings.write_byte(&builder, '\n')
		case 't':
			strings.write_byte(&builder, '\t')
		case 'r':
			strings.write_byte(&builder, '\r')
		case:
			strings.write_byte(&builder, text[i])
		}
	}
	return strings.to_string(builder)
}

@(private)
report :: proc(host: ^Sdl_Host, ok: bool, step: string, got: string) {
	if ok {
		fmt.printfln("ok   %s", step)
		host.script.passes += 1
	} else {
		fmt.printfln("FAIL %s, got %q", step, got)
		host.script.fails += 1
	}
}

@(private)
check_clip :: proc(host: ^Sdl_Host, want: string) {
	got := clip_get(host, context.temp_allocator)

	ok := got == want
	switch {
	case strings.has_prefix(want, "*"):
		ok = strings.has_suffix(got, want[1:])
	case strings.has_suffix(want, "*"):
		ok = strings.has_prefix(got, want[:len(want) - 1])
	}
	report(host, ok, fmt.tprintf("expect-clip %q", want), got)
}

@(private)
check_sel :: proc(host: ^Sdl_Host, arg: string) {
	parts := strings.split(arg, "|", context.temp_allocator)
	step := fmt.tprintf("expect-sel %s", arg)
	if len(parts) != 2 {
		report(host, false, step, "bad step")
		return
	}

	node, found := find_label(host.out.a11y, strings.trim_prefix(parts[0], "@"))
	if !found {
		report(host, false, step, "no such node")
		return
	}

	lo, hi := int(node.sel_start), int(node.sel_end)
	for &ui_node in host.ui.nodes {
		if ui_node.id == node.id && ui_node.kind == .Text && !ui_node.selectable {
			lo, hi = int(ui_node.sel_lo), int(ui_node.sel_hi)
		}
	}
	got := fmt.tprintf("%d,%d", lo, hi)

	ok := false
	switch parts[1] {
	case "none":
		ok = lo == hi
	case "+":
		ok = hi > lo
	case:
		want := strings.split(parts[1], ",", context.temp_allocator)
		if len(want) == 2 {
			want_lo, _ := strconv.parse_int(want[0])
			want_hi, _ := strconv.parse_int(want[1])
			ok = (want[0] == "*" || want_lo == lo) && (want[1] == "*" || want[1] == "+" && hi > lo || want_hi == hi)
		}
	}
	report(host, ok, step, got)
}

@(private)
check_visible :: proc(host: ^Sdl_Host, spec: string, want_visible: bool) {
	nodes := host.out.a11y
	label := strings.trim_prefix(spec, "@")
	visible := false
	if node, found := find_label(nodes, label); found {
		visible = true
		rect := node.rect
		window := host.ui.size
		if rect.y + rect.h <= 0 || rect.y >= window.y {
			visible = false
		}

		parent := node.parent
		for parent >= 0 {
			ancestor := nodes[parent]
			if ancestor.role == .Scroll_Area {
				outer := ancestor.rect
				if rect.y + rect.h <= outer.y || rect.y >= outer.y + outer.h {
					visible = false
				}
			}
			parent = ancestor.parent
		}
	}

	step := fmt.tprintf("expect-%s %s", want_visible ? "visible" : "hidden", spec)
	report(host, visible == want_visible, step, visible ? "visible" : "hidden")
}
