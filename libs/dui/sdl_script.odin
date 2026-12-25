#+build !js
#+private
package dui

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import sdl "libs/sdl3"

@(private)
Pending :: struct {
	event: sdl.Event,
	at:    f64,
}

Script :: struct {
	active:           bool,
	steps:            [dynamic]string,
	at:               int,
	queue:            [dynamic]Pending,
	wait_until:       f64,
	pick_until:       f64,
	idle:             bool,
	idle_until:       f64,
	// The seconds an idle step asked for, 0 for the waits dui adds itself.
	idle_asked:       f64,
	// SDL ticks until which an idle past its limit still waits for glyphs and images being drawn.
	drawing_until:    u64,
	fails:            int,
	passes:           int,
	pending_shot:     string,
	size:             [2]i32,
	keep:             [dynamic]cstring,
	pos:              [2]f32,
	reset_mods:       bool,
	native_open:      string,
	activates:        bool,
	insert_at:        int,
	real_until:       u64,
	// The virtual clock's time, and when it last skipped, in SDL ticks.
	clock:            f64,
	skipped_at:       u64,
	// Before this (SDL ticks) the virtual clock doesn't skip: a step waits on the OS.
	hold_until:       u64,
	record:           Record,
	// The steps ran out and Script_Hooks.done was called; script_run adds more.
	ended:            bool,
	fails_seen:       int,
	aimed:            bool,
	needs_each_paint: bool,
}

STEP_GAP :: 0.03
TYPE_GAP :: 0.01
DRAG_STEPS :: 10
DRAG_STEP_GAP :: 0.02
IDLE_SECONDS :: 3
IDLE_DRAWING_SECONDS :: 20
RESIZE_SETTLE_SECONDS :: 0.1
SWEEP_HZ :: 120
VIRTUAL_FRAME_MS :: i32(16)
SCROLLBAR_INSET :: 6

// Builds with -define:DUI_TEST=true compile in the harness; it runs when the app is started
// with --dui-do=STEPS. Other builds leave it out.
DUI_TEST :: #config(DUI_TEST, false)

// The harness setup from the command line: --dui-do=STEPS (or @file, steps a line each or ; apart),
// --dui-size=WxH, --dui-pasteboard=NAME
// (a named pasteboard that outlives the app), --dui-state=DIR (the saved state folder), --dui-show,
// --dui-hz=N (frames per second, as Config.hz), --dui-clock=virtual (see script_skip_ms).
Script_Args :: struct {
	steps:      string,
	size:       string,
	pasteboard: string,
	state:      string,
	show:       bool,
	hz:         f64,
	virtual:    bool,
	no_gpu:     bool,
	// Draw on a device that does nothing (gpu_metal_null_darwin.odin).
	null_gpu:   bool,
}

script_args: Script_Args

script_parse_args :: proc() {
	for arg in os.args[1:] {
		name, _, value := strings.partition(arg, "=")
		switch name {
		case "--dui-do":
			script_args.steps = value
		case "--dui-size":
			script_args.size = value
		case "--dui-pasteboard":
			script_args.pasteboard = value
		case "--dui-state":
			script_args.state = value
		case "--dui-no-gpu":
			script_args.no_gpu = true
		case "--dui-show":
			script_args.show = true
		case "--dui-hz":
			script_args.hz, _ = strconv.parse_f64(value)
		case "--dui-clock":
			script_args.virtual = value == "virtual"
		}
	}
}

// Keep this list shared with tests/behaviours.nu. A new step runs rendered until it
// has been checked against the native run.
script_no_gpu_ok :: proc(script: ^Script, config: Config) -> bool {
	if !script.active ||
	   script_args.show ||
	   !script_args.virtual ||
	   config.own_fonts ||
	   config.gpu_setup != nil ||
	   config.on_rendered != nil ||
	   config.image_source != nil ||
	   config.draw_host != nil {
		out_println("FAIL --dui-no-gpu needs a hidden virtual-clock script without GPU callbacks")
		return false
	}
	step_loop: for step in script.steps {
		command, _, _ := strings.partition(step, ":")
		allowed := #load("sdl_script_no_gpu.txt", string)
		for name in strings.fields_iterator(&allowed) {
			if command == name do continue step_loop
		}
		out_println("FAIL step needs a rendered run:", step)
		return false
	}
	return true
}

script_load :: proc(script: ^Script) {
	source := script_args.steps
	if strings.has_prefix(source, "@") {
		file_bytes, err := os.read_entire_file(source[1:], context.temp_allocator)
		if err != nil {
			out_println("FAIL can't read the steps in", source[1:])
			script.fails += 1
		}
		source, _ = strings.replace_all(string(file_bytes), "\n", ";", context.temp_allocator)
	}

	size_spec := script_args.size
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
	layout_shifted_hook = keys_shifted
	palette_watch()
	script_add(script, source)
	when ODIN_OS == .Darwin {
		secure_input_hook = keys_secure_hold
		keys_secure_claim(script)
	}
}

idle_seconds :: proc() -> f64 {
	return script_hooks.idle_max if script_hooks.idle_max > 0 else IDLE_SECONDS
}

// Adds steps, ; apart.
script_add :: proc(script: ^Script, source: string) {
	for part in strings.split(source, ";", context.temp_allocator) {
		step := strings.trim_space(part)
		if len(step) == 0 do continue

		name := step
		if colon := strings.index_byte(step, ':'); colon >= 0 do name = step[:colon]
		switch name {
		case "expect-hue",
		     "expect-contrast",
		     "expect-frames",
		     "expect-paints",
		     "expect-frame-ms",
		     "expect-paint",
		     "frames",
		     "paints",
		     "textures-mark",
		     "expect-textures",
		     "record",
		     "window",
		     "resizelive",
		     "gpu":
			script.needs_each_paint = true
		}
		append(&script.steps, strings.clone(step))
	}
	script.ended = false
}

// The harness's output: to Script_Hooks.print, else stdout.
out_text :: proc(text: string) {
	if script_hooks.print != nil {
		script_hooks.print(text)
	} else {
		_, _ = os.write_string(os.stdout, text)
	}
}

out_println :: proc(args: ..any) {
	out_text(fmt.tprintln(..args))
}

out_printfln :: proc(format: string, args: ..any) {
	out_text(fmt.tprintfln(format, ..args))
}

out_printf :: proc(format: string, args: ..any) {
	out_text(fmt.tprintf(format, ..args))
}

out_print :: proc(args: ..any) {
	out_text(fmt.tprint(..args))
}

// The folder of the file the next panel-pick picks, ending in a slash, or "" when none does. A
// shown remote open panel ignores setDirectoryURL, so scripts start it there, as if the user
// was there last.
script_panel_folder :: proc(script: ^Script) -> string {
	if !script.active do return ""

	next_step_idx := min(script.at, len(script.steps))
	for step in script.steps[next_step_idx:] {
		name, _, arg := strings.partition(step, ":")
		if name != "panel-pick" || !strings.contains(arg, "/") do continue

		paths := strings.split(arg, "|", context.temp_allocator)
		first_path := paths[0]
		full, _ := filepath.abs(first_path, context.temp_allocator)
		dir, _ := os.split_path(full)
		trimmed_dir := strings.trim_right(dir, "/")
		return strings.concatenate({trimmed_dir, "/"}, context.temp_allocator)
	}
	return ""
}

script_free :: proc(script: ^Script) {
	record_stop(script)
	script_app_exit(script)
	for step in script.steps {
		delete(step)
	}
	delete(script.steps)
	delete(script.queue)

	for kept in script.keep {
		delete(kept)
	}
	delete(script.keep)
	script_clip_close()
	delete(script.record.caption)
	for text in script.record.ticker {
		delete(text)
	}

	if script.pending_shot != "" {
		delete(script.pending_shot)
	}
}

script_timeout :: proc(host: ^Sdl_Host) -> i32 {
	script := &host.script
	current := now(host)
	mom_wait := momentum_virtual_timeout(current)
	clamp_mom :: proc(wait, mom: i32) -> i32 {
		if mom < 0 do return wait
		if wait < 0 do return mom
		return min(wait, mom)
	}

	if len(script.queue) > 0 {
		if script.queue[0].at <= current do return 0

		until_next := i32((script.queue[0].at - current) * 1000) + 1
		return clamp_mom(min(until_next, 50), mom_wait)
	}
	if script.ended && script.at >= len(script.steps) do return -1
	if script.real_until > 0 do return 10
	if script.record.on do return 0
	if current < script.wait_until {
		until_wait := i32((script.wait_until - current) * 1000) + 1
		return clamp_mom(clamp(until_wait, 0, 1000), mom_wait)
	}
	if script.idle {
		// Waiting out the app's timers can skip to them; a poll for a step about to run can't.
		if !script_args.virtual || !script_busy(host) || script_hooks_outside(host) do return clamp_mom(20, mom_wait)

		return clamp_mom(clamp(i32((script.idle_until - current) * 1000) + 1, 1, 1000), mom_wait)
	}

	return 0
}

// With --dui-clock=virtual the app's clock skips what the loop would sleep for instead of sleeping:
// step gaps, wait:, idle, the app's timers and animations, so a run takes as long as its frames.
// Waits on the OS, other processes, threads, a recording or the app's busy hook stay real. The
// milliseconds to skip, or 0 to wait as usual.
script_skip_ms :: proc(host: ^Sdl_Host, timeout: i32) -> i32 {
	script := &host.script
	if !script_args.virtual || !script.active do return 0
	if script.ended && script.at >= len(script.steps) do return 0
	if sdl.GetTicksNS() < script.hold_until || script_waits_outside(host) do return 0
	if host.out.rerun || host.more_frames || host.win.gpu.held do return 0
	if !host.out.next_frame do return max(timeout, 0)

	// An animation's next frame comes a 60 Hz frame later on the app's clock, on any display.
	skip := VIRTUAL_FRAME_MS
	if script_wait := script_timeout(host); script_wait >= 0 do skip = min(skip, script_wait)
	if host.out.wake_at > 0 do skip = min(skip, i32((host.out.wake_at - now(host)) * 1000) + 1)
	return max(skip, 0)
}

// Waiting on another process, a thread or a recording, which take real time.
@(private = "file")
script_waits_outside :: proc(host: ^Sdl_Host) -> bool {
	script := &host.script
	if script.record.on || script.real_until > 0 do return true
	if len(host.windows) > 0 do return true

	return momentum_real_running() || script_hooks_outside(host)
}

// The most of one loop's work that counts on the virtual clock while waiting on something outside
// the app: a busy machine stretches frames, and time limits such as the scroll latch mustn't lapse.
STALL_ALLOWANCE :: 0.05

// Seconds without a skip after which real time counts too, as for a GPU region that always draws.
STUCK_SECONDS :: 0.5

// The virtual clock stands still during a loop, and what a loop really took counts only while the
// script waits on something outside the app, so every run of a script sees the same times.
script_loop_end :: proc(host: ^Sdl_Host, start, waited: u64) {
	when !DUI_TEST do return
	script := &host.script
	if !script_args.virtual || !script.active || script.record.on do return

	ticks := sdl.GetTicksNS()
	// The clock skips what a step holds for the OS once the hold is over. The renderer's backlog
	// (rasters, uploads) ends by itself, in more frames on a busy machine: it isn't stuck.
	backlog := host.more_frames
	if script.skipped_at == 0 || ticks < script.hold_until || backlog do script.skipped_at = ticks
	stuck := f64(ticks - script.skipped_at) / NS_PER_SECOND > STUCK_SECONDS
	if !stuck && !script_waits_outside(host) do return

	busy := f64(ticks - start - waited) / NS_PER_SECOND
	script.clock += f64(waited) / NS_PER_SECOND + min(busy, STALL_ALLOWANCE)
}

script_skip :: proc(host: ^Sdl_Host, ms: i32) {
	host.script.clock += f64(ms) / 1000
	host.script.skipped_at = sdl.GetTicksNS()
}

// Waits before the next step for the OS or another process to catch up, in real time.
script_settle :: proc(host: ^Sdl_Host, seconds: f64) {
	host.script.wait_until = now(host) + seconds
	host.script.hold_until = sdl.GetTicksNS() + u64(seconds * NS_PER_SECOND)
}

// Seconds since the app started on the real clock, for deadlines on the OS.
real_now :: proc(host: ^Sdl_Host) -> f64 {
	return f64(sdl.GetTicksNS() - host.start) / NS_PER_SECOND
}

// Nobody looks at what the next frame paints, so a hidden run may leave it out.
script_unseen :: proc(host: ^Sdl_Host) -> bool {
	if host.config.on_rendered == nil do return true

	return script_hooks.unseen != nil && script_hooks.unseen(&host.ui, host.data)
}

// The app waits on something a virtual clock can't skip.
script_hooks_outside :: proc(host: ^Sdl_Host) -> bool {
	if script_hooks.outside != nil do return script_hooks.outside(&host.ui, host.data)

	return script_hooks.busy != nil && script_hooks.busy(&host.ui, host.data)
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
	at := pos * window_units(host.window)
	event.motion.x = at.x
	event.motion.y = at.y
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
	at := pos * window_units(host.window)
	event.button.x = at.x
	event.button.y = at.y
	return event
}

@(private)
ev_key :: proc(
	host: ^Sdl_Host,
	keycode: sdl.Keycode,
	keymod: sdl.Keymod,
	down: bool,
) -> sdl.Event {
	event: sdl.Event
	event.type = .KEY_UP
	if down {
		event.type = .KEY_DOWN
	}
	event.key.windowID = sdl.GetWindowID(host.window)
	event.key.key = keycode
	event.key.scancode = keys_scancode(keycode)
	event.key.mod = keymod + script_keys_state.locks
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
		if want_role == "cell" && node.role == .Grid_Cell {
			return true
		}
		return want_role == "" || role_name(node) == want_role || role_name(node.role) == want_role
	}

	for node in nodes {
		if node.label == label && role_matches(node, want_role) && node.rect.w > 0 {
			return node, true
		}
	}

	for node in nodes {
		if strings.has_prefix(node.label, label) &&
		   role_matches(node, want_role) &&
		   node.rect.w > 0 {
			return node, true
		}
	}

	// Nodes scrolled or clipped out of view are still in the tree, with zero size.
	for node in nodes {
		if strings.has_prefix(node.label, label) && role_matches(node, want_role) {
			return node, true
		}
	}

	return {}, false
}

// A modal hides the rest of the window from AT, but the pointer still reaches it: steps that aim
// at or read the state of an element behind a modal find it in the layout.
@(private)
find_behind_modal :: proc(host: ^Sdl_Host, spec: string) -> (A11y_Node, bool) {
	ui := &host.ui
	if ui.a11y_modal <= 0 do return {}, false

	label := spec
	if colon_idx := strings.index_byte(spec, ':'); colon_idx > 0 {
		label = spec[colon_idx + 1:]
	}
	modal := ui.nodes[ui.a11y_modal]
	for &node, node_idx in ui.nodes {
		a11y_lbl := node_a11y_label(ui, &node)
		if a11y_lbl != label || node.id == 0 do continue
		if i32(node_idx) >= ui.a11y_modal && i32(node_idx) <= modal.end do continue

		clip := ui.full_clip
		if prev, ok := prev_get(ui, node.id); ok do clip = prev.clip
		clipped_rect := rect_intersect(node_rect(&node), clip)
		behind := A11y_Node {
			id    = node.id,
			role  = node_role(ui, &node),
			label = a11y_lbl,
			rect  = clipped_rect,
		}
		return behind, true
	}
	return {}, false
}

@(private)
target :: proc(host: ^Sdl_Host, spec: string) -> ([2]f32, bool) {
	if strings.has_prefix(spec, "@") {
		label := spec[1:]
		edge: u8
		dx, dy: f32
		if edge_idx := strings.last_index_any(label, "^~"); edge_idx >= 0 {
			rest := label[edge_idx + 1:]
			if label[edge_idx] == '^' && len(rest) > 1 && (rest[0] == 'c' || rest[0] == 'a') {
				return text_offset_point(host, label[:edge_idx], rest[1:], rest[0] == 'a', spec)
			}
			edge = label[edge_idx]
			offset := label[edge_idx + 1:]
			if y_idx := strings.index_any(offset[min(1, len(offset)):], "+-"); y_idx >= 0 {
				dy, _ = strconv.parse_f32(offset[y_idx + 1:])
				offset = offset[:y_idx + 1]
			}
			dx, _ = strconv.parse_f32(offset)
			label = label[:edge_idx]
		}

		node: A11y_Node
		ok := false
		if script_hooks.find != nil {
			node.rect, ok = script_hooks.find(&host.ui, host.data, label)
		}
		if !ok {
			node, ok = find_label(host.out.a11y, label)
		}
		if !ok {
			node, ok = find_behind_modal(host, label)
		}
		if !ok {
			node, ok = find_app_target(host, label)
		}
		if !ok {
			out_println("FAIL target", spec, "not found")
			host.script.fails += 1
			return {}, false
		}

		rect := node.rect
		inset := min(rect.h / 2, 9)
		switch edge {
		case '^':
			return {rect.x + 3 + dx, rect.y + inset + dy}, true
		case '~':
			return {rect.x + rect.w - 3 + dx, rect.y + rect.h - inset + dy}, true
		}
		return {rect.x + rect.w / 2, rect.y + rect.h / 2}, true
	}

	parts := strings.split(spec, ",", context.temp_allocator)
	if len(parts) < 2 do return {}, false

	x, _ := strconv.parse_f32(strings.trim_space(parts[0]))
	y, _ := strconv.parse_f32(strings.trim_space(parts[1]))
	return {x, y}, true
}

@(private)
parse_key :: proc(spec: string, platform := Platform.Mac) -> (sdl.Keycode, sdl.Keymod, bool) {
	keymod: sdl.Keymod
	keycode: sdl.Keycode

	lower_spec := strings.to_lower(spec, context.temp_allocator)
	for part in strings.split(lower_spec, "+", context.temp_allocator) {
		switch part {
		case "cmd":
			keymod += {.LGUI}
		case "mod":
			if platform == .Mac {
				keymod += {.LGUI}
			} else {
				keymod += {.LCTRL}
			}
		case "word":
			if platform == .Mac {
				keymod += {.LALT}
			} else {
				keymod += {.LCTRL}
			}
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
			if platform == .Mac {
				keycode = part == "top" ? sdl.K_UP : sdl.K_DOWN
				keymod += {.LGUI}
			} else {
				keycode = part == "top" ? sdl.K_HOME : sdl.K_END
				keymod += {.LCTRL}
			}
		case "line-start", "line-end":
			if platform == .Mac {
				keycode = part == "line-start" ? sdl.K_LEFT : sdl.K_RIGHT
				keymod += {.LGUI}
			} else {
				keycode = part == "line-start" ? sdl.K_HOME : sdl.K_END
			}
		case "rename":
			keycode = platform == .Mac ? sdl.K_RETURN : sdl.K_F2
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
		case "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12":
			number, _ := strconv.parse_int(part[1:])
			keycode = sdl.K_F1 + sdl.Keycode(number - 1)
		case "kp1", "kp2", "kp3", "kp4", "kp5", "kp6", "kp7", "kp8", "kp9":
			keycode = sdl.K_KP_1 + sdl.Keycode(part[2] - '1')
		case "kp0":
			keycode = sdl.K_KP_0
		case "kpenter":
			keycode = sdl.K_KP_ENTER
		case "menu", "application":
			keycode = sdl.K_APPLICATION
		case:
			if len(part) != 1 do return keycode, keymod, false

			keycode = sdl.Keycode(part[0])
		}
	}
	return keycode, keymod, true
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
			out_print("  ")
		}
		out_printf("%s", role_name(node))
		if len(node.label) > 0 {
			out_printf(" %q", node.label)
		}
		if len(node.value) > 0 {
			out_printf(" value=%q", node.value)
		}
		for state in A11y_State {
			if state != .Focusable && state in node.states {
				out_printf(" %s", state_name(state))
			}
		}
		out_printfln(" @%.0f,%.0f", node.rect.x + node.rect.w / 2, node.rect.y + node.rect.h / 2)
	}
	snapshot_app_targets(host)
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
		out_printfln("ok   expect%s %s", suffix, want)
		host.script.passes += 1
	} else {
		out_printfln("FAIL expect%s %s\n%s", suffix, want, dump)
		host.script.fails += 1
	}
}

script_step :: proc(host: ^Sdl_Host) {
	script := &host.script
	if script_hooks.fail_fast && script.fails > script.fails_seen {
		script.at = len(script.steps)
		clear(&script.queue)
	}
	script.fails_seen = script.fails
	if script.ended && script.at >= len(script.steps) do return

	current := now(host)
	momentum_virtual_tick(host)
	// Each frame of a recording is drawn, for the video and to move its clock on.
	if script.record.on do host.win.painted = false

	if len(script.queue) > 0 {
		if script.queue[0].at <= current {
			event := script.queue[0].event
			// A late, slow frame would bunch the fingers up and fake a fast fling.
			#partial switch event.type {
			case .FINGER_DOWN, .FINGER_MOTION, .FINGER_UP:
				event.tfinger.timestamp = host.start + u64(script.queue[0].at * NS_PER_SECOND)
			}
			ordered_remove(&script.queue, 0)
			_ = sdl.PushEvent(&event)
		}
		return
	}

	if script.reset_mods {
		sdl.SetModState(pointer_held)
		script.reset_mods = false
	}
	if script.real_until > 0 {
		if sdl.GetTicksNS() < script.real_until do return

		script.real_until = 0
	}
	if current < script.wait_until do return
	if host.out.rerun || host.ui.full_next do return

	if script.idle {
		if script_busy(host) && current < script.idle_until do return
		// A slow machine draws text over many frames, and pictures once decoded on another
		// thread; a shot then would miss some.
		if host.win.gpu.partial || image_cache_loading(&host.win.gpu.images) {
			ticks := sdl.GetTicksNS()
			if script.drawing_until == 0 {
				script.drawing_until = ticks + u64(IDLE_DRAWING_SECONDS * NS_PER_SECOND)
			}
			if ticks < script.drawing_until do return
		}

		// Said in words: how long it took doesn't tell, as the virtual clock skips the wait.
		if script.idle_asked > 0 && script_busy(host) {
			out_printfln("idle: still busy after %v s", script.idle_asked)
		}
		script.drawing_until = 0
		script.idle = false
		script.idle_asked = 0
	}

	if script.at >= len(script.steps) {
		// A recording goes on across the batches script_run gives.
		if script_hooks.done == nil && record_tail(host) do return

		out_printfln(
			"done: %d ok, %d failed, %d frames, %d paints",
			script.passes,
			script.fails,
			host.frames,
			host.paints,
		)
		if script_hooks.done != nil {
			script.ended = true
			script_hooks.done(&host.ui, host.data)
			return
		}
		host.quit = true
		return
	}

	if script.at == 0 && !script_app_focused(host) do return

	step := script.steps[script.at]
	command := step
	arg := ""
	if colon_idx := strings.index_byte(step, ':'); colon_idx >= 0 {
		command = step[:colon_idx]
		arg = step[colon_idx + 1:]
	}

	if script_hooks.aim_wait > 0 && !script.aimed && strings.contains(arg, "@") {
		script.aimed = true
		script.idle = true
		script.idle_until = current + script_hooks.aim_wait
		return
	}
	script.aimed = false

	script.at += 1
	script.insert_at = script.at
	record_step(host, step)
	if script_hooks.on_step != nil do script_hooks.on_step(&host.ui, host.data, script.at - 1, step)

	if script_app_step(host, command, arg) do return
	// Steps added by script_run come too late to open the app with a window.
	if windowless && script_step_native(command, arg) {
		report(host, false, step, "needs a window: run with --dui-show, or start with this step")
		return
	}

	switch command {
	case "click", "dbl", "tpl", "sclick", "rclick", "hover", "move":
		pos, ok := target(host, arg)
		if !ok do return

		if command != "hover" && command != "move" do record_travel(host, pos)
		push_at(host, ev_move(host, pos), 0)
		if command == "hover" || command == "move" do return

		// Touching the trackpad to click ends a flick's momentum.
		momentum_stop()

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

		record_travel(host, from)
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
		// wheel:target|dy[|dx]
		parts := strings.split(arg, "|", context.temp_allocator)
		if len(parts) != 2 && len(parts) != 3 do return

		pos, ok := target(host, parts[0])
		if !ok do return

		delta_y, _ := strconv.parse_f32(parts[1])
		delta_x: f32
		if len(parts) == 3 do delta_x, _ = strconv.parse_f32(parts[2])
		push_at(host, ev_move(host, pos), 0)

		event: sdl.Event
		event.type = .MOUSE_WHEEL
		event.wheel.windowID = sdl.GetWindowID(host.window)
		notches := wheel_notches(host, {delta_x, delta_y})
		event.wheel.x = notches.x
		event.wheel.y = notches.y
		at := pos * window_units(host.window)
		event.wheel.mouse_x = at.x
		event.wheel.mouse_y = at.y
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
			char_text := string(encoded[:byte_count])
			push_at(host, ev_text(host, char_text, false), TYPE_GAP)
		}

	case "paste":
		push_at(host, ev_text(host, arg, false), TYPE_GAP)

	case "compose":
		push_at(host, ev_text(host, arg, true), TYPE_GAP)

	case "key":
		if native_menu_key(host, arg) do return

		keycode, keymod, ok := parse_key(arg, host.ui.host.platform)
		if !ok {
			out_println("FAIL unknown key", arg)
			script.fails += 1
			return
		}
		push_at(host, ev_key(host, keycode, keymod, true), TYPE_GAP)
		push_at(host, ev_key(host, keycode, keymod, false), TYPE_GAP)
		ups := make([dynamic]sdl.Event, context.temp_allocator)
		mods_up(host, keymod, &ups)
		for up in ups do push_at(host, up, 0)

	case "wait":
		ms, _ := strconv.parse_int(arg)
		script.wait_until = current + f64(ms) / 1000

	case "idle":
		seconds := idle_seconds()
		if arg != "" do seconds, _ = strconv.parse_f64(arg)
		script.idle = true
		script.idle_until = current + seconds
		script.idle_asked = seconds

	case "shot":
		if script.pending_shot != "" {
			delete(script.pending_shot)
		}
		script.pending_shot = strings.clone(arg)
		host.win.painted = false
		wake_frame(host)

	case "snapshot":
		snapshot(host)

	case "expect":
		check(host, arg, false)

	case "expect-not":
		check(host, arg, true)

	case "clip":
		clip_write_string(unescape(arg))

	case "expect-clip":
		check_clip(host, unescape(arg))

	case "expect-sel":
		check_sel(host, arg)

	case "expect-visible", "expect-hidden":
		check_visible(host, arg, command == "expect-visible")

	case "focus":
		out_println("focus:", host.ui.focus)
		for node in host.out.a11y {
			if .Focused in node.states {
				out_printfln("focus: %s %q", role_name(node), node.label)
			}
		}

	case "log":
		out_println("log:", arg)
		record_log(host, arg)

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
			size := to_units({i32(width), i32(height)}, window_units(host.window))
			_ = sdl.SetWindowSize(host.window, size.x, size.y)
			script_settle(host, RESIZE_SETTLE_SECONDS)
		}

	case "a11y":
		parts := strings.split(arg, "|", context.temp_allocator)
		if len(parts) < 2 do return

		label := strings.trim_prefix(parts[1], "@")
		node: A11y_Node
		ok := false
		if script_hooks.find != nil {
			node.rect, ok = script_hooks.find(&host.ui, host.data, label)
		}
		if !ok {
			node, ok = find_label(host.out.a11y, label)
		}
		if !ok {
			// An AT can hold a stale reference to a node it no longer sees; dui must refuse it.
			node.id, ok = hidden_target(host, label)
		}
		if !ok {
			out_println("FAIL a11y target", parts[1])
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
		case "menu":
			action = .Show_Menu
		case "select":
			action = .Select
		case "insert":
			action = .Insert
		case "scroll":
			action = .Scroll_Into_View
		case "expand":
			action = .Expand
		case "collapse":
			action = .Collapse
		case "cancel":
			action = .Cancel
		case "confirm":
			action = .Confirm
		case "custom":
			action = .Custom
		case:
			out_println("FAIL unknown a11y action", parts[0])
			script.fails += 1
			return
		}

		value := ""
		if len(parts) > 2 {
			value = parts[2]
		}
		input_a11y(&host.ui, node.id, action, value)
		wake_frame(host)

	case "platform":
		switch arg {
		case "mac":
			host.ui.host.platform = .Mac
		case "windows", "win":
			host.ui.host.platform = .Windows
		case "linux":
			host.ui.host.platform = .Linux
		case:
			out_println("FAIL unknown platform", arg)
			script.fails += 1
		}
		for extra in host.windows {
			extra.ui.host.platform = host.ui.host.platform
		}
		wake_frame(host)

	case "quit":
		script.at = len(script.steps)

	case:
		for family in SCRIPT_FAMILIES {
			if family(host, command, arg) do return
		}
		out_println("FAIL unknown step", step)
		script.fails += 1
	}
}

// Each family handles its own steps and returns false for the ones it doesn't know.
@(private)
SCRIPT_FAMILIES := [?]proc(host: ^Sdl_Host, command, arg: string) -> bool {
	script_pointer,
	script_keys,
	script_layout,
	script_text,
	script_access,
	script_display,
	script_app,
	script_record,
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
		out_println("FAIL sweep wants @label|seconds|period")
		host.script.fails += 1
		return
	}

	label := strings.trim_prefix(parts[0], "@")
	area, found := find_label(host.out.a11y, label)
	if !found {
		out_println("FAIL sweep target", parts[0], "not found")
		host.script.fails += 1
		return
	}

	seconds, _ := strconv.parse_f32(parts[1])
	period, _ := strconv.parse_f32(parts[2])

	// Classic Windows bars have an arrow button at each end of the track.
	ends: f32 = 12
	if host.ui.host.platform == .Windows && scrollbars_always(&host.ui) {
		ends += host.ui.styles.scrollbar.track_width
	}
	track_x := area.rect.x + area.rect.w - SCROLLBAR_INSET
	track_top := area.rect.y + ends
	track_bottom := area.rect.y + area.rect.h - ends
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
		out_printfln("ok   %s", step)
		host.script.passes += 1
	} else {
		out_printfln("FAIL %s, got %q", step, got)
		host.script.fails += 1
	}
}

@(private)
check_clip :: proc(host: ^Sdl_Host, want: string) {
	got := script_clip_read(false, context.temp_allocator)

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

	lo := int(node.sel_start)
	hi := int(node.sel_end)
	for &ui_node in host.ui.nodes {
		if ui_node.id == node.id && ui_node.kind == .Text && .Selectable not_in ui_node.bits {
			if nt := node_text(&host.ui, &ui_node); nt != nil {
				lo = int(nt.sel_lo)
				hi = int(nt.sel_hi)
			}
		}
	}
	got := fmt.tprintf("%d,%d", lo, hi)

	ok := false
	switch parts[1] {
	case "none":
		ok = lo == hi
	case "+":
		ok = hi > lo
	case "row-start", "row-end":
		// A caret at the start or end of its visual row, wherever the font wraps it.
		view, is_field := find_field(host, parts[0])
		if !is_field || lo != hi || line_count(view.draw.text_layout) == 0 do break
		text_layout := view.draw.text_layout
		line := line_at(
			text_layout,
			line_of_affine(text_layout, view.draw.head, view.draw.upstream),
		)
		row_lo, row_hi := line.start, line.end
		got = fmt.tprintf("%d,%d in row %d..%d", lo, hi, row_lo, row_hi)
		ok = lo == (parts[1] == "row-start" ? row_lo : row_hi)
	case:
		want := strings.split(parts[1], ",", context.temp_allocator)
		if len(want) == 2 {
			want_lo, _ := strconv.parse_int(want[0])
			want_hi, _ := strconv.parse_int(want[1])
			lo_matches := want[0] == "*" || want_lo == lo
			hi_matches := want[1] == "*" || want[1] == "+" && hi > lo || want_hi == hi
			ok = lo_matches && hi_matches
		}
	}
	report(host, ok, step, got)
}

@(private)
settled_step: int

@(private)
check_visible :: proc(host: ^Sdl_Host, spec: string, want_visible: bool) {
	visible := view_state(host, spec) != "hidden"
	// A scroll still gliding hasn't reached what the step checks, so it is checked once settled.
	if visible != want_visible && host.out.wake_at > 0 && settled_step != host.script.at {
		settled_step = host.script.at
		host.script.at -= 1
		host.script.idle = true
		host.script.idle_until = now(host) + IDLE_SECONDS
		wake_frame(host)
		return
	}
	settled_step = 0

	visible_word := "hidden"
	if want_visible {
		visible_word = "visible"
	}
	step := fmt.tprintf("expect-%s %s", visible_word, spec)
	got := "hidden"
	if visible {
		got = "visible"
	}
	report(host, visible == want_visible, step, got)
}

// A node drawn this frame but left out of the accessibility tree, matched by its label and role.
@(private)
hidden_target :: proc(host: ^Sdl_Host, spec: string) -> (Id, bool) {
	label := spec
	want_role := ""
	if colon_idx := strings.index_byte(spec, ':'); colon_idx > 0 {
		want_role = spec[:colon_idx]
		label = spec[colon_idx + 1:]
	}
	for &node, node_idx in host.ui.nodes {
		if node.id == 0 do continue

		name := node_a11y_label(&host.ui, &node)
		if name == "" {
			name = node_box_label(&host.ui, &node)
		}
		if name == "" && interactive_node(&host.ui, &node) {
			builder := strings.builder_make(context.temp_allocator)
			collect_text(&host.ui, i32(node_idx), &builder)
			name = strings.to_string(builder)
		}
		if name != label do continue

		role := node_role(&host.ui, &node)
		is_button_like :=
			node.flags & {.Clickable, .Focusable, .Selectable} == {.Clickable, .Focusable}
		if role == .None && is_button_like {
			role = .Button
		}
		if want_role != "" && role_name(role) != want_role do continue

		return node.id, true
	}
	return 0, false
}
