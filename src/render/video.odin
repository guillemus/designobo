package renderer

import "app:prof"
import "libs:dui"
import sdl "libs:dui/libs/sdl3"

VIDEO_PERIOD_NS :: 1_000_000_000 / 30

// A frame being read back from the GPU.
Video_Slot :: struct {
	busy:  bool,
	at:    u64,
	seq:   u64,
	mouse: [3]f32,
}

Video :: struct {
	on:       bool,
	seq:      u64,
	texture:  dui.Texture,
	w, h:     u32,
	scale:    f32,
	dirty:    bool,
	drawn_at: u64,
	last:     u64,
	mouse:    [3]f32,
	drawn:    [3]f32,
	slots:    [3]Video_Slot,
	batch:    dui.Batch,
	sink:     proc(px: []u8, at: u64, mouse: [3]f32),
}

video: Video

// Frames come to sink as RGBA rows; bgra is always false.
video_start :: proc(
	frame: [2]u32,
	max_w: u32,
	sink: proc(px: []u8, at: u64, mouse: [3]f32),
) -> (
	w, h: u32,
	bgra: bool,
) {
	// What dui and the renderer allocate outlives the caller's allocator (a perf session's arena).
	context.allocator = state.allocator
	frame_w := max(frame.x, 1)
	frame_h := max(frame.y, 1)
	scale := 1 / max(state.pixel_ratio, 1)
	scale = min(scale, f32(max_w) / f32(frame_w))
	w = max(u32(f32(frame_w) * scale) &~ 1, 2)
	h = max(u32(f32(frame_h) * scale) &~ 1, 2)

	video.w = w
	video.h = h
	video.scale = scale
	video.sink = sink
	video.seq = 0
	video.dirty = false
	video.last = 0
	video.slots = {}
	video.texture = dui.target_create(host.gpu, int(w), int(h))
	dui.batch_init(&video.batch, context.allocator)

	video.on = true
	return w, h, false
}

video_stop :: proc() {
	if !video.on do return

	// dui's free lists can start in this call: never in the caller's arena.
	context.allocator = state.allocator
	video_drain(true)
	video.on = false
	video.sink = nil
	dui.texture_destroy(host.gpu, video.texture)
	video.texture = 0
	dui.batch_destroy(&video.batch)
}

// Scales the frame just drawn, source's top left frame_w x frame_h, into the video's texture.
video_blit :: proc(renderer: ^dui.Renderer, source: dui.Texture, frame: [2]u32) {
	if !video.on || source == 0 do return

	scale := video.scale
	dst_w := min(video.w, u32(f32(frame.x) * scale))
	dst_h := min(video.h, u32(f32(frame.y) * scale))
	if dst_w == 0 || dst_h == 0 do return

	src_w := min(frame.x, u32(f32(dst_w) / scale + 0.5))
	src_h := min(frame.y, u32(f32(dst_h) / scale + 0.5))
	size := dui.texture_size(renderer, source)
	if size.x == 0 || size.y == 0 do return

	uv := [4]f32{0, 0, f32(src_w) / f32(size.x), f32(src_h) / f32(size.y)}
	dui.batch_begin(&video.batch)
	dui.record_begin(renderer, &video.batch)
	dui.push_texture(renderer, source, {0, 0, f32(dst_w), f32(dst_h)}, uv, 0, 1, dui.NO_CLIP)
	dui.record_end(renderer, &video.batch)
	dui.draw_batch(renderer, &video.batch, video.texture, clear = dui.Color{0, 0, 0, 255})

	video.dirty = true
	video.drawn_at = u64(sdl.GetTicksNS())
	video.drawn = video.mouse
}

@(private = "file")
video_read :: proc(pixels: []u8, w, h: int, user: rawptr) {
	slot := (^Video_Slot)(user)
	slot.busy = false
	if pixels != nil && video.sink != nil && w == int(video.w) && h == int(video.h) {
		video.sink(pixels, slot.at, slot.mouse)
	}
}

// Hands the frames the GPU finished to the sink; wait: until all sent are done. Returns whether
// some are still on their way.
@(private = "file")
video_drain :: proc(wait: bool) -> bool {
	dui.texture_read_poll(host.gpu, wait)
	for slot in video.slots {
		if slot.busy do return true
	}
	return false
}

@(private = "file")
video_download :: proc() -> bool {
	for &slot in video.slots {
		if slot.busy do continue

		slot.at = video.drawn_at
		slot.mouse = video.drawn
		slot.seq = video.seq
		if !dui.texture_read_later(host.gpu, video.texture, video_read, &slot) do return false

		slot.busy = true
		video.seq += 1
		video.dirty = false
		return true
	}
	return false
}

// Takes the frame just drawn into the video, waiting for the GPU when all reads are in flight.
// False when no frame was drawn since the last one.
video_frame :: proc() -> bool {
	if !video.on || !video.dirty do return false

	prof.zone("video capture")
	_ = video_drain(false)
	if video_download() do return true

	_ = video_drain(true)
	return video_download()
}

// Never waits on the GPU: frames still downloading are taken on a later call.
video_tick :: proc() -> f64 {
	if !video.on do return -1

	prof.zone("video capture")
	pending := video_drain(false)

	now := u64(sdl.GetTicksNS())
	if video.dirty && now - video.last >= VIDEO_PERIOD_NS && video_download() {
		video.last = now
		pending = true
	}

	if pending do return 0.002

	if video.dirty {
		since_last := min(now - video.last, VIDEO_PERIOD_NS)
		return f64(VIDEO_PERIOD_NS - since_last) / 1e9 + 0.001
	}

	return -1
}
