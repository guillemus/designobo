package designobo

import ar "arena"
import "base:runtime"
import "core:math"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import r "render"
import "ui"
import sdl "vendor:sdl3"

// The infinite canvas: the gestures of Figma on the renderer's editing geometry. Screen points
// here are the renderer's CSS px, as the canvas covers the whole window under the panels.

Gesture_Kind :: enum u8 {
	None,
	Pan,
	Press, // on a layer, not yet moved far enough to drag it
	Frames, // moving whole frames
	Nodes, // dragging layers through the renderer's drop preview
	Resize,
	Marquee,
	Draw, // drawing a new frame or rectangle
	Text_Select,
}

Gesture :: struct {
	kind:     Gesture_Kind,
	start:    [2]f32,
	cam:      r.Camera,
	ids:      [dynamic]string,
	origins:  [dynamic][2]f64, // frames' positions at the press
	handle:   int,
	node:     string,
	from:     [4]f64, // world rect at the press
	edges:    r.Snap_Edges,
	offset:   [2]f64,
	base:     [dynamic]string, // the selection before a shift-marquee
	narrow:   string, // a click without a drag selects this
	deselect: bool,
	from_now: [4]f64, // a resized frame's rect
}

gesture_arena: virtual.Arena

gesture: Gesture
DRAG_SLOP :: 3

canvas_rect :: proc() -> Rect {
	l := left_w()
	return {l, 0, plat.w - l - right_w(), plat.h}
}

world_at :: proc(p: [2]f32) -> [2]f64 {
	return {r.st.cam.x + f64(p.x) / r.st.cam.zoom, r.st.cam.y + f64(p.y) / r.st.cam.zoom}
}

handle_edges :: proc(h: int) -> r.Snap_Edges {
	switch h {
	case 0:
		return {.Left, .Top}
	case 1:
		return {.Top}
	case 2:
		return {.Right, .Top}
	case 3:
		return {.Right}
	case 4:
		return {.Right, .Bottom}
	case 5:
		return {.Bottom}
	case 6:
		return {.Left, .Bottom}
	case 7:
		return {.Left}
	}
	return {}
}

handle_cursor :: proc(h: int) -> Cursor {
	switch h {
	case 0, 4:
		return .Resize_NWSE
	case 2, 6:
		return .Resize_NESW
	case 1, 5:
		return .Resize_NS
	}
	return .Resize_EW
}

SNAP_PX :: 6

gesture_reset :: proc() {
	ar.reset(&gesture_arena)
	clear(&gesture.ids)
	clear(&gesture.base)
	clear(&gesture.origins)
	if gesture.kind == .Frames {
		r.raise_frames(nil, false)
		_ = r.snap_rect("", {}, {}, 0)
	}
	gesture.node, gesture.narrow = "", ""
	gesture.deselect = false
	gesture.kind = .None
}

gesture_alloc :: proc() -> runtime.Allocator {
	return virtual.arena_allocator(&gesture_arena)
}

first_selected :: proc() -> string {
	return len(app.selection) > 0 ? app.selection[0] : ""
}

canvas_input :: proc() {
	c := canvas_rect()
	m := plat.mouse
	inside := contains(c, m) && !ui.over_ui()

	// Wheel pans, cmd/ctrl+wheel and pinch zoom at the pointer.
	if inside || gesture.kind != .None {
		if plat.wheel != {} || plat.wheel_px != {} {
			if .Cmd in plat.wheel_mods || .Ctrl in plat.wheel_mods {
				wheel_zoom(-plat.wheel_px.y, m)
			} else {
				cam_smooth = {}
				cam_glide.on = false
				r.camera_pan_by(plat.wheel_px.x, plat.wheel_px.y)
				app.cam_dirty = now()
			}

			plat.wheel = {}
			plat.wheel_px = {}
		}

		if plat.pinch > 0 && plat.pinch != 1 do wheel_zoom(-100 * math.ln(f64(plat.pinch)), m)
	}

	switch gesture.kind {
	case .None:
		if plat.rpressed && contains(c, m) && app.tool == .Move do canvas_menu(m)
		if inside do canvas_press()

	case .Pan:
		r.st.cam.x = gesture.cam.x - f64(m.x - gesture.start.x) / r.st.cam.zoom
		r.st.cam.y = gesture.cam.y - f64(m.y - gesture.start.y) / r.st.cam.zoom
		r.st.dirty = true
		app.cam_dirty = now()
		set_cursor(.Grabbing)
		pan_sample(m)

		if !plat.down && !plat.mdown {
			gesture_reset()
			coast_start()
		}

	case .Press:
		if dist(m, gesture.start) > DRAG_SLOP {
			start_drag()
		} else if plat.released {
			if gesture.narrow != "" do select_only(gesture.narrow)
			else if gesture.deselect do clear_selection()
			gesture_reset()
		}

	case .Frames:
		dx := f64(m.x - gesture.start.x) / r.st.cam.zoom
		dy := f64(m.y - gesture.start.y) / r.st.cam.zoom
		f := gesture.from
		want := [4]f64{f[0] + dx, f[1] + dy, f[2], f[3]}
		got := want
		if .Cmd in plat.mods do _ = r.snap_rect(gesture.node, {}, {}, 0)
		else do got = r.snap_rect(gesture.node, want, {.Move}, SNAP_PX)
		gesture.offset = {math.round(got[0] - f[0]), math.round(got[1] - f[1])}

		for id, i in gesture.ids {
			o := gesture.origins[i]
			r.move_frame(id, o.x + gesture.offset.x, o.y + gesture.offset.y)
		}
		set_cursor(.Move)

		if plat.released {
			for id, i in gesture.ids do r.move_frame(id, gesture.origins[i].x, gesture.origins[i].y)
			tx_begin()
			move_frames_by(gesture.ids[:], gesture.offset.x, gesture.offset.y)
			bring_to_front(gesture.ids[:])
			adopt_into_sections(gesture.ids[:])
			tx_commit()
			gesture_reset()
		}

	case .Nodes:
		gesture.offset = {
			math.round(f64(m.x - gesture.start.x) / r.st.cam.zoom),
			math.round(f64(m.y - gesture.start.y) / r.st.cam.zoom),
		}

		r.node_drag_update(f64(m.x), f64(m.y), gesture.offset.x, gesture.offset.y)
		set_cursor(.Move)

		if plat.released || ui.key(sdl.K_ESCAPE) {
			keep := plat.released
			drop, parent, index := r.node_drag_end(keep)
			parent_id := strings.clone(parent, frame_alloc())
			ids := gesture.ids[:]

			switch drop {
			case .Into:
				move_nodes_into(ids, parent_id, index)
			case .Offset:
				if gesture.offset != {} do move_nodes_by(ids, gesture.offset.x, gesture.offset.y)
			case .None:
			}

			gesture_reset()
		}

	case .Resize:
		resize_to(m)
		set_cursor(handle_cursor(gesture.handle))

		if plat.released {
			resize_end()
			gesture_reset()
		}

	case .Marquee:
		r.marquee_set(gesture.start.x, gesture.start.y, m.x, m.y)
		n := r.marquee_pick("")
		hits := strings.split(string(r.st.ed.out[:]), "\n", frame_alloc())
		ids := make([dynamic]string, frame_alloc())
		for b in gesture.base do append(&ids, b)
		if n > 0 {
			for h in hits do if h != "" && !is_selected_in(ids[:], h) do append(&ids, strings.clone(h, frame_alloc()))
		}

		select_only(..ids[:])

		if plat.released {
			r.marquee_set(0, 0, 0, 0)
			gesture_reset()
		}

	case .Draw:
		a := world_at(gesture.start)
		b := world_at(m)
		x0, y0 := math.round(min(a.x, b.x)), math.round(min(a.y, b.y))
		x1, y1 := math.round(max(a.x, b.x)), math.round(max(a.y, b.y))

		r.marquee_set(gesture.start.x, gesture.start.y, m.x, m.y)
		set_cursor(.Crosshair)

		if plat.released {
			r.marquee_set(0, 0, 0, 0)
			w, h := x1 - x0, y1 - y0

			if w < 4 && h < 4 {
				w, h = app.tool == .Frame ? 400 : 100, app.tool == .Frame ? 300 : 100
			}

			if app.tool == .Frame {
				create_frame(x0, y0, w, h)
			} else {
				fid := frame_of_node(gesture.node)
				if fid != 0 {
					add_layer(
						fid,
						x0,
						y0,
						"div",
						"Rectangle",
						tprintf("width: %dpx; height: %dpx; background: #d9d9d9", i64(w), i64(h)),
						"",
					)
				} else {
					create_frame(x0, y0, w, h, "Rectangle")
				}
			}

			app.tool = .Move
			gesture_reset()
		}

	case .Text_Select:
		r.text_edit_pointer(m.x, m.y, 0, true)
		if plat.released do gesture_reset()
	}

	if gesture.kind == .None && inside do hover_at(m)
	else if !inside && gesture.kind == .None do r.set_highlight_ids(0, "")
	canvas_keys()
}

dist :: proc(a, b: [2]f32) -> f32 {
	return math.sqrt((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y))
}

is_selected_in :: proc(list: []string, id: string) -> bool {
	for s in list do if s == id do return true
	return false
}

hover_at :: proc(m: [2]f32) {
	if plat.space || app.tool == .Hand {
		set_cursor(.Grab)
		r.set_highlight_ids(0, "")
		return
	}
	if app.tool != .Move {
		set_cursor(.Crosshair)
		r.set_highlight_ids(0, "")
		return
	}

	deep: r.Pick_Flags = .Cmd in plat.mods ? {.Deep} : {}
	zone, h, id := r.pick(f64(m.x), f64(m.y), first_selected(), deep)
	switch zone {
	case .Handle:
		set_cursor(handle_cursor(h))
		r.set_highlight_ids(0, "")
	case .Node, .Label:
		set_cursor(.Default)
		r.set_highlight_ids(0, selectable(id))
	case .Body, .None:
		set_cursor(.Default)
		r.set_highlight_ids(0, "")
	}
}

canvas_press :: proc() {
	m := plat.mouse

	if plat.mpressed || (plat.pressed && (plat.space || app.tool == .Hand)) {
		gesture.kind = .Pan
		gesture.start = m
		gesture.cam = r.st.cam
		cam_smooth = {}
		cam_glide.on = false
		pan.n = 0
		pan_sample(m)
		return
	}
	if !plat.pressed do return

	ui.focus = 0

	// A click that selects a frame opens the inspector under the pointer in this same frame.
	ui.take_press()

	// Clicks in the edited text move its caret; elsewhere they end editing.
	if r.st.te.active {
		if r.text_edit_contains(f64(m.x), f64(m.y)) {
			r.text_edit_pointer(m.x, m.y, i32(plat.clicks), .Shift in plat.mods)
			gesture.kind = .Text_Select
			ui.caret_t = ui.t
			return
		}
		end_text_edit()
	}

	if app.tool == .Comment {
		comment_press(m)
		return
	}

	if app.tool == .Frame || app.tool == .Rect {
		gesture.kind = .Draw
		gesture.start = m
		_, _, id := r.pick(f64(m.x), f64(m.y), "", {})
		gesture.node = strings.clone(id, gesture_alloc())
		return
	}

	if app.tool == .Text {
		w := world_at(m)
		_, _, id := r.pick(f64(m.x), f64(m.y), "", {})
		fid := frame_of_node(id)
		app.tool = .Move

		if fid == 0 {
			fid = create_frame(w.x, w.y, 200, 60, "Text")
			w = {app.frames[frame_index(fid)].x + 16, app.frames[frame_index(fid)].y + 16}
		}

		nid := add_layer(fid, w.x, w.y, "p", "Text", "font-size: 16px; color: #000000", "Text")
		begin_text_edit(nid, true)
		return
	}

	if plat.clicks >= 2 && len(app.selection) > 0 {
		zone, _, picked := r.pick(f64(m.x), f64(m.y), first_selected(), {.Descend})
		id := selectable(picked)
		target := first_selected()
		if zone == .Node && id != "" do target = id

		if is_text(target) {
			select_only(target)
			begin_text_edit(target, false)
			r.text_edit_pointer(m.x, m.y, i32(plat.clicks - 1), false)
			return
		}

		if zone == .Node && id != "" {
			select_only(id)
			return
		}
	}

	deep: r.Pick_Flags = .Cmd in plat.mods ? {.Deep} : {}
	zone, h, picked := r.pick(f64(m.x), f64(m.y), first_selected(), deep)
	id := zone == .Handle ? picked : selectable(picked)
	gesture.start = m

	if zone != .Handle &&
	   .Shift not_in plat.mods &&
	   !((zone == .Node || zone == .Label) && is_selected(id)) &&
	   in_selection_box(m) {
		if zone == .Body || zone == .None do gesture.deselect = true
		else do gesture.narrow = strings.clone(id, gesture_alloc())
		gesture.kind = .Press
		gesture.node = strings.clone(first_selected(), gesture_alloc())
		for s in app.selection do append(&gesture.ids, strings.clone(s, gesture_alloc()))
		return
	}

	switch zone {
	case .Handle:
		gesture.kind = .Resize
		gesture.handle = h
		gesture.node = strings.clone(id, gesture_alloc())
		gesture.edges = handle_edges(h)
		gesture.from, _ = r.node_world_rect(id)

	case .Label, .Node:
		if .Shift in plat.mods {
			toggle_selected(id)
			if !is_selected(id) do return
		} else if !is_selected(id) {
			select_only(id)
		} else if len(app.selection) > 1 {
			// A click without a drag on one of several selected narrows to it.
			gesture.narrow = strings.clone(id, gesture_alloc())
		}

		gesture.kind = .Press
		gesture.node = strings.clone(id, gesture_alloc())
		for s in app.selection do append(&gesture.ids, strings.clone(s, gesture_alloc()))

	case .Body, .None:
		if .Shift not_in plat.mods do clear_selection()
		for s in app.selection do append(&gesture.base, strings.clone(s, gesture_alloc()))
		gesture.kind = .Marquee
	}
}

in_selection_box :: proc(m: [2]f32) -> bool {
	if len(app.selection) < 2 do return false
	w := world_at(m)
	x0, y0, x1, y1 := max(f64), max(f64), min(f64), min(f64)
	for id in app.selection {
		b := r.node_world_rect(id) or_continue
		x0, y0 = min(x0, b[0]), min(y0, b[1])
		x1, y1 = max(x1, b[0] + b[2]), max(y1, b[1] + b[3])
	}
	return w.x >= x0 && w.x <= x1 && w.y >= y0 && w.y <= y1
}

start_drag :: proc() {
	frames := true
	for id in gesture.ids do if !is_root(id) do frames = false

	if frames {
		gesture.kind = .Frames
		moved := with_children(gesture.ids[:])
		clear(&gesture.ids)
		for id in moved do append(&gesture.ids, strings.clone(id, gesture_alloc()))
		for id in gesture.ids {
			i := frame_index(frame_of_node(id))
			append(&gesture.origins, i >= 0 ? [2]f64{app.frames[i].x, app.frames[i].y} : {})
		}
		lead := frame_key(frame_of_node(gesture.node))
		if !slice.contains(gesture.ids[:], lead) do lead = gesture.ids[0]
		gesture.node = strings.clone(lead, gesture_alloc())
		gesture.from, _ = r.node_world_rect(lead)
		gesture.offset = {}
		r.raise_frames(gesture.ids[:], true)
		return
	}

	// Layers drag within one frame; frames in a mixed selection stay.
	keep := make([dynamic]string, frame_alloc())
	fid := frame_of_node(gesture.ids[0])
	for id in gesture.ids do if !is_root(id) && frame_of_node(id) == fid do append(&keep, id)

	if r.node_drag_begin(strings.join(keep[:], "\n", frame_alloc())) {
		gesture.kind = .Nodes
		clear(&gesture.ids)
		append(&gesture.ids, ..keep[:])
	} else {
		gesture_reset()
	}
}

resize_to :: proc(m: [2]f32) {
	dx := f64(m.x - gesture.start.x) / r.st.cam.zoom
	dy := f64(m.y - gesture.start.y) / r.st.cam.zoom
	f := gesture.from
	x0, y0, x1, y1 := f[0], f[1], f[0] + f[2], f[1] + f[3]
	e := gesture.edges

	if .Left in e do x0 = min(x0 + dx, x1 - 1)
	if .Right in e do x1 = max(x1 + dx, x0 + 1)
	if .Top in e do y0 = min(y0 + dy, y1 - 1)
	if .Bottom in e do y1 = max(y1 + dy, y0 + 1)

	if is_root(gesture.node) {
		want := [4]f64{x0, y0, x1 - x0, y1 - y0}
		s := r.snap_rect(gesture.node, want, e, SNAP_PX)
		left, top := math.round(s[0]), math.round(s[1])
		w := max(math.round(s[0] + s[2]) - left, 1)
		h := max(math.round(s[1] + s[3]) - top, 1)
		x := .Left in e ? math.round(s[0] + s[2]) - w : left
		y := .Top in e ? math.round(s[1] + s[3]) - h : top

		r.resize_frame(gesture.node, x, y, w, h)
		gesture.offset = {w, h}
		gesture.from_now = {x, y, w, h}
		return
	}

	w := max(math.round(x1) - math.round(x0), 1)
	h := max(math.round(y1) - math.round(y0), 1)
	x := .Left in e ? math.round(x1) - w : math.round(x0)
	y := .Top in e ? math.round(y1) - h : math.round(y0)
	r.resize_node(gesture.node, x, y, w, h, e)
}

resize_end :: proc() {
	if is_root(gesture.node) {
		_ = r.snap_rect(gesture.node, {}, {}, 0)
		b := gesture.from_now
		if b[2] > 0 do commit_frame_box(frame_of_node(gesture.node), b[0], b[1], b[2], b[3])
		return
	}

	commit_node_box(gesture.node, gesture.edges)
}

is_text :: proc(id: string) -> bool {
	ref, ok := r.node_ref(id)
	return ok && r.st.frames[ref.frame].nodes[ref.node].kind == .Text
}

begin_text_edit :: proc(id: string, select_all: bool) {
	r.layout_dirty_frames()
	if !r.text_edit_begin(raw_data(id), i32(len(id)), nil, 0) do return
	ui.caret_t = ui.t
	if select_all do r.text_edit_select_all()
}

// Keys for the canvas, unless a text field or the edited text takes them.
canvas_keys :: proc() {
	if ui.focus != 0 do return

	if r.st.te.active {
		text_edit_keys()
		return
	}

	for &e in plat.events {
		if e.used || e.kind != .Key do continue
		e.used = true
		k, m := e.key, e.mods
		switch {
		case (k == sdl.K_BACKSPACE || k == sdl.K_DELETE) && m == {}:
			delete_selection()

		case k == sdl.K_ESCAPE && m == {}:
			if app.comments_open && app.tool != .Comment && len(app.selection) == 0 {
				app.comments_open = false
			} else if app.tool != .Move {
				app.tool = .Move
			} else if len(app.selection) == 1 && !is_root(app.selection[0]) {
				ref, _ := r.node_ref(app.selection[0])
				fr := &r.st.frames[ref.frame]
				select_only(strings.clone(r.str_get(fr, fr.nodes[fr.nodes[ref.node].parent].id), frame_alloc()))
			} else {
				clear_selection()
			}

		case k == sdl.K_RETURN && m == {}:
			if len(app.selection) == 1 {
				id := app.selection[0]
				if is_text(id) {
					begin_text_edit(id, true)
				} else if r.node_children(id) > 0 {
					kids := strings.split(strings.clone(string(r.st.ed.out[:]), frame_alloc()), "\n", frame_alloc())
					select_only(..kids)
				}
			}
		case k == sdl.K_Z && m == {.Cmd}:
			undo()
		case k == sdl.K_Z && m == {.Cmd, .Shift}:
			redo()
		case k == sdl.K_D && m == {.Cmd}:
			duplicate_selection()
		case k == sdl.K_C && m == {.Cmd}:
			copy_selection()
			show_copied()
		case k == sdl.K_X && m == {.Cmd}:
			cut_selection()
		case k == sdl.K_V && m == {.Cmd}:
			paste()

		case k == sdl.K_A && m == {.Cmd}:
			ids := make([dynamic]string, frame_alloc())
			for f in app.frames do append(&ids, frame_key(f.id))
			select_only(..ids[:])
		case (k == sdl.K_1 && m == {.Shift}) || (k == sdl.K_0 && m == {.Cmd}):
			fit_view()
		case k == sdl.K_0 && m == {.Shift}:
			zoom_center(1 / r.st.cam.zoom)
		case k == sdl.K_2 && m == {.Shift}:
			zoom_to_selection()
		case (k == sdl.K_EQUALS || k == sdl.K_PLUS) && (m == {.Cmd} || m == {.Cmd, .Shift}):
			zoom_center(ZOOM_STEP)
		case k == sdl.K_MINUS && m == {.Cmd}:
			zoom_center(1 / ZOOM_STEP)
		case k == sdl.K_V && m == {}:
			app.tool = .Move
		case (k == sdl.K_F && m == {}) || (k == sdl.K_BACKSLASH && m == {.Cmd}):
			set_focus(!app.focus)
		case k == sdl.K_A && m == {}:
			app.tool = .Frame
		case k == sdl.K_C && m == {}:
			app.tool = .Comment
		case k == sdl.K_R && m == {}:
			app.tool = .Rect
		case k == sdl.K_T && m == {}:
			app.tool = .Text
		case k == sdl.K_H && m == {}:
			app.tool = .Hand

		case k == sdl.K_TAB && (m == {} || m == {.Shift}):
			if len(app.selection) == 1 {
				next := r.node_nav(app.selection[0], m == {} ? .Next : .Prev)
				if next != "" do select_only(strings.clone(next, frame_alloc()))
			}

		case (k == sdl.K_LEFT || k == sdl.K_RIGHT || k == sdl.K_UP || k == sdl.K_DOWN) && (m == {} || m == {.Shift}):
			step: f64 = m == {.Shift} ? 10 : 1
			dx := k == sdl.K_LEFT ? -step : k == sdl.K_RIGHT ? step : 0
			dy := k == sdl.K_UP ? -step : k == sdl.K_DOWN ? step : 0
			nudge(dx, dy)
		case:
			e.used = false
		}
	}
}

nudge :: proc(dx, dy: f64) {
	if len(app.selection) == 0 do return

	frames := make([dynamic]string, frame_alloc())
	nodes := make([dynamic]string, frame_alloc())

	for id in app.selection {
		if is_root(id) do append(&frames, id)
		else {
			ref, _ := r.node_ref(id)
			if r.st.frames[ref.frame].nodes[ref.node].absolute do append(&nodes, id)
		}
	}

	tx_begin()
	if len(frames) > 0 do move_frames_by(frames[:], dx, dy)
	if len(nodes) > 0 do move_nodes_by(nodes[:], dx, dy)
	tx_commit()
}

zoom_center :: proc(f: f64) {
	before := cam_now()
	cam_set(cam_target())
	c := canvas_rect()
	r.camera_zoom(f, f64(c.x + c.w / 2), f64(c.y + c.h / 2))
	glide_from(before, ZOOM_GLIDE_S)
	app.cam_dirty = now()
}

center_frame :: proc(fid: i64) {
	b, ok := r.node_world_rect(frame_key(fid))
	if !ok || b[2] <= 0 || b[3] <= 0 do return

	c := canvas_rect()
	z := r.st.cam.zoom
	fit := clamp(min(f64(c.w - 128) / b[2], f64(c.h - 128) / b[3]), 0.02, 64)
	if fit < z do z = fit

	before := cam_now()
	r.camera_set_view(b[0] + b[2] / 2 - f64(c.x + c.w / 2) / z, b[1] + b[3] / 2 - f64(c.y + c.h / 2) / z, z)
	glide_from(before, FIT_GLIDE_S)
	app.cam_dirty = now()
}

zoom_to_selection :: proc(max_zoom: f64 = 64) {
	if len(app.selection) == 0 {
		fit_view()
		return
	}

	x0, y0, x1, y1 := max(f64), max(f64), -max(f64), -max(f64)

	for id in app.selection {
		b, ok := r.node_world_rect(id)
		if !ok do continue
		x0, y0 = min(x0, b[0]), min(y0, b[1])
		x1, y1 = max(x1, b[0] + b[2]), max(y1, b[1] + b[3])
	}

	if x1 <= x0 do return

	c := canvas_rect()
	z := clamp(min(f64(c.w - 128) / (x1 - x0), f64(c.h - 128) / (y1 - y0)), 0.02, max_zoom)
	cx, cy := (x0 + x1) / 2, (y0 + y1) / 2

	before := cam_now()
	r.camera_set_view(cx - f64(c.x + c.w / 2) / z, cy - f64(c.y + c.h / 2) / z, z)
	glide_from(before, FIT_GLIDE_S)
	app.cam_dirty = now()
}

// --- Camera glides: moves that would jump (fit, zoom keys and buttons, a mouse's wheel notches)
// get there over a short ease-out instead.

Cam_Glide :: struct {
	on:            bool,
	from, to, set: [3]f64, // set: the camera as the glide last left it
	t0, dur:       f64,
}

cam_glide: Cam_Glide

CAM_GLIDE_S :: 0.14
ZOOM_GLIDE_S :: 0.2
FIT_GLIDE_S :: 0.3
ZOOM_STEP :: 1.25

cam_now :: proc() -> [3]f64 {
	return {r.st.cam.x, r.st.cam.y, r.st.cam.zoom}
}

cam_set :: proc(c: [3]f64) {
	r.camera_set_view(c.x, c.y, c.z)
}

// Where the camera is headed: moves made during a glide add to its end.
cam_target :: proc() -> [3]f64 {
	return cam_glide.on ? cam_glide.to : cam_now()
}

// Puts the camera back where it was before a move, and glides to where the move left it.
glide_from :: proc(before: [3]f64, dur: f64 = CAM_GLIDE_S) {
	cam_smooth = {}
	to := cam_now()
	if to == before do return

	cam_set(before)
	cam_glide = {
		on   = true,
		from = before,
		to   = to,
		set  = cam_now(),
		t0   = now(),
		dur  = dur,
	}

	ui.busy = true
}

// Runs before the canvas takes input. A camera moved by anything else (a drag, a trackpad) ends it.
cam_glide_step :: proc() {
	cam_smooth_step()

	g := &cam_glide
	if !g.on do return

	if cam_now() != g.set || app.screen != .Editor {
		g.on = false
		return
	}

	t := clamp((now() - g.t0) / g.dur, 0, 1)
	e := 1 - (1 - t) * (1 - t) * (1 - t)
	a, b := g.from, g.to
	z := math.exp(math.lerp(math.ln(a.z), math.ln(b.z), e))

	// x is a - s/zoom for a zoom about any fixed screen point s, so moving it with 1/zoom keeps that
	// point still all the way; a plain pan has no such point and moves evenly.
	f := e
	if abs(1 / b.z - 1 / a.z) > 1e-9 * (1 / a.z) do f = (1 / z - 1 / a.z) / (1 / b.z - 1 / a.z)

	cam_set({a.x + (b.x - a.x) * f, a.y + (b.y - a.y) * f, z})
	g.set = cam_now()
	if t >= 1 do g.on = false
	else do ui.busy = true
	app.cam_dirty = now()
}

Cam_Smooth :: struct {
	zooming, coasting: bool,
	zoom:              f64,
	at:                [2]f32,
	v:                 [2]f64,
	t:                 f64,
	set:               [3]f64,
}

cam_smooth: Cam_Smooth

ZOOM_PER_PX :: 0.002
ZOOM_SMOOTH_S :: 0.04
ZOOM_SETTLE :: 0.001
COAST_WINDOW_S :: 0.08
COAST_STALE_S :: 0.05
COAST_FRICTION_S :: 0.2
COAST_MAX_SPEED :: 4000
COAST_START_SPEED :: 100
COAST_STOP_SPEED :: 20

wheel_zoom :: proc(delta: f64, at: [2]f32) {
	s := &cam_smooth
	cam_glide.on = false
	if !s.zooming {
		s^ = {
			zooming = true,
			zoom    = r.st.cam.zoom,
			t       = now(),
			set     = cam_now(),
		}
	}

	s.zoom = clamp(s.zoom * math.exp(-delta * ZOOM_PER_PX), r.MIN_ZOOM, r.MAX_ZOOM)
	s.at = at
	ui.busy = true
}

cam_smooth_step :: proc() {
	s := &cam_smooth
	if !s.zooming && !s.coasting do return

	if cam_now() != s.set || app.screen != .Editor {
		s^ = {}
		return
	}

	t := now()
	dt := max(t - s.t, 0)
	s.t = t

	if s.zooming {
		z := r.st.cam.zoom
		next := z * math.pow(s.zoom / z, 1 - math.exp(-dt / ZOOM_SMOOTH_S))
		if abs(math.ln(s.zoom / next)) < ZOOM_SETTLE {
			next = s.zoom
			s.zooming = false
		}
		r.camera_zoom(next / z, f64(s.at.x), f64(s.at.y))
	} else {
		decay := math.exp(-dt / COAST_FRICTION_S)
		d := s.v * COAST_FRICTION_S * (1 - decay)
		r.camera_pan_by(d.x, d.y)
		s.v *= decay
		if math.hypot(s.v.x, s.v.y) < COAST_STOP_SPEED do s.coasting = false
	}

	s.set = cam_now()
	if s.zooming || s.coasting do ui.busy = true
	app.cam_dirty = now()
}

Pan_Sample :: struct {
	p: [2]f32,
	t: f64,
}

pan: struct {
	samples: [32]Pan_Sample,
	n:       int,
}

pan_sample :: proc(p: [2]f32) {
	t := now()
	if pan.n > 0 && pan.samples[pan.n - 1].p == p do return

	k := 0
	for i in 0 ..< pan.n {
		if t - pan.samples[i].t > COAST_WINDOW_S do continue
		pan.samples[k] = pan.samples[i]
		k += 1
	}

	if k == len(pan.samples) {
		copy(pan.samples[:], pan.samples[1:])
		k -= 1
	}

	pan.samples[k] = {p, t}
	pan.n = k + 1
}

coast_start :: proc() {
	n := pan.n
	pan.n = 0
	if n < 2 do return
	first, last := pan.samples[0], pan.samples[n - 1]
	t := now()
	if t - last.t > COAST_STALE_S || last.t == first.t do return
	v := [2]f64{f64(last.p.x - first.p.x), f64(last.p.y - first.p.y)} / (last.t - first.t)
	speed := math.hypot(v.x, v.y)
	if speed < COAST_START_SPEED do return
	v *= min(1, COAST_MAX_SPEED / speed)

	cam_smooth = {
		coasting = true,
		v        = v,
		t        = t,
		set      = cam_now(),
	}
	ui.busy = true
}

text_edit_keys :: proc() {
	for &e in plat.events {
		if e.used do continue
		e.used = true

		if e.kind == .Text {
			r.text_edit_insert(raw_data(e.text), i32(len(e.text)))
			continue
		}

		k, m := e.key, e.mods
		shift := b32(.Shift in m)
		mv := m - {.Shift}
		switch {
		case k == sdl.K_ESCAPE:
			id := strings.clone(string(r.st.te.id[:]), frame_alloc())
			end_text_edit()
			select_only(id)
		case k == sdl.K_RETURN && m == {}:
			r.text_edit_insert(raw_data(string("\n")), 1)
		case k == sdl.K_RETURN && m == {.Cmd}:
			end_text_edit()
		case k == sdl.K_BACKSPACE:
			r.text_edit_delete(mv == {.Alt} ? .Word_Back : mv == {.Cmd} ? .Line_Back : .Back)
		case k == sdl.K_DELETE:
			r.text_edit_delete(mv == {.Alt} ? .Word_Forward : .Forward)
		case k == sdl.K_LEFT:
			r.text_edit_move(mv == {.Alt} ? .Word_Left : mv == {.Cmd} ? .Line_Start : .Left, shift)
		case k == sdl.K_RIGHT:
			r.text_edit_move(mv == {.Alt} ? .Word_Right : mv == {.Cmd} ? .Line_End : .Right, shift)
		case k == sdl.K_UP:
			r.text_edit_move(mv == {.Cmd} ? .Text_Start : .Up, shift)
		case k == sdl.K_DOWN:
			r.text_edit_move(mv == {.Cmd} ? .Text_End : .Down, shift)
		case k == sdl.K_A && m == {.Cmd}:
			r.text_edit_select_all()

		case k == sdl.K_C && m == {.Cmd}:
			n := r.text_edit_selection()
			clipboard_set(string(r.st.ed.out[:n]))

		case k == sdl.K_X && m == {.Cmd}:
			n := r.text_edit_selection()
			clipboard_set(string(r.st.ed.out[:n]))
			r.text_edit_delete(.Back)

		case k == sdl.K_V && m == {.Cmd}:
			s := clipboard_get(frame_alloc())
			r.text_edit_insert(raw_data(s), i32(len(s)))

		case k == sdl.K_Z && m == {.Cmd}:
			end_text_edit()
			undo()
		case:
			e.used = false
		}

		if e.used do ui.caret_t = ui.t
	}

	if gesture.kind == .Text_Select do ui.caret_t = ui.t
	r.text_edit_blink(math.mod(ui.t - ui.caret_t, 1.0) < 0.6)
	wake_in(0.25)
}
