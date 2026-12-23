package dui

MAX_CHAIN_DEPTH :: 512

Press_Keys :: enum u8 {
	Enter_Space,
	Space,
	Enter,
}

MIN_TARGET :: 24

// Hover as the user sees it: never on disabled elements or in an inactive window, and held on the
// pressed element and its ancestors while a button is down.
is_hovered :: proc(ui: ^UI, id: Id) -> bool {
	if id == 0 do return false

	watch_hover(ui, id)
	return hover_shown(ui, id)
}

@(private)
hover_shown :: proc(ui: ^UI, id: Id) -> bool {
	if !ui.window_focused do return false

	if at := prev_find(ui, id); at >= 0 && .Disabled in ui.previous[at].flags do return false

	if ui.active != 0 && ui.pointer.down[ui.active_button] {
		return holds_active(ui, id)
	}
	if ui.time < ui.scroll_busy_until do return false

	return pointer_over_raw(ui, id)
}

// Whether id is on the hit chain under the pointer, ignoring press capture.
pointer_over :: proc(ui: ^UI, id: Id) -> bool {
	if id == 0 do return false

	watch_hover(ui, id)
	return pointer_over_raw(ui, id)
}

@(private)
pointer_over_raw :: #force_inline proc(ui: ^UI, id: Id) -> bool {
	when DUI_ASSERTS {
		bits: u64
		for chain_id in ui.chain do bits |= chain_bit(chain_id)
		invariant(bits == ui.watch.chain_bits, "dui: chain bits differ from the hit chain")
	}
	if ui.watch.chain_bits & chain_bit(id) == 0 do return false
	for chain_id in ui.chain {
		if chain_id == id do return true
	}
	return false
}

// The pressed look: held by the pointer while over it, or by Space.
press_shown :: proc(ui: ^UI, id: Id) -> bool {
	if id == 0 do return false
	if ui.key_press == id do return true

	return is_held(ui, id)
}

// Whether id is pressed and the pointer is still over it.
is_held :: proc(ui: ^UI, id: Id) -> bool {
	return id != 0 && ui.active == id && ui.pointer.down[ui.active_button] && pointer_over(ui, id)
}

// A long press on the last element: fires once after LONG_PRESS_TIME of holding still, and the
// release after it is no click.
long_press :: proc(ui: ^UI, id: Id = 0) -> bool {
	id := id
	if id == 0 do id = ui.last_id

	pointer := &ui.pointer
	if id == 0 || ui.active != id || ui.active_button != .Left || !pointer.down[.Left] {
		return false
	}
	if pointer.long_fired || ui.drag.active do return false

	delta := pointer_pos(ui) - pointer.press_pos
	if abs(delta.x) > DOUBLE_CLICK_DISTANCE || abs(delta.y) > DOUBLE_CLICK_DISTANCE {
		return false
	}

	long_press_at := pointer.last_press_time + LONG_PRESS_TIME
	if ui.time < long_press_at {
		wake(ui, long_press_at)
		return false
	}

	pointer.long_fired = true
	ui.dirty = true
	return true
}

// The user let go of button, rather than the system taking the pointer away.
@(private)
let_go :: proc(ui: ^UI, button: Mouse_Button) -> bool {
	return ui.pointer.released[button] && !ui.pointer.cancelled
}

interact :: proc(ui: ^UI, id: Id) -> Result {
	return interact_keys(ui, id, .Enter_Space)
}

interact_keys :: proc(ui: ^UI, id: Id, keys: Press_Keys) -> Result {
	result: Result
	result.id = id
	at := prev_find(ui, id, true)
	has_previous := at >= 0
	prev_flags: Node_Flags
	if has_previous {
		prev := &ui.previous[at]
		result.rect = prev.rect
		prev_flags = prev.flags
	}
	disabled := .Disabled in prev_flags

	if id != 0 {
		watch_hover(ui, id)
		if !disabled && ui.window_focused {
			if ui.active != 0 && ui.pointer.down[ui.active_button] {
				result.hovered = holds_active(ui, id)
			} else if ui.time >= ui.scroll_busy_until {
				result.hovered = pointer_over_raw(ui, id)
			}
		}
	}

	if ui.active == id && ui.active_button == .Left {
		over := pointer_over(ui, id)
		result.pressed = ui.pointer.down[.Left] && over

		no_drag := !ui.drag.active && !ui.drag.cancelled
		if ui.pointer.released[.Left] &&
		   over &&
		   no_drag &&
		   !ui.pointer.cancelled &&
		   !ui.pointer.long_fired {
			result.clicked = true
			result.double_clicked = ui.pointer.clicks == 2
		}
	}

	if ui.right_click == id do result.right_clicked = true

	result.focused = ui.focus == id
	result.focus_visible = result.focused && ui.focus_visible && ui.window_focused

	if ui.a11y_clicked == id && id != 0 do result.clicked = true
	if ui.key_clicked == id && id != 0 {
		result.clicked = true
		result.by_key = true
	}
	if ui.a11y_press == id && id != 0 {
		result.clicked = true
		ui.a11y_press = 0
		ui.a11y_clicked = id

		no_focus := prev_flags & {.No_Tab, .No_Click_Focus} == {.No_Tab, .No_Click_Focus}
		can_focus :=
			has_previous && .Focusable in prev_flags && .Disabled not_in prev_flags && !no_focus
		if can_focus && ui.focus != id && !ui.a11y_press_quiet {
			set_focus(ui, id, true)
			result.focused = true
			result.focus_visible = true
		}
	}

	if result.focused && id != 0 {
		is_button := .Clickable in prev_flags && .Focusable in prev_flags
		takes_keys := prev_flags & {.Text_Input, .Selectable, .Disabled, .Region} != {}
		if is_button && !takes_keys {
			button_keys(ui, id, keys, &result)
			if result.by_key do ui.key_clicked = id
		}
	}

	if ui.key_press == id do result.pressed = true
	if disabled {
		result.clicked = false
		result.double_clicked = false
		result.pressed = false
	}
	if result.clicked do ui.click_told = id

	return result
}

// Enter clicks on key-down, never on repeats. Space presses on key-down and clicks on
// key-up; focus moving or the window deactivating in between cancels it.
@(private)
button_keys :: proc(ui: ^UI, id: Id, keys: Press_Keys, result: ^Result) {
	for &event in ui.events {
		if event.kind != .Key || event.handled || event.mods != {} {
			continue
		}

		#partial switch event.key {
		case .Enter:
			if keys == .Space do continue

			event.handled = true
			if !event.repeat {
				result.clicked = true
				result.by_key = true
			}
		case .Space:
			if keys == .Enter do continue

			event.handled = true
			if !event.repeat do ui.key_press = id
		case .Escape:
			if ui.key_press != id do continue

			event.handled = true
			ui.key_press = 0
			ui.dirty = true
		}
	}

	if ui.key_press != id do return

	result.pressed = true
	if !key_down(ui, .Space) {
		ui.key_press = 0
		result.clicked = true
		result.by_key = true
		ui.dirty = true
	}
}

// The elements under the pointer, and the one held, that were disabled when last built, hashed.
@(private)
chain_disabled :: proc(ui: ^UI) -> u64 {
	disabled: u64
	for id in ui.chain {
		at := prev_find(ui, id)
		if at >= 0 && .Disabled in ui.previous[at].flags do disabled ~= u64(id)
	}
	// The held control shows its hover look wherever the pointer is.
	if ui.active != 0 {
		at := prev_find(ui, ui.active)
		if at >= 0 && .Disabled in ui.previous[at].flags do disabled ~= mix(u64(ui.active), 1)
	}
	return disabled
}

@(private)
compute_chain :: proc(ui: ^UI) {
	clear(&ui.chain)
	ui.watch.chain_bits = 0
	ui.hot = 0
	if !ui.pointer.inside do return

	at := ui.pointer.raw_pos
	exact := -1
	for hit_idx := len(ui.prev_hits) - 1; hit_idx >= 0; hit_idx -= 1 {
		hit := ui.prev_hits[hit_idx]
		local := hit_local(ui, hit, at) or_continue
		if rect_contains(hit.rect, local) && in_rounded(hit, local) {
			exact = hit_idx
			break
		}
	}

	// Targets smaller than MIN_TARGET reach out to that size where nothing clickable is hit.
	target_hit := exact >= 0 && ui.prev_hits[exact].flags & {.Clickable, .Focusable} != {}
	if !target_hit {
		for hit_idx := len(ui.prev_hits) - 1; hit_idx > exact; hit_idx -= 1 {
			hit := ui.prev_hits[hit_idx]
			if .Clickable not_in hit.flags || .Disabled in hit.flags {
				continue
			}
			if hit.rect.w >= MIN_TARGET && hit.rect.h >= MIN_TARGET {
				continue
			}

			local := hit_local(ui, hit, at) or_continue
			around := Rect {
				hit.rect.x - MIN_TARGET,
				hit.rect.y - MIN_TARGET,
				hit.rect.w + MIN_TARGET * 2,
				hit.rect.h + MIN_TARGET * 2,
			}
			if !rect_contains(around, local) do continue

			// What scrolling cut short is no small target, and takes nothing past the cut.
			previous := prev_get(ui, hit.id) or_continue
			rect := previous.rect
			grow := Vec2{max(0, MIN_TARGET - rect.w) / 2, max(0, MIN_TARGET - rect.h) / 2}
			reach := Rect {
				rect.x - grow.x,
				rect.y - grow.y,
				rect.w + grow.x * 2,
				rect.h + grow.y * 2,
			}
			reach = rect_intersect(reach, previous.clip)
			if rect_contains(reach, local) {
				exact = hit_idx
				break
			}
		}
	}
	if exact >= 0 {
		ui.hot = ui.prev_hits[exact].id
	}

	id := ui.hot
	for depth := 0; id != 0 && depth < MAX_CHAIN_DEPTH; depth += 1 {
		append(&ui.chain, id)
		ui.watch.chain_bits |= chain_bit(id)
		previous := prev_get(ui, id) or_break
		id = previous.parent
	}
	invariant(
		(ui.hot != 0) == (len(ui.chain) > 0),
		"dui: hot target and hit chain disagree on being empty",
	)
	invariant(ui.hot == 0 || ui.chain[0] == ui.hot, "dui: hit chain does not start at the hot target")
}

// at, a point in the window, in the coordinates of a hit's frame (Box.transform); false outside
// the clips around the frame or behind the viewer.
@(private)
hit_local :: proc(ui: ^UI, hit: Hit, at: Vec2) -> (Vec2, bool) {
	if hit.frame <= 0 || int(hit.frame) >= len(ui.prev_frames) do return at, true

	frame := ui.prev_frames[hit.frame]
	if !rect_contains(frame.clip, at) do return {}, false

	return mat3_point(frame.inverse, at)
}

// A point in the window in the coordinates the box id was laid out in, as last painted: where a
// transformed box (Box.transform) and what is in it take the point. Unchanged for other boxes.
local_point :: proc(ui: ^UI, id: Id, at: Vec2) -> Vec2 {
	previous, ok := prev_get(ui, id)
	if !ok || previous.frame <= 0 || int(previous.frame) >= len(ui.prev_frames) do return at

	local, front := mat3_point(ui.prev_frames[previous.frame].inverse, at)
	return local if front else at
}

// The pointer in the coordinates the box id was laid out in (local_point).
pointer_local :: proc(ui: ^UI, id: Id) -> Vec2 {
	return local_point(ui, id, pointer_pos(ui))
}

// A rect in the coordinates of node node_idx, just painted, as upright bounds in the window.
@(private)
screen_rect :: proc(ui: ^UI, node_idx: i32, rect: Rect) -> Rect {
	if len(ui.prev_frames) <= 1 || int(node_idx) >= len(ui.previous) do return rect

	painted := &ui.previous[node_idx]
	if painted.id != ui.nodes[node_idx].id do return rect
	if painted.frame <= 0 || int(painted.frame) >= len(ui.prev_frames) do return rect

	frame := &ui.prev_frames[painted.frame]
	bounds, ok := mat3_bounds(frame.world, rect)
	if !ok do return {}

	return rect_intersect(bounds, frame.clip)
}

@(private)
in_rounded :: proc(hit: Hit, pos: Vec2) -> bool {
	radius := min(hit.radius, hit.rect.w / 2, hit.rect.h / 2)
	if radius <= 0 do return true

	nearest_x := clamp(pos.x, hit.rect.x + radius, hit.rect.x + hit.rect.w - radius)
	nearest_y := clamp(pos.y, hit.rect.y + radius, hit.rect.y + hit.rect.h - radius)
	dx := pos.x - nearest_x
	dy := pos.y - nearest_y
	return dx * dx + dy * dy <= radius * radius
}

@(private)
chain_first :: proc(ui: ^UI, want: Node_Flags) -> Id {
	for id in hit_chain(ui) {
		previous := prev_get(ui, id)
		if .Disabled not_in previous.flags && previous.flags & want != {} {
			return id
		}
		if .Layer in previous.flags do break
	}
	return 0
}

in_chain_or_inside :: proc(ui: ^UI, id: Id) -> bool {
	return pointer_over(ui, id)
}

// is_inside(ui, ui.active, id), which every control asks while a button is held, from the
// pressed control's ancestors worked out once a frame.
@(private)
holds_active :: proc(ui: ^UI, id: Id) -> bool {
	held := holds(ui, id, ui.active, &ui.active_ancestors)
	// holds looks 256 deep, is_inside deeper.
	if !held && len(ui.active_ancestors.ids) >= 256 do held = is_inside(ui, ui.active, id)
	when DUI_ASSERTS {
		invariant(held == is_inside(ui, ui.active, id), "dui: the pressed control's ancestors are stale")
	}
	return held
}

is_inside :: proc(ui: ^UI, id: Id, ancestor: Id) -> bool {
	if ancestor == 0 || id == 0 do return false

	current := id
	for depth := 0; current != 0 && depth < MAX_CHAIN_DEPTH; depth += 1 {
		if current == ancestor do return true

		previous, ok := prev_get(ui, current)
		if !ok do return false

		current = previous.parent
	}
	return false
}

@(private)
process_pointer :: proc(ui: ^UI) {
	pointer := &ui.pointer
	if pointer.pressed[.Left] || pointer.pressed[.Right] {
		dismiss_outside(ui)
	}
	// Menus also close when the window deactivates or the pointer scrolls outside them.
	if !ui.window_focused || (pointer.wheel != {} && !inside_open_menu(ui)) {
		for layer in ui.open_layers {
			if layer.menu && layer.dismissable {
				append(&ui.dismissed, layer.id)
			}
		}
	}
	if pointer.pressed != {} {
		if pointer.clicks > 1 && hot_node(ui) != pointer.last_press_hot {
			pointer.clicks = 1
		}
		pointer.last_press_hot = hot_node(ui)
	}

	if pointer.pressed[.Left] {
		click_target := chain_first(ui, {.Clickable})
		focus_target := chain_first(ui, {.Focusable})
		keep_focus := false
		tab_start: Id
		if focus_target != 0 && .No_Click_Focus in prev_get(ui, focus_target).flags {
			keep_focus = .Clickable in prev_get(ui, focus_target).flags
			tab_start = focus_target
			focus_target = 0
		}
		for id in hit_chain(ui) {
			if .Scroll_Y not_in prev_get(ui, id).flags do continue

			if scrollbar_part(id, click_target) {
				focus_target = 0
				keep_focus = true
			}
			break
		}
		// A scroll area focusable only for keyboard reach takes no focus from a click.
		area := scroll_state(ui, focus_target)
		if area != nil && area.self_focus do focus_target = 0
		if ui.menu_mode && len(ui.dismissed) > 0 && !inside_open_menu(ui) {
			click_target = 0
			focus_target = 0
		}

		ui.active = click_target
		ui.active_button = .Left

		ui.scroll_click = 0
		on_control := false
		on_bar := false
		for id in hit_chain(ui) {
			flags := prev_get(ui, id).flags
			if .Scroll_Y in flags {
				on_bar = scrollbar_part(id, click_target)
				if !on_control || on_bar do ui.scroll_click = id
				break
			}
			if .Clickable in flags || .Focusable in flags {
				on_control = true
			}
		}

		ui.tab_start = tab_start
		if focus_target != 0 {
			set_focus(ui, focus_target, false)
		} else if ui.focus != 0 &&
		   !keep_focus &&
		   !pointer_over(ui, ui.focus) &&
		   !chain_has(ui, .No_Blur) {
			set_focus(ui, 0, false)
		}

		if ui.focus != 0 do ui.focus_visible = false
	}

	// As in a browser, a plain click on text to select is the control's that holds it: only a
	// drag selects.
	if let_go(ui, .Left) && ui.active != 0 {
		owner := text_click_owner(ui)
		if owner != 0 do ui.active = owner
	}

	if pointer.pressed[.Right] {
		ui.right_target = chain_first(ui, {.Context_Target})
		ui.right_click = chain_first(ui, {.Clickable})
	}
}

@(private)
text_click_owner :: proc(ui: ^UI) -> Id {
	pointer := &ui.pointer
	pressed := prev_get(ui, ui.active)
	if pressed.flags & {.Selectable, .Text_Input} != {.Selectable} do return 0
	if pointer.clicks > 1 || .Shift in ui.mods do return 0

	moved := pointer_pos(ui) - pointer.press_pos
	if abs(moved.x) > DOUBLE_CLICK_DISTANCE || abs(moved.y) > DOUBLE_CLICK_DISTANCE do return 0

	not_owners: Node_Flags = {.Selectable, .Text_Input, .Region, .Scroll_X, .Scroll_Y}
	current := pressed.parent
	for depth := 0; current != 0 && depth < MAX_CHAIN_DEPTH; depth += 1 {
		previous := prev_get(ui, current) or_break
		if previous.flags & {.Disabled, .Layer} != {} do return 0
		if .Clickable in previous.flags && previous.flags & not_owners == {} do return current

		current = previous.parent
	}
	return 0
}

@(private)
inside_open_menu :: proc(ui: ^UI) -> bool {
	for layer in ui.open_layers {
		if layer.menu && pointer_over(ui, layer.id) do return true
	}
	return false
}

@(private)
chain_has :: proc(ui: ^UI, flag: Node_Flag) -> bool {
	for id in hit_chain(ui) {
		if flag in prev_get(ui, id).flags do return true
	}
	return false
}

// A scroll of the container under a pressed button cancels the press.
@(private)
cancel_scrolled_press :: proc(ui: ^UI) {
	if ui.wheel_target == 0 || ui.active == 0 || ui.active == ui.wheel_target {
		return
	}

	flags := prev_get(ui, ui.active).flags
	if .Clickable not_in flags || flags & {.Text_Input, .Selectable, .Scroll_Y, .Scroll_X} != {} {
		return
	}

	if is_inside(ui, ui.active, ui.wheel_target) {
		ui.active = 0
	}
}

// A submit or an unhandled Return that came before the default button was built reaches it next frame.
@(private)
default_frame_end :: proc(ui: ^UI) {
	defer ui.default_button = false
	if !ui.default_button || ui.submit_carried {
		return
	}

	if ui.submit_from != 0 {
		ui.submit_next = ui.submit_from
	} else if ui.focus != 0 &&
	   .Clickable not_in prev_get(ui, ui.focus).flags &&
	   key_pressed(ui, .Enter) {
		ui.submit_next = ui.focus
	}
	if ui.submit_next != 0 do ui.dirty = true
}
