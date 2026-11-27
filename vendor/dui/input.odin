package dui

import "core:math/linalg"

DOUBLE_CLICK_TIME :: 0.45
DOUBLE_CLICK_DISTANCE :: 5

A11y_Action :: enum u8 {
	None,
	Press,
	Focus,
	Increment,
	Decrement,
	Set_Value,
	Show_Menu,
}

input_key :: proc(ui: ^Context, key: Key, mods: Mods, down := true, repeat := false) {
	ui.mods = mods
	if key != .None && (key in ui.keys_down) != down {
		if down {
			ui.keys_down += {key}
		} else {
			ui.keys_down -= {key}
		}
		ui.keys_changed = true
	}
	if !down do return

	ui.keyboard_mode = true
	key_event := Event {
		kind   = .Key,
		key    = key,
		mods   = mods,
		repeat = repeat,
	}
	append(&ui.pending, key_event)
}

input_text :: proc(ui: ^Context, text: string) {
	if len(text) == 0 do return

	text_start := len(ui.pending_text)
	append(&ui.pending_text, text)

	text_event := Event {
		kind   = .Text,
		cursor = text_start,
		value  = f64(len(text)),
	}
	append(&ui.pending, text_event)
}

input_compose :: proc(ui: ^Context, text: string, cursor: int) {
	text_start := len(ui.pending_text)
	append(&ui.pending_text, text)

	compose_event := Event {
		kind   = .Compose,
		cursor = cursor,
		value  = f64(len(text)),
		target = Id(text_start),
	}
	append(&ui.pending, compose_event)
}

input_pointer_move :: proc(ui: ^Context, pos: Vec2) {
	if pos != ui.pointer.pos {
		ui.pointer.moved = true
	}

	ui.pointer.pos = pos
	ui.pointer.inside = true
}

input_pointer_button :: proc(ui: ^Context, button: Mouse_Button, down: bool, pos: Vec2) {
	input_pointer_move(ui, pos)
	if down {
		pointer := &ui.pointer
		if !pointer.down[button] {
			pointer.pressed[button] = true
			pointer.press_pos = pos

			if button == .Left {
				quick := ui.time - pointer.last_press_time < DOUBLE_CLICK_TIME
				if quick && linalg.length(pos - pointer.last_press_pos) < DOUBLE_CLICK_DISTANCE {
					pointer.clicks += 1
				} else {
					pointer.clicks = 1
				}
				pointer.last_press_time = ui.time
				pointer.last_press_pos = pos
			}
		}

		pointer.down[button] = true
		ui.keyboard_mode = false
	} else {
		if ui.pointer.down[button] {
			ui.pointer.released[button] = true
		}
		ui.pointer.down[button] = false
	}
}

input_wheel :: proc(ui: ^Context, delta: Vec2, pos: Vec2) {
	input_pointer_move(ui, pos)
	ui.pointer.wheel += delta
}

input_zoom :: proc(ui: ^Context, scale: f32, pos: Vec2) {
	if scale <= 0 do return

	input_pointer_move(ui, pos)
	if ui.pointer.zoom == 0 {
		ui.pointer.zoom = 1
	}
	ui.pointer.zoom *= scale
}

input_window_focus :: proc(ui: ^Context, focused: bool) {
	ui.window_focused = focused
	if !focused {
		if ui.keys_down != {} {
			ui.keys_down = {}
			ui.keys_changed = true
		}
		for button in Mouse_Button {
			if ui.pointer.down[button] {
				ui.pointer.down[button] = false
				ui.pointer.released[button] = true
			}
		}
	}
}

input_menu_result :: proc(ui: ^Context, item: Id) {
	if item != 0 {
		ui.native_pick = {ui.native_request.menu, item}
	}
	ui.native_request = {}
}

input_a11y :: proc(ui: ^Context, target: Id, action: A11y_Action, text: string = "", value: f64 = 0) {
	text_start := len(ui.pending_text)
	append(&ui.pending_text, text)

	a11y_event := Event {
		kind   = .A11y,
		target = target,
		action = action,
		cursor = text_start,
		value  = f64(len(text)),
	}
	append(&ui.pending, a11y_event)
}

has_input :: proc(ui: ^Context) -> bool {
	pointer := ui.pointer
	return(
		len(ui.pending) > 0 ||
		ui.keys_changed ||
		pointer.moved ||
		pointer.wheel != {} ||
		pointer_zoomed(pointer) ||
		pointer.pressed[.Left] ||
		pointer.pressed[.Right] ||
		pointer.released[.Left] ||
		pointer.released[.Right] \
	)
}

@(private)
take_events :: proc(ui: ^Context) {
	clear(&ui.events)
	text := tclone(ui, string(ui.pending_text[:]))
	for pending_event in ui.pending {
		event := pending_event
		switch pending_event.kind {
		case .Text:
			event.text = text[pending_event.cursor:][:int(pending_event.value)]
			event.cursor = 0
		case .Compose:
			text_start := int(pending_event.target)
			event.text = text[text_start:][:int(pending_event.value)]
			event.target = 0
		case .A11y:
			event.text = text[pending_event.cursor:][:int(pending_event.value)]
		case .Key:
		}
		append(&ui.events, event)
	}
	clear(&ui.pending)
	clear(&ui.pending_text)
}

key_down :: proc(ui: ^Context, key: Key) -> bool {
	return key in ui.keys_down
}

key_pressed :: proc(ui: ^Context, key: Key, mods: Mods = {}) -> bool {
	for &event in ui.events {
		if event.kind == .Key && !event.handled && event.key == key && event.mods == mods {
			event.handled = true
			return true
		}
	}
	return false
}

key_peek :: proc(ui: ^Context, key: Key, mods: Mods = {}) -> bool {
	for event in ui.events {
		if event.kind == .Key && !event.handled && event.key == key && event.mods == mods {
			return true
		}
	}
	return false
}

primary_mod :: proc(ui: ^Context) -> Mod {
	if ui.host.platform == .Mac {
		return .Cmd
	}
	return .Ctrl
}

word_mod :: proc(ui: ^Context) -> Mod {
	if ui.host.platform == .Mac {
		return .Alt
	}
	return .Ctrl
}

text_input_keys :: proc(ui: ^Context, event: Event) -> bool {
	if event.mods == {} || event.mods == {.Shift} {
		return true
	}

	primary := primary_mod(ui)
	is_mac := ui.host.platform == .Mac

	mac_ctrl := is_mac && (event.mods == {.Ctrl} || event.mods == {.Ctrl, .Shift})
	#partial switch event.key {
	case .Left, .Right, .Up, .Down, .Home, .End, .Backspace, .Delete, .Insert:
		return true
	case .A, .C, .X, .V, .Z, .Y:
		return event.mods == {primary} || event.mods == {primary, .Shift} || mac_ctrl
	case .E, .K, .H, .D, .B, .F, .N, .P:
		return mac_ctrl
	}
	return false
}

shortcut :: proc(ui: ^Context, mods: Mods, key: Key) -> bool {
	in_text := false
	if previous, ok := ui.previous[ui.focus]; ok && .Text_Input in previous.flags {
		in_text = true
	}

	for &event in ui.events {
		is_match := event.kind == .Key && !event.handled && event.key == key && event.mods == mods
		if !is_match do continue
		if in_text && text_input_keys(ui, event) do continue

		event.handled = true
		return true
	}
	return false
}
