package ui

import "../platform"
import "core:math"

Scroll :: struct {
	y, to:   f32,
	content: f32,
	view:    Rect,
	grab:    f32,
	hover:   bool,
	moved:   f64,
	seen:    bool,
}

WHEEL_NOTCH :: 4

@(private)
SCROLL_BAR_ID_SALT :: 0x5c011

@(private)
SCROLL_BAR_W :: 6

@(private)
SCROLL_BAR_MARGIN :: 3

@(private)
SCROLL_THUMB_MIN_H :: 32

@(private)
SCROLL_EASE_RATE :: 34

@(private)
SCROLL_SNAP_DISTANCE :: 0.25

@(private)
SCROLL_BAR_LINGER :: 0.8

scrolls: map[u64]Scroll

scroll_state :: proc(id: u64) -> ^Scroll {
	scroll, ok := &scrolls[id]
	if !ok {
		scrolls[id] = {}
		scroll = &scrolls[id]
	}

	scroll.seen = true
	return scroll
}

scroll_y :: proc(id: u64) -> f32 {
	scroll, ok := scrolls[id]
	if !ok {
		return 0
	}
	return scroll.y
}

scroll_view :: proc(id: u64) -> Rect {
	scroll, ok := scrolls[id]
	if !ok {
		return {}
	}
	return scroll.view
}

scroll_to :: proc(id: u64, top_y, bottom_y: f32) {
	scroll := scroll_state(id)
	if top_y < scroll.to {
		scroll.to = top_y
	} else if bottom_y > scroll.to + scroll.view.h {
		scroll.to = bottom_y - scroll.view.h
	}
}

scroll_reset :: proc(id: u64) {
	scroll := scroll_state(id)
	scroll.y = 0
	scroll.to = 0
}

@(private)
bar_id :: #force_inline proc(id: u64) -> u64 {
	return hash_mix(id, SCROLL_BAR_ID_SALT) | 1
}

@(private)
scroll_bar :: proc(scroll: ^Scroll) -> (track, thumb: Rect) {
	view := scroll.view
	track = {
		view.x + view.w - (SCROLL_BAR_W + SCROLL_BAR_MARGIN),
		view.y + SCROLL_BAR_MARGIN,
		SCROLL_BAR_W,
		view.h - 2 * SCROLL_BAR_MARGIN,
	}
	if scroll.content <= view.h {
		return track, {}
	}

	thumb_h := max(track.h * view.h / scroll.content, SCROLL_THUMB_MIN_H)
	thumb_y := track.y + (track.h - thumb_h) * scroll.y / (scroll.content - view.h)
	thumb = {track.x, thumb_y, SCROLL_BAR_W, thumb_h}
	return track, thumb
}

@(private)
scroll_begin :: proc() {
	for scroll_id, &scroll in scrolls {
		if !scroll.seen {
			scroll.hover = false
			continue
		}
		scroll.seen = false

		max_scroll := max(scroll.content - scroll.view.h, 0)
		track, thumb := scroll_bar(&scroll)
		bar_hit_area := Rect{track.x - 4, track.y, track.w + 7, track.h}
		scroll.hover = max_scroll > 0 && in_chain(scroll_id) && contains(bar_hit_area, platform.state.mouse)

		scroll_bar_id := bar_id(scroll_id)
		if scroll.hover && platform.state.pressed && active == 0 {
			active = scroll_bar_id

			grab_offset := thumb.h / 2
			if contains(thumb, platform.state.mouse) {
				grab_offset = platform.state.mouse.y - thumb.y
			}
			scroll.grab = grab_offset
		}

		if active == scroll_bar_id && platform.state.down && max_scroll > 0 {
			thumb_travel := max(track.h - thumb.h, 1)
			drag_fraction := clamp((platform.state.mouse.y - scroll.grab - track.y) / thumb_travel, 0, 1)
			scroll.y = drag_fraction * max_scroll
			scroll.to = drag_fraction * max_scroll
			scroll.moved = time
		}

		wheel_moved := platform.state.wheel.y != 0 && .Cmd not_in platform.state.wheel_mods
		if scroll_id == hot_scroll && wheel_moved && max_scroll > 0 {
			if platform.state.wheel_step {
				scroll.to -= platform.state.wheel.y * WHEEL_NOTCH
			} else {
				scroll.y -= platform.state.wheel.y
				scroll.to -= platform.state.wheel.y
			}
			platform.state.wheel = {}
			platform.state.wheel_px = {}
			scroll.moved = time
		}

		scroll.y = clamp(scroll.y, 0, max_scroll)
		scroll.to = clamp(scroll.to, 0, max_scroll)
		if scroll.y != scroll.to {
			ease := f32(1 - math.exp(-SCROLL_EASE_RATE * dt))
			scroll.y += (scroll.to - scroll.y) * ease
			if abs(scroll.to - scroll.y) < SCROLL_SNAP_DISTANCE {
				scroll.y = scroll.to
			}
			busy = true
		}
	}
}

@(private)
scroll_bar_draw :: proc(id: u64, area: Rect) {
	scroll := scroll_state(id)
	if scroll.content <= area.h + 1 {
		return
	}

	bar_held := active == bar_id(id)
	inside := in_chain(id)
	since_moved := time - scroll.moved
	recently_moved := since_moved < SCROLL_BAR_LINGER
	engaged := scroll.hover || bar_held || inside
	if !engaged && !recently_moved {
		return
	}
	if !engaged {
		wake_in(SCROLL_BAR_LINGER - since_moved + 0.01)
	}

	_, thumb := scroll_bar(scroll)
	thumb_alpha: u8 = 32
	if scroll.hover || bar_held {
		thumb_alpha = 70
	}
	paint_rect(thumb, shade(rgb(0xffffff), thumb_alpha), 3)
}
