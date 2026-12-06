package renderer

import "app:prof"
import "base:runtime"
import "core:strings"
import "libs:dui"

// Bytes of picture pages being read back at once.
TINT_READ_BYTES :: 3 << 20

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
}

@(private = "file")
Tints :: struct {
	asks:    [dynamic]Tint_Ask,
	reading: int, // bytes
	done:    [dynamic]Tint,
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

// Reads back the pictures asked for, their pixels averaged once the GPU is through.
tints_download :: proc() {
	prof.zone("tints download")
	if host.gpu == nil || host.gpu.device == nil do return

	dui.texture_read_poll(host.gpu)
	taken := 0
	for ask in tints.asks {
		size := int(ask.w * ask.h * 4)
		if tints.reading > 0 && tints.reading + size > TINT_READ_BYTES do break

		taken += 1
		if !tint_pic_current(ask) {
			delete(ask.key, runtime.heap_allocator())
			continue
		}

		page := state.preview.tiers[.Base].pages[ask.page]
		reading := new_clone(ask, runtime.heap_allocator())
		rect := [4]int{int(ask.x), int(ask.y), int(ask.w), int(ask.h)}
		if !dui.texture_read_later(host.gpu, page.texture, tint_read, reading, rect) {
			delete(ask.key, runtime.heap_allocator())
			free(reading, runtime.heap_allocator())
			continue
		}
		tints.reading += size
	}
	remove_range(&tints.asks, 0, taken)
}

@(private = "file")
tint_read :: proc(pixels: []u8, w, h: int, user: rawptr) {
	ask := (^Tint_Ask)(user)
	tints.reading -= int(ask.w * ask.h * 4)
	if pixels != nil do tint_found(ask^, pixels)
	delete(ask.key, runtime.heap_allocator())
	free(ask, runtime.heap_allocator())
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
tint_found :: proc(ask: Tint_Ask, pixels: []u8) {
	// Straight RGBA: weighted by alpha, as the picture shows it.
	sum: [4]u64
	for i := 0; i < len(pixels); i += 4 {
		alpha := u64(pixels[i + 3])
		sum[0] += u64(pixels[i]) * alpha / 255
		sum[1] += u64(pixels[i + 1]) * alpha / 255
		sum[2] += u64(pixels[i + 2]) * alpha / 255
		sum[3] += alpha
	}

	pixel_count := u64(len(pixels) / 4)
	if pixel_count == 0 || sum[3] == 0 {
		return
	}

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
