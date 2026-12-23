package dui

import "base:runtime"
import "core:math"

Scroll_State :: struct {
	offset:       Vec2,
	content:      Vec2,
	view:         Vec2,
	last_active:  f64,
	drag:         bool,
	drag_axis:    int,
	grab:         f32,
	// Where the pointer last took the thumb. While it holds still the offset is left alone: rows
	// measured on the way change what a place on the track stands for.
	dragged_to:   Maybe(f32),
	pending:      Vec2,
	vel:          Vec2,
	step_t:       f64,
	keys:         Scroll_Keys,
	smooth:       Maybe(f32),
	contain:      bool,
	follow:       bool,
	anchor:       Id,
	anchor_y:     f32,
	// What the last build's layout did to the offset and the anchor, to take back when that layout
	// used stale widths or culled sizes: clamped to a height or anchored to a place about to change.
	laid:         Scroll_Laid,
	auto_t:       f64,
	programmatic: bool,
	bars:         Scroll_Bars,
	gutter:       Scrollbar_Gutter,
	takes_space:  bool,
	bar_since:    [2]f64,
	// When builds began to leave each bar out, while they do.
	bar_hidden:   [2]f64,
	page_dir:     f32,
	page_axis:    int,
	page_at:      f64,
	self_focus:   bool,
	// The first of ui.cull_items culled inside it this build.
	culled_from:  i32,
	arrows:       bool,
	// Where the area was laid out, in the window.
	laid_at:      Vec2,
	arrow_at:     f64,
	wheel_frame:  u64,
	// For rows lists, which keep their place in f64: how far relative moves (the wheel, glides,
	// keys, a focus reveal) took offset.y since the list last read it, exact where offset rounds far
	// down, and whether offset was set outright since (scroll_to, the thumb), moved counting from there.
	moved:        f32,
	jumped:       bool,
}

Scroll_Keys :: enum u8 {
	Click,
	Focus,
	Page,
	None,
}

// One area's bars: Keep shows them with the pointer away, Hide never shows them.
Scroll_Bars :: enum u8 {
	Auto,
	Keep,
	Hide,
}

// The layout space vertical always-shown bars take: Auto only while the content overflows, Overlay
// never (the bar paints over the content and only its thumb takes presses), Stable always.
Scrollbar_Gutter :: enum u8 {
	Auto,
	Overlay,
	Stable,
}

SCROLL_TAG :: 0x5c011
SCROLLBAR_ARM_TIME :: 0.15
// Programmatic glides start gently, like an animated scroll-to.
SCROLL_TO_SMOOTH :: 0.25
SCROLLBAR_PAGE_DELAY :: 0.35
SCROLLBAR_PAGE_REPEAT :: 0.06
SCROLLBAR_FADE_TAG :: 0xfade
SCROLLBAR_TAG :: 0xba5
SMOOTH_SCROLL_MAX_STEP :: 0.05
SMOOTH_SCROLL_FIRST_STEP :: 1.0 / 120
SMOOTH_SCROLL_REST_DISTANCE :: 0.5
SMOOTH_SCROLL_REST_SPEED :: 20

// Always-shown bars take layout space, as Scrollbar_Gutter says. Windows and Linux bars are classic unless the system hides
// them (Windows "Automatically hide scroll bars"); mac ones follow "Show scroll bars".
scrollbars_always :: proc(ui: ^UI) -> bool {
	if ui.host.platform == .Windows || ui.host.platform == .Linux {
		return !ui.system.scrollbars_auto_hide
	}
	return scrollbar_mode(ui) == .Always
}

// Classic Windows bars have an arrow button at each end.
@(private)
scroll_arrows :: proc(ui: ^UI, scroll_state: ^Scroll_State) -> bool {
	return ui.host.platform == .Windows && scrollbars_always(ui) && scroll_state.bars != .Hide
}

scroll_state :: proc(ui: ^UI, id: Id) -> ^Scroll_State {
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
	ui: ^UI,
	id: Id,
	box: Box,
	horizontal: bool,
	keys := Scroll_Keys.Click,
	smooth: Maybe(f32) = nil,
	contain := false,
	follow := false,
	bars := Scroll_Bars.Auto,
	gutter: Maybe(Scrollbar_Gutter) = nil,
) -> i32 {
	scroll_state, _ := get_state(ui, sub_id(id, SCROLL_TAG), Scroll_State)
	scroll_state.keys = keys
	scroll_state.smooth = smooth
	scroll_state.contain = contain
	scroll_state.follow = follow
	scroll_state.bars = bars
	scroll_state.gutter = gutter.? or_else ui.styles.scrollbar.gutter
	scroll_state.arrows = scroll_arrows(ui, scroll_state)
	scroll_state.culled_from = i32(len(ui.cull_items))

	clipped_box := box
	clipped_box.clip = true
	takes_space: bool
	switch scroll_state.gutter {
	case .Auto:
		takes_space = scroll_state.content.y > scroll_state.view.y + 1
		// Content laid out by a width it no longer has says nothing: deciding by it, the bar could
		// come and go forever.
		if ui.widths_stale do takes_space = scroll_state.takes_space
	case .Overlay:
	case .Stable:
		takes_space = true
	}
	scroll_state.takes_space = takes_space
	if takes_space && bars != .Hide && scrollbars_always(ui) {
		clipped_box.padding.right += ui.styles.scrollbar.track_width
	}

	flags: Node_Flags = {.Hit, .Scroll_Y}
	if horizontal do flags += {.Scroll_X}
	if keys == .Page {
		clipped_box.focusable = true
		flags += {.No_Tab, .No_Click_Focus}
	}
	new_node_idx := enter_node(ui, id, clipped_box, flags)
	append(&ui.scroll_nodes, new_node_idx)
	if previous, ok := prev_get(ui, id); ok {
		area := previous.rect.w * previous.rect.h
		if keys == .Page && area > ui.main_scroll_area && !inside_layer(ui) {
			ui.main_scroll = id
			ui.main_scroll_area = area
		}
	}

	if ui.wheel_target == id && ui.pointer.wheel != {} {
		if scroll_state.wheel_frame != ui.frame {
			wheel_apply(ui, scroll_state, horizontal)
			ui.dirty = true
		}
		ui.pointer.wheel = {}
	}

	scroll_step(ui, scroll_state)
	auto_scroll(ui, id, scroll_state)
	drag_thumb(ui, id, scroll_state)
	if !horizontal {
		scroll_state.offset.x = 0
		scroll_state.pending.x = 0
	}

	// At a fraction of a pixel each part of the content would round on its own, and shake against the
	// others as they scroll.
	node_extra_mut(ui, &ui.nodes[new_node_idx]).scroll = snap_point(ui, scroll_state.offset)
	ui.cull_stack[len(ui.cull_stack) - 1].scroll_offset = snap_point(ui, scroll_state.offset)
	if max_y := max_offset(scroll_state).y; max_y > 0 {
		node_a11y_mut(ui, &ui.nodes[new_node_idx]).num = f64(
			clamp(scroll_state.offset.y / max_y, 0, 1) * 100,
		)
	}
	return new_node_idx
}

// Scrolls the scroll area id to offset, gliding unless reduced motion; it takes over from a glide
// on its way.
scroll_to :: proc(ui: ^UI, id: Id, offset: Vec2, animate := true) {
	scroll_state := scroll_state(ui, id)
	if scroll_state == nil do return

	max_scroll := max_offset(scroll_state)
	target := Vec2{clamp(offset.x, 0, max_scroll.x), clamp(offset.y, 0, max_scroll.y)}
	if animate && motion_speed(ui) > 0 {
		if scroll_state.pending == {} {
			scroll_state.step_t = ui.time - SMOOTH_SCROLL_FIRST_STEP
		}
		scroll_state.pending = target - scroll_state.offset
		scroll_state.programmatic = true
	} else {
		scroll_state.offset = target
		scroll_state.pending = {}
		scroll_state.vel = {}
		scroll_state.moved, scroll_state.jumped = 0, true
	}
	scroll_state.last_active = ui.time
	ui.dirty = true
}

AUTO_SCROLL_ZONE :: 30
// Pixels a second for each pixel the pointer is into the edge zone; past the edge it keeps rising.
AUTO_SCROLL_RATE :: 36
AUTO_SCROLL_MAX :: 4000
AUTO_SCROLL_STEP :: 1.0 / 60

// The scroll area held near its edge scrolls, and how fast. A drag scrolls the innermost area
// under the pointer that can scroll toward that edge, else the one around its source while the
// pointer is past its end; a drag selection scrolls its own list (ui.auto_scroll_hold).
@(private)
pick_auto_scroll :: proc(ui: ^UI) {
	ui.auto_scroll = 0
	ui.auto_scroll_speed = {}
	hold := ui.auto_scroll_hold
	ui.auto_scroll_hold = 0
	if hold != 0 && ui.pointer.down[.Left] {
		if speed := auto_scroll_speed(ui, hold, false, true); speed != {} {
			ui.auto_scroll = hold
			ui.auto_scroll_speed = speed
		}
		return
	}

	if !ui.drag.active || ui.drag.dropped do return

	for id in hit_chain(ui) {
		if speed := auto_scroll_speed(ui, id, true, true); speed != {} {
			ui.auto_scroll = id
			ui.auto_scroll_speed = speed
			return
		}
		if previous, ok := prev_get(ui, id); ok && .Layer in previous.flags {
			return
		}
	}

	id := ui.drag.source
	for _ in 0 ..< MAX_CHAIN_DEPTH {
		if id == 0 do return

		if speed := auto_scroll_speed(ui, id, true, false); speed != {} {
			ui.auto_scroll = id
			ui.auto_scroll_speed = speed
			return
		}
		previous := prev_get(ui, id) or_break
		id = previous.parent
	}
}

// How fast scroll area id scrolls with the pointer where it is: nonzero within AUTO_SCROLL_ZONE of
// an edge it can scroll toward, or past it. inside wants the pointer over the area across the axis.
@(private)
auto_scroll_speed :: proc(ui: ^UI, id: Id, horizontal: bool, inside: bool) -> Vec2 {
	previous, ok := prev_get(ui, id)
	if !ok || .Scroll_Y not_in previous.flags do return {}

	scroll_state := scroll_state(ui, id)
	if scroll_state == nil do return {}

	rect := previous.rect
	pos := pointer_pos(ui)
	if !inside && (pos.x < rect.x || pos.x > rect.x + rect.w) {
		return {}
	}

	max_scroll := max_offset(scroll_state)
	speed: Vec2
	for axis in 0 ..< 2 {
		if axis == 0 && (!horizontal || .Scroll_X not_in previous.flags) {
			continue
		}

		start := rect.y
		size := rect.h
		if axis == 0 {
			start = rect.x
			size = rect.w
		}
		zone := min(f32(AUTO_SCROLL_ZONE), size / 2)
		if zone <= 0 do continue

		pointer_at := pos[axis]
		if pointer_at > start + size - zone && scroll_state.offset[axis] < max_scroll[axis] {
			speed[axis] = min(
				AUTO_SCROLL_MAX,
				(pointer_at - (start + size - zone)) * AUTO_SCROLL_RATE,
			)
		} else if pointer_at < start + zone && scroll_state.offset[axis] > 0 {
			speed[axis] = -min(AUTO_SCROLL_MAX, (start + zone - pointer_at) * AUTO_SCROLL_RATE)
		}
	}
	return speed
}

@(private)
auto_scroll :: proc(ui: ^UI, id: Id, scroll_state: ^Scroll_State) {
	if ui.auto_scroll != id {
		scroll_state.auto_t = 0
		return
	}

	invariant(ui.auto_scroll_speed != {}, "dui: auto scroll names this area with no speed")
	elapsed := ui.time - scroll_state.auto_t
	// At its own pace, as woken: a frame in between, as for a pointer move, scrolls nothing.
	if scroll_state.auto_t > 0 && elapsed >= AUTO_SCROLL_STEP && elapsed < 0.1 {
		max_scroll := max_offset(scroll_state)
		step := ui.auto_scroll_speed * f32(elapsed)
		next := scroll_state.offset + step
		scroll_state.offset = {clamp(next.x, 0, max_scroll.x), clamp(next.y, 0, max_scroll.y)}
		scroll_state.moved += step.y
		scroll_state.pending = {}
		scroll_state.last_active = ui.time
	}
	if scroll_state.auto_t == 0 || elapsed >= AUTO_SCROLL_STEP {
		scroll_state.auto_t = ui.time
		ui.dirty = true
	}
	wake(ui, scroll_state.auto_t + AUTO_SCROLL_STEP)
}

@(private)
wheel_apply :: proc(ui: ^UI, scroll_state: ^Scroll_State, horizontal: bool) {
	wheel := ui.pointer.wheel
	if scroll_state.programmatic {
		scroll_state.pending = {}
		scroll_state.vel = {}
		scroll_state.programmatic = false
	}
	if scroll_state.pending == {} {
		scroll_state.step_t = ui.time - SMOOTH_SCROLL_FIRST_STEP
	}

	if horizontal {
		// A mirrored view starts at the right, so its offset grows leftwards.
		wheel_x := wheel.x
		if ui.rtl do wheel_x = -wheel.x
		scroll_state.pending.x -= wheel_x
	}
	scroll_state.pending.y -= wheel.y
	clamp_pending(scroll_state)
	// Pixel deltas from a trackpad keep the content under the fingers; only notches glide.
	if ui.pointer.wheel_precise {
		scroll_state.moved += scroll_state.pending.y
		scroll_state.offset += scroll_state.pending
		scroll_state.pending = {}
		scroll_state.vel = {}
	}
	scroll_state.last_active = ui.time
	scroll_busy(ui)
}

// A wheel over a scroll area moves it before the build, so code built ahead of the area (a
// table's header, a shadow under a toolbar) sees the new offset and one build is enough. Any
// other wheel builds again, as other input does.
@(private)
wheel_before_build :: proc(ui: ^UI, had_wheel: bool) {
	if had_wheel do ui.reruns = 0
	previous := prev_get(ui, ui.wheel_target)
	scroll_state := scroll_state(ui, ui.wheel_target)
	if ui.pointer.wheel != {} && .Scroll_Y in previous.flags && scroll_state != nil {
		wheel_apply(ui, scroll_state, .Scroll_X in previous.flags)
		scroll_step(ui, scroll_state)
		scroll_state.wheel_frame = ui.frame
		if len(ui.dismissed) == 0 do return
	}
	if had_wheel do ui.dirty = true
}

@(private)
clamp_pending :: proc(scroll_state: ^Scroll_State) {
	max_scroll := max_offset(scroll_state)
	for axis in 0 ..< 2 {
		pending := scroll_state.pending[axis]
		target := scroll_state.offset[axis] + pending
		clamped := clamp(target, 0, max_scroll[axis])
		scroll_state.pending[axis] = clamped - scroll_state.offset[axis]
		// Far down a long list offset + pending rounds by whole pixels: a move within the ends keeps its size.
		if clamped == target && abs(scroll_state.pending[axis] - pending) > 0.01 {
			scroll_state.pending[axis] = pending
		}
	}
}

@(private)
scroll_step :: proc(ui: ^UI, scroll_state: ^Scroll_State) {
	if scroll_state.pending == {} {
		scroll_state.vel = {}
		scroll_state.programmatic = false
		return
	}

	smooth := scroll_state.smooth.? or_else ui.styles.scrollbar.smooth
	smooth_time := motion_speed(ui) * smooth
	if scroll_state.programmatic {
		smooth_time = max(smooth_time, motion_speed(ui) * SCROLL_TO_SMOOTH)
	}
	if smooth_time <= 0 {
		scroll_state.moved += scroll_state.pending.y
		scroll_state.offset += scroll_state.pending
		scroll_state.pending = {}
		scroll_state.vel = {}
		return
	}

	step_seconds := f32(min(ui.time - scroll_state.step_t, SMOOTH_SCROLL_MAX_STEP))
	// Built again at the same moment: the glide still wants its next frame.
	if step_seconds <= 0 {
		wake(ui, ui.time + 0.001)
		return
	}

	omega := 2 / smooth_time
	x := omega * step_seconds
	decay := 1 / (1 + x + 0.48 * x * x + 0.235 * x * x * x)

	change := -scroll_state.pending
	temp := (scroll_state.vel + omega * change) * step_seconds
	scroll_state.vel = (scroll_state.vel - omega * temp) * decay
	rest := (change + temp) * decay

	rest_is_small :=
		abs(rest.x) < SMOOTH_SCROLL_REST_DISTANCE && abs(rest.y) < SMOOTH_SCROLL_REST_DISTANCE
	speed_is_small :=
		abs(scroll_state.vel.x) < SMOOTH_SCROLL_REST_SPEED &&
		abs(scroll_state.vel.y) < SMOOTH_SCROLL_REST_SPEED
	if rest_is_small && speed_is_small do rest = {}

	scroll_state.moved += scroll_state.pending.y + rest.y
	scroll_state.offset += scroll_state.pending + rest
	scroll_state.pending = -rest
	scroll_state.step_t = ui.time
	scroll_state.last_active = ui.time

	if scroll_state.pending == {} {
		scroll_state.vel = {}
	} else {
		scroll_busy(ui)
		wake(ui, ui.time + 0.001)
	}
}

SCROLL_HOVER_HOLD :: 0.1

// Hover is held back while content scrolls under the pointer, and comes back once it rests.
@(private)
scroll_busy :: proc(ui: ^UI) {
	ui.scroll_busy_until = ui.time + SCROLL_HOVER_HOLD
	wake(ui, ui.scroll_busy_until)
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
	if scroll_state.arrows do ends = track_w
	track := Rect{view_rect.w - track_w, ends, track_w, view_rect.h - 2 * ends}
	view := view_rect.h
	if axis == 0 {
		track = {ends, view_rect.h - track_w, view_rect.w - 2 * ends, track_w}
		if scroll_state.content.y > view_rect.h + 1 {
			track.w -= track_w
		}
		view = view_rect.w
	}
	// An area too short for its arrows has no room for a track, like a browser's.
	track.w = max(0, track.w)
	track.h = max(0, track.h)
	length := track.h
	if axis == 0 do length = track.w

	thumb_h := min(length, max(style.min_thumb, length * view / scroll_state.content[axis]))
	span := max(1, length - thumb_h)
	return Scrollbar_Geometry{track = track, thumb_h = thumb_h, span = span}
}

@(private)
drag_thumb :: proc(ui: ^UI, id: Id, scroll_state: ^Scroll_State) {
	if !scroll_state.drag || !ui.pointer.down[.Left] do return

	previous, ok := prev_get(ui, id)
	if !ok do return

	axis := scroll_state.drag_axis
	invariant(axis == 0 || axis == 1, "dui: thumb drag axis is neither 0 nor 1")
	geometry := scrollbar_geometry(&ui.styles.scrollbar, previous.rect, scroll_state, axis)
	max_scroll := max_offset(scroll_state)

	track_start := [2]f32{previous.rect.x + geometry.track.x, previous.rect.y + geometry.track.y}
	pointer := pointer_pos(ui)[axis] - track_start[axis] - scroll_state.grab
	if ui.rtl && axis == 0 {
		pointer =
			previous.rect.x +
			previous.rect.w -
			geometry.track.x -
			pointer_pos(ui).x -
			scroll_state.grab
	}
	if dragged_to, dragged := scroll_state.dragged_to.?; dragged {
		if dragged_to == pointer_pos(ui)[axis] do return
	}
	scroll_state.dragged_to = pointer_pos(ui)[axis]

	offset := clamp(pointer / geometry.span * max_scroll[axis], 0, max_scroll[axis])
	if offset != scroll_state.offset[axis] {
		scroll_state.offset[axis] = offset
		scroll_state.moved, scroll_state.jumped = 0, true
	}
	scroll_state.last_active = ui.time
}

@(private)
scroll_finish :: proc(ui: ^UI) {
	node_idx := ui.stack[len(ui.stack) - 1]
	id := ui.nodes[node_idx].id
	scroll_state := scroll_state(ui, id)
	previous, ok := prev_get(ui, id)

	if scroll_state != nil && ok {
		reach := scroll_keys_reach(ui, id, node_idx, scroll_state.keys)
		for &event in ui.events {
			if !reach do break
			if event.kind != .Key || event.handled do continue

			delta, is_scroll_key := scroll_key_delta(
				ui,
				event,
				previous.rect,
				.Scroll_X in ui.nodes[node_idx].flags,
			)
			if !is_scroll_key do continue

			max_scroll := max_offset(scroll_state)
			heading_to := scroll_state.offset + scroll_state.pending
			target := heading_to + delta
			target = {clamp(target.x, 0, max_scroll.x), clamp(target.y, 0, max_scroll.y)}
			if target == heading_to do continue

			event.handled = true
			if scroll_state.pending == {} {
				scroll_state.step_t = ui.time - SMOOTH_SCROLL_FIRST_STEP
			}
			scroll_state.pending = target - scroll_state.offset
			scroll_state.last_active = ui.time
			ui.dirty = true
		}

		if scroll_state.drag && !ui.pointer.down[.Left] {
			scroll_state.drag = false
		}

		// An overflowing scroll area with nothing focusable inside takes focus itself, so keys reach it.
		node := &ui.nodes[node_idx]
		overflows :=
			scroll_state.content.y > scroll_state.view.y + 1 ||
			(.Scroll_X in node.flags && scroll_state.content.x > scroll_state.view.x + 1)
		had_self_focus := scroll_state.self_focus
		scroll_state.self_focus = false
		if overflows &&
		   scroll_state.keys != .None &&
		   node.flags & {.Focusable, .Disabled} == {} &&
		   ui.inert == 0 {
			inner_focus := false
			focus_count := len(ui.focus_order)
			if focus_count > 0 && ui.focus_order[focus_count - 1].node > node_idx do inner_focus = true
			if !inner_focus && !had_self_focus {
				// What is out of view and not built may have something focusable, as it had when built.
				for item in ui.cull_items[scroll_state.culled_from:] {
					known := item.rem_idx >= 0 && int(item.rem_idx) < len(ui.rem_items)
					known &&= ui.rem_items[item.rem_idx].id == item.id
					if known && !ui.rem_items[item.rem_idx].focusable do continue

					inner_focus = true
					break
				}
			}
			if !inner_focus {
				scroll_state.self_focus = true
				node.flags += {.Focusable}
				register_focus(ui, node_idx)
			}
		}

		// AT reads bars on scroll areas, as AppKit's scroll views have them; a list, tree or menu
		// that scrolls itself lists only its rows.
		bar_role := node_role(ui, node)
		bars_a11y := bar_role == .None || bar_role == .Scroll_Area || bar_role == .Group
		bar_style := &ui.styles.scrollbar
		overlay := scroll_state.gutter == .Overlay
		visible_until := scroll_state.last_active + f64(bar_style.visible_for)
		// An area never scrolled was not active at the clock's start.
		recent := scroll_state.last_active > 0 && ui.time < visible_until
		if recent do wake(ui, visible_until + 0.001)

		first_axis := 1
		if .Scroll_X in ui.nodes[node_idx].flags do first_axis = 0
		for axis in first_axis ..= 1 {
			view := previous.rect.h
			if axis == 0 do view = previous.rect.w
			// By the size bars_stale goes by, which isn't snapped to pixels.
			if scroll_state.content[axis] <= scroll_state.view[axis] + 1 {
				// No bar is a hidden one: one that comes back is new, and takes no press at once.
				if scroll_state.bar_hidden[axis] == 0 do scroll_state.bar_hidden[axis] = ui.time
				continue
			}

			tag: u64 = 0
			if axis == 0 do tag = 0x100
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

			track_start := [2]f32{previous.rect.x + track.x, previous.rect.y + track.y}
			pointer: f32
			if ui.pointer.down[.Left] {
				pointer = pointer_pos(ui)[axis] - track_start[axis]
				if ui.rtl && axis == 0 {
					pointer = previous.rect.x + previous.rect.w - track.x - pointer_pos(ui).x
				}
			}
			if bar.pressed && ui.pointer.pressed[.Left] {
				on_thumb := overlay || (pointer >= thumb_y && pointer <= thumb_y + thumb_h)
				invert := .Shift in ui.mods
				if ui.host.platform == .Mac do invert = .Alt in ui.mods
				if on_thumb || ui.system.scroll_jump_to_spot != invert {
					scroll_state.grab = thumb_h / 2
					if on_thumb {
						scroll_state.grab = pointer - thumb_y
					}
					scroll_state.drag = true
					scroll_state.dragged_to = nil
					scroll_state.drag_axis = axis
					scroll_state.pending = {}
				} else {
					scroll_state.page_dir = 1
					if pointer < thumb_y {
						scroll_state.page_dir = -1
					}
					scroll_state.page_axis = axis
					scroll_state.page_at = ui.time + SCROLLBAR_PAGE_DELAY
					page_scroll(ui, scroll_state, axis, view)
				}
				ui.dirty = true
			}

			invariant(scroll_state.page_dir >= -1 && scroll_state.page_dir <= 1, "dui: scrollbar page direction is out of range")
			paging := scroll_state.page_dir != 0 && scroll_state.page_axis == axis
			if paging && !ui.pointer.down[.Left] {
				scroll_state.page_dir = 0
				paging = false
			}
			if paging {
				if ui.time >= scroll_state.page_at {
					target := scroll_state.offset[axis] + scroll_state.pending[axis]
					target_thumb: f32 = 0
					if max_scroll[axis] > 0 {
						target_thumb = geometry.span * target / max_scroll[axis]
					}

					short := pointer > target_thumb + thumb_h
					if scroll_state.page_dir < 0 {
						short = pointer < target_thumb
					}
					if short {
						page_scroll(ui, scroll_state, axis, view)
					}
					scroll_state.page_at = ui.time + SCROLLBAR_PAGE_REPEAT
				}
				wake(ui, scroll_state.page_at)
			}

			if scroll_state.arrows {
				scroll_arrow_buttons(ui, id, scroll_state, previous.rect, axis, tag, bars_a11y)
			}

			dragging := scroll_state.drag && scroll_state.drag_axis == axis
			kept := scroll_state.bars == .Keep || scrollbars_always(ui)
			active := bar.hovered || dragging || paging
			on_hover :=
				bar_style.on_hover && scrollbar_mode(ui) != .When_Scrolling && is_hovered(ui, id)
			visible := active || kept || recent || on_hover
			if scroll_state.bars == .Hide do visible = false

			// A bar that just appeared takes no press yet, so a press meant for the content under it lands there.
			// Only a frame shown without it hides it: a build run again at the same time, as when
			// the layout moves under the pointer, leaves it where it was.
			hidden_at := scroll_state.bar_hidden[axis]
			if !visible {
				if hidden_at == 0 do scroll_state.bar_hidden[axis] = ui.time
			} else if scroll_state.bar_since[axis] == 0 || (hidden_at > 0 && hidden_at < ui.time) {
				scroll_state.bar_since[axis] = ui.time
			}
			if visible do scroll_state.bar_hidden[axis] = 0
			armed_at := scroll_state.bar_since[axis] + SCROLLBAR_ARM_TIME
			armed := dragging || paging || kept || (visible && ui.time >= armed_at)
			if visible && !armed do wake(ui, armed_at)

			bar_flags: Node_Flags = {.Hidden_A11y}
			if bars_a11y do bar_flags = {}
			bar_rect := track
			if overlay {
				bar_rect.y += thumb_y
				bar_rect.h = thumb_h
				if axis == 0 {
					bar_rect = {track.x + thumb_y, track.y, thumb_h, track.h}
				}
			}
			bar_box := Box {
				position  = .Absolute,
				offset    = {bar_rect.x, bar_rect.y},
				width     = fixed(bar_rect.w),
				height    = fixed(bar_rect.h),
				clickable = armed && scroll_state.bars != .Hide,
				role      = .Scroll_Bar,
			}
			bar_idx := add_node(ui, bar_id, .Box, bar_box, bar_flags)
			bar_a11y := node_a11y_mut(ui, &ui.nodes[bar_idx])
			bar_a11y.num = f64(scroll_state.offset[axis])
			bar_a11y.max = f64(max_scroll[axis])

			shown: f32 = 0
			if visible do shown = 1
			if bar_style.fade > 0 {
				shown = presence_value(
					ui,
					sub_id(id, SCROLLBAR_FADE_TAG + tag),
					visible,
					{duration = bar_style.fade},
				)
			}
			if shown <= 0 do continue

			thumb_color := bar_style.thumb
			if active do thumb_color = bar_style.thumb_hover
			thumb_color = fade_color(thumb_color, shown)

			thumb_w := bar_style.width
			if active do thumb_w = bar_style.active_width

			if active && !overlay && bar_style.band.a > 0 {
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
			thumb_radius: f32 = 0
			if bar_style.rounded do thumb_radius = thumb_w / 2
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
					radius = thumb_radius,
				},
				{.Hidden_A11y},
			)
		}
	}
	invariant(
		len(ui.stack) > 0 && ui.stack[len(ui.stack) - 1] == node_idx,
		"dui: scroll finish left a different node on top of the stack",
	)
	leave(ui)
}

@(private)
SCROLL_ARROW_TAG :: 0xa770

// Whether target is one of the scroll area's bars or their arrow buttons, which take no focus from a
// click, as the system's scroll bars don't.
@(private)
scrollbar_part :: proc(area, target: Id) -> bool {
	if target == 0 do return false
	for tag in ([2]u64{0, 0x100}) {
		if target == sub_id(area, SCROLLBAR_TAG + tag) do return true
		for n in u64(0) ..< 2 {
			if target == sub_id(area, SCROLL_ARROW_TAG + tag + n) do return true
		}
	}
	return false
}

SCROLL_ARROW_LINE :: 20
SCROLL_ARROW_DELAY :: 0.45
SCROLL_ARROW_REPEAT :: 0.05

// The arrow buttons at the ends of a classic bar: a press scrolls a line, and holding repeats.
@(private)
scroll_arrow_buttons :: proc(
	ui: ^UI,
	id: Id,
	scroll_state: ^Scroll_State,
	view: Rect,
	axis: int,
	tag: u64,
	a11y: bool,
) {
	size := ui.styles.scrollbar.track_width
	color := ui.styles.scrollbar.thumb_hover
	arrows := [2]struct {
		label: string,
		icon:  Icon,
		at:    Vec2,
		dir:   f32,
	} {
		{"Scroll up", .Chevron_Up, {view.w - size, 0}, -1},
		{"Scroll down", .Chevron_Down, {view.w - size, view.h - size}, 1},
	}
	if axis == 0 {
		corner: f32 = 0
		if scroll_state.content.y > view.h + 1 do corner = size
		arrows = {
			{"Scroll left", .Chevron_Left, {0, view.h - size}, -1},
			{"Scroll right", .Chevron_Right, {view.w - size - corner, view.h - size}, 1},
		}
	}
	// Hidden from assistive tech along with the bar they belong to.
	arrow_flags: Node_Flags = {.No_Tab, .Hidden_A11y}
	if a11y do arrow_flags = {.No_Tab}
	for arrow, arrow_n in arrows {
		arrow_id := sub_id(id, SCROLL_ARROW_TAG + tag + u64(arrow_n))
		result := interact(ui, arrow_id)
		arrow_node := add_node(
			ui,
			arrow_id,
			.Box,
			{
				position = .Absolute,
				offset = arrow.at,
				width = fixed(size),
				height = fixed(size),
				clickable = true,
				role = .Button,
				label = arrow.label,
			},
			arrow_flags,
		)
		node_set_draw(
			ui,
			arrow_node,
			arrow_draw,
			new_clone(Arrow_Draw{arrow.icon, color}, ui.temp),
		)

		held := ui.active == arrow_id && ui.pointer.down[.Left]
		step := result.pressed && ui.pointer.pressed[.Left]
		if step {
			scroll_state.arrow_at = ui.time + SCROLL_ARROW_DELAY
		}
		repeats := held && pointer_over(ui, arrow_id)
		if repeats && !step && ui.time >= scroll_state.arrow_at {
			step = true
			// The time spent off the button owes no steps.
			scroll_state.arrow_at = max(scroll_state.arrow_at, ui.time - SCROLL_ARROW_REPEAT)
			scroll_state.arrow_at += SCROLL_ARROW_REPEAT
		}
		if step {
			delta: Vec2
			delta[axis] = arrow.dir * SCROLL_ARROW_LINE
			max_scroll := max_offset(scroll_state)
			target := scroll_state.offset + scroll_state.pending + delta
			target = {clamp(target.x, 0, max_scroll.x), clamp(target.y, 0, max_scroll.y)}
			if scroll_state.pending == {} {
				scroll_state.step_t = ui.time - SMOOTH_SCROLL_FIRST_STEP
			}
			scroll_state.pending = target - scroll_state.offset
			scroll_state.last_active = ui.time
			ui.dirty = true
		}
		if repeats do wake(ui, scroll_state.arrow_at)
	}
}

@(private)
Arrow_Draw :: struct {
	icon:  Icon,
	color: Color,
}

@(private)
arrow_draw :: proc(ui: ^UI, node: ^Node) {
	arrow := (^Arrow_Draw)(ui.node_extras[node.extra_idx].draw_data)
	draw_icon(ui, arrow.icon, rect_inset(node_rect(node), 3), arrow.color)
}

@(private)
page_scroll :: proc(ui: ^UI, scroll_state: ^Scroll_State, axis: int, view: f32) {
	max_scroll := max_offset(scroll_state)
	target := scroll_state.offset + scroll_state.pending
	target[axis] = clamp(
		target[axis] + scroll_state.page_dir * view * SCROLL_PAGE,
		0,
		max_scroll[axis],
	)
	if scroll_state.pending == {} {
		scroll_state.step_t = ui.time - SMOOTH_SCROLL_FIRST_STEP
	}
	scroll_state.pending = target - scroll_state.offset
	scroll_state.last_active = ui.time
	ui.dirty = true
}

@(private)
fade_color :: proc(color: Color, amount: f32) -> Color {
	if amount >= 1 do return color

	return with_alpha(color, u8(f32(color.a) * amount + 0.5))
}

@(private)
SCROLL_LINE :: 40
SCROLL_PAGE :: 0.875
SCROLL_FAR :: 1e9

@(private)
inside_layer :: proc(ui: ^UI) -> bool {
	for node_idx in ui.stack {
		if .Layer in ui.nodes[node_idx].flags do return true
	}
	return false
}

@(private)
pick_key_scroll :: proc(ui: ^UI) {
	if ui.main_scroll != 0 do ui.prev_main_scroll = ui.main_scroll
	ui.main_scroll = 0
	ui.main_scroll_area = 0

	ui.key_scroll = 0
	ui.key_scroll_page = false
	_, click_alive := prev_get(ui, ui.scroll_click)
	if click_alive && ui.scroll_click != 0 {
		ui.key_scroll = ui.scroll_click
		return
	}

	ui.key_scroll_page = true
	for id in ui.chain {
		if .Scroll_Y not_in prev_get(ui, id).flags do continue

		scroll_state := scroll_state(ui, id)
		if scroll_state != nil && scroll_state.keys == .Page {
			ui.key_scroll = id
			return
		}
	}
	if _, ok := prev_get(ui, ui.prev_main_scroll); ok {
		ui.key_scroll = ui.prev_main_scroll
	}
}

@(private)
scroll_keys_reach :: proc(ui: ^UI, id: Id, node_idx: i32, keys: Scroll_Keys) -> bool {
	if keys == .None do return false

	if ui.focus != 0 {
		focused, ok := prev_get(ui, ui.focus)
		if ok && .Text_Input in focused.flags {
			edit_state := peek_state(ui, sub_id(ui.focus, EDIT_STATE_TAG), Edit_State)
			if edit_state == nil || !edit_state.read_only do return false
		}
		if node_in_subtree_open(ui, ui.focus, node_idx) do return true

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
scroll_key_delta :: proc(ui: ^UI, event: Event, view: Rect, horizontal: bool) -> (Vec2, bool) {
	page := max(SCROLL_LINE, view.h * SCROLL_PAGE)
	primary := primary_mod(ui)
	mods := event.mods

	#partial switch event.key {
	case .Up, .Down:
		sign: f32 = 1
		if event.key == .Up do sign = -1
		if mods == {} do return {0, sign * SCROLL_LINE}, true

		if mods == {.Cmd} && ui.host.platform == .Mac {
			return {0, sign * SCROLL_FAR}, true
		}
	case .Left, .Right:
		if horizontal && mods == {} {
			sign: f32 = 1
			if key_mirrored(ui, event.key) == .Left do sign = -1
			return {sign * SCROLL_LINE, 0}, true
		}
	case .Page_Up, .Page_Down:
		if mods == {} || mods == {.Shift} {
			sign: f32 = 1
			if event.key == .Page_Up do sign = -1
			return {0, sign * page}, true
		}
	case .Space:
		if mods == {} do return {0, page}, true
		if mods == {.Shift} do return {0, -page}, true
	case .Home, .End:
		if mods == {} || (mods == {primary} && ui.host.platform != .Mac) {
			sign: f32 = 1
			if event.key == .Home do sign = -1
			return {0, sign * SCROLL_FAR}, true
		}
	}
	return {}, false
}

@(private)
node_in_subtree_open :: proc(ui: ^UI, id: Id, root: i32) -> bool {
	for node_idx in root ..< i32(len(ui.nodes)) {
		if ui.nodes[node_idx].id == id do return true
	}
	return false
}

@(private)
scroll_end :: proc(
	ui: ^UI,
	box: Box,
	horizontal: bool,
	keys: Scroll_Keys,
	smooth: Maybe(f32),
	contain: bool,
	follow: bool,
	bars: Scroll_Bars,
	gutter: Maybe(Scrollbar_Gutter),
	loc: runtime.Source_Code_Location,
) {
	scroll_finish(ui)
}

// - contain: wheel scrolling that hits an end doesn't carry on to the outer scroll areas.
// - follow: if the view is at the end, it stays there as content grows.
// - bars: when this area shows its scroll bars.
// - gutter: overrides Scrollbar_Style.gutter.
@(require_results, deferred_in = scroll_end)
scroll :: proc(
	ui: ^UI,
	box: Box,
	horizontal := false,
	keys := Scroll_Keys.Click,
	smooth: Maybe(f32) = nil,
	contain := false,
	follow := false,
	bars := Scroll_Bars.Auto,
	gutter: Maybe(Scrollbar_Gutter) = nil,
	loc := #caller_location,
) -> bool {
	id := make_id(ui, loc, box.key)
	scroll_begin(ui, id, box, horizontal, keys, smooth, contain, follow, bars, gutter)
	return true
}

NEAR_END_TAG :: 0x9ea2

@(private)
Near_End_State :: struct {
	fired:   bool,
	content: f32,
}

// True once when the scroll area `id` comes within `margin` (default: one view) of its end, and
// again after its content grows, so the app can load more.
scroll_near_end :: proc(ui: ^UI, id: Id, margin: f32 = 0) -> bool {
	area := scroll_state(ui, id)
	if area == nil || area.content.y <= 0 do return false

	near_state, _ := get_state(ui, sub_id(id, NEAR_END_TAG), Near_End_State)
	reach := area.view.y
	if margin > 0 do reach = margin
	near := area.content.y - area.view.y - area.offset.y <= reach
	if near_state.fired && (!near || area.content.y > near_state.content + 0.5) {
		near_state.fired = false
	}
	if near && !near_state.fired {
		near_state.fired = true
		near_state.content = area.content.y
		return true
	}
	return false
}

WHEEL_LATCH_IDLE :: 0.3

// One wheel gesture goes to the container that took its first event and keeps to the axis it
// first went; the latch lapses after WHEEL_LATCH_IDLE without wheel events.
@(private)
pick_wheel_target :: proc(ui: ^UI) {
	had_wheel := ui.pointer.wheel != {}
	defer wheel_before_build(ui, had_wheel)
	ui.wheel_target = 0
	ui.swiped = 0
	// A click ends the gesture: the next wheel goes to what is under the pointer.
	if ui.pointer.pressed != {} do ui.wheel_latch = 0
	if ui.wheel_passed != {} {
		ui.pointer.wheel += ui.wheel_passed
		ui.pointer.wheel_precise = ui.wheel_passed_precise
		ui.wheel_target = wheel_target_under(ui, ui.pointer.wheel, ui.wheel_passed_by)
		ui.wheel_latch = ui.wheel_target
		ui.wheel_latch_until = ui.time + WHEEL_LATCH_IDLE
		ui.wheel_passed = {}
		return
	}

	wheel := ui.pointer.wheel
	if wheel == {} do return

	_, latch_alive := prev_get(ui, ui.wheel_latch)
	fresh := ui.wheel_latch == 0 || !latch_alive || ui.time >= ui.wheel_latch_until
	if fresh {
		ui.wheel_axis = -1
		// A region pans in both axes; only scroll areas keep a gesture to its first axis.
		under, known := prev_get(ui, wheel_target_under(ui, wheel))
		if known && .Region in under.flags {
		} else if abs(wheel.x) > 2 * abs(wheel.y) {
			ui.wheel_axis = 0
		} else if abs(wheel.y) > 2 * abs(wheel.x) {
			ui.wheel_axis = 1
		}
	}
	invariant(
		ui.wheel_axis >= -1 && ui.wheel_axis <= 1,
		"dui: wheel axis is outside its range",
	)
	if ui.wheel_axis >= 0 {
		ui.pointer.wheel[1 - ui.wheel_axis] = 0
		wheel = ui.pointer.wheel
	}
	gesture_on := ui.time < ui.wheel_latch_until
	ui.wheel_latch_until = ui.time + WHEEL_LATCH_IDLE
	if !gesture_on {
		ui.swipe_travel = 0
		ui.swipe_done = false
	}
	if fresh {
		ui.wheel_target = wheel_target_under(ui, wheel)
		ui.wheel_latch = ui.wheel_target
	} else {
		ui.wheel_target = ui.wheel_latch
	}
	swipe_track(ui, wheel)
}

SWIPE_NAV_DISTANCE :: 120

// Back or forward this frame: -1 back, 1 forward, 0 none. It comes from a two-finger sideways swipe
// no content took (macOS "Swipe between pages"), the mouse's back and forward buttons, and
// Alt+Left / Alt+Right on Windows and Linux; the keys are taken only when the app asks.
navigated :: proc(ui: ^UI) -> int {
	if ui.swiped != 0 do return ui.swiped
	if ui.pointer.pressed[.Back] do return -1
	if ui.pointer.pressed[.Forward] do return 1

	if ui.host.platform != .Mac {
		if key_pressed(ui, .Left, {.Alt}) do return -1
		if key_pressed(ui, .Right, {.Alt}) do return 1
	}
	return 0
}

@(private)
swipe_track :: proc(ui: ^UI, wheel: Vec2) {
	if ui.host.platform != .Mac || ui.wheel_axis != 0 || ui.swipe_done {
		return
	}

	target := ui.wheel_target
	if previous, ok := prev_get(ui, target); ok {
		taken := .Region in previous.flags
		scroll_state := scroll_state(ui, target)
		if .Scroll_X in previous.flags && scroll_state != nil {
			max_scroll := max_offset(scroll_state)
			offset := scroll_state.offset.x + scroll_state.pending.x
			wheel_x := wheel.x
			if ui.rtl do wheel_x = -wheel.x
			taken ||= (wheel_x > 0 && offset > 0) || (wheel_x < 0 && offset < max_scroll.x)
		}
		if taken {
			ui.swipe_done = true
			return
		}
	}

	ui.swipe_travel += wheel.x
	if abs(ui.swipe_travel) >= SWIPE_NAV_DISTANCE {
		ui.swiped = -1
		if ui.swipe_travel < 0 do ui.swiped = 1
		ui.swipe_done = true
		ui.dirty = true
	}
}

@(private)
wheel_target_under :: proc(ui: ^UI, wheel: Vec2, outside: Id = 0) -> Id {
	first: Id
	skipping := outside != 0
	for id in hit_chain(ui) {
		if skipping {
			skipping = id != outside
			continue
		}
		previous := prev_get(ui, id)
		if .Region in previous.flags do return id
		if .Text_Input in previous.flags {
			// A text area with more text than it shows scrolls as an area does.
			edit_state := peek_state(ui, sub_id(id, EDIT_STATE_TAG), Edit_State)
			if edit_state == nil || edit_state.scroll_max <= 0.5 do continue

			if first == 0 do first = id

			can_scroll_up := wheel.y > 0 && edit_state.scroll.y > 0
			can_scroll_down := wheel.y < 0 && edit_state.scroll.y < edit_state.scroll_max
			if can_scroll_up || can_scroll_down do return id
			continue
		}
		if .Scroll_Y not_in previous.flags do continue

		scroll_state := scroll_state(ui, id)
		if scroll_state == nil do continue

		if first == 0 do first = id

		max_scroll := max_offset(scroll_state)
		offset := scroll_state.offset + scroll_state.pending

		can_scroll_y := (wheel.y > 0 && offset.y > 0) || (wheel.y < 0 && offset.y < max_scroll.y)
		if can_scroll_y do return id

		wheel_x := wheel.x
		if ui.rtl do wheel_x = -wheel.x
		can_scroll_x := (wheel_x > 0 && offset.x > 0) || (wheel_x < 0 && offset.x < max_scroll.x)
		if .Scroll_X in previous.flags && can_scroll_x do return id
		if scroll_state.contain do return id
	}
	return first
}

// Scrolls every scroll area around id so it shows, at once as anchor links and find-in-page do: to
// the middle when it is far, by the least when it is near.
scroll_into_view :: proc(ui: ^UI, id: Id) {
	ui.reveal = id
	ui.reveal_centre = true
	ui.dirty = true
}

// How far sticky children held at the top of scroller cover it, so a reveal clears them.
@(private)
stuck_height :: proc(ui: ^UI, scroller: i32, target: i32) -> f32 {
	top := ui.nodes[scroller].y
	covered: f32
	for node_idx := scroller + 1; node_idx <= ui.nodes[scroller].end; node_idx += 1 {
		node := &ui.nodes[node_idx]
		if node.position != .Sticky do continue
		if target >= node_idx && target <= node.end do continue

		if abs(node.y - top) <= 1 {
			covered = max(covered, node.h)
		}
	}
	return covered
}

// Scrolls one axis to target for a reveal at once, as AppKit and browsers do for focus and anchors.
@(private)
reveal_jump :: proc(ui: ^UI, scroll_state: ^Scroll_State, axis: int, target: f32) {
	scroll_state.offset[axis] = target
	scroll_state.pending[axis] = 0
	scroll_state.last_active = ui.time
	ui.dirty = true
}

@(private)
Scroll_Laid :: struct {
	frame:       u64,
	moved:       f32,
	anchor:      Id,
	anchor_y:    f32,
	remeasuring: bool,
}

// Scroll anchoring: when content above the view changes size, the first row in view keeps its
// place on screen. Nothing is anchored at offset 0.
@(private)
scroll_anchor :: proc(ui: ^UI, node: ^Node, scroll_state: ^Scroll_State) {
	if scroll_state.anchor != 0 && scroll_state.offset.y > 0 {
		for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
			child := &ui.nodes[child_idx]
			if child.id != scroll_state.anchor do continue

			scroll_y := ui.node_extras[node.extra_idx].scroll.y if node.extra_idx >= 0 else 0
			delta := child.y - node.y + scroll_y - scroll_state.anchor_y
			if abs(delta) >= 0.5 {
				scroll_state.offset.y = clamp(
					scroll_state.offset.y + delta,
					0,
					max_offset(scroll_state).y,
				)
				ui.dirty = true
			}
			break
		}
	}

	scroll_state.anchor = 0
	if scroll_state.offset.y <= 0 do return

	for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
		child := &ui.nodes[child_idx]
		if !in_flow(child) || child.id == 0 || child.position == .Sticky {
			continue
		}

		scroll_y := ui.node_extras[node.extra_idx].scroll.y if node.extra_idx >= 0 else 0
		content_y := child.y - node.y + scroll_y
		if content_y + child.h > scroll_state.offset.y {
			scroll_state.anchor = child.id
			scroll_state.anchor_y = content_y
			return
		}
	}
}

// The part of a scroller's view not covered by absolutely placed content drawn over it,
// such as a sticky header or footer, so a revealed element lands clear of it.
@(private)
unobscured :: proc(ui: ^UI, scroller_idx: i32) -> (top, bottom: f32) {
	scroller := &ui.nodes[scroller_idx]
	border := node_border(ui, scroller)
	top = scroller.y + border.top
	bottom = scroller.y + scroller.h - border.bottom
	if scroller.parent < 0 do return top, bottom

	view := node_rect(scroller)
	last := ui.nodes[scroller.parent].end
	for node_idx := scroller.end + 1; node_idx <= last; node_idx += 1 {
		node := &ui.nodes[node_idx]
		if .Layer in node.flags {
			node_idx = node.end
			continue
		}
		if node.position != .Absolute do continue

		over := rect_intersect(node_rect(node), view)
		if over.w <= 0 || over.h <= 0 || over.h >= view.h / 2 {
			continue
		}

		if over.y + over.h / 2 > view.y + view.h / 2 {
			bottom = min(bottom, over.y)
		} else {
			top = max(top, over.y + over.h)
		}
		node_idx = node.end
	}
	return top, bottom
}

// Whether the bars, built from the sizes and place before this layout, would now come out
// otherwise by what can be seen.
@(private)
bars_stale :: proc(ui: ^UI, node: ^Node, old, new: ^Scroll_State) -> bool {
	overflows := new.content.y > new.view.y + 1
	if new.gutter == .Auto && new.takes_space != overflows do return true

	first_axis := 1
	if .Scroll_X in node.flags do first_axis = 0
	for axis in first_axis ..= 1 {
		had := old.content[axis] > old.view[axis] + 1
		has := new.content[axis] > new.view[axis] + 1
		if had != has do return true
		if !has do continue

		// The bars were built along the pixel edges the area had last, as when one around it scrolls.
		if snap_point(ui, old.laid_at) != snap_point(ui, new.laid_at) do return true
		if snap_point(ui, old.laid_at + old.view) != snap_point(ui, new.laid_at + new.view) do return true

		// By the pixels it covers.
		origin := ([2]f32{node.x, node.y})[axis]
		old_start, old_end := bar_thumb(ui, old, axis)
		new_start, new_end := bar_thumb(ui, new, axis)
		if math.round(origin + old_start) != math.round(origin + new_start) do return true
		if math.round(origin + old_end) != math.round(origin + new_end) do return true
	}
	return false
}

@(private)
bar_thumb :: proc(ui: ^UI, scroll_state: ^Scroll_State, axis: int) -> (start, end: f32) {
	view := Rect{0, 0, scroll_state.view.x, scroll_state.view.y}
	geometry := scrollbar_geometry(&ui.styles.scrollbar, view, scroll_state, axis)
	max_scroll := max_offset(scroll_state)[axis]
	start = ([2]f32{geometry.track.x, geometry.track.y})[axis]
	if max_scroll > 0 do start += geometry.span * scroll_state.offset[axis] / max_scroll
	return start, start + geometry.thumb_h
}

@(private)
after_layout :: proc(ui: ^UI) {
	zone(.After_Layout)

	stale_scrollers := cull_stale_scrollers(ui)
	when DUI_ASSERTS {
		listed := 0
		for &node, node_idx in ui.nodes {
			if .Scroll_Y not_in node.flags do continue

			same := listed < len(ui.scroll_nodes) && ui.scroll_nodes[listed] == i32(node_idx)
			invariant(same, "dui: a scroll area is missing from the frame's list")
			listed += 1
		}
		invariant(listed == len(ui.scroll_nodes), "dui: the frame's scroll areas are not all built")
	}
	for node_idx in ui.scroll_nodes {
		node := &ui.nodes[node_idx]
		scroll_state := scroll_state(ui, node.id)
		if scroll_state == nil do continue

		// Its size and place wait for the build that sizes the culled items again: clamped to a
		// guessed height, the offset would stay where the guess put it.
		if node_idx in stale_scrollers do continue

		if .Rows in node.flags {
			rows_after_layout(ui, node, scroll_state)
			continue
		}

		laid := &scroll_state.laid
		retry_clamp := laid.remeasuring && laid.moved < 0 && scroll_state.offset.y == max_offset(scroll_state).y
		if (ui.widths_stale || retry_clamp) && laid.frame + 1 == ui.frame {
			scroll_state.offset.y = max(scroll_state.offset.y - laid.moved, 0)
			scroll_state.anchor = laid.anchor
			scroll_state.anchor_y = laid.anchor_y
		}
		laid^ = {
			frame    = ui.frame,
			anchor   = scroll_state.anchor,
			anchor_y = scroll_state.anchor_y,
		}
		offset_before := scroll_state.offset.y

		old_max := max_offset(scroll_state).y
		old := scroll_state^
		at_end :=
			scroll_state.content.y > 0 &&
			scroll_state.offset.y + scroll_state.pending.y >= old_max - 1
		ex := node_extra(ui, node)
		if ex != nil {
			scroll_state.content = {ex.content_w, ex.content_h}
		} else {
			scroll_state.content = {}
		}
		resized := old.content - scroll_state.content
		if abs(resized.x) > 0.5 || abs(resized.y) > 0.5 do ui.remeasure.changed = true
		scroll_state.view = {node.w, node.h}
		scroll_state.laid_at = {node.x, node.y}
		scroll_anchor(ui, node, scroll_state)

		if bars_stale(ui, node, &old, scroll_state) do ui.dirty = true

		max_scroll := max_offset(scroll_state)
		if ui.saved.on {
			saved_scroll_apply(ui, sub_id(node.id, SCROLL_TAG), scroll_state, max_scroll)
		}
		if scroll_state.follow && at_end && max_scroll.y > old_max {
			scroll_state.offset.y = max_scroll.y
			scroll_state.pending.y = 0
			scroll_state.last_active = ui.time
			ui.dirty = true
		}
		// A vertical-only area never shifts sideways, even when scroll_to or a saved place asks.
		if .Scroll_X not_in node.flags do max_scroll.x = 0
		clamped := Vec2 {
			clamp(scroll_state.offset.x, 0, max_scroll.x),
			clamp(scroll_state.offset.y, 0, max_scroll.y),
		}
		if clamped != scroll_state.offset {
			scroll_state.offset = clamped
			ui.dirty = true
		}
		clamp_pending(scroll_state)
		if .Scroll_X not_in node.flags do scroll_state.pending.x = 0
		invariant(!math.is_nan(f64(scroll_state.offset.y)), "dui: scroll offset is not a number")
		invariant(!math.is_nan(f64(scroll_state.offset.x)), "dui: scroll offset is not a number")
		invariant(
			scroll_state.content.x >= 0 && scroll_state.content.y >= 0,
			"dui: scroll content size is negative",
		)
		if .Scroll_X not_in node.flags {
			invariant(scroll_state.offset.x == 0, "dui: vertical-only scroll area has a horizontal offset")
		}
		laid.moved = scroll_state.offset.y - offset_before
	}

	target := ui.reveal
	if target == 0 && ui.focus_by_key {
		target = ui.focus
	}
	if target == 0 {
		invariant(!ui.focus_by_key, "dui: keyboard focus flag outlived the focus it reveals")
		return
	}

	centre := ui.reveal_centre && ui.reveal == target
	ui.reveal = 0
	ui.reveal_centre = false
	ui.focus_by_key = false

	target_idx := find_node(ui, target)
	// A culled row that heads a run stands for the whole run: its rect is not the row's.
	if target_idx >= 0 && .Culled in ui.nodes[target_idx].flags && !ui.no_cull {
		ui.reveal = target
		ui.reveal_centre = centre
		ui.dirty = true
		return
	}
	if target_idx < 0 {
		// A culled target: build everything next frame and try again.
		if centre && !ui.no_cull {
			ui.reveal = target
			ui.reveal_centre = true
			ui.dirty = true
			return
		}
		// Inside a memoized part, which has nodes only when built: the next build builds it.
		for entry in ui.focus_order {
			if entry.id != target do continue

			ui.reveal = target
			ui.dirty = true
			break
		}
		return
	}

	node := &ui.nodes[target_idx]
	rect := node_rect(node)
	// reveal where moving rows will settle, not where their animation is now
	for moving_idx := target_idx; moving_idx >= 0; moving_idx = ui.nodes[moving_idx].parent {
		moving := &ui.nodes[moving_idx]
		if .Scroll_Y in moving.flags || .Scroll_X in moving.flags {
			break
		}

		if motion := peek_state(ui, sub_id(moving.id, POSITION_TAG), Layout_Motion);
		   motion != nil {
			rect.x += motion.to[0] - motion.shown[0]
			rect.y += motion.to[1] - motion.shown[1]
		}
	}

	from_layer := .Layer in node.flags
	parent_idx := node.parent
	for parent_idx >= 0 {
		// A layer goes where its anchor is: scrolling what it was declared in only moves it along.
		if from_layer do break

		parent := &ui.nodes[parent_idx]
		from_layer = .Layer in parent.flags
		if .Scroll_X in parent.flags {
			scroll_state := scroll_state(ui, parent.id)
			if scroll_state != nil {
				border := node_border(ui, parent)
				left := parent.x + border.left
				right := parent.x + parent.w - border.right
				x := rect.x
				if ui.rtl do x = left + right - rect.x - rect.w

				delta: f32
				if x < left {
					delta = x - left
				} else if x + rect.w > right {
					delta = x + rect.w - right
				}
				if rect.w > right - left {
					delta = x - left
				}

				if delta != 0 {
					max_scroll := max_offset(scroll_state)
					new_offset := clamp(scroll_state.offset.x + delta, 0, max_scroll.x)
					if new_offset != scroll_state.offset.x + scroll_state.pending.x {
						reveal_jump(ui, scroll_state, 0, new_offset)
						shift := delta
						if ui.rtl {
							shift = -delta
						}
						rect.x -= shift
					}
				}
			}
		}
		if .Scroll_Y in parent.flags {
			scroll_state := scroll_state(ui, parent.id)
			if scroll_state != nil {
				top, bottom := unobscured(ui, parent_idx)
				top = max(top, parent.y + stuck_height(ui, parent_idx, target_idx))

				delta: f32
				if rect.y < top {
					delta = rect.y - top
				} else if rect.y + rect.h > bottom {
					delta = rect.y + rect.h - bottom
				}
				if rect.h > bottom - top {
					delta = rect.y - top
				}
				// Far targets come to the middle; near ones scroll the least.
				far := rect.y + rect.h < top - parent.h || rect.y > bottom + parent.h
				if centre && far && rect.h < bottom - top {
					delta = rect.y + rect.h / 2 - (top + bottom) / 2
				}

				if delta != 0 {
					max_scroll := max_offset(scroll_state)
					new_offset := clamp(scroll_state.offset.y + delta, 0, max_scroll.y)
					// A rows list moves by delta exactly, where the f32 offset can't.
					rows := .Rows in parent.flags
					if new_offset != scroll_state.offset.y + scroll_state.pending.y || rows {
						reveal_jump(ui, scroll_state, 1, new_offset)
						scroll_state.moved += delta
						rect.y -= delta
					}
				}
			}
		}
		parent_idx = parent.parent
	}
}
