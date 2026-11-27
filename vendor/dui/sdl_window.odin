#+build !js
package dui

import "core:mem"
import "core:strings"
import sdl "vendor/sdl3"

// dui's side of an SDL window: input, focus, cursor, IME, VoiceOver and native menus, without
// drawing or a loop. dui.run uses it; apps with their own loop and renderer can too.
Window :: struct {
	window:      ^sdl.Window,
	ui:          ^Context,
	out:         ^Output,
	fixed_prefs: bool,
	cursors:     [Cursor]^sdl.Cursor,
	cursor:      Cursor,
	ime_rect:    Rect,
	wake_event:  u32,
	a11y:        rawptr,
	a11y_dirty:  bool,
	announce:    [dynamic]string,
}

Window_Change :: enum u8 {
	Quit,
	Density,
	Repaint,
	Display,
	Wake,
}

Window_Changes :: bit_set[Window_Change;u8]

window_attach :: proc(win: ^Window, window: ^sdl.Window, ui: ^Context) {
	win.window = window
	win.ui = ui
	for cursor in Cursor {
		win.cursors[cursor] = sdl.CreateSystemCursor(sdl_cursor(cursor))
	}

	win.wake_event = sdl.RegisterEvents(1)
	_ = sdl.StartTextInput(window)

	ui.prefers_reduced_motion = system_prefers_reduced_motion()
	ui.prefers_dark = !win.fixed_prefs && system_prefers_dark()
	ui.density = sdl.GetWindowPixelDensity(window)
	a11y_attach(win)
}

window_detach :: proc(win: ^Window) {
	a11y_detach(win)
	for cursor in win.cursors {
		if cursor != nil {
			sdl.DestroyCursor(cursor)
		}
	}
	delete(win.announce)
	win^ = {}
}

// Wakes a loop blocked in SDL_WaitEvent. window_event reports it as .Wake.
window_wake :: proc(win: ^Window) {
	event: sdl.Event
	event.type = sdl.EventType(win.wake_event)
	_ = sdl.PushEvent(&event)
}

window_event :: proc(win: ^Window, event: ^sdl.Event) -> Window_Changes {
	ui := win.ui
	if u32(event.type) == win.wake_event {
		return {.Wake}
	}

	#partial switch event.type {
	case .QUIT, .WINDOW_CLOSE_REQUESTED:
		return {.Quit}

	case .MOUSE_MOTION:
		input_pointer_move(ui, {event.motion.x, event.motion.y})

	case .MOUSE_BUTTON_DOWN, .MOUSE_BUTTON_UP:
		button: Mouse_Button
		switch event.button.button {
		case sdl.BUTTON_LEFT:
			button = .Left
		case sdl.BUTTON_RIGHT:
			button = .Right
		case sdl.BUTTON_MIDDLE:
			button = .Middle
		case:
			return {}
		}

		ui.mods = mods_of(sdl.GetModState())
		is_down := event.type == .MOUSE_BUTTON_DOWN
		input_pointer_button(ui, button, is_down, {event.button.x, event.button.y})

	case .MOUSE_WHEEL:
		delta_x := -event.wheel.x
		delta_y := event.wheel.y
		if event.wheel.direction == .FLIPPED {
			delta_x = -delta_x
			delta_y = -delta_y
		}

		delta := Vec2{delta_x * WHEEL_STEP, delta_y * WHEEL_STEP}
		input_wheel(ui, delta, {event.wheel.mouse_x, event.wheel.mouse_y})

	case .PINCH_UPDATE:
		ui.mods = mods_of(sdl.GetModState())
		input_zoom(ui, event.pinch.scale, ui.pointer.pos)

	case .WINDOW_MOUSE_LEAVE:
		ui.pointer.inside = false
		ui.pointer.moved = true

	case .SYSTEM_THEME_CHANGED:
		if !win.fixed_prefs {
			ui.prefers_dark = system_prefers_dark()
		}
		ui.dirty = true

	case .WINDOW_FOCUS_GAINED:
		ui.prefers_reduced_motion = system_prefers_reduced_motion()
		input_window_focus(ui, true)
		a11y_window_focus(win, true)

	case .WINDOW_FOCUS_LOST:
		input_window_focus(ui, false)
		a11y_window_focus(win, false)

	case .WINDOW_PIXEL_SIZE_CHANGED, .WINDOW_DISPLAY_SCALE_CHANGED:
		ui.density = sdl.GetWindowPixelDensity(win.window)
		clear(&ui.shapes)
		a11y_update(win)
		return {.Density, .Repaint}

	case .WINDOW_RESIZED, .WINDOW_EXPOSED:
		return {.Repaint}

	case .WINDOW_DISPLAY_CHANGED:
		return {.Display}

	case .KEY_DOWN, .KEY_UP:
		key := key_of(event.key.key)
		mods := mods_of(event.key.mod)
		ui.mods = mods
		if key == .None do return {}

		input_key(ui, key, mods, event.type == .KEY_DOWN, event.key.repeat)

	case .TEXT_INPUT:
		input_text(ui, string(event.text.text))

	case .TEXT_EDITING:
		composition := string(event.edit.text)
		cursor := len(composition)
		if event.edit.start >= 0 {
			cursor = char_to_byte(composition, int(event.edit.start))
		}
		input_compose(ui, composition, cursor)
	}
	return {}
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
	win.a11y_dirty ||= out.a11y_changed
	for message in out.announce {
		append(&win.announce, strings.clone(message, context.temp_allocator))
	}
}

@(private)
window_flush :: proc(win: ^Window) -> (again: bool) {
	out := win.out
	if out == nil do return false

	if out.cursor != win.cursor {
		win.cursor = out.cursor
		_ = sdl.SetCursor(win.cursors[out.cursor])
	}

	if out.ime.active {
		ime_rect := out.ime.rect
		if ime_rect != win.ime_rect {
			win.ime_rect = ime_rect
			input_area := sdl.Rect{i32(ime_rect.x), i32(ime_rect.y), i32(max(ime_rect.w, 1)), i32(ime_rect.h)}
			_ = sdl.SetTextInputArea(win.window, &input_area, 0)
		}
	}

	if win.a11y_dirty || len(win.announce) > 0 {
		zone(.A11y_Update)
		a11y_update(win)
	}
	win.a11y_dirty = false
	clear(&win.announce)

	if out.menu != nil {
		pick := menu_popup(win, out.menu)
		input_menu_result(win.ui, pick)
		if win.ui.pointer.down[.Right] {
			input_pointer_button(win.ui, .Right, false, win.ui.pointer.pos)
		}
		again = true
	}
	return
}

window_clipboard_get :: proc(user: rawptr, allocator: mem.Allocator) -> string {
	clipboard_text := sdl.GetClipboardText()
	if clipboard_text == nil {
		return ""
	}
	defer sdl.free(clipboard_text)

	return strings.clone(string(cstring(clipboard_text)), allocator)
}

window_clipboard_set :: proc(user: rawptr, text: string) {
	ctext := strings.clone_to_cstring(text, context.temp_allocator)
	_ = sdl.SetClipboardText(ctext)
}

@(private)
WHEEL_STEP :: 24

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
	}
	return .DEFAULT
}

@(private)
mods_of :: proc(keymod: sdl.Keymod) -> Mods {
	mods: Mods
	if keymod & {.LSHIFT, .RSHIFT} != {} {
		mods += {.Shift}
	}
	if keymod & {.LCTRL, .RCTRL} != {} {
		mods += {.Ctrl}
	}
	if keymod & {.LALT, .RALT} != {} {
		mods += {.Alt}
	}
	if keymod & {.LGUI, .RGUI} != {} {
		mods += {.Cmd}
	}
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
	case sdl.K_F10:
		return .F10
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
	}
	return .None
}

@(private)
char_to_byte :: proc(text: string, chars: int) -> int {
	char_count := 0
	for _, byte_offset in text {
		if char_count == chars {
			return byte_offset
		}
		char_count += 1
	}
	return len(text)
}
