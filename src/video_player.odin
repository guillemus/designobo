package designobo

import "app:db"
import "app:design"
import "app:look"
import "app:movie"
import "app:render"
import "app:theme"
import "base:runtime"
import "core:hash"
import "core:log"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "libs:dui"

// Videos on the canvas. A <video> is drawn as its still, a stored image; its file stays where it is
// on the Mac. One video at a time is loaded: its frames take the still's place on the canvas
// (render/playback.odin), under controls laid over it.
Player :: struct {
	node:                string, // owned, the renderer's id of the loaded video; "" for none
	path:                string, // owned, as the design has it
	movie:               movie.Movie,
	playing:             bool,
	muted:               bool,
	conversion_deadline: f64,
	showing:             bool, // its frames are on the canvas
	// Where the scrubber was dragged to, sent once the frame of the seek before is in.
	seek:                Maybe(f64),
	sought_at:           f64,
	awaiting:            bool, // the frame of a seek
	scrubbing:           bool,
	resume:              bool, // plays again once the scrubber is let go
	controls_on:         bool, // the pointer is on a control
}

player: Player

SEEK_WAIT_S :: 0.5
FIRST_FRAME_RETRY_S :: 1.0

VIDEO_BUTTON :: 48
VIDEO_BAR_H :: 36
VIDEO_BAR_INSET :: 8
VIDEO_BAR_MIN_W :: 200
// Smaller on screen than this, a video shows no controls.
VIDEO_CONTROLS_MIN :: [2]f32{48, 36}

player_open :: proc(node, path: string) {
	player_close()

	video_file_forget(path)
	found := video_file(path)
	if found == "" {
		video_files_forget()
		toast(video_problem(path, .Missing))
		return
	}

	opened, err := movie.movie_open(found, render.host.gpu.device)
	if err != nil {
		video_files_forget()
		toast(video_problem(path, err))
		return
	}

	player.movie = opened
	player.node = strings.clone(node)
	player.path = strings.clone(path)
	// Scripted runs are silent.
	movie.movie_mute(&player.movie, player.muted || dui.scripted(dui_host.ui))
	player_play()
}

player_close :: proc() {
	if player.node == "" do return

	render.playback_stop()
	movie.movie_close(&player.movie)
	delete(player.node)
	delete(player.path)
	player = {
		muted = player.muted,
	}
}

player_play :: proc() {
	at_end := movie.movie_time(&player.movie) >= player.movie.seconds - 0.05
	if at_end do movie.movie_seek(&player.movie, 0)

	movie.movie_play(&player.movie)
	player.playing = true
}

player_pause :: proc() {
	movie.movie_pause(&player.movie)
	player.playing = false
}

// Plays or pauses the video of node, in place of the one loaded.
player_toggle :: proc(node, path: string) {
	video_frame_index(node)
	switch {
	case player.node != node:
		player_open(node, path)
	case player.playing:
		player_pause()
	case:
		player_play()
	}
}

// Puts the loaded video's next frame on the canvas. The app redraws at every screen refresh only
// while there's a frame to come.
player_tick :: proc() {
	if player.node == "" do return

	video, on_page := render.video_of(player.node)
	if app.screen != .Editor || !on_page || video.path != player.path {
		player_close()
		return
	}

	if movie.movie_failed(&player.movie) {
		toast(video_problem(player.path, .Unplayable))
		player_close()
		return
	}

	if player.playing && !player.scrubbing {
		ended := !movie.movie_playing(&player.movie)
		if ended || !video_on_screen(video) do player_pause()
	}

	if frame := movie.movie_frame(&player.movie); frame != nil {
		if !player.showing {
			player.conversion_deadline = 0
			render.playback_start(player.node, i32(player.movie.w), i32(player.movie.h))
			player.showing = true
		}
		render.playback_show(frame)
		player.awaiting = false
	} else if !player.showing && player.movie.unconvertible {
		// Allow later buffers to recover, but stop even if no more buffers arrive.
		if player.conversion_deadline == 0 {
			player.conversion_deadline = clock.time + FIRST_FRAME_RETRY_S
		} else if clock.time >= player.conversion_deadline {
			toast(video_problem(player.path, .Unplayable))
			player_close()
			return
		}
	}

	// Seeks sent faster than their frames arrive would cancel each other.
	if player.awaiting && clock.time - player.sought_at > SEEK_WAIT_S do player.awaiting = false
	if seconds, wanted := player.seek.?; wanted && !player.awaiting {
		movie.movie_seek(&player.movie, seconds)
		player.seek = nil
		player.awaiting = true
		player.sought_at = clock.time
	}

	if player.playing || player.awaiting || !player.showing do clock.busy = true
}

// A frame no one has touched yet has only its root in the renderer's index.
video_frame_index :: proc(node: string) {
	slot := render.frame_slot(frame_key(key_frame(node)))
	render.frame_set_lazy(slot, false)
}

@(private = "file")
video_screen_rect :: proc(video: render.Video_Node) -> dui.Rect {
	top_left := screen_of(video.rect[0], video.rect[1])
	bottom_right := screen_of(video.rect[0] + video.rect[2], video.rect[1] + video.rect[3])
	size := bottom_right - top_left
	return {top_left.x, top_left.y, size.x, size.y}
}

@(private = "file")
video_on_screen :: proc(video: render.Video_Node) -> bool {
	rect := video_screen_rect(video)
	shown := canvas_rect()
	return(
		rect.x < shown.x + shown.w &&
		rect.x + rect.w > shown.x &&
		rect.y < shown.y + shown.h &&
		rect.y + rect.h > shown.y \
	)
}

// The controls of the videos on screen: a button in the middle to play, the loaded one's bar, and
// for a video whose file is gone a button to find it.
video_controls :: proc() {
	player.controls_on = false
	if gesture.kind != .None && !player.scrubbing do return

	for video in render.videos_on_page(tick_alloc()) {
		if !video_on_screen(video) do continue

		found := video_file(video.path)
		rect := video_screen_rect(video)
		if rect.w < VIDEO_CONTROLS_MIN.x || rect.h < VIDEO_CONTROLS_MIN.y do continue

		loaded := player.node == video.id
		switch {
		case loaded:
			video_loaded_controls(video, rect)
		case found == "":
			video_locate(video, rect)
		case:
			video_play_button(video, rect, .Play)
		}
	}
}

@(private = "file")
video_loaded_controls :: proc(video: render.Video_Node, rect: dui.Rect) {
	pointer := canvas_mouse()
	over := dui.rect_contains(rect, pointer) && contains(canvas_rect(), pointer)
	if player.playing && !over && !player.scrubbing do return

	if rect.w < VIDEO_BAR_MIN_W + 2 * VIDEO_BAR_INSET || rect.h < 2 * VIDEO_BAR_H {
		icon := look.Icon.Play
		if player.playing do icon = .Pause
		video_play_button(video, rect, icon)
		return
	}

	video_bar(video, rect)
}

@(private = "file")
video_play_button :: proc(video: render.Video_Node, rect: dui.Rect, icon: look.Icon) {
	ui := dui_host.ui
	size := math.clamp(min(rect.w, rect.h) * 0.4, 20, VIDEO_BUTTON)
	label := "Play video"
	if icon == .Pause do label = "Pause video"

	id := dui.make_id(ui, #location(), video_key(video))
	result := dui.interact(ui, id)
	button := dui.Box {
		position  = .Absolute,
		offset    = {rect.x + (rect.w - size) / 2, rect.y + (rect.h - size) / 2},
		width     = dui.fixed(size),
		height    = dui.fixed(size),
		radius    = size / 2,
		align     = .Center,
		justify   = .Center,
		fill      = look.shade(theme.BLACK, 150),
		clickable = true,
		cursor    = .Pointer,
		role      = .Button,
		label     = label,
	}
	if result.hovered do button.fill = look.shade(theme.BLACK, 200)

	dui.enter_node(ui, id, button)
	dk_icon(icon, theme.WHITE, math.round(size * 0.42))
	dui.leave(ui)

	if dui.pointer_over(ui, id) do player.controls_on = true
	if result.clicked do player_toggle(video.id, video.path)
}

@(private = "file")
video_bar :: proc(video: render.Video_Node, rect: dui.Rect) {
	ui := dui_host.ui
	// Kept in view when the video reaches past the canvas.
	shown := canvas_rect()
	left := max(rect.x, shown.x) + VIDEO_BAR_INSET
	right := min(rect.x + rect.w, shown.x + shown.w) - VIDEO_BAR_INSET
	bottom := min(rect.y + rect.h, shown.y + shown.h) - VIDEO_BAR_INSET
	if right - left < VIDEO_BAR_MIN_W do return

	id := dui.make_id(ui, #location(), video_key(video))
	bar := dui.Box {
		dir       = .Row,
		position  = .Absolute,
		offset    = {left, bottom - VIDEO_BAR_H},
		width     = dui.fixed(right - left),
		height    = dui.fixed(VIDEO_BAR_H),
		padding   = dui.pad(4, 0),
		gap       = 8,
		align     = .Center,
		radius    = theme.RADIUS_MD,
		fill      = theme.SURFACE,
		clickable = true,
	}
	dui.enter_node(ui, id, bar)

	icon := look.Icon.Play
	tip := "Play"
	if player.playing || (player.scrubbing && player.resume) {
		icon = .Pause
		tip = "Pause"
	}
	if dk_icon_button(icon, tip, tip_above = true, size = 28) {
		player_toggle(video.id, video.path)
	}

	seconds := player.seek.? or_else movie.movie_time(&player.movie)
	total := player.movie.seconds
	video_time_label(seconds, total)
	video_scrubber(seconds)
	video_time_label(total, total)

	sound := look.Icon.Volume
	sound_tip := "Mute"
	if player.muted {
		sound = .Volume_Off
		sound_tip = "Unmute"
	}
	if dk_icon_button(sound, sound_tip, tip_above = true, size = 28) {
		player.muted = !player.muted
		movie.movie_mute(&player.movie, player.muted || dui.scripted(ui))
	}

	dui.leave(ui)
	if dui.pointer_over(ui, id) do player.controls_on = true
}

@(private = "file")
video_scrubber :: proc(seconds: f64) {
	ui := dui_host.ui
	style := new_clone(ui.styles.slider, tick_alloc())
	style.track_height = 4
	style.track_radius = 2
	style.thumb_size = 12
	style.thumb_radius = 6

	at := f32(seconds)
	slider := dui.slider(
		ui,
		&at,
		{
			max = f32(player.movie.seconds),
			step = 0.01,
			width = dui.grow(),
			label = "Position",
			value_text = video_time_text(seconds, player.movie.seconds),
			style = style,
		},
	)
	if slider.changed do player.seek = f64(at)

	held := ui.active == slider.id && ui.pointer.down[.Left]
	if held && !player.scrubbing {
		player.scrubbing = true
		player.resume = player.playing
		player_pause()
	}
	if !held && player.scrubbing {
		player.scrubbing = false
		if player.resume {
			movie.movie_play(&player.movie)
			player.playing = true
		}
		// The keys go back to the canvas.
		dui.focus(ui, canvas.id, prevent_scroll = true)
	}
}

@(private = "file")
video_locate :: proc(video: render.Video_Node, rect: dui.Rect) {
	ui := dui_host.ui
	id := dui.make_id(ui, #location(), video_key(video))
	roomy := rect.w >= 200 && rect.h >= 110
	height: f32 = 32
	if roomy do height = 60
	column := dui.Box {
		position = .Absolute,
		offset   = {rect.x, rect.y + (rect.h - height) / 2},
		width    = dui.fixed(rect.w),
		height   = dui.fixed(height),
		align    = .Center,
		gap      = 8,
	}
	dui.enter_node(ui, id, column)
	if roomy {
		chip := dui.Box {
			dir     = .Row,
			padding = dui.pad(8, 0),
			width   = dui.fit(max = rect.w - 16),
			height  = dui.fixed(20),
			align   = .Center,
			radius  = theme.RADIUS_SM,
			fill    = look.shade(theme.BLACK, 180),
		}
		if dui.row(ui, chip) {
			dk_label(video_problem(video.path, .Missing), {variant = .Label, color = theme.WHITE})
		}
	}
	pressed := dk_button("Locate…", height = 32, pad = 12)
	if dui.pointer_over(ui, ui.last_id) do player.controls_on = true
	dui.leave(ui)

	if pressed do video_locate_open(video.path)
}

@(private = "file")
video_time_label :: proc(seconds, total: f64) {
	dk_label(video_time_text(seconds, total), {variant = .Label, tone = .Secondary})
}

@(private = "file")
video_time_text :: proc(seconds, total: f64) -> string {
	whole := int(max(seconds, 0))
	if total >= 3600 {
		return tprintf("%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
	}

	return tprintf("%d:%02d", whole / 60, whole % 60)
}

@(private = "file")
video_key :: proc(video: render.Video_Node) -> u64 {
	return hash.fnv64a(transmute([]u8)video.id)
}

// --- Where the files are.

// Where the files of the page's videos are, "" for one that's gone, by the path the design has.
// Looked up when first shown, and again when the window gets the focus back, the CLI wrote
// something, or the video is played or exported.
@(private = "file")
video_files: map[string]string

// The versions of the files whose stills the canvas may show, by path. Another process may take a
// still again too.
@(private = "file")
video_stills: map[string]Video_Version

@(private = "file")
Video_Version :: struct {
	size, modified: i64,
}

@(private = "file")
video_files_focused: bool

video_files_forget :: proc() {
	for path, found in video_files {
		delete(path)
		delete(found)
	}
	clear(&video_files)
}

@(private = "file")
video_file_forget :: proc(path: string) {
	if path not_in video_files do return

	key, found := delete_key(&video_files, path)
	delete(key)
	delete(found)
}

video_files_tick :: proc() {
	focused := dui_host.ui.window_focused
	if focused && !video_files_focused do video_files_forget()
	video_files_focused = focused
}

video_file :: proc(path: string) -> string {
	if found, known := video_files[path]; known do return found

	found := strings.clone(video_find(path))
	video_files[strings.clone(path)] = found
	video_still_check(path, found)
	return found
}

// video_still_check takes the still of the video at path again when its file, now at found, isn't the
// version it was taken from, and has the canvas show it. A file that can't be read, as one still
// being written, or that's gone keeps the still it had.
@(private = "file")
video_still_check :: proc(path, found: string) {
	file, err := db.video_file(path, context.temp_allocator)
	if err != nil {
		if err != .No_Rows do log.warn("can't look up a video:", err)
		return
	}

	kept := Video_Version{file.size, file.modified}
	taken := false
	if found != "" {
		version := video_version(found)
		if kept != {version.size, version.modified} {
			taken = video_still_take(path, found)
			if taken do kept = {version.size, version.modified}
		}
	}

	shown, known := video_stills[path]
	if known {
		video_stills[path] = kept
	} else {
		video_stills[strings.clone(path)] = kept
	}
	if taken || (known && shown != kept) do render.image_changed(tprintf("%s%s", db.VIDEO_PREFIX, path))
}

@(private = "file")
video_still_take :: proc(path, found: string) -> bool {
	video, video_err := video_in(found)
	if video_err != nil {
		log.warn("the still of a changed video wasn't taken again:", video_err)
		return false
	}

	if err := db.video_hold(path, video.file, video.bytes); err != nil {
		log.warn("the still of a changed video wasn't saved:", err)
		return false
	}

	return true
}

// videos_check looks up the files of the videos in a document about to be drawn as a picture, so it
// has their stills as they are now.
videos_check :: proc(doc: design.Document) {
	context.allocator = context.temp_allocator
	paths := make([dynamic]string)
	for visited in design.all_nodes(doc.root) {
		image := visited.node.(^design.Image) or_continue
		if image.video != "" do append(&paths, image.video)
	}

	context.allocator = runtime.heap_allocator()
	for path in paths {
		video_file_forget(path)
		video_file(path)
	}
}

@(private = "file")
locating: string // owned, the path of the video the open file panel is for

@(private = "file")
video_locate_open :: proc(path: string) {
	panel := dui.File_Panel {
		filters = {"mp4", "m4v", "mov"},
	}
	if !dui.show_file_panel(dui_host.ui, panel) do return

	delete(locating)
	locating = strings.clone(path)
}

video_locate_take :: proc() {
	if locating == "" do return

	paths, closed := dui.file_panel_result(dui_host.ui)
	if !closed do return

	if len(paths) > 0 do video_relink(locating, paths[0])
	delete(locating)
	locating = ""
}

// Points every video of the project whose file was at old to the file at path.
video_relink :: proc(old, path: string) {
	video, err := video_in(path)
	if err != nil {
		toast(video_problem(path, err))
		return
	}

	// tx_begin refreshes the designs, so do it before retaining any frame pointers.
	end_text_edit()
	tx_begin()
	defer tx_commit()

	Replacement :: struct {
		frame: ^Design,
		doc:   design.Document,
	}
	replacements := make([dynamic]Replacement, tick_alloc())
	{
		context.allocator = design_alloc()
		for frame in app.designs.frames {
			if !read_design(app.designs, frame) {
				toast(tprintf("Can't relink video: can't read %s: %s", frame.name, frame.err))
				return
			}
			doc, changed, relink_err := design.video_relink(frame.doc, old, path)
			if relink_err != "" {
				toast(tprintf("Can't relink %s: %s", frame.name, relink_err))
				return
			}
			if changed do append(&replacements, Replacement{frame, doc})
		}
	}

	if len(replacements) > 0 {
		if store_err := video_store(video); store_err != "" {
			toast(tprintf("%s %s", filepath.base(path), store_err))
			return
		}
		player_close()
		for replacement in replacements {
			tx_touch(replacement.frame.id)
			edited(replacement.frame, replacement.doc, "")
		}
		video_files_forget()
	}
}

// video_find is where the file a design has at path is: there, or where it was moved to. "" when
// it's gone.
video_find :: proc(path: string) -> string {
	if os.exists(path) do return path

	file, err := db.video_file(path, context.temp_allocator)
	if err != nil {
		if err != .No_Rows do log.warn("can't look up a video:", err)
		return ""
	}

	return movie.bookmark_path(file.bookmark, context.temp_allocator)
}

// The wheel and pinch go to the canvas also over a control.
canvas_wheel_through_controls :: proc() {
	ui := dui_host.ui
	if !player.controls_on || ui.wheel_target != 0 do return

	if ui.pointer.wheel != {} {
		canvas.wheel = ui.pointer.wheel
		canvas.mods = ui.mods
		ui.pointer.wheel = {}
		ui.dirty = true
	}
	if ui.pointer.zoom > 0 && ui.pointer.zoom != 1 {
		canvas.zoom = ui.pointer.zoom
		ui.pointer.zoom = 1
		ui.dirty = true
	}
}
