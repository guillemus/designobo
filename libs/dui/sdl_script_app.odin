#+build !js
#+private
package dui

import "base:intrinsics"
import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import objc "core:sys/darwin/ObjectiveC"
import "core:sys/posix"
import sdl "libs/sdl3"
import AK "vendor:darwin/AppKit"

@(private = "file")
send :: intrinsics.objc_send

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
	case "expect-menu-item":
		app_expect_menu_item(host, arg)
	case "expect-open-menu":
		got := open_menubar_menu(host)
		report(host, got == arg, step, got)
	case "expect-menubar":
		app_expect_menubar(host, arg)
	case "dock":
		app_dock(host, arg)
	case "app":
		app_hide(host, arg)
	case "open-file":
		app_open_files(host, strings.split(arg, "|", context.temp_allocator))
	case "open-url":
		event := apple_event("GURL", "GURL")
		descriptor := send(^NS.Object, desc_class(), "descriptorWithString:", ns_string(arg))
		set_param(event, "----", descriptor)
		send_apple_event(host, event, step)
		activate(host)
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
	case "panel-pick", "panel-cancel", "expect-panel", "expect-panel-option":
		app_panel(host, command, arg)
	case "expect-edited":
		edited := send(bool, ns_window(host), "isDocumentEdited")
		got := "off"
		if edited do got = "on"

		report(host, got == arg, step, got)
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
	case "permission":
		script_permission(host, arg)
	case "system":
		app_system(host, arg, step)
	case "expect-open-with", "expect-default-app":
		app_expect_open_with(host, command, arg)
	case "expect-jumplist", "expect-taskbar":
		report(host, false, step, "Windows only")
	case:
		return false
	}

	return true
}

@(private = "file")
blur_window: ^AK.Window

@(private = "file")
focus_until, focus_asked: f64

// Whether the window has the focus wanted for real, as AppKit, SDL and dui see it.
@(private = "file")
window_has_focus :: proc(host: ^Sdl_Host, key: ^NS.Object, focus: bool) -> bool {
	sdl_has_focus := sdl.GetKeyboardFocus() == host.window
	return(
		send(NS.BOOL, ns_app(), "isActive") &&
		send(NS.BOOL, key, "isKeyWindow") &&
		sdl_has_focus == focus &&
		host.ui.window_focused == focus \
	)
}

// Other apps can take the foreground at any time, and one launched in the background may never
// get it, so the app is brought back until its window has the focus wanted, or a few seconds
// pass. The window loses focus to another of the app's windows.
@(private = "file")
window_focus_wait :: proc(host: ^Sdl_Host, focus: bool) -> (done: bool, timed_out: bool) {
	if blur_window == nil {
		rect := NS.Rect{{-10000, -10000}, {100, 100}}
		blur_window = AK.Window.alloc()->initWithContentRect(rect, {.Titled}, .Buffered, false)
		blur_window->setReleasedWhenClosed(false)
		send(nil, blur_window, "setAccessibilityElement:", NS.BOOL(false))
	}

	current := real_now(host)
	key := (^NS.Object)(blur_window)
	if focus do key = ns_window(host)
	if focus_until == 0 do focus_until = current + 5

	if window_has_focus(host, key, focus) || current > focus_until {
		timed_out = current > focus_until
		focus_until = 0
		focus_asked = 0
		return true, timed_out
	}

	if current - focus_asked > 0.5 {
		focus_asked = current
		second_window: ^NS.Object
		if focus do second_window = (^NS.Object)(blur_window)
		ax_make_frontmost(key, second_window)
	}

	script_settle(host, 0.05)
	return false, false
}

focus_ready: bool

// A test about window focus starts once the window really has it.
script_app_focused :: proc(host: ^Sdl_Host) -> bool {
	if focus_ready || !host.script.activates do return true

	focus_ready, _ = window_focus_wait(host, true)
	return focus_ready
}

@(private = "file")
window_focus_real :: proc(host: ^Sdl_Host, focus: bool) {
	done, timed_out := window_focus_wait(host, focus)
	if !done {
		host.script.at -= 1
	} else if timed_out {
		focus_name := "blur"
		if focus do focus_name = "focus"
		report(host, false, fmt.tprintf("window:%s", focus_name), "the window did not get that focus")
	}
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
			window_focus_real(host, action == "focus")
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
		event: sdl.Event
		event.type = .WINDOW_CLOSE_REQUESTED
		event.window.windowID = sdl.GetWindowID(window)
		push_at(host, event, STEP_GAP)
		return
	case "new":
		script_new_window(host, step)
		return
	case "float":
		ok = sdl.SetWindowAlwaysOnTop(window, true)
	case "min", "max":
		w, h, parsed := pair(value, ",")
		if action == "min" {
			ok = parsed && sdl.SetWindowMinimumSize(window, i32(w), i32(h))
		} else {
			ok = parsed && sdl.SetWindowMaximumSize(window, i32(w), i32(h))
		}
	case "aspect":
		w, h, parsed := pair(value, ":")
		ratio: f32 = 0
		if parsed && h > 0 do ratio = f32(w / h)
		ok = parsed && sdl.SetWindowAspectRatio(window, ratio, ratio)
	case "increments":
		w, h, parsed := pair(value, ",")
		ok = parsed
		if parsed {
			send(nil, ns_window(target), "setContentResizeIncrements:", NS.Size{NS.Float(w), NS.Float(h)})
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

// Applies what AppKit applies during a user's live resize: increments, min and max sizes, and the
// aspect ratio (NSWindow's own, or SDL's range in windowWillResize:toSize:).
@(private = "file")
app_resize_live :: proc(host: ^Sdl_Host, arg: string) {
	step := fmt.tprintf("resizelive:%s", arg)
	want_w, want_h, ok := pair(arg, "x")
	if !ok {
		report(host, false, step, "want WxH")
		return
	}

	nswindow := ns_window(host)
	cur_w, cur_h: i32
	_ = sdl.GetWindowSize(host.window, &cur_w, &cur_h)
	size := NS.Size{NS.Float(want_w), NS.Float(want_h)}

	resize_increments := send(NS.Size, nswindow, "contentResizeIncrements")
	if resize_increments.width > 1 {
		width_steps := math.floor((size.width - NS.Float(cur_w)) / resize_increments.width)
		size.width = NS.Float(cur_w) + width_steps * resize_increments.width
	}
	if resize_increments.height > 1 {
		height_steps := math.floor((size.height - NS.Float(cur_h)) / resize_increments.height)
		size.height = NS.Float(cur_h) + height_steps * resize_increments.height
	}

	ratio := send(NS.Size, nswindow, "contentAspectRatio")
	if ratio.width > 0 && ratio.height > 0 {
		size.height = math.round(size.width * ratio.height / ratio.width)
	}
	size = clamp_content(nswindow, size)

	delegate := send(^NS.Object, nswindow, "delegate")
	will_resize := objc.sel_registerName("windowWillResize:toSize:")
	if delegate != nil && send(bool, delegate, "respondsToSelector:", will_resize) {
		frame := send(NS.Rect, nswindow, "frameRectForContentRect:", NS.Rect{size = size})
		frame.size = send(NS.Size, delegate, "windowWillResize:toSize:", nswindow, frame.size)
		size = send(NS.Rect, nswindow, "contentRectForFrameRect:", frame).size
		size = clamp_content(nswindow, size)
	}

	if !sdl.SetWindowSize(host.window, i32(math.round(size.width)), i32(math.round(size.height))) {
		report(host, false, step, string(sdl.GetError()))
		return
	}

	_ = sdl.SyncWindow(host.window)
	script_settle(host, RESIZE_SETTLE_SECONDS)
}

@(private = "file")
clamp_content :: proc(nswindow: ^NS.Object, size: NS.Size) -> NS.Size {
	min_size := send(NS.Size, nswindow, "contentMinSize")
	max_size := send(NS.Size, nswindow, "contentMaxSize")
	return {
		clamp(size.width, min_size.width, max(max_size.width, min_size.width)),
		clamp(size.height, min_size.height, max(max_size.height, min_size.height)),
	}
}

@(private = "file")
app_expect_window :: proc(host: ^Sdl_Host, command, arg: string) {
	w, h: i32
	window := key_host(host).window
	switch command {
	case "expect-window":
		_ = sdl.GetWindowSize(window, &w, &h)
	case "expect-window-px":
		_ = sdl.GetWindowSizeInPixels(window, &w, &h)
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

@(private = "file")
state_wait: struct {
	step:  int,
	until: f64,
}

@(private = "file")
wait_window_state :: proc(host: ^Sdl_Host) -> bool {
	if state_wait.step != host.script.at {
		state_wait = {host.script.at, real_now(host) + WINDOW_STATE_WAIT}
	}
	if real_now(host) >= state_wait.until do return false

	rerun_step(host)
	return true
}

@(private = "file")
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
	lock:   posix.FD,
}

foreign import libc "system:System.framework"

@(private = "file", default_calling_convention = "c")
foreign libc {
	flock :: proc(fd: posix.FD, op: i32) -> i32 ---
}

// Asks for a window the way the app does (open_window), then gives it focus, which a real
// launch gets from AppKit but a test app that never activates does not.
@(private = "file")
script_new_window :: proc(host: ^Sdl_Host, step: string) {
	if new_window.step != host.script.at {
		new_window = {host.script.at, len(host.windows), real_now(host) + 2, sdl.GetWindowID(key_host(host).window)}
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
	LOCK_EX :: 2
	LOCK_NB :: 4
	LOCK_UN :: 8

	if transition.step != host.script.at || transition.action != action {
		transition = {host.script.at, action, 0, real_now(host) + WINDOW_TRANSITION_WAIT, -1}
	}

	if transition.sent == 0 {
		if transition.lock < 0 {
			transition.lock = posix.open("/tmp/dui-window-transition.lock", {.CREAT, .RDWR}, {.IRUSR, .IWUSR})
		}
		locked := transition.lock >= 0 && flock(transition.lock, LOCK_EX | LOCK_NB) == 0
		if !locked && real_now(host) < transition.until {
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
		if real_now(host) - transition.sent > WINDOW_RESEND && !window_began(target, action) {
			window_send(target, action, again = true)
			transition.sent = real_now(host)
		}
		rerun_step(host)
		return
	}

	if transition.lock >= 0 {
		_ = flock(transition.lock, LOCK_UN)
		posix.close(transition.lock)
	}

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
		return .FULLSCREEN not_in flags && !window_began(host, "fullscreen")
	case "minimize":
		return .MINIMIZED in flags
	}

	return true
}

// Whether AppKit has started the change: the full screen style is set when the animation begins.
@(private = "file")
window_began :: proc(host: ^Sdl_Host, action: string) -> bool {
	NS_FULL_SCREEN :: 1 << 14
	window := ns_window(host)
	switch action {
	case "fullscreen":
		return send(uint, window, "styleMask") & NS_FULL_SCREEN != 0
	case "windowed":
		return send(uint, window, "styleMask") & NS_FULL_SCREEN == 0
	case "minimize":
		return send(bool, window, "isMiniaturized") || .MINIMIZED in sdl.GetWindowFlags(host.window)
	}

	return true
}

@(private = "file")
window_state :: proc(host: ^Sdl_Host) -> string {
	flags := sdl.GetWindowFlags(host.window)
	switch {
	case send(bool, ns_app(), "isHidden"), .HIDDEN in flags:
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
	if command == "kill" do posix.kill(posix.getpid(), .SIGKILL)
	host.quit = true
}

@(private = "file")
ns_app :: proc() -> ^NS.Object {
	return (^NS.Object)(AK.Application_sharedApplication())
}

@(private = "file")
ns_window :: proc(host: ^Sdl_Host) -> ^NS.Object {
	window_props := sdl.GetWindowProperties(host.window)
	return (^NS.Object)(sdl.GetPointerProperty(window_props, sdl.PROP_WINDOW_COCOA_WINDOW_POINTER, nil))
}

@(private = "file")
ns_string :: proc(text: string) -> ^NS.String {
	return NS.String.alloc()->initWithOdinString(text)->autorelease()
}

@(private = "file")
odin_string :: proc(text: ^NS.String) -> string {
	if text == nil do return ""

	return strings.clone(text->odinString(), context.temp_allocator)
}

@(private = "file")
fourcc :: proc(code: string) -> u32 {
	return u32(code[0]) << 24 | u32(code[1]) << 16 | u32(code[2]) << 8 | u32(code[3])
}

@(private = "file")
desc_class :: proc() -> ^NS.Object {
	return ns_class("NSAppleEventDescriptor")
}

@(private = "file")
ns_class :: proc(name: cstring) -> ^NS.Object {
	return (^NS.Object)(objc.objc_lookUpClass(name))
}

@(private = "file")
apple_event :: proc(class, id: string) -> ^NS.Object {
	target := send(^NS.Object, desc_class(), "currentProcessDescriptor")
	return send(
		^NS.Object,
		desc_class(),
		"appleEventWithEventClass:eventID:targetDescriptor:returnID:transactionID:",
		fourcc(class),
		fourcc(id),
		target,
		i16(-1),
		i32(0),
	)
}

@(private = "file")
set_param :: proc(event: ^NS.Object, keyword: string, value: ^NS.Object) {
	send(nil, event, "setParamDescriptor:forKeyword:", value, fourcc(keyword))
}

// Sent to this process as the Finder, the Dock or loginwindow would, so AppKit routes it to the
// app delegate (application:openFile:, the URL handler, terminate:).
@(private = "file")
send_apple_event :: proc(host: ^Sdl_Host, event: ^NS.Object, step: string) {
	Desc :: struct {
		type: u32,
		data: rawptr,
	}
	reply := Desc{fourcc("null"), nil}
	manager := send(^NS.Object, ns_class("NSAppleEventManager"), "sharedAppleEventManager")
	raw_event := send(rawptr, event, "aeDesc")
	status := send(i16, manager, "dispatchRawAppleEvent:withRawReply:handlerRefCon:", raw_event, &reply, rawptr(nil))
	if status != 0 {
		report(host, false, step, fmt.tprintf("OSErr %d", status))
	}

	wake_frame(host)
	script_settle(host, APPLE_EVENT_SETTLE_SECONDS)
}

APPLE_EVENT_SETTLE_SECONDS :: 0.8

// The Finder and the Dock activate the app along with their Apple event, so once it settled a
// shown window becomes key again.
@(private = "file")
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
app_open_files :: proc(host: ^Sdl_Host, paths: []string, step := "") {
	step := step
	if step == "" {
		step = fmt.tprintf("open-file:%s", strings.join(paths, "|", context.temp_allocator))
	}

	cwd, _ := os.get_working_directory(context.temp_allocator)
	list := send(^NS.Object, desc_class(), "listDescriptor")
	for path, path_idx in paths {
		full := path
		if !strings.has_prefix(path, "/") do full = fmt.tprintf("%s/%s", cwd, path)

		url := send(^NS.Object, ns_class("NSURL"), "fileURLWithPath:", ns_string(full))
		file := send(^NS.Object, desc_class(), "descriptorWithFileURL:", url)
		send(nil, list, "insertDescriptor:atIndex:", file, NS.Integer(path_idx + 1))
	}

	event := apple_event("aevt", "odoc")
	set_param(event, "----", list)
	send_apple_event(host, event, step)
	activate(host)
}

@(private = "file")
app_system :: proc(host: ^Sdl_Host, arg, step: string) {
	reason: string
	switch arg {
	case "shutdown":
		reason = "shut"
	case "logout":
		reason = "rlgo"
	case:
		report(host, false, step, "want shutdown or logout")
		return
	}

	event := apple_event("aevt", "quit")
	set_param(event, "why?", send(^NS.Object, desc_class(), "descriptorWithEnumCode:", fourcc(reason)))
	send_apple_event(host, event, step)
}

@(private = "file")
app_dock :: proc(host: ^Sdl_Host, arg: string) {
	action, _, value := strings.partition(arg, "|")
	step := fmt.tprintf("dock:%s", arg)
	switch action {
	case "reopen":
		send_apple_event(host, apple_event("aevt", "rapp"), step)
		activate(host)
	case "drop":
		app_open_files(host, strings.split(value, "|", context.temp_allocator), step)
	case:
		report(host, false, step, "unknown dock action")
	}
}

@(private = "file")
// Hiding deactivates the app, so its key window loses focus; unhiding activates it again. The
// harness never activates the app for real, so those focus changes are sent as SDL events.
app_hide :: proc(host: ^Sdl_Host, arg: string) {
	switch arg {
	case "hide":
		send(nil, ns_app(), "hide:", ns_app())
		event: sdl.Event
		event.type = .WINDOW_FOCUS_LOST
		event.window.windowID = sdl.GetWindowID(host.window)
		push_at(host, event, STEP_GAP)
	case "show":
		send(nil, ns_app(), "unhideWithoutActivation")
		activate(host)
	case "activate":
		activate_now(host)
		return
	case:
		report(host, false, fmt.tprintf("app:%s", arg), "want hide or show")
		return
	}

	script_settle(host, RESIZE_SETTLE_SECONDS)
}

@(private = "file")
menu_count :: proc(menu: ^NS.Object) -> int {
	if menu == nil do return 0

	return int(send(NS.Integer, menu, "numberOfItems"))
}

@(private = "file")
menu_item_at :: proc(menu: ^NS.Object, item_idx: int) -> ^NS.Object {
	return send(^NS.Object, menu, "itemAtIndex:", NS.Integer(item_idx))
}

@(private = "file")
item_title :: proc(item: ^NS.Object) -> string {
	return odin_string(send(^NS.String, item, "title"))
}

// The native menu bar menu with that title; `App` is the application menu.
@(private = "file")
native_menu :: proc(title: string) -> ^NS.Object {
	main_menu := send(^NS.Object, ns_app(), "mainMenu")
	for item_idx in 0 ..< menu_count(main_menu) {
		item := menu_item_at(main_menu, item_idx)
		name := item_title(item)
		if item_idx == 0 do name = "App"
		if name == title do return send(^NS.Object, item, "submenu")
	}

	return nil
}

@(private = "file")
native_menubar_titles :: proc() -> []string {
	main_menu := send(^NS.Object, ns_app(), "mainMenu")
	titles := make([dynamic]string, context.temp_allocator)
	for item_idx in 0 ..< menu_count(main_menu) {
		title := "App"
		if item_idx != 0 {
			title = item_title(menu_item_at(main_menu, item_idx))
		}
		append(&titles, title)
	}

	return titles[:]
}

// Index of the item titled label (exact, else prefix), after the menu validated its items.
@(private = "file")
native_item :: proc(menu: ^NS.Object, label: string) -> (int, ^NS.Object) {
	send(nil, menu, "update")
	for pass in 0 ..< 2 {
		for item_idx in 0 ..< menu_count(menu) {
			item := menu_item_at(menu, item_idx)
			title := item_title(item)
			if title == label || pass == 1 && strings.has_prefix(title, label) {
				return item_idx, item
			}
		}
	}

	return -1, nil
}

@(private = "file")
native_item_titles :: proc(menu: ^NS.Object) -> string {
	titles := make([dynamic]string, context.temp_allocator)
	for item_idx in 0 ..< menu_count(menu) {
		if title := item_title(menu_item_at(menu, item_idx)); title != "" {
			append(&titles, title)
		}
	}

	return strings.join(titles[:], ", ", context.temp_allocator)
}

@(private = "file")
key_glyphs :: proc(item: ^NS.Object) -> string {
	key := odin_string(send(^NS.String, item, "keyEquivalent"))
	if key == "" do return "none"

	mask := send(NS.UInteger, item, "keyEquivalentModifierMask")
	builder := strings.builder_make(context.temp_allocator)
	if mask & (1 << 18) != 0 do strings.write_string(&builder, "⌃")
	if mask & (1 << 19) != 0 do strings.write_string(&builder, "⌥")
	if mask & (1 << 17) != 0 || key != strings.to_lower(key, context.temp_allocator) {
		strings.write_string(&builder, "⇧")
	}
	if mask & (1 << 20) != 0 do strings.write_string(&builder, "⌘")
	strings.write_string(&builder, strings.to_upper(key, context.temp_allocator))

	return strings.to_string(builder)
}

@(private = "file")
app_expect_menu_item :: proc(host: ^Sdl_Host, arg: string) {
	parts := strings.split(arg, "|", context.temp_allocator)
	step := fmt.tprintf("expect-menu-item:%s", arg)
	if len(parts) < 2 {
		report(host, false, step, "want Title|Item[|state]")
		return
	}

	menu := native_menu(parts[0])
	if menu == nil {
		report(
			host,
			false,
			step,
			fmt.tprintf(
				"no native menu %s; the menu bar has %s",
				parts[0],
				strings.join(native_menubar_titles(), ", ", context.temp_allocator),
			),
		)
		return
	}

	item_idx, item := native_item(menu, parts[1])
	want := ""
	if len(parts) > 2 do want = parts[2]

	if strings.has_prefix(want, "count=") {
		count := 0
		for other_idx in 0 ..< menu_count(menu) {
			if strings.has_prefix(item_title(menu_item_at(menu, other_idx)), parts[1]) {
				count += 1
			}
		}
		got := fmt.tprintf("count=%d", count)
		report(host, want == got, step, got)
		return
	}

	if item_idx < 0 {
		report(host, false, step, fmt.tprintf("no item %s; %s has %s", parts[1], parts[0], native_item_titles(menu)))
		return
	}

	got: string
	ok := true
	switch {
	case want == "":
		got = item_title(item)
	case want == "enabled" || want == "disabled":
		got = "disabled"
		if send(bool, item, "isEnabled") do got = "enabled"
		ok = got == want
	case want == "checked" || want == "unchecked" || want == "mixed":
		switch send(NS.Integer, item, "state") {
		case 1:
			got = "checked"
		case -1:
			got = "mixed"
		case:
			got = "unchecked"
		}
		ok = got == want
	case want == "highlighted":
		got = "not highlighted"
		if send(bool, item, "isHighlighted") do got = "highlighted"
		ok = got == want
	case strings.has_prefix(want, "key="):
		got = fmt.tprintf("key=%s", key_glyphs(item))
		ok = got == want
	case:
		got = "unknown state"
		ok = false
	}

	report(host, ok, step, got)
}

@(private = "file")
app_expect_menubar :: proc(host: ^Sdl_Host, arg: string) {
	titles := native_menubar_titles()
	want := strings.split(arg, ",", context.temp_allocator)
	ok := len(titles) == len(want)
	if ok {
		for title, title_idx in titles {
			if want[title_idx] != "*" && want[title_idx] != title do ok = false
		}
	}

	report(host, ok, fmt.tprintf("expect-menubar:%s", arg), strings.join(titles, ",", context.temp_allocator))
}

// Native menus open in a modal tracking loop that would stop the script, so menu:Title only
// validates a native menu and marks it open, and menu:Title|Item picks a native item directly.
@(private = "file")
app_menu :: proc(host: ^Sdl_Host, arg: string) {
	title, _, label := strings.partition(arg, "|")
	step := fmt.tprintf("menu:%s", arg)

	titled_menu := native_menu(title)
	if titled_menu != nil && label != "" {
		item_idx, item := native_item(titled_menu, label)
		if item_idx < 0 {
			report(
				host,
				false,
				step,
				fmt.tprintf("no item %s; %s has %s", label, title, native_item_titles(titled_menu)),
			)
			return
		}
		if !send(bool, item, "isEnabled") {
			report(host, false, step, "item disabled")
			return
		}

		send(nil, titled_menu, "performActionForItemAtIndex:", NS.Integer(item_idx))
		_ = sdl.SyncWindow(host.window)
		wake_frame(host)
		return
	}

	node, found := menubar_node(host, title)
	if !found {
		if menu := native_menu(title); menu != nil {
			native_menu_open(host, title)
			return
		}

		titles := strings.join(native_menubar_titles(), ", ", context.temp_allocator)
		report(
			host,
			false,
			step,
			fmt.tprintf("no menu %s in the window's menu bar or the native one (%s)", title, titles),
		)
		return
	}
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

// A native menu stays "open" for the script until esc, and validates its items as tracking would.
// Its items act on the key window, which the harness, never activating the app, may not have.
@(private = "file")
native_menu_open :: proc(host: ^Sdl_Host, title: string) {
	delete(host.script.native_open)
	host.script.native_open = strings.clone(title)

	if send(^NS.Object, ns_app(), "keyWindow") == nil {
		send(nil, ns_window(host), "makeKeyWindow")
		// An app that isn't active has no key window, however long it waits.
		active := send(bool, ns_app(), "isActive")
		if active && send(^NS.Object, ns_app(), "keyWindow") == nil && wait_window_state(host) {
			return
		}
	}

	state_wait = {}
	send(nil, native_menu(title), "update")
}

// Esc, Left and Right act on an open native menu the way menu tracking does.
native_menu_key :: proc(host: ^Sdl_Host, arg: string) -> bool {
	open := host.script.native_open
	if open == "" do return false

	switch arg {
	case "esc":
		delete(host.script.native_open)
		host.script.native_open = ""
	case "left", "right":
		// A rerun while the window becomes key has already moved; it only opens that menu again.
		if state_wait.step == host.script.at && state_wait.until > 0 {
			native_menu_open(host, strings.clone(open, context.temp_allocator))
			return true
		}

		titles := native_menubar_titles()
		open_idx := 0
		for title, title_idx in titles {
			if title == open do open_idx = title_idx
		}

		move_by := len(titles) - 1
		if arg == "right" do move_by = 1
		open_idx = (open_idx + move_by) % len(titles)
		native_menu_open(host, titles[open_idx])
	case:
		return false
	}

	return true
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
PANEL_PICK_SECONDS :: 3

@(private = "file")
open_panel :: proc(host: ^Sdl_Host) -> (panel: ^NS.Object, kind: string) {
	panel_class := objc.objc_lookUpClass("NSSavePanel")
	windows := send(^NS.Object, ns_app(), "windows")
	for window_idx in 0 ..< int(send(NS.UInteger, windows, "count")) {
		window := send(^NS.Object, windows, "objectAtIndex:", NS.UInteger(window_idx))
		if send(bool, window, "isKindOfClass:", panel_class) && send(bool, window, "isVisible") {
			sheet := send(^NS.Object, ns_window(host), "attachedSheet")
			window_kind := "window"
			if sheet == window do window_kind = "sheet"
			return window, window_kind
		}
	}

	return nil, "none"
}

@(private = "file")
app_panel :: proc(host: ^Sdl_Host, command, arg: string) {
	step := command
	if arg != "" do step = fmt.tprintf("%s:%s", command, arg)

	panel, kind := open_panel(host)
	// AppKit attaches and removes sheets with an animation, later still while another one closes.
	if command == "expect-panel" {
		if kind != arg && wait_window_state(host) do return
		state_wait = {}
		report(host, kind == arg, step, kind)
		return
	}
	if command == "panel-pick" && !strings.contains(arg, "/") && panel == nil {
		palette_pick(host, arg, step)
		return
	}
	// Pressing Open closes the panel before the pick reports back.
	if command == "panel-pick" && host.script.pick_until != 0 {
		panel_pick_poll(host, arg, step)
		return
	}
	if panel == nil {
		if wait_window_state(host) do return
		state_wait = {}
		report(host, false, step, "no open or save panel is shown")
		return
	}
	state_wait = {}

	switch command {
	case "panel-cancel":
		send(nil, panel, "cancel:", panel)
	case "panel-pick":
		path := strings.split(arg, "|", context.temp_allocator)[0]
		full, _ := filepath.abs(path, context.temp_allocator)
		dir, _ := os.split_path(full)
		host.script.pick_until = real_now(host) + PANEL_PICK_SECONDS
		dir_url := send(^NS.Object, ns_class("NSURL"), "fileURLWithPath:", ns_string(dir))
		send(nil, panel, "setDirectoryURL:", dir_url)
		panel_pick_poll(host, arg, step)
	case "expect-panel-option":
		name, _, want := strings.partition(arg, "=")
		got: string
		switch name {
		case "multiple":
			got = "off"
			if send(bool, panel, "allowsMultipleSelection") do got = "on"
		case "directories":
			got = "off"
			if send(bool, panel, "canChooseDirectories") do got = "on"
		case "filter":
			types := send(^NS.Object, panel, "allowedContentTypes")
			exts := make([dynamic]string, context.temp_allocator)
			for type_idx in 0 ..< int(send(NS.UInteger, types, "count")) {
				type := send(^NS.Object, types, "objectAtIndex:", NS.UInteger(type_idx))
				extension_ns := send(^NS.String, type, "preferredFilenameExtension")
				append(&exts, odin_string(extension_ns))
			}
			got = strings.join(exts[:], ",", context.temp_allocator)
		}

		report(host, got == want, step, got)
	}
}

@(private = "file")
panel_pick_poll :: proc(host: ^Sdl_Host, arg, step: string) {
	path := strings.split(arg, "|", context.temp_allocator)[0]
	full, _ := filepath.abs(path, context.temp_allocator)
	dir, file := os.split_path(full)

	script := &host.script
	running, error := panel_pick_file(file)
	if running {
		script.at -= 1
		script_settle(host, 0.1)
		return
	}

	script.pick_until = 0
	if error == "" do return

	report(host, false, step, fmt.tprintf("%s: %s in %s", error, file, dir))
	if panel, _ := open_panel(host); panel != nil {
		send(nil, panel, "cancel:", panel)
	}
}

@(private = "file")
palette: struct {
	asked:    bool,
	original: objc.IMP,
}

// Notes when the app asks the system for the Emoji & Symbols palette (NSApp
// orderFrontCharacterPalette:). macOS only shows it for the active app, which a test app is not.
palette_watch :: proc() {
	if palette.original != nil do return

	method := objc.class_getInstanceMethod(
		objc.objc_lookUpClass("NSApplication"),
		objc.sel_registerName("orderFrontCharacterPalette:"),
	)
	if method == nil do return

	palette.original = objc.method_setImplementation(method, objc.IMP(rawptr(on_palette)))
}

@(private = "file")
on_palette :: proc "c" (self: NS.id, cmd: NS.SEL, sender: NS.id) {
	palette.asked = true
	(proc "c" (self: NS.id, cmd: NS.SEL, sender: NS.id))(palette.original)(self, cmd, sender)
}

// A pick in the palette reaches the app as the input system's insertText: on the key window's
// text input view, which SDL posts as text input. A test app is never key, so SDL would drop the
// call; the harness posts that event itself.
@(private = "file")
palette_pick :: proc(host: ^Sdl_Host, text, step: string) {
	if !palette.asked {
		report(host, false, step, "no Emoji & Symbols palette or open panel is shown")
		return
	}
	if !sdl.TextInputActive(host.window) {
		report(host, false, step, "no field takes text input")
		return
	}

	push_at(host, ev_text(host, text, false), STEP_GAP)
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

@(private = "file")
app_expect_open_with :: proc(host: ^Sdl_Host, command, ext: string) {
	step := fmt.tprintf("%s:%s", command, ext)
	tmp, _ := os.temp_directory(context.temp_allocator)
	probe := fmt.tprintf("%s/dui-probe-%d%s", tmp, posix.getpid(), ext)
	_ = os.write_entire_file(probe, "")
	defer os.remove(probe)

	url := send(^NS.Object, ns_class("NSURL"), "fileURLWithPath:", ns_string(probe))
	workspace := send(^NS.Object, ns_class("NSWorkspace"), "sharedWorkspace")
	bundle := send(^NS.Object, ns_class("NSBundle"), "mainBundle")
	bundle_url := send(^NS.Object, bundle, "bundleURL")
	own := odin_string(send(^NS.String, bundle_url, "path"))

	apps := make([dynamic]string, context.temp_allocator)
	if command == "expect-default-app" {
		app := send(^NS.Object, workspace, "URLForApplicationToOpenURL:", url)
		if app != nil {
			append(&apps, odin_string(send(^NS.String, app, "path")))
		}
	} else {
		list := send(^NS.Object, workspace, "URLsForApplicationsToOpenURL:", url)
		for app_idx in 0 ..< int(send(NS.UInteger, list, "count")) {
			app := send(^NS.Object, list, "objectAtIndex:", NS.UInteger(app_idx))
			append(&apps, odin_string(send(^NS.String, app, "path")))
		}
	}

	found := false
	for app in apps {
		if app == own do found = true
	}

	shown := apps[:min(len(apps), 3)]
	got := fmt.tprintf(
		"%s is not among %d apps: %s",
		own,
		len(apps),
		strings.join(shown, ", ", context.temp_allocator),
	)
	report(host, found, step, got)
}

script_app_reset :: proc() {
	if transition.lock > 0 do posix.close(transition.lock)
	transition = {}
	state_wait = {}
	new_window = {}
	relaunching = false
	blur_window = nil
	focus_until, focus_asked = 0, 0
	focus_ready = false
	palette.asked = false
}
