package renderer

import sdl "../../vendor/doui/vendor/sdl3"
import "../arena"
import "../prof"
import "base:runtime"
import "core:log"
import "core:mem"
import "core:mem/virtual"
import "core:strings"

// The native host: GPU, fonts and images for the renderer, on SDL3's GPU API (Metal), with
// fonts embedded in the binary and images decoded by ImageIO. A frame records into one command
// buffer and draws into an offscreen target that is then copied to the window, so a hidden window
// or a capture sees the very pixels a person would.

Host_Texture :: struct {
	texture: ^sdl.GPUTexture,
	w, h:    u32,
	format:  i32,
}

DIRECT_MIN :: 16 << 20

Upload :: struct {
	texture:       ^sdl.GPUTexture, // a texture region, or else
	buffer:        ^sdl.GPUBuffer, // a buffer range
	x, y, w, h:    u32,
	at:            u32, // where its bytes start in host.staging
	size:          u32,
	buffer_offset: u32, // byte offset in buffer
	cycle:         bool,
	direct:        bool,
	level:         u32,
}

Font_Request :: struct {
	style:  i32,
	family: string,
	weight: i32,
	italic: bool,
}

Image_Request :: struct {
	image:  i32,
	ticket: u32,
	url:    string,
	max_px: i32,
}

Host_Pass :: struct {
	texture:  ^sdl.GPUTexture,
	pipeline: ^sdl.GPUGraphicsPipeline,
	vertex:   ^sdl.GPUBuffer,
	view:     [8]f32,
}

LAYER_DEPTH :: 8
LAYER_MAX :: 8192

Host :: struct {
	device:            ^sdl.GPUDevice,
	window:            ^sdl.Window,
	format:            sdl.GPUTextureFormat,
	pipeline:          ^sdl.GPUGraphicsPipeline,
	atlas_pipeline:    ^sdl.GPUGraphicsPipeline, // into RGBA atlas pages, replacing what it covers
	preview_pipeline:  ^sdl.GPUGraphicsPipeline,
	attribs:           [dynamic]sdl.GPUVertexAttribute,
	stride:            u32,
	sampler:           ^sdl.GPUSampler,
	textures:          [dynamic]Host_Texture, // by handle; 0 is none
	texture_gens:      [dynamic]u32,
	free_handles:      [dynamic]u32,
	buffers:           [dynamic]^sdl.GPUBuffer,
	free_buffers:      [dynamic]u32,
	view:              [8]f32,
	doomed:            [dynamic]^sdl.GPUTexture, // released once the frame is submitted
	doomed_buffers:    [dynamic]^sdl.GPUBuffer,
	empty:             ^sdl.GPUTexture,
	storage:           [2]^sdl.GPUBuffer,
	storage_cap:       [2]int,
	empty_storage:     ^sdl.GPUBuffer,
	instances:         ^sdl.GPUBuffer,
	instances_cap:     int,
	atlas_instances:   ^sdl.GPUBuffer,
	atlas_cap:         int,
	preview_instances: ^sdl.GPUBuffer,
	preview_cap:       int,
	scene:             ^sdl.GPUBuffer,
	scene_cap:         int,
	staging:           [dynamic]u8,
	uploads:           [dynamic]Upload,
	transfer:          ^sdl.GPUTransferBuffer,
	transfer_cap:      int,
	direct:            ^sdl.GPUTransferBuffer,
	direct_cap:        int,
	direct_map:        [^]u8,
	direct_used:       int,
	command_buffer:    ^sdl.GPUCommandBuffer,
	pass:              ^sdl.GPURenderPass,
	pass_info:         Host_Pass,
	pass_stack:        [dynamic]Host_Pass,
	layers:            [LAYER_DEPTH]u32,
	target:            ^sdl.GPUTexture,
	target_w:          u32,
	target_h:          u32,
	frame_w:           u32,
	swap_w:            u32,
	swap_h:            u32,
	frame_h:           u32,
	clear:             sdl.FColor,
	cleared:           bool,
	ramp:              u32,
	// What the next frame does besides drawing: read its pixels back (into pixels), and show it
	// in the window (off for exports and hidden runs).
	capture:           bool,
	present:           bool,
	hidden:            bool,
	pixels:            []u8, // RGBA, straight from the last capture
	pixels_arena:      virtual.Arena,
	pixels_w:          u32,
	pixels_h:          u32,
	fence:             ^sdl.GPUFence,
	files:             [dynamic][]u8,
	file_keys:         map[string]i32,
	// Turns a font request into the style's words for on_font_style: flags, weight, file count,
	// then a file id and face index per file.
	font_resolve:      proc(request: Font_Request, words: ^[dynamic]u32),
	font_bytes:        proc(key: string) -> []u8,
	font_requests:     [dynamic]Font_Request,
	file_requests:     [dynamic]i32,
	image_requests:    [dynamic]Image_Request,
	requests_mem:      [2]virtual.Arena,
	requests_at:       int,
	// The app finds an image's bytes by its url (its library of images).
	image_source:      proc(url: string) -> []u8,
}

host: Host

host_init :: proc(device: ^sdl.GPUDevice, window: ^sdl.Window, format: sdl.GPUTextureFormat, fonts: [][]u8) {
	host.device = device
	host.window = window
	host.format = format
	for font_file in fonts {
		append(&host.files, font_file)
	}

	host.present = true
	host.textures = make([dynamic]Host_Texture, 1, 256)
	host.texture_gens = make([dynamic]u32, 1, 256)

	sampler_info := sdl.GPUSamplerCreateInfo {
		min_filter     = .LINEAR,
		mag_filter     = .LINEAR,
		mipmap_mode    = .LINEAR,
		max_lod        = 1000,
		address_mode_u = .CLAMP_TO_EDGE,
		address_mode_v = .CLAMP_TO_EDGE,
		address_mode_w = .CLAMP_TO_EDGE,
	}
	host.sampler = sdl.CreateGPUSampler(device, sampler_info)

	empty_info := sdl.GPUTextureCreateInfo {
		type                 = .D2,
		format               = .R8G8B8A8_UNORM,
		usage                = {.SAMPLER},
		width                = 1,
		height               = 1,
		layer_count_or_depth = 1,
		num_levels           = 1,
	}
	host.empty = sdl.CreateGPUTexture(device, empty_info)

	blank_pixel := [4]u8{}
	stage_texture(host.empty, 0, 0, 1, 1, blank_pixel[:])
	host.empty_storage = sdl.CreateGPUBuffer(device, {usage = {.GRAPHICS_STORAGE_READ}, size = 16})
}

// Recordings run on a clock of their own (the app's script.odin): frames come as fast as they
// draw, each 1/30 s after the last, so a video takes less time to make than to watch.
Clock :: struct {
	virtual: bool,
	ms:      f64,
	offset:  f64, // keeps time from going back once a recording ends
}

clock: Clock

host_now :: proc() -> f64 {
	if clock.virtual {
		return clock.ms
	}

	return real_ms() + clock.offset
}

real_ms :: proc() -> f64 {
	return f64(sdl.GetTicksNS()) / 1e6
}

clock_start :: proc() {
	clock.ms = host_now()
	clock.virtual = true
}

clock_stop :: proc() {
	if !clock.virtual {
		return
	}

	clock.offset = clock.ms - real_ms()
	clock.virtual = false
}

@(private = "file")
ensure_cmd :: proc() -> ^sdl.GPUCommandBuffer {
	if host.command_buffer != nil {
		return host.command_buffer
	}

	if host.fence != nil {
		prof.zone("gpu fence wait")
		wait_start := real_ms()
		_ = sdl.WaitForGPUFences(host.device, true, &host.fence, 1)
		state.stats.wait_us += u32((real_ms() - wait_start) * 1000)
		probe.wait_us += u64((real_ms() - wait_start) * 1000)
		sched_waited(real_ms() - wait_start)
		sdl.ReleaseGPUFence(host.device, host.fence)
		host.fence = nil
	}

	host.command_buffer = sdl.AcquireGPUCommandBuffer(host.device)

	return host.command_buffer
}

@(private = "file")
stage :: proc(data: []u8) -> u32 {
	at := len(host.staging)
	// Texture rows from the transfer buffer must start 4-byte aligned on Metal.
	padding := (4 - at % 4) % 4

	need := at + padding + len(data)
	if need > cap(host.staging) {
		reserve(&host.staging, max(need, cap(host.staging) * 2, 1 << 20))
	}

	non_zero_resize(&host.staging, need)
	copy(host.staging[at + padding:], data)

	return u32(at + padding)
}

@(private = "file")
stage_texture :: proc(texture: ^sdl.GPUTexture, x, y, w, h: u32, data: []u8, level: u32 = 0) {
	at := stage(data)
	upload := Upload {
		texture = texture,
		x       = x,
		y       = y,
		w       = w,
		h       = h,
		at      = at,
		size    = u32(len(data)),
		level   = level,
	}
	append(&host.uploads, upload)
}

@(private = "file")
stage_buffer :: proc(buffer: ^sdl.GPUBuffer, offset: u32, data: []u8, cycle: bool) {
	at := stage(data)
	upload := Upload {
		buffer        = buffer,
		at            = at,
		size          = u32(len(data)),
		buffer_offset = offset,
		cycle         = cycle,
	}
	append(&host.uploads, upload)
}

// Sends what was staged in one copy pass, before the pass that needs it.
@(private = "file")
flush_uploads :: proc() {
	prof.zone("uploads")
	if len(host.uploads) == 0 {
		return
	}

	command_buffer := ensure_cmd()
	need := len(host.staging)
	gpu_direct_end()

	if need > 0 && need > host.transfer_cap {
		if host.transfer != nil {
			sdl.ReleaseGPUTransferBuffer(host.device, host.transfer)
		}

		host.transfer_cap = max(need, host.transfer_cap * 2, 4 << 20)
		host.transfer = sdl.CreateGPUTransferBuffer(host.device, {usage = .UPLOAD, size = u32(host.transfer_cap)})
	}

	if need > 0 {
		sched_unit_begin(UNIT_STAGE)
		mapped := ([^]u8)(sdl.MapGPUTransferBuffer(host.device, host.transfer, true))
		mem.copy(mapped, raw_data(host.staging), need)
		sdl.UnmapGPUTransferBuffer(host.device, host.transfer)
		sched_unit_end(need >> 16)
	}

	copy_pass := sdl.BeginGPUCopyPass(command_buffer)

	for upload in host.uploads {
		if upload.texture != nil {
			source := sdl.GPUTextureTransferInfo {
				transfer_buffer = host.transfer,
				offset          = upload.at,
				pixels_per_row  = upload.w,
				rows_per_layer  = upload.h,
			}
			destination := sdl.GPUTextureRegion {
				texture   = upload.texture,
				mip_level = upload.level,
				x         = upload.x,
				y         = upload.y,
				w         = upload.w,
				h         = upload.h,
				d         = 1,
			}
			sdl.UploadToGPUTexture(copy_pass, source, destination, false)
		} else {
			transfer_buffer := host.transfer
			if upload.direct {
				transfer_buffer = host.direct
			}

			source := sdl.GPUTransferBufferLocation{transfer_buffer, upload.at}
			destination := sdl.GPUBufferRegion{upload.buffer, upload.buffer_offset, upload.size}
			sdl.UploadToGPUBuffer(copy_pass, source, destination, upload.cycle)
		}
	}

	sdl.EndGPUCopyPass(copy_pass)

	host.direct_used = 0
	clear(&host.uploads)
	clear(&host.staging)
}

@(private = "file")
grow_buffer :: proc(buffer: ^^sdl.GPUBuffer, capacity: ^int, size: int, usage: sdl.GPUBufferUsageFlags) {
	if buffer^ != nil && capacity^ >= size {
		return
	}

	if buffer^ != nil {
		append(&host.doomed_buffers, buffer^)
	}

	capacity^ = max(size, capacity^ * 3 / 2, 1 << 16)
	buffer^ = sdl.CreateGPUBuffer(host.device, {usage = usage, size = u32(capacity^)})
}

gpu_attrib :: proc(location: u32, format: Attrib_Format, offset: uintptr) {
	element_format: sdl.GPUVertexElementFormat
	switch format {
	case .Float32x4:
		element_format = .FLOAT4
	case .Unorm8x4:
		element_format = .UBYTE4_NORM
	case .Uint8x4:
		element_format = .UBYTE4
	case .Uint16x2:
		element_format = .USHORT2
	}

	attribute := sdl.GPUVertexAttribute {
		location    = location,
		buffer_slot = 0,
		format      = element_format,
		offset      = u32(offset),
	}
	append(&host.attribs, attribute)
}

gpu_create_pipeline :: proc(code: string, stride: i32, slots: i32) -> bool {
	shader :: proc(
		code: string,
		entry: cstring,
		stage: sdl.GPUShaderStage,
		samplers, uniforms, storage: u32,
	) -> ^sdl.GPUShader {
		shader_info := sdl.GPUShaderCreateInfo {
			code_size           = len(code),
			code                = raw_data(code),
			entrypoint          = entry,
			format              = SHADER_FORMAT,
			stage               = stage,
			num_samplers        = samplers,
			num_uniform_buffers = uniforms,
			num_storage_buffers = storage,
		}

		return sdl.CreateGPUShader(host.device, shader_info)
	}

	vertex_shader := shader(code, "vs", .VERTEX, 0, 1, 0)
	fragment_shader := shader(code, "fs", .FRAGMENT, u32(slots) + 1, 1, 2)

	if vertex_shader == nil || fragment_shader == nil {
		log.error("shader:", sdl.GetError())
		return false
	}

	defer sdl.ReleaseGPUShader(host.device, vertex_shader)
	defer sdl.ReleaseGPUShader(host.device, fragment_shader)

	host.stride = u32(stride)
	vertex_buffer := sdl.GPUVertexBufferDescription {
		slot       = 0,
		pitch      = u32(stride),
		input_rate = .INSTANCE,
	}

	make_pipeline :: proc(
		vertex_shader, fragment_shader: ^sdl.GPUShader,
		vertex_buffer: ^sdl.GPUVertexBufferDescription,
		format: sdl.GPUTextureFormat,
		blend: bool,
	) -> ^sdl.GPUGraphicsPipeline {
		color_target := sdl.GPUColorTargetDescription {
			format = format,
		}

		if blend {
			color_target.blend_state = {
				src_color_blendfactor = .ONE,
				dst_color_blendfactor = .ONE_MINUS_SRC_ALPHA,
				color_blend_op        = .ADD,
				src_alpha_blendfactor = .ONE,
				dst_alpha_blendfactor = .ONE_MINUS_SRC_ALPHA,
				alpha_blend_op        = .ADD,
				enable_blend          = true,
			}
		}

		vertex_input := sdl.GPUVertexInputState {
			vertex_buffer_descriptions = vertex_buffer,
			num_vertex_buffers         = 1,
			vertex_attributes          = raw_data(host.attribs),
			num_vertex_attributes      = u32(len(host.attribs)),
		}
		pipeline_info := sdl.GPUGraphicsPipelineCreateInfo {
			vertex_shader = vertex_shader,
			fragment_shader = fragment_shader,
			vertex_input_state = vertex_input,
			primitive_type = .TRIANGLESTRIP,
			target_info = {color_target_descriptions = &color_target, num_color_targets = 1},
		}

		return sdl.CreateGPUGraphicsPipeline(host.device, pipeline_info)
	}

	host.pipeline = make_pipeline(vertex_shader, fragment_shader, &vertex_buffer, host.format, true)
	host.atlas_pipeline = make_pipeline(vertex_shader, fragment_shader, &vertex_buffer, .R8G8B8A8_UNORM, false)
	host.preview_pipeline = make_pipeline(vertex_shader, fragment_shader, &vertex_buffer, .R8G8B8A8_UNORM, true)

	clear(&host.attribs)

	if host.pipeline == nil || host.atlas_pipeline == nil || host.preview_pipeline == nil {
		log.error("pipeline:", sdl.GetError())
		return false
	}

	return true
}

@(private = "file")
new_handle :: proc(host_texture: Host_Texture) -> u32 {
	if free_count := len(host.free_handles); free_count > 0 {
		handle := host.free_handles[free_count - 1]
		pop(&host.free_handles)
		host.textures[handle] = host_texture
		host.texture_gens[handle] += 1
		return handle
	}

	append(&host.textures, host_texture)
	append(&host.texture_gens, 1)

	return u32(len(host.textures) - 1)
}

gpu_texture_gen :: proc(texture: u32) -> u32 {
	if int(texture) < len(host.texture_gens) {
		return host.texture_gens[texture]
	}

	return 0
}

gpu_texture_bump :: proc(texture: u32) {
	if int(texture) < len(host.texture_gens) {
		host.texture_gens[texture] += 1
	}
}

gpu_buffer_upload :: proc(handle: ^u32, capacity: ^int, data: rawptr, size: int) {
	if size <= 0 {
		return
	}

	if handle^ == 0 {
		if free_count := len(host.free_buffers); free_count > 0 {
			handle^ = host.free_buffers[free_count - 1]
			pop(&host.free_buffers)
		} else {
			if len(host.buffers) == 0 {
				append(&host.buffers, nil)
			}

			append(&host.buffers, nil)
			handle^ = u32(len(host.buffers) - 1)
		}

		capacity^ = 0
	}

	buffer := &host.buffers[handle^]
	if buffer^ == nil || capacity^ < size {
		if buffer^ != nil {
			append(&host.doomed_buffers, buffer^)
		}

		capacity^ = max(size, capacity^ * 5 / 4, 16 << 10)
		buffer^ = sdl.CreateGPUBuffer(host.device, {usage = {.VERTEX}, size = u32(capacity^)})
	}

	if !direct_stage(buffer^, data, size) {
		bytes := ([^]u8)(data)[:size]
		stage_buffer(buffer^, 0, bytes, true)
	}
}

@(private = "file")
direct_stage :: proc(buffer: ^sdl.GPUBuffer, data: rawptr, size: int) -> bool {
	if host.direct_map == nil {
		if host.direct_used > 0 {
			return false
		}

		if host.direct == nil || host.direct_cap < size {
			if host.direct != nil {
				sdl.ReleaseGPUTransferBuffer(host.device, host.direct)
			}

			host.direct_cap = max(size, host.direct_cap, DIRECT_MIN)
			host.direct = sdl.CreateGPUTransferBuffer(host.device, {usage = .UPLOAD, size = u32(host.direct_cap)})
		}

		host.direct_map = ([^]u8)(sdl.MapGPUTransferBuffer(host.device, host.direct, true))
		host.direct_used = 0
		if host.direct_map == nil {
			return false
		}
	}

	at := (host.direct_used + 3) &~ 3
	if at + size > host.direct_cap {
		return false
	}

	mem.copy(host.direct_map[at:], data, size)
	host.direct_used = at + size

	upload := Upload {
		buffer = buffer,
		at     = u32(at),
		size   = u32(size),
		cycle  = true,
		direct = true,
	}
	append(&host.uploads, upload)

	return true
}

gpu_direct_end :: proc() {
	if host.direct_map == nil {
		return
	}

	sdl.UnmapGPUTransferBuffer(host.device, host.direct)
	host.direct_map = nil
}

gpu_buffer_free :: proc(handle: u32) {
	if handle == 0 || int(handle) >= len(host.buffers) {
		return
	}

	if host.buffers[handle] != nil {
		append(&host.doomed_buffers, host.buffers[handle])
	}

	host.buffers[handle] = nil
	append(&host.free_buffers, handle)
}

gpu_draw_buffer :: proc(handle: u32, camera: [4]f32, commands: []Draw_Command) {
	if host.pass == nil {
		return
	}

	handle_in_range := handle != 0 && int(handle) < len(host.buffers)
	if !handle_in_range || host.buffers[handle] == nil {
		return
	}

	saved := host.pass_info
	host.pass_info.vertex = host.buffers[handle]
	host.pass_info.view[4] = camera[0]
	host.pass_info.view[5] = camera[1]
	host.pass_info.view[6] = camera[2]
	host.pass_info.view[7] = camera[3]
	pass_bind(host.pass_info)

	gpu_commands(commands)

	host.pass_info = saved
	if host.pass != nil {
		pass_bind(host.pass_info)
	}
}

gpu_commands :: proc(commands: []Draw_Command) {
	for &command in commands {
		switch {
		case command.layer > 0:
			gpu_layer_begin(int(command.layer) - 1, command.layer_rect)
		case command.layer < 0:
			gpu_layer_end()
		case:
			gpu_draw(i32(command.first), i32(command.count), &command.textures[0], i32(command.used))
		}
	}
}

@(private = "file")
pass_bind :: proc(info: Host_Pass) {
	buffer_binding := sdl.GPUBufferBinding{info.vertex, 0}
	sdl.BindGPUVertexBuffers(host.pass, 0, &buffer_binding, 1)
	host.view = info.view
	sdl.PushGPUVertexUniformData(host.command_buffer, 0, &host.view, size_of(host.view))
}

@(private = "file")
pass_open :: proc(info: Host_Pass, load_op: sdl.GPULoadOp) {
	color_target := sdl.GPUColorTargetInfo {
		texture  = info.texture,
		load_op  = load_op,
		store_op = .STORE,
	}

	host.pass_info = info
	host.pass = sdl.BeginGPURenderPass(host.command_buffer, &color_target, 1, nil)
	sdl.BindGPUGraphicsPipeline(host.pass, info.pipeline)
	bind_common(host.pass, info.view[0], info.view[1], {info.view[4], info.view[5], info.view[6], info.view[7]})
	pass_bind(info)
}

gpu_layer_texture :: proc(depth: int, w, h: i32) -> u32 {
	if host.device == nil || depth >= LAYER_DEPTH || w > LAYER_MAX || h > LAYER_MAX {
		return 0
	}

	handle := host.layers[depth]
	if handle != 0 && host.textures[handle].w >= u32(w) && host.textures[handle].h >= u32(h) {
		return handle
	}

	grow :: proc(size: i32, have: u32) -> i32 {
		return min(max((size + 255) / 256 * 256, i32(have)), LAYER_MAX)
	}

	have_w, have_h: u32
	if handle != 0 {
		have_w, have_h = host.textures[handle].w, host.textures[handle].h
	}

	texture_info := sdl.GPUTextureCreateInfo {
		type                 = .D2,
		format               = .R8G8B8A8_UNORM,
		usage                = {.SAMPLER, .COLOR_TARGET},
		width                = u32(grow(w, have_w)),
		height               = u32(grow(h, have_h)),
		layer_count_or_depth = 1,
		num_levels           = 1,
	}
	texture := sdl.CreateGPUTexture(host.device, texture_info)
	if texture == nil {
		return 0
	}

	if handle == 0 {
		handle = new_handle(Host_Texture{texture, texture_info.width, texture_info.height, TEX_RGBA8})
		host.layers[depth] = handle
	} else {
		append(&host.doomed, host.textures[handle].texture)
		host.textures[handle] = Host_Texture{texture, texture_info.width, texture_info.height, TEX_RGBA8}
	}

	return handle
}

gpu_layer_begin :: proc(depth: int, rect: [4]f32) {
	if host.pass == nil || depth >= LAYER_DEPTH || host.layers[depth] == 0 {
		return
	}

	layer := host.textures[host.layers[depth]]
	sdl.EndGPURenderPass(host.pass)
	append(&host.pass_stack, host.pass_info)

	info := host.pass_info
	info.texture = layer.texture
	info.pipeline = host.preview_pipeline
	info.view = {f32(layer.w), f32(layer.h), 0, 0, 1, -rect[0], -rect[1], 0}
	pass_open(info, .CLEAR)
}

gpu_layer_end :: proc() {
	if host.pass == nil || len(host.pass_stack) == 0 {
		return
	}

	sdl.EndGPURenderPass(host.pass)
	pass_open(pop(&host.pass_stack), .LOAD)
}

gpu_create_texture :: proc(w, h: i32, format: i32) -> u32 {
	texture_format := sdl.GPUTextureFormat.R8_UNORM
	if format == TEX_RGBA8 {
		texture_format = .R8G8B8A8_UNORM
	}

	texture_info := sdl.GPUTextureCreateInfo {
		type                 = .D2,
		format               = texture_format,
		usage                = {.SAMPLER, .COLOR_TARGET},
		width                = u32(w),
		height               = u32(h),
		layer_count_or_depth = 1,
		num_levels           = 1,
	}
	texture := sdl.CreateGPUTexture(host.device, texture_info)

	if texture == nil {
		return 0
	}

	host_texture := Host_Texture{texture, u32(w), u32(h), format}

	return new_handle(host_texture)
}

host_image_texture :: proc(decoded: Decoded) -> u32 {
	texture_info := sdl.GPUTextureCreateInfo {
		type                 = .D2,
		format               = .R8G8B8A8_UNORM,
		usage                = {.SAMPLER},
		width                = u32(decoded.w),
		height               = u32(decoded.h),
		layer_count_or_depth = 1,
		num_levels           = u32(decoded.levels),
	}
	texture := sdl.CreateGPUTexture(host.device, texture_info)

	if texture == nil {
		return 0
	}

	at := 0
	for level in 0 ..< u32(decoded.levels) {
		level_w := max(u32(decoded.w) >> level, 1)
		level_h := max(u32(decoded.h) >> level, 1)
		level_bytes := int(level_w * level_h * 4)
		stage_texture(texture, 0, 0, level_w, level_h, decoded.pixels[at:][:level_bytes], level)
		at += level_bytes
	}

	host_texture := Host_Texture{texture, u32(decoded.w), u32(decoded.h), TEX_RGBA8}

	return new_handle(host_texture)
}

gpu_texture_upload :: proc(texture: u32, x, y, w, h: i32, format: i32, data: rawptr, size: int) {
	handle_in_range := texture != 0 && int(texture) < len(host.textures)
	if !handle_in_range || host.textures[texture].texture == nil {
		return
	}

	bytes_per_pixel := 1
	if format == TEX_RGBA8 {
		bytes_per_pixel = 4
	}

	byte_count := int(w) * int(h) * bytes_per_pixel
	bytes := ([^]u8)(data)[:byte_count]
	stage_texture(host.textures[texture].texture, u32(x), u32(y), u32(w), u32(h), bytes)
}

gpu_delete_texture :: proc(texture: u32) {
	handle_in_range := texture != 0 && int(texture) < len(host.textures)
	if !handle_in_range || host.textures[texture].texture == nil {
		return
	}

	append(&host.doomed, host.textures[texture].texture)
	host.textures[texture] = {}
	host.texture_gens[texture] += 1
	append(&host.free_handles, texture)
	resources_changed()
}

@(private)
texture_of :: proc(handle: u32) -> ^sdl.GPUTexture {
	handle_in_range := handle != 0 && int(handle) < len(host.textures)
	if !handle_in_range || host.textures[handle].texture == nil {
		return host.empty
	}

	return host.textures[handle].texture
}

gpu_begin_frame :: proc(w, h: i32, r, g, b, a: f32) {
	ensure_cmd()
	host.frame_w = u32(max(w, 1))
	host.frame_h = u32(max(h, 1))
	host.clear = {r, g, b, a}
	host.cleared = false

	size_changed := host.target_w != host.frame_w || host.target_h != host.frame_h
	if host.target == nil || size_changed {
		if host.target != nil {
			append(&host.doomed, host.target)
		}

		host.target_w = host.frame_w
		host.target_h = host.frame_h

		target_info := sdl.GPUTextureCreateInfo {
			type                 = .D2,
			format               = host.format,
			usage                = {.COLOR_TARGET, .SAMPLER},
			width                = host.target_w,
			height               = host.target_h,
			layer_count_or_depth = 1,
			num_levels           = 1,
		}
		host.target = sdl.CreateGPUTexture(host.device, target_info)
	}
}

@(private = "file")
bind_common :: proc(pass: ^sdl.GPURenderPass, w, h: f32, camera := [4]f32{1, 0, 0, 0}) {
	command_buffer := host.command_buffer
	host.view = [8]f32{w, h, 0, 0, camera[0], camera[1], camera[2], camera[3]}
	sdl.PushGPUVertexUniformData(command_buffer, 0, &host.view, size_of(host.view))

	sizes := [4]u32{}
	sdl.PushGPUFragmentUniformData(command_buffer, 0, &sizes, size_of(sizes))
	sdl.SetGPUViewport(pass, {0, 0, w, h, 0, 1})

	curve_storage := host.empty_storage
	if host.storage[STORE_CURVES] != nil {
		curve_storage = host.storage[STORE_CURVES]
	}

	band_storage := host.empty_storage
	if host.storage[STORE_BANDS] != nil {
		band_storage = host.storage[STORE_BANDS]
	}

	storage := [2]^sdl.GPUBuffer{curve_storage, band_storage}
	sdl.BindGPUFragmentStorageBuffers(pass, 0, &storage[0], 2)
}

gpu_pass_begin :: proc(w, h: f32, ramp: u32, instances: rawptr, size: int, camera := [4]f32{1, 0, 0, 0}) {
	if host.pipeline == nil || host.target == nil {
		return
	}

	vertex_buffer := host.scene
	if instances != nil {
		grow_buffer(&host.instances, &host.instances_cap, size, {.VERTEX})
		instance_bytes := ([^]u8)(instances)[:size]
		stage_buffer(host.instances, 0, instance_bytes, true)
		vertex_buffer = host.instances
	}

	flush_uploads()
	if vertex_buffer == nil {
		return
	}

	prof.zone("pass begin")

	load_op := sdl.GPULoadOp.CLEAR
	if host.cleared {
		load_op = .LOAD
	}

	color_target := sdl.GPUColorTargetInfo {
		texture     = host.target,
		load_op     = load_op,
		store_op    = .STORE,
		clear_color = host.clear,
	}

	host.cleared = true
	host.pass = sdl.BeginGPURenderPass(host.command_buffer, &color_target, 1, nil)
	sdl.BindGPUGraphicsPipeline(host.pass, host.pipeline)

	buffer_binding := sdl.GPUBufferBinding{vertex_buffer, 0}
	sdl.BindGPUVertexBuffers(host.pass, 0, &buffer_binding, 1)

	viewport_w := min(w, f32(host.target_w))
	viewport_h := min(h, f32(host.target_h))
	bind_common(host.pass, viewport_w, viewport_h, camera)
	host.pass_info = {host.target, host.pipeline, vertex_buffer, host.view}
	resize(&host.pass_stack, 0)
	host.ramp = ramp
}

gpu_preview_upload :: proc(instances: rawptr, size: int) {
	grow_buffer(&host.preview_instances, &host.preview_cap, size, {.VERTEX})
	instance_bytes := ([^]u8)(instances)[:size]
	stage_buffer(host.preview_instances, 0, instance_bytes, true)
	flush_uploads()
}

gpu_preview_begin :: proc(texture: u32, clear: bool) {
	handle_in_range := texture != 0 && int(texture) < len(host.textures)
	if !handle_in_range || host.textures[texture].texture == nil {
		return
	}

	page_texture := host.textures[texture]
	load_op := sdl.GPULoadOp.LOAD
	if clear {
		load_op = .CLEAR
	}

	color_target := sdl.GPUColorTargetInfo {
		texture  = page_texture.texture,
		load_op  = load_op,
		store_op = .STORE,
	}

	command_buffer := ensure_cmd()
	host.pass = sdl.BeginGPURenderPass(command_buffer, &color_target, 1, nil)
	sdl.BindGPUGraphicsPipeline(host.pass, host.preview_pipeline)

	buffer_binding := sdl.GPUBufferBinding{host.preview_instances, 0}
	sdl.BindGPUVertexBuffers(host.pass, 0, &buffer_binding, 1)
	bind_common(host.pass, f32(page_texture.w), f32(page_texture.h))
	host.pass_info = {page_texture.texture, host.preview_pipeline, host.preview_instances, host.view}
	resize(&host.pass_stack, 0)
	host.ramp = state.ramps.texture
}

gpu_preview_fill :: proc(first, count: i32) {
	if host.pass == nil {
		return
	}

	sdl.BindGPUGraphicsPipeline(host.pass, host.atlas_pipeline)
	gpu_draw(first, count, nil, 0)
	sdl.BindGPUGraphicsPipeline(host.pass, host.preview_pipeline)
}

gpu_scene_upload :: proc(instances: rawptr, size: int) {
	if size == 0 {
		grow_buffer(&host.scene, &host.scene_cap, size_of(Instance), {.VERTEX})
		return
	}

	grow_buffer(&host.scene, &host.scene_cap, size, {.VERTEX})
	instance_bytes := ([^]u8)(instances)[:size]
	stage_buffer(host.scene, 0, instance_bytes, true)
}

gpu_draw :: proc(first, count: i32, textures: [^]u32, texture_count: i32) {
	if host.pass == nil {
		return
	}

	bindings: [TEX_SLOTS + 1]sdl.GPUTextureSamplerBinding
	bindings[0] = {texture_of(host.ramp), host.sampler}

	for i in 0 ..< TEX_SLOTS {
		slot_texture := host.empty
		if i < int(texture_count) {
			slot_texture = texture_of(textures[i])
		}

		bindings[i + 1] = {slot_texture, host.sampler}
	}

	sdl.BindGPUFragmentSamplers(host.pass, 0, &bindings[0], len(bindings))
	sdl.DrawGPUPrimitives(host.pass, 4, u32(count), 0, u32(first))
}

gpu_pass_end :: proc() {
	prof.zone("pass end")
	if host.pass != nil {
		sdl.EndGPURenderPass(host.pass)
		host.pass = nil
	}
}

gpu_texture_pass :: proc(texture: u32, instances: rawptr, size: int, count: i32) {
	handle_in_range := texture != 0 && int(texture) < len(host.textures)
	if !handle_in_range || host.textures[texture].texture == nil || host.atlas_pipeline == nil {
		return
	}

	target_texture := host.textures[texture]
	grow_buffer(&host.atlas_instances, &host.atlas_cap, size, {.VERTEX})
	instance_bytes := ([^]u8)(instances)[:size]
	stage_buffer(host.atlas_instances, 0, instance_bytes, true)
	flush_uploads()

	color_target := sdl.GPUColorTargetInfo {
		texture  = target_texture.texture,
		load_op  = .LOAD,
		store_op = .STORE,
	}

	pass := sdl.BeginGPURenderPass(host.command_buffer, &color_target, 1, nil)
	sdl.BindGPUGraphicsPipeline(pass, host.atlas_pipeline)

	buffer_binding := sdl.GPUBufferBinding{host.atlas_instances, 0}
	sdl.BindGPUVertexBuffers(pass, 0, &buffer_binding, 1)
	bind_common(pass, f32(target_texture.w), f32(target_texture.h))

	bindings: [TEX_SLOTS + 1]sdl.GPUTextureSamplerBinding
	for &binding in bindings {
		binding = {host.empty, host.sampler}
	}

	sdl.BindGPUFragmentSamplers(pass, 0, &bindings[0], len(bindings))
	sdl.DrawGPUPrimitives(pass, 4, u32(count), 0, 0)
	sdl.EndGPURenderPass(pass)
}

gpu_storage_upload :: proc(which: i32, offset: int, data: rawptr, size: int, capacity: int) {
	if which < 0 || which > 1 {
		return
	}

	buffer := &host.storage[which]
	if buffer^ == nil || host.storage_cap[which] < capacity {
		if buffer^ != nil {
			append(&host.doomed_buffers, buffer^)
		}

		aligned_size := u32((capacity + 3) / 4 * 4)
		buffer^ = sdl.CreateGPUBuffer(host.device, {usage = {.GRAPHICS_STORAGE_READ}, size = aligned_size})
		host.storage_cap[which] = capacity
	}

	bytes := ([^]u8)(data)[:size]
	stage_buffer(buffer^, u32(offset), bytes, false)
}

gpu_end_frame :: proc() {
	prof.zone("gpu end frame")
	command_buffer := ensure_cmd()
	flush_uploads()

	if !host.cleared && host.target != nil {
		color_target := sdl.GPUColorTargetInfo {
			texture     = host.target,
			load_op     = .CLEAR,
			store_op    = .STORE,
			clear_color = host.clear,
		}
		clear_pass := sdl.BeginGPURenderPass(command_buffer, &color_target, 1, nil)
		sdl.EndGPURenderPass(clear_pass)
		host.cleared = true
	}

	download: ^sdl.GPUTransferBuffer
	w := host.frame_w
	h := host.frame_h

	if host.capture && host.target != nil {
		download = sdl.CreateGPUTransferBuffer(host.device, {usage = .DOWNLOAD, size = w * h * 4})
		copy_pass := sdl.BeginGPUCopyPass(command_buffer)
		source := sdl.GPUTextureRegion {
			texture = host.target,
			w       = w,
			h       = h,
			d       = 1,
		}
		destination := sdl.GPUTextureTransferInfo {
			transfer_buffer = download,
			pixels_per_row  = w,
			rows_per_layer  = h,
		}
		sdl.DownloadFromGPUTexture(copy_pass, source, destination)
		sdl.EndGPUCopyPass(copy_pass)
	}

	if host.present && !host.hidden && host.target != nil {
		swapchain: ^sdl.GPUTexture
		swapchain_w, swapchain_h: u32
		wait_start := real_ms()
		acquired: bool
		{
			prof.zone("swapchain wait")
			acquired = sdl.WaitAndAcquireGPUSwapchainTexture(
				command_buffer,
				host.window,
				&swapchain,
				&swapchain_w,
				&swapchain_h,
			)
		}

		state.stats.wait_us += u32((real_ms() - wait_start) * 1000)
		probe.wait_us += u64((real_ms() - wait_start) * 1000)
		sched_waited(real_ms() - wait_start)

		if acquired && swapchain != nil {
			prof.zone("blit")
			host.swap_w = swapchain_w
			host.swap_h = swapchain_h
			blit_w := min(swapchain_w, w)
			blit_h := min(swapchain_h, h)
			blit := sdl.GPUBlitInfo {
				source = {texture = host.target, w = blit_w, h = blit_h},
				destination = {texture = swapchain, w = blit_w, h = blit_h},
				load_op = .CLEAR,
				clear_color = host.clear,
			}
			sdl.BlitGPUTexture(command_buffer, blit)
		}
	}

	{
		prof.zone("video blit")
		video_blit(command_buffer)
	}

	host.command_buffer = nil
	if download != nil {
		fence := sdl.SubmitGPUCommandBufferAndAcquireFence(command_buffer)
		_ = sdl.WaitForGPUFences(host.device, true, &fence, 1)
		sdl.ReleaseGPUFence(host.device, fence)

		mapped := ([^]u8)(sdl.MapGPUTransferBuffer(host.device, download, false))
		pixel_bytes := w * h * 4
		pixels_allocator := arena.reset(&host.pixels_arena)
		host.pixels = make([]u8, pixel_bytes, pixels_allocator)
		copy(host.pixels, mapped[:pixel_bytes])
		sdl.UnmapGPUTransferBuffer(host.device, download)
		sdl.ReleaseGPUTransferBuffer(host.device, download)

		host.pixels_w = w
		host.pixels_h = h
		// The target is BGRA and premultiplied; captures are straight RGBA.
		bgra := host.format == .B8G8R8A8_UNORM

		for i := 0; i < len(host.pixels); i += 4 {
			pixel := host.pixels[i:][:4]
			if bgra {
				pixel[0], pixel[2] = pixel[2], pixel[0]
			}

			alpha := u32(pixel[3])
			if alpha > 0 && alpha < 255 {
				pixel[0] = u8(min(u32(pixel[0]) * 255 / alpha, 255))
				pixel[1] = u8(min(u32(pixel[1]) * 255 / alpha, 255))
				pixel[2] = u8(min(u32(pixel[2]) * 255 / alpha, 255))
			}
		}

		host.capture = false
	} else if host.hidden || !host.present {
		// With no swapchain to wait on, a frame waits for the one before.
		host.fence = sdl.SubmitGPUCommandBufferAndAcquireFence(command_buffer)
	} else {
		prof.zone("submit")
		submit_start := real_ms()
		_ = sdl.SubmitGPUCommandBuffer(command_buffer)
		sched_waited(real_ms() - submit_start)
	}

	prof.zone("release")
	for doomed_texture in host.doomed {
		sdl.ReleaseGPUTexture(host.device, doomed_texture)
	}
	clear(&host.doomed)

	for doomed_buffer in host.doomed_buffers {
		sdl.ReleaseGPUBuffer(host.device, doomed_buffer)
	}
	clear(&host.doomed_buffers)
}

// Font and image requests are answered between frames, as the browser answered them later.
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

host_image_load :: proc(image: i32, ticket: u32, url: string, max_px: i32) {
	request := Image_Request {
		image  = image,
		ticket = ticket,
		url    = strings.clone(url, requests_alloc()),
		max_px = max_px,
	}
	append(&host.image_requests, request)
}

host_font_id :: proc(key: string) -> i32 {
	if known_id, ok := host.file_keys[key]; ok {
		return known_id
	}

	if host.font_bytes == nil {
		return -1
	}

	bytes := host.font_bytes(key)
	if len(bytes) == 0 {
		return -1
	}

	file_id := i32(len(host.files))
	append(&host.files, bytes)
	owned_key := strings.clone(key, runtime.heap_allocator())
	host.file_keys[owned_key] = file_id

	return file_id
}

requests_alloc :: proc() -> mem.Allocator {
	return virtual.arena_allocator(&host.requests_mem[host.requests_at])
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
			if host.font_resolve != nil {
				host.font_resolve(request, &words)
			}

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

	for i := 0; i < len(host.image_requests); i += 1 {
		request := host.image_requests[i]
		arrived = true
		url := strings.clone(request.url, runtime.heap_allocator())
		decode_submit(request.image, request.ticket, url, request.max_px)
	}

	for sched_room(UNIT_IMAGE, decode_next_weight()) {
		decoded := decode_take_one() or_break

		arrived = true
		sched_unit_begin(UNIT_IMAGE)

		texture: u32
		if decoded.pixels != nil {
			texture = host_image_texture(decoded)
			delete(decoded.pixels, runtime.heap_allocator())
		}

		on_image_loaded(int(decoded.image), decoded.ticket, texture, decoded.w, decoded.h, decoded.natural)
		sched_unit_end(decoded_weight(decoded))
	}

	clear(&host.image_requests)
	if arrived {
		layout_dirty_frames()
	}

	return arrived
}
