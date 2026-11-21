package renderer

import ar "../arena"
import "../prof"
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:strings"
import sdl "vendor:sdl3"

// The native host: GPU, fonts and images for the renderer, on SDL3's GPU API (Metal), with
// fonts embedded in the binary and images decoded by ImageIO. A frame records into one command
// buffer and draws into an offscreen target that is then copied to the window, so a hidden window
// or a capture sees the very pixels a person would.

Host_Texture :: struct {
	tex:    ^sdl.GPUTexture,
	w, h:   u32,
	format: i32,
}

DIRECT_MIN :: 16 << 20

Upload :: struct {
	tex:        ^sdl.GPUTexture, // a texture region, or else
	buf:        ^sdl.GPUBuffer, // a buffer range
	x, y, w, h: u32,
	at:         u32, // where its bytes start in host.staging
	size:       u32,
	dst:        u32, // byte offset in buf
	cycle:      bool,
	direct:     bool,
	level:      u32,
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

// The fonts the host serves, as file ids: Funnel Display (the app's own font) for that family,
// Inter for every other, each with the emoji font behind it.
FONT_UPRIGHT :: 0
FONT_ITALIC :: 1
FONT_EMOJI :: 2
FONT_FUNNEL :: 3

Host :: struct {
	dev:               ^sdl.GPUDevice,
	window:            ^sdl.Window,
	format:            sdl.GPUTextureFormat,
	pipeline:          ^sdl.GPUGraphicsPipeline,
	atlas_pipeline:    ^sdl.GPUGraphicsPipeline, // into RGBA atlas pages, replacing what it covers
	preview_pipeline:  ^sdl.GPUGraphicsPipeline,
	attribs:           [dynamic]sdl.GPUVertexAttribute,
	stride:            u32,
	sampler:           ^sdl.GPUSampler,
	textures:          [dynamic]Host_Texture, // by handle; 0 is none
	tex_gens:          [dynamic]u32,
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
	cmd:               ^sdl.GPUCommandBuffer,
	pass:              ^sdl.GPURenderPass,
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
	fonts:             [4][]u8,
	files:             [dynamic][]u8,
	file_keys:         map[string]i32,
	font_source:       proc(family: string, weight: i32, italic: bool) -> (key: string, synth_italic: bool, ok: bool),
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

host_init :: proc(dev: ^sdl.GPUDevice, window: ^sdl.Window, format: sdl.GPUTextureFormat, fonts: [4][]u8) {
	host.dev, host.window, host.format = dev, window, format
	host.fonts = fonts
	for f in fonts do append(&host.files, f)
	host.present = true
	host.textures = make([dynamic]Host_Texture, 1, 256)
	host.tex_gens = make([dynamic]u32, 1, 256)

	host.sampler = sdl.CreateGPUSampler(
		dev,
		{
			min_filter = .LINEAR,
			mag_filter = .LINEAR,
			mipmap_mode = .LINEAR,
			max_lod = 1000,
			address_mode_u = .CLAMP_TO_EDGE,
			address_mode_v = .CLAMP_TO_EDGE,
			address_mode_w = .CLAMP_TO_EDGE,
		},
	)

	host.empty = sdl.CreateGPUTexture(
		dev,
		{
			type = .D2,
			format = .R8G8B8A8_UNORM,
			usage = {.SAMPLER},
			width = 1,
			height = 1,
			layer_count_or_depth = 1,
			num_levels = 1,
		},
	)

	zero := [4]u8{}
	stage_texture(host.empty, 0, 0, 1, 1, zero[:])
	host.empty_storage = sdl.CreateGPUBuffer(dev, {usage = {.GRAPHICS_STORAGE_READ}, size = 16})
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
	if clock.virtual do return clock.ms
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
	if !clock.virtual do return
	clock.offset = clock.ms - real_ms()
	clock.virtual = false
}

@(private = "file")
ensure_cmd :: proc() -> ^sdl.GPUCommandBuffer {
	if host.cmd == nil {
		if host.fence != nil {
			prof.zone("gpu fence wait")
			t0 := host_now()
			_ = sdl.WaitForGPUFences(host.dev, true, &host.fence, 1)
			st.stats.wait_us += u32((host_now() - t0) * 1000)
			probe.wait_us += u64((host_now() - t0) * 1000)
			sched_waited(host_now() - t0)
			sdl.ReleaseGPUFence(host.dev, host.fence)
			host.fence = nil
		}
		host.cmd = sdl.AcquireGPUCommandBuffer(host.dev)
	}
	return host.cmd
}

@(private = "file")
stage :: proc(data: []u8) -> u32 {
	at := len(host.staging)
	// Texture rows from the transfer buffer must start 4-byte aligned on Metal.
	pad := (4 - at % 4) % 4

	need := at + pad + len(data)
	if need > cap(host.staging) do reserve(&host.staging, max(need, cap(host.staging) * 2, 1 << 20))
	non_zero_resize(&host.staging, need)
	copy(host.staging[at + pad:], data)
	return u32(at + pad)
}

@(private = "file")
stage_texture :: proc(tex: ^sdl.GPUTexture, x, y, w, h: u32, data: []u8, level: u32 = 0) {
	at := stage(data)
	append(&host.uploads, Upload{tex = tex, x = x, y = y, w = w, h = h, at = at, size = u32(len(data)), level = level})
}

@(private = "file")
stage_buffer :: proc(buf: ^sdl.GPUBuffer, dst: u32, data: []u8, cycle: bool) {
	at := stage(data)
	append(&host.uploads, Upload{buf = buf, at = at, size = u32(len(data)), dst = dst, cycle = cycle})
}

// Sends what was staged in one copy pass, before the pass that needs it.
@(private = "file")
flush_uploads :: proc() {
	prof.zone("uploads")
	if len(host.uploads) == 0 {
		return
	}

	cmd := ensure_cmd()
	need := len(host.staging)
	gpu_direct_end()

	if need > 0 && need > host.transfer_cap {
		if host.transfer != nil {
			sdl.ReleaseGPUTransferBuffer(host.dev, host.transfer)
		}
		host.transfer_cap = max(need, host.transfer_cap * 2, 4 << 20)
		host.transfer = sdl.CreateGPUTransferBuffer(host.dev, {usage = .UPLOAD, size = u32(host.transfer_cap)})
	}

	if need > 0 {
		sched_unit_begin(.Stage)
		mapped := ([^]u8)(sdl.MapGPUTransferBuffer(host.dev, host.transfer, true))
		mem.copy(mapped, raw_data(host.staging), need)
		sdl.UnmapGPUTransferBuffer(host.dev, host.transfer)
		sched_unit_end(need >> 16)
	}

	cp := sdl.BeginGPUCopyPass(cmd)

	for u in host.uploads {
		if u.tex != nil {
			sdl.UploadToGPUTexture(
				cp,
				{transfer_buffer = host.transfer, offset = u.at, pixels_per_row = u.w, rows_per_layer = u.h},
				{texture = u.tex, mip_level = u.level, x = u.x, y = u.y, w = u.w, h = u.h, d = 1},
				false,
			)
		} else {
			sdl.UploadToGPUBuffer(cp, {u.direct ? host.direct : host.transfer, u.at}, {u.buf, u.dst, u.size}, u.cycle)
		}
	}

	sdl.EndGPUCopyPass(cp)

	host.direct_used = 0
	clear(&host.uploads)
	clear(&host.staging)
}

@(private = "file")
grow_buffer :: proc(buf: ^^sdl.GPUBuffer, cap: ^int, size: int, usage: sdl.GPUBufferUsageFlags) {
	if buf^ != nil && cap^ >= size {
		return
	}

	if buf^ != nil {
		append(&host.doomed_buffers, buf^)
	}

	cap^ = max(size, cap^ * 3 / 2, 1 << 16)
	buf^ = sdl.CreateGPUBuffer(host.dev, {usage = usage, size = u32(cap^)})
}

gpu_attrib :: proc(location: u32, format: Attrib_Format, offset: uintptr) {
	f: sdl.GPUVertexElementFormat
	switch format {
	case .Float32x4:
		f = .FLOAT4
	case .Unorm8x4:
		f = .UBYTE4_NORM
	case .Uint8x4:
		f = .UBYTE4
	case .Uint16x2:
		f = .USHORT2
	}

	append(
		&host.attribs,
		sdl.GPUVertexAttribute{location = location, buffer_slot = 0, format = f, offset = u32(offset)},
	)
}

gpu_create_pipeline :: proc(code: string, stride: i32, slots: i32) -> bool {
	shader :: proc(
		code: string,
		entry: cstring,
		stage: sdl.GPUShaderStage,
		samplers, uniforms, storage: u32,
	) -> ^sdl.GPUShader {
		return sdl.CreateGPUShader(
			host.dev,
			{
				code_size = len(code),
				code = raw_data(code),
				entrypoint = entry,
				format = SHADER_FORMAT,
				stage = stage,
				num_samplers = samplers,
				num_uniform_buffers = uniforms,
				num_storage_buffers = storage,
			},
		)
	}

	vs := shader(code, "vs", .VERTEX, 0, 1, 0)
	fs := shader(code, "fs", .FRAGMENT, u32(slots) + 1, 1, 2)

	if vs == nil || fs == nil {
		fmt.eprintln("renderer: shader:", sdl.GetError())
		return false
	}

	defer sdl.ReleaseGPUShader(host.dev, vs)
	defer sdl.ReleaseGPUShader(host.dev, fs)

	host.stride = u32(stride)
	vb := sdl.GPUVertexBufferDescription {
		slot       = 0,
		pitch      = u32(stride),
		input_rate = .INSTANCE,
	}

	make_pipeline :: proc(
		vs, fs: ^sdl.GPUShader,
		vb: ^sdl.GPUVertexBufferDescription,
		format: sdl.GPUTextureFormat,
		blend: bool,
	) -> ^sdl.GPUGraphicsPipeline {
		ct := sdl.GPUColorTargetDescription {
			format = format,
		}

		if blend {
			ct.blend_state = {
				src_color_blendfactor = .ONE,
				dst_color_blendfactor = .ONE_MINUS_SRC_ALPHA,
				color_blend_op        = .ADD,
				src_alpha_blendfactor = .ONE,
				dst_alpha_blendfactor = .ONE_MINUS_SRC_ALPHA,
				alpha_blend_op        = .ADD,
				enable_blend          = true,
			}
		}

		return sdl.CreateGPUGraphicsPipeline(
			host.dev,
			{
				vertex_shader = vs,
				fragment_shader = fs,
				vertex_input_state = {vb, 1, raw_data(host.attribs), u32(len(host.attribs))},
				primitive_type = .TRIANGLESTRIP,
				target_info = {color_target_descriptions = &ct, num_color_targets = 1},
			},
		)
	}

	host.pipeline = make_pipeline(vs, fs, &vb, host.format, true)
	host.atlas_pipeline = make_pipeline(vs, fs, &vb, .R8G8B8A8_UNORM, false)
	host.preview_pipeline = make_pipeline(vs, fs, &vb, .R8G8B8A8_UNORM, true)

	clear(&host.attribs)

	if host.pipeline == nil || host.atlas_pipeline == nil || host.preview_pipeline == nil {
		fmt.eprintln("renderer: pipeline:", sdl.GetError())
		return false
	}

	return true
}

@(private = "file")
new_handle :: proc(t: Host_Texture) -> u32 {
	if n := len(host.free_handles); n > 0 {
		h := host.free_handles[n - 1]
		pop(&host.free_handles)
		host.textures[h] = t
		host.tex_gens[h] += 1
		return h
	}

	append(&host.textures, t)
	append(&host.tex_gens, 1)
	return u32(len(host.textures) - 1)
}

gpu_texture_gen :: proc(texture: u32) -> u32 {
	return int(texture) < len(host.tex_gens) ? host.tex_gens[texture] : 0
}

gpu_texture_bump :: proc(texture: u32) {
	if int(texture) < len(host.tex_gens) do host.tex_gens[texture] += 1
}

gpu_buffer_upload :: proc(handle: ^u32, cap: ^int, data: rawptr, size: int) {
	if size <= 0 do return
	if handle^ == 0 {
		if n := len(host.free_buffers); n > 0 {
			handle^ = host.free_buffers[n - 1]
			pop(&host.free_buffers)
		} else {
			if len(host.buffers) == 0 do append(&host.buffers, nil)
			append(&host.buffers, nil)
			handle^ = u32(len(host.buffers) - 1)
		}
		cap^ = 0
	}
	buf := &host.buffers[handle^]
	if buf^ == nil || cap^ < size {
		if buf^ != nil do append(&host.doomed_buffers, buf^)
		cap^ = max(size, cap^ * 5 / 4, 16 << 10)
		buf^ = sdl.CreateGPUBuffer(host.dev, {usage = {.VERTEX}, size = u32(cap^)})
	}
	if !direct_stage(buf^, data, size) do stage_buffer(buf^, 0, ([^]u8)(data)[:size], true)
}

@(private = "file")
direct_stage :: proc(buf: ^sdl.GPUBuffer, data: rawptr, size: int) -> bool {
	if host.direct_map == nil {
		if host.direct_used > 0 do return false
		if host.direct == nil || host.direct_cap < size {
			if host.direct != nil do sdl.ReleaseGPUTransferBuffer(host.dev, host.direct)
			host.direct_cap = max(size, host.direct_cap, DIRECT_MIN)
			host.direct = sdl.CreateGPUTransferBuffer(host.dev, {usage = .UPLOAD, size = u32(host.direct_cap)})
		}
		host.direct_map = ([^]u8)(sdl.MapGPUTransferBuffer(host.dev, host.direct, true))
		host.direct_used = 0
		if host.direct_map == nil do return false
	}
	at := (host.direct_used + 3) &~ 3
	if at + size > host.direct_cap do return false
	mem.copy(host.direct_map[at:], data, size)
	host.direct_used = at + size
	append(&host.uploads, Upload{buf = buf, at = u32(at), size = u32(size), cycle = true, direct = true})
	return true
}

gpu_direct_end :: proc() {
	if host.direct_map == nil do return
	sdl.UnmapGPUTransferBuffer(host.dev, host.direct)
	host.direct_map = nil
}

gpu_buffer_free :: proc(handle: u32) {
	if handle == 0 || int(handle) >= len(host.buffers) do return
	if host.buffers[handle] != nil do append(&host.doomed_buffers, host.buffers[handle])
	host.buffers[handle] = nil
	append(&host.free_buffers, handle)
}

gpu_draw_buffer :: proc(handle: u32, cam: [4]f32, cmds: []Draw_Cmd) {
	if host.pass == nil || handle == 0 || int(handle) >= len(host.buffers) || host.buffers[handle] == nil do return
	vb := sdl.GPUBufferBinding{host.buffers[handle], 0}
	sdl.BindGPUVertexBuffers(host.pass, 0, &vb, 1)
	view := host.view
	view[4], view[5], view[6], view[7] = cam[0], cam[1], cam[2], cam[3]
	sdl.PushGPUVertexUniformData(host.cmd, 0, &view, size_of(view))
	for &cmd in cmds {
		gpu_draw(i32(cmd.first), i32(cmd.count), &cmd.textures[0], i32(cmd.used))
	}
	vb = {host.scene, 0}
	sdl.BindGPUVertexBuffers(host.pass, 0, &vb, 1)
	sdl.PushGPUVertexUniformData(host.cmd, 0, &host.view, size_of(host.view))
}

gpu_create_texture :: proc(w, h: i32, format: i32) -> u32 {
	tex := sdl.CreateGPUTexture(
		host.dev,
		{
			type = .D2,
			format = format == TEX_RGBA8 ? .R8G8B8A8_UNORM : .R8_UNORM,
			usage = {.SAMPLER, .COLOR_TARGET},
			width = u32(w),
			height = u32(h),
			layer_count_or_depth = 1,
			num_levels = 1,
		},
	)

	if tex == nil {
		return 0
	}

	return new_handle({tex, u32(w), u32(h), format})
}

host_image_texture :: proc(d: Decoded) -> u32 {
	tex := sdl.CreateGPUTexture(
		host.dev,
		{
			type = .D2,
			format = .R8G8B8A8_UNORM,
			usage = {.SAMPLER},
			width = u32(d.w),
			height = u32(d.h),
			layer_count_or_depth = 1,
			num_levels = u32(d.levels),
		},
	)

	if tex == nil {
		return 0
	}

	at := 0
	for i in 0 ..< u32(d.levels) {
		lw, lh := max(u32(d.w) >> i, 1), max(u32(d.h) >> i, 1)
		n := int(lw * lh * 4)
		stage_texture(tex, 0, 0, lw, lh, d.pixels[at:][:n], i)
		at += n
	}
	return new_handle({tex, u32(d.w), u32(d.h), TEX_RGBA8})
}

gpu_texture_upload :: proc(texture: u32, x, y, w, h: i32, format: i32, data: rawptr, size: int) {
	if texture == 0 || int(texture) >= len(host.textures) || host.textures[texture].tex == nil {
		return
	}

	bytes := int(w) * int(h) * (format == TEX_RGBA8 ? 4 : 1)
	stage_texture(host.textures[texture].tex, u32(x), u32(y), u32(w), u32(h), ([^]u8)(data)[:bytes])
}

gpu_delete_texture :: proc(texture: u32) {
	if texture == 0 || int(texture) >= len(host.textures) || host.textures[texture].tex == nil {
		return
	}

	append(&host.doomed, host.textures[texture].tex)
	host.textures[texture] = {}
	host.tex_gens[texture] += 1
	append(&host.free_handles, texture)
	resources_changed()
}

@(private = "file")
texture_of :: proc(handle: u32) -> ^sdl.GPUTexture {
	if handle == 0 || int(handle) >= len(host.textures) || host.textures[handle].tex == nil {
		return host.empty
	}
	return host.textures[handle].tex
}

gpu_begin_frame :: proc(w, h: i32, r, g, b, a: f32) {
	ensure_cmd()
	host.frame_w, host.frame_h = u32(max(w, 1)), u32(max(h, 1))
	host.clear = {r, g, b, a}
	host.cleared = false

	if host.target == nil || host.target_w != host.frame_w || host.target_h != host.frame_h {
		if host.target != nil {
			append(&host.doomed, host.target)
		}
		host.target_w, host.target_h = host.frame_w, host.frame_h

		host.target = sdl.CreateGPUTexture(
			host.dev,
			{
				type = .D2,
				format = host.format,
				usage = {.COLOR_TARGET, .SAMPLER},
				width = host.target_w,
				height = host.target_h,
				layer_count_or_depth = 1,
				num_levels = 1,
			},
		)
	}
}

@(private = "file")
bind_common :: proc(pass: ^sdl.GPURenderPass, w, h: f32, cam := [4]f32{1, 0, 0, 0}) {
	cmd := host.cmd
	host.view = [8]f32{w, h, 0, 0, cam[0], cam[1], cam[2], cam[3]}
	sdl.PushGPUVertexUniformData(cmd, 0, &host.view, size_of(host.view))
	sizes := [4]u32{}
	sdl.PushGPUFragmentUniformData(cmd, 0, &sizes, size_of(sizes))
	sdl.SetGPUViewport(pass, {0, 0, w, h, 0, 1})

	storage := [2]^sdl.GPUBuffer {
		host.storage[0] != nil ? host.storage[0] : host.empty_storage,
		host.storage[1] != nil ? host.storage[1] : host.empty_storage,
	}

	sdl.BindGPUFragmentStorageBuffers(pass, 0, &storage[0], 2)
}

gpu_pass_begin :: proc(w, h: f32, ramp: u32, instances: rawptr, size: int, cam := [4]f32{1, 0, 0, 0}) {
	if host.pipeline == nil || host.target == nil {
		return
	}

	buf := host.scene
	if instances != nil {
		grow_buffer(&host.instances, &host.instances_cap, size, {.VERTEX})
		stage_buffer(host.instances, 0, ([^]u8)(instances)[:size], true)
		buf = host.instances
	}
	flush_uploads()
	if buf == nil {
		return
	}
	prof.zone("pass begin")

	ct := sdl.GPUColorTargetInfo {
		texture     = host.target,
		load_op     = host.cleared ? .LOAD : .CLEAR,
		store_op    = .STORE,
		clear_color = host.clear,
	}

	host.cleared = true
	host.pass = sdl.BeginGPURenderPass(host.cmd, &ct, 1, nil)
	sdl.BindGPUGraphicsPipeline(host.pass, host.pipeline)
	vb := sdl.GPUBufferBinding{buf, 0}
	sdl.BindGPUVertexBuffers(host.pass, 0, &vb, 1)
	bind_common(host.pass, min(w, f32(host.target_w)), min(h, f32(host.target_h)), cam)
	host.ramp = ramp
}

gpu_preview_upload :: proc(instances: rawptr, size: int) {
	grow_buffer(&host.preview_instances, &host.preview_cap, size, {.VERTEX})
	stage_buffer(host.preview_instances, 0, ([^]u8)(instances)[:size], true)
	flush_uploads()
}

gpu_preview_begin :: proc(texture: u32, clear: bool) {
	if texture == 0 || int(texture) >= len(host.textures) || host.textures[texture].tex == nil {
		return
	}

	t := host.textures[texture]
	ct := sdl.GPUColorTargetInfo {
		texture  = t.tex,
		load_op  = clear ? .CLEAR : .LOAD,
		store_op = .STORE,
	}

	host.pass = sdl.BeginGPURenderPass(ensure_cmd(), &ct, 1, nil)
	sdl.BindGPUGraphicsPipeline(host.pass, host.preview_pipeline)
	vb := sdl.GPUBufferBinding{host.preview_instances, 0}
	sdl.BindGPUVertexBuffers(host.pass, 0, &vb, 1)
	bind_common(host.pass, f32(t.w), f32(t.h))
	host.ramp = st.ramps.texture
}

gpu_preview_fill :: proc(first, count: i32) {
	if host.pass == nil do return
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
	stage_buffer(host.scene, 0, ([^]u8)(instances)[:size], true)
}

gpu_draw :: proc(first, count: i32, textures: [^]u32, n: i32) {
	if host.pass == nil {
		return
	}

	bindings: [TEX_SLOTS + 1]sdl.GPUTextureSamplerBinding
	bindings[0] = {texture_of(host.ramp), host.sampler}

	for i in 0 ..< TEX_SLOTS {
		bindings[i + 1] = {i < int(n) ? texture_of(textures[i]) : host.empty, host.sampler}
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
	if texture == 0 ||
	   int(texture) >= len(host.textures) ||
	   host.textures[texture].tex == nil ||
	   host.atlas_pipeline == nil {
		return
	}

	t := host.textures[texture]
	grow_buffer(&host.atlas_instances, &host.atlas_cap, size, {.VERTEX})
	stage_buffer(host.atlas_instances, 0, ([^]u8)(instances)[:size], true)
	flush_uploads()

	ct := sdl.GPUColorTargetInfo {
		texture  = t.tex,
		load_op  = .LOAD,
		store_op = .STORE,
	}

	pass := sdl.BeginGPURenderPass(host.cmd, &ct, 1, nil)
	sdl.BindGPUGraphicsPipeline(pass, host.atlas_pipeline)
	vb := sdl.GPUBufferBinding{host.atlas_instances, 0}
	sdl.BindGPUVertexBuffers(pass, 0, &vb, 1)
	bind_common(pass, f32(t.w), f32(t.h))

	bindings: [TEX_SLOTS + 1]sdl.GPUTextureSamplerBinding
	for &b in bindings {
		b = {host.empty, host.sampler}
	}

	sdl.BindGPUFragmentSamplers(pass, 0, &bindings[0], len(bindings))
	sdl.DrawGPUPrimitives(pass, 4, u32(count), 0, 0)
	sdl.EndGPURenderPass(pass)
}

gpu_storage_upload :: proc(which: i32, offset: int, data: rawptr, size: int, capacity: int) {
	if which < 0 || which > 1 {
		return
	}

	buf := &host.storage[which]
	if buf^ == nil || host.storage_cap[which] < capacity {
		if buf^ != nil {
			append(&host.doomed_buffers, buf^)
		}
		buf^ = sdl.CreateGPUBuffer(host.dev, {usage = {.GRAPHICS_STORAGE_READ}, size = u32((capacity + 3) / 4 * 4)})
		host.storage_cap[which] = capacity
	}

	stage_buffer(buf^, u32(offset), ([^]u8)(data)[:size], false)
}

gpu_end_frame :: proc() {
	prof.zone("gpu end frame")
	cmd := ensure_cmd()
	flush_uploads()
	if !host.cleared && host.target != nil {
		ct := sdl.GPUColorTargetInfo {
			texture     = host.target,
			load_op     = .CLEAR,
			store_op    = .STORE,
			clear_color = host.clear,
		}
		sdl.EndGPURenderPass(sdl.BeginGPURenderPass(cmd, &ct, 1, nil))
		host.cleared = true
	}

	download: ^sdl.GPUTransferBuffer
	w, h := host.frame_w, host.frame_h

	if host.capture && host.target != nil {
		download = sdl.CreateGPUTransferBuffer(host.dev, {usage = .DOWNLOAD, size = w * h * 4})
		cp := sdl.BeginGPUCopyPass(cmd)
		sdl.DownloadFromGPUTexture(
			cp,
			{texture = host.target, w = w, h = h, d = 1},
			{transfer_buffer = download, pixels_per_row = w, rows_per_layer = h},
		)
		sdl.EndGPUCopyPass(cp)
	}

	if host.present && !host.hidden && host.target != nil {
		swap: ^sdl.GPUTexture
		sw, sh: u32
		t0 := host_now()
		acquired: bool
		{
			prof.zone("swapchain wait")
			acquired = sdl.WaitAndAcquireGPUSwapchainTexture(cmd, host.window, &swap, &sw, &sh)
		}
		st.stats.wait_us += u32((host_now() - t0) * 1000)
		probe.wait_us += u64((host_now() - t0) * 1000)
		sched_waited(host_now() - t0)
		if acquired && swap != nil {
			prof.zone("blit")
			host.swap_w, host.swap_h = sw, sh
			bw, bh := min(sw, w), min(sh, h)
			sdl.BlitGPUTexture(
				cmd,
				{
					source = {texture = host.target, w = bw, h = bh},
					destination = {texture = swap, w = bw, h = bh},
					load_op = .CLEAR,
					clear_color = host.clear,
				},
			)
		}
	}

	{
		prof.zone("video blit")
		video_blit(cmd)
	}
	host.cmd = nil
	if download != nil {
		fence := sdl.SubmitGPUCommandBufferAndAcquireFence(cmd)
		_ = sdl.WaitForGPUFences(host.dev, true, &fence, 1)
		sdl.ReleaseGPUFence(host.dev, fence)

		px := ([^]u8)(sdl.MapGPUTransferBuffer(host.dev, download, false))
		host.pixels = make([]u8, w * h * 4, ar.reset(&host.pixels_arena))
		copy(host.pixels, px[:w * h * 4])
		sdl.UnmapGPUTransferBuffer(host.dev, download)
		sdl.ReleaseGPUTransferBuffer(host.dev, download)

		host.pixels_w, host.pixels_h = w, h
		// The target is BGRA and premultiplied; captures are straight RGBA.
		bgra := host.format == .B8G8R8A8_UNORM

		for i := 0; i < len(host.pixels); i += 4 {
			p := host.pixels[i:][:4]
			if bgra {
				p[0], p[2] = p[2], p[0]
			}

			if a := u32(p[3]); a > 0 && a < 255 {
				p[0] = u8(min(u32(p[0]) * 255 / a, 255))
				p[1] = u8(min(u32(p[1]) * 255 / a, 255))
				p[2] = u8(min(u32(p[2]) * 255 / a, 255))
			}
		}
		host.capture = false
	} else if host.hidden || !host.present {
		// With no swapchain to wait on, a frame waits for the one before.
		host.fence = sdl.SubmitGPUCommandBufferAndAcquireFence(cmd)
	} else {
		prof.zone("submit")
		t := host_now()
		_ = sdl.SubmitGPUCommandBuffer(cmd)
		sched_waited(host_now() - t)
	}

	prof.zone("release")
	for t in host.doomed {
		sdl.ReleaseGPUTexture(host.dev, t)
	}
	clear(&host.doomed)

	for b in host.doomed_buffers {
		sdl.ReleaseGPUBuffer(host.dev, b)
	}
	clear(&host.doomed_buffers)
}

// Font and image requests are answered between frames, as the browser answered them later.
host_font_load :: proc(style: i32, family: string, weight: i32, italic: b32) {
	append(&host.font_requests, Font_Request{style, strings.clone(family, requests_alloc()), weight, bool(italic)})
}

host_font_file :: proc(file: i32) {
	append(&host.file_requests, file)
}

host_image_load :: proc(image: i32, ticket: u32, url: string, max_px: i32) {
	append(&host.image_requests, Image_Request{image, ticket, strings.clone(url, requests_alloc()), max_px})
}

host_font_id :: proc(key: string) -> i32 {
	if id, ok := host.file_keys[key]; ok do return id
	if host.font_bytes == nil do return -1
	bytes := host.font_bytes(key)
	if len(bytes) == 0 do return -1
	id := i32(len(host.files))
	append(&host.files, bytes)
	host.file_keys[strings.clone(key, runtime.heap_allocator())] = id
	return id
}

requests_alloc :: proc() -> mem.Allocator {
	return virtual.arena_allocator(&host.requests_mem[host.requests_at])
}

// Answers what the renderer asked for since the last call. Returns whether anything arrived.
host_poll :: proc() -> bool {
	// Answering a request can make more, which go to the other arena.
	host.requests_at = 1 - host.requests_at
	ar.reset(&host.requests_mem[host.requests_at])
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	any := false

	for len(host.font_requests) > 0 || len(host.file_requests) > 0 {
		for i := 0; i < len(host.font_requests); i += 1 {
			r := host.font_requests[i]
			any = true
			words := make([dynamic]u32, context.temp_allocator)
			if strings.equal_fold(r.family, "Noto Color Emoji") {
				append(&words, 0, 0, 1, FONT_EMOJI, 0)
			} else if strings.equal_fold(r.family, "Funnel Display") {
				wght := transmute(u32)f32(clamp(r.weight, 300, 800))
				append(&words, r.italic ? 1 : 0, wght, 3, FONT_FUNNEL, 0, FONT_UPRIGHT, 0, FONT_EMOJI, 0)
			} else if host.font_source != nil &&
			   !strings.equal_fold(r.family, "Inter") &&
			   !strings.equal_fold(r.family, DEFAULT_FAMILY) {
				key, synth, ok := host.font_source(r.family, r.weight, r.italic)
				file := ok ? host_font_id(key) : -1
				if file >= 0 {
					wght := transmute(u32)f32(clamp(r.weight, 1, 1000))
					fallback: u32 = r.italic ? FONT_ITALIC : FONT_UPRIGHT
					append(&words, synth ? 1 : 0, wght, 3, u32(file), 0, fallback, 0, FONT_EMOJI, 0)
				}
			} else {
				wght := transmute(u32)f32(clamp(r.weight, 100, 900))
				append(&words, 0, wght, 2, r.italic ? FONT_ITALIC : FONT_UPRIGHT, 0, FONT_EMOJI, 0)
			}

			on_font_style(int(r.style), words[:])
		}
		clear(&host.font_requests)

		for i := 0; i < len(host.file_requests); i += 1 {
			f := host.file_requests[i]
			any = true
			if f >= 0 && int(f) < len(host.files) && host.files[f] != nil {
				on_font_file(int(f), raw_data(host.files[f]), len(host.files[f]))
			} else {
				on_font_file(int(f), nil, 0)
			}
		}
		clear(&host.file_requests)
	}

	for i := 0; i < len(host.image_requests); i += 1 {
		r := host.image_requests[i]
		any = true
		decode_submit(r.image, r.ticket, strings.clone(r.url, runtime.heap_allocator()), r.max_px)
	}

	for sched_room(.Image, decode_next_weight()) {
		d, ok := decode_take_one()
		if !ok do break
		any = true
		sched_unit_begin(.Image)
		texture: u32
		if d.pixels != nil {
			texture = host_image_texture(d)
			delete(d.pixels, runtime.heap_allocator())
		}
		on_image_loaded(int(d.image), d.ticket, texture, d.w, d.h)
		sched_unit_end(decoded_weight(d))
	}

	clear(&host.image_requests)
	if any {
		layout_dirty_frames()
	}
	return any
}
