package renderer

import "app:applog"
import "app:prof"
import "base:runtime"
import "core:sync"
import "core:thread"

DECODE_THREADS :: 3

Decode_Job :: struct {
	image:  i32,
	ticket: u32,
	url:    string,
	max_px: i32,
}

Decoded :: struct {
	image:   i32,
	ticket:  u32,
	pixels:  []u8,
	w, h:    i32,
	levels:  i32,
	natural: [2]i32,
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
			thread.create_and_start(decode_worker, applog.thread_context())
		}
	}

	job := Decode_Job{image, ticket, url, max_px}

	sync.mutex_lock(&decoder.mutex)
	append(&decoder.jobs, job)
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
	if len(decoder.done) == 0 {
		return {}, false
	}

	return pop_front(&decoder.done), true
}

decode_next_weight :: proc() -> int {
	sync.mutex_lock(&decoder.mutex)
	defer sync.mutex_unlock(&decoder.mutex)
	if len(decoder.done) == 0 {
		return 1
	}

	return decoded_weight(decoder.done[0])
}

decoded_weight :: proc(decoded: Decoded) -> int {
	return len(decoded.pixels) >> 16 + 1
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
		if host.image_source != nil {
			bytes = host.image_source(job.url)
		}
		delete(job.url)

		if bytes != nil {
			if natural_w, natural_h, _, size_ok := image_size(bytes); size_ok {
				out.natural = {i32(natural_w), i32(natural_h)}
			}
			if pixels, w, h, ok := decode_image(bytes, int(job.max_px)); ok {
				prof.zone("mips")
				out.pixels, out.levels = build_mips(pixels, w, h)
				out.w = i32(w)
				out.h = i32(h)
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
	count := 1
	for size := max(w, h); size > 1; size >>= 1 {
		count += 1
	}
	return count
}

@(private = "file")
build_mips :: proc(pixels: []u8, w, h: int) -> ([]u8, i32) {
	levels := mip_count(w, h)
	total := 0
	for i in 0 ..< levels {
		total += max(w >> uint(i), 1) * max(h >> uint(i), 1) * 4
	}

	out := make([]u8, total)
	copy(out, pixels)
	delete(pixels)

	level_start := 0
	for i in 1 ..< levels {
		parent_w := max(w >> uint(i - 1), 1)
		parent_h := max(h >> uint(i - 1), 1)
		level_w := max(w >> uint(i), 1)
		level_h := max(h >> uint(i), 1)
		next_start := level_start + parent_w * parent_h * 4

		parent_pixels := out[level_start:][:parent_w * parent_h * 4]
		level_pixels := out[next_start:][:level_w * level_h * 4]
		scale_rgba(parent_pixels, parent_w, parent_h, level_pixels, level_w, level_h)
		clamp_premultiplied(level_pixels)

		level_start = next_start
	}

	return out, i32(levels)
}

@(private = "file")
clamp_premultiplied :: proc(pixels: []u8) {
	for i := 0; i < len(pixels); i += 4 {
		alpha := pixels[i + 3]
		pixels[i] = min(pixels[i], alpha)
		pixels[i + 1] = min(pixels[i + 1], alpha)
		pixels[i + 2] = min(pixels[i + 2], alpha)
	}
}
