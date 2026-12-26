package designobo

import "app:arena"
import "app:design"
import "app:platform"
import "app:prof"
import "app:render"
import "base:runtime"
import "core:math"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import "libs:dui"

// The infinite canvas: the gestures of Figma on the renderer's editing geometry. Screen points
// here are the renderer's CSS px, as the canvas covers the whole window under the panels.

Gesture_Kind :: enum u8 {
	None,
	Pan,
	Press, // on a layer: a click selects; a drag moves it only if it's a frame
	Frames, // moving whole frames
	Resize,
	Marquee,
	Text_Select,
	Note_New, // the note tool: a click starts a note there, a drag gives it a width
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
	link:            string, // a click without a drag opens this
	resized_rect:    [4]f64, // a resized frame's rect
}

gesture_arena: virtual.Arena

gesture: Gesture
DRAG_SLOP :: 3

// A shorter drag with the note tool is a click.
@(private = "file")
NOTE_DRAG_MIN :: 24

PINCH_WHEEL_PX :: 600
ZOOM_FIT_MARGIN :: 128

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
	if len(app.selection) > 0 do return app.selection[0]

	return ""
}

// The canvas's input this frame: a dui region under the title bar, below every panel.
canvas: dui.Region
canvas_node_idx: i32

@(private = "file")
Canvas_Paint :: struct {
	mark: u64,
}

@(private = "file")
canvas_paint: Canvas_Paint

canvas_region :: proc() {
	ui := dui_host.ui
	top: f32 = TITLE_H

	box := dui.Box {
		position = .Absolute,
		offset = {0, top},
		width = dui.fixed(platform.state.w),
		height = dui.fixed(max(platform.state.h - top, 1)),
		focusable = true,
		// A focus look of its own keeps the focus ring off the canvas.
		focus = {opacity = 1},
		label = "Canvas",
	}
	// The canvas draws under the title bar too, which keeps moving the window, so the drawing
	// takes no pointer.
	drawn := dui.Box {
		position = .Absolute,
		width    = dui.fixed(platform.state.w),
		height   = dui.fixed(platform.state.h),
	}
	dui.gpu_box(ui, drawn, canvas_prepare, &canvas_paint)
	canvas = dui.region(ui, box)
	canvas_node_idx = ui.last_node
	canvas_wheel_through_controls()

	// Keys go to the canvas whenever no dui control has them.
	if ui.focus == 0 && !dui_layer_open() {
		dui.focus(ui, canvas.id, prevent_scroll = true)
		canvas.focused = ui.focus == canvas.id
	}
}

// Designobo's renderer draws the scene, its labels, highlights and arrows into the region's
// texture, unless that would draw what the texture already holds.
@(private = "file")
canvas_prepare :: proc(gpu: ^dui.Gpu_Region, paint: ^Canvas_Paint) -> (again: bool) {
	prof.zone("canvas")
	origin := [2]f32{gpu.rect_px.x, gpu.rect_px.y}
	render.draw_begin(gpu.handle, origin, render.state.background)
	render.scene_push()
	draw_board_arrows()

	mark, settled := render.draw_mark()
	if settled && !gpu.fresh && mark == paint.mark {
		render.draw_skip()
		return false
	}
	paint.mark = mark
	render.draw_end()
	return render.state.more_frames
}

canvas_mouse :: proc() -> [2]f32 {
	// Through dui, so every pointer move runs a frame: the canvas's hover follows the pointer.
	return dui.pointer_pos(dui_host.ui)
}

canvas_down :: proc(button: dui.Mouse_Button) -> bool {
	return canvas.held[button] && !canvas.went_up[button]
}

canvas_input :: proc() {
	mouse := canvas_mouse()
	inside := canvas.hovered
	if color_picker_eyedrop(canvas.went_down[.Left], mouse) {
		return
	}

	sync_around()
	render.state.editor.measure = inside && canvas.mods == {.Alt} && !render.state.text_edit.active

	// Wheel pans, cmd/ctrl+wheel and pinch zoom at the pointer.
	if canvas.wheel != {} {
		if .Cmd in canvas.mods || .Ctrl in canvas.mods {
			wheel_zoom(-f64(canvas.wheel.y), mouse)
		} else {
			camera_smooth = {}
			camera_glide.active = false
			render.camera_pan_by(f64(canvas.wheel.x), f64(canvas.wheel.y))
			app.camera_moved_at = now()
		}
	}
	if canvas.zoom > 0 && canvas.zoom != 1 {
		wheel_zoom(-PINCH_WHEEL_PX * math.ln(f64(canvas.zoom)), mouse)
	}

	switch gesture.kind {
	case .None:
		if canvas.went_down[.Right] && app.tool == .Move {
			canvas_menu(mouse)
		}
		if inside {
			canvas_press()
		}

	case .Pan:
		render.state.camera.x =
			gesture.camera.x - f64(mouse.x - gesture.start.x) / render.state.camera.zoom
		render.state.camera.y =
			gesture.camera.y - f64(mouse.y - gesture.start.y) / render.state.camera.zoom
		render.state.dirty = true
		app.camera_moved_at = now()
		set_cursor(.Grabbing)
		pan_sample(mouse)

		if !canvas_down(.Left) && !canvas_down(.Middle) {
			gesture_reset()
			coast_start()
		}

	case .Press:
		if dist(mouse, gesture.start) > DRAG_SLOP {
			start_drag()
		} else if canvas.went_up[.Left] {
			if gesture.select_on_click != "" {
				select_only(gesture.select_on_click)
			} else if gesture.deselect {
				clear_selection()
			}

			link := strings.clone(gesture.link, tick_alloc())
			gesture_reset()
			if link != "" {
				click_spent = true
				link_open(link)
			}
		}

	case .Frames:
		dx := f64(mouse.x - gesture.start.x) / render.state.camera.zoom
		dy := f64(mouse.y - gesture.start.y) / render.state.camera.zoom
		start_rect := gesture.start_rect
		wanted_rect := [4]f64{start_rect[0] + dx, start_rect[1] + dy, start_rect[2], start_rect[3]}

		snapped_rect := wanted_rect
		if .Cmd in canvas.mods {
			_ = render.snap_rect(gesture.node, {}, {}, 0)
		} else {
			snapped_rect = render.snap_rect(gesture.node, wanted_rect, {.Move}, SNAP_PX)
		}
		gesture.offset = {
			math.round(snapped_rect[0] - start_rect[0]),
			math.round(snapped_rect[1] - start_rect[1]),
		}

		for id, i in gesture.ids {
			origin := gesture.origins[i]
			render.move_frame(id, origin.x + gesture.offset.x, origin.y + gesture.offset.y)
		}
		set_cursor(.Default)

		cancel := dui.key_pressed(dui_host.ui, .Escape)
		if canvas.went_up[.Left] || cancel {
			for id, i in gesture.ids {
				origin := gesture.origins[i]
				render.move_frame(id, origin.x, origin.y)
			}

			if !cancel {
				tx_begin()
				move_frames_by(gesture.ids[:], gesture.offset.x, gesture.offset.y)
				bring_to_front(gesture.ids[:])
				adopt_into_sections(gesture.ids[:])
				tx_commit()
			}
			gesture_reset()
		}

	case .Resize:
		if !note_drag_step(mouse) do resize_to(mouse)
		set_cursor(handle_cursor(gesture.handle))

		cancelled := note_drag_cancelled()
		if canvas.went_up[.Left] || cancelled {
			if !note_drag_end(cancelled) do resize_end()
			gesture_reset()
		}

	case .Note_New:
		set_cursor(.Text)
		dragged := abs(mouse.x - gesture.start.x) >= NOTE_DRAG_MIN
		if dragged {
			render.marquee_set(gesture.start.x, gesture.start.y, mouse.x, mouse.y)
		} else {
			render.marquee_set(0, 0, 0, 0)
		}

		cancelled := dui.key_pressed(dui_host.ui, .Escape)
		if canvas.went_up[.Left] || cancelled {
			at := gesture.start
			width := 0.0
			if dragged {
				at.x = min(at.x, mouse.x)
				width = f64(abs(mouse.x - gesture.start.x)) / render.state.camera.zoom
			}

			render.marquee_set(0, 0, 0, 0)
			gesture_reset()
			if !cancelled do note_write(at, width)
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

		if canvas.went_up[.Left] {
			render.marquee_set(0, 0, 0, 0)
			gesture_reset()
		}

	case .Text_Select:
		set_cursor(.Text)
		render.text_edit_pointer(mouse.x, mouse.y, 0, true)
		if canvas.went_up[.Left] do gesture_reset()
	}

	if gesture.kind == .None && inside {
		hover_at(mouse)
	} else if !inside && gesture.kind == .None {
		render.set_highlight_ids(0, "")
	}

	if render.state.text_edit.active {
		text_edit_keys()
	} else if canvas.focused && !dui_layer_open() && !font_picker.open {
		canvas_keys()
	}
}

dist :: proc(a, b: [2]f32) -> f32 {
	dx := a.x - b.x
	dy := a.y - b.y
	return math.sqrt(dx * dx + dy * dy)
}

is_selected_in :: proc(list: []string, id: string) -> bool {
	for listed_id in list {
		if listed_id == id do return true
	}

	return false
}

hover_at :: proc(mouse: [2]f32) {
	if dui_space_held() || app.tool == .Hand {
		set_cursor(.Grab)
		render.set_highlight_ids(0, "")
		return
	}

	if app.tool == .Note {
		set_cursor(.Text)
		render.set_highlight_ids(0, "")
		return
	}

	pick_flags: render.Pick_Flags = {}
	if .Cmd in canvas.mods {
		pick_flags = {.Deep}
	}

	editing := render.state.text_edit.active
	if editing && render.text_edit_contains(f64(mouse.x), f64(mouse.y)) {
		set_cursor(.Text)
		on_link := .Cmd in canvas.mods && render.text_edit_link_at(mouse.x, mouse.y) != ""
		if on_link do set_cursor(.Pointer)
		render.set_highlight_ids(0, "")
		return
	}

	zone, handle, id := render.pick(f64(mouse.x), f64(mouse.y), first_selected(), pick_flags)
	if editing && zone != .Handle do zone = .None
	switch zone {
	case .Handle:
		set_cursor(handle_cursor(handle))
		render.set_highlight_ids(0, "")
	case .Node, .Label:
		set_cursor(.Default)
		frame := find_design(app.designs, frame_of_node(id))
		section := zone == .Node && is_root(id) && frame != nil && is_section(frame)
		render.set_highlight_ids(0, "" if section else id)
		if zone == .Node && canvas.mods == {} && link_at(mouse, id) != "" {
			set_cursor(.Pointer)
		}
	case .Body, .None:
		set_cursor(.Default)
		render.set_highlight_ids(0, "")
	}
}

// The last click opened a link or closed a picker, so a second one, of a double-click, does
// nothing: the view may have moved under it.
@(private = "file")
click_spent: bool

canvas_press :: proc() {
	mouse := canvas_mouse()
	mods := canvas.mods
	pressed := canvas.went_down[.Left]

	hand_press := pressed && (dui_space_held() || app.tool == .Hand)
	if canvas.went_down[.Middle] || hand_press {
		gesture.kind = .Pan
		gesture.start = mouse
		gesture.camera = render.state.camera
		camera_smooth = {}
		camera_glide.active = false
		pan.count = 0
		pan_sample(mouse)
		return
	}
	if !pressed do return

	after_spent := click_spent && platform.state.clicks >= 2
	click_spent = false
	if after_spent do return

	// A click outside an open picker only closes it: what it was picking for stays selected.
	if picker.target != .None || font_picker.open {
		color_picker_close()
		font_picker_close()
		click_spent = true
		return
	}

	// Clicks in the edited text move its caret; elsewhere they end editing.
	if render.state.text_edit.active {
		if render.text_edit_contains(f64(mouse.x), f64(mouse.y)) {
			link := ""
			if mods == {.Cmd} do link = render.text_edit_link_at(mouse.x, mouse.y)
			if link != "" {
				link_open(strings.clone(link, tick_alloc()))
				return
			}

			render.text_edit_pointer(mouse.x, mouse.y, i32(platform.state.clicks), .Shift in mods)
			gesture.kind = .Text_Select
			clock.caret_time = clock.time
			return
		}

		end_text_edit()
	}

	if app.tool == .Note {
		note_press(mouse)
		return
	}
	if platform.state.clicks == 2 && note_room_at(mouse) {
		note_write(mouse)
		return
	}

	if platform.state.clicks >= 2 && len(app.selection) > 0 {
		zone, _, picked_id := render.pick(f64(mouse.x), f64(mouse.y), first_selected(), {.Descend})
		picked_node := zone == .Node && picked_id != ""

		target := first_selected()
		if picked_node do target = picked_id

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
	if .Cmd in mods {
		pick_flags = {.Deep}
	}

	zone, handle, picked_id := render.pick(
		f64(mouse.x),
		f64(mouse.y),
		first_selected(),
		pick_flags,
	)
	gesture.start = mouse

	plain_press := zone != .Handle && .Shift not_in mods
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

	if zone == .Node && mods == {} {
		gesture.link = strings.clone(link_at(mouse, picked_id), gesture_alloc())
	}

	switch zone {
	case .Handle:
		gesture.kind = .Resize
		gesture.handle = handle
		gesture.node = strings.clone(picked_id, gesture_alloc())
		gesture.edges = handle_edges(handle)
		gesture.start_rect, _ = render.node_world_rect(picked_id)
		_ = note_drag_start(picked_id)

	case .Label, .Node:
		if .Shift in mods {
			toggle_selected(picked_id)
			if !is_selected(picked_id) do return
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
		if .Shift not_in mods do clear_selection()
		for selected_id in app.selection {
			append(&gesture.base_selection, strings.clone(selected_id, gesture_alloc()))
		}
		gesture.kind = .Marquee
	}
}

// note_press is a click with the note tool: a note's text is edited where it was clicked, and
// anywhere else a new note starts.
@(private = "file")
note_press :: proc(mouse: [2]f32) {
	zone, _, picked_id := render.pick(f64(mouse.x), f64(mouse.y), "", {.Deep})
	frame := find_design(app.designs, frame_of_node(picked_id))
	if zone != .Node || frame == nil || !is_note(frame) || !is_text(picked_id) {
		gesture.kind = .Note_New
		gesture.start = mouse
		return
	}

	app.tool = .Move
	id := strings.clone(picked_id, tick_alloc())
	select_only(id)
	begin_text_edit(id, false)
	render.text_edit_pointer(mouse.x, mouse.y, 1, false)
}

// note_room_at says whether a double-click at mouse is on the bare canvas or a section's, where it
// starts a note.
@(private = "file")
note_room_at :: proc(mouse: [2]f32) -> bool {
	if canvas.mods != {} do return false

	zone, _, picked_id := render.pick(f64(mouse.x), f64(mouse.y), first_selected(), {})
	if zone == .None do return true
	if zone != .Body && zone != .Node do return false

	frame := find_design(app.designs, frame_of_node(picked_id))
	return frame != nil && is_section(frame) && is_root(picked_id)
}

in_selection_box :: proc(mouse: [2]f32) -> bool {
	if len(app.selection) < 2 do return false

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
		if !is_root(id) do all_roots = false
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

	gesture_reset()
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
		if .Left in edges do x = snapped_right - w

		y := snapped_top
		if .Top in edges do y = snapped_bottom - h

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
			commit_frame_box(
				frame_id,
				resized_rect[0],
				resized_rect[1],
				resized_rect[2],
				resized_rect[3],
			)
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
	if !editable_text(id) {
		toast("This text is part of a component: edit it there, or make it a data-prop")
		return
	}

	render.layout_dirty_frames()
	text_session_begin()
	if !text_edit_start(id) {
		text_session_end()
		return
	}
	text_session.version = render.state.text_edit.version

	clock.caret_time = clock.time
	if select_all do render.text_edit_select_all()
	// Typed and composed text reaches the canvas while it has focus.
	if canvas.id != 0 {
		dui.focus(dui_host.ui, canvas.id, prevent_scroll = true)
	}
}

// Keys for the canvas, unless a text field or the edited text takes them.
canvas_keys :: proc() {
	event := canvas_key()
	if event == nil do return

	// The color picker and the theme's popovers, built after, close on Escape themselves.
	popover_shown := color_picker_shown() || (theme_tab_shown() && theme_editor.pop != .None)
	if event.key == .Escape && popover_shown do return

	event.handled = true
	if canvas_command(shortcut_command(shortcut_of_event(event^))) do return

	key := event.key
	mods := event.mods
	is_arrow := key == .Left || key == .Right || key == .Up || key == .Down
	plain_or_shift := mods == {} || mods == {.Shift}

	switch {
	case (key == .Backspace || key == .Delete) && mods == {}:
		delete_selection()

	case key == .Escape && mods == {}:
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

	case key == .Enter && mods == {}:
		if len(app.selection) == 1 {
			id := app.selection[0]
			frame := find_design(app.designs, frame_of_node(id))
			if frame != nil && is_note(frame) && read_design(app.designs, frame) {
				// A note of one text is that text.
				if text := note_only_text(frame); text != nil do id = strings.clone(text.id, tick_alloc())
				if id != app.selection[0] do select_only(id)
			}

			if is_text(id) {
				begin_text_edit(id, true)
			} else if render.node_children(id) > 0 {
				children_text := strings.clone(string(render.state.editor.out[:]), tick_alloc())
				child_ids := strings.split(children_text, "\n", tick_alloc())
				select_only(..child_ids)
			}
		}
	case key == .Z && mods == {.Cmd}:
		undo()
	case key == .Z && mods == {.Cmd, .Shift}:
		redo()
	case key == .C && mods == {.Cmd}:
		copy_selection()
		show_copied()
	case key == .X && mods == {.Cmd}:
		cut_selection()
	case key == .V && mods == {.Cmd}:
		paste()

	case key == .A && mods == {.Cmd}:
		ids := make([dynamic]string, tick_alloc())
		for frame in app.frames {
			append(&ids, frame_key(frame.id))
		}
		select_only(..ids[:])

	case key == .Tab && plain_or_shift:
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
		if key == .Left {
			dx = -step
		} else if key == .Right {
			dx = step
		}

		dy: f64 = 0
		if key == .Up {
			dy = -step
		} else if key == .Down {
			dy = step
		}

		nudge(dx, dy)
	case:
		event.handled = false
	}
}

// Runs command if it's one of the canvas's own.
canvas_command :: proc(command: Command) -> bool {
	#partial switch command {
	case .Move_Tool:
		app.tool = .Move
	case .Hand_Tool:
		app.tool = .Hand
	case .Note_Tool:
		app.tool = .Note
	case .Focus:
		set_focus(!app.focus)
	case .Sidebar:
		toggle_sidebar()
	case .Zoom_In:
		zoom_center(ZOOM_STEP)
	case .Zoom_Out:
		zoom_center(1 / ZOOM_STEP)
	case .Zoom_Fit:
		fit_view()
	case .Zoom_Selection:
		zoom_to_selection()
	case .Zoom_100:
		zoom_center(1 / render.state.camera.zoom)
	case .Duplicate:
		duplicate_selection()
	case:
		return false
	}

	return true
}

nudge :: proc(dx, dy: f64) {
	if len(app.selection) == 0 do return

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
	target := cam_target()
	render.camera_set_view(target.x, target.y, target.z)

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
	if fit_zoom < zoom do zoom = fit_zoom

	before := cam_now()
	view_x := rect[0] + rect[2] / 2 - f64(canvas.x + canvas.w / 2) / zoom
	view_y := rect[1] + rect[3] / 2 - f64(canvas.y + canvas.h / 2) / zoom
	render.camera_set_view(view_x, view_y, zoom)

	glide_from(before, FIT_GLIDE_S)
	app.camera_moved_at = now()
}

zoom_to_selection :: proc() {
	if len(app.selection) == 0 {
		fit_view()
		return
	}

	zoom_to_nodes(app.selection[:])
}

zoom_to_nodes :: proc(ids: []string, max_zoom: f64 = render.MAX_ZOOM) {
	min_x := max(f64)
	min_y := max(f64)
	max_x := -max(f64)
	max_y := -max(f64)

	for id in ids {
		rect := render.node_world_rect(id) or_continue

		min_x = min(min_x, rect[0])
		min_y = min(min_y, rect[1])
		max_x = max(max_x, rect[0] + rect[2])
		max_y = max(max_y, rect[1] + rect[3])
	}

	if max_x <= min_x do return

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

cam_headed :: proc() -> render.Camera {
	camera := render.state.camera
	if camera_smooth.zooming {
		zoom := camera_smooth.target_zoom
		anchor := camera_smooth.zoom_anchor
		x := camera.x + f64(anchor.x) / camera.zoom - f64(anchor.x) / zoom
		y := camera.y + f64(anchor.y) / camera.zoom - f64(anchor.y) / zoom
		return {x, y, zoom}
	}

	if camera_glide.active {
		return {camera_glide.to.x, camera_glide.to.y, camera_glide.to.z}
	}

	return {}
}

// Where the camera is headed: moves made during a glide add to its end.
cam_target :: proc() -> [3]f64 {
	if camera_glide.active do return camera_glide.to

	return cam_now()
}

// Puts the camera back where it was before a move, and glides to where the move left it.
glide_from :: proc(before: [3]f64, duration: f64 = CAM_GLIDE_S) {
	camera_smooth = {}
	target := cam_now()
	if target == before do return

	render.camera_set_view(before.x, before.y, before.z)
	camera_glide = {
		active      = true,
		from        = before,
		to          = target,
		last_camera = cam_now(),
		start_time  = now(),
		duration    = duration,
	}

	clock.animating = true
}

// Runs before the canvas takes input. A camera moved by anything else (a drag, a trackpad) ends it.
cam_glide_step :: proc() {
	cam_smooth_step()

	glide := &camera_glide
	if !glide.active do return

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

	next_camera := [3]f64 {
		from.x + (to.x - from.x) * pan_fraction,
		from.y + (to.y - from.y) * pan_fraction,
		zoom,
	}
	render.camera_set_view(next_camera.x, next_camera.y, next_camera.z)
	glide.last_camera = cam_now()

	if progress >= 1 {
		glide.active = false
	} else {
		clock.animating = true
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
	clock.animating = true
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
		if speed < COAST_STOP_SPEED do smooth.coasting = false
	}

	smooth.last_camera = cam_now()
	if smooth.zooming || smooth.coasting {
		clock.animating = true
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
	if count < 2 do return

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
	if speed < COAST_START_SPEED do return

	velocity *= min(1, COAST_MAX_SPEED / speed)

	camera_smooth = {
		coasting    = true,
		velocity    = velocity,
		last_time   = current_time,
		last_camera = cam_now(),
	}
	clock.animating = true
}

CARET_BLINK_S :: 1.0
CARET_ON_S :: 0.6
CARET_WAKE_S :: 0.25

// Puts text at the caret, as much of it as a text node has room for.
type_text :: proc(text: string, typed := false) {
	text := dui.clean_text(text, tick_alloc())
	edit := &render.state.text_edit
	room := design.MAX_TEXT_BYTES - len(edit.text) + abs(edit.caret - edit.anchor)
	fits := len(text)
	if fits > room {
		toast(tprintf("A text holds at most %d KB", design.MAX_TEXT_BYTES >> 10))
		fits = max(room, 0)
		for fits > 0 && !utf8.rune_start(text[fits]) {
			fits -= 1
		}
	}

	if fits > 0 {
		render.text_edit_insert(text[:fits], typed)
	}
}

text_edit_keys :: proc() {
	ui := dui_host.ui
	text, selection, marked, caret := render.text_edit_ime()
	composing := marked[0] != marked[1]
	if canvas.focused && !dui_layer_open() && !composing {
		event := canvas_key()
		if event != nil && text_edit_key(event) {
			event.handled = true
			clock.caret_time = clock.time
			text, selection, marked, caret = render.text_edit_ime()
		}
	}

	// Typed, composed and committed text from the IME, which shows its window at the caret.
	input := dui.Text_Input {
		text      = text,
		selection = selection,
		marked    = marked,
		caret     = {caret.x - canvas.rect.x, caret.y - canvas.rect.y, caret.w, caret.h},
	}
	// Once a shortcut has put other characters than the typed ones, later ranges are off.
	ranges_hold := true
	bracket_typed := false
	for edit in dui.region_text_input(ui, canvas, input) {
		switch edit.kind {
		case .Insert:
			if ranges_hold do render.text_edit_select(edit.range[0], edit.range[1])
			type_text(edit.text, typed = true)
			bracket_typed = strings.has_suffix(edit.text, "[")
			ranges_hold &&= render.state.text_edit.caret == edit.range[0] + len(edit.text)
		case .Mark:
			_ = render.text_edit_mark(edit)
		case .Unmark:
			render.text_edit_unmark()
		}
		clock.caret_time = clock.time
	}

	if gesture.kind == .Text_Select {
		clock.caret_time = clock.time
	}

	if bracket_typed do link_pick_typed()
	text_session_step()

	// Scripted runs keep the caret on, so idle settles and shots are the same each time.
	if ui.system.caret_blink == 0 || dui.scripted(ui) {
		render.text_edit_blink(true)
		return
	}
	blink_phase := math.mod(clock.time - clock.caret_time, CARET_BLINK_S)
	render.text_edit_blink(blink_phase < CARET_ON_S)
	wake_in(CARET_WAKE_S)
}

// A key for the edited text; false when it isn't one.
text_edit_key :: proc(event: ^dui.Event) -> bool {
	key := event.key
	mods := event.mods
	shift := b32(.Shift in mods)
	move_mods := mods - {.Shift}
	switch {
	case key == .Escape:
		id := strings.clone(string(render.state.text_edit.id[:]), tick_alloc())
		end_text_edit()
		select_only(id)
		prune_selection()
	case key == .Enter && (mods == {} || mods == {.Shift}):
		if len(render.state.text_edit.text) >= design.MAX_TEXT_BYTES {
			type_text("\n")
		} else {
			render.text_edit_newline(plain = mods == {.Shift})
		}
	case key == .Enter && mods == {.Cmd}:
		end_text_edit()
	case key == .Backspace:
		deletion := render.Te_Delete.Back
		if move_mods == {.Alt} {
			deletion = .Word_Back
		} else if move_mods == {.Cmd} {
			deletion = .Line_Back
		}
		render.text_edit_delete(deletion)
	case key == .Delete:
		deletion := render.Te_Delete.Forward
		if move_mods == {.Alt} {
			deletion = .Word_Forward
		}
		render.text_edit_delete(deletion)
	case key == .Left:
		movement := render.Te_Move.Left
		if move_mods == {.Alt} {
			movement = .Word_Left
		} else if move_mods == {.Cmd} {
			movement = .Line_Start
		}
		render.text_edit_move(movement, shift)
	case key == .Right:
		movement := render.Te_Move.Right
		if move_mods == {.Alt} {
			movement = .Word_Right
		} else if move_mods == {.Cmd} {
			movement = .Line_End
		}
		render.text_edit_move(movement, shift)
	case key == .Up:
		movement := render.Te_Move.Up
		if move_mods == {.Cmd} {
			movement = .Text_Start
		}
		render.text_edit_move(movement, shift)
	case key == .Down:
		movement := render.Te_Move.Down
		if move_mods == {.Cmd} {
			movement = .Text_End
		}
		render.text_edit_move(movement, shift)
	case key == .A && mods == {.Cmd}:
		render.text_edit_select_all()

	case key == .C && mods == {.Cmd}:
		selection_len := render.text_edit_selection()
		clipboard_set(string(render.state.editor.out[:selection_len]))

	case key == .X && mods == {.Cmd}:
		selection_len := render.text_edit_selection()
		clipboard_set(string(render.state.editor.out[:selection_len]))
		render.text_edit_delete(.Back)

	case key == .V && mods == {.Cmd}:
		pasted := clipboard_get(tick_alloc())
		if !link_paste(pasted) do type_text(pasted)

	case key == .Z && mods == {.Cmd}:
		render.text_edit_undo()
	case key == .Z && mods == {.Cmd, .Shift}:
		render.text_edit_redo()
	case key == .B && mods == {.Cmd}:
		render.text_edit_mark_toggle(.Bold)
	case key == .I && mods == {.Cmd}:
		render.text_edit_mark_toggle(.Italic)
	case key == .U && mods == {.Cmd, .Shift}:
		link_pick_selection()
	case key == .N0 && mods == {.Cmd, .Alt}:
		render.text_edit_heading(0)
	case key == .N1 && mods == {.Cmd, .Alt}:
		render.text_edit_heading(1)
	case key == .N2 && mods == {.Cmd, .Alt}:
		render.text_edit_heading(2)
	case key == .N3 && mods == {.Cmd, .Alt}:
		render.text_edit_heading(3)
	case key == .N7 && mods == {.Cmd, .Shift}:
		render.text_edit_list(ordered = true)
	case key == .N8 && mods == {.Cmd, .Shift}:
		render.text_edit_list(ordered = false)
	case:
		return false
	}
	return true
}

// The key pressed this frame that nothing took yet.
canvas_key :: proc() -> ^dui.Event {
	for &event in dui_host.ui.events {
		if event.kind == .Key && !event.handled {
			return &event
		}
	}
	return nil
}
