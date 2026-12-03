package renderer

import "app:prof"
import "base:runtime"
import "core:strings"
import sdl "libs:dui/libs/sdl3"

TINT_SLOTS :: 3
TINT_SLOT_BYTES :: 1 << 20

Tint :: struct {
	key:     string,
	version: u64,
	color:   Color,
}

@(private = "file")
Tint_Ask :: struct {
	key:     string,
	screen:  i32,
	version: u64,
	page:    i32,
	x, y:    i32,
	w, h:    i32,
	offset:  u32,
}

@(private = "file")
Tint_Slot :: struct {
	buffer: ^sdl.GPUTransferBuffer,
	fence:  ^sdl.GPUFence,
	asks:   [dynamic]Tint_Ask,
}

@(private = "file")
Tints :: struct {
	asks:  [dynamic]Tint_Ask,
	slots: [TINT_SLOTS]Tint_Slot,
	done:  [dynamic]Tint,
}

@(private = "file")
tints: Tints

tint_known :: proc(frame: ^Frame) -> bool {
	return frame.tint_version == frame.version && frame.tint.a > 0
}

tint_ask :: proc(frame: ^Frame, pic: Pic) {
	if tint_known(frame) || pic.incomplete || pic.page < 0 {
		return
	}

	key := strings.clone(frame_id(frame), runtime.heap_allocator())
	ask := Tint_Ask {
		key     = key,
		screen  = frame.pic,
		version = pic.version,
		page    = pic.page,
		x       = pic.x,
		y       = pic.y,
		w       = pic.w,
		h       = pic.h,
	}
	append(&tints.asks, ask)
}

tints_download :: proc() {
	prof.zone("tints download")
	tints_poll()

	if len(tints.asks) == 0 || host.gpu.device == nil {
		return
	}

	slot: ^Tint_Slot
	for &free_slot in tints.slots {
		if free_slot.fence == nil && len(free_slot.asks) == 0 {
			slot = &free_slot
			break
		}
	}

	if slot == nil do return

	if slot.buffer == nil {
		slot.buffer = sdl.CreateGPUTransferBuffer(
			host.gpu.device,
			{usage = .DOWNLOAD, size = TINT_SLOT_BYTES},
		)
		if slot.buffer == nil do return
	}

	command_buffer := sdl.AcquireGPUCommandBuffer(host.gpu.device)
	copy_pass := sdl.BeginGPUCopyPass(command_buffer)
	offset: u32 = 0
	taken := 0

	for ask in tints.asks {
		size := u32(ask.w * ask.h * 4)
		if offset + size > TINT_SLOT_BYTES {
			break
		}

		taken += 1
		if !tint_pic_current(ask) {
			delete(ask.key, runtime.heap_allocator())
			continue
		}

		page := state.preview.tiers[.Base].pages[ask.page]
		source := sdl.GPUTextureRegion {
			texture = texture_of(page.texture),
			x       = u32(ask.x),
			y       = u32(ask.y),
			w       = u32(ask.w),
			h       = u32(ask.h),
			d       = 1,
		}
		destination := sdl.GPUTextureTransferInfo {
			transfer_buffer = slot.buffer,
			offset          = offset,
			pixels_per_row  = u32(ask.w),
			rows_per_layer  = u32(ask.h),
		}
		sdl.DownloadFromGPUTexture(copy_pass, source, destination)

		placed := ask
		placed.offset = offset
		append(&slot.asks, placed)
		offset += size
	}

	sdl.EndGPUCopyPass(copy_pass)
	remove_range(&tints.asks, 0, taken)

	if len(slot.asks) == 0 {
		_ = sdl.SubmitGPUCommandBuffer(command_buffer)
		return
	}

	slot.fence = sdl.SubmitGPUCommandBufferAndAcquireFence(command_buffer)
}

@(private = "file")
tint_pic_current :: proc(ask: Tint_Ask) -> bool {
	screens := state.preview.screens[:]
	if ask.screen < 0 || int(ask.screen) >= len(screens) || screens[ask.screen].key != ask.key {
		return false
	}

	pic := screens[ask.screen].pics[.Base]
	same_place := pic.page == ask.page && pic.x == ask.x && pic.y == ask.y
	return same_place && pic.version == ask.version && !pic.incomplete
}

@(private = "file")
tints_poll :: proc() {
	for &slot in tints.slots {
		if slot.fence == nil || !sdl.QueryGPUFence(host.gpu.device, slot.fence) {
			continue
		}

		sdl.ReleaseGPUFence(host.gpu.device, slot.fence)
		slot.fence = nil

		mapped := ([^]u8)(sdl.MapGPUTransferBuffer(host.gpu.device, slot.buffer, false))
		for ask in slot.asks {
			if mapped != nil {
				pixels := mapped[ask.offset:][:ask.w * ask.h * 4]
				tint_found(ask, pixels)
			}
			delete(ask.key, runtime.heap_allocator())
		}

		if mapped != nil {
			sdl.UnmapGPUTransferBuffer(host.gpu.device, slot.buffer)
		}
		clear(&slot.asks)
	}
}

@(private = "file")
tint_found :: proc(ask: Tint_Ask, pixels: []u8) {
	sum: [4]u64
	for i := 0; i < len(pixels); i += 4 {
		sum[0] += u64(pixels[i])
		sum[1] += u64(pixels[i + 1])
		sum[2] += u64(pixels[i + 2])
		sum[3] += u64(pixels[i + 3])
	}

	pixel_count := u64(len(pixels) / 4)
	if pixel_count == 0 || sum[3] == 0 {
		return
	}

	// Picture pages are dui targets, in the window's byte order.
	if host.gpu.format == .B8G8R8A8_UNORM do sum[0], sum[2] = sum[2], sum[0]

	color := Color {
		u8(min(sum[0] * 255 / sum[3], 255)),
		u8(min(sum[1] * 255 / sum[3], 255)),
		u8(min(sum[2] * 255 / sum[3], 255)),
		u8(max(sum[3] / pixel_count, 1)),
	}

	slot := frame_slot(ask.key)
	if slot < 0 || state.frames[slot].version != ask.version {
		return
	}

	frame := &state.frames[slot]
	frame.tint = color
	frame.tint_version = ask.version

	tint := Tint {
		key     = strings.clone(ask.key, runtime.heap_allocator()),
		version = ask.version,
		color   = color,
	}
	append(&tints.done, tint)
}

take_tints :: proc(allocator := context.allocator) -> []Tint {
	if len(tints.done) == 0 do return nil

	out := make([]Tint, len(tints.done), allocator)
	for tint, i in tints.done {
		out[i] = tint
		out[i].key = strings.clone(tint.key, allocator)
		delete(tint.key, runtime.heap_allocator())
	}
	clear(&tints.done)

	return out
}

tints_forget :: proc() {
	for ask in tints.asks {
		delete(ask.key, runtime.heap_allocator())
	}
	clear(&tints.asks)

	for tint in tints.done {
		delete(tint.key, runtime.heap_allocator())
	}
	clear(&tints.done)
}

tint_carry :: proc(to, from: ^Frame) {
	if !tint_known(to) && from.tint_version == to.version {
		to.tint = from.tint
		to.tint_version = from.tint_version
	}
}
