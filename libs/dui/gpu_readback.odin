#+build !js
package dui

// Gets a texture_read_later's pixels, straight RGBA in the temp allocator; nil when the read
// failed or the device went away.
Readback_Proc :: proc(pixels: []u8, w, h: int, user: rawptr)

// Premultiplied RGBA to straight, in place. Most pixels are opaque, so 16 are checked at once.
@(private)
unpremultiply :: proc(pixels: []u8) {
	OPAQUE :: u64(0xff000000_ff000000)
	CHUNK :: 64

	at := 0
	for ; at + CHUNK <= len(pixels); at += CHUNK {
		chunk := pixels[at:][:CHUNK]
		words := (^[CHUNK / 8]u64)(raw_data(chunk))
		all :=
			words[0] & words[1] & words[2] & words[3] & words[4] & words[5] & words[6] & words[7]
		if all & OPAQUE != OPAQUE do unpremultiply_each(chunk)
	}
	unpremultiply_each(pixels[at:])
}

@(private)
unpremultiply_each :: proc(pixels: []u8) {
	for pixel_at := 0; pixel_at < len(pixels); pixel_at += 4 {
		pixel := pixels[pixel_at:][:4]
		alpha := u32(pixel[3])
		if alpha > 0 && alpha < 255 {
			pixel[0] = u8(min(u32(pixel[0]) * 255 / alpha, 255))
			pixel[1] = u8(min(u32(pixel[1]) * 255 / alpha, 255))
			pixel[2] = u8(min(u32(pixel[2]) * 255 / alpha, 255))
		}
	}
}

// Where a read's pixels go: the caller's buffer, or the temp allocator.
@(private)
readback_destination :: proc(into: []u8, size: int) -> (pixels: []u8, ok: bool) {
	if into == nil do return make([]u8, size, context.temp_allocator), true
	if len(into) < size do return nil, false

	return into[:size], true
}

@(private)
Readback_State :: enum u8 {
	Recorded,
	Submitted,
	Ready,
	Failed,
}

@(private)
Readback :: struct {
	buffer: Readback_Buffer,
	w, h:   u32,
	bgra:   bool,
	state:  Readback_State,
	done:   Readback_Proc,
	user:   rawptr,
}

// texture_read without the wait: copies the texture, or its `rect` (x, y, w, h) when given, as it
// stands now (after the passes recorded so far) and calls done once the GPU is through, at the
// start of a later frame or in texture_read_poll. Not inside dui's own pass, e.g. from a draw_host
// callback, prepare or the UI.
texture_read_later :: proc(
	renderer: ^Renderer,
	texture: Texture,
	done: Readback_Proc,
	user: rawptr = nil,
	rect := [4]int{},
) -> bool {
	if renderer.device == nil || renderer.pass != nil || done == nil do return false

	text_upload(renderer)
	readback := Readback {
		done = done,
		user = user,
	}
	region := [4]u32{0, 0, max(u32), max(u32)}
	if rect[2] > 0 && rect[3] > 0 do region = {u32(max(rect.x, 0)), u32(max(rect.y, 0)), u32(rect[2]), u32(rect[3])}
	if !gpu_download(renderer, texture, region, &readback) {
		gpu_readback_free(renderer, readback.buffer)
		return false
	}
	append(&renderer.readbacks, readback)
	return true
}

// Calls done for the reads the GPU finished. A window's renderer does this as each frame
// begins; an offscreen one sends its recorded reads to the GPU here. wait: until all are done.
texture_read_poll :: proc(renderer: ^Renderer, wait := false) {
	when DUI_ASSERTS {
		for readback in renderer.readbacks {
			invariant(readback.state != .Submitted || renderer.readback_fence != nil, "dui: submitted read has no fence")
		}
	}
	if renderer.window == nil && renderer.pass == nil && readbacks_count(renderer, .Recorded) > 0 {
		_ = readbacks_submitted(renderer, gpu_submit_fenced(renderer))
	}

	if renderer.readback_fence != nil {
		if wait do gpu_fence_wait(renderer, renderer.readback_fence)
		if wait || gpu_fence_done(renderer, renderer.readback_fence) do readbacks_fence_done(renderer)
	}

	ready := make([dynamic]Readback, 0, len(renderer.readbacks), context.temp_allocator)
	for readback_idx := 0; readback_idx < len(renderer.readbacks); {
		readback := renderer.readbacks[readback_idx]
		if readback.state == .Ready || readback.state == .Failed {
			append(&ready, readback)
			ordered_remove(&renderer.readbacks, readback_idx)
		} else {
			readback_idx += 1
		}
	}

	for readback in ready {
		pixels: []u8
		if readback.state == .Ready do pixels, _ = download_pixels(renderer, readback)
		gpu_readback_free(renderer, readback.buffer)
		readback.done(pixels, int(readback.w), int(readback.h), readback.user)
	}
}

@(private)
readbacks_count :: proc(renderer: ^Renderer, state: Readback_State) -> int {
	count := 0
	for readback in renderer.readbacks {
		if readback.state == state do count += 1
	}
	return count
}

@(private)
readbacks_mark :: proc(renderer: ^Renderer, from, to: Readback_State) {
	for &readback in renderer.readbacks {
		if readback.state == from do readback.state = to
	}
}

@(private)
readbacks_fence_done :: proc(renderer: ^Renderer) {
	gpu_fence_release(renderer, renderer.readback_fence)
	renderer.readback_fence = nil
	readbacks_mark(renderer, .Submitted, .Ready)
}

// The frame's command buffer went to the GPU with fence. Returns whether the reads took the
// fence; else it is the caller's. One fence is in flight at a time.
@(private)
readbacks_submitted :: proc(renderer: ^Renderer, fence: Gpu_Fence) -> bool {
	if readbacks_count(renderer, .Recorded) == 0 do return false

	if fence == nil {
		readbacks_mark(renderer, .Recorded, .Failed)
		return true
	}
	if renderer.readback_fence != nil {
		gpu_fence_wait(renderer, renderer.readback_fence)
		readbacks_fence_done(renderer)
	}
	readbacks_mark(renderer, .Recorded, .Submitted)
	renderer.readback_fence = fence
	return true
}

// Before the device goes: the reads finish, or fail if the device is lost.
@(private)
readbacks_finish :: proc(renderer: ^Renderer) {
	if len(renderer.readbacks) == 0 do return

	if !renderer.lost && readbacks_count(renderer, .Recorded) > 0 {
		_ = readbacks_submitted(renderer, gpu_submit_fenced(renderer))
	}
	if renderer.readback_fence != nil {
		if !renderer.lost do gpu_fence_wait(renderer, renderer.readback_fence)
		readbacks_fence_done(renderer)
	}
	if renderer.lost {
		for &readback in renderer.readbacks do readback.state = .Failed
	}
	texture_read_poll(renderer)
	invariant(len(renderer.readbacks) == 0, "dui: reads remain after finishing them")
	delete(renderer.readbacks)
	renderer.readbacks = nil
}
