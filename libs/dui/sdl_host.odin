#+build !js
#+private
package dui

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import sdl "libs/sdl3"

Sdl_Host :: struct {
	stats:            Stats,
	window:           ^sdl.Window,
	win:              Window,
	ui:               UI,
	out:              ^Output,
	use_fake:         bool,
	quit:             bool,
	start:            u64,
	more_frames:      bool,
	check_skip:       bool,
	// A button release held for the next frame (splits_click).
	held_up:          sdl.Event,
	holding_up:       bool,
	rendered_at:      u64,
	script:           Script,
	frames:           int,
	paints:           int,
	paint_at:         f64,
	// The longest frame since the script's frames:mark, in wall time, for expect-frame-ms.
	slowest_ns:       u64,
	app:              App_Proc,
	data:             rawptr,
	trace:            Trace,
	saved_path:       string,
	normal_frame:     [4]i32,
	fullscreen_at:    f64,
	fullscreen_until: f64,
	config:           Config,
	// Windows opened with open_window; each runs the app with its own UI. main points
	// back from them to the first window's host.
	windows:          [dynamic]^Sdl_Host,
	main:             ^Sdl_Host,
	want_windows:     int,
	// Set while the loop waits for events, the only time live_resize_watch may run a frame, with
	// the context the loop runs in.
	waiting:          bool,
	wait_context:     runtime.Context,
	// A live resize is under way: set by its first step, cleared when the wait returns.
	live_resize:      bool,
	live_size:        [2]i32,
}

DEFAULT_WINDOW_SIZE :: [2]i32{1100, 760}
SDL_MAX_RERUNS :: 5
NS_PER_SECOND :: 1e9
NS_PER_MS :: 1e6

now :: proc(host: ^Sdl_Host) -> f64 {
	real := f64(sdl.GetTicksNS() - host.start) / NS_PER_SECOND
	when DUI_TEST {
		return script_now(host, real)
	} else {
		return real
	}
}

when DUI_TEST {
	@(private)
	serve_text_cache: struct {
		ready:     bool,
		sdl_ready: bool,
		key:       string,
		renderer:  Renderer,
		fonts:     Font_Set,
	}

	@(private)
	serve_font_key :: proc(config: Config, density: f32) -> string {
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(
			&b,
			"%v|%s|%s|%s|%s|%s|%s",
			density,
			config.font,
			config.font_bold,
			config.font_mono,
			config.font_medium,
			config.font_italic,
			config.font_bold_italic,
		)
		for fb in config.fallbacks {
			fmt.sbprintf(&b, "|%s", fb)
		}
		return strings.to_string(b)
	}

	@(private)
	serve_text_shutdown :: proc() {
		if serve_text_cache.ready {
			text_destroy(&serve_text_cache.renderer)
			delete(serve_text_cache.key)
			serve_text_cache.renderer = {}
			serve_text_cache.key = ""
			serve_text_cache.ready = false
		}
		if serve_text_cache.sdl_ready {
			sdl.Quit()
			serve_text_cache.sdl_ready = false
		}
	}
}

@(private)
shape_tramp :: proc(user: rawptr, font: Font, size: f32, text: string, rtl: bool, out: ^Shaped) {
	when DUI_TEST {
		if serve.on && script_args.no_gpu && serve_text_cache.ready {
			gpu_shape(&serve_text_cache.renderer, font, size, text, rtl, out)
			return
		}
	}
	host := (^Sdl_Host)(user)
	gpu_shape(&host.win.gpu, font, size, text, rtl, out)
}

@(private)
image_tramp :: proc(user: rawptr, src: string) -> Image_Info {
	host := (^Sdl_Host)(user)
	when DUI_TEST {
		if script_args.no_gpu {
			out_println("FAIL image needs a rendered run:", src)
			host.script.fails += 1
			host.quit = true
			return {}
		}
	}
	return gpu_image_info(&host.win.gpu, src)
}

@(private)
substitutions_panel_tramp :: proc(user: rawptr) {
	system_substitutions_panel()
}

// Only a wake from the app can be answered by Config.poll. Library wakes
// (decoded images, accessibility, menus) share the SDL event across windows.
APP_WAKE_CODE :: 3

@(private)
wake_tramp :: proc(user: rawptr) {
	host := (^Sdl_Host)(user)
	event: sdl.Event
	event.type = sdl.EventType(host.win.wake_event)
	event.user.code = APP_WAKE_CODE
	_ = sdl.PushEvent(&event)
}

host_open :: proc(host: ^Sdl_Host, config: Config) -> bool {
	config := config
	// dui draws the text being composed in the field. Without this, SDL on X11 asks the input
	// method to draw it in a window of its own, and ibus without a panel draws nothing; on Windows
	// SDL sends no composition at all and the IME draws it in its own window. The candidate list
	// stays the input method's.
	when ODIN_OS == .Linux || ODIN_OS == .Windows {
		_ = sdl.SetHint(sdl.HINT_IME_IMPLEMENTED_UI, "composition")
	}
	when DUI_TEST {
		script_parse_args()
		script_load(&host.script)
		script_hidden := false
		if host.script.active && !script_args.show {
			script_hidden = !script_app_shows_window(&host.script)
		}
		windowless = script_args.no_gpu
		if script_hidden && script_windowless(&host.script, config) do windowless = true
		if windowless {
			_ = sdl.SetHintWithPriority(sdl.HINT_VIDEO_DRIVER, "dummy", .OVERRIDE)
		}
	}
	reuse_sdl := false
	when DUI_TEST {
		reuse_sdl = serve.on && script_args.no_gpu && serve_text_cache.sdl_ready
	}
	if reuse_sdl {
		sdl.FlushEvents(.FIRST, .LAST)
	} else {
		if !sdl.Init({.VIDEO}) {
			fmt.eprintln("SDL_Init:", sdl.GetError())
			return false
		}
		// macOS sends one for each step as it adjusts the screen's brightness, some hundred in a
		// row, and nothing here depends on it, while every event draws a frame.
		sdl.SetEventEnabled(.WINDOW_HDR_STATE_CHANGED, false)
		when DUI_TEST {
			if serve.on && script_args.no_gpu do serve_text_cache.sdl_ready = true
		}
	}

	host.start = sdl.GetTicksNS()
	flags: sdl.WindowFlags = {.RESIZABLE, .HIGH_PIXEL_DENSITY}
	size := config.size
	if size == {} {
		size = DEFAULT_WINDOW_SIZE
	}
	when DUI_TEST {
		if script_args.no_gpu && !script_no_gpu_ok(&host.script, config) {
			script_free(&host.script)
			if !serve_text_cache.sdl_ready do sdl.Quit()
			return false
		}
		host.use_fake = host.script.active
		clip_scripted = host.use_fake
		os_drag.scripted = host.script.active
		if script_hidden do flags += {.HIDDEN}
		if script_args.show do config.hidden = false
		if host.script.size != {} {
			size = host.script.size
		}
	}
	units := display_units()
	size = saved_open(host, config, to_units(size, units))
	maximize := config.maximize && !host.ui.saved.has_frame
	when DUI_TEST {
		if host.script.size != {} do maximize = false
	}
	// Created at the usable size, so the first frame is drawn for it.
	if maximize {
		usable: sdl.Rect
		if sdl.GetDisplayUsableBounds(sdl.GetPrimaryDisplay(), &usable) {
			size = {usable.w, usable.h}
		}
	}

	if config.hidden do flags += {.HIDDEN}
	// Set up hidden and shown at the end: SDL marks a window maximized when it resizes while
	// visible and zoomed, then un-zooms it on the next hide and show (its zoom: toggles).
	shown := .HIDDEN not_in flags
	host.window = sdl.CreateWindow(config.title, size.x, size.y, flags + {.HIDDEN})
	if host.window == nil {
		fmt.eprintln("SDL_CreateWindow:", sdl.GetError())
		return false
	}
	if config.min_size != {} {
		min_size := to_units(config.min_size, window_units(host.window))
		_ = sdl.SetWindowMinimumSize(host.window, min_size.x, min_size.y)
	}
	saved_place(host)
	when ODIN_OS == .Windows {
		fit := !maximize && !host.ui.saved.has_frame
		when DUI_TEST {
			if host.script.active do fit = false
		}
		if fit do window_fit_screen(host.window)
	}
	host.config = config

	dui_host := Host {
		user                = host,
		platform            = NATIVE_PLATFORM,
		shape               = shape_tramp,
		file_panel          = file_panel_show,
		image               = image_tramp,
		wake                = wake_tramp,
		substitutions_panel = substitutions_panel_tramp,
		native_menus        = ODIN_OS == .Darwin && !config.drawn_menus && !host.script.active,
		os_drag             = ODIN_OS == .Darwin,
	}
	window_clipboard(&dui_host)
	ui_init(&host.ui, dui_host)
	if styles, ok := config.styles.?; ok {
		host.ui.styles = styles
	}
	host.ui.vibrancy = config.vibrancy && system_vibrancy(host.window)

	host.ui.title = strings.clone(string(config.title))
	host.win.title = strings.clone(host.ui.title)
	host.win.fixed_prefs = host.script.active
	host.win.quit_on_close = config.quit_on_close
	host.win.custom_titlebar = config.custom_titlebar
	host.win.maximize = maximize
	host.win.hz = config.hz
	when DUI_TEST do if script_args.hz > 0 do host.win.hz = script_args.hz
	if windowless && !script_args.no_gpu do host.win.scale = WINDOWLESS_SCALE
	window_attach(&host.win, host.window, &host.ui)
	if DUI_TEST && script_args.no_gpu {
		// The same shaper and fonts drive layout and hit testing. With no device the
		// window frame helpers skip rasterization, uploads and presentation.
		r := &host.win.gpu
		r.window = host.window
		r.density = host.ui.density
		r.hz = host.win.hz
		refresh_rate(r)
		when DUI_TEST {
			if serve.on {
				key := serve_font_key(config, host.ui.density)
				if !serve_text_cache.ready || serve_text_cache.key != key {
					if serve_text_cache.ready {
						text_destroy(&serve_text_cache.renderer)
						delete(serve_text_cache.key)
					}
					serve_text_cache.renderer = {}
					serve_text_cache.renderer.density = host.ui.density
					if !text_init(&serve_text_cache.renderer) do return false
					serve_text_cache.fonts = load_fonts(&serve_text_cache.renderer, config)
					serve_text_cache.key = strings.clone(key)
					serve_text_cache.ready = true
				}
				host.ui.fonts = serve_text_cache.fonts
			} else {
				if !text_init(r) do return false
				host.ui.fonts = load_fonts(r, config)
			}
		}
	} else if !window_gpu_open(&host.win, host_gpu_setup, host) {
		return false
	}
	when DUI_TEST do host.win.ignore_occlusion = host.script.active && !host.script.activates
	if shown {
		_ = sdl.ShowWindow(host.window)
		window_sync_visible(&host.win)
	}

	_ = sdl.AddEventWatch(live_resize_watch, host)
	when DUI_TRACE do trace_open(host)
	return true
}

// Hands the renderer what it needs from the config and loads the fonts, in the same order
// each time so the font handles stay valid after the GPU device is recreated.
@(private)
host_gpu_setup :: proc(renderer: ^Renderer, user: rawptr) {
	host := (^Sdl_Host)(user)
	renderer.image_source = host.config.image_source
	renderer.draw_host = host.config.draw_host
	if host.config.own_fonts {
		if host.config.gpu_setup != nil do host.config.gpu_setup(&host.ui, renderer, host.data)
		return
	}

	host.ui.fonts = load_fonts(renderer, host.config)
	if host.config.gpu_setup != nil do host.config.gpu_setup(&host.ui, renderer, host.data)
}

load_fonts :: proc(renderer: ^Renderer, config: Config) -> Font_Set {
	regular := first_font(default_fonts[:])
	if config.font != nil {
		regular = config.font
	}

	bold := regular
	if config.font_bold != nil {
		bold = config.font_bold
	}

	mono := first_font(default_mono_fonts[:])
	if config.font_mono != nil {
		mono = config.font_mono
	}

	medium := regular
	if config.font_medium != nil {
		medium = config.font_medium
	}

	italic := regular
	if config.font_italic != nil {
		italic = config.font_italic
	}

	medium_weight: u16 = MEDIUM_WEIGHT
	if config.font_medium != nil {
		medium_weight = AS_DESIGNED
	}

	bold_weight: u16 = BOLD_WEIGHT
	if config.font_bold != nil {
		bold_weight = AS_DESIGNED
	}

	regular_font := add_font(renderer, regular, REGULAR_WEIGHT)
	medium_font := add_font(renderer, medium, medium_weight)
	bold_font := add_font(renderer, bold, bold_weight)
	mono_font := add_font(renderer, mono, REGULAR_WEIGHT)
	italic_font := add_font(renderer, italic, REGULAR_WEIGHT, config.font_italic == nil)

	bold_italic_font: Font
	if config.font_bold_italic != nil {
		bold_italic_font = add_font(renderer, config.font_bold_italic, AS_DESIGNED)
	} else {
		bold_italic_font = add_font(renderer, bold, bold_weight, true)
	}

	fallbacks := config.fallbacks
	if fallbacks == nil {
		fallbacks = default_fallbacks[:]
	}
	for fallback in fallbacks {
		add_fallback(renderer, fallback)
	}
	if config.fallbacks == nil && os.exists(string(default_emoji_font)) {
		add_fallback(renderer, default_emoji_font)
	}

	return {
		regular = regular_font,
		medium = medium_font,
		bold = bold_font,
		mono = mono_font,
		italic = italic_font,
		bold_italic = bold_italic_font,
	}
}

MEDIUM_WEIGHT :: 500

when ODIN_OS == .Darwin {
	NATIVE_PLATFORM :: Platform.Mac
} else when ODIN_OS == .Windows {
	NATIVE_PLATFORM :: Platform.Windows
} else {
	NATIVE_PLATFORM :: Platform.Linux
}

when ODIN_OS == .Darwin {
	default_fonts := [?]cstring {
		"/System/Library/Fonts/SFNS.ttf",
		"/System/Library/Fonts/Helvetica.ttc",
	}
	default_mono_fonts := [?]cstring {
		"/System/Library/Fonts/SFNSMono.ttf",
		"/System/Library/Fonts/Menlo.ttc",
	}
	default_fallbacks := [?]cstring {
		"/System/Library/Fonts/ヒラギノ角ゴシック W3.ttc",
		"/System/Library/Fonts/GeezaPro.ttc",
		"/System/Library/Fonts/SFHebrew.ttf",
		"/System/Library/Fonts/Apple Symbols.ttf",
	}
	default_emoji_font: cstring = "/System/Library/Fonts/Apple Color Emoji.ttc"
} else when ODIN_OS == .Windows {
	// Names in the Fonts folder, which sdl_fonts_windows.odin puts in front at startup. Segoe UI
	// covers Arabic, Hebrew and other scripts Segoe UI Variable lacks; Yu Gothic draws Han as
	// Japanese, as Hiragino does on macOS.
	default_fonts := [?]cstring{"SegUIVar.ttf", "segoeui.ttf"}
	default_mono_fonts := [?]cstring{"CascadiaMono.ttf", "consola.ttf"}
	default_fallbacks := [?]cstring {
		"segoeui.ttf",
		"YuGothR.ttc",
		"msyh.ttc",
		"malgun.ttf",
		"Nirmala.ttc",
		"LeelawUI.ttf",
		"ebrima.ttf",
		"seguisym.ttf",
	}
	default_emoji_font: cstring = "seguiemj.ttf"
} else {
	// Debian's paths; the Linux test image (tests/linux) installs these.
	default_fonts := [?]cstring {
		"/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf",
		"/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
	}
	default_mono_fonts := [?]cstring {
		"/usr/share/fonts/truetype/noto/NotoSansMono-Regular.ttf",
		"/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
	}
	default_fallbacks := [?]cstring {
		"/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
		"/usr/share/fonts/truetype/noto/NotoSansArabic-Regular.ttf",
		"/usr/share/fonts/truetype/noto/NotoSansHebrew-Regular.ttf",
		"/usr/share/fonts/truetype/noto/NotoSansSymbols2-Regular.ttf",
	}
	default_emoji_font: cstring = "/usr/share/fonts/truetype/noto/NotoColorEmoji.ttf"
}

@(private)
first_font :: proc(paths: []cstring) -> cstring {
	for path in paths {
		if os.exists(string(path)) do return path
	}
	return paths[0]
}

host_close :: proc(host: ^Sdl_Host) {
	sdl.RemoveEventWatch(live_resize_watch, host)
	for extra in host.windows {
		extra_close(extra)
	}
	delete(host.windows)
	when DUI_TRACE do trace_close(host)
	saved_close(host)
	when DUI_TEST do if script_args.no_gpu && !serve.on do text_destroy(&host.win.gpu)
	window_close_gpu(host)
	when DUI_TEST do script_free(&host.script)
	keep_sdl := false
	when DUI_TEST {
		keep_sdl = serve.on && script_args.no_gpu && serve_text_cache.sdl_ready
	}
	if keep_sdl {
		sdl.FlushEvents(.FIRST, .LAST)
	} else {
		sdl.Quit()
		// SDL_Quit drops the event watch that counts clipboard changes.
		when ODIN_OS != .Darwin && ODIN_OS != .Windows do clip_watching = false
	}
}

@(private)
window_close_gpu :: proc(host: ^Sdl_Host) {
	window_detach(&host.win)
	clip_promise_resolve()
	ui_destroy(&host.ui)
	sdl.DestroyWindow(host.window)
}

@(private)
extra_close :: proc(extra: ^Sdl_Host) {
	window_close_gpu(extra)
	free(extra)
}

// Opens a window like the first: same app, config and size, with its own UI and GPU device,
// cascaded down and right from the key window as AppKit places new document windows.
@(private)
extra_open :: proc(host: ^Sdl_Host) -> ^Sdl_Host {
	from := key_host(host)
	w, h: i32
	_ = sdl.GetWindowSize(from.window, &w, &h)
	flags: sdl.WindowFlags = {.RESIZABLE, .HIGH_PIXEL_DENSITY}
	// Shown once attached, as the first window is: AccessKit on Windows needs it hidden till then.
	shown := .HIDDEN not_in sdl.GetWindowFlags(host.window)

	extra := new(Sdl_Host)
	extra^ = {
		main     = host,
		app      = host.app,
		data     = host.data,
		config   = host.config,
		start    = host.start,
		use_fake = host.use_fake,
	}
	extra.window = sdl.CreateWindow(host.config.title, w, h, flags + {.HIDDEN})
	if extra.window == nil {
		fmt.eprintln("SDL_CreateWindow:", sdl.GetError())
		free(extra)
		return nil
	}
	window_cascade(extra.window, from.window)
	dui_host := host.ui.host
	dui_host.user = extra
	ui_init(&extra.ui, dui_host)
	extra.ui.styles = host.ui.styles
	extra.ui.title = strings.clone(host.ui.title)
	extra.win = {
		title           = strings.clone(host.ui.title),
		fixed_prefs     = host.win.fixed_prefs,
		quit_on_close   = host.win.quit_on_close,
		custom_titlebar = host.win.custom_titlebar,
		hz              = host.win.hz,
		scale           = host.win.scale,
		wake_event      = host.win.wake_event,
		settings_event  = host.win.settings_event,
		extra           = true,
	}
	window_attach(&extra.win, extra.window, &extra.ui)
	if !window_gpu_open(&extra.win, host_gpu_setup, extra) {
		window_close_gpu(extra)
		free(extra)
		return nil
	}
	when DUI_TEST do extra.win.ignore_occlusion = host.win.ignore_occlusion
	if shown {
		_ = sdl.ShowWindow(extra.window)
		window_sync_visible(&extra.win)
	}
	append(&host.windows, extra)
	return extra
}

@(private)
open_window_count :: proc(host: ^Sdl_Host) -> int {
	first := host
	if host.main != nil do first = host.main

	open := 0
	if !first.win.closed do open += 1
	for extra in first.windows {
		if !extra.win.closed do open += 1
	}
	return open
}

// The window that has focus, else the newest one.
@(private)
key_host :: proc(host: ^Sdl_Host) -> ^Sdl_Host {
	if host.ui.window_focused do return host

	for extra in host.windows {
		if extra.ui.window_focused do return extra
	}
	if len(host.windows) > 0 {
		return host.windows[len(host.windows) - 1]
	}
	return host
}

// Events for one window go to its host. Input with no window goes to the key one, and app-wide
// changes reach every window.
@(private)
dispatch :: proc(host: ^Sdl_Host, event: ^sdl.Event) {
	if len(host.windows) == 0 {
		handle(host, event)
		return
	}
	id: sdl.WindowID
	input := true
	#partial switch event.type {
	case .WINDOW_FIRST ..= .WINDOW_LAST:
		id = event.window.windowID
	case .KEY_DOWN, .KEY_UP:
		id = event.key.windowID
	case .TEXT_INPUT:
		id = event.text.windowID
	case .TEXT_EDITING:
		id = event.edit.windowID
	case .MOUSE_MOTION:
		id = event.motion.windowID
	case .MOUSE_BUTTON_DOWN, .MOUSE_BUTTON_UP:
		id = event.button.windowID
	case .MOUSE_WHEEL:
		id = event.wheel.windowID
	case .DROP_BEGIN, .DROP_POSITION, .DROP_TEXT, .DROP_COMPLETE:
		id = event.drop.windowID
	case .SYSTEM_THEME_CHANGED, .DISPLAY_FIRST ..= .DISPLAY_LAST:
		handle(host, event)
		for extra in host.windows {
			handle(extra, event)
		}
		return
	case:
		input = false
	}
	if u32(event.type) == host.win.settings_event {
		handle(host, event)
		for extra in host.windows {
			handle(extra, event)
		}
		return
	}
	target := host
	if id != 0 {
		for extra in host.windows {
			if sdl.GetWindowID(extra.window) == id {
				target = extra
			}
		}
	} else if input {
		target = key_host(host)
	}
	handle(target, event)
}

// A release that comes in the same batch of events as its press waits for the next frame, so
// that frame sees the button down, as widgets that act on a held press need (selecting a word on
// a double click). A touchpad tap on Linux sends both at once.
@(private)
splits_click :: proc(host: ^Sdl_Host, event: ^sdl.Event) -> bool {
	if event.type != .MOUSE_BUTTON_UP || host.ui.host.platform == .Mac do return false

	target := host
	for extra in host.windows {
		if sdl.GetWindowID(extra.window) == event.button.windowID do target = extra
	}
	for pressed in target.ui.pointer.pressed {
		if pressed do return true
	}
	return false
}

// Runs a frame in every extra window, opens the ones asked for and closes the closed ones.
@(private)
extra_frames :: proc(host: ^Sdl_Host) {
	for host.want_windows > 0 {
		when DUI_TEST {
			if script_args.no_gpu {
				out_println("FAIL extra windows need a rendered run")
				host.script.fails += 1
				host.quit = true
				return
			}
		}
		host.want_windows -= 1
		if extra := extra_open(host); extra != nil {
			frame(extra)
			if !host.script.active && !host.config.hidden {
				_ = sdl.ShowWindow(extra.window)
				_ = sdl.RaiseWindow(extra.window)
			}
		}
	}
	for extra_idx := len(host.windows) - 1; extra_idx >= 0; extra_idx -= 1 {
		extra := host.windows[extra_idx]
		invariant(extra.main == host, "dui: extra window points at another main host")
		if extra.win.closed {
			ordered_remove(&host.windows, extra_idx)
			extra_close(extra)
			continue
		}
		if window_paused(&extra.win) && !host_pending_input(extra) {
			_ = window_trim_if_idle(&extra.win)
			continue
		}
		frame(extra)
	}
}

// Even while occluded/minimized, run a CPU frame (without GPU paint) when real input
// arrived (e.g. an a11y press, close/quit prompt, file drop, or closed file panel).
@(private)
host_pending_input :: proc(h: ^Sdl_Host) -> bool {
	return(
		h.ui.dirty ||
		sync.atomic_load(&h.win.a11y_dirty) ||
		has_input(&h.ui) ||
		h.ui.shell.close_now ||
		h.ui.shell.quit_now ||
		h.ui.shell.close_requested ||
		h.ui.shell.quit_requested ||
		h.ui.shell.panel_done ||
		len(h.ui.shell.incoming) > 0 \
	)
}

@(private)
any_window_active :: proc(host: ^Sdl_Host) -> bool {
	if !window_paused(&host.win) do return true
	for extra in host.windows {
		if !window_paused(&extra.win) do return true
	}
	return false
}

// How long the loop may sleep before some window needs a frame; -1 waits for an event.
@(private)
extra_timeout :: proc(host: ^Sdl_Host, timeout: i32) -> i32 {
	timeout := timeout
	for extra in host.windows {
		if window_paused(&extra.win) {
			if len(extra.ui.pending) > 0 do return 0
			continue
		}
		if extra.out == nil || extra.out.rerun || extra.want_windows > 0 {
			return 0
		}
		wake_ms: i32 = -1
		if extra.more_frames || extra.out.next_frame {
			wake_ms = window_frame_wait(&extra.win)
		} else if extra.out.wake_at > 0 {
			wake_in := extra.out.wake_at - now(extra)
			wake_ms = max(i32(wake_in * 1000) + 1, 0)
		}
		if wake_ms >= 0 {
			if timeout < 0 {
				timeout = wake_ms
			} else {
				timeout = min(timeout, wake_ms)
			}
		}
	}
	if host.want_windows > 0 do return 0

	return timeout
}

@(private)
extra_all_quiet :: proc(host: ^Sdl_Host) -> bool {
	for extra in host.windows {
		if extra.win.closed || host_pending_input(extra) do return false
		if window_paused(&extra.win) do continue
		if extra.ui.repaint do return false
		if extra.out == nil || extra.out.rerun || extra.more_frames || extra.out.next_frame {
			return false
		}
		if extra.out.wake_at > 0 && now(extra) >= extra.out.wake_at {
			return false
		}
	}
	return true
}

handle :: proc(host: ^Sdl_Host, event: ^sdl.Event) {
	if host.config.on_event != nil do host.config.on_event(&host.ui, event, host.data)
	host.win.open_windows = open_window_count(host)
	changes := window_event(&host.win, event)
	if .Quit in changes {
		host.quit = true
		if host.main != nil do host.main.quit = true
	}
}

@(private)
run_app :: proc(host: ^Sdl_Host) {
	zone(.App)
	count(.Builds)
	host.app(&host.ui, host.data)
}

// Between rendering and presenting: the render time, and the scripts' screenshots.
@(private)
host_rendered :: proc(win: ^Window) {
	host := container_of(win, Sdl_Host, "win")
	host.rendered_at = sdl.GetTicksNS()
	when DUI_TEST do script_rendered(host)
	if host.config.on_rendered != nil do host.config.on_rendered(&host.ui, &host.win.gpu, host.data)
}

// The frame of a pointer move that pointer_move_unseen said needs none must show what the frame
// before it did.
@(private)
skip_check :: proc(host: ^Sdl_Host, hash: u64, cursor: Cursor, wake_at: f64, passes: int) {
	out := host.out
	wakes_sooner := out.wake_at != 0 && (wake_at == 0 || out.wake_at < wake_at - 1e-6)
	if wakes_to_remeasure(&host.ui) do wakes_sooner = false
	what: string
	switch {
	case passes > 1:
		what = "it built twice"
	case host.ui.last_hash != hash:
		what = "the paint changed"
	case out.a11y_changed:
		what = "the accessibility tree changed"
	case out.cursor != cursor:
		what = "the cursor changed"
	case out.next_frame:
		what = "it asked for another frame"
	case wakes_sooner:
		what = "it asked to wake sooner"
	case len(out.announce) > 0:
		what = "it announced something"
	case:
		return
	}

	host.stats.wrong_skips += 1
	pos := host.ui.pointer.raw_pos
	said := fmt.tprintf(
		"FAIL a pointer move to %.0f,%.0f would have run no frame, but %s",
		pos.x,
		pos.y,
		what,
	)
	when DUI_TEST {
		if host.script.active {
			out_println(said)
			host.script.fails += 1
			return
		}
	}
	fmt.eprintln(said)
}

frame :: proc(host: ^Sdl_Host) {
	frame_start := sdl.GetTicksNS()
	defer host.slowest_ns = max(host.slowest_ns, sdl.GetTicksNS() - frame_start)
	busy := host.config.busy != nil && host.config.busy(&host.ui, host.data)
	host.win.keep_a11y = host.config.keep_a11y_tree
	when DUI_TEST {
		script_host := host.main if host.main != nil else host
		host.win.keep_a11y ||= script_host.script.active
	}
	window_frame_begin(&host.win, busy)

	window_width, window_height: i32
	_ = sdl.GetWindowSize(host.window, &window_width, &window_height)
	window_size := Vec2{f32(window_width), f32(window_height)} / window_units(host.window)

	check_skip := host.check_skip
	host.check_skip = false
	hash_before := host.ui.last_hash
	cursor_before: Cursor
	wake_before: f64
	if check_skip {
		cursor_before = host.out.cursor
		wake_before = host.out.wake_at
		// An animation's next frame was due soon anyway, so this frame shows it further along:
		// what changed is time, not the move, and skipping the move was right.
		until_wake := wake_before - host.ui.time
		if wake_before > 0 && until_wake <= FRAME_WAKE + WAKE_LATE + 1e-6 {
			check_skip = false
		}
	}

	build_ns, end_ns: u64
	passes := 0
	for _ in 0 ..< SDL_MAX_RERUNS {
		passes += 1
		frame_begin(&host.ui, window_size, now(host))

		build_start := sdl.GetTicksNS()
		run_app(host)
		build_end := sdl.GetTicksNS()
		host.out = frame_end(&host.ui)
		end_ns += sdl.GetTicksNS() - build_end
		build_ns += build_end - build_start

		host.frames += 1
		host.stats.builds += 1
		host.win.open_windows = open_window_count(host)
		window_collect(&host.win, host.out)
		when DUI_TEST do script_access_frame(host)

		if !host.out.rerun do break
	}

	out := host.out
	if check_skip do skip_check(host, hash_before, cursor_before, wake_before, passes)
	host.stats.build_ms = f64(build_ns) / NS_PER_MS
	host.stats.end_ms = f64(end_ns) / NS_PER_MS
	host.stats.nodes = len(host.ui.nodes)
	host.stats.commands = len(out.commands)

	commands := out.commands
	when DUI_TEST do commands = script_overlay(host, commands)
	host.win.on_rendered = host_rendered
	direct_ok := host.config.on_rendered == nil
	when DUI_TEST {
		if host.script.pending_shot != "" || host.script.record.on {
			direct_ok = false
		}
	}
	host.win.direct_ok = direct_ok
	skip_paint := false
	when DUI_TEST {
		in_fast_phase :=
			(host.script.idle && out.next_frame && now(host) + 0.05 < host.script.idle_until) ||
			now(host) < host.script.wait_until ||
			len(host.script.queue) > 0
		skip_paint =
			host.script.active &&
			host.win.offscreen &&
			!script_args.no_gpu &&
			!host.script.record.on &&
			script_unseen(host) &&
			host.script.pending_shot == "" &&
			!host.script.needs_each_paint &&
			in_fast_phase &&
			sdl.GetTicksNS() >= host.script.hold_until &&
			host.paints > 0 &&
			!host.more_frames &&
			!host.win.gpu.held
		// Pictures load only once a frame has drawn them. An app that says what it looks at waits
		// for them itself (renderer_unfinished).
		if skip_paint && script_hooks.unseen == nil {
			for &cmd in commands {
				if cmd.kind == .Image || cmd.kind == .Svg {
					skip_paint = false
					break
				}
			}
		}
	}
	render_start := sdl.GetTicksNS()
	if skip_paint {
		host.win.painted = false
		host.paint_at = now(host)
	} else if window_paint(&host.win, out, commands) {
		host.stats.render_ms = f64(host.rendered_at - render_start) / NS_PER_MS
		host.stats.present_ms = f64(sdl.GetTicksNS() - host.rendered_at) / NS_PER_MS
		host.stats.paints += 1
		host.paints += 1
		host.paint_at = now(host)
	} else if window_paused(&host.win) || (!host.more_frames && !out.next_frame) {
		allow_trim := true
		when DUI_TEST {
			if host.script.record.on || host.script.pending_shot != "" {
				allow_trim = false
			}
		}
		if allow_trim do _ = window_trim_if_idle(&host.win)
	}

	more, gpu_ok := window_frame_end(&host.win)
	host.more_frames = more
	if !gpu_ok {
		host.quit = true
		return
	}

	if window_flush(&host.win) {
		host.more_frames = true
	}
	if host.config.after_frame != nil {
		host.config.after_frame(&host.ui, host.data)
		host.out.next_frame = host.ui.next_frame
		host.out.wake_at = host.ui.wake_at
	}
	if host.main == nil {
		saved_frame(host)
	}
}

wake_frame :: proc(host: ^Sdl_Host) {
	window_wake(&host.win)
}

// While a window is resized, macOS and Windows run their own event loop and SDL_WaitEvent doesn't
// return until the drag ends. SDL sends WINDOW_EXPOSED with data1 = 1 to event watches at 60 Hz
// meanwhile, so frames are drawn from here: on each resize as it happens, which keeps the content
// in step with the window's edge, and on the timer for animations. Linux and the web never send it.
@(private)
live_resize_watch :: proc "c" (user: rawptr, event: ^sdl.Event) -> bool {
	// SDL runs watches on the thread that pushed the event.
	if event.type != .WINDOW_EXPOSED && event.type != .WINDOW_RESIZED && event.type != .WINDOW_PIXEL_SIZE_CHANGED do return true
	if !sdl.IsMainThread() do return true

	host := (^Sdl_Host)(user)
	if !host.waiting || host.quit do return true

	live_step := false
	#partial switch event.type {
	case .WINDOW_EXPOSED:
		live_step = event.window.data1 == 1
		if live_step do host.live_resize = true
	case .WINDOW_RESIZED, .WINDOW_PIXEL_SIZE_CHANGED:
		live_step = host.live_resize
	}
	if !live_step do return true

	context = host.wait_context
	host.waiting = false
	defer host.waiting = true
	target := host
	for extra in host.windows {
		if sdl.GetWindowID(extra.window) == event.window.windowID do target = extra
	}
	live_resize_frame(target)
	return true
}

// Runs at 60 Hz during the drag: draws when the size changed or something animates.
@(private)
live_resize_frame :: proc(host: ^Sdl_Host) {
	pixel_size: [2]i32
	_ = sdl.GetWindowSizeInPixels(host.window, &pixel_size.x, &pixel_size.y)
	resized := pixel_size != host.live_size
	animating := host.more_frames || (host.out != nil && host.out.next_frame)
	if !resized && !animating do return

	host.live_size = pixel_size
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	if resized {
		window_titlebar_measure(&host.win)
		window_repaint(&host.win)
	}
	host.win.gpu.live_resize = true
	frame(host)
	host.win.gpu.live_resize = false
}
