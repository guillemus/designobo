#+build !js
#+private
package dui

import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import sdl "libs/sdl3"

// App and window steps. Window steps go through SDL; the OS files (sdl_script_app_darwin.odin,
// sdl_script_app_other.odin) answer the ones that need the OS (script_app_os) and these:
//   os_focus_real, os_resize_live, os_window_increments, os_window_began, os_app_hidden,
//   os_menu_pick, os_menu_open, os_menubar_titles, os_script_app_reset.

@(private = "file")
relaunching: bool

// Steps that need a real, shown window; the harness otherwise keeps it hidden. It is shown
// without activating the app, so parallel test runs don't trade focus.
script_app_shows_window :: proc(script: ^Script) -> bool {
	_ = sdl.SetHint(sdl.HINT_WINDOW_ACTIVATE_WHEN_SHOWN, "0")
	for step in script.steps {
		// Only an active app has a main and a key window, and AppKit posts their changes.
		if strings.has_prefix(step, "expect-ax-attr:window|AXMain") ||
		   step == "ax-watch:AXFocusedWindowChanged" ||
		   step == "ax-watch:AXMainWindowChanged" {
			script.activates = true
		}
	}

	if script.activates {
		_ = sdl.SetHint(sdl.HINT_WINDOW_ACTIVATE_WHEN_SHOWN, "1")
		return true
	}

	for step in script.steps {
		command, _, arg := strings.partition(step, ":")
		switch command {
		case "window":
			if arg != "blur" && arg != "focus" {
				return true
			}
		case "resizelive",
		     "expect-window-state",
		     "expect-window-pos",
		     "expect-window-on-screen",
		     "expect-key-window",
		     "app",
		     "dock",
		     "menu",
		     "expect-menu-item":
			return true
		}
	}

	return false
}

// Whether a hidden run can do without an OS window. Only on macOS: elsewhere SDL_GPU needs the
// real video driver for its swapchain.
script_windowless :: proc(script: ^Script, config: Config) -> bool {
	when ODIN_OS != .Darwin do return false

	if config.vibrancy do return false

	for step in script.steps {
		command, _, arg := strings.partition(step, ":")
		if script_step_native(command, arg) do return false
		// These work windowless too, but only a real app gets them from AppKit as Finder sends them.
		if command == "open-file" || command == "open-url" do return false
	}
	return true
}

// Steps that drive or read AppKit, so they need a real window, if a hidden one.
script_step_native :: proc(command, arg: string) -> bool {
	switch command {
	case "at",
	     "ax-watch",
	     "expect-ax-attr",
	     "expect-ax-count",
	     "expect-ax-notified",
	     "drag-out",
	     "drag-over",
	     "drag-leave",
	     "expect-drag",
	     "expect-drag-end",
	     "expect-drag-image",
	     "expect-drag-types",
	     "expect-drop-cursor",
	     "expect-edited",
	     "expect-menu-item",
	     "expect-menubar",
	     "expect-panel",
	     "expect-panel-option",
	     "expect-secure-input",
	     "menu",
	     "panel-cancel",
	     "panel-pick",
	     "pinch-cancel",
	     "resizelive",
	     "system":
		return true
	case "app":
		return arg != "activate"
	case "dock":
		return !strings.has_prefix(arg, "drop|")
	case "expect-attr", "expect-attr-cmp":
		_, _, comparison := strings.partition(arg, "|")
		for query in AX_QUERIES {
			if strings.has_prefix(comparison, query) do return true
		}
	case "window":
		action, _, _ := strings.partition(arg, "|")
		switch action {
		case "float", "fullscreen", "increments", "maximize", "minimize", "restore", "windowed":
			return true
		}
	}
	return false
}

// Prints the steps left when the app quits by itself, for the runner to check after exit.
script_app_exit :: proc(script: ^Script) {
	if script.active && script.at < len(script.steps) {
		out_println("rest:", strings.join(script.steps[script.at:], ";", context.temp_allocator))
	}
}

script_app :: proc(host: ^Sdl_Host, command, arg: string) -> bool {
	step := command
	if arg != "" do step = fmt.tprintf("%s:%s", command, arg)

	switch command {
	case "window":
		app_window(host, arg)
	case "resizelive":
		app_resize_live(host, arg)
	case "expect-window", "expect-window-px", "expect-window-pos":
		app_expect_window(host, command, arg)
	case "expect-window-ratio":
		app_expect_ratio(host, arg)
	case "expect-window-state":
		got := window_state(host)
		if got != arg && wait_window_state(host) do return true

		state_wait = {}
		report(host, got == arg, step, got)
	case "expect-window-on-screen":
		got, ok := window_on_screen(host)
		report(host, ok, step, got)
	case "expect-key-window":
		got := key_window(host)
		report(host, got == "key", step, got)
	case "expect-windows":
		count: i32
		windows := sdl.GetWindows(&count)
		sdl.free(windows)
		want, _ := strconv.parse_int(arg)
		report(host, int(count) == want, step, fmt.tprint(count))
	case "relaunch", "kill":
		app_relaunch(host, command)
	case "expect-app":
		report(host, arg == "running", step, "running")
	case "expect-processes":
		want, _ := strconv.parse_int(arg)
		report(host, want == 1, step, "1")
	case "menu":
		app_menu(host, arg)
	case "expect-open-menu":
		got := open_menubar_menu(host)
		report(host, got == arg, step, got)
	case "app":
		if arg == "activate" {
			activate_now(host)
			return true
		}
		return script_app_os(host, command, arg, step)
	case "file-write":
		path, _, text := strings.partition(arg, "|")
		dir, _ := os.split_path(path)
		if dir != "" do _ = os.make_directory_all(dir)

		err := os.write_entire_file(path, unescape(text))
		if err != nil {
			report(host, false, step, fmt.tprint(err))
		}
	case "file-move":
		from, _, to := strings.partition(arg, "|")
		err := os.rename(from, to)
		if err != nil {
			report(host, false, step, fmt.tprint(err))
		}
	case "expect-file":
		path, _, want := strings.partition(arg, "|")
		data, err := os.read_entire_file(path, context.temp_allocator)
		got := string(data)
		if err != nil do got = fmt.tprint(err)

		report(host, err == nil && text_matches(got, unescape(want)), step, got)
	case "state":
		switch {
		case arg != "clear":
			report(host, false, step, "want state:clear")
		case !host.ui.saved.on:
			report(host, false, step, "the app does not restore state (Config.restore)")
		case:
			forget_saved_state(&host.ui)
			wake_frame(host)
		}
	case "expect-state-file":
		got := state_files(host)
		report(host, got == arg, step, got)
	case "expect-jumplist", "expect-taskbar":
		report(host, false, step, "Windows only")
	case:
		return script_app_os(host, command, arg, step)
	}

	return true
}

@(private = "file")
app_window :: proc(host: ^Sdl_Host, arg: string) {
	action, _, value := strings.partition(arg, "|")
	step := fmt.tprintf("window:%s", arg)
	target := key_host(host)
	window := target.window
	ok := true
	switch action {
	case "blur", "focus":
		if host.script.activates {
			os_focus_real(host, action == "focus")
			return
		}

		event: sdl.Event
		event.type = .WINDOW_FOCUS_GAINED
		if action == "blur" do event.type = .WINDOW_FOCUS_LOST
		event.window.windowID = sdl.GetWindowID(window)
		push_at(host, event, STEP_GAP)
		return
	case "fullscreen", "windowed", "minimize":
		window_transition(host, target, action)
		return
	case "maximize":
		ok = sdl.MaximizeWindow(window)
	case "restore":
		ok = sdl.RestoreWindow(window)
	case "move":
		x, y, parsed := pair(value, ",")
		ok = parsed && sdl.SetWindowPosition(window, i32(x), i32(y))
	case "close":
		if value == "first" do target = host
		os_window_close(target)
		return
	case "new":
		script_new_window(host, step)
		return
	case "float":
		ok = sdl.SetWindowAlwaysOnTop(window, true)
	case "min", "max":
		w, h, parsed := pair(value, ",")
		size := to_units({i32(w), i32(h)}, window_units(window))
		if action == "min" {
			ok = parsed && sdl.SetWindowMinimumSize(window, size.x, size.y)
		} else {
			ok = parsed && sdl.SetWindowMaximumSize(window, size.x, size.y)
		}
	case "aspect":
		w, h, parsed := pair(value, ":")
		ratio: f32 = 0
		if parsed && h > 0 do ratio = f32(w / h)
		ok = parsed && sdl.SetWindowAspectRatio(window, ratio, ratio)
	case "increments":
		w, h, parsed := pair(value, ",")
		if !parsed || !os_window_increments(target, w, h) {
			report(host, false, step, "want W,H on macOS")
			return
		}
	case:
		report(host, false, step, "unknown window action")
		return
	}

	if !ok {
		report(host, false, step, string(sdl.GetError()))
		return
	}

	_ = sdl.SyncWindow(window)
	script_settle(host, RESIZE_SETTLE_SECONDS)
}

// Resizes the window as a user's live resize would, with what the OS applies on the way.
@(private = "file")
app_resize_live :: proc(host: ^Sdl_Host, arg: string) {
	step := fmt.tprintf("resizelive:%s", arg)
	want_w, want_h, ok := pair(arg, "x")
	if !ok {
		report(host, false, step, "want WxH")
		return
	}

	w, h := os_resize_live(host, want_w, want_h)
	if !sdl.SetWindowSize(host.window, w, h) {
		report(host, false, step, string(sdl.GetError()))
		return
	}

	_ = sdl.SyncWindow(host.window)
	script_settle(host, RESIZE_SETTLE_SECONDS)
}

@(private = "file")
app_expect_window :: proc(host: ^Sdl_Host, command, arg: string) {
	w, h: i32
	window := key_host(host).window
	switch command {
	case "expect-window":
		_ = sdl.GetWindowSize(window, &w, &h)
		if units := window_units(window); units != 1 {
			w = i32(math.round(f32(w) / units))
			h = i32(math.round(f32(h) / units))
		}
	case "expect-window-px":
		_ = sdl.GetWindowSizeInPixels(window, &w, &h)
		// A simulated display scale (display:scale) stands in for the real one, as in expect-layer.
		if scale := key_host(host).win.scale; scale > 0 {
			_ = sdl.GetWindowSize(window, &w, &h)
			w = i32(math.round(f32(w) / window_units(window) * scale))
			h = i32(math.round(f32(h) / window_units(window) * scale))
		}
	case "expect-window-pos":
		_ = sdl.GetWindowPosition(window, &w, &h)
	}

	want_w, _, want_h := strings.partition(arg, ",")
	ok := num_matches(want_w, f64(w)) && num_matches(want_h, f64(h))
	report(host, ok, fmt.tprintf("%s:%s", command, arg), fmt.tprintf("%d,%d", w, h))
}

@(private = "file")
app_expect_ratio :: proc(host: ^Sdl_Host, arg: string) {
	w, h: i32
	_ = sdl.GetWindowSize(host.window, &w, &h)
	want_w, want_h, ok := pair(arg, ":")
	got := f64(w) / max(f64(h), 1)
	ok = ok && want_h > 0 && abs(got / (want_w / want_h) - 1) <= 0.01
	report(host, ok, fmt.tprintf("expect-window-ratio:%s", arg), fmt.tprintf("%dx%d", w, h))
}

// N, N..M, >=N, <=N or *.
@(private = "file")
num_matches :: proc(text: string, got: f64) -> bool {
	spec := strings.trim_space(text)
	switch {
	case spec == "*":
		return true
	case strings.has_prefix(spec, ">="):
		n, ok := strconv.parse_f64(spec[2:])
		return ok && got >= n
	case strings.has_prefix(spec, "<="):
		n, ok := strconv.parse_f64(spec[2:])
		return ok && got <= n
	case strings.contains(spec, ".."):
		lo_text, _, hi_text := strings.partition(spec, "..")
		lo, lo_ok := strconv.parse_f64(lo_text)
		hi, hi_ok := strconv.parse_f64(hi_text)
		return lo_ok && hi_ok && got >= lo && got <= hi
	}

	n, ok := strconv.parse_f64(spec)
	return ok && got == n
}

@(private = "file")
pair :: proc(text, sep: string) -> (f64, f64, bool) {
	a, _, b := strings.partition(text, sep)
	x, x_ok := strconv.parse_f64(strings.trim_space(a))
	y, y_ok := strconv.parse_f64(strings.trim_space(b))
	return x, y, x_ok && y_ok
}

text_matches :: proc(got, want: string) -> bool {
	switch {
	case strings.has_prefix(want, "*"):
		return strings.has_suffix(got, want[1:])
	case strings.has_suffix(want, "*"):
		return strings.has_prefix(got, want[:len(want) - 1])
	}

	return got == want
}

// Full screen and restore animate for a while, longer under load, so the check waits them out.
WINDOW_STATE_WAIT :: 4
WINDOW_TRANSITION_WAIT :: 6
WINDOW_RESEND :: 1.5

state_wait: struct {
	step:  int,
	until: f64,
}

wait_window_state :: proc(host: ^Sdl_Host) -> bool {
	if state_wait.step != host.script.at {
		state_wait = {host.script.at, real_now(host) + WINDOW_STATE_WAIT}
	}
	if real_now(host) >= state_wait.until do return false

	rerun_step(host)
	return true
}

rerun_step :: proc(host: ^Sdl_Host) {
	host.script.at -= 1
	script_settle(host, 0.05)
	wake_frame(host)
}

// AppKit drops a full screen toggle or minimise without a trace while another app's full screen
// space animates, so test apps take turns through a lock file and the step waits for the result,
// sending again one that never began.
@(private = "file")
transition: struct {
	step:   int,
	action: string,
	sent:   f64,
	until:  f64,
}

// Asks for a window the way the app does (open_window), then gives it focus, which a real
// launch gets from AppKit but a test app that never activates does not.
@(private = "file")
script_new_window :: proc(host: ^Sdl_Host, step: string) {
	if new_window.step != host.script.at {
		new_window = {
			host.script.at,
			len(host.windows),
			real_now(host) + 2,
			sdl.GetWindowID(key_host(host).window),
		}
		host.want_windows += 1
		rerun_step(host)
		return
	}

	if len(host.windows) <= new_window.count {
		if real_now(host) < new_window.until {
			rerun_step(host)
		} else {
			report(host, false, step, "no window opened")
			new_window = {}
		}
		return
	}

	extra := host.windows[len(host.windows) - 1]
	event: sdl.Event
	event.type = .WINDOW_FOCUS_LOST
	event.window.windowID = new_window.old
	push_at(host, event, 0)
	event.type = .WINDOW_FOCUS_GAINED
	event.window.windowID = sdl.GetWindowID(extra.window)
	push_at(host, event, STEP_GAP)

	new_window = {}
}

@(private = "file")
new_window: struct {
	step:  int,
	count: int,
	until: f64,
	old:   sdl.WindowID,
}

@(private = "file")
window_transition :: proc(host, target: ^Sdl_Host, action: string) {
	if transition.step != host.script.at || transition.action != action {
		transition = {host.script.at, action, 0, real_now(host) + WINDOW_TRANSITION_WAIT}
	}

	if transition.sent == 0 {
		if !transition_lock() && real_now(host) < transition.until {
			rerun_step(host)
			return
		}

		window_send(target, action)
		transition.sent = real_now(host)
		transition.until = real_now(host) + WINDOW_TRANSITION_WAIT
		rerun_step(host)
		return
	}

	if !window_reached(target, action) && real_now(host) < transition.until {
		if real_now(host) - transition.sent > WINDOW_RESEND && !os_window_began(target, action) {
			window_send(target, action, again = true)
			transition.sent = real_now(host)
		}
		rerun_step(host)
		return
	}

	transition_unlock()
	transition = {}
	script_settle(host, RESIZE_SETTLE_SECONDS)
}

@(private = "file")
window_send :: proc(host: ^Sdl_Host, action: string, again := false) {
	switch action {
	case "fullscreen", "windowed":
		on := action == "fullscreen"
		// SDL still thinks the dropped request is under way and would ignore the same one.
		if again do _ = sdl.SetWindowFullscreen(host.window, !on)
		_ = sdl.SetWindowFullscreen(host.window, on)
	case "minimize":
		_ = sdl.MinimizeWindow(host.window)
	}
}

@(private = "file")
window_reached :: proc(host: ^Sdl_Host, action: string) -> bool {
	flags := sdl.GetWindowFlags(host.window)
	switch action {
	case "fullscreen":
		return .FULLSCREEN in flags
	case "windowed":
		return .FULLSCREEN not_in flags && !os_window_began(host, "fullscreen")
	case "minimize":
		return .MINIMIZED in flags
	}

	return true
}

window_state :: proc(host: ^Sdl_Host) -> string {
	flags := sdl.GetWindowFlags(host.window)
	switch {
	case os_app_hidden(), .HIDDEN in flags:
		return "hidden"
	case .MINIMIZED in flags:
		return "minimized"
	case .FULLSCREEN in flags:
		return "fullscreen"
	case .MAXIMIZED in flags:
		return "maximized"
	}

	return "normal"
}

// Key as dui sees it: the window is shown and dui got no focus loss since its last focus gain.
@(private = "file")
key_window :: proc(host: ^Sdl_Host) -> string {
	state := window_state(host)
	if state == "hidden" || state == "minimized" do return state

	focus_state := "not key"
	if host.ui.window_focused do focus_state = "key"

	return focus_state
}

@(private = "file")
window_on_screen :: proc(host: ^Sdl_Host) -> (string, bool) {
	x, y, w, h, top, left, bottom, right: i32
	_ = sdl.GetWindowPosition(host.window, &x, &y)
	_ = sdl.GetWindowSize(host.window, &w, &h)
	_ = sdl.GetWindowBordersSize(host.window, &top, &left, &bottom, &right)
	frame := sdl.Rect{x - left, y - top, w + left + right, h + top + bottom}
	got := fmt.tprintf("frame %d,%d %dx%d", frame.x, frame.y, frame.w, frame.h)

	count: i32
	displays := sdl.GetDisplays(&count)
	defer sdl.free(displays)
	for display in displays[:count] {
		area: sdl.Rect
		if !sdl.GetDisplayUsableBounds(display, &area) do continue

		if frame.x >= area.x &&
		   frame.y >= area.y &&
		   frame.x + frame.w <= area.x + area.w &&
		   frame.y + frame.h <= area.y + area.h {
			return got, true
		}
		got = fmt.tprintf("%s, usable %d,%d %dx%d", got, area.x, area.y, area.w, area.h)
	}

	return got, false
}

@(private = "file")
app_relaunch :: proc(host: ^Sdl_Host, command: string) {
	script := &host.script
	rest := strings.join(script.steps[script.at:], ";", context.temp_allocator)
	script.at = len(script.steps)
	out_printfln("%s: %s", command, rest)

	relaunching = true
	if command == "kill" do kill_self()
	host.quit = true
}

// The Finder and the Dock activate the app along with their Apple event, so once it settled a
// shown window becomes key again.
activate :: proc(host: ^Sdl_Host) {
	inject_at(&host.script.steps, host.script.at, strings.clone("app:activate"))
}

@(private = "file")
activate_now :: proc(host: ^Sdl_Host) {
	state := window_state(host)
	if state == "hidden" || state == "minimized" do return

	event: sdl.Event
	event.type = .WINDOW_FOCUS_GAINED
	event.window.windowID = sdl.GetWindowID(host.window)
	push_at(host, event, STEP_GAP)
}

@(private = "file")
menu_alt_tapped: bool

// menu:Title opens a menu in the window's menu bar, or marks a native one open; menu:Title|Item
// picks an item, a native one directly.
@(private = "file")
app_menu :: proc(host: ^Sdl_Host, arg: string) {
	title, _, label := strings.partition(arg, "|")
	step := fmt.tprintf("menu:%s", arg)

	if label != "" && os_menu_pick(host, title, label, step) do return

	node, found := menubar_node(host, title)
	if !found {
		if os_menu_open(host, title) do return

		// A bar that hides until Alt on Windows and Linux (menubar auto_hide): tap Alt as a
		// person would, then look again.
		if host.ui.host.platform != .Mac && !menu_alt_tapped {
			menu_alt_tapped = true
			push_at(host, ev_key(host, sdl.K_LALT, {.LALT}, true), STEP_GAP)
			push_at(host, ev_key(host, sdl.K_LALT, {}, false), TYPE_GAP)
			inject_at(
				&host.script.steps,
				host.script.at,
				strings.clone("idle"),
				strings.clone(step),
			)
			return
		}
		menu_alt_tapped = false

		titles := strings.join(os_menubar_titles(), ", ", context.temp_allocator)
		report(
			host,
			false,
			step,
			fmt.tprintf(
				"no menu %s in the window's menu bar or the native one (%s)",
				title,
				titles,
			),
		)
		return
	}
	menu_alt_tapped = false
	if .Expanded not_in node.states {
		input_a11y(&host.ui, node.id, .Press)
		wake_frame(host)
	}
	if label != "" {
		inject_at(
			&host.script.steps,
			host.script.at,
			strings.clone("idle"),
			strings.clone(fmt.tprintf("a11y:press|@menuitem:%s", label)),
		)
	}
}

@(private = "file")
menubar_node :: proc(host: ^Sdl_Host, title: string) -> (A11y_Node, bool) {
	nodes := host.out.a11y
	for node in nodes {
		if node.parent < 0 || nodes[node.parent].role != .Menu_Bar || node.rect.w <= 0 {
			continue
		}

		if node.label == title || strings.trim_prefix(node.label, "&") == title {
			return node, true
		}
	}

	return {}, false
}

@(private = "file")
open_menubar_menu :: proc(host: ^Sdl_Host) -> string {
	if host.script.native_open != "" do return host.script.native_open

	nodes := host.out.a11y
	for node in nodes {
		if node.parent >= 0 && nodes[node.parent].role == .Menu_Bar && .Expanded in node.states {
			return node.label
		}
	}

	return "none"
}

@(private = "file")
state_files :: proc(host: ^Sdl_Host) -> string {
	dir := script_args.state
	if dir == "" do return "no --dui-state directory"

	files, _ := os.read_all_directory_by_path(dir, context.temp_allocator)
	presence := "none"
	if len(files) > 0 do presence = "present"

	return presence
}

script_app_reset :: proc() {
	transition_unlock()
	transition = {}
	state_wait = {}
	new_window = {}
	relaunching = false
	os_script_app_reset()
}
