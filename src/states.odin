package designobo

import ar "arena"
import "core:mem/virtual"
import "core:strings"
import r "render"
import "theme"
import "ui"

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
		if ui.open(
			{
				float = {to = .Rect, rect = b},
				width = ui.fixed(32),
				height = ui.fixed(32),
				padding = ui.all(2),
				surface = .Popover,
				shadow = theme.SHADOW_LIFT,
			},
		) {
			if ui.icon_button(.Sliders, "Show controls", style = .Raised, press = true, size = 28) do set_controls_hidden(false)
		}
		return
	}

	axes := state_axes(names[:])
	shown := app.shown[fid]
	shown_axis, shown_value := state_axis(shown)
	W :: f32(256)
	PAD :: f32(12)

	// The label column fits the longest label, up to 40% of the width.
	label_w: f32 = 0
	for a in axes do label_w = max(label_w, ui.measure(humanize(a.name), {variant = .Label}))
	label_w = min(label_w, (W - 2 * PAD) * 0.4)

	last, seen := ui.rect_of(ui.id("states-panel"))
	h := seen ? last.h : 160
	top := fr.y + fr.h + 32
	below := c.y + c.h - 8 - top
	above := fr.y - 12 - 64 - c.y
	y := top
	if below < min(h, 448) {
		if above >= min(h, 448) do y = fr.y - 12 - h
		else do y = c.y + c.h - 8 - h
	}

	if ui.open(
		{
			name = "states-panel",
			float = {to = .Rect, rect = {right - W, y, W, 0}},
			width = ui.fixed(W),
			surface = .Popover,
		},
	) {
		name := app.frames[frame_index(fid)].name
		changed := shown != ""
		if ui.open(
			{
				dir = .Row,
				width = ui.grow(),
				height = ui.fixed(32),
				padding = {left = PAD, right = 4},
				gap = 4,
				align = .Center,
				line = theme.LINE,
				edges = {.Bottom},
			},
		) {
			ui.label(name, {variant = .Label, weight = .Semibold, width = ui.grow()})
			if changed {
				if ui.open(
					{
						height = ui.fixed(24),
						padding = {x = 8},
						radius = 6,
						justify = .Center,
						role = "button",
						label = "Reset",
					},
				) {
					if ui.pressed() do morph_state(fid, "")
					if ui.is_hot() do ui.fill(ui.shade(theme.WHITE, 12))
					ui.label("Reset", {variant = .Label, tone = .Secondary})
				}
			}
			if ui.icon_button(.Close, "Hide controls", style = .Raised, press = true, size = 24) do set_controls_hidden(true)
		}

		if ui.open({width = ui.grow(), padding = {x = PAD, y = 4}}) {
			for a in axes {
				total := 0
				for v in a.values do total += len(v) + 3
				chipped := len(a.values) <= 8 && total <= 90

				if ui.open({dir = .Row, width = ui.grow(), padding = {y = 4}, gap = 8, align = .Start}) {
					if ui.open({width = ui.fixed(label_w), height = ui.fixed(24), justify = .Center}) {
						ui.label(humanize(a.name), {variant = .Label, tone = .Muted, width = ui.grow()})
					}
					if chipped {
						if ui.open({dir = .Row, wrap = true, width = ui.grow(), gap = 4, line_gap = 4}) {
							for v in a.values do state_chip(fid, a.name, v, shown, shown_axis, shown_value)
						}
					} else {
						state_select(fid, a, a.name == shown_axis ? shown_value : "default")
					}
				}
			}
		}
	}
}

@(private = "file")
state_chip :: proc(fid: i64, axis, value, shown, shown_axis, shown_value: string) {
	on := axis == shown_axis && value == shown_value || value == "default" && (shown == "" || axis != shown_axis)
	if ui.open(
		{
			height = ui.fixed(24),
			padding = {x = 6.5},
			radius = 6,
			justify = .Center,
			align = .Center,
			line = on ? theme.LINE_STRONG : theme.LINE,
			role = "state",
			label = value == "default" ? tprintf("%s default", axis) : value,
		},
	) {
		if ui.pressed() && !on do pick_state(fid, axis, value)
		hot := ui.is_hot()
		if on || hot do ui.fill(ui.shade(theme.WHITE, 12))
		ui.label(humanize(value), {variant = .Label, tone = on || hot ? .Ink : .Secondary})
	}
}

@(private = "file")
state_select :: proc(fid: i64, a: Axis, value: string) {
	menu := tprintf("controls-select %s", a.name)
	if ui.open(
		{
			dir = .Row,
			width = ui.grow(),
			height = ui.fixed(24),
			padding = {left = 8, right = 8},
			gap = 4,
			align = .Center,
			radius = 6,
			line = theme.LINE,
			role = "select",
			label = humanize(a.name),
		},
	) {
		if ui.pressed() do ui.toggle_menu(menu)
		if ui.is_hot() do ui.fill(ui.shade(theme.WHITE, 12))
		ui.label(humanize(value), {variant = .Label, width = ui.grow()})
		ui.icon(.Chevron_Down, theme.MUTED, 14)
	}
	if ui.menu(menu, 160) {
		for v in a.values {
			if ui.item(humanize(v), checked = v == value) do pick_state(fid, a.name, v)
		}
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
