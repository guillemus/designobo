#+build !js
#+private
package dui

import sdl "libs/sdl3"

// Images nobody asked about or drew for this many frames are forgotten: texture, entry and src.
IMAGE_FORGET_FRAMES :: 600
IMAGE_SWEEP_EVERY :: 60

images_init :: proc(renderer: ^Renderer) {
	image_cache_init(&renderer.images, renderer_image_upload, renderer_image_release, renderer)
}

images_destroy :: proc(renderer: ^Renderer) {
	image_cache_destroy(&renderer.images)
}

gpu_image_info :: proc(renderer: ^Renderer, src: string) -> Image_Info {
	cache := &renderer.images
	cache.source = renderer.image_source
	return image_cache_ask(cache, image_cache_intern(cache, src), window_px(renderer) / 2)
}

@(private = "file")
window_px :: proc(renderer: ^Renderer) -> f32 {
	width, height: i32
	_ = sdl.GetWindowSizeInPixels(renderer.window, &width, &height)
	return f32(max(width, height))
}

images_poll :: proc(renderer: ^Renderer) -> (arrived: bool) {
	decoder := renderer.images.decoder
	if !decoder.started do return false

	sched := &renderer.sched
	for sched_room(sched, UNIT_IMAGE, decode_next_weight(decoder)) {
		decoded := decode_take_one(decoder) or_break

		arrived = true
		sched_unit_begin(sched, UNIT_IMAGE)
		weight := decoded_weight(decoded)
		image_cache_arrive(&renderer.images, &decoded)
		sched_unit_end(sched, weight)
	}

	return arrived
}

images_waiting :: proc(renderer: ^Renderer) -> bool {
	return image_cache_waiting(&renderer.images)
}

@(private = "file")
renderer_image_release :: proc(user: rawptr, texture: u32) {
	gpu_delete_texture((^Renderer)(user), texture)
}

@(private = "file")
renderer_image_upload :: proc(user: rawptr, decoded: ^Decoded) -> u32 {
	renderer := (^Renderer)(user)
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
	if texture == nil do return 0
	if renderer.oom {
		sdl.ReleaseGPUTexture(renderer.device, texture)
		return 0
	}

	level_start := 0
	for level in 0 ..< u32(decoded.levels) {
		level_w := max(u32(decoded.w) >> level, 1)
		level_h := max(u32(decoded.h) >> level, 1)
		level_bytes := int(level_w * level_h * 4)
		stage_texture(renderer, texture, 0, 0, level_w, level_h, decoded.pixels[level_start:][:level_bytes], level)
		level_start += level_bytes
	}

	return new_handle(renderer, {texture, u32(decoded.w), u32(decoded.h), TEX_RGBA8})
}

@(private)
gpu_draw_image :: proc(renderer: ^Renderer, command: Command) {
	if command.opacity <= 0 do return

	id, known := image_cache_find(&renderer.images, command.image)
	if !known do return

	rect := scale_rect(command.rect, renderer.density)
	drawn_px := max(rect.w / max(command.uv.w, 1e-3), rect.h / max(command.uv.h, 1e-3))
	texture, ready := image_cache_draw(&renderer.images, id, drawn_px)
	if !ready do return

	uv := [4]f32{command.uv.x, command.uv.y, command.uv.x + command.uv.w, command.uv.y + command.uv.h}
	push_texture(renderer, texture, rect, uv, command.radius * renderer.density, command.opacity, renderer.clip)
}

images_end_frame :: proc(renderer: ^Renderer) {
	image_cache_end_frame(&renderer.images)
	if renderer.frame % IMAGE_SWEEP_EVERY == 0 {
		image_cache_sweep(&renderer.images, IMAGE_FORGET_FRAMES)
	}
}
