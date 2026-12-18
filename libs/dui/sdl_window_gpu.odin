#+build !js
package dui

import "core:fmt"
import sdl "libs/sdl3"

// The GPU side of a Window: a device on it and the renderer that paints dui's commands, calling
// the draw_host callbacks of regions in place. dui.run paints this way; an app with its own loop
// calls window_gpu_open once after window_attach, then each frame:
//
//	window_frame_begin(win)                // before building the UI
//	... frame_begin, the app, frame_end ...
//	window_apply(win, out)
//	window_paint(win, out)
//	more := window_frame_end(win)          // true: run another frame soon

// Loads the app's fonts into the renderer. It runs again when the device is recreated, so it
// must load them in the same order each time to keep the Font handles valid.
Gpu_Setup :: proc(renderer: ^Renderer, user: rawptr)

// Opens the GPU device and the renderer. When the app gives dui no shaper (Host.shape), text is
// shaped and images are loaded by this renderer, and Host.user becomes the Window if it was nil.
window_gpu_open :: proc(win: ^Window, setup: Gpu_Setup = nil, user: rawptr = nil) -> bool {
	win.gpu_setup = setup
	win.gpu_user = user
	if !window_gpu_create(win) do return false

	ui := win.ui
	if ui.host.shape == nil {
		if ui.host.user == nil do ui.host.user = win
		ui.host.shape = window_shape
		ui.host.image = window_image
		if ui.host.wake == nil do ui.host.wake = window_wake_tramp
	}
	ui.density = win.gpu.density
	win.painted = false
	return true
}

// The renderer painting the window, for draw_host callbacks and offscreen work.
window_renderer :: proc(win: ^Window) -> ^Renderer {
	if win.gpu_device == nil do return nil

	return &win.gpu
}

// Before the frame's UI is built: starts the frame's time budget and takes the fonts and images
// that arrived. `busy`: the app is animating or following the pointer, so background work
// (rasters, uploads) gets less of the frame. `start`: when the frame began (real_ms), if not now.
window_frame_begin :: proc(win: ^Window, busy := false, start := -1.0) {
	if win.gpu_device == nil do return

	if renderer_frame_begin(&win.gpu, busy, start) {
		win.painted = false
	}
}

// The host also installs a timing callback, which permits direct presentation.
@(private)
window_readback :: proc(win: ^Window) -> bool {
	return win.on_rendered != nil && !win.direct_ok
}

// Paints the frame's commands (out.commands unless given) and presents them, when they changed,
// the window needs it, or the last paint was left incomplete. Returns whether it painted.
window_paint :: proc(win: ^Window, out: ^Output, commands: []Command = nil) -> bool {
	if win.gpu_device == nil || win.headless do return false
	if window_paused(win) {
		if out.changed do win.painted = false
		return false
	}
	if !out.changed && win.painted do return false

	when ODIN_OS == .Linux {
		// Readback can draw after ShowWindow but before WINDOW_SHOWN is dispatched.
		if win.gpu.reset_swapchain && .HIDDEN not_in sdl.GetWindowFlags(win.window) {
			if !sdl.SetGPUSwapchainParameters(win.gpu_device, win.window, .SDR, .VSYNC) {
				win.gpu.lost = true
				return false
			}
			win.gpu.reset_swapchain = false
		}
	}

	commands := commands
	if commands == nil do commands = out.commands
	force_present := !win.painted
	direct := !window_readback(win)
	render(
		&win.gpu,
		commands,
		out.clear_color,
		has_gpu = out.has_gpu,
		direct = direct,
		force_present = force_present,
	)
	if win.gpu.frame_skipped {
		win.gpu.frame_skipped = false
		win.painted = true
		return false
	}
	if win.on_rendered != nil do win.on_rendered(win)
	present(&win.gpu)
	win.painted = true
	win.last_paint_ns = sdl.GetTicksNS()
	win.idle_trimmed = false
	return true
}

// After painting: true when the renderer wants another frame (rasters or images still coming, or a
// paint left for later). Recreates the device if it was lost; false when that failed.
window_frame_end :: proc(win: ^Window) -> (more: bool, ok: bool) {
	if win.gpu_device == nil do return false, true

	more = renderer_frame_end(&win.gpu)
	if more do win.painted = false

	if win.gpu.lost {
		if !window_gpu_recover(win) {
			fmt.eprintln("dui: could not recreate the GPU device:", sdl.GetError())
			return false, false
		}
		more = true
	}
	return more, true
}

// With Window.hz set, the milliseconds to wait before starting the next frame so frames come at
// that rate; 0 otherwise.
window_frame_wait :: proc(win: ^Window) -> i32 {
	if win.hz <= 0 || win.gpu_device == nil do return 0

	sched := &win.gpu.sched
	return i32(max(sched.start + sched.period - real_ms(), 0))
}

// Ask for the next window_paint to paint even if nothing changed.
window_repaint :: proc(win: ^Window) {
	win.painted = false
}

@(private)
IDLE_TRIM_NS :: 2_000 * NS_PER_MS
@(private)
OCCLUDED_TRIM_NS :: 500 * NS_PER_MS

// Milliseconds until this window's GPU resources should be trimmed for idleness, or -1 if none.
@(private)
window_trim_wait :: proc(win: ^Window) -> i32 {
	if win.gpu_device == nil || win.idle_trimmed || win.last_paint_ns == 0 do return -1

	flags := sdl.GetWindowFlags(win.window)
	delay :=
		u64(OCCLUDED_TRIM_NS) if flags & {.OCCLUDED, .MINIMIZED, .HIDDEN} != {} else u64(IDLE_TRIM_NS)
	now_ns := sdl.GetTicksNS()
	if now_ns <= win.last_paint_ns do return i32(delay / NS_PER_MS)
	elapsed := now_ns - win.last_paint_ns
	if elapsed >= delay do return 0
	return i32((delay - elapsed) / NS_PER_MS) + 1
}

@(private)
window_trim_if_idle :: proc(win: ^Window) -> bool {
	if window_trim_wait(win) != 0 do return false

	renderer_idle_trim(&win.gpu)
	win.idle_trimmed = true
	return true
}

@(private)
window_gpu_create :: proc(win: ^Window) -> bool {
	win.gpu.scale = win.scale
	win.gpu.hz = win.hz
	if !window_device_open(win) do return false

	win.gpu.images.decoder.wake = window_wake_tramp
	win.gpu.images.decoder.wake_user = win
	if win.gpu_setup != nil do win.gpu_setup(&win.gpu, win.gpu_user)
	return true
}

@(private)
window_gpu_close :: proc(win: ^Window) {
	if win.gpu_device == nil do return

	renderer_destroy(&win.gpu)
	win.gpu = {}
	window_device_close(win)
	win.gpu_device = nil
}

// After the GPU device is lost (a GPU switch, eGPU removal, a driver reset) this recreates the
// device and every resource on it. The state lives in the UI, so it carries over.
@(private)
window_gpu_recover :: proc(win: ^Window) -> bool {
	image_source := win.gpu.image_source
	draw_host := win.gpu.draw_host
	sched_trace := win.gpu.sched.trace
	generation := win.gpu.generation
	window_gpu_close(win)
	win.gpu.generation = generation + 1
	if !window_gpu_create(win) do return false
	invariant(win.gpu.generation == generation + 1, "dui: recovered renderer lost its device generation")

	win.gpu.image_source = image_source
	win.gpu.draw_host = draw_host
	win.gpu.sched.trace = sched_trace
	shapes_clear(win.ui)
	win.ui.dirty = true
	win.painted = false
	return true
}

// What the window's events change for the renderer: the density, a repaint, the displays.
@(private)
window_gpu_changes :: proc(win: ^Window, changes: Window_Changes) {
	if win.gpu_device == nil do return

	if .Density in changes {
		set_density(&win.gpu, win.ui.density)
		win.ui.density = win.gpu.density
	}
	if .Repaint in changes {
		win.painted = false
	}
	if .Display in changes {
		window_displays_changed(win)
	}
}

@(private)
window_displays_changed :: proc(win: ^Window) {
	count: i32
	if !win.detached {
		displays := sdl.GetDisplays(&count)
		sdl.free(displays)
	}
	was_headless := win.headless
	win.headless = count == 0
	if win.headless do return

	refresh_rate(&win.gpu)
	if was_headless {
		window_reattach(win)
		win.painted = false
	}
}

@(private)
window_shape :: proc(user: rawptr, font: Font, size: f32, text: string, rtl: bool, out: ^Shaped) {
	win := (^Window)(user)
	gpu_shape(&win.gpu, font, size, text, rtl, out)
}

@(private)
window_image :: proc(user: rawptr, src: string) -> Image_Info {
	win := (^Window)(user)
	return gpu_image_info(&win.gpu, src)
}

@(private)
window_wake_tramp :: proc(user: rawptr) {
	window_wake((^Window)(user))
}
