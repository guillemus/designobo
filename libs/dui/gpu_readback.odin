#+build !js
package dui

import sdl "libs/sdl3"

// Gets a texture_read_later's pixels, straight RGBA in the temp allocator; nil when the read
// failed or the device went away.
Readback_Proc :: proc(pixels: []u8, w, h: int, user: rawptr)

@(private)
Readback_State :: enum u8 {
	Recorded,
	Submitted,
	Ready,
	Failed,
}

@(private)
Readback :: struct {
	buffer: ^sdl.GPUTransferBuffer,
	w, h:   u32,
	bgra:   bool,
	state:  Readback_State,
	done:   Readback_Proc,
	user:   rawptr,
}

// texture_read without the wait: copies the texture as it stands now (after the passes recorded
// so far) and calls done once the GPU is through, at the start of a later frame or in
// texture_read_poll. Not inside dui's own pass, e.g. from a draw_host callback, prepare or the UI.
texture_read_later :: proc(renderer: ^Renderer, texture: Texture, done: Readback_Proc, user: rawptr = nil) -> bool {
	if renderer.device == nil || renderer.pass != nil || done == nil do return false

	text_upload(renderer)
	readback := Readback {
		done = done,
		user = user,
	}
	if !gpu_download(renderer, texture, max(u32), max(u32), &readback) {
		if readback.buffer != nil do sdl.ReleaseGPUTransferBuffer(renderer.device, readback.buffer)
		return false
	}
	append(&renderer.readbacks, readback)
	return true
}

// Calls done for the reads the GPU finished. A window's renderer does this as each frame
// begins; an offscreen one sends its recorded reads to the GPU here. wait: until all are done.
texture_read_poll :: proc(renderer: ^Renderer, wait := false) {
	if renderer.window == nil && renderer.pass == nil && readbacks_count(renderer, .Recorded) > 0 {
		command_buffer := ensure_cmd(renderer)
		renderer.command_buffer = nil
		if command_buffer != nil {
			_ = readbacks_submitted(renderer, sdl.SubmitGPUCommandBufferAndAcquireFence(command_buffer))
		}
	}

	if renderer.readback_fence != nil {
		if wait do _ = sdl.WaitForGPUFences(renderer.device, true, &renderer.readback_fence, 1)
		if wait || sdl.QueryGPUFence(renderer.device, renderer.readback_fence) do readbacks_fence_done(renderer)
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
		sdl.ReleaseGPUTransferBuffer(renderer.device, readback.buffer)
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
	sdl.ReleaseGPUFence(renderer.device, renderer.readback_fence)
	renderer.readback_fence = nil
	readbacks_mark(renderer, .Submitted, .Ready)
}

// The frame's command buffer went to the GPU with fence. Returns whether the reads took the
// fence; else it is the caller's. One fence is in flight at a time.
@(private)
readbacks_submitted :: proc(renderer: ^Renderer, fence: ^sdl.GPUFence) -> bool {
	if readbacks_count(renderer, .Recorded) == 0 do return false

	if fence == nil {
		readbacks_mark(renderer, .Recorded, .Failed)
		return true
	}
	if renderer.readback_fence != nil {
		_ = sdl.WaitForGPUFences(renderer.device, true, &renderer.readback_fence, 1)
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
		command_buffer := ensure_cmd(renderer)
		renderer.command_buffer = nil
		fence: ^sdl.GPUFence
		if command_buffer != nil do fence = sdl.SubmitGPUCommandBufferAndAcquireFence(command_buffer)
		_ = readbacks_submitted(renderer, fence)
	}
	if renderer.readback_fence != nil {
		if !renderer.lost do _ = sdl.WaitForGPUFences(renderer.device, true, &renderer.readback_fence, 1)
		readbacks_fence_done(renderer)
	}
	if renderer.lost {
		for &readback in renderer.readbacks do readback.state = .Failed
	}
	texture_read_poll(renderer)
	delete(renderer.readbacks)
	renderer.readbacks = nil
}
