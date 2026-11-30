package renderer

import "app:design"
import "base:runtime"
import "core:mem"

// Pictures: a design drawn alone into an image of its own, outside the scene and whatever the
// window shows. Screenshots and exports.

// The longest side drawn at once, in pixels: what opacity groups and blurs can draw into.
PICTURE_MAX :: LAYER_MAX

// picture_start lays doc out, already expanded. One picture at a time.
picture_start :: proc(doc: design.Document) {
	picture_stop()
	defer mem.dynamic_arena_reset(&state.parse_arena)
	context.allocator = runtime.default_allocator()

	frame := frame_make()
	frame_from_document(doc, &frame)
	layout_frame(&frame)
	state.alone = frame
	sweep_mark(&state.alone)
}

picture_stop :: proc() {
	if state.alone.arena == nil do return

	frame_destroy(&state.alone)
	state.alone = {}
	state.sweep = true
}

// The design's size, and whether the fonts it waits for could still change it.
picture_size :: proc() -> (size: [2]f64, settled: bool) {
	layout_frame(&state.alone)
	box := state.alone.nodes[0].box
	return {f64(box.w), f64(box.h)}, !state.alone.text_pending && !fonts_requested()
}

fonts_requested :: proc() -> bool {
	return len(host.font_requests) > 0 || len(host.file_requests) > 0
}

// Draws w by h pixels of the design at a scale, from its pixel (x, y): straight RGBA, until the
// next draw. Not ready while images or rasters are on their way, unless forced: call again on a
// later frame. Between frame_begin and the frame's first draw, as it records and submits commands
// of its own.
picture_draw :: proc(scale: f64, x, y, w, h: int, force := false) -> (pixels: []u8, ready: bool) {
	saved_css_w := state.css_w
	saved_css_h := state.css_h
	saved_ratio := state.pixel_ratio
	saved_more := state.more_frames
	saved_capture := host.capture
	saved_sched := sched
	defer {
		state.css_w = saved_css_w
		state.css_h = saved_css_h
		state.pixel_ratio = saved_ratio
		state.more_frames = saved_more
		host.capture = saved_capture
		sched = saved_sched
		batch_begin(&state.batch)
	}

	state.css_w = f32(w)
	state.css_h = f32(h)
	state.pixel_ratio = 1
	state.more_frames = false
	host.capture = false
	// Off, so nothing is put off to a later frame.
	sched = &own_sched

	background := state.background
	gpu_begin_frame(
		i32(w),
		i32(h),
		f32(background.r) / 255,
		f32(background.g) / 255,
		f32(background.b) / 255,
		f32(background.a) / 255,
	)
	defer gpu_own_target_free()

	frame := &state.alone
	layout_frame(frame)
	transform := Xform {
		offset_x = -f32(x),
		offset_y = -f32(y),
		scale    = f32(scale),
		scale_y  = f32(scale),
	}
	view := Rect{0, 0, f32(w), f32(h)}

	unready := state.unready
	batch_begin(&state.batch)
	state.picturing = true
	draw_frame(frame, transform, view, clip = {view.x, view.y, view.w, view.h})
	state.picturing = false

	ready =
		!state.more_frames &&
		state.unready == unready &&
		!frame.text_pending &&
		!fonts_requested() &&
		pending_loads() == 0
	ready ||= force
	host.capture = ready
	frame_flush()
	gpu_end_frame()
	if !ready do return nil, false

	pixels = host.pixels
	host.pixels = nil
	return pixels, true
}
