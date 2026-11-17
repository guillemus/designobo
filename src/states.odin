package designobo

import ar "arena"
import "core:mem/virtual"
import "core:strings"
import r "render"

// A frame's states, as the web app's controls panel shows them: names like variant=destructive
// are values of an axis, plain names (hover, loading) values of the axis "state", each axis with
// default first (internal/design/axes.go). Picking one draws the frame in that state on the
// canvas; its layers are then for looking, edits go to the default.

Axis :: struct {
	name:   string,
	values: [dynamic]string,
}

state_axis :: proc(name: string) -> (axis, value: string) {
	if i := strings.index_byte(name, '='); i >= 0 do return name[:i], name[i + 1:]
	return "state", name
}

state_axes :: proc(names: []string) -> [dynamic]Axis {
	axes := make([dynamic]Axis, frame_alloc())
	outer: for name in names {
		axis, value := state_axis(name)
		for &a in axes {
			if a.name == axis {
				append(&a.values, value)
				continue outer
			}
		}
		vals := make([dynamic]string, frame_alloc())
		append(&vals, "default", value)
		append(&axes, Axis{axis, vals})
	}

	return axes
}

// showBadge and show-badge read "Show badge", as design_controls.ts humanizes them.
humanize :: proc(name: string) -> string {
	b := strings.builder_make(frame_alloc())
	prev: u8

	for i in 0 ..< len(name) {
		ch := name[i]
		if ch == '-' || ch == '_' {
			strings.write_byte(&b, ' ')
		} else if ch >= 'A' && ch <= 'Z' && ((prev >= 'a' && prev <= 'z') || (prev >= '0' && prev <= '9')) {
			strings.write_byte(&b, ' ')
			strings.write_byte(&b, ch + 32)
		} else {
			strings.write_byte(&b, ch >= 'A' && ch <= 'Z' ? ch + 32 : ch)
		}
		prev = ch
	}

	s := strings.trim_space(strings.to_string(b))
	if s == "" do return s
	first := s[0]
	if first >= 'a' && first <= 'z' do first -= 32
	return tprintf("%c%s", rune(first), s[1:])
}

// Draws frame fid in state name, "" for its default.
show_state :: proc(fid: i64, name: string) {
	i := frame_index(fid)
	if i < 0 do return
	forget_shown(fid)
	if name != "" do app.shown[fid] = strings.clone(name, virtual.arena_allocator(&app.shown_arena))
	draw_frame(app.frames[i])
	prune_selection()
}

forget_shown :: proc(fid: i64) {
	delete_key(&app.shown, fid)
}

clear_shown :: proc() {
	clear(&app.shown)
	ar.reset(&app.shown_arena)
}

// A layer of a frame drawn in a state has its id suffixed @state: selecting it selects the frame.
selectable :: proc(id: string) -> string {
	if strings.index_byte(id, '@') < 0 do return id
	fid := frame_of_node(id)
	return fid != 0 ? frame_key(fid) : id
}

// The selected frame's controls, as the web app's design canvas shows them
// (design_canvas.templ designControlsSheet): for the frame of whatever is selected in it, hung
// from its bottom-right corner, below it, else above, else over the canvas's bottom; hidden when
// the frame is off screen, zoomed far out, or while comments are open. Hiding them is the
// viewer's choice, kept across frames and launches.
states_panel :: proc() {
	if len(app.selection) == 0 || app.comments_open || r.st.cam.zoom < 0.3 do return

	fid := frame_of_node(app.selection[0])
	names, has := app.states[fid]
	if !has do return
	wb, ok := r.node_world_rect(frame_key(fid))
	if !ok do return

	z := r.st.cam.zoom
	fr := Rect{f32((wb[0] - r.st.cam.x) * z), f32((wb[1] - r.st.cam.y) * z), f32(wb[2] * z), f32(wb[3] * z)}
	c := canvas_rect()
	if fr.x + fr.w <= c.x || fr.y + fr.h <= c.y || fr.x >= c.x + c.w || fr.y >= c.y + c.h do return
	right := clamp(fr.x + fr.w, c.x + 272, c.x + c.w - 16)

	if panels.controls_hidden {
		b := Rect{right - 32, min(fr.y + fr.h + 32, c.y + c.h - 48), 32, 32}
		shadow(b, 8, {0, 8}, 20, rgb(0x000000, 70))
		rrect(b, 8, RAISED)
		stroke(b, 8, 1, LINE)
		block(b)
		if icon_button(id_of("controls-show"), {b.x + 2, b.y + 2, 28, 28}, .Sliders, "Show controls", style = .Raised, press = true) do set_controls_hidden(false)
		return
	}

	axes := state_axes(names[:])
	shown := app.shown[fid]
	shown_axis, shown_value := state_axis(shown)
	W :: f32(256)
	PAD :: f32(12)

	// The label column fits the longest label, up to 40% of the width.
	label_w: f32 = 0
	for a in axes do label_w = max(label_w, measure(humanize(a.name), SMALL))
	label_w = min(label_w, (W - 2 * PAD) * 0.4)
	fx := PAD + label_w + 8
	field_w := W - PAD - fx

	// Lay the rows out first to know the height: chips wrap, long axes are a select.
	Chip :: struct {
		axis, value: string,
		r:           Rect,
	}

	chips := make([dynamic]Chip, frame_alloc())
	rows := make([dynamic]f32, frame_alloc())
	selects := make([dynamic]bool, frame_alloc())
	y: f32 = 33 + 4

	for a in axes {
		append(&rows, y)
		total := 0
		for v in a.values do total += len(v) + 3
		chipped := len(a.values) <= 8 && total <= 90
		append(&selects, !chipped)
		y += 4
		if chipped {
			x: f32 = 0
			for v in a.values {
				w := min(measure(humanize(v), SMALL) + 13, field_w)
				if x > 0 && x + w > field_w {
					x = 0
					y += 28
				}
				append(&chips, Chip{a.name, v, {x, y, w, 24}})
				x += w + 4
			}
		}
		y += 24 + 4
	}

	h := y + 4
	top := fr.y + fr.h + 32
	below := c.y + c.h - 8 - top
	above := fr.y - 12 - 64 - c.y
	p := Rect{right - W, top, W, h}

	if below < min(h, 448) {
		if above >= min(h, 448) do p.y = fr.y - 12 - h
		else do p.y = c.y + c.h - 8 - h
	}

	shadow(p, 8, {0, 12}, 32, rgb(0x000000, 77))
	rrect(p, 8, RAISED)
	stroke(p, 8, 1, LINE)
	block(p)

	name := app.frames[frame_index(fid)].name
	changed := shown != ""
	reset_w: f32 = changed ? measure("Reset", SMALL) + 16 : 0
	mid_text(p.x + PAD, p.y + 16, fit(name, SMALL, W - PAD - 34 - reset_w, .Semibold), SMALL, TEXT, .Semibold)

	if changed {
		rb := Rect{p.x + W - 30 - reset_w, p.y + 4, reset_w, 24}
		rid := id_of("controls-reset")
		if pressed(rid, rb, "button", "Reset") do morph_state(fid, "")

		if is_hot(rid) {
			rrect(rb, 6, rgb(0xffffff, 12))
			set_cursor(.Pointer)
		}

		mid_text(rb.x + 8, rb.y + 12, "Reset", SMALL, TEXT2)
	}

	if icon_button(id_of("controls-hide"), {p.x + W - 28, p.y + 4, 24, 24}, .Close, "Hide controls", style = .Raised, press = true) do set_controls_hidden(true)
	hline(p.x + 1, p.x + W - 1, p.y + 32, LINE)

	for a, i in axes {
		ry := p.y + rows[i] + 4
		mid_text(p.x + PAD, ry + 12, fit(humanize(a.name), SMALL, label_w), SMALL, MUTED)
		if !selects[i] do continue

		// Too many values for chips: a select, picked from a menu.
		value := a.name == shown_axis ? shown_value : "default"
		b := Rect{p.x + fx, ry, field_w, 24}
		mid := id_of(tprintf("controls-select %s", a.name))
		if pressed(mid, b, "select", humanize(a.name)) do toggle_menu(mid, {b.x, b.y + b.h + 4})
		rrect(b, 6, is_hot(mid) ? rgb(0xffffff, 12) : rgb(0xffffff, 0))
		stroke(b, 6, 1, LINE)
		mid_text(b.x + 8, b.y + 12, fit(humanize(value), SMALL, b.w - 30), SMALL, TEXT)
		icon_in(.Chevron_Down, {b.x + b.w - 22, b.y, 14, b.h}, MUTED, 14)

		items := make([dynamic]Menu_Item, frame_alloc())
		for v in a.values do append(&items, Menu_Item{label = humanize(v), checked = v == value})
		if k := menu(mid, items[:], max(field_w, 160)); k >= 0 do pick_state(fid, a.name, a.values[k])
	}

	for ch in chips {
		b := Rect{p.x + fx + ch.r.x, p.y + ch.r.y, ch.r.w, ch.r.h}
		on :=
			ch.axis == shown_axis && ch.value == shown_value ||
			ch.value == "default" && (shown == "" || ch.axis != shown_axis)

		bid := id_of(tprintf("state-chip %s=%s", ch.axis, ch.value))
		if pressed(bid, b, "state", ch.value == "default" ? tprintf("%s default", ch.axis) : ch.value) && !on {
			pick_state(fid, ch.axis, ch.value)
		}

		hot := is_hot(bid)
		if on || hot do rrect(b, 6, rgb(0xffffff, 12))
		stroke(b, 6, 1, on ? LINE_STRONG : LINE)
		if hot do set_cursor(.Pointer)

		label := fit(humanize(ch.value), SMALL, b.w - 12)
		mid_text(b.x + (b.w - measure(label, SMALL)) / 2, b.y + 12, label, SMALL, on || hot ? TEXT : TEXT2)
	}
}

@(private = "file")
pick_state :: proc(fid: i64, axis, value: string) {
	if value == "default" do morph_state(fid, "")
	else do morph_state(fid, axis == "state" ? value : tprintf("%s=%s", axis, value))
}

MORPH_MS :: 420

morph_ghosts: map[i64]f64

morph_state :: proc(fid: i64, name: string) {
	i := frame_index(fid)
	if i < 0 do return
	if app.shown[fid] == name do return

	key := frame_key(fid)
	ghost := tprintf("%s@morph", key)
	pose := r.morph_pose(key)
	draw_frame(app.frames[i], ghost, ghost = true)
	r.hide_frame(ghost, true)
	show_state(fid, name)

	if r.morph_start(ghost, key, MORPH_MS, pose) {
		morph_ghosts[fid] = now() + MORPH_MS / 1000.0
	} else {
		drop_ghost(fid)
	}
}

drop_ghost :: proc(fid: i64) {
	ghost := tprintf("%s@morph", frame_key(fid))
	r.remove_frames(ghost)
	r.hide_frame(ghost, false)
	delete_key(&morph_ghosts, fid)
}

drop_finished_ghosts :: proc() {
	for fid, end in morph_ghosts {
		if now() < end do continue
		drop_ghost(fid)
		return
	}
	for _, end in morph_ghosts do wake_in(max(end - now(), 0) + 0.01)
}

set_controls_hidden :: proc(hidden: bool) {
	panels.controls_hidden = hidden
	pref_set("controls_hidden", hidden ? "1" : "")
}
