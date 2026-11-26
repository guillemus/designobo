package designobo

import "../vendor/doui"
import sdl "../vendor/doui/vendor/sdl3"
import "applog"
import "core:log"
import "core:mem/virtual"
import "core:os"
import "core:strconv"
import "core:strings"
import "db"
import "platform"
import "prof"
import "render"

// Designobo Desktop: design projects on an infinite canvas, drawn by the same renderer as the
// web app, kept in one SQLite file.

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
		if err != nil || os.set_env("DESIGNOBO_DB", path) != nil {
			log.error("can't use the database at", os.args[2])
			os.exit(1)
		}
	} else if len(os.args) > 1 && os.args[1] != "app" {
		// A command exits right after, so nothing it makes needs freeing.
		arena: virtual.Arena
		context.allocator = virtual.arena_allocator(&arena)

		command := os.args[1]
		if command == "ctl" {
			os.exit(ctl_main())
		}
		if command != "seed" {
			os.exit(cli_main())
		}
		if !db.open() {
			os.exit(1)
		}

		exit_code := 1
		if seed() {
			exit_code = 0
		}
		os.exit(exit_code)
	}

	window_width: i32 = 1440
	window_height: i32 = 900
	size := os.get_env("DESIGNOBO_SIZE", context.temp_allocator)
	if size != "" {
		separator := strings.index_byte(size, 'x')
		if separator > 0 {
			parsed_width, _ := strconv.parse_int(size[:separator])
			parsed_height, _ := strconv.parse_int(size[separator + 1:])
			window_width = i32(parsed_width)
			window_height = i32(parsed_height)
		}
	}

	prof.thread_label("main")
	script_init()
	trace_init()

	automated := script.running || control_wanted()
	hidden := automated && os.get_env("DESIGNOBO_SHOW", context.temp_allocator) == ""
	// Scripted and controlled runs keep a fixed size so their screenshots are repeatable.
	maximize := size == "" && !script.running && !control_wanted()
	platform_init(window_width, window_height, hidden, maximize = maximize)

	if !db.open(busy_ms = 2000) {
		os.exit(1)
	}
	log.info("started, pid", os.get_pid(), "on", db.path())
	load_custom_fonts()
	installed_load()
	installed_scan_start()

	gpu_device := sdl.CreateGPUDevice(render.SHADER_FORMAT, false, nil)
	if gpu_device == nil {
		die("SDL_CreateGPUDevice")
	}
	if !sdl.ClaimWindowForGPUDevice(gpu_device, platform.state.window) {
		die("SDL_ClaimWindowForGPUDevice")
	}

	_ = sdl.SetGPUSwapchainParameters(gpu_device, platform.state.window, .SDR, .VSYNC)
	swapchain_format := sdl.GetGPUSwapchainTextureFormat(gpu_device, platform.state.window)
	bundled_fonts := FONTS
	render.host_init(gpu_device, platform.state.window, swapchain_format, bundled_fonts[:])
	render.host.font_resolve = render.families_resolve
	render.host.hidden = platform.state.hidden
	render.host.image_source = proc(url: string) -> []u8 {
		if strings.has_prefix(url, "data:") {
			return data_url_bytes(url)
		}
		if !db.reader_ready() {
			return nil
		}
		return db.image_bytes(url)
	}

	fonts_init()
	if !render.renderer_init(platform.state.w, platform.state.h, platform.state.density) {
		log.error("the renderer failed to start")
		os.exit(1)
	}

	control_init()
	prefs_load()
	license_start()

	do_command := os.get_env("DESIGNOBO_DO", context.temp_allocator)
	app.bare = strings.has_prefix(do_command, "bare:")
	if !app.bare {
		db.reclaim()
		notify_listen()
		if !control_wanted() && !script.running {
			setup_refresh()
		}
	}

	if app.bare {
		// Screenshots are the frame's size, however small.
		_ = sdl.SetWindowMinimumSize(platform.state.window, 1, 1)
		_ = sdl.SetWindowSize(platform.state.window, window_width, window_height)
		_ = sdl.SyncWindow(platform.state.window)
	} else if onboarding_due() {
		open_onboarding()
	} else {
		last_project_pref := db.pref_get("project", tick_alloc())
		last_project, ok := strconv.parse_i64(last_project_pref)
		if ok && last_project > 0 && !control_wanted() {
			projects_allocator := swap(&dashboard_state.projects_mem)
			app.projects = db.list_projects(sort = dashboard_state.sort, allocator = projects_allocator)
			open_project(last_project)
		} else {
			open_dashboard()
		}
	}

	refresh_rate()
	settle_ticks := 0
	for !platform.state.quit {
		pending :=
			len(render.host.image_requests) > 0 ||
			render.decode_pending() > 0 ||
			len(render.host.font_requests) > 0 ||
			len(render.host.file_requests) > 0 ||
			loader_pending()
		can_sleep := !clock.busy && settle_ticks == 0 && !render.state.dirty && !pending && script.tail_frames == 0
		wait := can_sleep && !script.running
		if settle_ticks > 0 {
			settle_ticks -= 1
		}

		timeout: f64 = -1
		if clock.wake_at > 0 {
			timeout = max(clock.wake_at - now(), 0)
		}
		// The CLI, run by an agent, may write the database meanwhile: look twice a second.
		if timeout < 0 || timeout > 0.5 {
			timeout = 0.5
		}
		record_timeout := rec_timeout()
		if record_timeout >= 0 {
			timeout = min(timeout, record_timeout)
		}

		polled_at := render.real_ms()
		{
			prof.zone("wait for events")
			platform_poll(wait, timeout)
		}
		// While recording, time spent waiting for something to happen passes as it does.
		if render.clock.virtual && wait {
			render.clock.ms += render.real_ms() - polled_at
		}

		if platform.state.got_input {
			settle_ticks = 2
		}

		changed: bool
		{
			prof.zone("outside changes")
			changed = outside_changes()
			if take_fonts() {
				changed = true
			}
			if take_installed() {
				changed = true
			}
		}

		quiet :=
			can_sleep &&
			!platform.state.got_input &&
			!platform.state.resized &&
			!changed &&
			(clock.wake_at == 0 || now() < clock.wake_at)
		if quiet && !script.running {
			rec_idle()
			free_all(context.temp_allocator)
			continue
		}

		if clock.wake_at > 0 && now() >= clock.wake_at {
			clock.wake_at = 0
		}
		if platform.state.display_changed {
			platform.state.display_changed = false
			refresh_rate()
		}

		if !app.bare {
			camera_moving := render.state.moving || render.state.zooming || camera_glide.active
			pointer_active := platform.state.down || platform.state.wheel != {} || platform.state.pinch != 1

			schedule_start := polled_at
			if wait {
				schedule_start = -1
			}
			render.sched_begin(camera_moving || pointer_active, schedule_start)
		}

		step_start := render.real_ms()
		{
			prof.zone("step")
			script_step()
			if render.host_poll() {
				render.scene_moved()
			}
		}

		tick_start := render.real_ms()
		rec_inputs(step_start)
		script_before_tick()
		tick()
		tick_end := render.real_ms()

		trace_probe()
		trace_frame(step_start, tick_start - step_start, tick_end - tick_start)
		perf_frame(render.real_ms() - tick_start)
		rec_frame(step_start, tick_start - step_start, render.real_ms() - tick_start)
		script_after_tick()
		control_frame(render.real_ms() - tick_start)

		load_start := render.real_ms()
		{
			prof.zone("load frames")
			load_frames()
		}
		{
			prof.zone("views flush")
			tints_apply()
			views_flush()
		}
		load_end := render.real_ms()
		_ = rec_timeout()

		if app.camera_moved_at > 0 {
			if now() - app.camera_moved_at > CAMERA_SAVE_DELAY_S {
				save_camera_now()
				app.camera_moved_at = 0
			} else {
				wake_in(CAMERA_SAVE_DELAY_S + 0.05)
			}
		}

		if script.record != nil {
			// Recordings keep a short beat after anything happens and cut the idle time between,
			// such as an agent thinking between two `designobo ctl` calls.
			if script.running || platform.state.got_input || changed || clock.busy {
				script.tail_frames = RECORD_TAIL
			} else if script.tail_frames > 0 {
				script.tail_frames -= 1
			}
		} else {
			script.tail_frames = 0
		}

		if render.sched_end() {
			settle_ticks = max(settle_ticks, 1)
		}
		free_all(context.temp_allocator)
		trace_tick(polled_at, tick_start - step_start, tick_end - tick_start, load_end - load_start, quiet)
	}

	rec_quit()
	record_stop()
	save_camera_now()
	end_text_edit()
	views_flush(final = true)
	loader_stop()
	db.close()

	if script.failed {
		os.exit(1)
	}
	if restarting {
		os.exit(RESTART_EXIT)
	}
}

refresh_rate :: proc() {
	refresh_hz: f32

	display := sdl.GetDisplayForWindow(platform.state.window)
	mode := sdl.GetCurrentDisplayMode(display)
	if mode != nil {
		refresh_hz = mode.refresh_rate
	}

	hz_override := os.get_env("DESIGNOBO_HZ", context.temp_allocator)
	override_hz, ok := strconv.parse_f32(hz_override)
	if ok && override_hz > 0 {
		refresh_hz = override_hz
	}

	render.sched_set_rate(f64(refresh_hz))
}

tick :: proc() {
	prof.zone("frame")
	render.state.css_w = platform.state.w
	render.state.css_h = platform.state.h
	render.state.pixel_ratio = platform.state.density

	clock_tick()
	platform.state.drag = {}
	platform.state.no_drag = {}
	dev_keys()
	doui_begin()
	platform.state.cursor_want = .Default
	license_tick()
	global_keys()
	nav_keys()

	render.state.camera_target = {}
	render.state.page_screens = len(app.frames)
	switch app.screen {
	case .Dashboard:
		render.render_begin(false)
		prof.zone("dashboard")
		dashboard()

	case .Editor:
		if app.bare {
			render.render_begin(true)
			if app.board {
				draw_board_arrows()
			}
			break
		}

		cam_glide_step()
		if !doui.menu_open(&doui_host.ctx) &&
		   dialog_state.kind == .None &&
		   !theme_editor.open &&
		   !palette_state.open &&
		   !license_ui.settings {
			prof.zone("canvas input")
			canvas_input()
		}

		render.state.camera_target = cam_headed()
		render.render_begin(true)
		draw_board_arrows()
		prof.zone("editor ui")
		{
			prof.zone("editor chrome")
			editor_chrome()
		}
		editor_menus()
		if render.state.zooming {
			clock.busy = true
		}

	case .Welcome:
		render.render_begin(false)
		prof.zone("welcome")
		welcome_screen()
	}

	take_drops()
	dialog()
	settings()
	palette()
	draw_toast()
	draw_copied()
	script_overlay()
	perf_overlay()
	rec_overlay()
	{
		prof.zone("ui end")
		doui_end()
	}
	apply_cursor()

	{
		prof.zone("platform show")
		platform_show()
	}
	if render.render_end() {
		clock.busy = true
	}
	if render.pending_loads() > 0 {
		clock.busy = true
	}
}

DESIGNOBO_DEV :: #config(DESIGNOBO_DEV, false)

// The exit code asking tools/dev.nu to rebuild and reopen the app.
RESTART_EXIT :: 75
restarting: bool

TOAST_DURATION_S :: 2.5
CAMERA_SAVE_DELAY_S :: 1.0

dev_keys :: proc() {
	when DESIGNOBO_DEV {
		if take_key(sdl.K_R, {.Cmd}) {
			restarting = true
			platform.state.quit = true
		}
		rec_update()
	}
}

global_keys :: proc() {
	if render.state.text_edit.active || dialog_state.kind != .None || theme_editor.open {
		return
	}

	if license_ui.settings {
		if take_key(sdl.K_W, {.Cmd}) {
			close_settings()
		}
		return
	}

	if !app.bare && app.screen != .Welcome && take_key(sdl.K_COMMA, {.Cmd}) {
		open_settings()
	}

	perf_keys()
	if take_key(sdl.K_W, {.Cmd}) {
		if app.screen == .Editor {
			open_dashboard()
		} else if app.screen == .Welcome && onboarding_seen() {
			onboarding_finish()
		} else {
			platform.state.quit = true
		}
	}

	if take_key(sdl.K_Q, {.Cmd}) {
		platform.state.quit = true
	}
	if app.screen == .Editor && take_key(sdl.K_ESCAPE, {.Cmd}) {
		open_dashboard()
	}
}

draw_toast :: proc() {
	if app.toast == "" {
		return
	}

	age := clock.time - app.toast_shown_at
	if age > TOAST_DURATION_S {
		return
	}

	wake_in(TOAST_DURATION_S - age + 0.01)

	ctx := &doui_host.ctx
	toast_box := dk_surface(.Toast)
	toast_box.position = .Absolute
	toast_box.anchor = {0.5, 1}
	toast_box.pivot = {0.5, 1}
	toast_box.offset = {0, -(120 - 36)}
	toast_box.height = doui.fixed(36)
	toast_box.padding = doui.pad(16, 0)
	toast_box.justify = .Center
	if doui.column(ctx, toast_box) {
		dk_label(app.toast)
	}
}
