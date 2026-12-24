#+build !js
package dui

import "base:runtime"
import "core:math"
import "core:mem"
import "core:strings"
import "core:sync"
import sdl "libs/sdl3"

// dui's side of an SDL window: input, focus, cursor, IME, VoiceOver and native menus, without
// drawing or a loop. dui.run uses it; apps with their own loop and renderer can too.
Window :: struct {
	window:           ^sdl.Window,
	ui:               ^UI,
	out:              ^Output,
	fixed_prefs:      bool,
	scale:            f32,
	vibrancy_set:     bool,
	vibrancy_dark:    bool,
	cursors:          [Cursor]^sdl.Cursor,
	cursor:           Cursor,
	ime_rect:         Rect,
	hid_pointer:      bool,
	wake_event:       u32,
	settings_event:   u32,
	quit_on_close:    bool,
	secure_input:     bool,
	a11y:             rawptr,
	a11y_dirty:       bool,
	// Build the accessibility tree with no assistive technology on: the app or a script reads it.
	keep_a11y:        bool,
	announce:         [dynamic]Announcement,
	alt_alone:        bool,
	selection:        Selection_Note,
	title:            string,
	// A window opened after the first (open_window): app-wide menus, Dock, hot keys and
	// listeners stay with the first one.
	extra:            bool,
	// The first window only hides when closed, until it is shown again.
	closed:           bool,
	// How many of the app's windows are open, this one included. dui.run keeps it; at 0, in an app
	// with its own loop, the first window quits when closed and an extra one never does.
	open_windows:     int,
	// Set before window_attach. custom_titlebar: the content runs up under a transparent title
	// bar, which the app draws itself (see titlebar_inset and window_drag_area). maximize: the
	// window fills the screen's usable area, without the menu bar and the Dock.
	custom_titlebar:  bool,
	maximize:         bool,
	// Set before window_gpu_open: frames per second instead of the display's refresh rate, for
	// the scheduler's budget and window_frame_wait. 0 follows the display.
	hz:               f64,
	native_cursors:   [Cursor]rawptr,
	hit_test:         bool,
	toolbar_hidden:   bool, // hidden for full screen, see window_titlebar_restyle
	// The device and renderer of window_gpu_open (sdl_window_gpu.odin).
	gpu_device:       Native_Device,
	gpu:              Renderer,
	gpu_setup:        Gpu_Setup,
	gpu_user:         rawptr,
	painted:          bool,
	direct_ok:        bool,
	last_paint_ns:    u64,
	idle_trimmed:     bool,
	// No display is attached (a closed lid, a headless Mac): nothing is painted.
	headless:         bool,
	// Opened hidden (Config.hidden or a hidden test script): keeps painting offscreen.
	offscreen:        bool,
	// Non-activated test script windows open behind desktop windows and ignore .OCCLUDED.
	ignore_occlusion: bool,
	// Scripts simulate the last display going away.
	detached:         bool,
	// Runs between rendering and presenting, e.g. to take a screenshot.
	on_rendered:      proc(win: ^Window),
}

Window_Change :: enum u8 {
	Quit,
	Density,
	Repaint,
	Display,
	Wake,
}

Window_Changes :: bit_set[Window_Change;u8]

// Set for a hidden script run that needs no OS window (script_windowless). SDL then runs on its
// dummy video driver, so nothing connects to the window server, and the frames are painted only
// into the renderer's own texture. What talks to AppKit about the app or its window is skipped.
@(private)
windowless: bool

// What a windowless run has in place of a display: a Retina Mac's scale, and the space its unified
// title bar takes (where the zoom button ends, and the height).
@(private)
WINDOWLESS_SCALE :: 2
@(private)
WINDOWLESS_TITLEBAR :: Vec2{79, 52}

window_attach :: proc(win: ^Window, window: ^sdl.Window, ui: ^UI) {
	win.window = window
	win.ui = ui
	// Trackpad momentum comes as wheel events, and a click on an inactive window acts at once.
	_ = sdl.SetHint(sdl.HINT_MAC_SCROLL_MOMENTUM, "1")
	_ = sdl.SetHint(sdl.HINT_MOUSE_FOCUS_CLICKTHROUGH, "1")
	// SDL's own quit after the last window's close would skip an edited document's Save prompt.
	_ = sdl.SetHint(sdl.HINT_QUIT_ON_LAST_WINDOW_CLOSE, "0")
	for cursor in Cursor {
		win.cursors[cursor] = sdl.CreateSystemCursor(sdl_cursor(cursor))
	}

	if !win.extra {
		win.wake_event = sdl.RegisterEvents(1)
		win.settings_event = sdl.RegisterEvents(1)
		shell_wake_event = win.wake_event
	}

	_ = sdl.StartTextInput(window)

	ui.prefers_reduced_motion = !win.fixed_prefs && system_prefers_reduced_motion()
	ui.prefers_dark = !win.fixed_prefs && system_prefers_dark()
	if !win.fixed_prefs {
		ui.system = system_settings_read()
		if !win.extra do system_settings_watch(win.settings_event)
	}

	system_watch_zoom(window)
	system_watch_pinch(window)
	if !win.extra {
		system_watch_reopen(window)
		menubar_install(win)
	}

	ui.app_menu.native_toolbar = NATIVE_TOOLBAR
	window_platform_attach(win)
	ui.density = window_density(win)
	win.offscreen = .HIDDEN in sdl.GetWindowFlags(window)
	window_sync_visible(win)
	a11y_attach(win)
}

// SDL updates its flags before queuing events. Use the complete set on restore:
// an exposed window can still be minimized, and showing one clears minimization.
@(private)
window_sync_visible :: proc(win: ^Window) {
	flags: sdl.WindowFlags
	if win.window != nil do flags = sdl.GetWindowFlags(win.window)
	if .HIDDEN not_in flags do win.offscreen = false
	visible :=
		flags & {.HIDDEN, .MINIMIZED} == {} && (win.ignore_occlusion || .OCCLUDED not_in flags)
	input_window_visible(win.ui, win.offscreen || visible)
}

// Always allow the first paint and frames needed for readback.
@(private)
window_paused :: proc(win: ^Window) -> bool {
	return win.last_paint_ns != 0 && !win.ui.window_visible && !window_readback(win)
}

// scale stands in for the real display scale when script mode simulates one.
@(private)
window_density :: proc(win: ^Window) -> f32 {
	if win.scale > 0 do return win.scale

	return sdl.GetWindowPixelDensity(win.window) * window_units(win.window)
}

// SDL's window coordinates per dui point. On Windows SDL's sizes, positions and pointer
// coordinates are pixels and the display scale is left to the app; elsewhere they are points.
@(private)
window_units :: proc(window: ^sdl.Window) -> f32 {
	when ODIN_OS == .Windows {
		if scale := sdl.GetWindowDisplayScale(window); scale > 0 do return scale
	}
	return 1
}

// window_units before the window exists, from the display it opens on.
@(private)
display_units :: proc() -> f32 {
	when ODIN_OS == .Windows {
		if scale := sdl.GetDisplayContentScale(sdl.GetPrimaryDisplay()); scale > 0 do return scale
	}
	return 1
}

@(private)
to_units :: proc(size: [2]i32, units: f32) -> [2]i32 {
	if units == 1 do return size
	return {i32(math.round(f32(size.x) * units)), i32(math.round(f32(size.y) * units))}
}

window_detach :: proc(win: ^Window) {
	window_gpu_close(win)
	if win.secure_input do system_secure_input(false)
	drop_forget(win)
	menubar_forget(win)
	a11y_detach(win)
	window_platform_detach(win)
	if win.hit_test do _ = sdl.SetWindowHitTest(win.window, nil, nil)

	for cursor in win.cursors {
		if cursor != nil do sdl.DestroyCursor(cursor)
	}

	delete(win.announce)
	delete(win.title)
	win^ = {}
}

// Wakes a loop blocked in SDL_WaitEvent. window_event reports it as .Wake.
window_wake :: proc(win: ^Window) {
	event: sdl.Event
	event.type = sdl.EventType(win.wake_event)
	_ = sdl.PushEvent(&event)
}

window_event :: proc(win: ^Window, event: ^sdl.Event) -> Window_Changes {
	changes := window_input(win, event)
	window_gpu_changes(win, changes)
	return changes
}

@(private)
window_input :: proc(win: ^Window, event: ^sdl.Event) -> Window_Changes {
	ui := win.ui
	units := window_units(win.window)
	if u32(event.type) == win.wake_event {
		if event.user.code == PANEL_CLOSED_CODE {
			closed := (^Panel_Closed)(event.user.data1)
			input_file_panel(ui, closed.paths, closed.error)
			panel_closed_free(closed)
		}
		if event.user.code == QUIT_CODE do return {.Wake, .Quit}
		return {.Wake}
	}

	if u32(event.type) == win.settings_event {
		window_read_settings(win)
		return {.Repaint}
	}

	#partial switch event.type {
	case .QUIT:
		return window_quit(win)

	// On macOS closing the last window leaves the app running; the Dock icon reopens it.
	// An edited document asks the app first (close_requested).
	case .WINDOW_CLOSE_REQUESTED:
		if ui.shell.doc.used && ui.shell.doc.edited {
			ui.shell.close_requested = true
			ui.dirty = true
			return {.Repaint}
		}

		return window_close(win)

	case .MOUSE_MOTION:
		if event.motion.which == sdl.TOUCH_MOUSEID do return {}

		ui.pointer.typing = false
		input_pointer_move(ui, Vec2{event.motion.x, event.motion.y} / units)

	case .MOUSE_BUTTON_DOWN, .MOUSE_BUTTON_UP:
		if event.button.which == sdl.TOUCH_MOUSEID do return {}

		win.alt_alone = false
		button: Mouse_Button
		switch event.button.button {
		case sdl.BUTTON_LEFT:
			button = .Left
		case sdl.BUTTON_RIGHT:
			button = .Right
		case sdl.BUTTON_MIDDLE:
			button = .Middle
		case sdl.BUTTON_X1:
			button = .Back
		case sdl.BUTTON_X2:
			button = .Forward
		case:
			return {}
		}

		ui.mods = mods_of(sdl.GetModState())
		is_down := event.type == .MOUSE_BUTTON_DOWN
		input_pointer_button(ui, button, is_down, Vec2{event.button.x, event.button.y} / units)

	case .MOUSE_WHEEL:
		// AppKit's deltas already follow natural scrolling; FLIPPED only says they were turned.
		delta_x := -event.wheel.x
		delta_y := event.wheel.y

		delta := Vec2{delta_x, delta_y} * wheel_notch(ui)
		note, noted := wheel_note_take()
		precise := noted && note.precise
		// SDL's direction, AppKit's pixels.
		if precise {
			delta = {
				abs(f32(note.delta.x)) * math.sign(delta_x),
				abs(f32(note.delta.y)) * math.sign(delta_y),
			}
		}
		input_wheel(ui, delta, Vec2{event.wheel.mouse_x, event.wheel.mouse_y} / units, precise)

	case .PINCH_BEGIN:
		input_pinch(ui, .Began)

	case .PINCH_UPDATE:
		ui.mods = mods_of(sdl.GetModState())
		input_zoom(ui, event.pinch.scale, ui.pointer.raw_pos)

	case .PINCH_END:
		pinch_phase := Pinch_Phase.Ended
		if pinch_end_cancelled() do pinch_phase = .Cancelled
		input_pinch(ui, pinch_phase)

	case .FINGER_DOWN, .FINGER_MOTION, .FINGER_UP, .FINGER_CANCELED:
		device := sdl.GetTouchDeviceType(event.tfinger.touchID)
		if device == .INDIRECT_ABSOLUTE || device == .INDIRECT_RELATIVE {
			return {}
		}

		pos := Vec2{event.tfinger.x, event.tfinger.y} * ui.size
		time := f64(event.tfinger.timestamp) / 1e9
		#partial switch event.type {
		case .FINGER_DOWN:
			input_touch(ui, .Down, pos, time)
		case .FINGER_MOTION:
			input_touch(ui, .Move, pos, time)
		case .FINGER_UP:
			input_touch(ui, .Up, pos, time)
		case:
			input_touch(ui, .Cancel, pos, time)
			input_pointer_cancel(ui)
		}

	case .WINDOW_MOUSE_LEAVE:
		ui.pointer.inside = false
		ui.pointer.raw_moved = true

	case .SYSTEM_THEME_CHANGED:
		if !win.fixed_prefs do ui.prefers_dark = system_prefers_dark()
		ui.dirty = true

	case .WINDOW_FOCUS_GAINED:
		window_read_settings(win)
		input_window_focus(ui, true)
		menubar_focus(win)
		a11y_window_focus(win, true)

	case .WINDOW_FOCUS_LOST:
		input_window_focus(ui, false)
		a11y_window_focus(win, false)

	case .WINDOW_PIXEL_SIZE_CHANGED, .WINDOW_DISPLAY_SCALE_CHANGED:
		when ODIN_OS == .Windows {
			if event.type == .WINDOW_DISPLAY_SCALE_CHANGED do window_keep_points(win.window, ui.size)
		}
		ui.density = window_density(win)
		shapes_clear(ui)
		a11y_update(win)
		return {.Density, .Repaint}

	case .WINDOW_RESIZED:
		window_titlebar_measure(win)
		return {.Repaint}

	case .WINDOW_ENTER_FULLSCREEN, .WINDOW_LEAVE_FULLSCREEN:
		window_titlebar_restyle(win)
		return {.Repaint}

	case .WINDOW_OCCLUDED:
		if !win.ignore_occlusion && !win.offscreen do input_window_visible(ui, false)

	case .WINDOW_MINIMIZED, .WINDOW_HIDDEN:
		if !win.offscreen do input_window_visible(ui, false)
		when ODIN_OS == .Linux {
			// Unmapping a Wayland surface can leave Vulkan waiting for the
			// old surface's frame callback on the next presentation.
			if event.type == .WINDOW_HIDDEN &&
			   win.gpu_device != nil &&
			   string(sdl.GetCurrentVideoDriver()) == "wayland" {
				win.gpu.reset_swapchain = true
			}
		}

	// Windows doesn't always expose a restored window.
	case .WINDOW_SHOWN, .WINDOW_MAXIMIZED, .WINDOW_EXPOSED, .WINDOW_RESTORED:
		if event.type == .WINDOW_SHOWN {
			win.offscreen = false
			win.closed = false
		}
		window_sync_visible(win)
		return {.Repaint}

	case .WINDOW_DISPLAY_CHANGED, .DISPLAY_ADDED, .DISPLAY_REMOVED:
		return {.Display}

	case .KEY_DOWN, .KEY_UP:
		key := key_of(event.key.key)
		mods := mods_of(event.key.mod)
		ui.mods = mods
		if event.key.key == sdl.K_LALT || event.key.key == sdl.K_RALT {
			if event.type == .KEY_DOWN {
				win.alt_alone = !event.key.repeat || win.alt_alone
			} else if win.alt_alone {
				win.alt_alone = false
				if ui.host.platform == .Mac {
					return {}
				}

				input_key(ui, .Alt, {})
				input_key(ui, .Alt, {}, false)
			}
		} else if event.type == .KEY_DOWN {
			win.alt_alone = false
		}
		if key == .None do return {}

		if event.type == .KEY_DOWN && ui.host.platform == .Mac {
			if changes, handled := app_key_equivalent(win, key, mods); handled {
				return changes
			}
		}
		code, location := code_of(event.key.scancode)
		shifted := Key.None
		if .Shift in mods && (key < .A || key > .Z) {
			shifted = key_of(layout_shifted(event.key.scancode))
		}

		input_key(
			ui,
			key,
			mods,
			event.type == .KEY_DOWN,
			event.key.repeat,
			code,
			location,
			shifted,
		)

	// SDL reports Finder and Dock open requests and URL events as drops on no window.
	case .DROP_FILE:
		on_window := event.drop.windowID != 0
		shell_receive(
			ui,
			string(event.drop.data),
			on_window,
			Vec2{event.drop.x, event.drop.y} / units,
		)
		if !on_window do window_bring_back(win)

	case .DROP_COMPLETE:
		shell_complete(ui)
		input_drag_over(ui, false, {})

	case .TEXT_INPUT:
		input_text(ui, string(event.text.text))

	case .DROP_TEXT:
		input_drop_text(ui, string(event.drop.data), Vec2{event.drop.x, event.drop.y} / units)

	case .DROP_BEGIN, .DROP_POSITION:
		input_drag_over(ui, true, Vec2{event.drop.x, event.drop.y} / units)

	case .TEXT_EDITING:
		composition := string(event.edit.text)
		cursor := len(composition)
		selected := 0
		if event.edit.start >= 0 {
			cursor = char_to_byte(composition, int(event.edit.start))
			selected =
				char_to_byte(composition, int(event.edit.start + max(event.edit.length, 0))) -
				cursor
		}
		input_compose(ui, composition, cursor, selected)
	}

	return {}
}

// The App and Window menu commands every macOS app answers: Quit, Hide, Hide Others, Minimize.
@(private)
app_key_equivalent :: proc(win: ^Window, key: Key, mods: Mods) -> (Window_Changes, bool) {
	switch {
	case mods == {.Cmd} && key == .Q:
		return window_quit(win), true
	case mods == {.Cmd} && key == .H:
		system_hide_app(false)
		return {}, true
	case mods == {.Cmd, .Alt} && key == .H:
		system_hide_app(true)
		return {}, true
	case mods == {.Cmd} && key == .W:
		if win.ui.closes_tab do return {}, false
		if has_modal_layer(win.ui) do return {}, true

		event: sdl.Event
		event.type = .WINDOW_CLOSE_REQUESTED
		event.window.windowID = sdl.GetWindowID(win.window)
		_ = sdl.PushEvent(&event)
		return {}, true
	case mods == {.Cmd} && key == .M:
		_ = sdl.MinimizeWindow(win.window)
		return {}, true
	}

	return {}, false
}

// Quits, or asks the app first when it watches quit_requested; the window comes back to ask.
@(private)
window_quit :: proc(win: ^Window) -> Window_Changes {
	shell := &win.ui.shell
	if !shell.quit_watch do return {.Quit}

	shell.quit_requested = true
	win.ui.dirty = true
	window_bring_back(win)
	return {.Repaint}
}

@(private)
QUIT_CODE :: 2

// Closing the last window quits, except on macOS without quit_on_close. The first window holds the
// app's shared state, so it hides instead of going away.
@(private)
window_close :: proc(win: ^Window) -> Window_Changes {
	last := win.open_windows == 1 || (win.open_windows == 0 && !win.extra)
	if last && (win.ui.host.platform != .Mac || win.quit_on_close) {
		return window_quit(win)
	}

	win.closed = true
	if win.extra do return {}

	_ = sdl.HideWindow(win.window)
	window_sync_visible(win)
	input_window_focus(win.ui, false)
	return {}
}

// When a display comes back after none was attached, the window moves onto one if it is off
// every display, as AppKit does.
@(private)
window_reattach :: proc(win: ^Window) {
	x, y, w, h: i32
	_ = sdl.GetWindowPosition(win.window, &x, &y)
	_ = sdl.GetWindowSize(win.window, &w, &h)

	count: i32
	displays := sdl.GetDisplays(&count)
	defer sdl.free(displays)

	for display in displays[:count] {
		area: sdl.Rect
		if sdl.GetDisplayUsableBounds(display, &area) &&
		   x < area.x + area.w &&
		   x + w > area.x &&
		   y < area.y + area.h &&
		   y + h > area.y {
			return
		}
	}

	_ = sdl.SetWindowPosition(win.window, sdl.WINDOWPOS_CENTERED, sdl.WINDOWPOS_CENTERED)
}

// Opening a file or URL shows the window again if it was closed, minimized or the app hidden.
@(private)
window_bring_back :: proc(win: ^Window) {
	native_app_unhide()
	flags := sdl.GetWindowFlags(win.window)
	if .HIDDEN in flags do _ = sdl.ShowWindow(win.window)
	if .MINIMIZED in flags do _ = sdl.RestoreWindow(win.window)
}

// Reads the OS settings again after the OS said they changed; scripts set them instead.
@(private)
window_read_settings :: proc(win: ^Window) {
	ui := win.ui
	if !win.fixed_prefs {
		ui.prefers_reduced_motion = system_prefers_reduced_motion()
		ui.system = system_settings_read()
	}
	ui.dirty = true
}

// Call after each frame_end. Returns true when another frame should run right away, after a
// native menu closed.
window_apply :: proc(win: ^Window, out: ^Output) -> (again: bool) {
	window_collect(win, out)
	return window_flush(win)
}

@(private)
window_collect :: proc(win: ^Window, out: ^Output) {
	win.out = out
	a11y_tree_sync(win)
	if out.a11y_changed do sync.atomic_store(&win.a11y_dirty, true)
	menubar_sync(win)
	vibrancy_sync(win)
	if !win.extra {
		shell_sync(win)
	}

	if win.ui.shell.close_now {
		win.ui.shell.close_now = false
		if .Quit in window_close(win) {
			event: sdl.Event
			event.type = .QUIT
			_ = sdl.PushEvent(&event)
		}
	}

	if win.ui.shell.quit_now {
		win.ui.shell.quit_now = false
		event: sdl.Event
		event.type = sdl.EventType(win.wake_event)
		event.user.code = QUIT_CODE
		_ = sdl.PushEvent(&event)
	}

	if len(win.ui.shell.drag_areas) > 0 && !win.hit_test {
		win.hit_test = sdl.SetWindowHitTest(win.window, window_hit_test, win)
		titlebar_moves_install()
	}

	for message in out.announce {
		text := strings.clone(message.text, context.temp_allocator)
		append(&win.announce, Announcement{text, message.assertive})
	}

	if out.selection.id != 0 {
		win.selection = out.selection
	}
}

@(private)
window_flush :: proc(win: ^Window) -> (again: bool) {
	out := win.out
	if out == nil do return false

	// Typing hides the pointer until it moves, as macOS does.
	if out.hide_pointer != win.hid_pointer {
		win.hid_pointer = out.hide_pointer
		if win.hid_pointer {
			_ = sdl.HideCursor()
		} else {
			_ = sdl.ShowCursor()
		}
		if win.native_cursors[.Default] != nil do native_pointer_hide(win.hid_pointer)
	}

	window_sync_cursor(win, out.cursor)

	want_text := out.ime.active || out.ime.text
	if want_text != sdl.TextInputActive(win.window) {
		if want_text {
			_ = sdl.StartTextInput(win.window)
		} else {
			_ = sdl.StopTextInput(win.window)
		}
	}

	if out.ime.reset {
		_ = sdl.ClearComposition(win.window)
	}

	if out.ime.active {
		ime_rect := out.ime.rect
		if ime_rect != win.ime_rect {
			win.ime_rect = ime_rect
			units := window_units(win.window)
			input_area := sdl.Rect {
				i32(ime_rect.x * units),
				i32(ime_rect.y * units),
				i32(max(ime_rect.w * units, 1)),
				i32(ime_rect.h * units),
			}
			_ = sdl.SetTextInputArea(win.window, &input_area, 0)
		}
	}

	window_sync_secure(win, out)

	if out.title != win.title {
		delete(win.title)
		win.title = strings.clone(out.title)
		_ = sdl.SetWindowTitle(
			win.window,
			strings.clone_to_cstring(win.title, context.temp_allocator),
		)
	}

	// A request arriving during the update must survive for the next wake.
	if sync.atomic_exchange(&win.a11y_dirty, false) || len(win.announce) > 0 {
		zone(.A11y_Update)
		a11y_update(win)
	}
	clear(&win.announce)
	win.selection = {}

	if out.menu != nil {
		pick := menu_popup(win, out.menu)
		input_menu_result(win.ui, pick)
		if win.ui.pointer.down[.Right] {
			input_pointer_button(win.ui, .Right, false, win.ui.pointer.raw_pos)
		}
		again = true
	}

	return again
}

// On macOS the cursor is AppKit's, set while the pointer is over the window, and set again when
// AppKit changed it (a menu, the title bar). A plain arrow is left alone, so AppKit's resize
// cursors at the window edges stay.
@(private)
window_sync_cursor :: proc(win: ^Window, cursor: Cursor) {
	native := win.native_cursors[cursor]
	if native == nil {
		if cursor != win.cursor {
			win.cursor = cursor
			_ = sdl.SetCursor(win.cursors[cursor])
		}
		return
	}

	if sdl.GetMouseFocus() != win.window do return

	changed := cursor != win.cursor
	if changed || (cursor != .Default && native_cursor_slipped(native)) {
		win.cursor = cursor
		native_cursor_set(native)
		if changed do native_cursor_rects_changed(win.window)
	}
}

@(private)
window_hit_test :: proc "c" (
	window: ^sdl.Window,
	area: ^sdl.Point,
	data: rawptr,
) -> sdl.HitTestResult {
	context = runtime.default_context()
	win := (^Window)(data)
	if win.ui == nil do return .NORMAL

	if window_drag_at(win.ui, Vec2{f32(area.x), f32(area.y)} / window_units(window)) do return .DRAGGABLE
	return .NORMAL
}

// A focused or edited password field turns on secure event input, so other apps can't read its keys, and
// asks the OS for no autocorrect or predictions; anything else turns both off again.
@(private)
window_sync_secure :: proc(win: ^Window, out: ^Output) {
	secure := win.ui.window_focused && out.ime.secure
	if win.ui.window_focused && !secure {
		secure = a11y_focus_password(win.ui)
	}

	if secure == win.secure_input do return

	win.secure_input = secure
	if secure && secure_input_hook != nil {
		secure_input_hook(true)
	}
	system_secure_input(secure)
	if !secure && secure_input_hook != nil {
		secure_input_hook(false)
	}

	props := sdl.CreateProperties()
	defer sdl.DestroyProperties(props)

	kind := sdl.TextInputType.TEXT
	if secure do kind = sdl.TextInputType.TEXT_PASSWORD_HIDDEN
	_ = sdl.SetNumberProperty(props, sdl.PROP_TEXTINPUT_TYPE_NUMBER, i64(kind))
	_ = sdl.SetBooleanProperty(props, sdl.PROP_TEXTINPUT_AUTOCORRECT_BOOLEAN, !secure)
	_ = sdl.StopTextInput(win.window)
	_ = sdl.StartTextInputWithProperties(win.window, props)
}

// Fills the host's clipboard procs with the system clipboard (on macOS the general pasteboard):
// text, HTML, file URLs, images and the change count. dui.run does this; apps with their own loop
// call it before ui_init.
window_clipboard :: proc(host: ^Host) {
	host.clipboard_get = window_clipboard_get
	host.clipboard_set = window_clipboard_set
	host.clipboard_set_html = window_clipboard_set_html
	host.clipboard_files = window_clipboard_files
	host.clipboard_count = window_clipboard_count
	host.clipboard_image = window_clipboard_image
	host.clipboard_set_image = window_clipboard_set_image
	host.primary_get = window_primary_get
	host.primary_set = window_primary_set
}

// Plain text, else the text of the HTML apps that offer only rich text put there.
window_clipboard_get :: proc(user: rawptr, allocator: mem.Allocator) -> string {
	when DUI_TEST {
		if script_args.no_gpu do return strings.clone(no_gpu_clip, allocator)
		if clip_scripted do return script_clip_read(true, allocator)
	}

	return clip_read_text(allocator)
}

// Promises the text; the pasteboard asks for it only when something pastes.
window_clipboard_set :: proc(user: rawptr, text: string) {
	window_clipboard_set_html(user, text, "")
}

window_clipboard_set_html :: proc(user: rawptr, text, html: string) {
	when DUI_TEST {
		if script_args.no_gpu {
			delete(no_gpu_clip)
			no_gpu_clip = strings.clone(text)
			no_gpu_clip_count += 1
			return
		}
		if clip_scripted && script_clip.fail do return
	}

	clip_write(text, html)
}

window_clipboard_files :: proc(user: rawptr, allocator: mem.Allocator) -> []string {
	return clip_read_files(allocator)
}

window_clipboard_count :: proc(user: rawptr) -> int {
	when DUI_TEST {
		if script_args.no_gpu do return no_gpu_clip_count
	}
	return clip_count()
}

window_clipboard_image :: proc(
	user: rawptr,
	allocator: mem.Allocator,
) -> (
	bytes: []u8,
	mime: string,
) {
	return clip_read_image(allocator)
}

window_clipboard_set_image :: proc(user: rawptr, bytes: []u8, mime: string) {
	when DUI_TEST {
		if clip_scripted && script_clip.fail do return
	}

	clip_write_image_data(bytes, mime)
}

window_primary_get :: proc(user: rawptr, allocator: mem.Allocator) -> string {
	primary := sdl.GetPrimarySelectionText()
	if primary == nil do return ""

	defer sdl.free(primary)

	return strings.clone(string(cstring(primary)), allocator)
}

window_primary_set :: proc(user: rawptr, text: string) {
	when ODIN_OS == .Darwin {
		_ = sdl.SetPrimarySelectionText(strings.clone_to_cstring(text, context.temp_allocator))
	} else {
		clip_write_primary(text)
	}
}

// Pixels per mouse notch, as Chromium and Safari scroll on macOS.
@(private)
WHEEL_STEP :: 40

// Points per notch down and across. Windows' Mouse settings set lines (or a screen) per notch
// and characters per tilt; 3, their default, is WHEEL_STEP.
@(private)
wheel_notch :: proc(ui: ^UI) -> Vec2 {
	when ODIN_OS == .Windows {
		return system_wheel_notch(ui.size.y)
	} else {
		return {WHEEL_STEP, WHEEL_STEP}
	}
}

@(private)
sdl_cursor :: proc(cursor: Cursor) -> sdl.SystemCursor {
	switch cursor {
	case .Default:
		return .DEFAULT
	case .Pointer:
		return .POINTER
	case .Text:
		return .TEXT
	case .Grab:
		return .POINTER
	case .Grabbing, .Move:
		return .MOVE
	case .Resize_EW:
		return .EW_RESIZE
	case .Resize_NS:
		return .NS_RESIZE
	case .Not_Allowed:
		return .NOT_ALLOWED
	case .Crosshair:
		return .CROSSHAIR
	case .Resize_NWSE:
		return .NWSE_RESIZE
	case .Resize_NESW:
		return .NESW_RESIZE
	}

	return .DEFAULT
}

@(private)
mods_of :: proc(keymod: sdl.Keymod) -> Mods {
	mods: Mods
	if keymod & {.LSHIFT, .RSHIFT} != {} do mods += {.Shift}
	if keymod & {.LCTRL, .RCTRL} != {} do mods += {.Ctrl}
	if keymod & {.LALT, .RALT} != {} do mods += {.Alt}
	if keymod & {.LGUI, .RGUI} != {} do mods += {.Cmd}
	return mods
}

@(private)
key_of :: proc(keycode: sdl.Keycode) -> Key {
	switch keycode {
	case 'a' ..= 'z':
		return Key(int(Key.A) + int(keycode - 'a'))
	case '0' ..= '9':
		return Key(int(Key.N0) + int(keycode - '0'))
	case sdl.K_RETURN, sdl.K_KP_ENTER:
		return .Enter
	case sdl.K_ESCAPE:
		return .Escape
	case sdl.K_TAB:
		return .Tab
	case sdl.K_BACKSPACE:
		return .Backspace
	case sdl.K_DELETE:
		return .Delete
	case sdl.K_SPACE:
		return .Space
	case sdl.K_LEFT:
		return .Left
	case sdl.K_RIGHT:
		return .Right
	case sdl.K_UP:
		return .Up
	case sdl.K_DOWN:
		return .Down
	case sdl.K_HOME:
		return .Home
	case sdl.K_END:
		return .End
	case sdl.K_PAGEUP:
		return .Page_Up
	case sdl.K_PAGEDOWN:
		return .Page_Down
	case sdl.K_F2:
		return .F2
	case sdl.K_F10:
		return .F10
	case sdl.K_F6:
		return .F6
	case sdl.K_COMMA:
		return .Comma
	case sdl.K_PERIOD:
		return .Period
	case sdl.K_SLASH:
		return .Slash
	case sdl.K_MINUS:
		return .Minus
	case sdl.K_EQUALS:
		return .Equals
	case sdl.K_APPLICATION, sdl.K_MENU:
		return .Menu
	case sdl.K_INSERT:
		return .Insert
	case sdl.K_LEFTBRACKET:
		return .Left_Bracket
	case sdl.K_RIGHTBRACKET:
		return .Right_Bracket
	case sdl.K_KP_0:
		return .N0
	case sdl.K_KP_1 ..= sdl.K_KP_9:
		return Key(int(Key.N1) + int(keycode - sdl.K_KP_1))
	}

	return .None
}

// Set by scripts, to see when a window turns secure event input on and off.
@(private)
secure_input_hook: proc(on: bool)

// Set by scripts that simulate an input source.
@(private)
layout_shifted_hook: proc(scancode: sdl.Scancode) -> sdl.Keycode

// What the key at scancode types with Shift on the current input source.
@(private)
layout_shifted :: proc(scancode: sdl.Scancode) -> sdl.Keycode {
	if layout_shifted_hook != nil do return layout_shifted_hook(scancode)

	return sdl.GetKeyFromScancode(scancode, {.LSHIFT}, false)
}

// The key at the scancode's place on a US keyboard, and which copy of it.
@(private)
code_of :: proc(scancode: sdl.Scancode) -> (Key, Key_Location) {
	#partial switch scancode {
	case .A ..= .Z:
		return Key(int(Key.A) + int(scancode) - int(sdl.Scancode.A)), .Standard
	case ._1 ..= ._9:
		return Key(int(Key.N1) + int(scancode) - int(sdl.Scancode._1)), .Standard
	case ._0:
		return .N0, .Standard
	case .KP_1 ..= .KP_9:
		return Key(int(Key.N1) + int(scancode) - int(sdl.Scancode.KP_1)), .Numpad
	case .KP_0:
		return .N0, .Numpad
	case .KP_ENTER:
		return .Enter, .Numpad
	case .LSHIFT, .LCTRL, .LALT, .LGUI:
		return .None, .Left
	case .RSHIFT, .RCTRL, .RALT, .RGUI:
		return .None, .Right
	case .COMMA:
		return .Comma, .Standard
	case .PERIOD:
		return .Period, .Standard
	case .SLASH:
		return .Slash, .Standard
	case .MINUS:
		return .Minus, .Standard
	case .EQUALS:
		return .Equals, .Standard
	}

	return key_of(sdl.GetKeyFromScancode(scancode, {}, false)), .Standard
}

@(private)
char_to_byte :: proc(text: string, chars: int) -> int {
	char_count := 0
	for _, byte_offset in text {
		if char_count == chars do return byte_offset

		char_count += 1
	}
	return len(text)
}
