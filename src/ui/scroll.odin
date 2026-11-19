package ui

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

scrolls: map[u64]Scroll

scroll_state :: proc(id: u64) -> ^Scroll {
	s, ok := &scrolls[id]
	if !ok {
		scrolls[id] = {}
		s = &scrolls[id]
	}
	s.seen = true
	return s
}

scroll_y :: proc(id: u64) -> f32 {
	s, ok := scrolls[id]
	return ok ? s.y : 0
}

scroll_view :: proc(id: u64) -> Rect {
	s, ok := scrolls[id]
	return ok ? s.view : {}
}

scroll_to :: proc(id: u64, y0, y1: f32) {
	s := scroll_state(id)
	if y0 < s.to do s.to = y0
	else if y1 > s.to + s.view.h do s.to = y1 - s.view.h
}

scroll_reset :: proc(id: u64) {
	s := scroll_state(id)
	s.y, s.to = 0, 0
}

@(private)
bar_id :: #force_inline proc(id: u64) -> u64 {
	return mix(id, 0x5c011) | 1
}

@(private)
scroll_bar :: proc(s: ^Scroll) -> (track, thumb: Rect) {
	a := s.view
	track = {a.x + a.w - 9, a.y + 3, 6, a.h - 6}
	if s.content <= a.h do return track, {}
	th := max(track.h * a.h / s.content, 32)
	thumb = {track.x, track.y + (track.h - th) * s.y / (s.content - a.h), 6, th}
	return
}

@(private)
scroll_begin :: proc() {
	for id, &s in scrolls {
		if !s.seen {
			s.hover = false
			continue
		}
		s.seen = false
		top := max(s.content - s.view.h, 0)
		track, thumb := scroll_bar(&s)
		hit := Rect{track.x - 4, track.y, track.w + 7, track.h}
		s.hover = top > 0 && in_chain(id) && contains(hit, plat.mouse)

		if s.hover && plat.pressed && active == 0 {
			active = bar_id(id)
			s.grab = contains(thumb, plat.mouse) ? plat.mouse.y - thumb.y : thumb.h / 2
		}

		if active == bar_id(id) && plat.down && top > 0 {
			f := clamp((plat.mouse.y - s.grab - track.y) / max(track.h - thumb.h, 1), 0, 1)
			s.y, s.to = f * top, f * top
			s.moved = t
		}

		if id == hot_scroll && plat.wheel.y != 0 && .Cmd not_in plat.wheel_mods && top > 0 {
			if plat.wheel_step {
				s.to -= plat.wheel.y * WHEEL_NOTCH
			} else {
				s.y -= plat.wheel.y
				s.to -= plat.wheel.y
			}
			plat.wheel = {}
			plat.wheel_px = {}
			s.moved = t
		}

		s.y = clamp(s.y, 0, top)
		s.to = clamp(s.to, 0, top)
		if s.y != s.to {
			s.y += (s.to - s.y) * f32(1 - math.exp(-34 * dt))
			if abs(s.to - s.y) < 0.25 do s.y = s.to
			busy = true
		}
	}
}

@(private)
scroll_bar_draw :: proc(id: u64, a: Rect) {
	s := scroll_state(id)
	if s.content <= a.h + 1 do return
	held := active == bar_id(id)
	inside := in_chain(id)
	since := t - s.moved
	if !(s.hover || held || inside || since < 0.8) do return
	if !(s.hover || held || inside) do wake_in(0.8 - since + 0.01)
	_, thumb := scroll_bar(s)
	paint_rect(thumb, shade(rgb(0xffffff), s.hover || held ? 70 : 32), 3)
}
