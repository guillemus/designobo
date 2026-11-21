package designobo

import "arena"
import "base:runtime"
import "core:math"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "platform"
import "render"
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
	kind:            Gesture_Kind,
	start:           [2]f32,
	camera:          render.Camera,
	ids:             [dynamic]string,
	origins:         [dynamic][2]f64, // frames' positions at the press
	handle:          int,
	node:            string,
	start_rect:      [4]f64, // world rect at the press
	edges:           render.Snap_Edges,
	offset:          [2]f64,
	base_selection:  [dynamic]string, // the selection before a shift-marquee
	select_on_click: string, // a click without a drag selects this
	deselect:        bool,
	resized_rect:    [4]f64, // a resized frame's rect
}

gesture_arena: virtual.Arena

gesture: Gesture
DRAG_SLOP :: 3

PINCH_WHEEL_PX :: 100
DRAW_CLICK_PX :: 4
NEW_FRAME_W :: 400
NEW_FRAME_H :: 300
NEW_RECT_SIZE :: 100
NEW_TEXT_FRAME_W :: 200
NEW_TEXT_FRAME_H :: 60
NEW_TEXT_INSET :: 16
ZOOM_FIT_MARGIN :: 128

canvas_rect :: proc() -> Rect {
	left := left_w()
	width := platform.state.w - left - right_w()
	return {left, 0, width, platform.state.h}
}

world_at :: proc(point: [2]f32) -> [2]f64 {
	return {
		render.state.camera.x + f64(point.x) / render.state.camera.zoom,
		render.state.camera.y + f64(point.y) / render.state.camera.zoom,
	}
}

screen_of :: proc(world_x, world_y: f64) -> [2]f32 {
	zoom := render.state.camera.zoom
	x := f32((world_x - render.state.camera.x) * zoom)
	y := f32((world_y - render.state.camera.y) * zoom)
	return {x, y}
}

handle_edges :: proc(handle: int) -> render.Snap_Edges {
	switch handle {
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

handle_cursor :: proc(handle: int) -> Cursor {
	switch handle {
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
	arena.reset(&gesture_arena)
	clear(&gesture.ids)
	clear(&gesture.base_selection)
	clear(&gesture.origins)
	if gesture.kind == .Frames {
		render.raise_frames(nil, false)
		_ = render.snap_rect("", {}, {}, 0)
	}

	gesture.node = ""
	gesture.select_on_click = ""
	gesture.deselect = false
	gesture.kind = .None
}

gesture_alloc :: proc() -> runtime.Allocator {
	return virtual.arena_allocator(&gesture_arena)
}

first_selected :: proc() -> string {
	if len(app.selection) > 0 {
		return app.selection[0]
	}

	return ""
}

canvas_input :: proc() {
	canvas := canvas_rect()
	mouse := platform.state.mouse
	inside := contains(canvas, mouse) && !ui.over_ui()
	render.state.editor.measure = inside && platform.state.mods == {.Alt} && !render.state.text_edit.active

	// Wheel pans, cmd/ctrl+wheel and pinch zoom at the pointer.
	if inside || gesture.kind != .None {
		if platform.state.wheel != {} || platform.state.wheel_px != {} {
			if .Cmd in platform.state.wheel_mods || .Ctrl in platform.state.wheel_mods {
				wheel_zoom(-platform.state.wheel_px.y, mouse)
			} else {
				camera_smooth = {}
				camera_glide.active = false
				render.camera_pan_by(platform.state.wheel_px.x, platform.state.wheel_px.y)
				app.camera_moved_at = now()
			}

			platform.state.wheel = {}
			platform.state.wheel_px = {}
		}

		pinching := platform.state.pinch > 0 && platform.state.pinch != 1
		if pinching {
			pinch_delta := -PINCH_WHEEL_PX * math.ln(f64(platform.state.pinch))
			wheel_zoom(pinch_delta, mouse)
		}
	}

	switch gesture.kind {
	case .None:
		if platform.state.right_pressed && contains(canvas, mouse) && app.tool == .Move {
			canvas_menu(mouse)
		}
		if inside {
			canvas_press()
		}

	case .Pan:
		render.state.camera.x = gesture.camera.x - f64(mouse.x - gesture.start.x) / render.state.camera.zoom
		render.state.camera.y = gesture.camera.y - f64(mouse.y - gesture.start.y) / render.state.camera.zoom
		render.state.dirty = true
		app.camera_moved_at = now()
		set_cursor(.Grabbing)
		pan_sample(mouse)

		if !platform.state.down && !platform.state.middle_down {
			gesture_reset()
			coast_start()
		}

	case .Press:
		if dist(mouse, gesture.start) > DRAG_SLOP {
			start_drag()
		} else if platform.state.released {
			if gesture.select_on_click != "" {
				select_only(gesture.select_on_click)
			} else if gesture.deselect {
				clear_selection()
			}

			gesture_reset()
		}

	case .Frames:
		dx := f64(mouse.x - gesture.start.x) / render.state.camera.zoom
		dy := f64(mouse.y - gesture.start.y) / render.state.camera.zoom
		start_rect := gesture.start_rect
		wanted_rect := [4]f64{start_rect[0] + dx, start_rect[1] + dy, start_rect[2], start_rect[3]}

		snapped_rect := wanted_rect
		if .Cmd in platform.state.mods {
			_ = render.snap_rect(gesture.node, {}, {}, 0)
		} else {
			snapped_rect = render.snap_rect(gesture.node, wanted_rect, {.Move}, SNAP_PX)
		}
		gesture.offset = {math.round(snapped_rect[0] - start_rect[0]), math.round(snapped_rect[1] - start_rect[1])}

		for id, i in gesture.ids {
			origin := gesture.origins[i]
			render.move_frame(id, origin.x + gesture.offset.x, origin.y + gesture.offset.y)
		}
		set_cursor(.Move)

		if platform.state.released {
			for id, i in gesture.ids {
				origin := gesture.origins[i]
				render.move_frame(id, origin.x, origin.y)
			}

			tx_begin()
			move_frames_by(gesture.ids[:], gesture.offset.x, gesture.offset.y)
			bring_to_front(gesture.ids[:])
			adopt_into_sections(gesture.ids[:])
			tx_commit()
			gesture_reset()
		}

	case .Nodes:
		gesture.offset = {
			math.round(f64(mouse.x - gesture.start.x) / render.state.camera.zoom),
			math.round(f64(mouse.y - gesture.start.y) / render.state.camera.zoom),
		}

		render.node_drag_update(f64(mouse.x), f64(mouse.y), gesture.offset.x, gesture.offset.y)
		set_cursor(.Move)

		if platform.state.released || ui.key(sdl.K_ESCAPE) {
			commit_drop := platform.state.released
			drop, drop_parent, drop_index := render.node_drag_end(commit_drop)
			parent_id := strings.clone(drop_parent, tick_alloc())
			ids := gesture.ids[:]

			switch drop {
			case .Into:
				move_nodes_into(ids, parent_id, drop_index)
			case .Offset:
				if gesture.offset != {} {
					move_nodes_by(ids, gesture.offset.x, gesture.offset.y)
				}
			case .None:
			}

			gesture_reset()
		}

	case .Resize:
		resize_to(mouse)
		set_cursor(handle_cursor(gesture.handle))

		if platform.state.released {
			resize_end()
			gesture_reset()
		}

	case .Marquee:
		render.marquee_set(gesture.start.x, gesture.start.y, mouse.x, mouse.y)
		hit_count := render.marquee_pick("")
		picked_text := string(render.state.editor.out[:])
		hits := strings.split(picked_text, "\n", tick_alloc())

		ids := make([dynamic]string, tick_alloc())
		for base_id in gesture.base_selection {
			append(&ids, base_id)
		}

		if hit_count > 0 {
			for hit in hits {
				if hit == "" || is_selected_in(ids[:], hit) {
					continue
				}

				append(&ids, strings.clone(hit, tick_alloc()))
			}
		}

		select_only(..ids[:])

		if platform.state.released {
			render.marquee_set(0, 0, 0, 0)
			gesture_reset()
		}

	case .Draw:
		start_world := world_at(gesture.start)
		end_world := world_at(mouse)
		min_x := math.round(min(start_world.x, end_world.x))
		min_y := math.round(min(start_world.y, end_world.y))
		max_x := math.round(max(start_world.x, end_world.x))
		max_y := math.round(max(start_world.y, end_world.y))

		render.marquee_set(gesture.start.x, gesture.start.y, mouse.x, mouse.y)
		set_cursor(.Crosshair)

		if platform.state.released {
			render.marquee_set(0, 0, 0, 0)
			w := max_x - min_x
			h := max_y - min_y

			if w < DRAW_CLICK_PX && h < DRAW_CLICK_PX {
				w = NEW_RECT_SIZE
				h = NEW_RECT_SIZE
				if app.tool == .Frame {
					w = NEW_FRAME_W
					h = NEW_FRAME_H
				}
			}

			if app.tool == .Frame {
				create_frame(min_x, min_y, w, h)
			} else {
				frame_id := frame_of_node(gesture.node)
				if frame_id != 0 {
					rect_css := tprintf("width: %dpx; height: %dpx; background: #d9d9d9", i64(w), i64(h))
					add_layer(frame_id, min_x, min_y, "div", "Rectangle", rect_css, "")
				} else {
					create_frame(min_x, min_y, w, h, "Rectangle")
				}
			}

			app.tool = .Move
			gesture_reset()
		}

	case .Text_Select:
		render.text_edit_pointer(mouse.x, mouse.y, 0, true)
		if platform.state.released {
			gesture_reset()
		}
	}

	if gesture.kind == .None && inside {
		hover_at(mouse)
	} else if !inside && gesture.kind == .None {
		render.set_highlight_ids(0, "")
	}

	canvas_keys()
}

dist :: proc(a, b: [2]f32) -> f32 {
	dx := a.x - b.x
	dy := a.y - b.y
	return math.sqrt(dx * dx + dy * dy)
}

is_selected_in :: proc(list: []string, id: string) -> bool {
	for listed_id in list {
		if listed_id == id {
			return true
		}
	}

	return false
}

hover_at :: proc(mouse: [2]f32) {
	if platform.state.space || app.tool == .Hand {
		set_cursor(.Grab)
		render.set_highlight_ids(0, "")
		return
	}
	if app.tool != .Move {
		set_cursor(.Crosshair)
		render.set_highlight_ids(0, "")
		return
	}

	pick_flags: render.Pick_Flags = {}
	if .Cmd in platform.state.mods {
		pick_flags = {.Deep}
	}

	zone, handle, id := render.pick(f64(mouse.x), f64(mouse.y), first_selected(), pick_flags)
	switch zone {
	case .Handle:
		set_cursor(handle_cursor(handle))
		render.set_highlight_ids(0, "")
	case .Node, .Label:
		set_cursor(.Default)
		render.set_highlight_ids(0, id)
	case .Body, .None:
		set_cursor(.Default)
		render.set_highlight_ids(0, "")
	}
}

canvas_press :: proc() {
	mouse := platform.state.mouse

	hand_press := platform.state.pressed && (platform.state.space || app.tool == .Hand)
	if platform.state.middle_pressed || hand_press {
		gesture.kind = .Pan
		gesture.start = mouse
		gesture.camera = render.state.camera
		camera_smooth = {}
		camera_glide.active = false
		pan.count = 0
		pan_sample(mouse)
		return
	}
	if !platform.state.pressed {
		return
	}

	ui.focus = 0

	// A click that selects a frame opens the inspector under the pointer in this same frame.
	ui.take_press()

	// Clicks in the edited text move its caret; elsewhere they end editing.
	if render.state.text_edit.active {
		if render.text_edit_contains(f64(mouse.x), f64(mouse.y)) {
			render.text_edit_pointer(mouse.x, mouse.y, i32(platform.state.clicks), .Shift in platform.state.mods)
			gesture.kind = .Text_Select
			ui.caret_time = ui.time
			return
		}

		end_text_edit()
	}

	if app.tool == .Frame || app.tool == .Rect {
		gesture.kind = .Draw
		gesture.start = mouse
		_, _, picked_id := render.pick(f64(mouse.x), f64(mouse.y), "", {})
		gesture.node = strings.clone(picked_id, gesture_alloc())
		return
	}

	if app.tool == .Text {
		world := world_at(mouse)
		_, _, picked_id := render.pick(f64(mouse.x), f64(mouse.y), "", {})
		frame_id := frame_of_node(picked_id)
		app.tool = .Move

		if frame_id == 0 {
			frame_id = create_frame(world.x, world.y, NEW_TEXT_FRAME_W, NEW_TEXT_FRAME_H, "Text")
			new_frame := app.frames[frame_index(frame_id)]
			world = {new_frame.x + NEW_TEXT_INSET, new_frame.y + NEW_TEXT_INSET}
		}

		text_id := add_layer(frame_id, world.x, world.y, "p", "Text", "font-size: 16px; color: #000000", "Text")
		begin_text_edit(text_id, true)
		return
	}

	if platform.state.clicks >= 2 && len(app.selection) > 0 {
		zone, _, picked_id := render.pick(f64(mouse.x), f64(mouse.y), first_selected(), {.Descend})
		picked_node := zone == .Node && picked_id != ""

		target := first_selected()
		if picked_node {
			target = picked_id
		}

		if is_text(target) {
			select_only(target)
			begin_text_edit(target, false)
			render.text_edit_pointer(mouse.x, mouse.y, i32(platform.state.clicks - 1), false)
			return
		}

		if picked_node {
			select_only(picked_id)
			return
		}
	}

	pick_flags: render.Pick_Flags = {}
	if .Cmd in platform.state.mods {
		pick_flags = {.Deep}
	}

	zone, handle, picked_id := render.pick(f64(mouse.x), f64(mouse.y), first_selected(), pick_flags)
	gesture.start = mouse

	plain_press := zone != .Handle && .Shift not_in platform.state.mods
	picked_selected := (zone == .Node || zone == .Label) && is_selected(picked_id)
	if plain_press && !picked_selected && in_selection_box(mouse) {
		if zone == .Body || zone == .None {
			gesture.deselect = true
		} else {
			gesture.select_on_click = strings.clone(picked_id, gesture_alloc())
		}

		gesture.kind = .Press
		gesture.node = strings.clone(first_selected(), gesture_alloc())
		for selected_id in app.selection {
			append(&gesture.ids, strings.clone(selected_id, gesture_alloc()))
		}
		return
	}

	switch zone {
	case .Handle:
		gesture.kind = .Resize
		gesture.handle = handle
		gesture.node = strings.clone(picked_id, gesture_alloc())
		gesture.edges = handle_edges(handle)
		gesture.start_rect, _ = render.node_world_rect(picked_id)

	case .Label, .Node:
		if .Shift in platform.state.mods {
			toggle_selected(picked_id)
			if !is_selected(picked_id) {
				return
			}
		} else if !is_selected(picked_id) {
			select_only(picked_id)
		} else if len(app.selection) > 1 {
			// A click without a drag on one of several selected narrows to it.
			gesture.select_on_click = strings.clone(picked_id, gesture_alloc())
		}

		gesture.kind = .Press
		gesture.node = strings.clone(picked_id, gesture_alloc())
		for selected_id in app.selection {
			append(&gesture.ids, strings.clone(selected_id, gesture_alloc()))
		}

	case .Body, .None:
		if .Shift not_in platform.state.mods {
			clear_selection()
		}
		for selected_id in app.selection {
			append(&gesture.base_selection, strings.clone(selected_id, gesture_alloc()))
		}
		gesture.kind = .Marquee
	}
}

in_selection_box :: proc(mouse: [2]f32) -> bool {
	if len(app.selection) < 2 {
		return false
	}

	world := world_at(mouse)
	min_x := max(f64)
	min_y := max(f64)
	max_x := min(f64)
	max_y := min(f64)
	for id in app.selection {
		rect := render.node_world_rect(id) or_continue
		min_x = min(min_x, rect[0])
		min_y = min(min_y, rect[1])
		max_x = max(max_x, rect[0] + rect[2])
		max_y = max(max_y, rect[1] + rect[3])
	}

	inside_x := world.x >= min_x && world.x <= max_x
	inside_y := world.y >= min_y && world.y <= max_y
	return inside_x && inside_y
}

start_drag :: proc() {
	all_roots := true
	for id in gesture.ids {
		if !is_root(id) {
			all_roots = false
		}
	}

	if all_roots {
		gesture.kind = .Frames
		moved_ids := with_children(gesture.ids[:])
		clear(&gesture.ids)
		for id in moved_ids {
			append(&gesture.ids, strings.clone(id, gesture_alloc()))
		}

		for id in gesture.ids {
			index := frame_index(frame_of_node(id))
			origin: [2]f64
			if index >= 0 {
				origin = {app.frames[index].x, app.frames[index].y}
			}
			append(&gesture.origins, origin)
		}

		lead_key := frame_key(frame_of_node(gesture.node))
		if !slice.contains(gesture.ids[:], lead_key) {
			lead_key = gesture.ids[0]
		}

		gesture.node = strings.clone(lead_key, gesture_alloc())
		gesture.start_rect, _ = render.node_world_rect(lead_key)
		gesture.offset = {}
		render.raise_frames(gesture.ids[:], true)
		return
	}

	// Layers drag within one frame; frames in a mixed selection stay.
	dragged_ids := make([dynamic]string, tick_alloc())
	first_frame_id := frame_of_node(gesture.ids[0])
	for id in gesture.ids {
		if !is_root(id) && frame_of_node(id) == first_frame_id {
			append(&dragged_ids, id)
		}
	}

	joined_ids := strings.join(dragged_ids[:], "\n", tick_alloc())
	if render.node_drag_begin(joined_ids) {
		gesture.kind = .Nodes
		clear(&gesture.ids)
		append(&gesture.ids, ..dragged_ids[:])
	} else {
		gesture_reset()
	}
}

resize_to :: proc(mouse: [2]f32) {
	dx := f64(mouse.x - gesture.start.x) / render.state.camera.zoom
	dy := f64(mouse.y - gesture.start.y) / render.state.camera.zoom
	start_rect := gesture.start_rect
	left := start_rect[0]
	top := start_rect[1]
	right := start_rect[0] + start_rect[2]
	bottom := start_rect[1] + start_rect[3]
	edges := gesture.edges

	if .Left in edges {
		left = min(left + dx, right - 1)
	}
	if .Right in edges {
		right = max(right + dx, left + 1)
	}
	if .Top in edges {
		top = min(top + dy, bottom - 1)
	}
	if .Bottom in edges {
		bottom = max(bottom + dy, top + 1)
	}

	if is_root(gesture.node) {
		wanted_rect := [4]f64{left, top, right - left, bottom - top}
		snapped := render.snap_rect(gesture.node, wanted_rect, edges, SNAP_PX)
		snapped_left := math.round(snapped[0])
		snapped_top := math.round(snapped[1])
		snapped_right := math.round(snapped[0] + snapped[2])
		snapped_bottom := math.round(snapped[1] + snapped[3])

		w := max(snapped_right - snapped_left, 1)
		h := max(snapped_bottom - snapped_top, 1)

		x := snapped_left
		if .Left in edges {
			x = snapped_right - w
		}

		y := snapped_top
		if .Top in edges {
			y = snapped_bottom - h
		}

		render.resize_frame(gesture.node, x, y, w, h)
		gesture.offset = {w, h}
		gesture.resized_rect = {x, y, w, h}
		return
	}

	w := max(math.round(right) - math.round(left), 1)
	h := max(math.round(bottom) - math.round(top), 1)

	x := math.round(left)
	if .Left in edges {
		x = math.round(right) - w
	}

	y := math.round(top)
	if .Top in edges {
		y = math.round(bottom) - h
	}

	render.resize_node(gesture.node, x, y, w, h, edges)
}

resize_end :: proc() {
	if is_root(gesture.node) {
		_ = render.snap_rect(gesture.node, {}, {}, 0)
		resized_rect := gesture.resized_rect
		if resized_rect[2] > 0 {
			frame_id := frame_of_node(gesture.node)
			commit_frame_box(frame_id, resized_rect[0], resized_rect[1], resized_rect[2], resized_rect[3])
		}
		return
	}

	commit_node_box(gesture.node, gesture.edges)
}

is_text :: proc(id: string) -> bool {
	ref := render.node_ref(id) or_return

	drawn_frame := &render.state.frames[ref.frame]
	return drawn_frame.nodes[ref.node].kind == .Text
}

begin_text_edit :: proc(id: string, select_all: bool) {
	render.layout_dirty_frames()
	if !render.text_edit_begin(raw_data(id), i32(len(id)), nil, 0) {
		return
	}

	ui.caret_time = ui.time
	if select_all {
		render.text_edit_select_all()
	}
}

// Keys for the canvas, unless a text field or the edited text takes them.
canvas_keys :: proc() {
	if ui.focus != 0 {
		return
	}

	if render.state.text_edit.active {
		text_edit_keys()
		return
	}

	for &event in platform.state.events {
		if event.used || event.kind != .Key {
			continue
		}

		event.used = true
		key := event.key
		mods := event.mods
		is_arrow := key == sdl.K_LEFT || key == sdl.K_RIGHT || key == sdl.K_UP || key == sdl.K_DOWN
		plain_or_shift := mods == {} || mods == {.Shift}

		switch {
		case (key == sdl.K_BACKSPACE || key == sdl.K_DELETE) && mods == {}:
			delete_selection()

		case key == sdl.K_ESCAPE && mods == {}:
			if app.tool != .Move {
				app.tool = .Move
			} else if len(app.selection) == 1 && !is_root(app.selection[0]) {
				ref, _ := render.node_ref(app.selection[0])
				drawn_frame := &render.state.frames[ref.frame]
				selected_node := drawn_frame.nodes[ref.node]
				parent_node := drawn_frame.nodes[selected_node.parent]
				parent_id := render.str_get(drawn_frame, parent_node.id)
				select_only(strings.clone(parent_id, tick_alloc()))
			} else {
				clear_selection()
			}

		case key == sdl.K_RETURN && mods == {}:
			if len(app.selection) == 1 {
				id := app.selection[0]
				if is_text(id) {
					begin_text_edit(id, true)
				} else if render.node_children(id) > 0 {
					children_text := strings.clone(string(render.state.editor.out[:]), tick_alloc())
					child_ids := strings.split(children_text, "\n", tick_alloc())
					select_only(..child_ids)
				}
			}
		case key == sdl.K_Z && mods == {.Cmd}:
			undo()
		case key == sdl.K_Z && mods == {.Cmd, .Shift}:
			redo()
		case key == sdl.K_D && mods == {.Cmd}:
			duplicate_selection()
		case key == sdl.K_C && mods == {.Cmd}:
			copy_selection()
			show_copied()
		case key == sdl.K_X && mods == {.Cmd}:
			cut_selection()
		case key == sdl.K_V && mods == {.Cmd}:
			paste()

		case key == sdl.K_A && mods == {.Cmd}:
			ids := make([dynamic]string, tick_alloc())
			for frame in app.frames {
				append(&ids, frame_key(frame.id))
			}
			select_only(..ids[:])
		case (key == sdl.K_1 && mods == {.Shift}) || (key == sdl.K_0 && mods == {.Cmd}):
			fit_view()
		case key == sdl.K_0 && mods == {.Shift}:
			zoom_center(1 / render.state.camera.zoom)
		case key == sdl.K_2 && mods == {.Shift}:
			zoom_to_selection()
		case (key == sdl.K_EQUALS || key == sdl.K_PLUS) && (mods == {.Cmd} || mods == {.Cmd, .Shift}):
			zoom_center(ZOOM_STEP)
		case key == sdl.K_MINUS && mods == {.Cmd}:
			zoom_center(1 / ZOOM_STEP)
		case key == sdl.K_V && mods == {}:
			app.tool = .Move
		case (key == sdl.K_F && mods == {}) || (key == sdl.K_BACKSLASH && mods == {.Cmd}):
			set_focus(!app.focus)
		case key == sdl.K_A && mods == {}:
			app.tool = .Frame
		case key == sdl.K_R && mods == {}:
			app.tool = .Rect
		case key == sdl.K_T && mods == {}:
			app.tool = .Text
		case key == sdl.K_H && mods == {}:
			app.tool = .Hand

		case key == sdl.K_TAB && plain_or_shift:
			if len(app.selection) == 1 {
				direction := render.Nav.Prev
				if mods == {} {
					direction = .Next
				}

				next_id := render.node_nav(app.selection[0], direction)
				if next_id != "" {
					select_only(strings.clone(next_id, tick_alloc()))
				}
			}

		case is_arrow && plain_or_shift:
			step: f64 = 1
			if mods == {.Shift} {
				step = 10
			}

			dx: f64 = 0
			if key == sdl.K_LEFT {
				dx = -step
			} else if key == sdl.K_RIGHT {
				dx = step
			}

			dy: f64 = 0
			if key == sdl.K_UP {
				dy = -step
			} else if key == sdl.K_DOWN {
				dy = step
			}

			nudge(dx, dy)
		case:
			event.used = false
		}
	}
}

nudge :: proc(dx, dy: f64) {
	if len(app.selection) == 0 {
		return
	}

	frame_ids := make([dynamic]string, tick_alloc())
	node_ids := make([dynamic]string, tick_alloc())

	for id in app.selection {
		if is_root(id) {
			append(&frame_ids, id)
			continue
		}

		ref, _ := render.node_ref(id)
		drawn_frame := &render.state.frames[ref.frame]
		if drawn_frame.nodes[ref.node].absolute {
			append(&node_ids, id)
		}
	}

	tx_begin()
	if len(frame_ids) > 0 {
		move_frames_by(frame_ids[:], dx, dy)
	}
	if len(node_ids) > 0 {
		move_nodes_by(node_ids[:], dx, dy)
	}
	tx_commit()
}

zoom_center :: proc(factor: f64) {
	before := cam_now()
	cam_set(cam_target())

	canvas := canvas_rect()
	center_x := f64(canvas.x + canvas.w / 2)
	center_y := f64(canvas.y + canvas.h / 2)
	render.camera_zoom(factor, center_x, center_y)

	glide_from(before, ZOOM_GLIDE_S)
	app.camera_moved_at = now()
}

center_frame :: proc(frame_id: i64) {
	rect, ok := render.node_world_rect(frame_key(frame_id))
	if !ok || rect[2] <= 0 || rect[3] <= 0 {
		return
	}

	canvas := canvas_rect()
	zoom := render.state.camera.zoom
	fit_w := f64(canvas.w - ZOOM_FIT_MARGIN) / rect[2]
	fit_h := f64(canvas.h - ZOOM_FIT_MARGIN) / rect[3]
	fit_zoom := clamp(min(fit_w, fit_h), render.MIN_ZOOM, render.MAX_ZOOM)
	if fit_zoom < zoom {
		zoom = fit_zoom
	}

	before := cam_now()
	view_x := rect[0] + rect[2] / 2 - f64(canvas.x + canvas.w / 2) / zoom
	view_y := rect[1] + rect[3] / 2 - f64(canvas.y + canvas.h / 2) / zoom
	render.camera_set_view(view_x, view_y, zoom)

	glide_from(before, FIT_GLIDE_S)
	app.camera_moved_at = now()
}

zoom_to_selection :: proc(max_zoom: f64 = render.MAX_ZOOM) {
	if len(app.selection) == 0 {
		fit_view()
		return
	}

	min_x := max(f64)
	min_y := max(f64)
	max_x := -max(f64)
	max_y := -max(f64)

	for id in app.selection {
		rect := render.node_world_rect(id) or_continue

		min_x = min(min_x, rect[0])
		min_y = min(min_y, rect[1])
		max_x = max(max_x, rect[0] + rect[2])
		max_y = max(max_y, rect[1] + rect[3])
	}

	if max_x <= min_x {
		return
	}

	canvas := canvas_rect()
	fit_w := f64(canvas.w - ZOOM_FIT_MARGIN) / (max_x - min_x)
	fit_h := f64(canvas.h - ZOOM_FIT_MARGIN) / (max_y - min_y)
	zoom := clamp(min(fit_w, fit_h), render.MIN_ZOOM, max_zoom)
	center_x := (min_x + max_x) / 2
	center_y := (min_y + max_y) / 2

	before := cam_now()
	view_x := center_x - f64(canvas.x + canvas.w / 2) / zoom
	view_y := center_y - f64(canvas.y + canvas.h / 2) / zoom
	render.camera_set_view(view_x, view_y, zoom)

	glide_from(before, FIT_GLIDE_S)
	app.camera_moved_at = now()
}

// --- Camera glides: moves that would jump (fit, zoom keys and buttons, a mouse's wheel notches)
// get there over a short ease-out instead.

Cam_Glide :: struct {
	active:                bool,
	from, to, last_camera: [3]f64, // last_camera: the camera as the glide last left it
	start_time, duration:  f64,
}

camera_glide: Cam_Glide

CAM_GLIDE_S :: 0.14
ZOOM_GLIDE_S :: 0.2
FIT_GLIDE_S :: 0.3
ZOOM_STEP :: 1.25

cam_now :: proc() -> [3]f64 {
	return {render.state.camera.x, render.state.camera.y, render.state.camera.zoom}
}

cam_set :: proc(camera: [3]f64) {
	render.camera_set_view(camera.x, camera.y, camera.z)
}

// Where the camera is headed: moves made during a glide add to its end.
cam_target :: proc() -> [3]f64 {
	if camera_glide.active {
		return camera_glide.to
	}

	return cam_now()
}

// Puts the camera back where it was before a move, and glides to where the move left it.
glide_from :: proc(before: [3]f64, duration: f64 = CAM_GLIDE_S) {
	camera_smooth = {}
	target := cam_now()
	if target == before {
		return
	}

	cam_set(before)
	camera_glide = {
		active      = true,
		from        = before,
		to          = target,
		last_camera = cam_now(),
		start_time  = now(),
		duration    = duration,
	}

	ui.busy = true
}

// Runs before the canvas takes input. A camera moved by anything else (a drag, a trackpad) ends it.
cam_glide_step :: proc() {
	cam_smooth_step()

	glide := &camera_glide
	if !glide.active {
		return
	}

	if cam_now() != glide.last_camera || app.screen != .Editor {
		glide.active = false
		return
	}

	progress := clamp((now() - glide.start_time) / glide.duration, 0, 1)
	eased := 1 - (1 - progress) * (1 - progress) * (1 - progress)
	from := glide.from
	to := glide.to
	zoom := math.exp(math.lerp(math.ln(from.z), math.ln(to.z), eased))

	// x is a - s/zoom for a zoom about any fixed screen point s, so moving it with 1/zoom keeps that
	// point still all the way; a plain pan has no such point and moves evenly.
	pan_fraction := eased
	zoom_changes := abs(1 / to.z - 1 / from.z) > 1e-9 * (1 / from.z)
	if zoom_changes {
		pan_fraction = (1 / zoom - 1 / from.z) / (1 / to.z - 1 / from.z)
	}

	next_camera := [3]f64{from.x + (to.x - from.x) * pan_fraction, from.y + (to.y - from.y) * pan_fraction, zoom}
	cam_set(next_camera)
	glide.last_camera = cam_now()

	if progress >= 1 {
		glide.active = false
	} else {
		ui.busy = true
	}

	app.camera_moved_at = now()
}

Cam_Smooth :: struct {
	zooming, coasting: bool,
	target_zoom:       f64,
	zoom_anchor:       [2]f32,
	velocity:          [2]f64,
	last_time:         f64,
	last_camera:       [3]f64,
}

camera_smooth: Cam_Smooth

ZOOM_PER_PX :: 0.002
ZOOM_SMOOTH_S :: 0.04
ZOOM_SETTLE :: 0.001
COAST_WINDOW_S :: 0.08
COAST_STALE_S :: 0.05
COAST_FRICTION_S :: 0.2
COAST_MAX_SPEED :: 4000
COAST_START_SPEED :: 100
COAST_STOP_SPEED :: 20

wheel_zoom :: proc(delta: f64, anchor: [2]f32) {
	smooth := &camera_smooth
	camera_glide.active = false
	if !smooth.zooming {
		smooth^ = {
			zooming     = true,
			target_zoom = render.state.camera.zoom,
			last_time   = now(),
			last_camera = cam_now(),
		}
	}

	zoom_factor := math.exp(-delta * ZOOM_PER_PX)
	smooth.target_zoom = clamp(smooth.target_zoom * zoom_factor, render.MIN_ZOOM, render.MAX_ZOOM)
	smooth.zoom_anchor = anchor
	ui.busy = true
}

cam_smooth_step :: proc() {
	smooth := &camera_smooth
	if !smooth.zooming && !smooth.coasting {
		return
	}

	if cam_now() != smooth.last_camera || app.screen != .Editor {
		smooth^ = {}
		return
	}

	current_time := now()
	elapsed := max(current_time - smooth.last_time, 0)
	smooth.last_time = current_time

	if smooth.zooming {
		zoom := render.state.camera.zoom
		approach := 1 - math.exp(-elapsed / ZOOM_SMOOTH_S)
		next_zoom := zoom * math.pow(smooth.target_zoom / zoom, approach)
		if abs(math.ln(smooth.target_zoom / next_zoom)) < ZOOM_SETTLE {
			next_zoom = smooth.target_zoom
			smooth.zooming = false
		}

		render.camera_zoom(next_zoom / zoom, f64(smooth.zoom_anchor.x), f64(smooth.zoom_anchor.y))
	} else {
		decay := math.exp(-elapsed / COAST_FRICTION_S)
		pan_delta := smooth.velocity * COAST_FRICTION_S * (1 - decay)
		render.camera_pan_by(pan_delta.x, pan_delta.y)
		smooth.velocity *= decay

		speed := math.hypot(smooth.velocity.x, smooth.velocity.y)
		if speed < COAST_STOP_SPEED {
			smooth.coasting = false
		}
	}

	smooth.last_camera = cam_now()
	if smooth.zooming || smooth.coasting {
		ui.busy = true
	}

	app.camera_moved_at = now()
}

Pan_Sample :: struct {
	point: [2]f32,
	time:  f64,
}

pan: struct {
	samples: [32]Pan_Sample,
	count:   int,
}

pan_sample :: proc(point: [2]f32) {
	sample_time := now()
	if pan.count > 0 && pan.samples[pan.count - 1].point == point {
		return
	}

	kept := 0
	for i in 0 ..< pan.count {
		if sample_time - pan.samples[i].time > COAST_WINDOW_S {
			continue
		}

		pan.samples[kept] = pan.samples[i]
		kept += 1
	}

	if kept == len(pan.samples) {
		copy(pan.samples[:], pan.samples[1:])
		kept -= 1
	}

	pan.samples[kept] = Pan_Sample {
		point = point,
		time  = sample_time,
	}
	pan.count = kept + 1
}

coast_start :: proc() {
	count := pan.count
	pan.count = 0
	if count < 2 {
		return
	}

	first := pan.samples[0]
	last := pan.samples[count - 1]
	current_time := now()
	stale := current_time - last.time > COAST_STALE_S
	if stale || last.time == first.time {
		return
	}

	moved := [2]f64{f64(last.point.x - first.point.x), f64(last.point.y - first.point.y)}
	velocity := moved / (last.time - first.time)
	speed := math.hypot(velocity.x, velocity.y)
	if speed < COAST_START_SPEED {
		return
	}
	velocity *= min(1, COAST_MAX_SPEED / speed)

	camera_smooth = {
		coasting    = true,
		velocity    = velocity,
		last_time   = current_time,
		last_camera = cam_now(),
	}
	ui.busy = true
}

CARET_BLINK_S :: 1.0
CARET_ON_S :: 0.6
CARET_WAKE_S :: 0.25

text_edit_keys :: proc() {
	for &event in platform.state.events {
		if event.used {
			continue
		}

		event.used = true

		if event.kind == .Text {
			render.text_edit_insert(raw_data(event.text), i32(len(event.text)))
			continue
		}

		key := event.key
		mods := event.mods
		shift := b32(.Shift in mods)
		move_mods := mods - {.Shift}
		switch {
		case key == sdl.K_ESCAPE:
			id := strings.clone(string(render.state.text_edit.id[:]), tick_alloc())
			end_text_edit()
			select_only(id)
		case key == sdl.K_RETURN && mods == {}:
			render.text_edit_insert(raw_data(string("\n")), 1)
		case key == sdl.K_RETURN && mods == {.Cmd}:
			end_text_edit()
		case key == sdl.K_BACKSPACE:
			deletion := render.Te_Delete.Back
			if move_mods == {.Alt} {
				deletion = .Word_Back
			} else if move_mods == {.Cmd} {
				deletion = .Line_Back
			}
			render.text_edit_delete(deletion)
		case key == sdl.K_DELETE:
			deletion := render.Te_Delete.Forward
			if move_mods == {.Alt} {
				deletion = .Word_Forward
			}
			render.text_edit_delete(deletion)
		case key == sdl.K_LEFT:
			movement := render.Te_Move.Left
			if move_mods == {.Alt} {
				movement = .Word_Left
			} else if move_mods == {.Cmd} {
				movement = .Line_Start
			}
			render.text_edit_move(movement, shift)
		case key == sdl.K_RIGHT:
			movement := render.Te_Move.Right
			if move_mods == {.Alt} {
				movement = .Word_Right
			} else if move_mods == {.Cmd} {
				movement = .Line_End
			}
			render.text_edit_move(movement, shift)
		case key == sdl.K_UP:
			movement := render.Te_Move.Up
			if move_mods == {.Cmd} {
				movement = .Text_Start
			}
			render.text_edit_move(movement, shift)
		case key == sdl.K_DOWN:
			movement := render.Te_Move.Down
			if move_mods == {.Cmd} {
				movement = .Text_End
			}
			render.text_edit_move(movement, shift)
		case key == sdl.K_A && mods == {.Cmd}:
			render.text_edit_select_all()

		case key == sdl.K_C && mods == {.Cmd}:
			selection_len := render.text_edit_selection()
			clipboard_set(string(render.state.editor.out[:selection_len]))

		case key == sdl.K_X && mods == {.Cmd}:
			selection_len := render.text_edit_selection()
			clipboard_set(string(render.state.editor.out[:selection_len]))
			render.text_edit_delete(.Back)

		case key == sdl.K_V && mods == {.Cmd}:
			pasted := clipboard_get(tick_alloc())
			render.text_edit_insert(raw_data(pasted), i32(len(pasted)))

		case key == sdl.K_Z && mods == {.Cmd}:
			end_text_edit()
			undo()
		case:
			event.used = false
		}

		if event.used {
			ui.caret_time = ui.time
		}
	}

	if gesture.kind == .Text_Select {
		ui.caret_time = ui.time
	}

	blink_phase := math.mod(ui.time - ui.caret_time, CARET_BLINK_S)
	render.text_edit_blink(blink_phase < CARET_ON_S)
	wake_in(CARET_WAKE_S)
}
