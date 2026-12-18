#+build !js
package dui

import "base:runtime"
import "core:strings"

IMAGE_BUDGET_DEFAULT :: 256 << 20
@(private)
IMAGE_MIN_PX :: 128
@(private)
IMAGE_MAX_PX :: 8192

Cache_State :: enum u8 {
	Idle,
	Loading,
	Ready,
	Failed,
}

Cached_Image :: struct {
	src:        string,
	// Kept for reloads when the image came from bytes.
	bytes:      []u8,
	texture:    u32,
	// Decoded size; `size` is the image's full size.
	w, h:       i32,
	size:       [2]i32,
	state:      Cache_State,
	limit:      i32,
	upgrading:  bool,
	seen:       u64,
	last_frame: u64,
	need:       f32,
	need_last:  f32,
	need_frame: u64,
	ticket:     u32,
}

// Uploads a decode (mip levels in `decoded.levels`) and returns a texture handle, 0 if it failed.
Image_Upload :: proc(user: rawptr, decoded: ^Decoded) -> u32
Image_Release :: proc(user: rawptr, texture: u32)

// Images by source, decoded off the main thread at the size they are drawn at, into textures
// the owner makes with `upload` on its own device. Set `frame` each frame.
Image_Cache :: struct {
	list:         [dynamic]Cached_Image,
	ids:          map[string]int,
	free:         [dynamic]int,
	// Texture bytes held, against `budget`.
	bytes:        int,
	budget:       int,
	evicted:      int,
	frame:        u64,
	ticket:       u32,
	decoder:      ^Decoder,
	owns_decoder: bool,
	// Reads sources without bytes on a decode thread; nil reads them as file paths.
	source:       Image_Source,
	// Reload smaller once drawn this many times below the decoded size.
	shrink:       f32,
	upload:       Image_Upload,
	release:      Image_Release,
	user:         rawptr,
}

// Without a decoder the cache makes its own.
image_cache_init :: proc(
	cache: ^Image_Cache,
	upload: Image_Upload,
	release: Image_Release,
	user: rawptr,
	decoder: ^Decoder = nil,
) {
	cache.budget = IMAGE_BUDGET_DEFAULT
	cache.shrink = 4
	cache.upload = upload
	cache.release = release
	cache.user = user
	cache.decoder = decoder
	if decoder == nil {
		cache.decoder = new(Decoder)
		cache.owns_decoder = true
	}
}

// Releases every texture and stops an owned decoder.
image_cache_destroy :: proc(cache: ^Image_Cache) {
	if cache.owns_decoder && cache.decoder != nil {
		decode_stop(cache.decoder)
		free(cache.decoder)
	}
	cache.decoder = nil
	for &image in cache.list {
		if image.state == .Ready do cache.release(cache.user, image.texture)
		delete(image.src)
		delete(image.bytes)
	}
	delete(cache.list)
	delete(cache.ids)
	delete(cache.free)
	cache.list = nil
	cache.ids = nil
	cache.free = nil
	cache.bytes = 0
}

image_cache_find :: proc(cache: ^Image_Cache, src: string) -> (int, bool) {
	id, ok := cache.ids[src]
	return id, ok
}

// The entry for a source, made on first use.
image_cache_intern :: proc(cache: ^Image_Cache, src: string) -> int {
	if existing_id, ok := cache.ids[src]; ok do return existing_id

	owned_src := strings.clone(src)
	id: int
	if len(cache.free) > 0 {
		id = pop(&cache.free)
		invariant(cache.list[id].src == "", "dui: free image slot still holds an image")
		cache.list[id] = {
			src = owned_src,
		}
	} else {
		append(&cache.list, Cached_Image{src = owned_src})
		id = len(cache.list) - 1
	}
	cache.ids[owned_src] = id
	cache.list[id].seen = cache.frame
	return id
}

// An image from bytes the app has, under `key`; the bytes are copied once.
image_cache_intern_bytes :: proc(cache: ^Image_Cache, key: string, bytes: []u8) -> int {
	if existing_id, ok := cache.ids[key]; ok do return existing_id

	id := image_cache_intern(cache, key)
	cache.list[id].bytes = make([]u8, len(bytes))
	copy(cache.list[id].bytes, bytes)
	return id
}

// Asks about an image without drawing it: loads it at `px` when its size isn't known yet, and
// retries a failure that wasn't asked about last frame.
image_cache_ask :: proc(cache: ^Image_Cache, id: int, px: f32) -> Image_Info {
	image := &cache.list[id]
	seen_before := image.seen
	image.seen = cache.frame

	switch image.state {
	case .Idle:
		if image.size == {} {
			image.state = .Loading
			image.limit = image_limit(px)
			image_cache_load(cache, id)
		}
	case .Failed:
		if seen_before + 1 < cache.frame {
			image.state = .Loading
			image.limit = image_limit(px)
			image_cache_load(cache, id)
		}
	case .Loading, .Ready:
	}

	return image_cache_info(&cache.list[id])
}

image_cache_info :: proc(image: ^Cached_Image) -> Image_Info {
	if image.state == .Failed do return {state = .Failed}
	if image.size == {} do return {state = .Loading}

	return {state = .Ready, size = {f32(image.size.x), f32(image.size.y)}}
}

// Marks an image drawn this frame with its longest side at `drawn_px` device px, loading it at
// that size if it isn't loaded. image_cache_end_frame reloads it bigger or smaller to fit.
image_cache_draw :: proc(
	cache: ^Image_Cache,
	id: int,
	drawn_px: f32,
) -> (
	texture: u32,
	ready: bool,
) {
	image := &cache.list[id]
	image.last_frame = cache.frame
	if image.need_frame != cache.frame {
		image.need_last = image.need
		image.need = 0
		image.need_frame = cache.frame
	}
	image.need = max(image.need, drawn_px)

	switch image.state {
	case .Idle:
		image.state = .Loading
		image.limit = image_limit(drawn_px)
		image_cache_load(cache, id)
	case .Ready:
		return image.texture, true
	case .Loading, .Failed:
	}
	return 0, false
}

@(private)
image_cache_load :: proc(cache: ^Image_Cache, id: int) {
	image := &cache.list[id]
	cache.ticket += 1
	image.ticket = cache.ticket

	job := Decode_Job {
		image  = i32(id),
		ticket = image.ticket,
		max_px = image.limit,
		src    = image.src,
		source = cache.source,
	}
	if image.bytes != nil {
		job.bytes = make([]u8, len(image.bytes), runtime.heap_allocator())
		copy(job.bytes, image.bytes)
	}
	decode_submit(cache.decoder, job)
}

// Uploads decodes as they finish, up to `max_count`; true if any arrived.
image_cache_poll :: proc(cache: ^Image_Cache, max_count := max(int)) -> (arrived: bool) {
	if !cache.decoder.started do return false

	for _ in 0 ..< max_count {
		decoded := decode_take_one(cache.decoder) or_break
		image_cache_arrive(cache, &decoded)
		arrived = true
	}
	return arrived
}

// Uploads one result of decode_take_one and frees its pixels; for owners that budget uploads.
image_cache_arrive :: proc(cache: ^Image_Cache, decoded: ^Decoded) {
	defer decoded_free(decoded)

	id := int(decoded.image)
	is_stale := id < 0 || id >= len(cache.list) || cache.list[id].ticket != decoded.ticket
	if is_stale do return

	image := &cache.list[id]
	keep := image.state == .Loading || (image.upgrading && image.state == .Ready)
	if !keep do return

	texture: u32
	if decoded.pixels != nil do texture = cache.upload(cache.user, decoded)

	if image.upgrading && image.state == .Ready {
		image.upgrading = false
		if texture != 0 {
			cache.release(cache.user, image.texture)
			cache.bytes -= cached_bytes(image)
			image.texture = texture
			image.w = decoded.w
			image.h = decoded.h
			cache.bytes += cached_bytes(image)
		}
		return
	}

	if texture == 0 {
		image.state = .Failed
		image.size = {}
		return
	}

	image.texture = texture
	image.w = decoded.w
	image.h = decoded.h
	image.size = decoded.size
	image.state = .Ready
	cache.bytes += cached_bytes(image)
}

// True while an image drawn before is on its way, or at the size it is drawn at: its frames show
// no picture there yet, or one about to change. A decode alone doesn't say: one at the drawn size
// starts only once a frame has drawn the first.
@(private)
image_cache_loading :: proc(cache: ^Image_Cache) -> bool {
	for &image in cache.list {
		on_its_way := image.state == .Loading || image.upgrading
		if on_its_way && image.last_frame > 0 do return true
	}
	return false
}

// True while decodes wait to be uploaded.
image_cache_waiting :: proc(cache: ^Image_Cache) -> bool {
	return cache.decoder != nil && cache.decoder.started && decode_done_count(cache.decoder) > 0
}

// Reloads images drawn far from their decoded size, then evicts the least recently drawn
// textures until `budget` holds. Images drawn in the last two frames stay.
image_cache_end_frame :: proc(cache: ^Image_Cache) {
	for &image, id in cache.list {
		needed_this_frame := image.need_frame == cache.frame
		if image.state == .Ready && !image.upgrading && needed_this_frame {
			image_cache_retune(cache, id)
		}
	}

	for cache.bytes > cache.budget {
		oldest_idx := -1
		for &image, i in cache.list {
			drawn_recently := image.last_frame + 2 > cache.frame
			older_than_oldest :=
				oldest_idx < 0 || image.last_frame < cache.list[oldest_idx].last_frame
			if image.state == .Ready && !drawn_recently && older_than_oldest {
				oldest_idx = i
			}
		}
		if oldest_idx < 0 do break

		image_cache_unload(cache, oldest_idx)
		cache.evicted += 1
	}

	when DUI_ASSERTS {
		ready_bytes := 0
		for &image in cache.list {
			if image.state == .Ready do ready_bytes += cached_bytes(&image)
		}
		invariant(ready_bytes == cache.bytes, "dui: image cache bytes disagree with its textures")

		for src, id in cache.ids {
			invariant(id >= 0 && id < len(cache.list), "dui: image cache id is outside its list")
			invariant(cache.list[id].src == src, "dui: image cache id names another image")
		}
	}
}

@(private)
image_cache_retune :: proc(cache: ^Image_Cache, id: int) {
	image := &cache.list[id]
	have := f32(max(image.w, image.h))
	need := max(image.need, image.need_last)
	limit := image_limit(need)
	capped := i32(have) + 1 >= image.limit
	grow := capped && limit > image.limit
	shrink := have >= IMAGE_MIN_PX * 4 && have >= need * cache.shrink && limit < image.limit

	if !grow && !shrink do return

	image.upgrading = true
	image.limit = limit
	image_cache_load(cache, id)
}

// Drops an image's texture but keeps the entry; it reloads when drawn again.
image_cache_unload :: proc(cache: ^Image_Cache, id: int) {
	image := &cache.list[id]
	if image.state == .Ready {
		cache.release(cache.user, image.texture)
		cache.bytes -= cached_bytes(image)
		invariant(cache.bytes >= 0, "dui: image cache bytes went negative")
	}

	image.texture = 0
	image.w = 0
	image.h = 0
	image.state = .Idle
	image.upgrading = false
	image.ticket = 0
}

// Forgets an image: texture, entry and source. A decode still running for it is dropped.
image_cache_forget :: proc(cache: ^Image_Cache, id: int) {
	image := &cache.list[id]
	if image.src == "" do return

	image_cache_unload(cache, id)
	delete_key(&cache.ids, image.src)
	delete(image.src)
	delete(image.bytes)
	image^ = {}
	append(&cache.free, id)
}

// Forgets images neither asked about nor drawn in the last `idle_frames` frames.
image_cache_sweep :: proc(cache: ^Image_Cache, idle_frames: u64) {
	for &image, id in cache.list {
		used := max(image.seen, image.last_frame)
		if image.src != "" && used + idle_frames < cache.frame {
			image_cache_forget(cache, id)
		}
	}
}

@(private)
image_limit :: proc(px: f32) -> i32 {
	limit := i32(IMAGE_MIN_PX)
	for limit < IMAGE_MAX_PX && f32(limit) < px * 2 {
		limit *= 2
	}
	return limit
}

@(private)
cached_bytes :: #force_inline proc(image: ^Cached_Image) -> int {
	return int(image.w) * int(image.h) * 4 * 4 / 3
}
