#+build !darwin
#+build !js
#+private
package dui

import "core:fmt"
import "core:mem"
import sdl "libs/sdl3"

Shader_Code :: struct {
	format:           sdl.GPUShaderFormat,
	vertex, fragment: string,
	entry:            [2]cstring,
}

// The device is created for any of these formats and draws with the one it takes.
when ODIN_OS == .Windows {
	// Direct3D 12, from gpu.wgsl (scripts/dxil.nu), which SDL picks first; and when built, Vulkan,
	// for when SDL's GPU driver hint asks for it, as the tests do without a GPU
	// (tests/windows/lavapipe.nu).
	DXIL :: Shader_Code {
		{.DXIL},
		#load("gpu.vert.dxil", string),
		#load("gpu.frag.dxil", string),
		{"vs", "fs"},
	}
	when #exists("gpu.vert.spv") && #exists("gpu.frag.spv") {
		SHADERS :: [?]Shader_Code {
			DXIL,
			{
				{.SPIRV},
				#load("gpu.vert.spv", string),
				#load("gpu.frag.spv", string),
				{"main", "main"},
			},
		}
	} else {
		SHADERS :: [?]Shader_Code{DXIL}
	}
} else {
	// Vulkan, from gpu.wgsl (scripts/spirv.nu).
	SHADERS :: [?]Shader_Code {
		{{.SPIRV}, #load("gpu.vert.spv", string), #load("gpu.frag.spv", string), {"main", "main"}},
	}
}

shader_formats :: proc() -> (formats: sdl.GPUShaderFormat) {
	for code in SHADERS do formats += code.format
	return
}

shader_code :: proc(device: ^sdl.GPUDevice) -> (Shader_Code, bool) {
	supported := sdl.GetGPUShaderFormats(device)
	for code in SHADERS {
		if code.format <= supported do return code, true
	}
	return {}, false
}

Gpu_Fence :: ^sdl.GPUFence
Readback_Buffer :: ^sdl.GPUTransferBuffer

Gpu_Backend :: struct {
	device:           ^sdl.GPUDevice,
	format:           sdl.GPUTextureFormat,
	pipeline:         ^sdl.GPUGraphicsPipeline,
	// The same shader without blending: what it draws replaces what it covers.
	pipeline_replace: ^sdl.GPUGraphicsPipeline,
	attribs:          [dynamic]sdl.GPUVertexAttribute,
	sampler:          ^sdl.GPUSampler,
	buffers:          [dynamic]^sdl.GPUBuffer,
	free_buffers:     [dynamic]u32,
	doomed:           [dynamic]^sdl.GPUTexture,
	doomed_buffers:   [dynamic]^sdl.GPUBuffer,
	empty:            ^sdl.GPUTexture,
	empty_storage:    ^sdl.GPUBuffer,
	instances:        ^sdl.GPUBuffer,
	instances_cap:    int,
	instances_used:   int,
	instances_frame:  u64,
	uploads:          [dynamic]Upload,
	// Each flush of a frame writes after the last one in the same transfer buffer and cycles it
	// only on a new frame: SDL keeps every copy a cycle makes for good.
	transfer:         ^sdl.GPUTransferBuffer,
	transfer_cap:     int,
	transfer_used:    int,
	transfer_frame:   u64,
	direct:           ^sdl.GPUTransferBuffer,
	direct_cap:       int,
	direct_map:       [^]u8,
	direct_used:      int,
	direct_frame:     u64,
	direct_pending:   bool, // staged in direct and not yet flushed
	command_buffer:   ^sdl.GPUCommandBuffer,
	pass:             ^sdl.GPURenderPass,
	pass_info:        Pass_Info,
	pass_stack:       [dynamic]Pass_Info,
	fence:            ^sdl.GPUFence,
	readback_fence:   ^sdl.GPUFence,
	reset_swapchain:  bool,
	// An offscreen renderer's window (offscreen_show).
	shown:            ^sdl.Window,
}

Gpu_Texture :: struct {
	texture: ^sdl.GPUTexture,
	w, h:    u32,
	format:  i32,
}

Upload :: struct {
	texture:       ^sdl.GPUTexture,
	buffer:        ^sdl.GPUBuffer,
	x, y, w, h:    u32,
	at:            u32,
	size:          u32,
	buffer_offset: u32,
	cycle:         bool,
	direct:        bool,
	level:         u32,
}

DIRECT_MIN :: 16 << 20

Pass_Info :: struct {
	texture:  ^sdl.GPUTexture,
	pipeline: ^sdl.GPUGraphicsPipeline,
	vertex:   ^sdl.GPUBuffer,
	offset:   u32, // of this pass's instances in vertex
	view:     [8]f32,
	// What the pass's instances read: dui's gradient ramp and glyph curves, or the app's (Pass_Own).
	ramp:     u32,
	storage:  [2]^sdl.GPUBuffer,
	// Device px the pass draws in, x, y, w, h; w 0: all of it.
	scissor:  [4]f32,
}

gpu_device_init :: proc(
	renderer: ^Renderer,
	device: ^sdl.GPUDevice,
	window: ^sdl.Window,
	format: sdl.GPUTextureFormat,
) {
	renderer.device = device
	renderer.window = window
	renderer.format = format
	renderer.textures = make([dynamic]Gpu_Texture, 1, 64)
	renderer.texture_gens = make([dynamic]u32, 1, 64)
	// Made now, with the allocator the renderer was made with: freeing a texture or buffer later
	// may run under a short-lived one.
	renderer.free_handles = make([dynamic]u32, 0, 16)
	renderer.free_buffers = make([dynamic]u32, 0, 16)

	sampler_info := sdl.GPUSamplerCreateInfo {
		min_filter     = .LINEAR,
		mag_filter     = .LINEAR,
		mipmap_mode    = .LINEAR,
		max_lod        = 1000,
		address_mode_u = .CLAMP_TO_EDGE,
		address_mode_v = .CLAMP_TO_EDGE,
		address_mode_w = .CLAMP_TO_EDGE,
	}
	renderer.sampler = sdl.CreateGPUSampler(device, sampler_info)

	empty_info := sdl.GPUTextureCreateInfo {
		type                 = .D2,
		format               = .R8G8B8A8_UNORM,
		usage                = {.SAMPLER},
		width                = 1,
		height               = 1,
		layer_count_or_depth = 1,
		num_levels           = 1,
	}
	renderer.empty = sdl.CreateGPUTexture(device, empty_info)

	blank_pixel := [4]u8{}
	stage_texture(renderer, renderer.empty, 0, 0, 1, 1, blank_pixel[:])
	renderer.empty_storage = sdl.CreateGPUBuffer(
		device,
		{usage = {.GRAPHICS_STORAGE_READ}, size = 16},
	)
}

gpu_device_destroy :: proc(renderer: ^Renderer) {
	device := renderer.device
	if device == nil do return

	if renderer.command_buffer != nil {
		_ = sdl.SubmitGPUCommandBuffer(renderer.command_buffer)
		renderer.command_buffer = nil
	}
	_ = sdl.WaitForGPUIdle(device)
	if renderer.shown != nil do sdl.ReleaseWindowFromGPUDevice(device, renderer.shown)
	if renderer.fence != nil {
		sdl.ReleaseGPUFence(device, renderer.fence)
		renderer.fence = nil
	}

	release_doomed(renderer)
	for gpu_texture in renderer.textures {
		if gpu_texture.texture != nil {
			sdl.ReleaseGPUTexture(device, gpu_texture.texture)
		}
	}
	if renderer.empty != nil {
		sdl.ReleaseGPUTexture(device, renderer.empty)
	}
	if renderer.empty_storage != nil {
		sdl.ReleaseGPUBuffer(device, renderer.empty_storage)
	}
	for storage in renderer.storage {
		if storage.buffer != nil {
			sdl.ReleaseGPUBuffer(device, storage.buffer)
		}
	}

	for buffer in renderer.buffers {
		if buffer != nil do sdl.ReleaseGPUBuffer(device, buffer)
	}

	if renderer.instances != nil do sdl.ReleaseGPUBuffer(device, renderer.instances)
	if renderer.transfer != nil do sdl.ReleaseGPUTransferBuffer(device, renderer.transfer)
	if renderer.direct != nil {
		if renderer.direct_map != nil do sdl.UnmapGPUTransferBuffer(device, renderer.direct)
		sdl.ReleaseGPUTransferBuffer(device, renderer.direct)
	}
	if renderer.sampler != nil do sdl.ReleaseGPUSampler(device, renderer.sampler)
	if renderer.pipeline != nil do sdl.ReleaseGPUGraphicsPipeline(device, renderer.pipeline)
	if renderer.pipeline_replace != nil do sdl.ReleaseGPUGraphicsPipeline(device, renderer.pipeline_replace)

	delete(renderer.textures)
	delete(renderer.texture_gens)
	delete(renderer.free_handles)
	delete(renderer.buffers)
	delete(renderer.free_buffers)
	delete(renderer.pass_stack)
	delete(renderer.doomed)
	delete(renderer.doomed_buffers)
	delete(renderer.staging)
	delete(renderer.uploads)
	delete(renderer.attribs)
}

@(private)
release_doomed :: proc(renderer: ^Renderer) {
	for doomed_texture in renderer.doomed {
		sdl.ReleaseGPUTexture(renderer.device, doomed_texture)
	}
	clear(&renderer.doomed)

	for doomed_buffer in renderer.doomed_buffers {
		sdl.ReleaseGPUBuffer(renderer.device, doomed_buffer)
	}
	clear(&renderer.doomed_buffers)
}

@(private)
ensure_cmd :: proc(renderer: ^Renderer) -> ^sdl.GPUCommandBuffer {
	if renderer.command_buffer != nil {
		return renderer.command_buffer
	}

	if renderer.fence != nil {
		wait_start := real_ms()
		_ = sdl.WaitForGPUFences(renderer.device, true, &renderer.fence, 1)
		renderer.sched.waited += real_ms() - wait_start
		sdl.ReleaseGPUFence(renderer.device, renderer.fence)
		renderer.fence = nil
	}

	renderer.command_buffer = sdl.AcquireGPUCommandBuffer(renderer.device)
	if renderer.command_buffer == nil {
		renderer.lost = true
	}
	return renderer.command_buffer
}

@(private)
stage :: proc(renderer: ^Renderer, data: []u8) -> u32 {
	at := len(renderer.staging)
	padding := (4 - at % 4) % 4

	need := at + padding + len(data)
	if need > cap(renderer.staging) {
		reserve(&renderer.staging, max(need, cap(renderer.staging) * 2, 1 << 20))
	}

	non_zero_resize(&renderer.staging, need)
	copy(renderer.staging[at + padding:], data)

	return u32(at + padding)
}

@(private)
stage_texture :: proc(
	renderer: ^Renderer,
	texture: ^sdl.GPUTexture,
	x, y, w, h: u32,
	data: []u8,
	level: u32 = 0,
) {
	at := stage(renderer, data)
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
	append(&renderer.uploads, upload)
}

@(private)
stage_buffer :: proc(
	renderer: ^Renderer,
	buffer: ^sdl.GPUBuffer,
	offset: u32,
	data: []u8,
	cycle: bool,
) {
	at := stage(renderer, data)
	upload := Upload {
		buffer        = buffer,
		at            = at,
		size          = u32(len(data)),
		buffer_offset = offset,
		cycle         = cycle,
	}
	append(&renderer.uploads, upload)
}

@(private)
flush_uploads :: proc(renderer: ^Renderer) {
	if len(renderer.uploads) == 0 do return

	command_buffer := ensure_cmd(renderer)
	need := len(renderer.staging)
	direct_end(renderer)
	if command_buffer == nil {
		renderer.direct_pending = false
		clear(&renderer.uploads)
		clear(&renderer.staging)
		return
	}

	if need > 0 && need > renderer.transfer_cap {
		if renderer.transfer != nil {
			sdl.ReleaseGPUTransferBuffer(renderer.device, renderer.transfer)
		}

		renderer.transfer_cap = max(need, renderer.transfer_cap * 2, 4 << 20)
		transfer_info := sdl.GPUTransferBufferCreateInfo {
			usage = .UPLOAD,
			size  = u32(renderer.transfer_cap),
		}
		renderer.transfer = sdl.CreateGPUTransferBuffer(renderer.device, transfer_info)
		renderer.transfer_used = 0
	}

	base := (renderer.transfer_used + 3) &~ 3
	if renderer.transfer_frame != renderer.frame || base + need > renderer.transfer_cap {
		base = 0
	}

	if need > 0 {
		sched_unit_begin(&renderer.sched, UNIT_STAGE)

		mapped := ([^]u8)(sdl.MapGPUTransferBuffer(renderer.device, renderer.transfer, base == 0))
		mem.copy(mapped[base:], raw_data(renderer.staging), need)
		sdl.UnmapGPUTransferBuffer(renderer.device, renderer.transfer)

		sched_unit_end(&renderer.sched, need >> 16)
		renderer.transfer_used = base + need
		invariant(renderer.transfer_used <= renderer.transfer_cap, "dui: staged uploads overflow the transfer buffer")
		renderer.transfer_frame = renderer.frame
	}

	copy_pass := sdl.BeginGPUCopyPass(command_buffer)

	for upload in renderer.uploads {
		if upload.texture != nil {
			source := sdl.GPUTextureTransferInfo {
				transfer_buffer = renderer.transfer,
				offset          = upload.at + u32(base),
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
			source := sdl.GPUTransferBufferLocation{renderer.transfer, upload.at + u32(base)}
			if upload.direct do source = {renderer.direct, upload.at}
			destination := sdl.GPUBufferRegion{upload.buffer, upload.buffer_offset, upload.size}
			sdl.UploadToGPUBuffer(copy_pass, source, destination, upload.cycle)
		}
	}

	sdl.EndGPUCopyPass(copy_pass)

	renderer.direct_pending = false
	clear(&renderer.uploads)
	clear(&renderer.staging)
}

@(private)
grow_buffer :: proc(
	renderer: ^Renderer,
	buffer: ^^sdl.GPUBuffer,
	capacity: ^int,
	size: int,
	usage: sdl.GPUBufferUsageFlags,
) {
	if buffer^ != nil && capacity^ >= size do return

	if buffer^ != nil {
		append(&renderer.doomed_buffers, buffer^)
	}

	capacity^ = max(size, capacity^ * 3 / 2, 1 << 16)
	buffer^ = sdl.CreateGPUBuffer(renderer.device, {usage = usage, size = u32(capacity^)})
}

gpu_attrib :: proc(renderer: ^Renderer, location: u32, format: Attrib_Format, offset: uintptr) {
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
	append(&renderer.attribs, attribute)
}

gpu_create_pipeline :: proc(renderer: ^Renderer, stride: i32, slots: i32) -> bool {
	shader :: proc(
		device: ^sdl.GPUDevice,
		code: string,
		entry: cstring,
		format: sdl.GPUShaderFormat,
		stage: sdl.GPUShaderStage,
		samplers, uniforms, storage: u32,
	) -> ^sdl.GPUShader {
		shader_info := sdl.GPUShaderCreateInfo {
			code_size           = len(code),
			code                = raw_data(code),
			entrypoint          = entry,
			format              = format,
			stage               = stage,
			num_samplers        = samplers,
			num_uniform_buffers = uniforms,
			num_storage_buffers = storage,
		}

		return sdl.CreateGPUShader(device, shader_info)
	}

	code, found := shader_code(renderer.device)
	if !found {
		fmt.eprintln("shader: the GPU device takes none of", shader_formats())
		return false
	}
	vertex_shader := shader(
		renderer.device,
		code.vertex,
		code.entry[0],
		code.format,
		.VERTEX,
		0,
		1,
		0,
	)
	fragment_shader := shader(
		renderer.device,
		code.fragment,
		code.entry[1],
		code.format,
		.FRAGMENT,
		u32(slots) + 1,
		1,
		2,
	)

	if vertex_shader == nil || fragment_shader == nil {
		fmt.eprintln("shader:", sdl.GetError())
		return false
	}

	defer sdl.ReleaseGPUShader(renderer.device, vertex_shader)
	defer sdl.ReleaseGPUShader(renderer.device, fragment_shader)

	vertex_buffer := sdl.GPUVertexBufferDescription {
		slot       = 0,
		pitch      = u32(stride),
		input_rate = .INSTANCE,
	}

	blend := sdl.GPUColorTargetDescription {
		format = renderer.format,
		blend_state = {
			src_color_blendfactor = .ONE,
			dst_color_blendfactor = .ONE_MINUS_SRC_ALPHA,
			color_blend_op = .ADD,
			src_alpha_blendfactor = .ONE,
			dst_alpha_blendfactor = .ONE_MINUS_SRC_ALPHA,
			alpha_blend_op = .ADD,
			enable_blend = true,
		},
	}
	replace := sdl.GPUColorTargetDescription {
		format = renderer.format,
	}

	vertex_input := sdl.GPUVertexInputState {
		vertex_buffer_descriptions = &vertex_buffer,
		num_vertex_buffers         = 1,
		vertex_attributes          = raw_data(renderer.attribs),
		num_vertex_attributes      = u32(len(renderer.attribs)),
	}
	pipeline_info := sdl.GPUGraphicsPipelineCreateInfo {
		vertex_shader = vertex_shader,
		fragment_shader = fragment_shader,
		vertex_input_state = vertex_input,
		primitive_type = .TRIANGLESTRIP,
		target_info = {color_target_descriptions = &blend, num_color_targets = 1},
	}

	renderer.pipeline = sdl.CreateGPUGraphicsPipeline(renderer.device, pipeline_info)
	pipeline_info.target_info.color_target_descriptions = &replace
	renderer.pipeline_replace = sdl.CreateGPUGraphicsPipeline(renderer.device, pipeline_info)
	clear(&renderer.attribs)

	if renderer.pipeline == nil || renderer.pipeline_replace == nil {
		fmt.eprintln("pipeline:", sdl.GetError())
		return false
	}

	return true
}

// Uploads instances into a buffer the app keeps across frames; handle 0 makes one.
gpu_buffer_upload :: proc(
	renderer: ^Renderer,
	handle: ^u32,
	capacity: ^int,
	data: rawptr,
	size: int,
) {
	if size <= 0 do return

	if handle^ == 0 {
		if len(renderer.free_buffers) > 0 {
			handle^ = pop(&renderer.free_buffers)
		} else {
			if len(renderer.buffers) == 0 do append(&renderer.buffers, nil)
			append(&renderer.buffers, nil)
			handle^ = u32(len(renderer.buffers) - 1)
		}
		capacity^ = 0
	}

	buffer := &renderer.buffers[handle^]
	if buffer^ == nil || capacity^ < size {
		if buffer^ != nil do append(&renderer.doomed_buffers, buffer^)

		capacity^ = max(size, capacity^ * 5 / 4, 16 << 10)
		buffer^ = sdl.CreateGPUBuffer(renderer.device, {usage = {.VERTEX}, size = u32(capacity^)})
	}

	if !direct_stage(renderer, buffer^, data, size) {
		stage_buffer(renderer, buffer^, 0, ([^]u8)(data)[:size], true)
	}
}

gpu_buffer_free :: proc(renderer: ^Renderer, handle: u32) {
	if handle == 0 || int(handle) >= len(renderer.buffers) do return

	if renderer.buffers[handle] != nil do append(&renderer.doomed_buffers, renderer.buffers[handle])
	renderer.buffers[handle] = nil
	append(&renderer.free_buffers, handle)
}

// Big uploads skip the staging copy: they go straight into a mapped transfer buffer.
@(private = "file")
direct_stage :: proc(
	renderer: ^Renderer,
	buffer: ^sdl.GPUBuffer,
	data: rawptr,
	size: int,
) -> bool {
	if renderer.direct_map == nil {
		if renderer.direct_pending do return false

		fits := (renderer.direct_used + 3) &~ 3 + size <= renderer.direct_cap
		if renderer.direct_frame != renderer.frame || !fits do renderer.direct_used = 0

		if renderer.direct == nil || renderer.direct_cap < size {
			if renderer.direct != nil do sdl.ReleaseGPUTransferBuffer(renderer.device, renderer.direct)

			renderer.direct_cap = max(size, renderer.direct_cap, DIRECT_MIN)
			transfer_info := sdl.GPUTransferBufferCreateInfo {
				usage = .UPLOAD,
				size  = u32(renderer.direct_cap),
			}
			renderer.direct = sdl.CreateGPUTransferBuffer(renderer.device, transfer_info)
			renderer.direct_used = 0
		}

		cycle := renderer.direct_used == 0
		renderer.direct_map = ([^]u8)(
			sdl.MapGPUTransferBuffer(renderer.device, renderer.direct, cycle),
		)
		renderer.direct_frame = renderer.frame
		if renderer.direct_map == nil do return false
	}

	at := (renderer.direct_used + 3) &~ 3
	if at + size > renderer.direct_cap do return false

	mem.copy(renderer.direct_map[at:], data, size)
	renderer.direct_used = at + size
	invariant(renderer.direct_used <= renderer.direct_cap, "dui: direct uploads overflow their buffer")
	upload := Upload {
		buffer = buffer,
		at     = u32(at),
		size   = u32(size),
		cycle  = true,
		direct = true,
	}
	append(&renderer.uploads, upload)
	renderer.direct_pending = true
	return true
}

@(private = "file")
direct_end :: proc(renderer: ^Renderer) {
	if renderer.direct_map == nil do return

	sdl.UnmapGPUTransferBuffer(renderer.device, renderer.direct)
	renderer.direct_map = nil
}

gpu_create_texture :: proc(renderer: ^Renderer, w, h: i32, format: i32) -> u32 {
	texture_format := sdl.GPUTextureFormat.R8_UNORM
	if format == TEX_RGBA8 do texture_format = .R8G8B8A8_UNORM

	texture_info := sdl.GPUTextureCreateInfo {
		type                 = .D2,
		format               = texture_format,
		usage                = {.SAMPLER, .COLOR_TARGET},
		width                = u32(w),
		height               = u32(h),
		layer_count_or_depth = 1,
		num_levels           = 1,
	}
	texture := sdl.CreateGPUTexture(renderer.device, texture_info)
	if texture == nil || renderer.oom do return 0

	return new_handle(renderer, {texture, u32(w), u32(h), format})
}

gpu_texture_is_shared :: proc(renderer: ^Renderer, handle: u32) -> bool {
	return false
}

gpu_create_target :: proc(renderer: ^Renderer, w, h: u32) -> u32 {
	target_info := sdl.GPUTextureCreateInfo {
		type                 = .D2,
		format               = renderer.format,
		usage                = {.COLOR_TARGET, .SAMPLER},
		width                = w,
		height               = h,
		layer_count_or_depth = 1,
		num_levels           = 1,
	}
	texture := sdl.CreateGPUTexture(renderer.device, target_info)
	if texture == nil || renderer.oom do return 0

	return new_handle(renderer, {texture, w, h, TEX_TARGET})
}

gpu_texture_upload :: proc(
	renderer: ^Renderer,
	texture: u32,
	x, y, w, h: i32,
	format: i32,
	data: rawptr,
) {
	handle_in_range := texture != 0 && int(texture) < len(renderer.textures)
	if !handle_in_range || renderer.textures[texture].texture == nil do return

	bytes_per_pixel := 1
	if format == TEX_RGBA8 do bytes_per_pixel = 4

	byte_count := int(w) * int(h) * bytes_per_pixel
	bytes := ([^]u8)(data)[:byte_count]
	stage_texture(
		renderer,
		renderer.textures[texture].texture,
		u32(x),
		u32(y),
		u32(w),
		u32(h),
		bytes,
	)
}

gpu_delete_texture :: proc(renderer: ^Renderer, texture: u32) {
	handle_in_range := texture != 0 && int(texture) < len(renderer.textures)
	if !handle_in_range || renderer.textures[texture].texture == nil do return

	append(&renderer.doomed, renderer.textures[texture].texture)
	renderer.textures[texture] = {}
	renderer.texture_gens[texture] += 1
	append(&renderer.free_handles, texture)
}

@(private)
texture_of :: proc(renderer: ^Renderer, handle: u32) -> ^sdl.GPUTexture {
	handle_in_range := handle != 0 && int(handle) < len(renderer.textures)
	if !handle_in_range || renderer.textures[handle].texture == nil {
		return renderer.empty
	}

	return renderer.textures[handle].texture
}

gpu_begin_frame :: proc(renderer: ^Renderer, w, h: i32, clear_color: sdl.FColor, direct := false) {
	_ = direct
	ensure_cmd(renderer)
	renderer.frame_w = u32(max(w, 1))
	renderer.frame_h = u32(max(h, 1))
	renderer.main = {
		texture = renderer.main.texture,
		clear   = clear_color,
	}

	main := renderer.textures[renderer.main.texture]
	size_changed := main.w != renderer.frame_w || main.h != renderer.frame_h
	if renderer.main.texture == 0 || size_changed {
		renderer.prev_valid = false
		renderer.screen_valid = false
		gpu_delete_texture(renderer, renderer.main.texture)
		renderer.main.texture = gpu_create_target(renderer, renderer.frame_w, renderer.frame_h)
	}
}

@(private)
bind_common :: proc(
	renderer: ^Renderer,
	pass: ^sdl.GPURenderPass,
	w, h: f32,
	camera: [4]f32,
	storage: [2]^sdl.GPUBuffer,
) {
	command_buffer := renderer.command_buffer
	renderer.view = [8]f32{w, h, 0, 0, camera[0], camera[1], camera[2], camera[3]}
	sdl.PushGPUVertexUniformData(command_buffer, 0, &renderer.view, size_of(renderer.view))

	sizes := [4]u32{}
	sdl.PushGPUFragmentUniformData(command_buffer, 0, &sizes, size_of(sizes))
	sdl.SetGPUViewport(pass, {0, 0, w, h, 0, 1})

	bound := [2]^sdl.GPUBuffer{renderer.empty_storage, renderer.empty_storage}
	for buffer, which in storage {
		if buffer != nil do bound[which] = buffer
	}
	sdl.BindGPUFragmentStorageBuffers(pass, 0, &bound[0], 2)
}

@(private)
pass_bind :: proc(renderer: ^Renderer, info: Pass_Info) {
	if info.vertex != nil {
		buffer_binding := sdl.GPUBufferBinding{info.vertex, info.offset}
		sdl.BindGPUVertexBuffers(renderer.pass, 0, &buffer_binding, 1)
	}
	renderer.view = info.view
	sdl.PushGPUVertexUniformData(
		renderer.command_buffer,
		0,
		&renderer.view,
		size_of(renderer.view),
	)
}

@(private)
pass_open :: proc(
	renderer: ^Renderer,
	info: Pass_Info,
	load_op: sdl.GPULoadOp,
	clear_color := sdl.FColor{},
) {
	color_target := sdl.GPUColorTargetInfo {
		texture     = info.texture,
		load_op     = load_op,
		store_op    = .STORE,
		clear_color = clear_color,
	}

	renderer.pass_info = info
	renderer.pass = sdl.BeginGPURenderPass(renderer.command_buffer, &color_target, 1, nil)
	if info.scissor[2] > 0 do pass_set_scissor(renderer, info)
	sdl.BindGPUGraphicsPipeline(renderer.pass, info.pipeline)
	bind_common(
		renderer,
		renderer.pass,
		info.view[0],
		info.view[1],
		{info.view[4], info.view[5], info.view[6], info.view[7]},
		info.storage,
	)
	pass_bind(renderer, info)
}

// Whole pixels, kept inside the target.
@(private)
pass_set_scissor :: proc(renderer: ^Renderer, info: Pass_Info) {
	x0 := clamp(info.scissor[0], 0, info.view[0])
	y0 := clamp(info.scissor[1], 0, info.view[1])
	x1 := clamp(info.scissor[0] + info.scissor[2], x0, info.view[0])
	y1 := clamp(info.scissor[1] + info.scissor[3], y0, info.view[1])
	scissor := sdl.Rect{i32(x0), i32(y0), i32(x1 - x0), i32(y1 - y0)}
	sdl.SetGPUScissor(renderer.pass, scissor)
}

gpu_clear_target :: proc(renderer: ^Renderer, target: ^Target) {
	texture := texture_of(renderer, target.texture)
	if target.texture == 0 do return

	flush_uploads(renderer)
	command_buffer := ensure_cmd(renderer)
	if command_buffer == nil do return

	color_target := sdl.GPUColorTargetInfo {
		texture     = texture,
		load_op     = .CLEAR,
		store_op    = .STORE,
		clear_color = target.clear,
	}
	pass := sdl.BeginGPURenderPass(command_buffer, &color_target, 1, nil)
	sdl.EndGPURenderPass(pass)
	target.cleared = true
}

// Opens a pass on target. With instances it draws them (the batch); without, buffers drawn with
// gpu_draw_buffer bring their own.
gpu_pass_begin :: proc(
	renderer: ^Renderer,
	target: ^Target,
	instances: rawptr,
	size: int,
	camera := CAMERA_IDENTITY,
	own := Pass_Own{},
	replace := false,
	fast_quads: rawptr = nil,
	fast_size := 0,
) -> bool {
	_ = fast_quads
	_ = fast_size
	if renderer.pipeline == nil || target.texture == 0 do return false

	// The batch's instances go after those the frame's earlier passes put in the buffer, which
	// cycles once a frame, not once a pass: SDL keeps every copy a cycle makes for good, and a
	// frame's passes all hold the copy they drew from until it is submitted.
	vertex: ^sdl.GPUBuffer
	offset := 0
	if instances != nil && size > 0 {
		offset = (renderer.instances_used + 15) &~ 15
		if renderer.instances_frame != renderer.frame || offset + size > renderer.instances_cap {
			offset = 0
		}

		grow_buffer(renderer, &renderer.instances, &renderer.instances_cap, size, {.VERTEX})
		instance_bytes := ([^]u8)(instances)[:size]
		stage_buffer(renderer, renderer.instances, u32(offset), instance_bytes, offset == 0)
		renderer.instances_used = offset + size
		invariant(renderer.instances_used <= renderer.instances_cap, "dui: pass instances overflow their buffer")
		renderer.instances_frame = renderer.frame
		vertex = renderer.instances
	}
	flush_uploads(renderer)
	ensure_cmd(renderer)

	load_op := sdl.GPULoadOp.CLEAR
	if target.cleared do load_op = .LOAD
	target.cleared = true

	target_texture := renderer.textures[target.texture]
	info := Pass_Info {
		texture  = target_texture.texture,
		pipeline = renderer.pipeline_replace if replace else renderer.pipeline,
		vertex   = vertex,
		offset   = u32(offset),
		view     = {
			f32(target_texture.w),
			f32(target_texture.h),
			0,
			0,
			camera[0],
			camera[1],
			camera[2],
			camera[3],
		},
		ramp     = own.ramp if own.ramp != 0 else renderer.ramps.texture,
		storage  = {renderer.storage[0].buffer, renderer.storage[1].buffer},
	}
	if own.curves.buffer != nil || own.bands.buffer != nil {
		info.storage = {own.curves.buffer, own.bands.buffer}
	}
	if target == &renderer.main && renderer.main_scissor[2] > 0 {
		info.scissor = renderer.main_scissor
	}
	resize(&renderer.pass_stack, 0)
	pass_open(renderer, info, load_op, target.clear)
	return true
}

// Draws a buffer from gpu_buffer_upload in the open pass, its instances mapped by camera
// (scale, x, y, unused) on the way to the target.
gpu_draw_buffer :: proc(
	renderer: ^Renderer,
	handle: u32,
	camera: [4]f32,
	commands: []Draw_Command,
) {
	if renderer.pass == nil do return

	handle_in_range := handle != 0 && int(handle) < len(renderer.buffers)
	if !handle_in_range || renderer.buffers[handle] == nil do return

	saved := renderer.pass_info
	renderer.pass_info.vertex = renderer.buffers[handle]
	renderer.pass_info.offset = 0
	renderer.pass_info.view[4] = camera[0]
	renderer.pass_info.view[5] = camera[1]
	renderer.pass_info.view[6] = camera[2]
	renderer.pass_info.view[7] = camera[3]
	pass_bind(renderer, renderer.pass_info)

	gpu_commands(renderer, commands)

	renderer.pass_info = saved
	if renderer.pass != nil && saved.vertex != nil do pass_bind(renderer, saved)
}

// The offscreen texture of layer depth, at least w*h; layers draw a subtree that is then
// composited with its opacity.
gpu_layer_texture :: proc(renderer: ^Renderer, depth: int, w, h: i32) -> u32 {
	if renderer.device == nil ||
	   depth < 0 ||
	   depth >= LAYER_DEPTH ||
	   w > LAYER_MAX ||
	   h > LAYER_MAX {
		return 0
	}

	handle := renderer.layers[depth]
	if handle != 0 &&
	   renderer.textures[handle].w >= u32(w) &&
	   renderer.textures[handle].h >= u32(h) {
		return handle
	}

	grow :: proc(size: i32, have: u32) -> u32 {
		return u32(min(max((size + 255) / 256 * 256, i32(have)), LAYER_MAX))
	}

	have_w, have_h: u32
	if handle != 0 {
		have_w, have_h = renderer.textures[handle].w, renderer.textures[handle].h
	}

	w := grow(w, have_w)
	h := grow(h, have_h)
	texture_info := sdl.GPUTextureCreateInfo {
		type                 = .D2,
		format               = renderer.format,
		usage                = {.SAMPLER, .COLOR_TARGET},
		width                = w,
		height               = h,
		layer_count_or_depth = 1,
		num_levels           = 1,
	}
	texture := sdl.CreateGPUTexture(renderer.device, texture_info)
	if texture == nil do return 0

	if handle == 0 {
		handle = new_handle(renderer, {texture, w, h, TEX_TARGET})
		renderer.layers[depth] = handle
	} else {
		append(&renderer.doomed, renderer.textures[handle].texture)
		renderer.textures[handle] = {texture, w, h, TEX_TARGET}
		renderer.texture_gens[handle] += 1
	}
	return handle
}

gpu_layer_begin :: proc(
	renderer: ^Renderer,
	texture: u32,
	rect: [4]f32,
	layer_scale: f32 = 1,
	reach: f32 = 0,
) {
	if renderer.pass == nil || texture == 0 || int(texture) >= len(renderer.textures) do return

	layer := renderer.textures[texture]
	invariant(len(renderer.pass_stack) < LAYER_DEPTH, "dui: more layers open than LAYER_DEPTH")
	sdl.EndGPURenderPass(renderer.pass)
	append(&renderer.pass_stack, renderer.pass_info)

	info := renderer.pass_info
	info.texture = layer.texture
	info.pipeline = renderer.pipeline
	info.scissor = {}
	info.view = {
		f32(layer.w),
		f32(layer.h),
		0,
		0,
		layer_scale,
		-rect[0] * layer_scale,
		-rect[1] * layer_scale,
		0,
	}
	pass_open(renderer, info, .CLEAR)
}

gpu_layer_end :: proc(renderer: ^Renderer, reopen := true) {
	if renderer.pass == nil || len(renderer.pass_stack) == 0 do return

	sdl.EndGPURenderPass(renderer.pass)
	pass_open(renderer, pop(&renderer.pass_stack), .LOAD)
}

// Only Metal batches copies (gpu_region_draw); here regions draw as instances.
gpu_copy_texture :: proc(renderer: ^Renderer, texture: u32, rect, clip: [4]f32, opacity: f32) {}

// Copies the open pass's pixels under rect (in its instances' space) into the layer texture of
// depth from its origin; what falls outside the target is left clear.
gpu_backdrop_copy :: proc(renderer: ^Renderer, depth: int, rect: [4]f32, reopen := true) {
	if renderer.pass == nil || depth < 0 || depth >= LAYER_DEPTH || renderer.layers[depth] == 0 {
		return
	}

	info := renderer.pass_info
	layer := renderer.textures[renderer.layers[depth]]
	copy := backdrop_region(info.view, rect, layer)
	sdl.EndGPURenderPass(renderer.pass)

	clear_target := sdl.GPUColorTargetInfo {
		texture  = layer.texture,
		load_op  = .CLEAR,
		store_op = .STORE,
	}
	sdl.EndGPURenderPass(sdl.BeginGPURenderPass(renderer.command_buffer, &clear_target, 1, nil))

	if copy.w > 0 && copy.h > 0 {
		copy_pass := sdl.BeginGPUCopyPass(renderer.command_buffer)
		sdl.CopyGPUTextureToTexture(
			copy_pass,
			{texture = info.texture, x = copy.src_x, y = copy.src_y},
			{texture = layer.texture, x = copy.dst_x, y = copy.dst_y},
			copy.w,
			copy.h,
			1,
			false,
		)
		sdl.EndGPUCopyPass(copy_pass)
	}
	pass_open(renderer, info, .LOAD)
}

gpu_draw_fast :: proc(
	renderer: ^Renderer,
	first, count: i32,
	textures: [^]u32,
	texture_count: i32,
) {
	_ = renderer
	_ = first
	_ = count
	_ = textures
	_ = texture_count
}

gpu_draw :: proc(renderer: ^Renderer, first, count: i32, textures: [^]u32, texture_count: i32) {
	if renderer.pass == nil do return

	bindings: [TEX_SLOTS + 1]sdl.GPUTextureSamplerBinding
	bindings[0] = {texture_of(renderer, renderer.pass_info.ramp), renderer.sampler}

	for slot_idx in 0 ..< TEX_SLOTS {
		slot_texture := renderer.empty
		if slot_idx < int(texture_count) {
			slot_texture = texture_of(renderer, textures[slot_idx])
		}

		bindings[slot_idx + 1] = {slot_texture, renderer.sampler}
	}

	sdl.BindGPUFragmentSamplers(renderer.pass, 0, &bindings[0], len(bindings))
	sdl.DrawGPUPrimitives(renderer.pass, 4, u32(count), 0, u32(first))
}

// Not here yet: callers fall back to drawing everything.
gpu_pass_scissor :: proc(renderer: ^Renderer, rect: [4]f32) -> bool {
	return false
}

// In an open pass: whether what is drawn next replaces what it covers instead of blending over it.
gpu_pass_replace :: proc(renderer: ^Renderer, replace: bool) {
	if renderer.pass == nil do return

	renderer.pass_info.pipeline = renderer.pipeline_replace if replace else renderer.pipeline
	sdl.BindGPUGraphicsPipeline(renderer.pass, renderer.pass_info.pipeline)
}

gpu_pass_end :: proc(renderer: ^Renderer) {
	for renderer.pass != nil && len(renderer.pass_stack) > 0 {
		gpu_layer_end(renderer)
	}
	if renderer.pass != nil {
		sdl.EndGPURenderPass(renderer.pass)
		renderer.pass = nil
	}
}

// Gives back the buffers uploads and batches go through, which a heavy frame grew.
gpu_trim :: proc(renderer: ^Renderer) {
	if len(renderer.uploads) > 0 || renderer.direct_map != nil || renderer.pass != nil do return

	if renderer.transfer != nil {
		sdl.ReleaseGPUTransferBuffer(renderer.device, renderer.transfer)
		renderer.transfer = nil
		renderer.transfer_cap = 0
		renderer.transfer_used = 0
	}
	if renderer.direct != nil {
		sdl.ReleaseGPUTransferBuffer(renderer.device, renderer.direct)
		renderer.direct = nil
		renderer.direct_cap = 0
		renderer.direct_used = 0
	}
	if renderer.instances != nil {
		append(&renderer.doomed_buffers, renderer.instances)
		renderer.instances = nil
		renderer.instances_cap = 0
		renderer.instances_used = 0
	}
	shrink(&renderer.staging)
}

gpu_trim_idle :: proc(renderer: ^Renderer) {
	if len(renderer.uploads) > 0 || renderer.direct_map != nil || renderer.pass != nil do return

	gpu_trim(renderer)
	release_doomed(renderer)
}

gpu_capture :: proc(renderer: ^Renderer) -> (pixels: []u8, w, h: u32, ok: bool) {
	ensure_cmd(renderer)
	flush_uploads(renderer)
	if !renderer.main.cleared {
		gpu_clear_target(renderer, &renderer.main)
	}
	return gpu_read_texture(renderer, renderer.main.texture, renderer.frame_w, renderer.frame_h)
}

// Waits for the GPU and returns the texture's pixels as straight RGBA, in `into` or the temp
// allocator.
gpu_read_texture :: proc(
	renderer: ^Renderer,
	handle: u32,
	max_w, max_h: u32,
	into: []u8 = nil,
) -> (
	pixels: []u8,
	w, h: u32,
	ok: bool,
) {
	command_buffer := ensure_cmd(renderer)
	download: Readback
	if !gpu_download(renderer, handle, {0, 0, max_w, max_h}, &download) do return nil, download.w, download.h, false

	defer sdl.ReleaseGPUTransferBuffer(renderer.device, download.buffer)

	renderer.command_buffer = nil
	fence := sdl.SubmitGPUCommandBufferAndAcquireFence(command_buffer)
	if fence == nil do return nil, download.w, download.h, false

	_ = sdl.WaitForGPUFences(renderer.device, true, &fence, 1)
	sdl.ReleaseGPUFence(renderer.device, fence)
	readbacks_mark(renderer, .Recorded, .Ready)

	pixels, ok = download_pixels(renderer, download, into)
	return pixels, download.w, download.h, ok
}

// Records a copy of the texture into a new transfer buffer on the frame's command buffer.
// region: x, y and the most width and height to read.
gpu_download :: proc(renderer: ^Renderer, handle: u32, region: [4]u32, out: ^Readback) -> bool {
	command_buffer := ensure_cmd(renderer)
	flush_uploads(renderer)
	if command_buffer == nil || handle == 0 || int(handle) >= len(renderer.textures) do return false

	target := renderer.textures[handle]
	if target.texture == nil || target.format == TEX_R8 do return false

	if region.x >= target.w || region.y >= target.h do return false
	out.w = min(region[2], target.w - region.x)
	out.h = min(region[3], target.h - region.y)
	out.bgra = target.format == TEX_TARGET && renderer.format == .B8G8R8A8_UNORM
	transfer_info := sdl.GPUTransferBufferCreateInfo {
		usage = .DOWNLOAD,
		size  = out.w * out.h * 4,
	}
	out.buffer = sdl.CreateGPUTransferBuffer(renderer.device, transfer_info)
	if out.buffer == nil do return false

	copy_pass := sdl.BeginGPUCopyPass(command_buffer)
	source := sdl.GPUTextureRegion {
		texture = target.texture,
		x       = region.x,
		y       = region.y,
		w       = out.w,
		h       = out.h,
		d       = 1,
	}
	destination := sdl.GPUTextureTransferInfo {
		transfer_buffer = out.buffer,
		pixels_per_row  = out.w,
		rows_per_layer  = out.h,
	}
	sdl.DownloadFromGPUTexture(copy_pass, source, destination)
	sdl.EndGPUCopyPass(copy_pass)
	return true
}

// A finished download's pixels as straight RGBA, in `into` or the temp allocator.
download_pixels :: proc(
	renderer: ^Renderer,
	download: Readback,
	into: []u8 = nil,
) -> (
	pixels: []u8,
	ok: bool,
) {
	pixels = readback_destination(into, int(download.w * download.h * 4)) or_return

	mapped := ([^]u8)(sdl.MapGPUTransferBuffer(renderer.device, download.buffer, false))
	if mapped == nil do return nil, false

	copy(pixels, mapped[:len(pixels)])
	sdl.UnmapGPUTransferBuffer(renderer.device, download.buffer)

	if download.bgra {
		for pixel_at := 0; pixel_at < len(pixels); pixel_at += 4 {
			pixels[pixel_at], pixels[pixel_at + 2] = pixels[pixel_at + 2], pixels[pixel_at]
		}
	}
	unpremultiply(pixels)
	return pixels, true
}

gpu_end_frame :: proc(renderer: ^Renderer, show := true) {
	if renderer.frame_skipped {
		renderer.frame_skipped = false
		return
	}
	command_buffer := ensure_cmd(renderer)
	flush_uploads(renderer)
	if command_buffer == nil do return

	if !renderer.main.cleared {
		gpu_clear_target(renderer, &renderer.main)
	}

	target := renderer.textures[renderer.main.texture]
	hidden := .HIDDEN in sdl.GetWindowFlags(renderer.window)
	if show && !hidden && target.texture != nil {
		swapchain: ^sdl.GPUTexture
		swapchain_w, swapchain_h: u32
		wait_start := real_ms()
		acquired := sdl.WaitAndAcquireGPUSwapchainTexture(
			command_buffer,
			renderer.window,
			&swapchain,
			&swapchain_w,
			&swapchain_h,
		)
		renderer.sched.waited += real_ms() - wait_start
		if !acquired do renderer.lost = true

		if acquired && swapchain != nil {
			blit_w := min(swapchain_w, target.w)
			blit_h := min(swapchain_h, target.h)
			blit := sdl.GPUBlitInfo {
				source = {texture = target.texture, w = blit_w, h = blit_h},
				destination = {texture = swapchain, w = blit_w, h = blit_h},
				load_op = .CLEAR,
				clear_color = renderer.main.clear,
			}
			sdl.BlitGPUTexture(command_buffer, blit)
		}
	}

	renderer.command_buffer = nil
	if hidden || readbacks_count(renderer, .Recorded) > 0 {
		fence := sdl.SubmitGPUCommandBufferAndAcquireFence(command_buffer)
		if !readbacks_submitted(renderer, fence) do renderer.fence = fence
	} else {
		_ = sdl.SubmitGPUCommandBuffer(command_buffer)
	}

	release_doomed(renderer)
}

gpu_storage_upload :: proc(
	renderer: ^Renderer,
	storage: ^Storage,
	offset: int,
	data: rawptr,
	size: int,
	capacity: int,
) {
	if storage.buffer == nil || storage.capacity < capacity {
		if storage.buffer != nil {
			append(&renderer.doomed_buffers, storage.buffer)
		}

		aligned_size := u32((capacity + 3) / 4 * 4)
		storage.buffer = sdl.CreateGPUBuffer(
			renderer.device,
			{usage = {.GRAPHICS_STORAGE_READ}, size = aligned_size},
		)
		storage.capacity = capacity
	}

	bytes := ([^]u8)(data)[:size]
	stage_buffer(renderer, storage.buffer, u32(offset), bytes, offset == 0)
}

storage_free :: proc(renderer: ^Renderer, storage: ^Storage) {
	if storage.buffer != nil do append(&renderer.doomed_buffers, storage.buffer)
}

// A texture of a decoded image with its mip levels.
gpu_create_image :: proc(renderer: ^Renderer, decoded: ^Decoded) -> u32 {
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
		stage_texture(
			renderer,
			texture,
			0,
			0,
			level_w,
			level_h,
			decoded.pixels[level_start:][:level_bytes],
			level,
		)
		level_start += level_bytes
	}

	return new_handle(renderer, {texture, u32(decoded.w), u32(decoded.h), TEX_RGBA8})
}

gpu_pass_use_buffer :: proc(renderer: ^Renderer, handle: u32) {
	if renderer.pass == nil || handle == 0 || int(handle) >= len(renderer.buffers) do return

	renderer.pass_info.vertex = renderer.buffers[handle]
	renderer.pass_info.offset = 0
	pass_bind(renderer, renderer.pass_info)
}

gpu_offscreen_open :: proc(renderer: ^Renderer, density: f32) -> bool {
	when ODIN_OS == .Windows && (DUI_TEST || ODIN_TEST) do gpu_warp_load()
	device := sdl.CreateGPUDevice(shader_formats(), false, nil)
	if device == nil do return false
	if renderer_init(renderer, device, nil, .R8G8B8A8_UNORM, density) do return true

	renderer_destroy(renderer)
	sdl.DestroyGPUDevice(device)
	return false
}

when DUI_TEST {
	gpu_offscreen_restart :: proc(renderer: ^Renderer, density: f32) -> bool {
		device := renderer.device
		pipeline := renderer.pipeline
		pipeline_replace := renderer.pipeline_replace
		if device == nil || pipeline == nil || pipeline_replace == nil {
			offscreen_destroy(renderer)
			return offscreen_init(renderer, density)
		}

		renderer.pipeline = nil
		renderer.pipeline_replace = nil
		renderer_destroy(renderer)
		renderer^ = {}
		if !renderer_init(renderer, device, nil, .R8G8B8A8_UNORM, density) {
			sdl.ReleaseGPUGraphicsPipeline(device, pipeline)
			sdl.ReleaseGPUGraphicsPipeline(device, pipeline_replace)
			offscreen_destroy(renderer)
			return false
		}

		// The kept ones have what the driver compiled as they drew.
		sdl.ReleaseGPUGraphicsPipeline(device, renderer.pipeline)
		sdl.ReleaseGPUGraphicsPipeline(device, renderer.pipeline_replace)
		renderer.pipeline = pipeline
		renderer.pipeline_replace = pipeline_replace
		return true
	}
}

gpu_offscreen_close :: proc(renderer: ^Renderer) {
	device := renderer.device
	renderer_destroy(renderer)
	if device != nil do sdl.DestroyGPUDevice(device)
}

// Sends the frame's commands without presenting; the next frame waits for them.
gpu_submit :: proc(renderer: ^Renderer) {
	command_buffer := ensure_cmd(renderer)
	flush_uploads(renderer)
	renderer.command_buffer = nil
	if command_buffer != nil {
		renderer.fence = sdl.SubmitGPUCommandBufferAndAcquireFence(command_buffer)
	}
	release_doomed(renderer)
}

// Submits the frame's command buffer, returning a fence that signals when the GPU is through.
gpu_submit_fenced :: proc(renderer: ^Renderer) -> Gpu_Fence {
	command_buffer := ensure_cmd(renderer)
	renderer.command_buffer = nil
	if command_buffer == nil do return nil
	return sdl.SubmitGPUCommandBufferAndAcquireFence(command_buffer)
}

gpu_fence_wait :: proc(renderer: ^Renderer, fence: Gpu_Fence) {
	fence := fence
	_ = sdl.WaitForGPUFences(renderer.device, true, &fence, 1)
}

gpu_fence_done :: proc(renderer: ^Renderer, fence: Gpu_Fence) -> bool {
	return sdl.QueryGPUFence(renderer.device, fence)
}

gpu_fence_release :: proc(renderer: ^Renderer, fence: Gpu_Fence) {
	sdl.ReleaseGPUFence(renderer.device, fence)
}

gpu_readback_free :: proc(renderer: ^Renderer, buffer: Readback_Buffer) {
	if buffer != nil do sdl.ReleaseGPUTransferBuffer(renderer.device, buffer)
}

window_device_open :: proc(win: ^Window) -> bool {
	when ODIN_OS == .Windows && (DUI_TEST || ODIN_TEST) do gpu_warp_load()
	win.gpu_device = sdl.CreateGPUDevice(shader_formats(), false, nil)
	if win.gpu_device == nil {
		fmt.eprintln("SDL_CreateGPUDevice:", sdl.GetError())
		return false
	}
	if !sdl.ClaimWindowForGPUDevice(win.gpu_device, win.window) {
		fmt.eprintln("SDL_ClaimWindowForGPUDevice:", sdl.GetError())
		sdl.DestroyGPUDevice(win.gpu_device)
		win.gpu_device = nil
		return false
	}

	_ = sdl.SetGPUSwapchainParameters(win.gpu_device, win.window, .SDR, .VSYNC)
	format := sdl.GetGPUSwapchainTextureFormat(win.gpu_device, win.window)
	return renderer_init(&win.gpu, win.gpu_device, win.window, format, window_density(win))
}

window_device_close :: proc(win: ^Window) {
	sdl.ReleaseWindowFromGPUDevice(win.gpu_device, win.window)
	sdl.DestroyGPUDevice(win.gpu_device)
}

gpu_app_begin :: proc() -> rawptr {
	return nil
}

gpu_app_end :: proc(pool: rawptr) {
}

gpu_offscreen_show :: proc(renderer: ^Renderer, window: ^sdl.Window) -> bool {
	if renderer.shown != nil do return true
	if !sdl.ClaimWindowForGPUDevice(renderer.device, window) do return false

	_ = sdl.SetGPUSwapchainParameters(renderer.device, window, .SDR, .VSYNC)
	renderer.shown = window
	return true
}

gpu_offscreen_present :: proc(renderer: ^Renderer, texture: u32) {
	command_buffer := ensure_cmd(renderer)
	if command_buffer == nil do return

	flush_uploads(renderer)
	swapchain: ^sdl.GPUTexture
	swap_w, swap_h: u32
	source: Gpu_Texture
	if texture != 0 && int(texture) < len(renderer.textures) do source = renderer.textures[texture]
	if renderer.shown != nil &&
	   source.texture != nil &&
	   sdl.WaitAndAcquireGPUSwapchainTexture(
		   command_buffer,
		   renderer.shown,
		   &swapchain,
		   &swap_w,
		   &swap_h,
	   ) &&
	   swapchain != nil {
		w, h := min(swap_w, source.w), min(swap_h, source.h)
		blit := sdl.GPUBlitInfo {
			source = {texture = source.texture, w = w, h = h},
			destination = {texture = swapchain, w = w, h = h},
			load_op = .CLEAR,
			clear_color = {0, 0, 0, 1},
		}
		sdl.BlitGPUTexture(command_buffer, blit)
	}
	renderer.command_buffer = nil
	renderer.fence = sdl.SubmitGPUCommandBufferAndAcquireFence(command_buffer)
	release_doomed(renderer)
}

gpu_stream_bytes :: proc(renderer: ^Renderer) -> (instances, uploads: int) {
	uploads = renderer.transfer_cap
	if renderer.direct != nil do uploads += renderer.direct_cap
	return renderer.instances_cap, uploads
}

// Whether a kept buffer write of bytes now goes through the staging copy, not straight into the
// mapped transfer buffer.
gpu_buffer_write_staged :: proc(renderer: ^Renderer, bytes: int) -> bool {
	busy := renderer.direct_map == nil && renderer.direct_pending
	return busy || bytes > renderer.direct_cap - renderer.direct_used
}
