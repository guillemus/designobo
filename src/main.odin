package designobo

import "app:applog"
import "app:config"
import "app:db"
import "app:platform"
import "app:prof"
import "app:render"
import "core:log"
import "core:mem/virtual"
import "core:os"
import "core:strconv"
import "libs:dui"
import sdl "libs:dui/libs/sdl3"

// Designobo Desktop: design projects on an infinite canvas, drawn by the same renderer as the
// web app, kept in one SQLite file.

// The test harness and what drives the app through it (script.odin, control.odin).
DUI_TEST :: #config(DUI_TEST, false)

FONTS :: [4][]u8 {
	#load("../assets/fonts/InterVariable.ttf"),
	#load("../assets/fonts/InterVariable-Italic.ttf"),
	#load("../assets/fonts/NotoColorEmoji-COLRv1.ttf"),
	#load("../assets/fonts/FunnelDisplay-Variable.ttf"),
}

main :: proc() {
	context.logger = applog.logger()
	context.assertion_failure_proc = applog.assertion_failure

	if len(os.args) > 2 && os.args[1] == "app" {
		path, err := os.get_absolute_path(os.args[2], context.allocator)
		if err != nil {
			log.error("can't use the database at", os.args[2])
			os.exit(1)
		}
		config.env.db = path
	} else if len(os.args) > 1 && os.args[1] != "app" {
		// A command exits right after, so nothing it makes needs freeing.
		arena: virtual.Arena
		context.allocator = virtual.arena_allocator(&arena)

		command := os.args[1]
		when DUI_TEST {
			test_timeout_start(config.env.timeout)
			test_gpu_command(command)
			switch command {
			case "ctl":
				os.exit(ctl_main())
			case "batch":
				os.exit(test_batch())
			case "pixels":
				os.exit(test_pixels(os.args[2:]))
			}
		}
		if command != "seed" do os.exit(cli_main())

		if db.open() != nil do os.exit(1)

		exit_code := 1
		if seed() do exit_code = 0

		os.exit(exit_code)
	} else if len(os.args) == 1 && !launched_as_app() {
		arena: virtual.Arena
		context.allocator = virtual.arena_allocator(&arena)
		os.exit(cli_map())
	}

	size := config.env.size
	if size == {} do size = {1440, 900}

	prof.thread_label("main")
	platform.platform_init()
	trace_init()

	// Test builds only: steps to run. A controlled run is a script that waits for `designobo ctl`
	// to give it steps.
	scripted := false
	when DUI_TEST {
		steps := config.env.steps
		scripted = steps != "" || control_wanted()
		if steps == "" && control_wanted() do steps = "idle"
		dui.script_start(
			steps,
			show = config.env.show,
			virtual = config.env.virtual_clock,
			null_gpu = config.env.null_gpu,
		)
		script_init()
		test_gpu_slot_take(for_app = true)
	}
	// Hidden runs stay out of the Dock.
	if scripted && !config.env.show do sdl.SetHint(sdl.HINT_MAC_BACKGROUND_APP, "1")

	if db.open(busy_ms = 2000) != nil do os.exit(1)
	log.info("started, pid", os.get_pid(), "on", db.path())
	db.old_views_remove()
	load_custom_fonts()
	installed_load()
	installed_scan_start()
	fonts_init()
	control_init()
	license_start()
	update_start()

	db.images_keep_for_undo()
	notify_listen()
	if !scripted do setup_refresh()

	window := dui.Config {
		title           = "Designobo",
		size            = size,
		min_size        = {MIN_WINDOW_W, MIN_WINDOW_H},
		// Scripted and controlled runs keep a fixed size so their screenshots are repeatable.
		maximize        = config.env.size == {} && !scripted,
		custom_titlebar = true,
		quit_on_close   = true,
		hz              = config.env.hz,
		styles          = dui_styles(),
		draw_host       = dui_draw_host,
		gpu_setup       = dui_gpu_setup,
		busy            = frame_busy,
		poll            = outside_poll,
		// The CLI, run by an agent, may write the database meanwhile: look twice a second.
		poll_every      = 0.5,
		on_event        = dui_event,
		on_rendered     = dui_rendered,
		after_frame     = after_frame,
	}
	exit_code := dui.run(window, frame, &app)

	save_camera_now()
	end_text_edit()
	loader_stop()
	db.close()

	if restarting do os.exit(RESTART_EXIT)
	os.exit(exit_code)
}

MIN_WINDOW_W :: 900
MIN_WINDOW_H :: 560

// Before dui's first frame: what the app opens on.
@(private = "file")
first_screen :: proc() {
	if onboarding_due() {
		open_onboarding()
		return
	}

	last_project_pref := db.pref_get("project", tick_alloc()) or_else ""
	last_project, ok := strconv.parse_i64(last_project_pref)
	if ok && last_project > 0 && !control_wanted() {
		projects_allocator := swap(&dashboard_state.projects_mem)
		app.projects, _ = db.project_list(
			sort = dashboard_state.sort,
			allocator = projects_allocator,
		)
		open_project(last_project)
	} else {
		open_dashboard()
	}

	open_take()
	_ = open_asked()
}

// Between frames, each time the loop wakes: what other processes and threads changed.
@(private = "file")
outside_poll :: proc(ui: ^dui.UI, _: rawptr) -> bool {
	if !app.started do return false

	rec_idle()
	prof.zone("outside changes")
	changed := outside_changes()
	changed |= take_fonts()
	changed |= take_installed()
	changed |= control_poll()
	return changed
}

RECLAIM_MIN_PAGES :: 256
RECLAIM_EVERY_MS :: 200.0
RECLAIM_SLICE_MS :: 40.0
RECLAIM_AFTER_INPUT_MS :: 1000.0

@(private = "file")
reclaiming: struct {
	active:        bool,
	at_ms:         f64,
	last_input_ms: f64,
}

// reclaim_space gives the space of deleted things back to the disk, a slice at a time while
// nothing else goes on. Not on a thread of its own: a write from another connection would look
// like an agent's to outside_changes.
@(private = "file")
reclaim_space :: proc() {
	start := render.real_ms()
	if start - reclaiming.at_ms < RECLAIM_EVERY_MS || app.change_depth > 0 do return
	if start - reclaiming.last_input_ms < RECLAIM_AFTER_INPUT_MS do return

	reclaiming.at_ms = start
	free_pages, err := db.free_pages()
	if err != nil do return

	if free_pages >= RECLAIM_MIN_PAGES do reclaiming.active = true
	if free_pages == 0 do reclaiming.active = false
	if !reclaiming.active do return

	prof.zone("reclaim space")
	wake_in(RECLAIM_EVERY_MS / 1000)
	for render.real_ms() - start < RECLAIM_SLICE_MS {
		if db.reclaim() != nil do return

		free_pages, err = db.free_pages()
		if err != nil || free_pages == 0 do return
	}
}

// Busy frames in a row that had no room for any background work.
@(private = "file")
starved_frames: int

STARVED_FRAMES_MAX :: 6

// The camera or the pointer moves.
@(private = "file")
user_moving :: proc(ui: ^dui.UI) -> bool {
	camera_moving := render.state.moving || render.state.zooming || camera_glide.active
	pointer := ui.pointer
	pinching := pointer.zoom != 0 && pointer.zoom != 1
	return camera_moving || platform.state.down || pointer.wheel != {} || pinching
}

// The scheduler gives background work less of a frame while the user moves something.
@(private = "file")
frame_busy :: proc(ui: ^dui.UI, _: rawptr) -> bool {
	busy := user_moving(ui)
	if !busy || !render.sched.stalled {
		starved_frames = 0
		return busy
	}

	// Work that once took longer than a frame never fits a busy one, and only running it again
	// shows it is quicker now: a frame that isn't busy runs one unit, whatever it takes.
	starved_frames += 1
	if starved_frames < STARVED_FRAMES_MAX do return true

	starved_frames = 0
	return false
}

// A beat after input keeps frames coming.
@(private = "file")
settle_frames: int

@(private = "file")
frame_timing: struct {
	start, tick_start, tick_end: f64,
	// The user was doing something or the camera moved, so a late frame shows.
	active:                      bool,
	// The loop would have slept after the last frame, but for a script.
	settled:                     bool,
}

frame :: proc(ui: ^dui.UI, _: ^App) {
	dui_host.ui = ui
	platform.frame_begin(ui.size, ui.density, transmute(u8)ui.mods)
	// dui counts a double click by time and distance, as for its own controls.
	if platform.state.pressed {
		platform.state.clicks = ui.pointer.clicks
	}
	render.clock_set(ui.time * 1000)
	if !app.started {
		app.started = true
		// After the renderer started, in dui's GPU setup, which resets the canvas colour.
		prefs_load()
		first_screen()
	}

	frame_start := render.real_ms()
	if render.host_poll() do render.scene_moved()
	if platform.state.got_input {
		settle_frames = 2
		reclaiming.last_input_ms = frame_start
	}

	rec_inputs(frame_start)
	tick_start := render.real_ms()
	tick()
	tick_end := render.real_ms()
	// The canvas paints every frame; it skips its own work when nothing changed.
	ui.repaint = true
	camera_moving := render.state.moving || render.state.zooming || camera_glide.active
	active := platform.state.got_input || camera_moving
	frame_timing.start = frame_start
	frame_timing.tick_start = tick_start
	frame_timing.tick_end = tick_end
	frame_timing.active = active
	platform.frame_end()
}

// After dui painted the frame: what the paint asked for, and whether to come back.
after_frame :: proc(ui: ^dui.UI, _: rawptr) {
	busy := render.frame_end() || render.pending_loads() > 0
	render.camera_unsnap()

	start, tick_start, tick_end :=
		frame_timing.start, frame_timing.tick_start, frame_timing.tick_end
	work_ms := render.real_ms() - tick_start
	render.host_take_wait()
	trace_probe()
	trace_frame(start, tick_start - start, tick_end - tick_start)
	perf_frame(work_ms)
	rec_frame(start, tick_start - start, work_ms, frame_timing.active)
	control_frame(work_ms)
	script_after_frame()

	load_start := render.real_ms()
	{
		prof.zone("load frames")
		render.sched_reopen()
		load_frames()
		render.sched_close()
	}
	{
		prof.zone("tints")
		tints_apply()
	}
	if !frame_timing.active && !user_moving(ui) do reclaim_space()
	load_end := render.real_ms()
	if wait := rec_timeout(); wait >= 0 {
		wake_in(wait)
	}

	if app.camera_moved_at > 0 {
		if now() - app.camera_moved_at > CAMERA_SAVE_DELAY_S {
			save_camera_now()
			app.camera_moved_at = 0
		} else {
			wake_in(CAMERA_SAVE_DELAY_S + 0.05)
		}
	}

	pending := threads_pending() || render.state.dirty
	if settle_frames > 0 {
		settle_frames -= 1
		busy = true
	}
	if busy || clock.busy || clock.animating || pending {
		dui.next_frame(ui)
	}
	trace_tick(
		start,
		tick_start - start,
		tick_end - tick_start,
		load_end - load_start,
		frame_timing.settled,
	)
	frame_timing.settled = !ui.next_frame
}

// Work on other threads that this one takes up once it's done.
threads_pending :: proc() -> bool {
	return(
		dui.decode_pending(&render.state.decoder) > 0 ||
		len(render.host.font_requests) > 0 ||
		len(render.host.file_requests) > 0 ||
		loader_pending() \
	)
}

// Quits once the frame is done, after the perf recorder and a recording stop: they need the GPU.
app_quit :: proc() {
	log.info("app_quit")
	rec_quit()
	record_stop()
	dui.quit(dui_host.ui)
}

tick :: proc() {
	prof.zone("frame")
	// dui can run tick again before after_frame: the app always sees the camera it set.
	render.camera_unsnap()
	render.state.css_w = platform.state.w
	render.state.css_h = platform.state.h
	render.state.pixel_ratio = platform.state.density

	clock_tick()
	dev_keys()
	license_tick()
	update_tick()
	global_keys()
	nav_keys()

	render.state.camera_target = {}
	render.state.page_screens = len(app.frames)
	video_files_tick()
	player_tick()
	switch app.screen {
	case .Dashboard:
		render.frame_begin()
		prof.zone("dashboard")
		dashboard()

	case .Editor:
		cam_glide_step()
		canvas_region()
		if !dui.menu_open(dui_host.ui) &&
		   dialog_state.kind == .None &&
		   !theme_editor.open &&
		   !palette_state.open &&
		   !rules.editing &&
		   !license_ui.settings {
			prof.zone("canvas input")
			canvas_input()
		}

		links_check()
		render.state.camera_target = cam_headed()
		render.camera_snap()
		render.frame_begin()
		prof.zone("editor ui")
		{
			prof.zone("editor chrome")
			editor_chrome()
		}
		editor_menus()
		if render.state.zooming do clock.animating = true

	case .Welcome:
		render.frame_begin()
		prof.zone("welcome")
		welcome_screen()
	}

	take_drops()
	video_locate_take()
	dialog()
	rules_editor()
	settings()
	palette()
	draw_toast()
	draw_copied()
	perf_overlay()
	rec_overlay()
	export_step()
	if dui.help_item(dui_host.ui, "Report a Bug") do open_url(REPORT_BUG_URL)
	// ⌘W goes back to the dashboard rather than closing the window.
	dui_host.ui.closes_tab = true
}

REPORT_BUG_URL :: "https://github.com/guillemus/designobo/issues/new"

DESIGNOBO_DEV :: #config(DESIGNOBO_DEV, false)

// The exit code asking tools/dev.nu to rebuild and reopen the app.
RESTART_EXIT :: 75
restarting: bool

TOAST_DURATION_S :: 2.5
CAMERA_SAVE_DELAY_S :: 1.0

dev_keys :: proc() {
	when DESIGNOBO_DEV {
		// Only tools/dev.nu reopens the app; an installed dev build would just quit.
		if config.env.dev_runner && take_key(.R, {.Cmd}) {
			restarting = true
			app_quit()
		}
		rec_update()
	}
}

global_keys :: proc() {
	if render.state.text_edit.active ||
	   dialog_state.kind != .None ||
	   theme_editor.open ||
	   rules.editing {
		return
	}

	if license_ui.settings {
		// The recorder says that ⌘W is taken.
		if shortcuts_ui.recording == .None && take_key(.W, {.Cmd}) {
			close_settings()
		}
		return
	}

	if app.screen != .Welcome {
		if take_shortcut(.Settings) do open_settings()
		if take_shortcut(.Shortcuts) do open_settings(.Shortcuts)
	}

	perf_keys()
	if take_key(.W, {.Cmd}) {
		if app.screen == .Editor {
			open_dashboard()
		} else if app.screen == .Welcome && onboarding_seen() {
			onboarding_finish()
		} else {
			app_quit()
		}
	}
}

draw_toast :: proc() {
	if app.toast == "" do return

	age := clock.time - app.toast_shown_at
	if age > TOAST_DURATION_S do return

	wake_in(TOAST_DURATION_S - age + 0.01)

	ui := dui_host.ui
	toast_box := dk_surface(.Toast)
	toast_box.position = .Absolute
	toast_box.anchor = {0.5, 1}
	toast_box.pivot = {0.5, 1}
	toast_box.offset = {0, -(120 - 36)}
	toast_box.height = dui.fixed(36)
	toast_box.padding = dui.pad(16, 0)
	toast_box.justify = .Center
	if dui.column(ui, toast_box) do dk_label(app.toast)
}
