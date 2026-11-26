#+build !js
#+private
package doui

import "base:runtime"
import "core:strings"
import sdl "vendor/sdl3"

Gpu_Image_State :: enum u8 {
	Idle,
	Loading,
	Ready,
	Failed,
}

IMAGE_BUDGET_DEFAULT :: 256 << 20
IMAGE_MIN_PX :: 128
IMAGE_MAX_PX :: 8192
IMAGE_SHRINK :: 4

Image :: struct {
	src:        string,
	texture:    u32,
	w, h:       i32,
	size:       [2]i32,
	state:      Gpu_Image_State,
	limit:      i32,
	upgrading:  bool,
	seen:       u64,
	last_frame: u64,
	need:       f32,
	need_last:  f32,
	need_frame: u64,
	ticket:     u32,
}

Images :: struct {
	list:    [dynamic]Image,
	ids:     map[string]int,
	bytes:   int,
	budget:  int,
	ticket:  u32,
	decoder: ^Decoder,
	evicted: int,
}

images_init :: proc(renderer: ^Renderer) {
	images := &renderer.images
	images.budget = IMAGE_BUDGET_DEFAULT
	images.decoder = new(Decoder)
}

images_destroy :: proc(renderer: ^Renderer) {
	images := &renderer.images
	if images.decoder != nil {
		decode_stop(images.decoder)
		free(images.decoder)
		images.decoder = nil
	}
	for image in images.list {
		delete(image.src)
	}
	delete(images.list)
	delete(images.ids)
}

gpu_image_info :: proc(renderer: ^Renderer, src: string) -> Image_Info {
	id := image_intern(renderer, src)
	image := &renderer.images.list[id]
	seen_before := image.seen
	image.seen = renderer.frame

	switch image.state {
	case .Idle:
		if image.size == {} {
			image.state = .Loading
			image.limit = image_limit(window_px(renderer) / 2)
			image_load(renderer, id, image)
		}
	case .Failed:
		if seen_before + 1 < renderer.frame {
			image.state = .Loading
			image.limit = image_limit(window_px(renderer) / 2)
			image_load(renderer, id, image)
		}
	case .Loading, .Ready:
	}

	return image_public(image)
}

@(private)
image_public :: proc(image: ^Image) -> Image_Info {
	if image.state == .Failed {
		return {state = .Failed}
	}
	if image.size == {} {
		return {state = .Loading}
	}
	return {state = .Ready, size = {f32(image.size.x), f32(image.size.y)}}
}

@(private)
window_px :: proc(renderer: ^Renderer) -> f32 {
	width, height: i32
	_ = sdl.GetWindowSizeInPixels(renderer.window, &width, &height)
	return f32(max(width, height))
}

@(private)
image_intern :: proc(renderer: ^Renderer, src: string) -> int {
	images := &renderer.images
	if existing_id, ok := images.ids[src]; ok {
		return existing_id
	}

	owned_src := strings.clone(src)
	append(&images.list, Image{src = owned_src})
	id := len(images.list) - 1
	images.ids[owned_src] = id
	return id
}

image_limit :: proc(px: f32) -> i32 {
	limit := i32(IMAGE_MIN_PX)
	for limit < IMAGE_MAX_PX && f32(limit) < px * 2 {
		limit *= 2
	}
	return limit
}

@(private)
image_load :: proc(renderer: ^Renderer, id: int, image: ^Image) {
	images := &renderer.images
	images.ticket += 1
	image.ticket = images.ticket

	heap := runtime.heap_allocator()
	job := Decode_Job {
		image  = i32(id),
		ticket = image.ticket,
		max_px = image.limit,
	}

	if renderer.image_source != nil {
		bytes, ok := renderer.image_source(image.src, heap)
		if !ok || len(bytes) == 0 {
			delete(bytes, heap)
			image_loaded(renderer, {image = i32(id), ticket = image.ticket}, 0)
			return
		}
		job.bytes = bytes
	} else {
		job.src = strings.clone(image.src, heap)
	}

	decode_submit(images.decoder, job)
}

images_poll :: proc(renderer: ^Renderer) -> (arrived: bool) {
	decoder := renderer.images.decoder
	if !decoder.started {
		return false
	}

	sched := &renderer.sched
	for sched_room(sched, UNIT_IMAGE, decode_next_weight(decoder)) {
		decoded := decode_take_one(decoder) or_break

		arrived = true
		sched_unit_begin(sched, UNIT_IMAGE)

		texture: u32
		if decoded.pixels != nil {
			texture = image_texture(renderer, decoded)
			delete(decoded.pixels, runtime.heap_allocator())
		}

		image_loaded(renderer, decoded, texture)
		sched_unit_end(sched, decoded_weight(decoded))
	}

	return arrived
}

images_waiting :: proc(renderer: ^Renderer) -> bool {
	decoder := renderer.images.decoder
	return decoder.started && decode_done_count(decoder) > 0
}

@(private)
image_loaded :: proc(renderer: ^Renderer, decoded: Decoded, texture: u32) {
	images := &renderer.images
	id := int(decoded.image)
	is_stale := id < 0 || id >= len(images.list) || images.list[id].ticket != decoded.ticket
	if is_stale {
		gpu_delete_texture(renderer, texture)
		return
	}

	image := &images.list[id]
	if image.upgrading && image.state == .Ready {
		image.upgrading = false
		if texture != 0 {
			gpu_delete_texture(renderer, image.texture)
			images.bytes -= image_bytes(image)
			image.texture = texture
			image.w = decoded.w
			image.h = decoded.h
			images.bytes += image_bytes(image)
		}
		return
	}

	if image.state != .Loading {
		gpu_delete_texture(renderer, texture)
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
	images.bytes += image_bytes(image)
}

@(private)
image_texture :: proc(renderer: ^Renderer, decoded: Decoded) -> u32 {
	texture_info := sdl.GPUTextureCreateInfo {
		type                 = .D2,
		format               = .R8G8B8A8_UNORM,
		usage                = {.SAMPLER},
		width                = u32(decoded.w),
		height               = u32(decoded.h),
		layer_count_or_depth = 1,
		num_levels           = u32(decoded.levels),
	}
	texture := sdl.CreateGPUTexture(renderer.device, texture_info)
	if texture == nil {
		return 0
	}

	at := 0
	for level in 0 ..< u32(decoded.levels) {
		level_w := max(u32(decoded.w) >> level, 1)
		level_h := max(u32(decoded.h) >> level, 1)
		level_bytes := int(level_w * level_h * 4)
		stage_texture(renderer, texture, 0, 0, level_w, level_h, decoded.pixels[at:][:level_bytes], level)
		at += level_bytes
	}

	return new_handle(renderer, {texture, u32(decoded.w), u32(decoded.h), TEX_RGBA8})
}

image_bytes :: #force_inline proc(image: ^Image) -> int {
	return int(image.w) * int(image.h) * 4 * 4 / 3
}

@(private)
image_unload :: proc(renderer: ^Renderer, image: ^Image) {
	if image.state == .Ready {
		gpu_delete_texture(renderer, image.texture)
		renderer.images.bytes -= image_bytes(image)
	}

	image.texture = 0
	image.w = 0
	image.h = 0
	image.state = .Idle
	image.upgrading = false
	image.ticket = 0
}

@(private)
gpu_draw_image :: proc(renderer: ^Renderer, command: Command) {
	if command.opacity <= 0 do return

	id, known := renderer.images.ids[command.image]
	if !known do return

	image := &renderer.images.list[id]
	image.last_frame = renderer.frame

	rect := scale_rect(command.rect, renderer.density)
	drawn_px := max(rect.w / max(command.uv.w, 1e-3), rect.h / max(command.uv.h, 1e-3))
	if image.need_frame != renderer.frame {
		image.need_last = image.need
		image.need = 0
		image.need_frame = renderer.frame
	}
	image.need = max(image.need, drawn_px)

	switch image.state {
	case .Idle:
		if image.size != {} {
			image.state = .Loading
			image.limit = image_limit(drawn_px)
			image_load(renderer, id, image)
		}
	case .Ready:
		uv := [4]f32{command.uv.x, command.uv.y, command.uv.x + command.uv.w, command.uv.y + command.uv.h}
		push_texture(
			renderer,
			image.texture,
			rect,
			uv,
			command.radius * renderer.density,
			command.opacity,
			renderer.clip,
		)
	case .Loading, .Failed:
	}
}

images_end_frame :: proc(renderer: ^Renderer) {
	images_retune(renderer)
	images_enforce_budget(renderer)
}

@(private)
images_retune :: proc(renderer: ^Renderer) {
	for &image, id in renderer.images.list {
		needed_this_frame := image.need_frame == renderer.frame
		if image.state == .Ready && !image.upgrading && needed_this_frame {
			image_retune(renderer, id, &image)
		}
	}
}

@(private)
image_retune :: proc(renderer: ^Renderer, id: int, image: ^Image) {
	have := f32(max(image.w, image.h))
	need := max(image.need, image.need_last)
	limit := image_limit(need)
	capped := i32(have) + 1 >= image.limit
	grow := capped && limit > image.limit
	shrink := have >= IMAGE_MIN_PX * 4 && have >= need * IMAGE_SHRINK && limit < image.limit

	if !grow && !shrink do return

	image.upgrading = true
	image.limit = limit
	image_load(renderer, id, image)
}

@(private)
images_enforce_budget :: proc(renderer: ^Renderer) {
	images := &renderer.images
	for images.bytes > images.budget {
		oldest := -1

		for &image, i in images.list {
			drawn_recently := image.last_frame + 2 > renderer.frame
			older_than_oldest := oldest < 0 || image.last_frame < images.list[oldest].last_frame
			if image.state == .Ready && !drawn_recently && older_than_oldest {
				oldest = i
			}
		}

		if oldest < 0 do return

		image_unload(renderer, &images.list[oldest])
		images.evicted += 1
	}
}
