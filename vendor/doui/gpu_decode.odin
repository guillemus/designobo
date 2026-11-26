#+build !js
#+private
package doui

import "base:runtime"
import "core:os"
import "core:sync"
import "core:thread"

DECODE_THREADS :: 3
DECODE_MAX_DONE :: 8

Decode_Job :: struct {
	image:  i32,
	ticket: u32,
	src:    string,
	bytes:  []u8,
	max_px: i32,
}

Decoded :: struct {
	image:  i32,
	ticket: u32,
	pixels: []u8,
	w, h:   i32,
	levels: i32,
	size:   [2]i32,
}

Decoder :: struct {
	mutex:     sync.Mutex,
	cond:      sync.Cond,
	jobs:      [dynamic]Decode_Job,
	done:      [dynamic]Decoded,
	working:   int,
	quit:      bool,
	threads:   [DECODE_THREADS]^thread.Thread,
	started:   bool,
	wake:      proc(user: rawptr),
	wake_user: rawptr,
}

decode_submit :: proc(decoder: ^Decoder, job: Decode_Job) {
	if !decoder.started {
		decoder.started = true
		decoder.jobs.allocator = runtime.heap_allocator()
		decoder.done.allocator = runtime.heap_allocator()
		for &worker in decoder.threads {
			worker = thread.create_and_start_with_poly_data(decoder, decode_worker)
		}
	}

	sync.mutex_lock(&decoder.mutex)
	append(&decoder.jobs, job)
	sync.mutex_unlock(&decoder.mutex)
	sync.cond_broadcast(&decoder.cond)
}

decode_stop :: proc(decoder: ^Decoder) {
	if !decoder.started do return

	sync.mutex_lock(&decoder.mutex)
	decoder.quit = true
	sync.mutex_unlock(&decoder.mutex)
	sync.cond_broadcast(&decoder.cond)

	for worker in decoder.threads {
		thread.join(worker)
		thread.destroy(worker)
	}

	heap := runtime.heap_allocator()
	for job in decoder.jobs {
		delete(job.src, heap)
		delete(job.bytes, heap)
	}
	for decoded in decoder.done {
		delete(decoded.pixels, heap)
	}
	delete(decoder.jobs)
	delete(decoder.done)
	decoder.started = false
}

decode_pending :: proc(decoder: ^Decoder) -> int {
	sync.guard(&decoder.mutex)
	return len(decoder.jobs) + decoder.working + len(decoder.done)
}

decode_done_count :: proc(decoder: ^Decoder) -> int {
	sync.guard(&decoder.mutex)
	return len(decoder.done)
}

decode_take_one :: proc(decoder: ^Decoder) -> (Decoded, bool) {
	sync.guard(&decoder.mutex)
	if len(decoder.done) == 0 {
		return {}, false
	}

	decoded := pop_front(&decoder.done)
	sync.cond_broadcast(&decoder.cond)
	return decoded, true
}

decode_next_weight :: proc(decoder: ^Decoder) -> int {
	sync.guard(&decoder.mutex)
	if len(decoder.done) == 0 {
		return 1
	}

	return decoded_weight(decoder.done[0])
}

decoded_weight :: proc(decoded: Decoded) -> int {
	return len(decoded.pixels) >> 16 + 1
}

@(private = "file")
decode_worker :: proc(decoder: ^Decoder) {
	heap := runtime.heap_allocator()
	context.allocator = heap

	for {
		sync.mutex_lock(&decoder.mutex)
		for !decoder.quit && (len(decoder.jobs) == 0 || len(decoder.done) >= DECODE_MAX_DONE) {
			sync.cond_wait(&decoder.cond, &decoder.mutex)
		}
		if decoder.quit {
			sync.mutex_unlock(&decoder.mutex)
			break
		}
		job := pop_front(&decoder.jobs)
		decoder.working += 1
		sync.mutex_unlock(&decoder.mutex)

		out := Decoded {
			image  = job.image,
			ticket = job.ticket,
		}

		bytes := job.bytes
		if bytes == nil {
			if data, err := os.read_entire_file(job.src, heap); err == nil {
				bytes = data
			}
		}
		delete(job.src, heap)

		if bytes != nil {
			full_w, full_h, _, sized := image_size(bytes)
			if pixels, w, h, ok := decode_image(bytes, int(job.max_px), heap); sized && ok {
				out.pixels, out.levels = build_mips(pixels, w, h)
				out.w = i32(w)
				out.h = i32(h)
				out.size = {i32(full_w), i32(full_h)}
			} else if ok {
				delete(pixels, heap)
			}
			delete(bytes, heap)
		}
		free_all(context.temp_allocator)

		sync.mutex_lock(&decoder.mutex)
		append(&decoder.done, out)
		decoder.working -= 1
		sync.mutex_unlock(&decoder.mutex)

		if decoder.wake != nil {
			decoder.wake(decoder.wake_user)
		}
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
