package renderer

import "app:prof"
import sdl "libs:dui/libs/sdl3"

VIDEO_PERIOD_NS :: 1_000_000_000 / 30

Video_Slot :: struct {
	buffer: ^sdl.GPUTransferBuffer,
	fence:  ^sdl.GPUFence,
	at:     u64,
	seq:    u64,
	mouse:  [3]f32,
}

Video :: struct {
	on:       bool,
	seq:      u64,
	texture:  ^sdl.GPUTexture,
	w, h:     u32,
	scale:    f32,
	bgra:     bool,
	dirty:    bool,
	drawn_at: u64,
	last:     u64,
	mouse:    [3]f32,
	drawn:    [3]f32,
	slots:    [3]Video_Slot,
	sink:     proc(px: []u8, at: u64, mouse: [3]f32),
}

video: Video

video_start :: proc(
	frame: [2]u32,
	max_w: u32,
	sink: proc(px: []u8, at: u64, mouse: [3]f32),
) -> (
	w, h: u32,
	bgra: bool,
) {
	frame_w := max(frame.x, 1)
	frame_h := max(frame.y, 1)
	scale := 1 / max(state.pixel_ratio, 1)
	scale = min(scale, f32(max_w) / f32(frame_w))
	w = max(u32(f32(frame_w) * scale) &~ 1, 2)
	h = max(u32(f32(frame_h) * scale) &~ 1, 2)

	video.w = w
	video.h = h
	video.scale = scale
	video.bgra = host.gpu.format == .B8G8R8A8_UNORM
	video.sink = sink
	video.seq = 0
	video.dirty = false
	video.last = 0

	texture_info := sdl.GPUTextureCreateInfo {
		type                 = .D2,
		format               = host.gpu.format,
		usage                = {.COLOR_TARGET, .SAMPLER},
		width                = w,
		height               = h,
		layer_count_or_depth = 1,
		num_levels           = 1,
	}
	video.texture = sdl.CreateGPUTexture(host.gpu.device, texture_info)

	for &slot in video.slots {
		slot.buffer = sdl.CreateGPUTransferBuffer(
			host.gpu.device,
			{usage = .DOWNLOAD, size = w * h * 4},
		)
		slot.fence = nil
	}

	video.on = true
	return w, h, video.bgra
}

video_stop :: proc() {
	if !video.on do return

	video_drain(true)
	video.on = false

	for &slot in video.slots {
		sdl.ReleaseGPUTransferBuffer(host.gpu.device, slot.buffer)
		slot = {}
	}

	sdl.ReleaseGPUTexture(host.gpu.device, video.texture)
	video.texture = nil
}

// Scales the frame just drawn, source's top left frame_w x frame_h, into the video's texture.
video_blit :: proc(cmd: ^sdl.GPUCommandBuffer, source: ^sdl.GPUTexture, frame: [2]u32) {
	if !video.on || source == nil {
		return
	}

	scale := video.scale
	dst_w := min(video.w, u32(f32(frame.x) * scale))
	dst_h := min(video.h, u32(f32(frame.y) * scale))
	if dst_w == 0 || dst_h == 0 {
		return
	}

	src_w := min(frame.x, u32(f32(dst_w) / scale + 0.5))
	src_h := min(frame.y, u32(f32(dst_h) / scale + 0.5))
	blit_info := sdl.GPUBlitInfo {
		source = {texture = source, w = src_w, h = src_h},
		destination = {texture = video.texture, w = dst_w, h = dst_h},
		load_op = .CLEAR,
		clear_color = {0, 0, 0, 1},
		filter = .LINEAR,
	}
	sdl.BlitGPUTexture(cmd, blit_info)

	video.dirty = true
	video.drawn_at = u64(sdl.GetTicksNS())
	video.drawn = video.mouse
}

@(private = "file")
video_oldest :: proc() -> ^Video_Slot {
	oldest: ^Video_Slot
	for &slot in video.slots {
		if slot.fence == nil do continue

		if oldest == nil || slot.seq < oldest.seq {
			oldest = &slot
		}
	}

	return oldest
}

@(private = "file")
video_drain :: proc(wait: bool) -> bool {
	for {
		slot := video_oldest()
		if slot == nil do return false

		if !sdl.QueryGPUFence(host.gpu.device, slot.fence) {
			if !wait do return true

			_ = sdl.WaitForGPUFences(host.gpu.device, true, &slot.fence, 1)
		}

		sdl.ReleaseGPUFence(host.gpu.device, slot.fence)
		slot.fence = nil

		pixels := ([^]u8)(sdl.MapGPUTransferBuffer(host.gpu.device, slot.buffer, false))
		if pixels != nil {
			if video.sink != nil {
				video.sink(pixels[:video.w * video.h * 4], slot.at, slot.mouse)
			}
			sdl.UnmapGPUTransferBuffer(host.gpu.device, slot.buffer)
		}
	}
}

@(private = "file")
video_download :: proc(slot: ^Video_Slot) {
	cmd := sdl.AcquireGPUCommandBuffer(host.gpu.device)
	copy_pass := sdl.BeginGPUCopyPass(cmd)

	source := sdl.GPUTextureRegion {
		texture = video.texture,
		w       = video.w,
		h       = video.h,
		d       = 1,
	}
	destination := sdl.GPUTextureTransferInfo {
		transfer_buffer = slot.buffer,
		pixels_per_row  = video.w,
		rows_per_layer  = video.h,
	}
	sdl.DownloadFromGPUTexture(copy_pass, source, destination)
	sdl.EndGPUCopyPass(copy_pass)

	slot.fence = sdl.SubmitGPUCommandBufferAndAcquireFence(cmd)
	slot.at = video.drawn_at
	slot.mouse = video.drawn
	slot.seq = video.seq
	video.seq += 1
	video.dirty = false
}

// Takes the frame just drawn into the video, waiting for the oldest download
// when all are in flight. False when no frame was drawn since the last one.
video_frame :: proc() -> bool {
	if !video.on || !video.dirty {
		return false
	}

	prof.zone("video capture")
	_ = video_drain(false)

	for {
		for &slot in video.slots {
			if slot.fence == nil {
				video_download(&slot)
				return true
			}
		}

		oldest := video_oldest()
		_ = sdl.WaitForGPUFences(host.gpu.device, true, &oldest.fence, 1)
		_ = video_drain(false)
	}
}

video_tick :: proc(idle: bool) -> f64 {
	if !video.on do return -1

	prof.zone("video capture")
	pending := video_drain(idle)

	now := u64(sdl.GetTicksNS())
	if video.dirty && now - video.last >= VIDEO_PERIOD_NS {
		for &slot in video.slots {
			if slot.fence == nil {
				video_download(&slot)
				video.last = now
				pending = true
				break
			}
		}
	}

	if pending do return 0.002

	if video.dirty {
		since_last := min(now - video.last, VIDEO_PERIOD_NS)
		return f64(VIDEO_PERIOD_NS - since_last) / 1e9 + 0.001
	}

	return -1
}
