package designobo

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strconv"
import "core:strings"
import "db"
import "prof"
import r "render"
import "ui"
import sdl "vendor:sdl3"

// Designobo Desktop: design projects on an infinite canvas, drawn by the same renderer as the
// web app, kept in one SQLite file.

FONTS :: [4][]u8 {
	#load("../assets/fonts/InterVariable.ttf"),
	#load("../assets/fonts/InterVariable-Italic.ttf"),
	#load("../assets/fonts/NotoColorEmoji-COLRv1.ttf"),
	#load("../assets/fonts/FunnelDisplay-Variable.ttf"),
}

main :: proc() {
	if len(os.args) > 2 && os.args[1] == "app" {
		path, err := os.get_absolute_path(os.args[2], context.allocator)
		if err != nil || os.set_env("DESIGNOBO_DB", path) != nil {
			fmt.eprintln("designobo: can't use the database at", os.args[2])
			os.exit(1)
		}
	} else if len(os.args) > 1 && os.args[1] != "app" {
		// A command exits right after, so nothing it makes needs freeing.
		arena: virtual.Arena
		context.allocator = virtual.arena_allocator(&arena)
		if os.args[1] == "ctl" do os.exit(ctl_main())
		if os.args[1] != "seed" do os.exit(cli_main())
		if !db.open() do os.exit(1)
		os.exit(seed() ? 0 : 1)
	}

	w, h: i32 = 1440, 900
	size := os.get_env("DESIGNOBO_SIZE", context.temp_allocator)
	if s := size; s != "" {
		if i := strings.index_byte(s, 'x'); i > 0 {
			ww, _ := strconv.parse_int(s[:i])
			hh, _ := strconv.parse_int(s[i + 1:])
			w, h = i32(ww), i32(hh)
		}
	}

	prof.thread_label("main")
	script_init()
	trace_init()
	rec_init()

	hidden := (script_running() || control_wanted()) && os.get_env("DESIGNOBO_SHOW", context.temp_allocator) == ""
	// Scripted and controlled runs keep a fixed size so their screenshots are repeatable.
	platform_init(w, h, hidden, maximize = size == "" && !script_running() && !control_wanted())

	if !db.open(busy_ms = 2000) do os.exit(1)
	load_custom_fonts()

	dev := sdl.CreateGPUDevice(r.SHADER_FORMAT, false, nil)
	if dev == nil do die("SDL_CreateGPUDevice")
	if !sdl.ClaimWindowForGPUDevice(dev, plat.window) do die("SDL_ClaimWindowForGPUDevice")
	_ = sdl.SetGPUSwapchainParameters(dev, plat.window, .SDR, .VSYNC)
	r.host_init(dev, plat.window, sdl.GetGPUSwapchainTextureFormat(dev, plat.window), FONTS)
	r.host.hidden = plat.hidden
	r.host.image_source = proc(url: string) -> []u8 {
		if !db.reader_ready() do return nil
		return db.image_bytes(url)
	}

	fonts_init()
	if !r.renderer_init(plat.w, plat.h, plat.density) {
		fmt.eprintln("designobo: the renderer failed to start")
		os.exit(1)
	}

	control_init()
	prefs_load()

	app.bare = strings.has_prefix(os.get_env("DESIGNOBO_DO", context.temp_allocator), "bare:")
	if !app.bare {
		db.reclaim()
		notify_listen()
		if !control_wanted() && !script_running() do setup_refresh()
	}

	if app.bare {
		// Screenshots are the frame's size, however small.
		_ = sdl.SetWindowMinimumSize(plat.window, 1, 1)
		_ = sdl.SetWindowSize(plat.window, w, h)
		_ = sdl.SyncWindow(plat.window)
	} else if onboarding_due() {
		open_onboarding()
	} else if id, ok := strconv.parse_i64(db.pref_get("project", frame_alloc())); ok && id > 0 && !control_wanted() {
		app.projects = db.list_projects(sort = dash.sort, allocator = swap(&dash.projects_mem))
		open_project(id)
	} else {
		open_dashboard()
	}

	refresh_rate()
	settle := 0
	for !plat.quit {
		pending :=
			len(r.host.image_requests) > 0 ||
			r.decode_pending() > 0 ||
			len(r.host.font_requests) > 0 ||
			len(r.host.file_requests) > 0 ||
			loader_pending()
		can_sleep := !ui.busy && settle == 0 && !r.st.dirty && !pending && script.tail == 0
		wait := can_sleep && !script_running()
		if settle > 0 do settle -= 1

		timeout: f64 = -1
		if ui.wake_at > 0 do timeout = max(ui.wake_at - now(), 0)
		// The CLI, run by an agent, may write the database meanwhile: look twice a second.
		if timeout < 0 || timeout > 0.5 do timeout = 0.5
		if t := rec_timeout(); t >= 0 do timeout = min(timeout, t)

		polled := r.real_ms()
		{
			prof.zone("wait for events")
			platform_poll(wait, timeout)
		}
		// While recording, time spent waiting for something to happen passes as it does.
		if r.clock.virtual && wait do r.clock.ms += r.real_ms() - polled

		if plat.input do settle = 2

		changed: bool
		{
			prof.zone("outside changes")
			changed = outside_changes()
			if take_fonts() do changed = true
		}

		quiet := can_sleep && !plat.input && !plat.resized && !changed && (ui.wake_at == 0 || now() < ui.wake_at)
		if quiet && !script_running() {
			rec_idle()
			free_all(context.temp_allocator)
			continue
		}

		if ui.wake_at > 0 && now() >= ui.wake_at do ui.wake_at = 0
		if plat.display {
			plat.display = false
			refresh_rate()
		}
		if !app.bare do r.sched_begin(r.st.moving || r.st.zooming || cam_glide.on || plat.down || plat.wheel != {} || plat.pinch != 1, wait ? -1 : polled)
		t_step := r.real_ms()
		{
			prof.zone("step")
			script_step()
			if r.host_poll() do r.scene_moved()
		}

		t0 := r.real_ms()
		rec_inputs(t_step)
		script_before_frame()
		frame()
		t1 := r.real_ms()
		trace_probe()
		trace_frame(t_step, t0 - t_step, t1 - t0)
		perf_frame(r.real_ms() - t0)
		rec_frame(t_step, t0 - t_step, r.real_ms() - t0)
		script_after_frame()
		control_frame(r.real_ms() - t0)
		t_load := r.real_ms()
		{
			prof.zone("load frames")
			load_frames()
		}
		{
			prof.zone("views flush")
			views_flush()
		}
		t_loaded := r.real_ms()
		_ = rec_timeout()

		if app.cam_dirty > 0 {
			if now() - app.cam_dirty > 1 {
				save_camera_now()
				app.cam_dirty = 0
			} else {
				wake_in(1.05)
			}
		}

		if script.record != nil {
			// Recordings keep a short beat after anything happens and cut the idle time between,
			// such as an agent thinking between two `designobo ctl` calls.
			if script_running() || plat.input || changed || ui.busy do script.tail = RECORD_TAIL
			else if script.tail > 0 do script.tail -= 1
		} else {
			script.tail = 0
		}

		if r.sched_end() do settle = max(settle, 1)
		free_all(context.temp_allocator)
		trace_tick(polled, t0 - t_step, t1 - t0, t_loaded - t_load, quiet)
	}

	rec_quit()
	record_stop()
	save_camera_now()
	end_text_edit()
	views_flush()
	loader_stop()
	db.close()

	if script.failed do os.exit(1)
	if restarting do os.exit(RESTART_EXIT)
}

refresh_rate :: proc() {
	hz: f32
	if mode := sdl.GetCurrentDisplayMode(sdl.GetDisplayForWindow(plat.window)); mode != nil do hz = mode.refresh_rate
	if v, ok := strconv.parse_f32(os.get_env("DESIGNOBO_HZ", context.temp_allocator)); ok && v > 0 do hz = v
	r.sched_set_rate(f64(hz))
}

frame :: proc() {
	prof.zone("frame")
	r.st.css_w, r.st.css_h, r.st.dpr = plat.w, plat.h, plat.density

	ui.begin()
	drop_finished_ghosts()
	set_cursor(.Default)
	if ui.sel_keys() do show_copied()
	global_keys()
	nav_keys()

	switch app.screen {
	case .Dashboard:
		r.render_begin(false)
		prof.zone("dashboard")
		dashboard()
		dashboard_menus()

	case .Editor:
		if app.bare {
			r.render_begin(true)
			if app.board do draw_board_arrows()
			break
		}

		cam_glide_step()
		if !ui.menu_open() && dlg.kind == .None && !pal.open {
			prof.zone("canvas input")
			canvas_input()
		}

		r.render_begin(true)
		draw_board_arrows()
		prof.zone("editor ui")
		{
			prof.zone("comment pins")
			comment_pins()
		}
		{
			prof.zone("editor chrome")
			editor_chrome()
		}
		editor_menus()
		if r.st.zooming do ui.busy = true

	case .Welcome:
		r.render_begin(false)
		prof.zone("welcome")
		welcome_screen()
	}

	take_drops()
	dialog()
	palette()
	draw_toast()
	draw_copied()
	script_overlay()
	perf_overlay()
	rec_overlay()
	{
		prof.zone("ui end")
		ui.end()
	}
	apply_cursor()

	{
		prof.zone("platform show")
		platform_show()
	}
	if r.render_end() do ui.busy = true
	if r.pending_loads() > 0 do ui.busy = true
}

// The exit code asking tools/dev.sh to rebuild and reopen the app.
RESTART_EXIT :: 75
restarting: bool

global_keys :: proc() {
	if os.get_env("DESIGNOBO_DEV", context.temp_allocator) != "" && ui.key(sdl.K_R, {.Cmd}) {
		restarting = true
		plat.quit = true
	}
	rec_update()

	if ui.focus != 0 || r.st.te.active || dlg.kind != .None do return

	perf_keys()
	if ui.key(sdl.K_W, {.Cmd}) {
		if app.screen == .Editor do open_dashboard()
		else if app.screen == .Welcome && onboarding_seen() do onboarding_finish()
		else do plat.quit = true
	}

	if ui.key(sdl.K_Q, {.Cmd}) do plat.quit = true
	if app.screen == .Editor && ui.key(sdl.K_ESCAPE, {.Cmd}) do open_dashboard()
}

draw_toast :: proc() {
	if app.toast == "" do return

	age := ui.t - app.toast_t
	if age > 2.5 do return

	wake_in(2.5 - age + 0.01)
	if ui.open(
		{
			float = {to = .Window, on = .Bottom, self = .Top, offset = {0, -120}, z = 350},
			height = ui.fixed(36),
			padding = {x = 16},
			justify = .Center,
			surface = .Toast,
		},
	) {
		ui.text(app.toast, {static = true})
	}
}
