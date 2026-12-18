package dui

import "core:math"

DOUBLE_CLICK_TIME :: 0.5
DOUBLE_CLICK_DISTANCE :: 5
LONG_PRESS_TIME :: 0.5
CTRL_WHEEL_ZOOM :: 300

A11y_Action :: enum u8 {
	None,
	Press,
	Focus,
	Increment,
	Decrement,
	Set_Value,
	Show_Menu,
	Select,
	Insert,
	Scroll_Into_View,
	Expand,
	Collapse,
	Cancel,
	Confirm,
	Custom,
}

A11y_Actions :: bit_set[A11y_Action]

// code is the key at the same place on a US keyboard, whatever the layout; it defaults to key.
input_key :: proc(
	ui: ^UI,
	key: Key,
	mods: Mods,
	down := true,
	repeat := false,
	code := Key.None,
	location := Key_Location.Standard,
	shifted := Key.None,
) {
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
	if repeat && !ui.system.key_repeat do return

	ui.last_key = key
	ui.last_code = key
	if code != .None do ui.last_code = code
	ui.last_location = location
	ui.last_key_text_len = 0
	ui.keyboard_mode = true
	key, mods := key, mods
	cmd_period := ui.host.platform == .Mac && key == .Period && mods == {.Cmd}
	if cmd_period {
		key = .Escape
		mods = {}
	}
	key_event := Event {
		kind       = .Key,
		key        = key,
		mods       = mods,
		repeat     = repeat,
		cmd_period = cmd_period,
		code       = ui.last_code,
		shifted    = shifted,
	}
	append(&ui.pending, key_event)
}

input_text :: proc(ui: ^UI, text: string) {
	if len(text) == 0 do return

	if len(text) <= len(ui.last_key_text) {
		copy(ui.last_key_text[:], text)
		ui.last_key_text_len = len(text)
	}

	text_start := len(ui.pending_text)
	append(&ui.pending_text, text)

	text_event := Event {
		kind   = .Text,
		cursor = text_start,
		value  = f64(len(text)),
	}
	append(&ui.pending, text_event)
}

// Text dropped on the window from another app, at pos.
input_drop_text :: proc(ui: ^UI, text: string, pos: Vec2) {
	if len(text) == 0 do return

	text_start := len(ui.pending_text)
	append(&ui.pending_text, text)

	drop_event := Event {
		kind   = .Drop_Text,
		cursor = text_start,
		value  = f64(len(text)),
		pos    = pos,
	}
	append(&ui.pending, drop_event)
}

// An OS drag is over the window at pos, or has left or dropped when over is false.
input_drag_over :: proc(ui: ^UI, over: bool, pos: Vec2) {
	ui.drag_over = over
	if over && pos != {} do ui.drag_over_pos = pos
}

// The IME's marked text, with the caret at byte cursor and selected bytes after it highlighted.
input_compose :: proc(ui: ^UI, text: string, cursor: int, selected := 0) {
	text_start := len(ui.pending_text)
	append(&ui.pending_text, text)

	compose_event := Event {
		kind     = .Compose,
		cursor   = cursor,
		value    = f64(len(text)),
		target   = Id(text_start),
		selected = selected,
	}
	append(&ui.pending, compose_event)
}

input_pointer_move :: proc(ui: ^UI, pos: Vec2) {
	if pos != ui.pointer.raw_pos {
		ui.pointer.raw_moved = true
		ui.pointer.typing = false
	}

	ui.pointer.raw_pos = pos
	ui.pointer.inside = true
}

input_pointer_button :: proc(ui: ^UI, button: Mouse_Button, down: bool, pos: Vec2) {
	button := button
	input_pointer_move(ui, pos)
	pointer := &ui.pointer
	// A native menu eats the left release of a ctrl+click; the host then releases Right instead.
	if button == .Right && !down do pointer.ctrl_click = false
	// Ctrl+click on a Mac is a right-click, down to its release.
	if ui.host.platform == .Mac && button == .Left {
		if down && !pointer.down[.Left] && !pointer.down[.Right] && .Ctrl in ui.mods {
			pointer.ctrl_click = true
		}
		if pointer.ctrl_click {
			button = .Right
			if !down do pointer.ctrl_click = false
		}
	}
	if down {
		// A press on an inactive window activates it; the press still clicks but selects no text.
		pointer.first_mouse = !ui.window_focused
		if !ui.window_focused do input_window_focus(ui, true)
		if !pointer.down[button] {
			pointer.pressed[button] = true
			pointer.press_pos = pos
			pointer.cancelled = false
			pointer.long_fired = false

			delta := pos - pointer.last_press_pos
			near := abs(delta.x) <= DOUBLE_CLICK_DISTANCE && abs(delta.y) <= DOUBLE_CLICK_DISTANCE
			quick := ui.time - pointer.last_press_time < double_click_time(ui)
			if quick && near && button == pointer.last_press_button {
				pointer.clicks += 1
			} else {
				pointer.clicks = 1
			}
			pointer.last_press_time = ui.time
			pointer.last_press_pos = pos
			pointer.last_press_button = button
		}

		pointer.down[button] = true
		ui.keyboard_mode = false
	} else {
		if pointer.down[button] {
			pointer.released[button] = true
		}
		pointer.down[button] = false
	}
}

// The system took the pointer away mid-press: buttons go up with no click and a drag ends without dropping.
input_pointer_cancel :: proc(ui: ^UI) {
	pointer := &ui.pointer
	for button in Mouse_Button {
		if pointer.down[button] {
			pointer.down[button] = false
			pointer.released[button] = true
			pointer.cancelled = true
		}
	}
	pointer.ctrl_click = false
	// the system took the gesture: cancel, as Escape does, rather than drop
	drag_cancel(ui)
}

// precise: delta is in pixels from a trackpad or Magic Mouse, which scroll areas follow as is;
// otherwise it comes from mouse notches, which they glide through.
input_wheel :: proc(ui: ^UI, delta: Vec2, pos: Vec2, precise := false) {
	input_pointer_move(ui, pos)
	delta := delta
	if ui.host.platform != .Mac && .Ctrl in ui.mods {
		input_zoom(ui, math.exp(delta.y / CTRL_WHEEL_ZOOM), pos)
		return
	}
	if ui.host.platform != .Mac && .Shift in ui.mods && delta.x == 0 {
		delta = {delta.y, 0}
	}
	ui.pointer.wheel += delta
	ui.pointer.wheel_precise = precise
}

input_zoom :: proc(ui: ^UI, scale: f32, pos: Vec2) {
	if scale <= 0 do return

	input_pointer_move(ui, pos)
	if ui.pointer.zoom == 0 {
		ui.pointer.zoom = 1
	}
	ui.pointer.zoom *= scale
	if ui.pointer.pinch_scale > 0 {
		ui.pointer.pinch_scale *= scale
		if ui.pointer.pinch == .None {
			ui.pointer.pinch = .Changed
		}
	}
}

Pinch_Phase :: enum u8 {
	None,
	Began,
	Changed,
	Ended,
	Cancelled,
}

// A cancelled pinch zooms back by all it zoomed since it began, so what it changed returns.
input_pinch :: proc(ui: ^UI, phase: Pinch_Phase) {
	pointer := &ui.pointer
	undo := pointer.pinch_scale
	pointer.pinch_scale = 0
	if phase == .Began do pointer.pinch_scale = 1
	if phase == .Cancelled && undo > 0 && undo != 1 {
		input_zoom(ui, 1 / undo, pointer.raw_pos)
	}
	pointer.pinch = phase
}

input_window_focus :: proc(ui: ^UI, focused: bool) {
	ui.window_focused = focused
	if !focused {
		ui.key_press = 0
		ui.deactivated = true
		ui.keys_changed = true
		ui.keys_down = {}
		ui.active = 0
		input_pointer_cancel(ui)
	}
}

input_window_visible :: proc(ui: ^UI, visible: bool) {
	ui.window_visible = visible
}

input_menu_result :: proc(ui: ^UI, item: Id) {
	if item != 0 {
		ui.native_pick = {ui.native_request.menu, item}
	}
	ui.native_request = {}
}

input_a11y :: proc(ui: ^UI, target: Id, action: A11y_Action, text: string = "", value: f64 = 0) {
	// AT acts on what it reads, so the tree is on from here.
	a11y_tree_set(ui, true)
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

has_input :: proc(ui: ^UI) -> bool {
	pointer := ui.pointer
	return(
		len(ui.pending) > 0 ||
		ui.keys_changed ||
		pointer.raw_moved ||
		pointer.wheel != {} ||
		pointer_zoomed(pointer) ||
		pointer.pressed != {} ||
		pointer.released != {} \
	)
}

// Takes the pending events up to the second key event; the rest wait for the next frame, so
// each key acts on the state the previous one left.
@(private)
take_events :: proc(ui: ^UI) {
	clear(&ui.events)
	text := tclone(ui, string(ui.pending_text[:]))

	// At most one key per frame, and never after text, so an editor that reads keys before text
	// sees them in order.
	split := len(ui.pending)
	seen_key, seen_text := false, false
	// A press from assistive technology waits a build, in which the focused field commits what
	// an input method holds, as a click away from it would.
	commit_asked := ui.commit_compose
	ui.commit_compose = false
	edit_state := peek_state(ui, sub_id(ui.focus, EDIT_STATE_TAG), Edit_State)
	compose_held := edit_state != nil && len(edit_state.compose) > 0 && !commit_asked
	presses := A11y_Actions{.Press, .Confirm, .Show_Menu, .Expand, .Collapse}
	for pending_event, pending_idx in ui.pending {
		#partial switch pending_event.kind {
		case .Key:
			if seen_key || seen_text {
				split = pending_idx
				break
			}
			seen_key = true
		case .Text, .Compose:
			seen_text = true
			compose_held ||= pending_event.kind == .Compose && pending_event.value > 0 && !commit_asked
		case .A11y:
			if compose_held && pending_event.action in presses && pending_event.target != ui.focus {
				split = pending_idx
				ui.commit_compose = true
			}
		}
		if split != len(ui.pending) do break
	}

	invariant(
		split >= 0 && split <= len(ui.pending),
		"dui: event split is outside the pending events",
	)
	when DUI_ASSERTS {
		for pending_event in ui.pending {
			#partial switch pending_event.kind {
			case .Text, .Drop_Text, .A11y:
				invariant(
					pending_event.cursor >= 0 &&
					int(pending_event.value) >= 0 &&
					pending_event.cursor + int(pending_event.value) <= len(text),
					"dui: pending event text range is outside the text buffer",
				)
			case .Compose:
				invariant(
					int(pending_event.target) >= 0 &&
					int(pending_event.value) >= 0 &&
					int(pending_event.target) + int(pending_event.value) <= len(text),
					"dui: pending compose text range is outside the text buffer",
				)
			}
		}
	}
	rest := make([dynamic]Event, 0, len(ui.pending) - split, ui.temp)
	for pending_event in ui.pending[split:] {
		event := pending_event
		#partial switch pending_event.kind {
		case .Text, .Drop_Text, .A11y:
			event.text = text[pending_event.cursor:][:int(pending_event.value)]
		case .Compose:
			event.text = text[int(pending_event.target):][:int(pending_event.value)]
		}
		append(&rest, event)
	}

	for pending_event in ui.pending[:split] {
		event := pending_event
		switch pending_event.kind {
		case .Text, .Drop_Text:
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
	for event in rest {
		kept := event
		#partial switch event.kind {
		case .Text, .Drop_Text, .A11y:
			kept.cursor = len(ui.pending_text)
			append(&ui.pending_text, event.text)
		case .Compose:
			kept.target = Id(len(ui.pending_text))
			append(&ui.pending_text, event.text)
		}
		kept.text = ""
		append(&ui.pending, kept)
	}

	when DUI_ASSERTS {
		pending_text_len := 0
		for pending_event in ui.pending {
			#partial switch pending_event.kind {
			case .Text, .Drop_Text, .A11y, .Compose:
				pending_text_len += int(pending_event.value)
			}
		}
		invariant(pending_text_len == len(ui.pending_text), "dui: pending events do not account for the pending text")

		key_count := 0
		text_seen := false
		for event in ui.events {
			#partial switch event.kind {
			case .Key:
				key_count += 1
				invariant(!text_seen, "dui: a key event was taken after text in the same frame")
			case .Text, .Compose:
				text_seen = true
			}
		}
		invariant(key_count <= 1, "dui: more than one key event was taken in a frame")
	}
}

key_down :: proc(ui: ^UI, key: Key) -> bool {
	return key in ui.keys_down
}

// Swaps Left and Right in a right-to-left layout, for keys that move through mirrored rows.
// Text carets keep the visual keys.
key_mirrored :: proc(ui: ^UI, key: Key) -> Key {
	if !ui.rtl do return key

	#partial switch key {
	case .Left:
		return .Right
	case .Right:
		return .Left
	}
	return key
}

key_pressed :: proc(ui: ^UI, key: Key, mods: Mods = {}) -> bool {
	for &event in ui.events {
		if event.kind == .Key && !event.handled && event.key == key && event.mods == mods {
			event.handled = true
			return true
		}
	}
	return false
}

// Like key_pressed, but for the key at that place on a US keyboard, for positional controls
// such as WASD that should work on any layout.
key_code_pressed :: proc(ui: ^UI, code: Key, mods: Mods = {}) -> bool {
	for &event in ui.events {
		if event.kind == .Key && !event.handled && event.code == code && event.mods == mods {
			event.handled = true
			return true
		}
	}
	return false
}

Key_Info :: struct {
	key:      Key,
	code:     Key,
	location: Key_Location,
	text:     string,
}

// The last key pressed: its key on the current layout, its place, and the text it typed.
last_key_info :: proc(ui: ^UI) -> Key_Info {
	invariant(
		ui.last_key_text_len >= 0 && ui.last_key_text_len <= len(ui.last_key_text),
		"dui: the last key's text length is outside its buffer",
	)
	return {
		ui.last_key,
		ui.last_code,
		ui.last_location,
		string(ui.last_key_text[:ui.last_key_text_len]),
	}
}

key_peek :: proc(ui: ^UI, key: Key, mods: Mods = {}) -> bool {
	for event in ui.events {
		if event.kind == .Key && !event.handled && event.key == key && event.mods == mods {
			return true
		}
	}
	return false
}

primary_mod :: proc(ui: ^UI) -> Mod {
	if ui.host.platform == .Mac do return .Cmd

	return .Ctrl
}

word_mod :: proc(ui: ^UI) -> Mod {
	if ui.host.platform == .Mac do return .Alt

	return .Ctrl
}

// Code built now sits behind the modal that was on top last frame.
behind_modal :: proc(ui: ^UI) -> bool {
	top_modal: Id
	top_opened: u64
	for layer in ui.open_layers {
		if layer.modal && (top_modal == 0 || layer.opened >= top_opened) {
			top_modal = layer.id
			top_opened = layer.opened
		}
	}
	if top_modal == 0 do return false

	for node_idx in ui.stack {
		if ui.nodes[node_idx].id == top_modal do return false
	}
	return true
}

// Keys a focused text field owns, so app shortcuts never see them. Keys without text (F-keys,
// Escape, Tab, Insert, Menu) and Cmd shortcuts the field doesn't use stay with the app.
text_input_keys :: proc(ui: ^UI, event: Event) -> bool {
	primary := primary_mod(ui)
	word := word_mod(ui)
	is_mac := ui.host.platform == .Mac
	base := event.mods - {.Shift}

	#partial switch event.key {
	case .F10, .Escape, .Tab, .Menu, .Insert:
		return false
	case .Enter:
		return base == {} || (is_mac && (base == {.Ctrl} || base == {.Alt}))
	case .Left, .Right, .Up, .Down, .Home, .End, .Page_Up, .Page_Down, .Backspace, .Delete:
		if base == {} || base == {word} do return true

		if is_mac {
			return base == {.Cmd} || base == {.Ctrl} || base == {.Alt} || base == {.Ctrl, .Alt}
		}
		return event.key == .Backspace && base == {.Alt}
	}

	if base == {} || (is_mac && base == {.Alt}) {
		return true
	}
	#partial switch event.key {
	case .A, .C, .X, .V, .Z, .Y:
		if base == {primary} || (event.key == .V && base == {primary, .Alt}) {
			return true
		}
	}
	if is_mac && (base == {.Ctrl} || base == {.Ctrl, .Alt}) {
		#partial switch event.key {
		case .A, .B, .D, .E, .F, .H, .K, .L, .N, .O, .P, .T, .V, .Y:
			return true
		}
	}
	return false
}

// Window-level shortcut. Keys the focused element takes go to it first, shortcuts built behind
// an open modal don't fire, and primary+W and primary+Q never fire on key repeat.
shortcut :: proc(ui: ^UI, mods: Mods, key: Key, repeat := true) -> bool {
	in_text := false
	on_button := false
	type_select := false
	if previous, ok := prev_get(ui, ui.focus); ok {
		in_text =
			.Text_Input in previous.flags ||
			(ui.focus == ui.text_region || ui.focus == ui.text_region_last)
		on_button =
			.Clickable in previous.flags &&
			previous.flags & {.Text_Input, .Selectable, .Disabled, .Region} == {}
		type_select = .Roving_Item in previous.flags
	}
	if behind_modal(ui) do return false

	primary := primary_mod(ui)
	for &event in ui.events {
		is_match := event.kind == .Key && !event.handled && event.key == key && event.mods == mods
		is_key := event.kind == .Key && !event.handled
		is_cmd_period := event.cmd_period && key == .Period && mods == {.Cmd}
		is_shifted :=
			event.shifted == key &&
			key != .None &&
			.Shift not_in mods &&
			event.mods == mods + {.Shift}
		is_match ||= is_key && (is_cmd_period || is_shifted)
		if !is_match do continue

		if in_text && (text_input_keys(ui, event) || composing(ui)) {
			continue
		}
		if on_button && mods == {} && (key == .Enter || key == .Space) {
			continue
		}
		if type_select && (mods == {} || mods == {.Shift}) && key >= .A && key <= .Z {
			continue
		}
		if event.repeat && (!repeat || (mods == {primary} && (key == .W || key == .Q))) {
			continue
		}

		event.handled = true
		return true
	}
	return false
}
