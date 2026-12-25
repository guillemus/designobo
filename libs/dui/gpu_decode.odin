#+build !js
package dui

import "base:runtime"
import "core:math"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import resvg "libs/resvg"

// Reads an image's bytes by its source; called on a decode thread.
Image_Source :: proc(src: string, allocator: runtime.Allocator) -> ([]u8, bool)

@(private)
DECODE_THREADS :: 3
// Decodes running or waiting to be taken at most; workers wait past this, so memory stays bounded.
DECODE_MAX_DONE :: 8
// The longest side an svg can say it has, px; bigger ones are taken as this.
@(private = "file")
SVG_SIDE_MAX :: 1 << 24

// `src` is copied. `bytes`, if set, is decoded instead of reading `src` and becomes the
// decoder's: allocate it with runtime.heap_allocator(). Without bytes, `source` reads `src` on
// the worker thread, or the file at path `src` when nil.
Decode_Job :: struct {
	image:  i32,
	ticket: u32,
	src:    string,
	bytes:  []u8,
	max_px: i32,
	source: Image_Source,
}

// Premultiplied sRGB RGBA, `levels` mip levels one after another from w*h. `size` is the image's
// full size before any scaling; `image` and `ticket` come from the job. No pixels: it failed.
Decoded :: struct {
	image:  i32,
	ticket: u32,
	pixels: []u8,
	w, h:   i32,
	levels: i32,
	size:   [2]i32,
}

// A pool of decode threads, started on the first submit. Zero is ready to use.
Decoder :: struct {
	mutex:          sync.Mutex,
	cond:           sync.Cond,
	jobs:           [dynamic]Decode_Job,
	done:           [dynamic]Decoded,
	working:        int,
	quit:           bool,
	threads:        [DECODE_THREADS]^thread.Thread,
	started:        bool,
	// Called from a worker after each decode, e.g. to wake an event loop.
	wake:           proc(user: rawptr),
	wake_user:      rawptr,
	thread_context: Maybe(runtime.Context),
}

// Decodes image bytes: an svg, or any format ImageIO reads (core:image off macOS), with a mip
// chain when `mips` is set. An image is scaled down so its longest side fits `max_px`, and never
// up; 0 keeps the full size. An svg is drawn with its longest side at `max_px`, up or down from its
// own size, which 0 keeps; either way at most IMAGE_MAX_PX, so a small file can't ask for gigabytes.
image_decode :: proc(
	bytes: []u8,
	max_px := 0,
	mips := false,
	allocator := context.allocator,
) -> (
	decoded: Decoded,
	ok: bool,
) {
	if svg_natural_size, is_svg := svg_bytes_size(bytes); is_svg {
		decoded = decode_svg(bytes, svg_natural_size, max_px, allocator) or_return
	} else {
		full_w, full_h, _, sized := image_size(bytes)
		if !sized do return {}, false

		pixels, w, h, decoded_ok := decode_image(bytes, max_px, allocator)
		if !decoded_ok do return {}, false

		decoded = {
			pixels = pixels,
			w      = i32(w),
			h      = i32(h),
			levels = 1,
			size   = {i32(full_w), i32(full_h)},
		}
	}

	if mips {
		w := int(decoded.w)
		h := int(decoded.h)
		decoded.pixels, decoded.levels = build_mips(decoded.pixels, w, h, allocator)
	}
	return decoded, true
}

image_decode_file :: proc(
	path: string,
	max_px := 0,
	mips := false,
	allocator := context.allocator,
) -> (
	Decoded,
	bool,
) {
	bytes, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil do return {}, false

	defer delete(bytes, context.temp_allocator)
	return image_decode(bytes, max_px, mips, allocator)
}

// An image's full size without decoding it, and its density (2 for @2x) from its DPI. An svg's is
// what svg_size reads off its root, at density 1.
image_probe :: proc(bytes: []u8) -> (size: [2]i32, density: int, ok: bool) {
	if svg_natural_size, is_svg := svg_bytes_size(bytes); is_svg {
		return svg_size_px(svg_natural_size), 1, true
	}

	w, h, image_density, sized := image_size(bytes)
	return {i32(w), i32(h)}, image_density, sized
}

// Frees pixels the decoder made.
decoded_free :: proc(decoded: ^Decoded) {
	delete(decoded.pixels, runtime.heap_allocator())
	decoded.pixels = nil
}

decode_submit :: proc(decoder: ^Decoder, job: Decode_Job) {
	if !decoder.started {
		decoder.started = true
		decoder.quit = false
		decoder.jobs.allocator = runtime.heap_allocator()
		decoder.done.allocator = runtime.heap_allocator()
		for &worker in decoder.threads {
			worker = thread.create_and_start_with_poly_data(
				decoder,
				decode_worker,
				decoder.thread_context,
			)
		}
	}

	job := job
	job.src = clone_heap(job.src)

	sync.mutex_lock(&decoder.mutex)
	append(&decoder.jobs, job)
	sync.mutex_unlock(&decoder.mutex)
	sync.cond_broadcast(&decoder.cond)
}

// Joins the workers and drops jobs and results not taken. Submitting again restarts it.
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
	decoder.jobs = nil
	decoder.done = nil
	decoder.working = 0
	decoder.started = false
}

// Jobs queued, running or done and not taken.
decode_pending :: proc(decoder: ^Decoder) -> int {
	sync.guard(&decoder.mutex)
	return len(decoder.jobs) + decoder.working + len(decoder.done)
}

decode_done_count :: proc(decoder: ^Decoder) -> int {
	sync.guard(&decoder.mutex)
	return len(decoder.done)
}

// The oldest result; free its pixels with decoded_free.
decode_take_one :: proc(decoder: ^Decoder) -> (Decoded, bool) {
	sync.guard(&decoder.mutex)
	if len(decoder.done) == 0 do return {}, false

	decoded := pop_front(&decoder.done)
	sync.cond_broadcast(&decoder.cond)
	return decoded, true
}

// The cost of the next result to upload, for a frame budget (decoded_weight).
decode_next_weight :: proc(decoder: ^Decoder) -> int {
	sync.guard(&decoder.mutex)
	if len(decoder.done) == 0 do return 1

	return decoded_weight(decoder.done[0])
}

// One per 64 KiB of pixels, plus one.
decoded_weight :: proc(decoded: Decoded) -> int {
	return len(decoded.pixels) >> 16 + 1
}

@(private = "file")
clone_heap :: proc(text: string) -> string {
	if text == "" do return ""

	out := make([]u8, len(text), runtime.heap_allocator())
	copy(out, text)
	return string(out)
}

@(private = "file")
decode_worker :: proc(decoder: ^Decoder) {
	heap := runtime.heap_allocator()
	context.allocator = heap

	for {
		sync.mutex_lock(&decoder.mutex)
		for !decoder.quit &&
		    (len(decoder.jobs) == 0 || len(decoder.done) + decoder.working >= DECODE_MAX_DONE) {
			sync.cond_wait(&decoder.cond, &decoder.mutex)
		}
		if decoder.quit {
			sync.mutex_unlock(&decoder.mutex)
			break
		}
		job := pop_front(&decoder.jobs)
		decoder.working += 1
		sync.mutex_unlock(&decoder.mutex)

		decoded := Decoded {
			image  = job.image,
			ticket = job.ticket,
		}

		bytes := job.bytes
		if bytes == nil && job.source != nil {
			data, ok := job.source(job.src, heap)
			if ok {
				bytes = data
			} else {
				delete(data, heap)
			}
		} else if bytes == nil {
			if data, err := os.read_entire_file(job.src, heap); err == nil {
				bytes = data
			}
		}
		delete(job.src, heap)

		if bytes != nil {
			if result, ok := image_decode(bytes, int(job.max_px), true, heap); ok {
				result.image = job.image
				result.ticket = job.ticket
				decoded = result
			}
			delete(bytes, heap)
		}
		free_all(context.temp_allocator)

		sync.mutex_lock(&decoder.mutex)
		append(&decoder.done, decoded)
		decoder.working -= 1
		invariant(decoder.working >= 0, "dui: image decoder working count went negative")
		invariant(
			len(decoder.done) + decoder.working <= DECODE_MAX_DONE,
			"dui: image decoder holds too many results",
		)
		sync.mutex_unlock(&decoder.mutex)

		if decoder.wake != nil {
			decoder.wake(decoder.wake_user)
		}
	}
}

// The size of an svg file, which starts with markup: a picture that only has an svg somewhere in
// its metadata isn't one.
@(private = "file")
svg_bytes_size :: proc(bytes: []u8) -> (Vec2, bool) {
	markup := strings.trim_prefix(string(bytes), "\ufeff")
	markup = strings.trim_left(markup, " \t\r\n")
	if !strings.has_prefix(markup, "<") do return {}, false

	return svg_size(markup)
}

@(private = "file")
svg_size_px :: proc(size: Vec2) -> [2]i32 {
	return {
		i32(clamp(math.round(size.x), 1, SVG_SIDE_MAX)),
		i32(clamp(math.round(size.y), 1, SVG_SIDE_MAX)),
	}
}

@(private = "file")
decode_svg :: proc(
	bytes: []u8,
	size: Vec2,
	max_px: int,
	allocator: runtime.Allocator,
) -> (
	Decoded,
	bool,
) {
	BLACK :: 0x000000ff

	doc := resvg.parse(raw_data(bytes), uint(len(bytes)), BLACK)
	if doc == nil do return {}, false
	defer resvg.free(doc)

	own_longest := max(size.x, size.y)
	longest := own_longest
	if max_px > 0 do longest = f32(max_px)
	longest = min(longest, IMAGE_MAX_PX)

	scale := longest / own_longest
	drawn := svg_size_px(size * scale)

	pixels := make([]u8, int(drawn.x) * int(drawn.y) * 4, allocator)
	if !resvg.render(doc, u32(drawn.x), u32(drawn.y), 0, u32(drawn.y), raw_data(pixels)) {
		delete(pixels, allocator)
		return {}, false
	}

	decoded := Decoded {
		pixels = pixels,
		w      = drawn.x,
		h      = drawn.y,
		levels = 1,
		size   = svg_size_px(size),
	}
	return decoded, true
}

@(private)
mip_count :: proc(w, h: int) -> int {
	count := 1
	for size := max(w, h); size > 1; size >>= 1 {
		count += 1
	}
	return count
}

@(private = "file")
build_mips :: proc(pixels: []u8, w, h: int, allocator: runtime.Allocator) -> ([]u8, i32) {
	levels := mip_count(w, h)
	total := 0
	for i in 0 ..< levels {
		total += max(w >> uint(i), 1) * max(h >> uint(i), 1) * 4
	}

	out := make([]u8, total, allocator)
	copy(out, pixels)
	delete(pixels, allocator)

	level_start := 0
	for level_idx in 1 ..< levels {
		parent_w := max(w >> uint(level_idx - 1), 1)
		parent_h := max(h >> uint(level_idx - 1), 1)
		level_w := max(w >> uint(level_idx), 1)
		level_h := max(h >> uint(level_idx), 1)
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
