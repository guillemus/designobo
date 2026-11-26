package doui

import "base:runtime"

Scroll_State :: struct {
	offset:      Vec2,
	content:     Vec2,
	view:        Vec2,
	last_active: f64,
	drag:        bool,
	drag_axis:   int,
	grab:        f32,
	pending:     Vec2,
	vel:         Vec2,
	step_t:      f64,
	keys:        Scroll_Keys,
	smooth:      Maybe(f32),
}

Scroll_Keys :: enum u8 {
	Click,
	Focus,
	Page,
	None,
}

SCROLL_TAG :: 0x5c011
SCROLLBAR_FADE_TAG :: 0xfade
SCROLLBAR_TAG :: 0xba5
SMOOTH_SCROLL_MAX_STEP :: 0.05
SMOOTH_SCROLL_FIRST_STEP :: 1.0 / 120
SMOOTH_SCROLL_REST_DISTANCE :: 0.5
SMOOTH_SCROLL_REST_SPEED :: 20

scroll_state :: proc(ui: ^Context, id: Id) -> ^Scroll_State {
	return peek_state(ui, sub_id(id, SCROLL_TAG), Scroll_State)
}

@(private)
max_offset :: proc(scroll_state: ^Scroll_State) -> Vec2 {
	max_x := max(0, scroll_state.content.x - scroll_state.view.x)
	max_y := max(0, scroll_state.content.y - scroll_state.view.y)
	return {max_x, max_y}
}

@(private)
scroll_begin :: proc(
	ui: ^Context,
	id: Id,
	box: Box,
	horizontal: bool,
	keys := Scroll_Keys.Click,
	smooth: Maybe(f32) = nil,
) -> i32 {
	scroll_state, _ := get_state(ui, sub_id(id, SCROLL_TAG), Scroll_State)
	scroll_state.keys = keys
	scroll_state.smooth = smooth

	clipped_box := box
	clipped_box.clip = true

	flags: Node_Flags = {.Hit, .Scroll_Y}
	if horizontal {
		flags += {.Scroll_X}
	}
	new_node_idx := enter_node(ui, id, clipped_box, flags)
	if previous, ok := ui.previous[id];
	   ok && keys == .Page && previous.rect.w * previous.rect.h > ui.main_scroll_area && !inside_layer(ui) {
		ui.main_scroll = id
		ui.main_scroll_area = previous.rect.w * previous.rect.h
	}

	if ui.wheel_target == id && ui.pointer.wheel != {} {
		wheel := ui.pointer.wheel
		if scroll_state.pending == {} {
			scroll_state.step_t = ui.time - SMOOTH_SCROLL_FIRST_STEP
		}

		if horizontal {
			scroll_state.pending.x -= wheel.x
		}
		scroll_state.pending.y -= wheel.y
		clamp_pending(scroll_state)
		scroll_state.last_active = ui.time

		ui.pointer.wheel = {}
		ui.dirty = true
	}

	scroll_step(ui, scroll_state)
	drag_thumb(ui, id, scroll_state)
	if !horizontal {
		scroll_state.offset.x = 0
		scroll_state.pending.x = 0
	}
	ui.nodes[new_node_idx].scroll = scroll_state.offset
	return new_node_idx
}

@(private)
clamp_pending :: proc(scroll_state: ^Scroll_State) {
	max_scroll := max_offset(scroll_state)
	target_x := clamp(scroll_state.offset.x + scroll_state.pending.x, 0, max_scroll.x)
	target_y := clamp(scroll_state.offset.y + scroll_state.pending.y, 0, max_scroll.y)
	scroll_state.pending.x = target_x - scroll_state.offset.x
	scroll_state.pending.y = target_y - scroll_state.offset.y
}

@(private)
scroll_step :: proc(ui: ^Context, scroll_state: ^Scroll_State) {
	if scroll_state.pending == {} {
		scroll_state.vel = {}
		return
	}

	smooth_time := motion_speed(ui) * (scroll_state.smooth.? or_else ui.styles.scrollbar.smooth)
	if smooth_time <= 0 {
		scroll_state.offset += scroll_state.pending
		scroll_state.pending = {}
		scroll_state.vel = {}
		return
	}

	step_seconds := f32(min(ui.time - scroll_state.step_t, SMOOTH_SCROLL_MAX_STEP))
	if step_seconds <= 0 do return

	omega := 2 / smooth_time
	x := omega * step_seconds
	decay := 1 / (1 + x + 0.48 * x * x + 0.235 * x * x * x)

	change := -scroll_state.pending
	temp := (scroll_state.vel + omega * change) * step_seconds
	scroll_state.vel = (scroll_state.vel - omega * temp) * decay
	rest := (change + temp) * decay

	rest_is_small := abs(rest.x) < SMOOTH_SCROLL_REST_DISTANCE && abs(rest.y) < SMOOTH_SCROLL_REST_DISTANCE
	speed_is_small :=
		abs(scroll_state.vel.x) < SMOOTH_SCROLL_REST_SPEED && abs(scroll_state.vel.y) < SMOOTH_SCROLL_REST_SPEED
	if rest_is_small && speed_is_small {
		rest = {}
	}

	scroll_state.offset += scroll_state.pending + rest
	scroll_state.pending = -rest
	scroll_state.step_t = ui.time
	scroll_state.last_active = ui.time

	if scroll_state.pending == {} {
		scroll_state.vel = {}
	} else {
		wake(ui, ui.time + 0.001)
	}
}

@(private)
Scrollbar_Geometry :: struct {
	track:   Rect,
	thumb_h: f32,
	span:    f32,
}

@(private)
scrollbar_geometry :: proc(
	style: ^Scrollbar_Style,
	view_rect: Rect,
	scroll_state: ^Scroll_State,
	axis := 1,
) -> Scrollbar_Geometry {
	track_w := style.track_width
	ends := style.end_inset
	track := Rect{view_rect.w - track_w, ends, track_w, view_rect.h - 2 * ends}
	length := track.h
	view := view_rect.h
	if axis == 0 {
		track = {ends, view_rect.h - track_w, view_rect.w - 2 * ends, track_w}
		if scroll_state.content.y > view_rect.h + 1 {
			track.w -= track_w
		}
		length = track.w
		view = view_rect.w
	}
	thumb_h := min(length, max(style.min_thumb, length * view / scroll_state.content[axis]))
	span := max(1, length - thumb_h)
	return Scrollbar_Geometry{track = track, thumb_h = thumb_h, span = span}
}

@(private)
drag_thumb :: proc(ui: ^Context, id: Id, scroll_state: ^Scroll_State) {
	if !scroll_state.drag || !ui.pointer.down[.Left] do return

	previous, ok := ui.previous[id]
	if !ok do return

	axis := scroll_state.drag_axis
	geometry := scrollbar_geometry(&ui.styles.scrollbar, previous.rect, scroll_state, axis)
	max_scroll := max_offset(scroll_state)

	track_start := [2]f32{previous.rect.x + geometry.track.x, previous.rect.y + geometry.track.y}
	pointer := ui.pointer.pos[axis] - track_start[axis] - scroll_state.grab
	scroll_state.offset[axis] = clamp(pointer / geometry.span * max_scroll[axis], 0, max_scroll[axis])
	scroll_state.last_active = ui.time
}

@(private)
scroll_finish :: proc(ui: ^Context) {
	node_idx := ui.stack[len(ui.stack) - 1]
	id := ui.nodes[node_idx].id
	scroll_state := scroll_state(ui, id)
	previous, ok := ui.previous[id]

	if scroll_state != nil && ok {
		reach := scroll_keys_reach(ui, id, node_idx, scroll_state.keys)
		for &event in ui.events {
			if !reach do break
			if event.kind != .Key || event.handled do continue

			delta, is_scroll_key := scroll_key_delta(ui, event, previous.rect, .Scroll_X in ui.nodes[node_idx].flags)
			if !is_scroll_key do continue

			max_scroll := max_offset(scroll_state)
			target := scroll_state.offset + scroll_state.pending + delta
			target = {clamp(target.x, 0, max_scroll.x), clamp(target.y, 0, max_scroll.y)}
			if target == scroll_state.offset + scroll_state.pending do continue

			event.handled = true
			scroll_state.offset = target
			scroll_state.pending = {}
			scroll_state.last_active = ui.time
			ui.dirty = true
		}

		if scroll_state.drag && !ui.pointer.down[.Left] {
			scroll_state.drag = false
		}

		bar_style := &ui.styles.scrollbar
		visible_until := scroll_state.last_active + f64(bar_style.visible_for)
		recent := ui.time < visible_until
		if recent {
			wake(ui, visible_until + 0.05)
		}

		first_axis := .Scroll_X in ui.nodes[node_idx].flags ? 0 : 1
		for axis in first_axis ..= 1 {
			view := axis == 0 ? previous.rect.w : previous.rect.h
			if scroll_state.content[axis] <= view + 1 do continue

			tag := u64(axis == 0 ? 0x100 : 0)
			bar_id := sub_id(id, SCROLLBAR_TAG + tag)
			bar := interact(ui, bar_id)

			geometry := scrollbar_geometry(bar_style, previous.rect, scroll_state, axis)
			track := geometry.track
			thumb_h := geometry.thumb_h
			max_scroll := max_offset(scroll_state)

			thumb_y: f32 = 0
			if max_scroll[axis] > 0 {
				thumb_y = geometry.span * scroll_state.offset[axis] / max_scroll[axis]
			}

			if bar.pressed && ui.pointer.pressed[.Left] {
				track_start := [2]f32{previous.rect.x + track.x, previous.rect.y + track.y}
				pointer := ui.pointer.pos[axis] - track_start[axis]
				if pointer >= thumb_y && pointer <= thumb_y + thumb_h {
					scroll_state.grab = pointer - thumb_y
				} else {
					scroll_state.grab = thumb_h / 2
				}
				scroll_state.drag = true
				scroll_state.drag_axis = axis
				scroll_state.pending = {}
				ui.dirty = true
			}

			dragging := scroll_state.drag && scroll_state.drag_axis == axis
			add_node(
				ui,
				bar_id,
				.Box,
				{
					position = .Absolute,
					offset = {track.x, track.y},
					width = fixed(track.w),
					height = fixed(track.h),
					clickable = true,
				},
				{.Hidden_A11y},
			)

			active := bar.hovered || dragging
			visible := active || recent || (bar_style.on_hover && is_hovered(ui, id))
			shown: f32 = visible ? 1 : 0
			if bar_style.fade > 0 {
				shown = presence_value(ui, sub_id(id, SCROLLBAR_FADE_TAG + tag), visible, {duration = bar_style.fade})
			}
			if shown <= 0 do continue

			thumb_color := bar_style.thumb
			if active {
				thumb_color = bar_style.thumb_hover
			}
			thumb_color = fade_color(thumb_color, shown)

			thumb_w := bar_style.width
			if active {
				thumb_w = bar_style.active_width
			}

			if active && bar_style.band.a > 0 {
				band := Rect{track.x, 0, track.w, view}
				if axis == 0 {
					band = {0, track.y, view, track.h}
				}
				add_node(
					ui,
					sub_id(id, 0x7c + tag),
					.Box,
					{
						position = .Absolute,
						offset = {band.x, band.y},
						width = fixed(band.w),
						height = fixed(band.h),
						fill = fade_color(bar_style.band, shown),
					},
					{.Hidden_A11y},
				)
			}

			inset := bar_style.inset
			thumb := Rect{track.x + track.w - thumb_w - inset, track.y + thumb_y, thumb_w, thumb_h}
			if axis == 0 {
				thumb = {track.x + thumb_y, track.y + track.h - thumb_w - inset, thumb_h, thumb_w}
			}
			add_node(
				ui,
				sub_id(id, 0x7b + tag),
				.Box,
				{
					position = .Absolute,
					offset = {thumb.x, thumb.y},
					width = fixed(thumb.w),
					height = fixed(thumb.h),
					fill = thumb_color,
					radius = bar_style.rounded ? thumb_w / 2 : 0,
				},
				{.Hidden_A11y},
			)
		}
	}
	leave(ui)
}

@(private)
fade_color :: proc(color: Color, amount: f32) -> Color {
	if amount >= 1 {
		return color
	}
	return with_alpha(color, u8(f32(color.a) * amount + 0.5))
}

@(private)
SCROLL_LINE :: 40
SCROLL_FAR :: 1e9

@(private)
inside_layer :: proc(ui: ^Context) -> bool {
	for node_idx in ui.stack {
		if .Layer in ui.nodes[node_idx].flags {
			return true
		}
	}
	return false
}

@(private)
pick_key_scroll :: proc(ui: ^Context) {
	if ui.main_scroll != 0 {
		ui.prev_main_scroll = ui.main_scroll
	}
	ui.main_scroll = 0
	ui.main_scroll_area = 0

	ui.key_scroll = 0
	ui.key_scroll_page = false
	if _, ok := ui.previous[ui.scroll_click]; ok && ui.scroll_click != 0 {
		ui.key_scroll = ui.scroll_click
		return
	}
	ui.key_scroll_page = true
	for id in ui.chain {
		if .Scroll_Y not_in ui.previous[id].flags do continue

		scroll_state := scroll_state(ui, id)
		if scroll_state != nil && scroll_state.keys == .Page {
			ui.key_scroll = id
			return
		}
	}
	if _, ok := ui.previous[ui.prev_main_scroll]; ok {
		ui.key_scroll = ui.prev_main_scroll
	}
}

@(private)
scroll_keys_reach :: proc(ui: ^Context, id: Id, node_idx: i32, keys: Scroll_Keys) -> bool {
	if keys == .None {
		return false
	}
	if ui.focus != 0 {
		focused, ok := ui.previous[ui.focus]
		if ok && .Text_Input in focused.flags {
			return false
		}
		if node_in_subtree_open(ui, ui.focus, node_idx) {
			return true
		}
		if !ok || .Selectable not_in focused.flags {
			return false
		}
	}
	if keys == .Focus || (keys == .Click && ui.key_scroll_page) {
		return false
	}
	return is_inside(ui, ui.key_scroll, id)
}

@(private)
scroll_key_delta :: proc(ui: ^Context, event: Event, view: Rect, horizontal: bool) -> (Vec2, bool) {
	page := max(SCROLL_LINE, view.h - SCROLL_LINE)
	primary := primary_mod(ui)
	mods := event.mods

	#partial switch event.key {
	case .Up, .Down:
		sign: f32 = event.key == .Up ? -1 : 1
		if mods == {} {
			return {0, sign * SCROLL_LINE}, true
		}
		if mods == {.Cmd} && ui.host.platform == .Mac {
			return {0, sign * SCROLL_FAR}, true
		}
	case .Left, .Right:
		if horizontal && mods == {} {
			sign: f32 = event.key == .Left ? -1 : 1
			return {sign * SCROLL_LINE, 0}, true
		}
	case .Page_Up, .Page_Down:
		if mods == {} || mods == {.Shift} {
			sign: f32 = event.key == .Page_Up ? -1 : 1
			return {0, sign * page}, true
		}
	case .Space:
		if mods == {} {
			return {0, page}, true
		}
		if mods == {.Shift} {
			return {0, -page}, true
		}
	case .Home, .End:
		if mods == {} || (mods == {primary} && ui.host.platform != .Mac) {
			sign: f32 = event.key == .Home ? -1 : 1
			return {0, sign * SCROLL_FAR}, true
		}
	}
	return {}, false
}

@(private)
node_in_subtree_open :: proc(ui: ^Context, id: Id, root: i32) -> bool {
	for node_idx in root ..< i32(len(ui.nodes)) {
		if ui.nodes[node_idx].id == id {
			return true
		}
	}
	return false
}

@(private)
scroll_end :: proc(
	ui: ^Context,
	box: Box,
	horizontal: bool,
	keys: Scroll_Keys,
	smooth: Maybe(f32),
	loc: runtime.Source_Code_Location,
) {
	scroll_finish(ui)
}

@(require_results, deferred_in = scroll_end)
scroll :: proc(
	ui: ^Context,
	box: Box,
	horizontal := false,
	keys := Scroll_Keys.Click,
	smooth: Maybe(f32) = nil,
	loc := #caller_location,
) -> bool {
	id := make_id(ui, loc, box.key)
	scroll_begin(ui, id, box, horizontal, keys, smooth)
	return true
}

@(private)
pick_wheel_target :: proc(ui: ^Context) {
	ui.wheel_target = 0
	wheel := ui.pointer.wheel
	if wheel == {} do return

	first: Id
	for id in ui.chain {
		previous := ui.previous[id]
		if .Region in previous.flags {
			ui.wheel_target = id
			return
		}
		if .Scroll_Y not_in previous.flags do continue

		scroll_state := scroll_state(ui, id)
		if scroll_state == nil do continue

		if first == 0 {
			first = id
		}

		max_scroll := max_offset(scroll_state)
		offset := scroll_state.offset + scroll_state.pending

		can_scroll_y := (wheel.y > 0 && offset.y > 0) || (wheel.y < 0 && offset.y < max_scroll.y)
		if can_scroll_y {
			ui.wheel_target = id
			return
		}

		can_scroll_x := (wheel.x > 0 && offset.x > 0) || (wheel.x < 0 && offset.x < max_scroll.x)
		if .Scroll_X in previous.flags && can_scroll_x {
			ui.wheel_target = id
			return
		}
	}
	ui.wheel_target = first
}

@(private)
after_layout :: proc(ui: ^Context) {
	zone(.After_Layout)

	for &node in ui.nodes {
		if .Scroll_Y not_in node.flags do continue

		scroll_state := scroll_state(ui, node.id)
		if scroll_state == nil do continue

		scroll_state.content = {node.content_w, node.content_h}
		scroll_state.view = {node.w, node.h}

		max_scroll := max_offset(scroll_state)
		clamped := Vec2{clamp(scroll_state.offset.x, 0, max_scroll.x), clamp(scroll_state.offset.y, 0, max_scroll.y)}
		if clamped != scroll_state.offset {
			scroll_state.offset = clamped
			ui.dirty = true
		}
		clamp_pending(scroll_state)
	}

	target := ui.reveal
	if target == 0 && ui.focus_by_key {
		target = ui.focus
	}
	if target == 0 do return

	ui.reveal = 0
	ui.focus_by_key = false

	target_idx := find_node(ui, target)
	if target_idx < 0 do return

	node := &ui.nodes[target_idx]
	rect := node_rect(node)

	parent_idx := node.parent
	for parent_idx >= 0 {
		parent := &ui.nodes[parent_idx]
		if .Scroll_X in parent.flags {
			scroll_state := scroll_state(ui, parent.id)
			if scroll_state != nil {
				left := parent.x
				right := parent.x + parent.w

				delta: f32
				if rect.x < left + 4 {
					delta = rect.x - left - 8
				} else if rect.x + rect.w > right - 4 {
					delta = rect.x + rect.w - right + 8
				}
				if rect.w > parent.w {
					delta = rect.x - left
				}

				if delta != 0 {
					max_scroll := max_offset(scroll_state)
					new_offset := clamp(scroll_state.offset.x + delta, 0, max_scroll.x)
					if new_offset != scroll_state.offset.x {
						scroll_state.offset.x = new_offset
						scroll_state.pending = {}
						scroll_state.last_active = ui.time
						ui.dirty = true
						rect.x -= delta
					}
				}
			}
		}
		if .Scroll_Y in parent.flags {
			scroll_state := scroll_state(ui, parent.id)
			if scroll_state != nil {
				top := parent.y
				bottom := parent.y + parent.h

				delta: f32
				if rect.y < top + 4 {
					delta = rect.y - top - 8
				} else if rect.y + rect.h > bottom - 4 {
					delta = rect.y + rect.h - bottom + 8
				}
				if rect.h > parent.h {
					delta = rect.y - top
				}

				if delta != 0 {
					max_scroll := max_offset(scroll_state)
					new_offset := clamp(scroll_state.offset.y + delta, 0, max_scroll.y)
					if new_offset != scroll_state.offset.y {
						scroll_state.offset.y = new_offset
						scroll_state.pending = {}
						scroll_state.last_active = ui.time
						ui.dirty = true
						rect.y -= delta
					}
				}
			}
		}
		parent_idx = parent.parent
	}
}
