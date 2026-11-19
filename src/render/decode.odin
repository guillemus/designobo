package renderer

import "../prof"
import "base:runtime"
import "core:c"
import "core:sync"
import "core:thread"

foreign import accelerate "system:Accelerate.framework"

vImage_Buffer :: struct {
	data:      rawptr,
	height:    c.ulong,
	width:     c.ulong,
	row_bytes: c.size_t,
}

K_VIMAGE_HIGH_QUALITY_RESAMPLING :: 32

@(default_calling_convention = "c")
foreign accelerate {
	vImageScale_ARGB8888 :: proc(src, dest: ^vImage_Buffer, temp: rawptr, flags: u32) -> c.long ---
}

DECODE_THREADS :: 3

Decode_Job :: struct {
	image:  i32,
	ticket: u32,
	url:    string,
	max_px: i32,
}

Decoded :: struct {
	image:  i32,
	ticket: u32,
	pixels: []u8,
	w, h:   i32,
	levels: i32,
}

Decoder :: struct {
	mutex:   sync.Mutex,
	cond:    sync.Cond,
	jobs:    [dynamic]Decode_Job,
	done:    [dynamic]Decoded,
	working: int,
	started: bool,
}

@(private = "file")
decoder: Decoder

decode_submit :: proc(image: i32, ticket: u32, url: string, max_px: i32) {
	if !decoder.started {
		decoder.started = true
		decoder.jobs.allocator = runtime.heap_allocator()
		decoder.done.allocator = runtime.heap_allocator()
		for _ in 0 ..< DECODE_THREADS {
			thread.create_and_start(decode_worker)
		}
	}

	sync.mutex_lock(&decoder.mutex)
	append(&decoder.jobs, Decode_Job{image, ticket, url, max_px})
	sync.mutex_unlock(&decoder.mutex)
	sync.cond_signal(&decoder.cond)
}

decode_pending :: proc() -> int {
	sync.mutex_lock(&decoder.mutex)
	defer sync.mutex_unlock(&decoder.mutex)
	return len(decoder.jobs) + decoder.working + len(decoder.done)
}

decode_take_one :: proc() -> (Decoded, bool) {
	sync.mutex_lock(&decoder.mutex)
	defer sync.mutex_unlock(&decoder.mutex)
	if len(decoder.done) == 0 do return {}, false
	return pop_front(&decoder.done), true
}

decode_next_weight :: proc() -> int {
	sync.mutex_lock(&decoder.mutex)
	defer sync.mutex_unlock(&decoder.mutex)
	if len(decoder.done) == 0 do return 1
	return decoded_weight(decoder.done[0])
}

decoded_weight :: proc(d: Decoded) -> int {
	return len(d.pixels) >> 16 + 1
}

@(private = "file")
decode_worker :: proc() {
	context.allocator = runtime.heap_allocator()
	prof.thread_label("decode")

	for {
		sync.mutex_lock(&decoder.mutex)
		for len(decoder.jobs) == 0 {
			sync.cond_wait(&decoder.cond, &decoder.mutex)
		}
		job := pop_front(&decoder.jobs)
		decoder.working += 1
		sync.mutex_unlock(&decoder.mutex)

		out := Decoded {
			image  = job.image,
			ticket = job.ticket,
		}
		bytes: []u8
		if host.image_source != nil do bytes = host.image_source(job.url)
		delete(job.url)
		if bytes != nil {
			if px, w, h, ok := decode_image(bytes, int(job.max_px)); ok {
				prof.zone("mips")
				out.pixels, out.levels = build_mips(px, w, h)
				out.w, out.h = i32(w), i32(h)
			}
			delete(bytes)
		}
		free_all(context.temp_allocator)

		sync.mutex_lock(&decoder.mutex)
		append(&decoder.done, out)
		decoder.working -= 1
		sync.mutex_unlock(&decoder.mutex)
	}
}

mip_count :: proc(w, h: int) -> int {
	n := 1
	for s := max(w, h); s > 1; s >>= 1 {
		n += 1
	}
	return n
}

@(private = "file")
build_mips :: proc(px: []u8, w, h: int) -> ([]u8, i32) {
	levels := mip_count(w, h)
	total := 0
	for i in 0 ..< levels {
		total += max(w >> uint(i), 1) * max(h >> uint(i), 1) * 4
	}

	out := make([]u8, total)
	copy(out, px)
	delete(px)

	at := 0
	for i in 1 ..< levels {
		pw, ph := max(w >> uint(i - 1), 1), max(h >> uint(i - 1), 1)
		lw, lh := max(w >> uint(i), 1), max(h >> uint(i), 1)
		next := at + pw * ph * 4
		src := vImage_Buffer{&out[at], c.ulong(ph), c.ulong(pw), c.size_t(pw * 4)}
		dst := vImage_Buffer{&out[next], c.ulong(lh), c.ulong(lw), c.size_t(lw * 4)}
		vImageScale_ARGB8888(&src, &dst, nil, K_VIMAGE_HIGH_QUALITY_RESAMPLING)
		clamp_premultiplied(out[next:][:lw * lh * 4])
		at = next
	}

	return out, i32(levels)
}

@(private = "file")
clamp_premultiplied :: proc(px: []u8) {
	for i := 0; i < len(px); i += 4 {
		a := px[i + 3]
		px[i] = min(px[i], a)
		px[i + 1] = min(px[i + 1], a)
		px[i + 2] = min(px[i + 2], a)
	}
}
