package renderer

import "app:arena"
import "base:runtime"
import "core:mem"
import "core:mem/virtual"
import "core:strings"
import "libs:dui"
import sdl "libs:dui/libs/sdl3"

// The native host: fonts embedded in the binary, images decoded by ImageIO, and dui's renderer for
// the GPU. In the app it is dui's window renderer and the renderer draws into textures of dui's
// frame (draw_begin); alone (tests, tools) it is an offscreen renderer drawing into a target of
// its own that it can read back.

Font_Request :: struct {
	style:  i32,
	family: string,
	weight: i32,
	italic: bool,
}

LAYER_MAX :: 8192

Host :: struct {
	gpu:           ^dui.Renderer,
	// Drawing without dui's frame: the renderer's own frames go to the GPU on their own.
	alone:         bool,
	// Glyph curves and bands (curves.odin), which every pass reads along with the gradient ramps.
	storage:       [2]dui.Storage,
	scene:         dui.Gpu_Buffer,
	previews:      dui.Gpu_Buffer,
	// What draw_begin draws into, its top left at origin (device px) in the frame, and the color
	// it starts from until the first pass.
	target:        dui.Texture,
	origin:        [2]f32,
	clear:         Maybe(Color),
	own_target:    dui.Texture, // the offscreen target of gpu_begin_frame
	// Read the next frame's pixels back (into pixels).
	capture:       bool,
	pixels:        []u8, // RGBA, straight from the last capture
	pixels_arena:  virtual.Arena,
	pixels_w:      u32,
	pixels_h:      u32,
	files:         [dynamic][]u8,
	file_keys:     map[string]i32,
	// Turns a font request into the style's words for on_font_style: flags, weight, file count,
	// then a file id and face index per file.
	font_resolve:  proc(request: Font_Request, words: ^[dynamic]u32),
	font_bytes:    proc(key: string) -> []u8,
	font_requests: [dynamic]Font_Request,
	file_requests: [dynamic]i32,
	requests_mem:  [2]virtual.Arena,
	requests_at:   int,
	// The app finds an image's bytes by its url (its library of images).
	image_source:  proc(url: string) -> []u8,
}

host: Host

own_gpu: dui.Renderer

host_init :: proc(gpu: ^dui.Renderer, fonts: [][]u8, alone := false) {
	host.gpu = gpu
	host.alone = alone
	for font_file in fonts {
		append(&host.files, font_file)
	}
}

// Alone, on a GPU device of its own. SDL's video must be initialised.
host_open :: proc(fonts: [][]u8) -> bool {
	if !dui.offscreen_init(&own_gpu) do return false

	host_init(&own_gpu, fonts, alone = true)
	return true
}

// The app's clock: dui's, which runs on a video's clock while it records, set as each frame
// starts; real time within the frame. Real time alone (tests, tools).
Clock :: struct {
	base:    f64,
	real_at: f64,
}

clock: Clock

host_now :: proc() -> f64 {
	if clock.real_at == 0 do return real_ms()

	return clock.base + real_ms() - clock.real_at
}

real_ms :: proc() -> f64 {
	return f64(sdl.GetTicksNS()) / 1e6
}

clock_set :: proc(ms: f64) {
	clock.base = ms
	clock.real_at = real_ms()
}

gpu_texture_gen :: proc(texture: u32) -> u32 {
	return dui.texture_gen(host.gpu, texture)
}

gpu_texture_bump :: proc(texture: u32) {
	dui.texture_bump(host.gpu, texture)
}

// A texture of format TEX_R8 or TEX_RGBA8 for uploads, or TEX_TARGET for passes to draw into.
gpu_create_texture :: proc(w, h: i32, format: i32) -> u32 {
	switch format {
	case TEX_TARGET:
		return dui.target_create(host.gpu, int(w), int(h))
	case TEX_R8:
		return dui.texture_create(host.gpu, int(w), int(h), .R8)
	}
	return dui.texture_create(host.gpu, int(w), int(h), .RGBA8)
}

host_image_texture :: proc(decoded: dui.Decoded) -> u32 {
	decoded := decoded
	return dui.texture_create_image(host.gpu, &decoded)
}

gpu_texture_upload :: proc(texture: u32, x, y, w, h: i32, format: i32, data: rawptr, size: int) {
	bytes := ([^]u8)(data)[:size]
	dui.texture_upload(host.gpu, texture, int(x), int(y), int(w), int(h), bytes)
}

gpu_delete_texture :: proc(texture: u32) {
	if texture == 0 do return

	dui.texture_destroy(host.gpu, texture)
	resources_changed()
}

texture_of :: proc(handle: u32) -> ^sdl.GPUTexture {
	if handle == 0 || int(handle) >= len(host.gpu.textures) do return nil

	return host.gpu.textures[handle].texture
}

gpu_layer_texture :: proc(depth: int, w, h: i32) -> u32 {
	if host.gpu == nil do return 0

	return dui.layer_texture(host.gpu, depth, int(w), int(h))
}

gpu_storage_upload :: proc(which: i32, offset: int, data: rawptr, size: int, capacity: int) {
	if which < 0 || which > 1 do return

	bytes := ([^]u8)(data)[:size]
	dui.storage_upload(host.gpu, &host.storage[which], offset, bytes, capacity)
}

// What the renderer's passes read besides their instances: its own gradient ramps and glyph
// curves, not dui's.
host_own :: proc() -> dui.Pass_Own {
	return {ramp = state.ramps.texture, curves = host.storage[0], bands = host.storage[1]}
}

// The camera (scale, x, y, unused) moved so the target's top left is the origin; inside an
// opacity layer the layer's pass already maps to its texture.
host_camera :: proc(camera := [4]f32{1, 0, 0, 0}) -> dui.Camera {
	if len(host.gpu.pass_stack) > 0 do return {camera[0], {camera[1], camera[2]}}

	return {camera[0], {camera[1] - host.origin.x, camera[2] - host.origin.y}}
}

// The color the target starts from, for the first pass that draws into it.
host_clear_take :: proc() -> Maybe(Color) {
	clear_color := host.clear
	host.clear = nil
	return clear_color
}

// Alone: the frame draws into an offscreen target of its own.
gpu_begin_frame :: proc(w, h: i32, background: Color) {
	w, h := max(w, 1), max(h, 1)
	if host.alone do dui.offscreen_frame(host.gpu)

	size := dui.texture_size(host.gpu, host.own_target)
	if host.own_target == 0 || size != {int(w), int(h)} {
		dui.texture_destroy(host.gpu, host.own_target)
		host.own_target = dui.target_create(host.gpu, int(w), int(h))
	}
	host.target = host.own_target
	host.origin = {}
	host.clear = background
}

gpu_own_target_free :: proc() {
	dui.texture_destroy(host.gpu, host.own_target)
	host.own_target = 0
	host.target = 0
}

// In the app: what follows draws into target (a dui texture) on dui's frame, its top left at
// origin in the frame. Without a clear color it draws over what the target holds.
gpu_target_begin :: proc(target: dui.Texture, origin: [2]f32, clear: Maybe(Color)) {
	host.target = target
	host.origin = origin
	host.clear = clear
}

gpu_target_end :: proc() {
	host_clear_pass()
	host.target = 0
	host.origin = {}
}

// A target nothing was drawn into still gets its clear color.
@(private = "file")
host_clear_pass :: proc() {
	if host.target == 0 || host.clear == nil do return

	if dui.pass_begin(host.gpu, host.target, clear = host_clear_take()) {
		dui.pass_end(host.gpu)
	}
}

// Alone: submits the frame, reading it back when capture is set.
gpu_end_frame :: proc() {
	host_clear_pass()
	if host.capture && host.own_target != 0 {
		pixels, w, h, ok := dui.texture_read(host.gpu, host.own_target)
		if ok {
			host.pixels = make([]u8, len(pixels), arena.reset(&host.pixels_arena))
			copy(host.pixels, pixels)
			host.pixels_w = u32(w)
			host.pixels_h = u32(h)
		}
		host.capture = false
	} else {
		dui.offscreen_submit(host.gpu)
	}
	host.target = 0
}

// Alone with a window: shows the frame in it and submits.
gpu_present :: proc(window: ^sdl.Window) {
	host_clear_pass()
	command_buffer := host.gpu.command_buffer
	swapchain: ^sdl.GPUTexture
	swap_w, swap_h: u32
	if command_buffer != nil &&
	   sdl.WaitAndAcquireGPUSwapchainTexture(
		   command_buffer,
		   window,
		   &swapchain,
		   &swap_w,
		   &swap_h,
	   ) &&
	   swapchain != nil {
		frame := host.gpu.textures[host.own_target]
		w, h := min(swap_w, frame.w), min(swap_h, frame.h)
		blit := sdl.GPUBlitInfo {
			source = {texture = frame.texture, w = w, h = h},
			destination = {texture = swapchain, w = w, h = h},
			load_op = .CLEAR,
		}
		sdl.BlitGPUTexture(command_buffer, blit)
	}
	dui.offscreen_submit(host.gpu)
	host.target = 0
}

// Gives back the buffers uploads and passes go through, which a heavy page grew; they grow again
// as needed.
gpu_trim :: proc() {
	dui.buffer_destroy(host.gpu, &host.previews)
	dui.renderer_trim(host.gpu)
}

// Font requests are answered between frames, as the browser answered them later.
host_font_load :: proc(style: i32, family: string, weight: i32, italic: b32) {
	request := Font_Request {
		style  = style,
		family = strings.clone(family, requests_alloc()),
		weight = weight,
		italic = bool(italic),
	}
	append(&host.font_requests, request)
}

host_font_file :: proc(file: i32) {
	append(&host.file_requests, file)
}

host_font_id :: proc(key: string) -> i32 {
	if known_id, ok := host.file_keys[key]; ok {
		return known_id
	}

	if host.font_bytes == nil do return -1

	bytes := host.font_bytes(key)
	if len(bytes) == 0 do return -1

	file_id := i32(len(host.files))
	append(&host.files, bytes)
	owned_key := strings.clone(key, runtime.heap_allocator())
	host.file_keys[owned_key] = file_id

	return file_id
}

requests_alloc :: proc() -> mem.Allocator {
	return virtual.arena_allocator(&host.requests_mem[host.requests_at])
}

// The frame's waits on the GPU and the swapchain, which dui times, so frame times can leave them out.
host_take_wait :: proc() {
	if host.gpu == nil do return

	wait_us := dui.frame_timing(host.gpu).waited_ms * 1000
	state.stats.wait_us = u32(wait_us)
	probe.wait_us += u64(wait_us)
}

// Answers what the renderer asked for since the last call. Returns whether anything arrived.
host_poll :: proc() -> bool {
	// Answering a request can make more, which go to the other arena.
	host.requests_at = 1 - host.requests_at
	arena.reset(&host.requests_mem[host.requests_at])
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	arrived := false

	for len(host.font_requests) > 0 || len(host.file_requests) > 0 {
		for i := 0; i < len(host.font_requests); i += 1 {
			request := host.font_requests[i]
			arrived = true
			words := make([dynamic]u32, context.temp_allocator)
			if host.font_resolve != nil do host.font_resolve(request, &words)

			on_font_style(int(request.style), words[:])
		}
		clear(&host.font_requests)

		for i := 0; i < len(host.file_requests); i += 1 {
			file := host.file_requests[i]
			arrived = true

			file_in_range := file >= 0 && int(file) < len(host.files)
			if file_in_range && host.files[file] != nil {
				file_bytes := host.files[file]
				on_font_file(int(file), raw_data(file_bytes), len(file_bytes))
			} else {
				on_font_file(int(file), nil, 0)
			}
		}
		clear(&host.file_requests)
	}

	if images_poll() do arrived = true

	if arrived do layout_dirty_frames()

	return arrived
}

// Keeps a frame read back elsewhere (dui's) as the capture: straight RGBA, w*h.
capture_keep :: proc(pixels: []u8, w, h: u32) {
	host.pixels = make([]u8, len(pixels), arena.reset(&host.pixels_arena))
	copy(host.pixels, pixels)
	host.pixels_w = w
	host.pixels_h = h
}
