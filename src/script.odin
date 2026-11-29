package designobo

import "app:platform"
import "app:render"
import "core:c/libc"
import "core:fmt"
import "core:hash"
import "core:image"
import "core:image/png"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:time"
import "libs:dui"

// Designobo's own steps for dui's script harness: $DESIGNOBO_DO holds steps, ; apart, or
// `designobo ctl` sends them to a running app. dui's steps (click, drag:A>B, type, key, wheel,
// notch, cmdwheel, zoom, glide, wait, idle, wait-real, record, caption...) work too; a point is
// x,y or @T. Designobo's steps:
//
//   snapshot                 list what's on screen to aim at: e1 button "Focus" 1392,28
//   see:@T  see:!@T          fail unless T is on screen (or isn't)
//   shot:path.png            save the next frame (path.tif: uncompressed RGBA, much quicker)
//   shotsize:WxH             the next shot resampled to that size
//   record-real:path.mp4     every frame as it happened, in real time, each one in path.log
//   record-real-stop
//   home  open:name  page:name  visit:name  select:id,id  tool:move|hand  frame:name  fit
//   pan:dx,dy[,ms]           glide the canvas by wheeling at the pointer
//   cam:u,v,zoom             centre the canvas on a point of the page's bounds (0..1), at a zoom
//   camfit:u,v,k             the same at k times the zoom that fits the page
//   camon:n,zoom             centre the canvas on the page's nth screen, at a zoom
//   focus-mode:on|off  status  layers  memory  quit
//   bare:ID[,X,Y,W,H]  board:PAGE  boardfit[:IDS]  boxes:path  issues:path  rects:path
//
// T is a target from the snapshot: @e12 (its ref), @Focus (a label, exact, then its start, then
// anywhere in it), @layer:Headline (a role too), @Nav item#2 (the second). A step aiming at a
// target waits for the screen to settle first; a failed step drops the steps after it.

Script :: struct {
	shot:              string,
	shot_mem:          Swap,
	shot_size:         [2]u32,
	snapshot_refs:     [dynamic]Ref, // the last snapshot's, e1 first
	snapshot_refs_mem: Swap,
	record:            ^libc.FILE,
	record_w:          u32,
	record_h:          u32,
	record_frames:     int,
	record_sunk:       int,
	record_start_ms:   f64,
	record_wall_ms:    f64,
	record_path:       string,
	record_mem:        Swap,
	record_log:        ^libc.FILE,
}

script: Script

Ref :: struct {
	id:    u64,
	role:  string,
	label: string,
}

@(private = "file")
OPEN_IDLE_MAX_S :: 60

@(private = "file")
SNAPSHOT_LABEL_MAX :: 60

@(private = "file")
PAN_FPS :: 30

script_init :: proc() {
	@(static) steps := [?]dui.Script_Step {
		{"shot", step_shot},
		{"shotsize", step_shotsize},
		{"snapshot", step_snapshot},
		{"see", step_see},
		{"status", step_status},
		{"focus-mode", step_focus_mode},
		{"memory", step_memory},
		{"layers", step_layers},
		{"home", step_home},
		{"open", step_open},
		{"page", step_page},
		{"visit", step_visit},
		{"select", step_select},
		{"tool", step_tool},
		{"frame", step_frame},
		{"fit", step_fit},
		{"cam", step_cam},
		{"camfit", step_camfit},
		{"camon", step_camon},
		{"pan", step_pan},
		{"bare", step_bare},
		{"board", step_board},
		{"boardfit", step_boardfit},
		{"boxes", step_boxes},
		{"issues", step_issues},
		{"rects", step_rects},
		{"record-real", step_record_real},
		{"record-real-stop", step_record_real_stop},
		{"quit", step_quit},
	}
	hooks := dui.Script_Hooks {
		steps     = steps[:],
		busy      = script_busy,
		find      = script_find,
		on_step   = script_on_step,
		print     = script_print,
		fail_fast = true,
		aim_wait  = 2,
		idle_max  = 15,
	}
	if control_wanted() {
		hooks.done = control_done
	}
	dui.script_extend(hooks)
}

// Prints a line: to a script's output in a scripted run, else stdout.
say :: proc(format: string, args: ..any) {
	if dui_host.ctx != nil && dui.scripted(dui_host.ctx) {
		dui.script_say(dui_host.ctx, format, ..args)
	} else {
		fmt.printfln(format, ..args)
	}
	log_line(format, ..args)
}

// Fails the step: a FAIL line, and the steps after it are dropped.
fail :: proc(format: string, args: ..any) {
	dui.script_fail(dui_host.ctx, format, ..args)
}

@(private = "file")
script_busy :: proc(ctx: ^dui.Context, _: rawptr) -> bool {
	return(
		render.pending_loads() > 0 ||
		render.state.more_frames ||
		clock.busy ||
		len(render.host.font_requests) > 0 ||
		fonts_pending() \
	)
}

// Each step goes to the trace and the real-time recording's log.
@(private = "file")
script_on_step :: proc(_: ^dui.Context, _: rawptr, index: int, step: string) {
	trace_step(index + 1, step)
	log_line("> %s", step)
}

@(private = "file")
script_find :: proc(_: ^dui.Context, _: rawptr, spec: string) -> (dui.Rect, bool) {
	found, ok := find_target(spec)
	return {found.rect.x, found.rect.y, found.rect.w, found.rect.h}, ok
}

@(private = "file")
parse_numbers :: proc(text: string) -> [dynamic]f32 {
	out := make([dynamic]f32, tick_alloc())
	for part in strings.split(text, ",", tick_alloc()) {
		number, _ := strconv.parse_f32(strings.trim_space(part))
		append(&out, number)
	}

	return out
}

// Asks for the next frame's pixels, then saves them once they're back a frame or two later.
@(private = "file")
step_shot :: proc(ctx: ^dui.Context, arg: string, _: rawptr) -> dui.Script_Result {
	if script.shot == "" {
		script.shot = swap_clone(&script.shot_mem, arg)
		render.host.pixels = nil
		render.host.capture = true
		ctx.repaint = true
		return .Again
	}
	if render.host.pixels == nil {
		ctx.repaint = true
		return .Again
	}

	pixels := render.host.pixels
	w := render.host.pixels_w
	h := render.host.pixels_h
	if script.shot_size != {} && script.shot_size != {w, h} {
		pixels = resample(pixels, w, h, script.shot_size.x, script.shot_size.y)
		w, h = script.shot_size.x, script.shot_size.y
	}
	script.shot_size = {}

	if strings.has_suffix(script.shot, ".tif") {
		save_tiff(script.shot, pixels, w, h)
	} else {
		save_png(script.shot, pixels, w, h)
	}

	say("shot %s (%dx%d)", script.shot, w, h)
	script.shot = ""
	render.host.pixels = nil
	return .Next
}

@(private = "file")
step_shotsize :: proc(_: ^dui.Context, arg: string, _: rawptr) -> dui.Script_Result {
	width, _, height := strings.partition(arg, "x")
	w, _ := strconv.parse_int(width)
	h, _ := strconv.parse_int(height)
	if height != "" {
		script.shot_size = {u32(max(w, 1)), u32(max(h, 1))}
	}
	return .Next
}

@(private = "file")
step_snapshot :: proc(_: ^dui.Context, _: string, _: rawptr) -> dui.Script_Result {
	say_snapshot()
	return .Next
}

@(private = "file")
step_see :: proc(_: ^dui.Context, arg: string, _: rawptr) -> dui.Script_Result {
	absent := strings.has_prefix(arg, "!")
	spec := strings.trim_prefix(strings.trim_prefix(arg, "!"), "@")
	found, ok := find_target(spec)
	if absent && ok {
		fail("%s %q is on screen", found.role, found.label)
	} else if !absent && !ok {
		fail("nothing on screen matches %q", spec)
	}
	return .Next
}

@(private = "file")
step_status :: proc(_: ^dui.Context, _: string, _: rawptr) -> dui.Script_Result {
	say_state()
	return .Next
}

@(private = "file")
step_focus_mode :: proc(_: ^dui.Context, arg: string, _: rawptr) -> dui.Script_Result {
	set_focus(arg != "off")
	return .Next
}

@(private = "file")
step_memory :: proc(_: ^dui.Context, _: string, _: rawptr) -> dui.Script_Result {
	say_memory()
	return .Next
}

@(private = "file")
step_layers :: proc(_: ^dui.Context, _: string, _: rawptr) -> dui.Script_Result {
	for listed_frame in app.frames {
		key := frame_key(listed_frame.id)
		say("%s %q at %.0f,%.0f", key, listed_frame.name, listed_frame.x, listed_frame.y)

		if row_count := render.layer_rows(key); row_count > 0 {
			rows := strings.clone(string(render.state.editor.out[:]), tick_alloc())
			for line in strings.split_lines(rows, tick_alloc()) {
				parts := strings.split(line, "\t", tick_alloc())
				depth, _ := strconv.parse_int(parts[3])
				indent := strings.repeat("  ", depth, tick_alloc())
				say("%s%s %q (%s)", indent, parts[0], parts[1], parts[2])
			}
		}
	}
	return .Next
}

@(private = "file")
step_home :: proc(_: ^dui.Context, _: string, _: rawptr) -> dui.Script_Result {
	open_dashboard()
	return .Next
}

@(private = "file")
step_open :: proc(ctx: ^dui.Context, arg: string, _: rawptr) -> dui.Script_Result {
	index := find_named(app.projects[:], arg)
	if index < 0 {
		if app.screen != .Dashboard {
			open_dashboard()
		}
		index = find_named(app.projects[:], arg)
	}

	if index < 0 {
		say("no project %q", arg)
	} else {
		open_project(app.projects[index].id)
		dui.script_later(ctx, tprintf("idle:%d", OPEN_IDLE_MAX_S))
	}
	return .Next
}

@(private = "file")
step_page :: proc(ctx: ^dui.Context, arg: string, _: rawptr) -> dui.Script_Result {
	if visit_page(arg) {
		dui.script_later(ctx, tprintf("idle:%d", OPEN_IDLE_MAX_S))
	}
	return .Next
}

// visit:name opens a page without waiting for it to settle.
@(private = "file")
step_visit :: proc(_: ^dui.Context, arg: string, _: rawptr) -> dui.Script_Result {
	visit_page(arg)
	return .Next
}

@(private = "file")
visit_page :: proc(name: string) -> bool {
	index := find_named(app.pages[:], name)
	if index < 0 {
		say("no page %q", name)
		return false
	}

	open_page(app.pages[index].id)
	return true
}

@(private = "file")
step_select :: proc(_: ^dui.Context, arg: string, _: rawptr) -> dui.Script_Result {
	select_only(..strings.split(arg, ",", tick_alloc()))
	return .Next
}

@(private = "file")
step_tool :: proc(_: ^dui.Context, arg: string, _: rawptr) -> dui.Script_Result {
	switch arg {
	case "move":
		app.tool = .Move
	case "hand":
		app.tool = .Hand
	}
	return .Next
}

// Selects the page's first frame whose name contains arg.
@(private = "file")
step_frame :: proc(_: ^dui.Context, arg: string, _: rawptr) -> dui.Script_Result {
	index := find_named(app.frames[:], arg)
	if index < 0 {
		say("no frame %q", arg)
	} else {
		select_only(frame_key(app.frames[index].id))
	}
	return .Next
}

@(private = "file")
step_fit :: proc(_: ^dui.Context, _: string, _: rawptr) -> dui.Script_Result {
	fit_view()
	return .Next
}

@(private = "file")
step_cam :: proc(_: ^dui.Context, arg: string, _: rawptr) -> dui.Script_Result {
	numbers := parse_numbers(arg)
	if len(numbers) == 3 {
		camera_on_page(numbers[0], numbers[1], numbers[2], false)
	}
	return .Next
}

@(private = "file")
step_camfit :: proc(_: ^dui.Context, arg: string, _: rawptr) -> dui.Script_Result {
	numbers := parse_numbers(arg)
	if len(numbers) == 3 {
		camera_on_page(numbers[0], numbers[1], numbers[2], true)
	}
	return .Next
}

@(private = "file")
step_camon :: proc(_: ^dui.Context, arg: string, _: rawptr) -> dui.Script_Result {
	numbers := parse_numbers(arg)
	if len(numbers) != 2 || len(app.frames) == 0 {
		return .Next
	}

	screen_index := clamp(int(numbers[0]), 0, len(app.frames) - 1)
	screen_frame := app.frames[screen_index]
	frame_box, ok := render.node_world_rect(frame_key(screen_frame.id))
	if !ok {
		return .Next
	}

	canvas := canvas_rect()
	zoom := f64(numbers[1])
	center_x := frame_box[0] + frame_box[2] / 2 - f64(canvas.x + canvas.w / 2) / zoom
	center_y := frame_box[1] + frame_box[3] / 2 - f64(canvas.y + canvas.h / 2) / zoom
	render.camera_set_view(center_x, center_y, zoom)

	camera_glide.active = false
	camera_smooth = {}
	return .Next
}

// pan:dx,dy[,ms] wheels at the pointer a frame at a time, as a trackpad glides.
@(private = "file")
step_pan :: proc(ctx: ^dui.Context, arg: string, _: rawptr) -> dui.Script_Result {
	numbers := parse_numbers(arg)
	if len(numbers) < 2 {
		fail("pan:%s wants dx,dy[,ms]", arg)
		return .Next
	}
	ms: f32 = 400
	if len(numbers) > 2 {
		ms = numbers[2]
	}

	at := platform_mouse()
	steps := max(int(ms / 1000 * PAN_FPS), 1)
	for _ in 0 ..< steps {
		if numbers[0] != 0 {
			dui.script_later(ctx, tprintf("hwheel:%v,%v|%v", at.x, at.y, numbers[0] / f32(steps)))
		}
		if numbers[1] != 0 {
			dui.script_later(ctx, tprintf("wheel:%v,%v|%v", at.x, at.y, numbers[1] / f32(steps)))
		}
	}
	return .Next
}

// bare:ID[,X,Y,W,H] draws frame ID alone, or that part of it, filling the window, for
// `designobo screenshot`.
@(private = "file")
step_bare :: proc(_: ^dui.Context, arg: string, _: rawptr) -> dui.Script_Result {
	parts := strings.split(arg, ",", tick_alloc())
	id, _ := strconv.parse_i64(parts[0])
	crop: Maybe([4]f64)
	if len(parts) == 5 {
		box: [4]f64
		for i in 0 ..< 4 {
			box[i], _ = strconv.parse_f64(parts[i + 1])
		}
		crop = box
	}
	if !open_bare(id, crop) {
		say("no frame %q", arg)
	}
	return .Next
}

@(private = "file")
step_board :: proc(_: ^dui.Context, arg: string, _: rawptr) -> dui.Script_Result {
	id, _ := strconv.parse_i64(arg)
	if !open_board(id) {
		say("no page %q", arg)
	}
	return .Next
}

@(private = "file")
step_boardfit :: proc(_: ^dui.Context, arg: string, _: rawptr) -> dui.Script_Result {
	board_fit(arg)
	return .Next
}

@(private = "file")
step_boxes :: proc(_: ^dui.Context, arg: string, _: rawptr) -> dui.Script_Result {
	if !board_boxes(arg) {
		say("can't write %s", arg)
	}
	return .Next
}

@(private = "file")
step_issues :: proc(_: ^dui.Context, arg: string, _: rawptr) -> dui.Script_Result {
	if !board_issues(arg) {
		say("can't write %s", arg)
	}
	return .Next
}

@(private = "file")
step_rects :: proc(_: ^dui.Context, arg: string, _: rawptr) -> dui.Script_Result {
	if !board_rects(arg) {
		say("can't write %s", arg)
	}
	return .Next
}

@(private = "file")
step_record_real :: proc(_: ^dui.Context, arg: string, _: rawptr) -> dui.Script_Result {
	record_start(arg)
	return .Next
}

@(private = "file")
step_record_real_stop :: proc(_: ^dui.Context, _: string, _: rawptr) -> dui.Script_Result {
	record_stop()
	return .Next
}

// Ends the script, and in a controlled run quits once the reply is sent.
@(private = "file")
step_quit :: proc(ctx: ^dui.Context, _: string, _: rawptr) -> dui.Script_Result {
	control.quit = true
	record_stop()
	dui.script_stop(ctx)
	return .Next
}

@(private = "file")
platform_mouse :: proc() -> [2]f32 {
	return dui_host.ctx.pointer.pos
}

// After each frame: a real-time recording takes the frame video_blit copied.
script_after_frame :: proc() {
	if script.record == nil {
		return
	}
	if dui_frame_size() != {script.record_w, script.record_h} {
		say("recording stopped: the window changed size")
		record_stop()
	} else if render.video_frame() {
		script.record_frames += 1
	}
}

// Writes a line to the real-time recording's log, stamped with its time in the video.
log_line :: proc(format: string, args: ..any) {
	if script.record_log == nil {
		return
	}

	line := fmt.tprintf(format, ..args)
	seconds := record_seconds()
	minutes := int(seconds) / 60
	stamp := fmt.tprintf("[%02d:%06.3f] %s\n", minutes, seconds - f64(minutes * 60), line)
	libc.fwrite(raw_data(stamp), 1, uint(len(stamp)), script.record_log)
	libc.fflush(script.record_log)
}

@(private = "file")
camera_on_page :: proc(u, v, zoom_value: f32, of_fit: bool) {
	if len(render.state.frames) == 0 {
		return
	}

	fit_view(glide = false)

	zoom := f64(zoom_value)
	if of_fit {
		zoom = render.state.camera.zoom * f64(zoom_value)
	}

	min_x := max(f64)
	min_y := max(f64)
	max_x := min(f64)
	max_y := min(f64)
	for &drawn_frame in render.state.frames {
		root_box := drawn_frame.nodes[0].box
		min_x = min(min_x, drawn_frame.x + f64(root_box.x))
		min_y = min(min_y, drawn_frame.y + f64(root_box.y))
		max_x = max(max_x, drawn_frame.x + f64(root_box.x + root_box.w))
		max_y = max(max_y, drawn_frame.y + f64(root_box.y + root_box.h))
	}

	canvas := canvas_rect()
	world_x := min_x + (max_x - min_x) * f64(u)
	world_y := min_y + (max_y - min_y) * f64(v)
	camera_x := world_x - f64(canvas.x + canvas.w / 2) / zoom
	camera_y := world_y - f64(canvas.y + canvas.h / 2) / zoom
	render.camera_set_view(camera_x, camera_y, zoom)

	camera_glide.active = false
	camera_smooth = {}
}

say_memory :: proc() {
	lines: [dynamic]render.Mem_Line
	memory_lines(&lines, tick_alloc())

	say("memory %-9s %-24s %10s %9s", "area", "what", "MB", "count")
	for line in lines {
		say(
			"memory %-9s %-24s %10.1f %9d",
			line.area,
			line.name,
			f64(line.bytes) / (1 << 20),
			line.count,
		)
	}
}

@(private = "file")
open_page_name :: proc() -> string {
	page_name := ""
	for page in app.pages {
		if page.id == app.page {
			page_name = page.name
		}
	}

	return page_name
}

say_state :: proc() {
	say("cursor %v", dui_host.ctx.out.cursor)
	license := license_ui.license
	say("license %v, machine %q, name %q", license_status(license), license.machine, license.name)

	switch app.screen {
	case .Dashboard:
		say("at dashboard, %d projects", len(app.projects))
		for project in app.projects {
			say("  project %d %q, %d frames", project.id, project.name, project.frames)
		}

		favorite_names := make([dynamic]string, tick_alloc())
		for favorite in dashboard_state.favorites {
			append(&favorite_names, favorite.name)
		}
		say("favorites: %s", strings.join(favorite_names[:], ", ", tick_alloc()))

		theme_names := make([dynamic]string, tick_alloc())
		for favorite in dashboard_state.theme_favorites {
			append(&theme_names, favorite.name)
		}
		say("theme favorites: %s", strings.join(theme_names[:], ", ", tick_alloc()))

	case .Welcome:
		say("at welcome, step %v", onboarding.step)

	case .Editor:
		say(
			"at project %q, page %q (%d pages), %d frames, tool %v",
			app.project.name,
			open_page_name(),
			len(app.pages),
			len(app.frames),
			app.tool,
		)

		say(
			"camera %.1f,%.1f zoom %.3f",
			render.state.camera.x,
			render.state.camera.y,
			render.state.camera.zoom,
		)
		say("selection: %s", strings.join(app.selection[:], ", ", tick_alloc()))
		for id in app.selection {
			box := render.node_world_rect(id) or_continue
			say("  %s at %.0f,%.0f size %.0fx%.0f", id, box[0], box[1], box[2], box[3])
		}

		if render.state.text_edit.active {
			text_len := render.text_edit_state()
			edited_text := string(render.state.editor.out[:text_len])
			last_line_start := strings.last_index_byte(edited_text, '\n') + 1
			say(
				"editing text of %s: %q",
				string(render.state.text_edit.id[:]),
				edited_text[last_line_start:],
			)
		}

		say("undo %d, redo %d", len(app.undo), len(app.redo))
		say("focus %v", app.focus)
	}

	say("history: %d back, %d forward", len(nav.back), len(nav.forward))

	say(
		"window %.0fx%.0f points at %.1fx; pending loads %d; last frame %d instances, %d draws",
		platform.state.w,
		platform.state.h,
		platform.state.density,
		render.pending_loads(),
		render.state.stats.instances,
		render.state.stats.draw_calls,
	)

	if app.toast != "" && now() - app.toast_shown_at < 3 {
		say("toast %q", app.toast)
	}
}

// --- Targets: what a script aims at, the way a person reads the screen rather than coordinates.

Target :: struct {
	id:    u64,
	rect:  Rect,
	role:  string,
	label: string,
}

// Everything on screen to aim at now: the chrome's named controls, the page's frames, and the
// layers of the frames holding the selection, where no chrome covers them.
screen_targets :: proc() -> [dynamic]Target {
	out := make([dynamic]Target, tick_alloc())
	dui_targets(&out)
	if dui_modal() {
		return out
	}

	if app.screen != .Editor || app.bare {
		return out
	}

	view := canvas_rect()

	for listed_frame in app.frames {
		key := frame_key(listed_frame.id)
		visible := on_canvas(view, key) or_continue
		frame_target := Target {
			id    = target_id(key),
			rect  = visible,
			role  = "frame",
			label = listed_frame.name,
		}
		append(&out, frame_target)
	}

	seen := make(map[i64]bool, allocator = tick_alloc())
	for selected_id in app.selection {
		frame_id := frame_of_node(selected_id)
		if frame_id == 0 || seen[frame_id] {
			continue
		}

		seen[frame_id] = true
		key := frame_key(frame_id)
		if render.layer_rows(key) == 0 {
			continue
		}

		rows := strings.clone(string(render.state.editor.out[:]), tick_alloc())
		for line in strings.split_lines(rows, tick_alloc()) {
			parts := strings.split(line, "\t", tick_alloc())
			if len(parts) < 3 || parts[0] == key {
				continue
			}

			label := parts[2]
			if parts[1] != "" {
				label = parts[1]
			}

			visible := on_canvas(view, parts[0]) or_continue
			node_target := Target {
				id    = target_id(parts[0]),
				rect  = visible,
				role  = "node",
				label = label,
			}
			append(&out, node_target)
		}
	}

	return out
}

@(private = "file")
target_id :: proc(key: string) -> u64 {
	return hash.fnv64a(transmute([]u8)key) | 1
}

@(private = "file")
center :: proc(rect: Rect) -> [2]f32 {
	return {rect.x + rect.w / 2, rect.y + rect.h / 2}
}

// Node id's part of the canvas that shows, in window points.
@(private = "file")
on_canvas :: proc(view: Rect, id: string) -> (Rect, bool) {
	world_box, ok := render.node_world_rect(id)
	if !ok {
		return {}, false
	}

	top_left := screen_of(world_box[0], world_box[1])
	zoom := f32(render.state.camera.zoom)
	left := max(top_left.x, view.x)
	top := max(top_left.y, view.y)
	right := min(top_left.x + f32(world_box[2]) * zoom, view.x + view.w)
	bottom := min(top_left.y + f32(world_box[3]) * zoom, view.y + view.h)

	visible := Rect{left, top, right - left, bottom - top}

	too_small := visible.w < 2 || visible.h < 2
	if too_small || dui_covers(visible) {
		return {}, false
	}

	return visible, true
}

find_target :: proc(spec: string) -> (Target, bool) {
	targets := screen_targets()

	if len(spec) > 1 && spec[0] == 'e' {
		if ref_number, ok := strconv.parse_int(spec[1:]); ok {
			if ref_number < 1 || ref_number > len(script.snapshot_refs) {
				return {}, false
			}

			ref := script.snapshot_refs[ref_number - 1]
			for target in targets {
				if target.id == ref.id {
					return target, true
				}
			}

			for target in targets {
				if target.role == ref.role && target.label == ref.label {
					return target, true
				}
			}

			return {}, false
		}
	}

	want := spec
	role := ""
	nth := 1

	if hash_at := strings.last_index_byte(want, '#'); hash_at > 0 {
		wanted_nth, ok := strconv.parse_int(want[hash_at + 1:])
		if ok && wanted_nth > 0 {
			want = want[:hash_at]
			nth = wanted_nth
		}
	}

	if colon_at := strings.index_byte(want, ':'); colon_at > 0 {
		for target in targets {
			if target.role == want[:colon_at] {
				role = want[:colon_at]
				want = want[colon_at + 1:]
				break
			}
		}
	}

	want = strings.to_lower(strings.trim_space(want), tick_alloc())

	// Exact labels first, then labels starting with it, then labels holding it.
	for rank in 0 ..< 3 {
		match_count := 0

		for target in targets {
			if role != "" && target.role != role {
				continue
			}

			lower_label := strings.to_lower(target.label, tick_alloc())
			hit: bool
			switch rank {
			case 0:
				hit = lower_label == want
			case 1:
				hit = strings.has_prefix(lower_label, want)
			case:
				hit = strings.contains(lower_label, want)
			}

			if !hit {
				continue
			}

			match_count += 1
			if match_count == nth {
				return target, true
			}
		}
	}

	return {}, false
}

say_snapshot :: proc() {
	switch app.screen {
	case .Dashboard:
		say("dashboard, %d projects", len(app.projects))
	case .Welcome:
		say("welcome, step %v", onboarding.step)
	case .Editor:
		say(
			"project %q, page %q, tool %v, selection: %s",
			app.project.name,
			open_page_name(),
			app.tool,
			strings.join(app.selection[:], ", ", tick_alloc()),
		)
	}

	targets := screen_targets()
	clear(&script.snapshot_refs)

	allocator := swap(&script.snapshot_refs_mem)
	for target in targets {
		ref := Ref {
			target.id,
			strings.clone(target.role, allocator),
			strings.clone(target.label, allocator),
		}
		append(&script.snapshot_refs, ref)

		target_center := center(target.rect)
		label := target.label
		if len(label) > SNAPSHOT_LABEL_MAX {
			label = tprintf("%s…", strings.trim_space(label[:SNAPSHOT_LABEL_MAX]))
		}

		focused := ""
		if dui.Id(target.id) == dui_host.ctx.focus {
			focused = " (typing)"
		}

		ref_number := len(script.snapshot_refs)
		say(
			"e%d %s %q %.0f,%.0f%s",
			ref_number,
			target.role,
			label,
			target_center.x,
			target_center.y,
			focused,
		)
	}
}

@(private = "file")
record_sink :: proc(pixels: []u8, at: u64, mouse: [3]f32) {
	if script.record == nil {
		return
	}

	libc.fwrite(raw_data(pixels), 1, uint(len(pixels)), script.record)
	log_line("frame %d at %.3f", script.record_sunk, f64(at) / 1e6 + script.record_wall_ms)
	script.record_sunk += 1
}

resample :: proc(pixels: []u8, from_w, from_h, w, h: u32) -> []u8 {
	scaled := make([]u8, int(w) * int(h) * 4, tick_alloc())
	step_x := f32(from_w) / f32(w)
	step_y := f32(from_h) / f32(h)
	taps_x := max(int(step_x), 1)
	taps_y := max(int(step_y), 1)

	for y in 0 ..< int(h) {
		for x in 0 ..< int(w) {
			sum: [4]f32
			for tap_y in 0 ..< taps_y {
				for tap_x in 0 ..< taps_x {
					source_x := (f32(x) + (f32(tap_x) + 0.5) / f32(taps_x)) * step_x - 0.5
					source_y := (f32(y) + (f32(tap_y) + 0.5) / f32(taps_y)) * step_y - 0.5
					x0 := clamp(int(source_x), 0, int(from_w) - 1)
					y0 := clamp(int(source_y), 0, int(from_h) - 1)
					x1 := min(x0 + 1, int(from_w) - 1)
					y1 := min(y0 + 1, int(from_h) - 1)
					fx := clamp(source_x - f32(x0), 0, 1)
					fy := clamp(source_y - f32(y0), 0, 1)
					for channel in 0 ..< 4 {
						top_left := f32(pixels[(y0 * int(from_w) + x0) * 4 + channel])
						top_right := f32(pixels[(y0 * int(from_w) + x1) * 4 + channel])
						bottom_left := f32(pixels[(y1 * int(from_w) + x0) * 4 + channel])
						bottom_right := f32(pixels[(y1 * int(from_w) + x1) * 4 + channel])
						top := top_left + (top_right - top_left) * fx
						bottom := bottom_left + (bottom_right - bottom_left) * fx
						sum[channel] += top + (bottom - top) * fy
					}
				}
			}

			taps := f32(taps_x * taps_y)
			for channel in 0 ..< 4 {
				scaled[(y * int(w) + x) * 4 + channel] = u8(
					clamp(sum[channel] / taps + 0.5, 0, 255),
				)
			}
		}
	}

	return scaled
}

save_png :: proc(path: string, pixels: []u8, w, h: u32) {
	if dir, _ := os.split_path(path); dir != "" {
		_ = os.make_directory_all(dir)
	}

	png_image := image.Image {
		width    = int(w),
		height   = int(h),
		channels = 4,
		depth    = 8,
	}

	png_image.pixels = make([dynamic]u8, len(pixels), tick_alloc())
	copy(png_image.pixels[:], pixels)

	for alpha_at := 3; alpha_at < len(pixels); alpha_at += 4 {
		png_image.pixels[alpha_at] = 255
	}

	if err := png.save_to_file(path, &png_image, level = .Fastest); err != nil {
		say("can't save %s: %v", path, err)
	}
}

save_tiff :: proc(path: string, pixels: []u8, w, h: u32) {
	if dir, _ := os.split_path(path); dir != "" {
		_ = os.make_directory_all(dir)
	}

	Entry :: struct #packed {
		tag, kind:    u16le,
		count, value: u32le,
	}
	Header :: struct #packed {
		order:   [2]u8,
		magic:   u16le,
		ifd:     u32le,
		count:   u16le,
		entries: [10]Entry,
		next:    u32le,
		bits:    [4]u16le,
	}

	pixels_offset := u32le(size_of(Header))
	header := Header {
		order   = {'I', 'I'},
		magic   = 42,
		ifd     = 8,
		count   = 10,
		entries = {
			{256, 4, 1, u32le(w)},
			{257, 4, 1, u32le(h)},
			{258, 3, 4, u32le(offset_of(Header, bits))},
			{259, 3, 1, 1},
			{262, 3, 1, 2},
			{273, 4, 1, pixels_offset},
			{277, 3, 1, 4},
			{278, 4, 1, u32le(h)},
			{279, 4, 1, u32le(len(pixels))},
			{338, 3, 1, 2},
		},
		bits    = {8, 8, 8, 8},
	}

	file_bytes := make([]u8, size_of(Header) + len(pixels), tick_alloc())
	header_bytes := (cast([^]u8)&header)[:size_of(Header)]
	copy(file_bytes, header_bytes)
	copy(file_bytes[size_of(Header):], pixels)

	for alpha_at := size_of(Header) + 3; alpha_at < len(file_bytes); alpha_at += 4 {
		file_bytes[alpha_at] = 255
	}

	if err := os.write_entire_file(path, file_bytes); err != nil {
		say("can't save %s: %v", path, err)
	}
}

record_start :: proc(path: string) {
	if script.record != nil {
		record_stop()
	}

	if render.video.on {
		say("can't record: the perf recorder is on")
		return
	}

	if dir, _ := os.split_path(path); dir != "" {
		_ = os.make_directory_all(dir)
	}

	script.record_sunk = 0
	script.record_start_ms = render.real_ms()
	script.record_wall_ms = f64(time.to_unix_nanoseconds(time.now())) / 1e6 - render.real_ms()
	fps := int(1000 / render.sched.period + 0.5)

	video_w, video_h, bgra := render.video_start(dui_frame_size(), max(u32), record_sink)

	pixel_format := "rgba"
	if bgra {
		pixel_format = "bgra"
	}

	ffmpeg_command := fmt.ctprintf(
		"ffmpeg -loglevel error -y -f rawvideo -pix_fmt %s -s %dx%d -framerate %d -i - -c:v libx264 -preset ultrafast -pix_fmt yuv420p %s",
		pixel_format,
		video_w,
		video_h,
		fps,
		sh_quote(path),
	)

	// A failed ffmpeg must stop the recording, not kill the app on the next write.
	posix.signal(.SIGPIPE, auto_cast posix.SIG_IGN)
	script.record = (^libc.FILE)(posix.popen(ffmpeg_command, "w"))
	script.record_w, script.record_h = dui_frame_size().x, dui_frame_size().y
	script.record_frames = 0

	if script.record == nil {
		render.video_stop()
		say("can't start ffmpeg")
		return
	}

	script.record_path = swap_clone(&script.record_mem, path)
	log_path := fmt.ctprintf("%s.log", strings.trim_suffix(path, ".mp4"))
	script.record_log = libc.fopen(log_path, "w")
	say("recording %s", path)
}

// Ends the video, and saves a contact sheet of 12 frames from it beside it (path-sheet.png), to
// look the video over without watching it.
record_stop :: proc() {
	if script.record == nil {
		return
	}

	render.video_stop()
	posix.pclose((^posix.FILE)(script.record))
	script.record = nil
	say("recorded %d frames (%.1f s)", script.record_frames, record_seconds())

	if script.record_log != nil {
		libc.fclose(script.record_log)
		script.record_log = nil
	}

	if script.record_frames == 0 {
		return
	}

	base := strings.trim_suffix(script.record_path, ".mp4")
	sheet := tprintf("%s-sheet.png", base)

	sheet_command := fmt.ctprintf(
		"ffmpeg -loglevel error -y -i %s -vf \"select=not(mod(n\\,%d)),scale=480:-2,tile=4x3\" -frames:v 1 -fps_mode vfr %s",
		sh_quote(script.record_path),
		max(script.record_frames / 12, 1),
		sh_quote(sheet),
	)

	if libc.system(sheet_command) == 0 {
		say("sheet %s", sheet)
	}
}

@(private = "file")
record_seconds :: proc() -> f64 {
	return (render.real_ms() - script.record_start_ms) / 1000
}

sh_quote :: proc(text: string) -> string {
	escaped, _ := strings.replace_all(text, "'", `'\''`, context.temp_allocator)
	return strings.concatenate({"'", escaped, "'"}, context.temp_allocator)
}

find_named :: proc(items: []$T, wanted: string) -> int {
	wanted_lower := strings.to_lower(wanted, tick_alloc())
	for item, index in items {
		if strings.contains(strings.to_lower(item.name, tick_alloc()), wanted_lower) {
			return index
		}
	}
	return -1
}
