#+build !js
#+private
package doui

import "core:fmt"
import "core:mem"
import sdl "vendor/sdl3"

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
	level:         u32,
}

Target :: struct {
	texture: u32,
	cleared: bool,
	clear:   sdl.FColor,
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
	renderer.empty_storage = sdl.CreateGPUBuffer(device, {usage = {.GRAPHICS_STORAGE_READ}, size = 16})
}

gpu_device_destroy :: proc(renderer: ^Renderer) {
	device := renderer.device
	if device == nil do return

	if renderer.command_buffer != nil {
		_ = sdl.SubmitGPUCommandBuffer(renderer.command_buffer)
		renderer.command_buffer = nil
	}
	_ = sdl.WaitForGPUIdle(device)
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
	for buffer in renderer.storage {
		if buffer != nil {
			sdl.ReleaseGPUBuffer(device, buffer)
		}
	}
	if renderer.instances != nil {
		sdl.ReleaseGPUBuffer(device, renderer.instances)
	}
	if renderer.transfer != nil {
		sdl.ReleaseGPUTransferBuffer(device, renderer.transfer)
	}
	if renderer.sampler != nil {
		sdl.ReleaseGPUSampler(device, renderer.sampler)
	}
	if renderer.pipeline != nil {
		sdl.ReleaseGPUGraphicsPipeline(device, renderer.pipeline)
	}

	delete(renderer.textures)
	delete(renderer.free_handles)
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
stage_texture :: proc(renderer: ^Renderer, texture: ^sdl.GPUTexture, x, y, w, h: u32, data: []u8, level: u32 = 0) {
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
stage_buffer :: proc(renderer: ^Renderer, buffer: ^sdl.GPUBuffer, offset: u32, data: []u8, cycle: bool) {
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
	}

	if need > 0 {
		sched_unit_begin(&renderer.sched, UNIT_STAGE)

		mapped := ([^]u8)(sdl.MapGPUTransferBuffer(renderer.device, renderer.transfer, true))
		mem.copy(mapped, raw_data(renderer.staging), need)
		sdl.UnmapGPUTransferBuffer(renderer.device, renderer.transfer)

		sched_unit_end(&renderer.sched, need >> 16)
	}

	copy_pass := sdl.BeginGPUCopyPass(command_buffer)

	for upload in renderer.uploads {
		if upload.texture != nil {
			source := sdl.GPUTextureTransferInfo {
				transfer_buffer = renderer.transfer,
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
			source := sdl.GPUTransferBufferLocation{renderer.transfer, upload.at}
			destination := sdl.GPUBufferRegion{upload.buffer, upload.buffer_offset, upload.size}
			sdl.UploadToGPUBuffer(copy_pass, source, destination, upload.cycle)
		}
	}

	sdl.EndGPUCopyPass(copy_pass)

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

gpu_create_pipeline :: proc(renderer: ^Renderer, code: string, stride: i32, slots: i32) -> bool {
	shader :: proc(
		device: ^sdl.GPUDevice,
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

		return sdl.CreateGPUShader(device, shader_info)
	}

	vertex_shader := shader(renderer.device, code, "vs", .VERTEX, 0, 1, 0)
	fragment_shader := shader(renderer.device, code, "fs", .FRAGMENT, u32(slots) + 1, 1, 2)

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

	color_target := sdl.GPUColorTargetDescription {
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
		target_info = {color_target_descriptions = &color_target, num_color_targets = 1},
	}

	renderer.pipeline = sdl.CreateGPUGraphicsPipeline(renderer.device, pipeline_info)
	clear(&renderer.attribs)

	if renderer.pipeline == nil {
		fmt.eprintln("pipeline:", sdl.GetError())
		return false
	}

	return true
}

@(private)
new_handle :: proc(renderer: ^Renderer, gpu_texture: Gpu_Texture) -> u32 {
	if free_count := len(renderer.free_handles); free_count > 0 {
		handle := pop(&renderer.free_handles)
		renderer.textures[handle] = gpu_texture
		return handle
	}

	append(&renderer.textures, gpu_texture)
	return u32(len(renderer.textures) - 1)
}

gpu_create_texture :: proc(renderer: ^Renderer, w, h: i32, format: i32) -> u32 {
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
	texture := sdl.CreateGPUTexture(renderer.device, texture_info)
	if texture == nil {
		return 0
	}

	return new_handle(renderer, {texture, u32(w), u32(h), format})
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
	if texture == nil {
		return 0
	}

	return new_handle(renderer, {texture, w, h, TEX_RGBA8})
}

gpu_texture_upload :: proc(renderer: ^Renderer, texture: u32, x, y, w, h: i32, format: i32, data: rawptr) {
	handle_in_range := texture != 0 && int(texture) < len(renderer.textures)
	if !handle_in_range || renderer.textures[texture].texture == nil do return

	bytes_per_pixel := 1
	if format == TEX_RGBA8 {
		bytes_per_pixel = 4
	}

	byte_count := int(w) * int(h) * bytes_per_pixel
	bytes := ([^]u8)(data)[:byte_count]
	stage_texture(renderer, renderer.textures[texture].texture, u32(x), u32(y), u32(w), u32(h), bytes)
}

gpu_delete_texture :: proc(renderer: ^Renderer, texture: u32) {
	handle_in_range := texture != 0 && int(texture) < len(renderer.textures)
	if !handle_in_range || renderer.textures[texture].texture == nil do return

	append(&renderer.doomed, renderer.textures[texture].texture)
	renderer.textures[texture] = {}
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

gpu_begin_frame :: proc(renderer: ^Renderer, w, h: i32, clear_color: sdl.FColor) {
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
		gpu_delete_texture(renderer, renderer.main.texture)
		renderer.main.texture = gpu_create_target(renderer, renderer.frame_w, renderer.frame_h)
	}
}

@(private)
bind_common :: proc(renderer: ^Renderer, pass: ^sdl.GPURenderPass, w, h: f32) {
	command_buffer := renderer.command_buffer
	view := [8]f32{w, h, 0, 0, 1, 0, 0, 0}
	sdl.PushGPUVertexUniformData(command_buffer, 0, &view, size_of(view))

	sizes := [4]u32{}
	sdl.PushGPUFragmentUniformData(command_buffer, 0, &sizes, size_of(sizes))
	sdl.SetGPUViewport(pass, {0, 0, w, h, 0, 1})

	storage := [2]^sdl.GPUBuffer{renderer.empty_storage, renderer.empty_storage}
	for buffer, which in renderer.storage {
		if buffer != nil {
			storage[which] = buffer
		}
	}
	sdl.BindGPUFragmentStorageBuffers(pass, 0, &storage[0], 2)
}

gpu_clear_target :: proc(renderer: ^Renderer, target: ^Target) {
	texture := texture_of(renderer, target.texture)
	if target.texture == 0 do return

	flush_uploads(renderer)
	color_target := sdl.GPUColorTargetInfo {
		texture     = texture,
		load_op     = .CLEAR,
		store_op    = .STORE,
		clear_color = target.clear,
	}
	pass := sdl.BeginGPURenderPass(ensure_cmd(renderer), &color_target, 1, nil)
	sdl.EndGPURenderPass(pass)
	target.cleared = true
}

gpu_pass_begin :: proc(renderer: ^Renderer, target: ^Target, instances: rawptr, size: int) {
	if renderer.pipeline == nil || target.texture == 0 do return

	grow_buffer(renderer, &renderer.instances, &renderer.instances_cap, size, {.VERTEX})
	instance_bytes := ([^]u8)(instances)[:size]
	stage_buffer(renderer, renderer.instances, 0, instance_bytes, true)
	flush_uploads(renderer)

	load_op := sdl.GPULoadOp.CLEAR
	if target.cleared {
		load_op = .LOAD
	}

	target_texture := renderer.textures[target.texture]
	color_target := sdl.GPUColorTargetInfo {
		texture     = target_texture.texture,
		load_op     = load_op,
		store_op    = .STORE,
		clear_color = target.clear,
	}

	target.cleared = true
	renderer.pass = sdl.BeginGPURenderPass(renderer.command_buffer, &color_target, 1, nil)
	sdl.BindGPUGraphicsPipeline(renderer.pass, renderer.pipeline)

	buffer_binding := sdl.GPUBufferBinding{renderer.instances, 0}
	sdl.BindGPUVertexBuffers(renderer.pass, 0, &buffer_binding, 1)
	bind_common(renderer, renderer.pass, f32(target_texture.w), f32(target_texture.h))
}

gpu_draw :: proc(renderer: ^Renderer, first, count: i32, textures: [^]u32, texture_count: i32) {
	if renderer.pass == nil do return

	bindings: [TEX_SLOTS + 1]sdl.GPUTextureSamplerBinding
	bindings[0] = {texture_of(renderer, renderer.ramps.texture), renderer.sampler}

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

gpu_pass_end :: proc(renderer: ^Renderer) {
	if renderer.pass != nil {
		sdl.EndGPURenderPass(renderer.pass)
		renderer.pass = nil
	}
}

gpu_capture :: proc(renderer: ^Renderer) -> (pixels: []u8, w, h: u32, ok: bool) {
	command_buffer := ensure_cmd(renderer)
	flush_uploads(renderer)
	if !renderer.main.cleared {
		gpu_clear_target(renderer, &renderer.main)
	}

	target := renderer.textures[renderer.main.texture]
	if target.texture == nil do return

	w = min(renderer.frame_w, target.w)
	h = min(renderer.frame_h, target.h)
	transfer_info := sdl.GPUTransferBufferCreateInfo {
		usage = .DOWNLOAD,
		size  = w * h * 4,
	}
	download := sdl.CreateGPUTransferBuffer(renderer.device, transfer_info)
	if download == nil do return

	defer sdl.ReleaseGPUTransferBuffer(renderer.device, download)

	copy_pass := sdl.BeginGPUCopyPass(command_buffer)
	source := sdl.GPUTextureRegion {
		texture = target.texture,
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

	renderer.command_buffer = nil
	fence := sdl.SubmitGPUCommandBufferAndAcquireFence(command_buffer)
	if fence == nil do return

	_ = sdl.WaitForGPUFences(renderer.device, true, &fence, 1)
	sdl.ReleaseGPUFence(renderer.device, fence)

	mapped := ([^]u8)(sdl.MapGPUTransferBuffer(renderer.device, download, false))
	if mapped == nil do return

	pixels = make([]u8, w * h * 4, context.temp_allocator)
	copy(pixels, mapped[:w * h * 4])
	sdl.UnmapGPUTransferBuffer(renderer.device, download)

	bgra := renderer.format == .B8G8R8A8_UNORM
	for pixel_at := 0; pixel_at < len(pixels); pixel_at += 4 {
		pixel := pixels[pixel_at:][:4]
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

	return pixels, w, h, true
}

gpu_end_frame :: proc(renderer: ^Renderer, show := true) {
	command_buffer := ensure_cmd(renderer)
	flush_uploads(renderer)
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
	if hidden {
		renderer.fence = sdl.SubmitGPUCommandBufferAndAcquireFence(command_buffer)
	} else {
		_ = sdl.SubmitGPUCommandBuffer(command_buffer)
	}

	release_doomed(renderer)
}
