#+build darwin
#+private
package dui

import "base:intrinsics"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:sync"
import NS "core:sys/darwin/Foundation"
import objc "core:sys/darwin/ObjectiveC"
import sdl "libs/sdl3"

// The renderer on Metal. Frames write instances and upload data into shared memory the GPU reads
// in place, and textures get their pixels from a draw instead of a blit: Apple's driver holds
// some 100 MB for seconds after any blit or copy.

foreign import metal_lib "system:Metal.framework"
foreign import objc_lib "system:objc"

foreign metal_lib {
	MTLCreateSystemDefaultDevice :: proc "c" () -> ^Mtl_Device ---
}


foreign objc_lib {
	objc_autoreleasePoolPush :: proc "c" () -> rawptr ---
	objc_autoreleasePoolPop :: proc "c" (pool: rawptr) ---
}

SHADER_SOURCE :: #load("gpu.metal", string)

// Frames the GPU may still be drawing while the next is recorded.
MAX_IN_FLIGHT :: 2
// Where the instances go: gpu.metal takes the view uniform at buffer 0.
INSTANCE_BUFFER :: 14

Obj :: ^NS.Object
UInt :: NS.UInteger

msg :: intrinsics.objc_send

Gpu_Fence :: ^Mtl_Command_Buffer
Readback_Buffer :: ^Mtl_Buffer

Gpu_Texture :: struct {
	texture:      ^Mtl_Texture,
	w, h:         u32,
	format:       i32,
	shared:       bool,
	bound_serial: u64,
}

Upload :: struct {
	texture:    ^Mtl_Texture,
	format:     Mtl_Pixel_Format,
	x, y, w, h: u32,
	at:         u32,
	level:      u32,
}

Pass_Info :: struct {
	texture:     ^Mtl_Texture,
	replace:     bool,
	bound_fast:  bool,
	vertex:      ^Mtl_Buffer,
	offset:      u32,
	fast_vertex: ^Mtl_Buffer,
	fast_offset: u32,
	view:        [8]f32,
	// What the pass's instances read: dui's gradient ramp and glyph curves, or the app's (Pass_Own).
	ramp:        u32,
	storage:     [2]^Mtl_Buffer,
	// Where draws land, in the target's pixels; empty: the whole target.
	scissor:     [4]f32,
	// The pass's corner of its texture that it clears, draws and stores; zero: all of it.
	area:        [2]u32,
}

// Shared memory a command buffer writes into as it is recorded: instances or upload data. It
// goes back to the pool when another command buffer starts, and is reused once its own is done.
Lease :: struct {
	buffer: ^Mtl_Buffer,
	size:   int,
	used:   int,
	serial: u64,
}

// An app's buffer kept across frames. A rewrite while frames in flight still draw from it goes to
// another copy.
Kept_Buffer :: struct {
	copies:  [MAX_IN_FLIGHT + 1]^Mtl_Buffer,
	current: int,
	size:    int,
}

Attrib :: struct {
	location: u32,
	format:   Attrib_Format,
	offset:   u32,
}

Doomed :: struct {
	object: Obj,
	serial: u64,
}

In_Flight :: struct {
	command_buffer: ^Mtl_Command_Buffer,
	serial:         u64,
}

MAX_DRAWABLE_SLOTS :: 4
MAX_DAMAGE_HISTORY :: 4

Drawable_Slot :: struct {
	texture: ^Mtl_Texture,
	w, h:    u32,
	epoch:   u64,
}

Damage_Record :: struct {
	epoch: u64,
	rect:  [4]f32, // x0, y0, x1, y1 in device px
}

Gpu_Backend :: struct {
	device:                ^Mtl_Device,
	queue:                 Obj,
	metal_view:            sdl.MetalView,
	layer:                 Obj,
	format:                Mtl_Pixel_Format,
	pipeline:              Obj,
	// The same shader without blending: what it draws replaces what it covers.
	pipeline_replace:      Obj,
	fast_pipeline:         Obj,
	fast_pipeline_replace: Obj,
	attribs:               [dynamic]Attrib,
	// Draw texture uploads (R8, RGBA8, the target format), copy a frame to the window, read
	// textures back.
	utility:               Obj,
	upload_pipelines:      [3]Obj,
	present_pipeline:      Obj,
	// Draws a texture 1:1 over what is there (gpu_copy_texture).
	copy_pipeline:         Obj,
	download_pipeline:     Obj,
	// Kept from one texture_read into the caller's buffer to the next.
	read_buffer:           ^Mtl_Buffer,
	sampler:               Obj,
	buffers:               [dynamic]Kept_Buffer,
	free_buffers:          [dynamic]u32,
	doomed:                [dynamic]Doomed,
	// The last command buffer each storage or kept buffer was bound in.
	bound:                 map[^Mtl_Buffer]u64,
	empty:                 ^Mtl_Texture,
	empty_storage:         ^Mtl_Buffer,
	uploads:               [dynamic]Upload,
	leases:                [dynamic]Lease,
	instance_lease:        Lease,
	fast_lease:            Lease,
	upload_lease:          Lease,
	command_buffer:        ^Mtl_Command_Buffer,
	pass:                  Obj,
	pass_info:             Pass_Info,
	pass_stack:            [dynamic]Pass_Info,
	// pass_info's pass was closed under a layer and not reopened, as another pass follows.
	parked:                bool,
	// The command buffer being recorded; those before it went to the GPU, and every one up to
	// `completed` is done.
	serial:                u64,
	completed:             u64,
	in_flight:             [dynamic]In_Flight,
	fence:                 Gpu_Fence,
	readback_fence:        Gpu_Fence,
	unified_memory:        bool,
	pass_desc:             Obj,
	// Direct-to-CAMetalLayer rendering: skips offscreen main.texture + present_texture pass.
	direct_frame:          bool,
	frame_drawable:        Obj,
	frame_tex:             ^Mtl_Texture,
	layer_has_drawables:   bool,
	layer_trimmed:         bool,
	layer_transaction:     bool,
	drawable_slots:        [MAX_DRAWABLE_SLOTS]Drawable_Slot,
	drawable_slot_count:   int,
	damage_history:        [MAX_DAMAGE_HISTORY]Damage_Record,
	damage_epoch:          u64,
}

Mtl_Region :: struct {
	ox, oy, oz: UInt,
	w, h, d:    UInt,
}

Mtl_Clear_Color :: struct {
	r, g, b, a: f64,
}

Mtl_Viewport :: struct {
	x, y, w, h, near, far: f64,
}

Mtl_Scissor :: struct {
	x, y, w, h: UInt,
}

Mtl_Size :: struct {
	w, h, d: UInt,
}

Ns_Range :: struct {
	location, length: UInt,
}

UTILITY_MSL :: `#include <metal_stdlib>
using namespace metal;

struct Region {
	uint offset;
	uint width;
	uint bytes;
	uint swap;
	float2 origin;
};

vertex float4 quad_vs(uint id [[vertex_id]]) {
	float2 p = float2(id & 1, id >> 1);
	return float4(p.x * 2 - 1, 1 - p.y * 2, 0, 1);
}

fragment float4 upload_fs(float4 pos [[position]], constant Region& r [[buffer(0)]], device const uint* data [[buffer(1)]]) {
	uint2 p = uint2(pos.xy - r.origin);
	uint i = p.y * r.width + p.x;
	if (r.bytes == 4) {
		float4 c = unpack_unorm4x8_to_float(data[r.offset / 4 + i]);
		return r.swap != 0 ? c.zyxw : c;
	}
	uint at = r.offset + i;
	return float4(float((data[at / 4] >> ((at % 4) * 8)) & 255) / 255.0, 0, 0, 1);
}

fragment float4 present_fs(float4 pos [[position]], texture2d<float> source [[texture(0)]]) {
	return source.read(uint2(pos.xy));
}

fragment float4 copy_fs(float4 pos [[position]], texture2d<float> source [[texture(0)]], constant float4& at [[buffer(3)]]) {
	return source.read(uint2(pos.xy - at.xy)) * at.z;
}

kernel void download(texture2d<float> source [[texture(0)]], device uint* out [[buffer(0)]], constant uint4& r [[buffer(1)]], uint2 p [[thread_position_in_grid]]) {
	if (p.x >= r.z || p.y >= r.w) return;
	out[p.y * r.z + p.x] = pack_float_to_unorm4x8(source.read(p + r.xy));
}

struct Fast_View {
	float4 size;
	float4 cam;
};

struct Fast_Quad {
	float4 rect;
	float4 clip;
	float4 uv;
	uchar4 color0;
	uchar4 color1;
	float extra;
	uchar4 meta;
};

struct Fast_Out {
	float4 position [[position]];
	float2 pos;
	uint iid [[flat]];
};

vertex Fast_Out fast_vs(
	uint vid [[vertex_id]],
	uint iid [[instance_id]],
	constant Fast_View& vp [[buffer(0)]],
	device const Fast_Quad* quads [[buffer(2)]]
) {
	Fast_Quad q = quads[iid];
	float2 corner = float2(float(vid & 1u), float(vid >> 1u));
	float pad = (q.meta.x == 1u) ? 1.0f : 0.0f;
	float2 lo = max(q.rect.xy - pad, q.clip.xy);
	float2 hi = max(min(q.rect.xy + q.rect.zw + pad, q.clip.xy + q.clip.zw), lo);
	float2 pos = mix(lo, hi, corner);
	float2 screen = pos;
	if (any(vp.cam.xyz != float3(1.0f, 0.0f, 0.0f))) {
		screen = pos * vp.cam.x + vp.cam.yz;
	}
	float2 ndc = screen / vp.size.xy * 2.0f - 1.0f;
	Fast_Out o;
	o.position = float4(ndc.x, -ndc.y, 0.0f, 1.0f);
	o.pos = pos;
	o.iid = iid;
	return o;
}

fragment float4 fast_fs(
	Fast_Out v [[stage_in]],
	device const Fast_Quad* quads [[buffer(4)]],
	sampler smp [[sampler(0)]],
	array<texture2d<float, access::sample>, 15> slots [[texture(1)]]
) {
	Fast_Quad q = quads[v.iid];
	float4 c0 = float4(q.color0) * (1.0f / 255.0f);
	float4 color;
	if (q.meta.x == 0u) {
		float2 uv = mix(q.uv.xy, q.uv.zw, (v.pos - q.rect.xy) / q.rect.zw);
		float a = slots[q.meta.y].sample(smp, uv, gradient2d(dfdx(uv), dfdy(uv))).r;
		if (a == 0.0f) return float4(0.0f);
		if (q.extra > 1.0f) {
			a = clamp((a - 0.5f) * q.extra + 0.5f, 0.0f, 1.0f);
		}
		float4 pm = float4(c0.rgb * c0.a, c0.a);
		if ((q.meta.z & 2u) != 0u || a >= 1.0f) {
			color = pm * a;
		} else {
			float lum = dot(c0.rgb, float3(0.2126f, 0.7152f, 0.0722f));
			color = pm * pow(a, 1.0f - 0.45f * lum);
		}
	} else {
		float2 hs = q.rect.zw * 0.5f;
		float2 p = v.pos - (q.rect.xy + hs);
		float rad = min(q.uv.x, min(hs.x, hs.y));
		float2 qq = abs(p) - hs + rad;
		float d = min(max(qq.x, qq.y), 0.0f) + length(max(qq, float2(0.0f))) - rad;
		float cov = clamp(0.5f - d, 0.0f, 1.0f);
		color = ((q.meta.z & 1u) != 0u) ? (float4(c0.rgb * c0.a, c0.a) * cov) : float4(0.0f);
		float sw = q.uv.y;
		if (sw > 0.0f) {
			float s = clamp(cov - clamp(0.5f - (d + sw), 0.0f, 1.0f), 0.0f, 1.0f);
			float4 c1 = float4(q.color1) * (1.0f / 255.0f);
			float4 st = float4(c1.rgb * c1.a, c1.a) * s;
			color = st + color * (1.0f - st.a);
		}
	}
	if (q.clip.z < 1e8f) {
		float2 ch = q.clip.zw * 0.5f;
		float2 cp = abs(v.pos - (q.clip.xy + ch)) - ch;
		float cd = min(max(cp.x, cp.y), 0.0f) + length(max(cp, float2(0.0f)));
		color *= clamp(0.5f - cd, 0.0f, 1.0f);
	}
	return color;
}
`

Upload_Region :: struct {
	offset, width, bytes, swap: u32,
	origin:                     [2]f32,
	_:                          [2]f32,
}

class :: proc(name: cstring) -> Obj {
	return (Obj)(objc.objc_lookUpClass(name))
}

make_object :: proc(name: cstring) -> Obj {
	return msg(Obj, class(name), "new")
}

release :: proc(object: ^$T) {
	if object != nil do msg(nil, object, "release")
}

ns_string :: proc(text: string) -> ^NS.String {
	return NS.String.alloc()->initWithOdinString(text)
}

ns_error :: proc(error: Obj) -> string {
	if error == nil do return ""
	description := msg(^NS.String, error, "localizedDescription")
	return description->odinString() if description != nil else ""
}

new_buffer :: proc(renderer: ^Renderer, size: int) -> ^Mtl_Buffer {
	return msg(
		^Mtl_Buffer,
		renderer.device,
		"newBufferWithLength:options:",
		UInt(max(size, 16)),
		UInt(0),
	)
}

contents :: proc(buffer: ^Mtl_Buffer) -> [^]u8 {
	return msg([^]u8, buffer, "contents")
}

// A texture the shader samples and draws write into; its pixels stay on the GPU.
new_texture :: proc(
	renderer: ^Renderer,
	format: Mtl_Pixel_Format,
	w, h: u32,
	levels: u32 = 1,
) -> ^Mtl_Texture {
	if w == 0 || h == 0 || w > 16384 || h > 16384 do return nil

	descriptor := make_object("MTLTextureDescriptor")
	defer release(descriptor)
	msg(nil, descriptor, "setTextureType:", UInt(2))
	msg(nil, descriptor, "setPixelFormat:", UInt(format))
	msg(nil, descriptor, "setWidth:", UInt(w))
	msg(nil, descriptor, "setHeight:", UInt(h))
	msg(nil, descriptor, "setMipmapLevelCount:", UInt(levels))
	msg(nil, descriptor, "setUsage:", UInt(1 | 4))
	msg(nil, descriptor, "setStorageMode:", UInt(2))
	return msg(^Mtl_Texture, renderer.device, "newTextureWithDescriptor:", descriptor)
}

// A sampled-only texture: Shared on unified-memory GPUs (Apple Silicon) so CPU uploads go straight
// through replaceRegion with zero staging buffers and zero upload pass. It can be drawn to for the
// uploads that come while the GPU still reads it.
new_sampled_texture :: proc(
	renderer: ^Renderer,
	format: Mtl_Pixel_Format,
	w, h: u32,
	levels: u32 = 1,
) -> (
	^Mtl_Texture,
	bool,
) {
	if !renderer.unified_memory {
		return new_texture(renderer, format, w, h, levels), false
	}
	if w == 0 || h == 0 || w > 16384 || h > 16384 do return nil, false

	descriptor := make_object("MTLTextureDescriptor")
	defer release(descriptor)
	msg(nil, descriptor, "setTextureType:", UInt(2))
	msg(nil, descriptor, "setPixelFormat:", UInt(format))
	msg(nil, descriptor, "setWidth:", UInt(w))
	msg(nil, descriptor, "setHeight:", UInt(h))
	msg(nil, descriptor, "setMipmapLevelCount:", UInt(levels))
	msg(nil, descriptor, "setUsage:", UInt(1 | 4))
	msg(nil, descriptor, "setStorageMode:", UInt(0))
	return msg(^Mtl_Texture, renderer.device, "newTextureWithDescriptor:", descriptor), true
}

@(private = "file")
upload_shared_texture :: proc(
	renderer: ^Renderer,
	tex: ^Gpu_Texture,
	x, y, w, h: u32,
	bpp: int,
	data: rawptr,
	level: u32 = 0,
) {
	if tex.texture == nil || w == 0 || h == 0 do return
	if tex.bound_serial > renderer.completed {
		poll_completed(renderer)
		for tex.bound_serial > renderer.completed && len(renderer.in_flight) > 0 {
			wait_oldest(renderer)
		}
	}
	region := Mtl_Region{UInt(x), UInt(y), 0, UInt(w), UInt(h), 1}
	msg(
		nil,
		tex.texture,
		"replaceRegion:mipmapLevel:withBytes:bytesPerRow:",
		region,
		UInt(level),
		data,
		UInt(int(w) * bpp),
	)
}

doom :: proc(renderer: ^Renderer, object: ^$T) {
	if object != nil do append(&renderer.doomed, Doomed{(Obj)(object), renderer.serial})
}

in_use :: proc(renderer: ^Renderer, buffer: ^Mtl_Buffer) -> bool {
	return renderer.bound[buffer] > renderer.completed
}

// Notes the command buffers the GPU finished.
poll_completed :: proc(renderer: ^Renderer) {
	for len(renderer.in_flight) > 0 {
		oldest := renderer.in_flight[0]
		if msg(UInt, oldest.command_buffer, "status") < 4 do break

		started := msg(f64, oldest.command_buffer, "GPUStartTime")
		ended := msg(f64, oldest.command_buffer, "GPUEndTime")
		renderer.sched.gpu_ms += max(ended - started, 0) * 1000

		renderer.completed = oldest.serial
		release(oldest.command_buffer)
		ordered_remove(&renderer.in_flight, 0)
	}
}

wait_oldest :: proc(renderer: ^Renderer) {
	if len(renderer.in_flight) == 0 do return

	wait_start := real_ms()
	msg(nil, renderer.in_flight[0].command_buffer, "waitUntilCompleted")
	renderer.sched.waited += real_ms() - wait_start
	poll_completed(renderer)
}

wait_idle :: proc(renderer: ^Renderer) {
	for len(renderer.in_flight) > 0 {
		wait_oldest(renderer)
	}
}

gpu_device_init :: proc(
	renderer: ^Renderer,
	device: ^Mtl_Device,
	window: ^sdl.Window,
	format: Mtl_Pixel_Format,
) {
	renderer.device = device
	renderer.window = window
	renderer.format = format
	renderer.serial = 1
	renderer.unified_memory = bool(msg(NS.BOOL, device, "hasUnifiedMemory"))
	renderer.pass_desc = make_object("MTLRenderPassDescriptor")
	renderer.textures = make([dynamic]Gpu_Texture, 1, 64)
	renderer.texture_gens = make([dynamic]u32, 1, 64)
	// Made now, with the allocator the renderer was made with: freeing a texture or buffer later
	// may run under a short-lived one.
	renderer.free_handles = make([dynamic]u32, 0, 16)
	renderer.free_buffers = make([dynamic]u32, 0, 16)
	renderer.queue = msg(Obj, device, "newCommandQueue")

	// Without a layer, frames are painted into the main texture and never shown.
	if window != nil && !windowless {
		renderer.metal_view = sdl.Metal_CreateView(window)
		renderer.layer = (Obj)(sdl.Metal_GetLayer(renderer.metal_view))
	}
	layer_setup(renderer)

	sampler_info := make_object("MTLSamplerDescriptor")
	msg(nil, sampler_info, "setMinFilter:", UInt(1))
	msg(nil, sampler_info, "setMagFilter:", UInt(1))
	msg(nil, sampler_info, "setMipFilter:", UInt(2))
	msg(nil, sampler_info, "setLodMaxClamp:", f32(1000))
	renderer.sampler = msg(Obj, device, "newSamplerStateWithDescriptor:", sampler_info)
	release(sampler_info)

	empty_tex, empty_shared := new_sampled_texture(renderer, .RGBA8Unorm, 1, 1)
	renderer.empty = empty_tex
	blank_pixel := [4]u8{}
	if empty_shared && empty_tex != nil {
		msg(
			nil,
			empty_tex,
			"replaceRegion:mipmapLevel:withBytes:bytesPerRow:",
			Mtl_Region{0, 0, 0, 1, 1, 1},
			UInt(0),
			&blank_pixel[0],
			UInt(4),
		)
	} else {
		stage_texture(renderer, renderer.empty, .RGBA8Unorm, 0, 0, 1, 1, blank_pixel[:])
	}
	renderer.empty_storage = new_buffer(renderer, 16)
	utility_init(renderer)
}

// The window's layer shows frames in BGRA, in sRGB, at the display's refresh.
layer_setup :: proc(renderer: ^Renderer) {
	layer := renderer.layer
	if layer == nil do return

	msg(nil, layer, "setDevice:", renderer.device)
	msg(nil, layer, "setPixelFormat:", UInt(Mtl_Pixel_Format.BGRA8Unorm))
	msg(nil, layer, "setFramebufferOnly:", NS.BOOL(true))
	msg(nil, layer, "setDisplaySyncEnabled:", NS.BOOL(true))
	srgb := CGColorSpaceCreateWithName(kCGColorSpaceSRGB)
	msg(nil, layer, "setColorspace:", rawptr(srgb))
	CGColorSpaceRelease(srgb)
}

@(private = "file")
layer_transaction_set :: proc(renderer: ^Renderer, on: bool) {
	if renderer.layer == nil || renderer.layer_transaction == on do return

	msg(nil, renderer.layer, "setPresentsWithTransaction:", NS.BOOL(on))
	renderer.layer_transaction = on
}

gpu_device_destroy :: proc(renderer: ^Renderer) {
	if renderer.device == nil do return

	gpu_pass_end(renderer)
	if renderer.command_buffer != nil do _ = commit(renderer)
	release(renderer.frame_drawable)
	renderer.frame_drawable = nil
	renderer.frame_tex = nil
	renderer.direct_frame = false
	wait_idle(renderer)
	if renderer.fence != nil do release(renderer.fence)
	renderer.fence = nil

	for doomed in renderer.doomed do release(doomed.object)
	clear(&renderer.doomed)
	for gpu_texture in renderer.textures do release(gpu_texture.texture)
	release(renderer.empty)
	release(renderer.empty_storage)
	for storage in renderer.storage do release(storage.buffer)
	for kept in renderer.buffers {
		for copy in kept.copies do release(copy)
	}
	for lease in renderer.leases do release(lease.buffer)
	release(renderer.instance_lease.buffer)
	release(renderer.fast_lease.buffer)
	release(renderer.upload_lease.buffer)
	release(renderer.pipeline)
	release(renderer.pipeline_replace)
	release(renderer.fast_pipeline)
	release(renderer.fast_pipeline_replace)
	for pipeline in renderer.upload_pipelines do release(pipeline)
	release(renderer.present_pipeline)
	release(renderer.copy_pipeline)
	release(renderer.download_pipeline)
	release(renderer.read_buffer)
	release(renderer.utility)
	release(renderer.sampler)
	release(renderer.pass_desc)
	release(renderer.queue)
	if renderer.metal_view != nil do sdl.Metal_DestroyView(renderer.metal_view)

	delete(renderer.textures)
	delete(renderer.texture_gens)
	delete(renderer.free_handles)
	delete(renderer.buffers)
	delete(renderer.free_buffers)
	delete(renderer.pass_stack)
	delete(renderer.doomed)
	delete(renderer.bound)
	delete(renderer.leases)
	delete(renderer.in_flight)
	delete(renderer.staging)
	delete(renderer.uploads)
	delete(renderer.attribs)
}

@(private)
release_doomed :: proc(renderer: ^Renderer) {
	poll_completed(renderer)
	kept := 0
	for doomed in renderer.doomed {
		if doomed.serial > renderer.completed {
			renderer.doomed[kept] = doomed
			kept += 1
			continue
		}
		delete_key(&renderer.bound, (^Mtl_Buffer)(doomed.object))
		release(doomed.object)
	}
	resize(&renderer.doomed, kept)
}

@(private)
ensure_cmd :: proc(renderer: ^Renderer) -> ^Mtl_Command_Buffer {
	if renderer.lost do return nil
	if renderer.command_buffer != nil do return renderer.command_buffer

	if renderer.fence != nil {
		wait_start := real_ms()
		msg(nil, renderer.fence, "waitUntilCompleted")
		renderer.sched.waited += real_ms() - wait_start
		release(renderer.fence)
		renderer.fence = nil
	}
	poll_completed(renderer)
	for len(renderer.in_flight) >= MAX_IN_FLIGHT {
		wait_oldest(renderer)
	}

	pool := objc_autoreleasePoolPush()
	command_buffer := msg(^Mtl_Command_Buffer, renderer.queue, "commandBuffer")
	if command_buffer != nil do msg(nil, command_buffer, "retain")
	objc_autoreleasePoolPop(pool)

	renderer.command_buffer = command_buffer
	if command_buffer == nil do renderer.lost = true
	return command_buffer
}

// Sends the frame's command buffer to the GPU, presenting drawable once it is drawn.
commit :: proc(renderer: ^Renderer, drawable: Obj = nil) -> ^Mtl_Command_Buffer {
	command_buffer := renderer.command_buffer
	if command_buffer == nil do return nil

	renderer.command_buffer = nil
	if renderer.lost {
		release(command_buffer)
		return nil
	}
	// During a live resize the drawable is shown in the Core Animation transaction that resizes
	// the window, so the content moves with the window's edge instead of lagging and shaking.
	in_transaction := drawable != nil && renderer.live_resize
	layer_transaction_set(renderer, in_transaction)
	pool := objc_autoreleasePoolPush()
	if drawable != nil && !in_transaction do msg(nil, command_buffer, "presentDrawable:", drawable)
	msg(nil, command_buffer, "commit")
	if in_transaction {
		msg(nil, command_buffer, "waitUntilScheduled")
		msg(nil, drawable, "present")
	}
	objc_autoreleasePoolPop(pool)

	invariant(
		len(renderer.in_flight) < MAX_IN_FLIGHT,
		"dui: more command buffers in flight than MAX_IN_FLIGHT",
	)
	append(&renderer.in_flight, In_Flight{command_buffer, renderer.serial})
	renderer.serial += 1
	return command_buffer
}

@(private)
stage :: proc(renderer: ^Renderer, data: []u8) -> u32 {
	at := len(renderer.staging)
	padding := (4 - at % 4) % 4

	need := at + padding + len(data)
	if need > cap(renderer.staging) {
		reserve(&renderer.staging, max(need, cap(renderer.staging) * 2, 64 << 10))
	}

	non_zero_resize(&renderer.staging, need)
	copy(renderer.staging[at + padding:], data)

	return u32(at + padding)
}

@(private)
stage_texture :: proc(
	renderer: ^Renderer,
	texture: ^Mtl_Texture,
	format: Mtl_Pixel_Format,
	x, y, w, h: u32,
	data: []u8,
	level: u32 = 0,
) {
	if renderer.lost || texture == nil do return

	at := stage(renderer, data)
	append(&renderer.uploads, Upload{texture, format, x, y, w, h, at, level})
}

// Writes data into the lease's buffer after what this command buffer wrote before, taking a
// bigger buffer from the pool when it doesn't fit.
lease_write :: proc(
	renderer: ^Renderer,
	lease: ^Lease,
	data: rawptr,
	size: int,
	align: int,
) -> (
	^Mtl_Buffer,
	int,
) {
	if lease.buffer != nil && lease.serial != renderer.serial {
		append(&renderer.leases, lease^)
		lease^ = {}
	}

	at := (lease.used + align - 1) &~ (align - 1)
	if lease.buffer == nil || at + size > lease.size {
		need := max(size, lease.size * 3 / 2, 64 << 10)
		if lease.buffer != nil do append(&renderer.leases, lease^)
		lease^ = lease_take(renderer, need)
		at = 0
		if lease.buffer == nil do return nil, 0
	}

	lease.serial = renderer.serial
	mem.copy(contents(lease.buffer)[at:], data, size)
	lease.used = at + size
	invariant(lease.used <= lease.size, "dui: lease writes past its buffer")
	return lease.buffer, at
}

// The smallest free buffer of the pool that holds size bytes, or a new one. Free ones too small
// go: the frame outgrew them.
lease_take :: proc(renderer: ^Renderer, size: int) -> Lease {
	poll_completed(renderer)
	best := -1
	for lease_idx := len(renderer.leases) - 1; lease_idx >= 0; lease_idx -= 1 {
		lease := renderer.leases[lease_idx]
		if lease.serial > renderer.completed do continue

		if lease.size < size {
			release(lease.buffer)
			unordered_remove(&renderer.leases, lease_idx)
			if best == len(renderer.leases) do best = lease_idx
			continue
		}
		if best < 0 || lease.size < renderer.leases[best].size do best = lease_idx
	}

	if best >= 0 {
		lease := renderer.leases[best]
		unordered_remove(&renderer.leases, best)
		lease.used = 0
		return lease
	}
	return {buffer = new_buffer(renderer, size), size = size}
}

@(private)
flush_uploads :: proc(renderer: ^Renderer) {
	// Pending uploads borrow their textures. After device loss only teardown may consume them.
	if renderer.lost || len(renderer.uploads) == 0 do return

	command_buffer := ensure_cmd(renderer)
	need := len(renderer.staging)
	if command_buffer == nil || need == 0 do return

	sched_unit_begin(&renderer.sched, UNIT_STAGE)
	buffer, base := lease_write(
		renderer,
		&renderer.upload_lease,
		raw_data(renderer.staging),
		need,
		4,
	)
	sched_unit_end(&renderer.sched, need >> 16)
	if buffer == nil {
		renderer.lost = true
		return
	}
	draw_uploads(renderer, command_buffer, buffer, u32(base))

	clear(&renderer.uploads)
	clear(&renderer.staging)
}

// Each region is a quad whose pixels read the upload data, one pass per texture and mip level.
@(private = "file")
draw_uploads :: proc(
	renderer: ^Renderer,
	command_buffer: ^Mtl_Command_Buffer,
	data: ^Mtl_Buffer,
	base: u32,
) {
	for i := 0; i < len(renderer.uploads); {
		first := renderer.uploads[i]
		pipeline := upload_pipeline(renderer, first.format)
		if pipeline == nil {
			i += 1
			continue
		}

		encoder := begin_pass(renderer, command_buffer, first.texture, 1, {}, first.level)
		msg(nil, encoder, "setRenderPipelineState:", pipeline)
		msg(nil, encoder, "setFragmentBuffer:offset:atIndex:", data, UInt(0), UInt(1))
		for ; i < len(renderer.uploads); i += 1 {
			upload := renderer.uploads[i]
			if upload.texture != first.texture || upload.level != first.level do break

			region := Upload_Region {
				offset = upload.at + base,
				width  = upload.w,
				bytes  = 1 if upload.format == .R8Unorm else 4,
				swap   = 1 if upload.format == .BGRA8Unorm else 0,
				origin = {f32(upload.x), f32(upload.y)},
			}
			msg(
				nil,
				encoder,
				"setFragmentBytes:length:atIndex:",
				&region,
				UInt(size_of(region)),
				UInt(0),
			)
			viewport := Mtl_Viewport {
				f64(upload.x),
				f64(upload.y),
				f64(upload.w),
				f64(upload.h),
				0,
				1,
			}
			msg(nil, encoder, "setViewport:", viewport)
			scissor := Mtl_Scissor{UInt(upload.x), UInt(upload.y), UInt(upload.w), UInt(upload.h)}
			msg(nil, encoder, "setScissorRect:", scissor)
			msg(nil, encoder, "drawPrimitives:vertexStart:vertexCount:", UInt(4), UInt(0), UInt(4))
		}
		end_pass(encoder)
	}
}

@(private = "file")
upload_pipeline :: proc(renderer: ^Renderer, format: Mtl_Pixel_Format) -> Obj {
	#partial switch format {
	case .R8Unorm:
		return renderer.upload_pipelines[0]
	case .RGBA8Unorm:
		return renderer.upload_pipelines[1]
	case .BGRA8Unorm:
		return renderer.upload_pipelines[2]
	}
	return nil
}

// A render pass on texture; load: 0 don't care, 1 load, 2 clear.
begin_pass :: proc(
	renderer: ^Renderer,
	command_buffer: ^Mtl_Command_Buffer,
	texture: ^Mtl_Texture,
	load: UInt,
	clear_color: sdl.FColor,
	level: u32 = 0,
	area: [2]u32 = {},
) -> Obj {
	descriptor := renderer.pass_desc
	msg(nil, descriptor, "setRenderTargetWidth:", UInt(area.x))
	msg(nil, descriptor, "setRenderTargetHeight:", UInt(area.y))
	attachments := msg(Obj, descriptor, "colorAttachments")
	attachment := msg(Obj, attachments, "objectAtIndexedSubscript:", UInt(0))
	msg(nil, attachment, "setTexture:", texture)
	msg(nil, attachment, "setLevel:", UInt(level))
	msg(nil, attachment, "setLoadAction:", load)
	msg(nil, attachment, "setStoreAction:", UInt(1))
	clear := Mtl_Clear_Color {
		f64(clear_color.r),
		f64(clear_color.g),
		f64(clear_color.b),
		f64(clear_color.a),
	}
	msg(nil, attachment, "setClearColor:", clear)

	pool := objc_autoreleasePoolPush()
	encoder := msg(Obj, command_buffer, "renderCommandEncoderWithDescriptor:", descriptor)
	if encoder != nil do msg(nil, encoder, "retain")
	objc_autoreleasePoolPop(pool)
	// Clear the retained texture reference so pass_desc never pins a freed render target or
	// CAMetalLayer drawable across idle periods.
	msg(nil, attachment, "setTexture:", Obj(nil))
	return encoder
}

end_pass :: proc(encoder: Obj) {
	if encoder == nil do return

	msg(nil, encoder, "endEncoding")
	release(encoder)
}

gpu_attrib :: proc(renderer: ^Renderer, location: u32, format: Attrib_Format, offset: uintptr) {
	append(&renderer.attribs, Attrib{location, format, u32(offset)})
}

library_of :: proc(renderer: ^Renderer, source: string) -> Obj {
	code := ns_string(source)
	defer release(code)
	error: Obj
	library := msg(
		Obj,
		renderer.device,
		"newLibraryWithSource:options:error:",
		code,
		Obj(nil),
		&error,
	)
	if library == nil do fmt.eprintln("dui: Metal shader:", ns_error(error))
	return library
}

function_of :: proc(library: Obj, name: string) -> Obj {
	ns_name := ns_string(name)
	defer release(ns_name)
	return msg(Obj, library, "newFunctionWithName:", ns_name)
}

render_pipeline :: proc(
	renderer: ^Renderer,
	vertex, fragment: Obj,
	format: Mtl_Pixel_Format,
	blend: bool,
	vertex_descriptor: Obj = nil,
) -> Obj {
	descriptor := make_object("MTLRenderPipelineDescriptor")
	defer release(descriptor)
	msg(nil, descriptor, "setVertexFunction:", vertex)
	msg(nil, descriptor, "setFragmentFunction:", fragment)
	if vertex_descriptor != nil do msg(nil, descriptor, "setVertexDescriptor:", vertex_descriptor)

	attachment := msg(
		Obj,
		msg(Obj, descriptor, "colorAttachments"),
		"objectAtIndexedSubscript:",
		UInt(0),
	)
	msg(nil, attachment, "setPixelFormat:", UInt(format))
	if blend {
		msg(nil, attachment, "setBlendingEnabled:", NS.BOOL(true))
		msg(nil, attachment, "setSourceRGBBlendFactor:", UInt(1))
		msg(nil, attachment, "setDestinationRGBBlendFactor:", UInt(5))
		msg(nil, attachment, "setSourceAlphaBlendFactor:", UInt(1))
		msg(nil, attachment, "setDestinationAlphaBlendFactor:", UInt(5))
	}

	error: Obj
	pipeline := msg(
		Obj,
		renderer.device,
		"newRenderPipelineStateWithDescriptor:error:",
		descriptor,
		&error,
	)
	if pipeline == nil do fmt.eprintln("dui: Metal pipeline:", ns_error(error))
	return pipeline
}

@(private = "file")
Pipeline_Cache_Key :: struct {
	device: Obj,
	format: Mtl_Pixel_Format,
	stride: i32,
}

@(private = "file")
Pipeline_Cache_Entry :: struct {
	key:              Pipeline_Cache_Key,
	pipeline:         Obj,
	pipeline_replace: Obj,
}

@(private = "file")
Utility_Cache_Key :: struct {
	device: Obj,
	format: Mtl_Pixel_Format,
}

@(private = "file")
Utility_Cache_Entry :: struct {
	key:                   Utility_Cache_Key,
	utility:               Obj,
	upload_pipelines:      [3]Obj,
	present_pipeline:      Obj,
	copy_pipeline:         Obj,
	fast_pipeline:         Obj,
	fast_pipeline_replace: Obj,
	download_pipeline:     Obj,
}

@(private = "file")
metal_cache_lock: sync.Mutex
@(private = "file")
metal_pipeline_cache: [16]Pipeline_Cache_Entry
@(private = "file")
metal_pipeline_count: int
@(private = "file")
metal_utility_cache: [16]Utility_Cache_Entry
@(private = "file")
metal_utility_count: int

@(private = "file")
retain_obj :: proc(object: Obj) -> Obj {
	if object != nil do msg(nil, object, "retain")
	return object
}

gpu_create_pipeline :: proc(renderer: ^Renderer, stride: i32, slots: i32) -> bool {
	defer clear(&renderer.attribs)

	key := Pipeline_Cache_Key{Obj(renderer.device), renderer.format, stride}
	sync.mutex_lock(&metal_cache_lock)
	for i in 0 ..< metal_pipeline_count {
		if metal_pipeline_cache[i].key == key {
			cached := metal_pipeline_cache[i]
			sync.mutex_unlock(&metal_cache_lock)
			renderer.pipeline = retain_obj(cached.pipeline)
			renderer.pipeline_replace = retain_obj(cached.pipeline_replace)
			return renderer.pipeline != nil && renderer.pipeline_replace != nil
		}
	}
	sync.mutex_unlock(&metal_cache_lock)

	library := library_of(renderer, SHADER_SOURCE)
	if library == nil do return false
	defer release(library)

	vertex := function_of(library, "vs")
	fragment := function_of(library, "fs")
	defer release(vertex)
	defer release(fragment)

	vertex_descriptor := make_object("MTLVertexDescriptor")
	defer release(vertex_descriptor)
	attributes := msg(Obj, vertex_descriptor, "attributes")
	for attrib in renderer.attribs {
		vertex_format: UInt
		switch attrib.format {
		case .Float32x4:
			vertex_format = 31
		case .Unorm8x4:
			vertex_format = 9
		case .Uint8x4:
			vertex_format = 3
		case .Uint16x2:
			vertex_format = 13
		}
		attribute := msg(Obj, attributes, "objectAtIndexedSubscript:", UInt(attrib.location))
		msg(nil, attribute, "setFormat:", vertex_format)
		msg(nil, attribute, "setOffset:", UInt(attrib.offset))
		msg(nil, attribute, "setBufferIndex:", UInt(INSTANCE_BUFFER))
	}
	layout := msg(
		Obj,
		msg(Obj, vertex_descriptor, "layouts"),
		"objectAtIndexedSubscript:",
		UInt(INSTANCE_BUFFER),
	)
	msg(nil, layout, "setStride:", UInt(stride))
	msg(nil, layout, "setStepFunction:", UInt(2))
	msg(nil, layout, "setStepRate:", UInt(1))

	renderer.pipeline = render_pipeline(
		renderer,
		vertex,
		fragment,
		renderer.format,
		true,
		vertex_descriptor,
	)
	renderer.pipeline_replace = render_pipeline(
		renderer,
		vertex,
		fragment,
		renderer.format,
		false,
		vertex_descriptor,
	)
	if renderer.pipeline != nil && renderer.pipeline_replace != nil {
		sync.mutex_lock(&metal_cache_lock)
		found := false
		for i in 0 ..< metal_pipeline_count {
			if metal_pipeline_cache[i].key == key {
				found = true
				break
			}
		}
		if !found && metal_pipeline_count < len(metal_pipeline_cache) {
			metal_pipeline_cache[metal_pipeline_count] = {
				key              = key,
				pipeline         = retain_obj(renderer.pipeline),
				pipeline_replace = retain_obj(renderer.pipeline_replace),
			}
			metal_pipeline_count += 1
		}
		sync.mutex_unlock(&metal_cache_lock)
		return true
	}
	return false
}

@(private = "file")
utility_init :: proc(renderer: ^Renderer) {
	key := Utility_Cache_Key{Obj(renderer.device), renderer.format}
	sync.mutex_lock(&metal_cache_lock)
	for i in 0 ..< metal_utility_count {
		if metal_utility_cache[i].key == key {
			cached := metal_utility_cache[i]
			sync.mutex_unlock(&metal_cache_lock)
			renderer.utility = retain_obj(cached.utility)
			for pipeline, slot in cached.upload_pipelines {
				renderer.upload_pipelines[slot] = retain_obj(pipeline)
			}
			renderer.present_pipeline = retain_obj(cached.present_pipeline)
			renderer.copy_pipeline = retain_obj(cached.copy_pipeline)
			renderer.fast_pipeline = retain_obj(cached.fast_pipeline)
			renderer.fast_pipeline_replace = retain_obj(cached.fast_pipeline_replace)
			renderer.download_pipeline = retain_obj(cached.download_pipeline)
			return
		}
	}
	sync.mutex_unlock(&metal_cache_lock)

	renderer.utility = library_of(renderer, UTILITY_MSL)
	if renderer.utility == nil do return

	quad := function_of(renderer.utility, "quad_vs")
	upload := function_of(renderer.utility, "upload_fs")
	present := function_of(renderer.utility, "present_fs")
	copy_fn := function_of(renderer.utility, "copy_fs")
	download := function_of(renderer.utility, "download")
	fast_v := function_of(renderer.utility, "fast_vs")
	fast_f := function_of(renderer.utility, "fast_fs")
	defer release(quad)
	defer release(upload)
	defer release(present)
	defer release(copy_fn)
	defer release(download)
	defer release(fast_v)
	defer release(fast_f)

	formats := [3]Mtl_Pixel_Format{.R8Unorm, .RGBA8Unorm, .BGRA8Unorm}
	for format, slot in formats {
		renderer.upload_pipelines[slot] = render_pipeline(renderer, quad, upload, format, false)
	}
	renderer.present_pipeline = render_pipeline(renderer, quad, present, .BGRA8Unorm, false)
	renderer.copy_pipeline = render_pipeline(renderer, quad, copy_fn, renderer.format, true)
	if fast_v != nil && fast_f != nil {
		renderer.fast_pipeline = render_pipeline(renderer, fast_v, fast_f, renderer.format, true)
		renderer.fast_pipeline_replace = render_pipeline(
			renderer,
			fast_v,
			fast_f,
			renderer.format,
			false,
		)
	}

	error: Obj
	renderer.download_pipeline = msg(
		Obj,
		renderer.device,
		"newComputePipelineStateWithFunction:error:",
		download,
		&error,
	)
	if renderer.download_pipeline == nil do fmt.eprintln("dui: Metal download pipeline:", ns_error(error))

	sync.mutex_lock(&metal_cache_lock)
	found := false
	for i in 0 ..< metal_utility_count {
		if metal_utility_cache[i].key == key {
			found = true
			break
		}
	}
	if !found && metal_utility_count < len(metal_utility_cache) {
		entry := Utility_Cache_Entry {
			key                   = key,
			utility               = retain_obj(renderer.utility),
			present_pipeline      = retain_obj(renderer.present_pipeline),
			copy_pipeline         = retain_obj(renderer.copy_pipeline),
			fast_pipeline         = retain_obj(renderer.fast_pipeline),
			fast_pipeline_replace = retain_obj(renderer.fast_pipeline_replace),
			download_pipeline     = retain_obj(renderer.download_pipeline),
		}
		for pipeline, slot in renderer.upload_pipelines {
			entry.upload_pipelines[slot] = retain_obj(pipeline)
		}
		metal_utility_cache[metal_utility_count] = entry
		metal_utility_count += 1
	}
	sync.mutex_unlock(&metal_cache_lock)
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
			if len(renderer.buffers) == 0 do append(&renderer.buffers, Kept_Buffer{})
			append(&renderer.buffers, Kept_Buffer{})
			handle^ = u32(len(renderer.buffers) - 1)
		}
		capacity^ = 0
	}

	kept := &renderer.buffers[handle^]
	if kept.size < size {
		for copy in kept.copies do doom(renderer, copy)
		kept^ = {}
		kept.size = max(size, capacity^ * 5 / 4, 16 << 10)
		capacity^ = kept.size
	}

	// Frames in flight keep what they drew: a buffer they read is left to them.
	poll_completed(renderer)
	if kept.copies[kept.current] == nil || in_use(renderer, kept.copies[kept.current]) {
		pick := -1
		for copy, copy_idx in kept.copies {
			if copy == nil || !in_use(renderer, copy) {
				pick = copy_idx
				if copy != nil do break
			}
		}
		// Every copy is drawn from: the current one goes once its frames are done.
		if pick < 0 {
			doom(renderer, kept.copies[kept.current])
			kept.copies[kept.current] = nil
			pick = kept.current
		}
		kept.current = pick
	}
	if kept.copies[kept.current] == nil do kept.copies[kept.current] = new_buffer(renderer, kept.size)

	buffer := kept.copies[kept.current]
	if buffer != nil do mem.copy(contents(buffer), data, size)
}

gpu_buffer_free :: proc(renderer: ^Renderer, handle: u32) {
	if handle == 0 || int(handle) >= len(renderer.buffers) do return

	for copy in renderer.buffers[handle].copies do doom(renderer, copy)
	renderer.buffers[handle] = {}
	append(&renderer.free_buffers, handle)
}

kept_buffer :: proc(renderer: ^Renderer, handle: u32) -> ^Mtl_Buffer {
	if handle == 0 || int(handle) >= len(renderer.buffers) do return nil

	kept := renderer.buffers[handle]
	return kept.copies[kept.current]
}

gpu_create_texture :: proc(renderer: ^Renderer, w, h: i32, format: i32) -> u32 {
	texture_format := Mtl_Pixel_Format.RGBA8Unorm if format == TEX_RGBA8 else .R8Unorm
	texture, shared := new_sampled_texture(renderer, texture_format, u32(w), u32(h))
	if texture == nil do return 0
	if renderer.oom {
		release(texture)
		return 0
	}

	return new_handle(
		renderer,
		{texture = texture, w = u32(w), h = u32(h), format = format, shared = shared},
	)
}

gpu_texture_is_shared :: proc(renderer: ^Renderer, handle: u32) -> bool {
	return handle != 0 && int(handle) < len(renderer.textures) && renderer.textures[handle].shared
}

gpu_create_target :: proc(renderer: ^Renderer, w, h: u32) -> u32 {
	texture := new_texture(renderer, renderer.format, w, h)
	if texture == nil do return 0
	if renderer.oom {
		release(texture)
		return 0
	}

	return new_handle(renderer, {texture = texture, w = w, h = h, format = TEX_TARGET})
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

	tex := &renderer.textures[texture]
	if tex.shared {
		if tex.bound_serial > renderer.completed do poll_completed(renderer)
		if tex.bound_serial <= renderer.completed {
			upload_shared_texture(
				renderer,
				tex,
				u32(x),
				u32(y),
				u32(w),
				u32(h),
				bytes_per_pixel,
				data,
			)
			return
		}

		// A frame the GPU hasn't finished reads the texture. Waiting for it would hold the app for
		// as long as the GPU is behind, on each upload, so the pixels go with the next frame, after
		// any staged before them.
		tex.bound_serial = renderer.serial
	}

	bytes := ([^]u8)(data)[:int(w) * int(h) * bytes_per_pixel]
	texture_format := Mtl_Pixel_Format.R8Unorm
	switch tex.format {
	case TEX_RGBA8:
		texture_format = .RGBA8Unorm
	case TEX_TARGET:
		texture_format = renderer.format
	}
	stage_texture(renderer, tex.texture, texture_format, u32(x), u32(y), u32(w), u32(h), bytes)
}

gpu_delete_texture :: proc(renderer: ^Renderer, texture: u32) {
	handle_in_range := texture != 0 && int(texture) < len(renderer.textures)
	if !handle_in_range || renderer.textures[texture].texture == nil do return

	doom(renderer, renderer.textures[texture].texture)
	renderer.textures[texture] = {}
	renderer.texture_gens[texture] += 1
	append(&renderer.free_handles, texture)
}

@(private)
texture_of :: proc(renderer: ^Renderer, handle: u32) -> ^Mtl_Texture {
	handle_in_range := handle != 0 && int(handle) < len(renderer.textures)
	if !handle_in_range || renderer.textures[handle].texture == nil do return renderer.empty

	return renderer.textures[handle].texture
}

@(private = "file")
metal_layer_set_size :: proc(layer: Obj, w, h: f64) {
	pool := objc_autoreleasePoolPush()
	tx := class("CATransaction")
	msg(nil, tx, "begin")
	msg(nil, tx, "setDisableActions:", NS.BOOL(true))
	msg(nil, layer, "setDrawableSize:", NS.Size{NS.Float(w), NS.Float(h)})
	msg(nil, tx, "commit")
	objc_autoreleasePoolPop(pool)
}

@(private = "file")
metal_can_direct :: proc(renderer: ^Renderer, direct: bool) -> bool {
	if !direct || renderer.layer == nil do return false
	if renderer.scale > 0 || renderer.draw_host != nil do return false
	if renderer.window != nil && .HIDDEN in sdl.GetWindowFlags(renderer.window) do return false
	return true
}

@(private = "file")
target_mtl_texture :: proc(renderer: ^Renderer, target: ^Target) -> (^Mtl_Texture, u32, u32) {
	if target == &renderer.main && renderer.direct_frame {
		return renderer.frame_tex, renderer.frame_w, renderer.frame_h
	}
	if target.texture == 0 || int(target.texture) >= len(renderer.textures) do return nil, 0, 0
	t := renderer.textures[target.texture]
	return t.texture, t.w, t.h
}

@(private)
metal_invalidate_drawables :: proc(renderer: ^Renderer) {
	renderer.drawable_slot_count = 0
}

// Expands this frame's damage to cover every frame missed by the swapchain drawable we acquired.
@(private)
metal_drawable_damage :: proc(
	renderer: ^Renderer,
	frame_damage: [4]f32,
	use_partial: bool,
) -> (
	combined: [4]f32,
	ok: bool,
) {
	if !use_partial || renderer.frame_tex == nil do return {}, false
	if frame_damage[2] <= 0 || frame_damage[3] <= 0 do return {}, false

	slot_idx := -1
	for i in 0 ..< renderer.drawable_slot_count {
		s := renderer.drawable_slots[i]
		if s.texture == renderer.frame_tex && s.w == renderer.frame_w && s.h == renderer.frame_h {
			slot_idx = i
			break
		}
	}
	if slot_idx < 0 do return {}, false

	slot_epoch := renderer.drawable_slots[slot_idx].epoch
	if slot_epoch == 0 ||
	   renderer.damage_epoch < slot_epoch ||
	   renderer.damage_epoch - slot_epoch > MAX_DAMAGE_HISTORY {
		return {}, false
	}

	box := [4]f32 {
		frame_damage[0],
		frame_damage[1],
		frame_damage[0] + frame_damage[2],
		frame_damage[1] + frame_damage[3],
	}
	for e := slot_epoch + 1; e <= renderer.damage_epoch; e += 1 {
		rec := renderer.damage_history[e % MAX_DAMAGE_HISTORY]
		if rec.epoch != e do return {}, false
		bbox_union(&box, rec.rect)
	}

	fw := f32(renderer.frame_w)
	fh := f32(renderer.frame_h)
	x0 := max(math.floor(box[0]), 0)
	y0 := max(math.floor(box[1]), 0)
	x1 := min(math.ceil(box[2]), fw)
	y1 := min(math.ceil(box[3]), fh)
	w := x1 - x0
	h := y1 - y0
	if w <= 0 || h <= 0 do return {}, false
	if w * h >= 0.45 * fw * fh do return {}, false
	return {x0, y0, w, h}, true
}

@(private)
metal_record_drawable :: proc(renderer: ^Renderer, frame_damage_box: [4]f32) {
	if !renderer.direct_frame || renderer.frame_tex == nil do return

	renderer.damage_epoch += 1
	renderer.damage_history[renderer.damage_epoch % MAX_DAMAGE_HISTORY] = {
		epoch = renderer.damage_epoch,
		rect  = frame_damage_box,
	}
	for i in 0 ..< renderer.drawable_slot_count {
		if renderer.drawable_slots[i].texture == renderer.frame_tex {
			renderer.drawable_slots[i] = {
				renderer.frame_tex,
				renderer.frame_w,
				renderer.frame_h,
				renderer.damage_epoch,
			}
			return
		}
	}
	if renderer.drawable_slot_count < MAX_DRAWABLE_SLOTS {
		renderer.drawable_slots[renderer.drawable_slot_count] = {
			renderer.frame_tex,
			renderer.frame_w,
			renderer.frame_h,
			renderer.damage_epoch,
		}
		renderer.drawable_slot_count += 1
		return
	}
	oldest := 0
	for i in 1 ..< MAX_DRAWABLE_SLOTS {
		if renderer.drawable_slots[i].epoch < renderer.drawable_slots[oldest].epoch {
			oldest = i
		}
	}
	renderer.drawable_slots[oldest] = {
		renderer.frame_tex,
		renderer.frame_w,
		renderer.frame_h,
		renderer.damage_epoch,
	}
}

gpu_begin_frame :: proc(renderer: ^Renderer, w, h: i32, clear_color: sdl.FColor, direct := false) {
	ensure_cmd(renderer)
	new_w := u32(max(w, 1))
	new_h := u32(max(h, 1))
	if renderer.frame_w != new_w || renderer.frame_h != new_h {
		renderer.prev_valid = false
		renderer.screen_valid = false
		renderer.drawable_slot_count = 0
	}
	renderer.frame_w = new_w
	renderer.frame_h = new_h

	if renderer.frame_drawable != nil {
		release(renderer.frame_drawable)
		renderer.frame_drawable = nil
		renderer.frame_tex = nil
	}
	renderer.direct_frame = false

	if metal_can_direct(renderer, direct) {
		if renderer.main.texture != 0 {
			gpu_delete_texture(renderer, renderer.main.texture)
			renderer.main.texture = 0
		}
		renderer.main = {
			clear = clear_color,
		}
		cur_size := msg(NS.Size, renderer.layer, "drawableSize")
		if renderer.layer_trimmed ||
		   cur_size.width != NS.Float(new_w) ||
		   cur_size.height != NS.Float(new_h) {
			metal_layer_set_size(renderer.layer, f64(new_w), f64(new_h))
			renderer.layer_trimmed = false
			renderer.drawable_slot_count = 0
		}

		wait_start := real_ms()
		pool := objc_autoreleasePoolPush()
		drawable := msg(Obj, renderer.layer, "nextDrawable")
		if drawable != nil do msg(nil, drawable, "retain")
		objc_autoreleasePoolPop(pool)
		renderer.sched.waited += real_ms() - wait_start

		renderer.direct_frame = true
		renderer.frame_drawable = drawable
		if drawable != nil {
			renderer.layer_has_drawables = true
			dtex := msg(^Mtl_Texture, drawable, "texture")
			renderer.frame_tex = dtex
			dw := u32(msg(UInt, dtex, "width"))
			dh := u32(msg(UInt, dtex, "height"))
			if dw != renderer.frame_w || dh != renderer.frame_h {
				renderer.frame_w = max(dw, 1)
				renderer.frame_h = max(dh, 1)
				renderer.prev_valid = false
				renderer.screen_valid = false
				renderer.drawable_slot_count = 0
			}
		} else {
			renderer.frame_tex = nil
			renderer.prev_valid = false
			renderer.screen_valid = false
		}
		return
	}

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
pass_bind :: proc(renderer: ^Renderer, info: Pass_Info) {
	if info.vertex != nil {
		msg(
			nil,
			renderer.pass,
			"setVertexBuffer:offset:atIndex:",
			info.vertex,
			UInt(info.offset),
			UInt(INSTANCE_BUFFER),
		)
	}
	if info.fast_vertex != nil {
		msg(
			nil,
			renderer.pass,
			"setVertexBuffer:offset:atIndex:",
			info.fast_vertex,
			UInt(info.fast_offset),
			UInt(2),
		)
		msg(
			nil,
			renderer.pass,
			"setFragmentBuffer:offset:atIndex:",
			info.fast_vertex,
			UInt(info.fast_offset),
			UInt(4),
		)
	}
	renderer.view = info.view
	msg(
		nil,
		renderer.pass,
		"setVertexBytes:length:atIndex:",
		&renderer.view,
		UInt(size_of(renderer.view)),
		UInt(0),
	)
}

@(private)
pass_open :: proc(renderer: ^Renderer, info: Pass_Info, load: UInt, clear_color := sdl.FColor{}) {
	info := info
	info.bound_fast = false
	renderer.pass_info = info
	renderer.pass = begin_pass(
		renderer,
		renderer.command_buffer,
		info.texture,
		load,
		clear_color,
		area = info.area,
	)
	if renderer.pass == nil do return

	pass := renderer.pass
	msg(
		nil,
		pass,
		"setRenderPipelineState:",
		renderer.pipeline_replace if info.replace else renderer.pipeline,
	)
	sizes := [4]u32{}
	msg(nil, pass, "setFragmentBytes:length:atIndex:", &sizes, UInt(size_of(sizes)), UInt(0))
	viewport := Mtl_Viewport{0, 0, f64(info.view[0]), f64(info.view[1]), 0, 1}
	msg(nil, pass, "setViewport:", viewport)
	msg(nil, pass, "setFragmentSamplerState:atIndex:", renderer.sampler, UInt(0))
	if info.scissor[2] > 0 do pass_set_scissor(renderer, info.scissor)
	for buffer, which in info.storage {
		bound := renderer.empty_storage
		if buffer != nil {
			bound = buffer
			renderer.bound[buffer] = renderer.serial
		}
		msg(nil, pass, "setFragmentBuffer:offset:atIndex:", bound, UInt(0), UInt(1 + which))
	}
	pass_bind(renderer, info)
}

gpu_clear_target :: proc(renderer: ^Renderer, target: ^Target) {
	texture, _, _ := target_mtl_texture(renderer, target)
	if texture == nil do return

	flush_uploads(renderer)
	command_buffer := ensure_cmd(renderer)
	if command_buffer == nil do return

	end_pass(begin_pass(renderer, command_buffer, texture, 2, target.clear))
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
	target_tex, target_w, target_h := target_mtl_texture(renderer, target)
	if renderer.pipeline == nil || target_tex == nil do return false

	if ensure_cmd(renderer) == nil do return false
	vertex: ^Mtl_Buffer
	offset := 0
	if instances != nil && size > 0 {
		vertex, offset = lease_write(renderer, &renderer.instance_lease, instances, size, 16)
	}
	fast_vertex: ^Mtl_Buffer
	fast_offset := 0
	if fast_quads != nil && fast_size > 0 {
		fast_vertex, fast_offset = lease_write(
			renderer,
			&renderer.fast_lease,
			fast_quads,
			fast_size,
			16,
		)
	}
	flush_uploads(renderer)
	if renderer.lost do return false

	load := UInt(2)
	if target.cleared do load = 1
	target.cleared = true

	info := Pass_Info {
		texture     = target_tex,
		replace     = replace,
		vertex      = vertex,
		offset      = u32(offset),
		fast_vertex = fast_vertex,
		fast_offset = u32(fast_offset),
		view        = {
			f32(target_w),
			f32(target_h),
			0,
			0,
			camera[0],
			camera[1],
			camera[2],
			camera[3],
		},
		ramp        = own.ramp if own.ramp != 0 else renderer.ramps.texture,
		storage     = {renderer.storage[0].buffer, renderer.storage[1].buffer},
	}
	if own.curves.buffer != nil || own.bands.buffer != nil {
		info.storage = {own.curves.buffer, own.bands.buffer}
	}
	if target == &renderer.main && renderer.main_scissor[2] > 0 {
		info.scissor = renderer.main_scissor
	}
	resize(&renderer.pass_stack, 0)
	pass_open(renderer, info, load, target.clear)
	return renderer.pass != nil
}

gpu_pass_use_buffer :: proc(renderer: ^Renderer, handle: u32) {
	buffer := kept_buffer(renderer, handle)
	if buffer == nil || renderer.pass == nil do return

	renderer.bound[buffer] = renderer.serial
	renderer.pass_info.vertex = buffer
	renderer.pass_info.offset = 0
	pass_bind(renderer, renderer.pass_info)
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

	buffer := kept_buffer(renderer, handle)
	if buffer == nil do return

	renderer.bound[buffer] = renderer.serial
	saved := renderer.pass_info
	renderer.pass_info.vertex = buffer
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
	texture := new_texture(renderer, renderer.format, w, h)
	if texture == nil do return 0

	if handle == 0 {
		handle = new_handle(renderer, {texture = texture, w = w, h = h, format = TEX_TARGET})
		renderer.layers[depth] = handle
	} else {
		doom(renderer, renderer.textures[handle].texture)
		renderer.textures[handle] = {
			texture = texture,
			w       = w,
			h       = h,
			format  = TEX_TARGET,
		}
		renderer.texture_gens[handle] += 1
	}
	return handle
}

// Reopens a parked pass.
@(private)
pass_unpark :: proc(renderer: ^Renderer) {
	if !renderer.parked do return

	renderer.parked = false
	pass_open(renderer, renderer.pass_info, 1)
}

gpu_layer_begin :: proc(
	renderer: ^Renderer,
	texture: u32,
	rect: [4]f32,
	layer_scale: f32 = 1,
	reach: f32 = 0,
) {
	if renderer.pass == nil && !renderer.parked do return
	if texture == 0 || int(texture) >= len(renderer.textures) {
		pass_unpark(renderer)
		return
	}

	layer := renderer.textures[texture]
	invariant(len(renderer.pass_stack) < LAYER_DEPTH, "dui: more layers open than LAYER_DEPTH")
	if !renderer.parked do end_pass(renderer.pass)
	renderer.parked = false
	append(&renderer.pass_stack, renderer.pass_info)

	info := renderer.pass_info
	info.texture = layer.texture
	info.replace = false
	info.scissor = {}
	// Only what lands inside the pass's scissor is needed: the same area in the layer, wider by the
	// reach of what reads it and a pixel for the filtering of the composite.
	if scissor := renderer.pass_info.scissor; scissor[2] > 0 {
		view := renderer.pass_info.view
		scale := view[4] if view[4] > 0 else 1
		grow := math.ceil(reach * layer_scale) + 1
		x0 := math.floor(((scissor[0] - view[5]) / scale - rect[0]) * layer_scale) - grow
		y0 := math.floor(((scissor[1] - view[6]) / scale - rect[1]) * layer_scale) - grow
		x1 := math.ceil(((scissor[0] + scissor[2] - view[5]) / scale - rect[0]) * layer_scale)
		y1 := math.ceil(((scissor[1] + scissor[3] - view[6]) / scale - rect[1]) * layer_scale)
		x1 += grow
		y1 += grow
		info.scissor = {x0, y0, max(x1 - x0, 1), max(y1 - y0, 1)}
	}
	// Blurs read a little past the layer's rect: those texels are cleared too.
	info.area = {
		min(layer.w, u32(math.ceil(rect[2] * layer_scale)) + LAYER_PAD),
		min(layer.h, u32(math.ceil(rect[3] * layer_scale)) + LAYER_PAD),
	}
	info.view = {
		f32(info.area.x),
		f32(info.area.y),
		0,
		0,
		layer_scale,
		-rect[0] * layer_scale,
		-rect[1] * layer_scale,
		0,
	}
	pass_open(renderer, info, 2)
}

// reopen false leaves the pass under the layer parked, for a pass that follows straight away: it
// saves loading and storing its whole target.
gpu_layer_end :: proc(renderer: ^Renderer, reopen := true) {
	if renderer.pass == nil || len(renderer.pass_stack) == 0 do return

	end_pass(renderer.pass)
	renderer.pass = nil
	renderer.pass_info = pop(&renderer.pass_stack)
	renderer.parked = true
	if reopen do pass_unpark(renderer)
}

Mtl_Origin :: struct {
	x, y, z: UInt,
}

// Copies the open pass's pixels under rect (in its instances' space) into the layer texture of
// depth from its origin; what falls outside the target is left clear.
gpu_backdrop_copy :: proc(renderer: ^Renderer, depth: int, rect: [4]f32, reopen := true) {
	if renderer.pass == nil && !renderer.parked do return
	if depth < 0 || depth >= LAYER_DEPTH || renderer.layers[depth] == 0 {
		pass_unpark(renderer)
		return
	}

	info := renderer.pass_info
	copy := backdrop_region(info.view, rect, renderer.textures[renderer.layers[depth]])
	layer := renderer.textures[renderer.layers[depth]]
	if !renderer.parked do end_pass(renderer.pass)
	renderer.pass = nil
	renderer.parked = true
	area := [2]u32 {
		min(layer.w, u32(max(rect[2], 0)) + LAYER_PAD),
		min(layer.h, u32(max(rect[3], 0)) + LAYER_PAD),
	}
	end_pass(begin_pass(renderer, renderer.command_buffer, layer.texture, 2, {}, area = area))

	if copy.w > 0 && copy.h > 0 {
		pool := objc_autoreleasePoolPush()
		blit := msg(Obj, renderer.command_buffer, "blitCommandEncoder")
		msg(
			nil,
			blit,
			"copyFromTexture:sourceSlice:sourceLevel:sourceOrigin:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:",
			info.texture,
			UInt(0),
			UInt(0),
			Mtl_Origin{UInt(copy.src_x), UInt(copy.src_y), 0},
			Mtl_Size{UInt(copy.w), UInt(copy.h), 1},
			layer.texture,
			UInt(0),
			UInt(0),
			Mtl_Origin{UInt(copy.dst_x), UInt(copy.dst_y), 0},
		)
		msg(nil, blit, "endEncoding")
		objc_autoreleasePoolPop(pool)
	}
	if reopen do pass_unpark(renderer)
}

gpu_draw :: proc(renderer: ^Renderer, first, count: i32, textures: [^]u32, texture_count: i32) {
	if renderer.pass == nil do return

	pass := renderer.pass
	if renderer.pass_info.bound_fast {
		msg(
			nil,
			pass,
			"setRenderPipelineState:",
			renderer.pipeline_replace if renderer.pass_info.replace else renderer.pipeline,
		)
		renderer.pass_info.bound_fast = false
	}

	slots: [TEX_SLOTS]^Mtl_Texture
	serial := renderer.serial
	for slot_idx in 0 ..< TEX_SLOTS {
		slots[slot_idx] = renderer.empty
		if slot_idx < int(texture_count) {
			h := textures[slot_idx]
			if h != 0 && int(h) < len(renderer.textures) && renderer.textures[h].texture != nil {
				renderer.textures[h].bound_serial = serial
				slots[slot_idx] = renderer.textures[h].texture
			}
		}
	}

	ramp_h := renderer.pass_info.ramp
	ramp_tex := renderer.empty
	if ramp_h != 0 &&
	   int(ramp_h) < len(renderer.textures) &&
	   renderer.textures[ramp_h].texture != nil {
		renderer.textures[ramp_h].bound_serial = serial
		ramp_tex = renderer.textures[ramp_h].texture
	}

	msg(nil, pass, "setFragmentTexture:atIndex:", ramp_tex, UInt(0))
	msg(nil, pass, "setFragmentTextures:withRange:", &slots[0], Ns_Range{1, TEX_SLOTS})
	msg(
		nil,
		pass,
		"drawPrimitives:vertexStart:vertexCount:instanceCount:baseInstance:",
		UInt(4),
		UInt(0),
		UInt(4),
		UInt(count),
		UInt(first),
	)
}

gpu_draw_fast :: proc(
	renderer: ^Renderer,
	first, count: i32,
	textures: [^]u32,
	texture_count: i32,
) {
	if renderer.pass == nil || renderer.pass_info.fast_vertex == nil do return

	pass := renderer.pass
	if !renderer.pass_info.bound_fast {
		msg(
			nil,
			pass,
			"setRenderPipelineState:",
			renderer.fast_pipeline_replace if renderer.pass_info.replace else renderer.fast_pipeline,
		)
		renderer.pass_info.bound_fast = true
	}

	invariant(texture_count <= TEX_SLOTS, "dui: fast draw binds more textures than TEX_SLOTS")
	if texture_count > 0 {
		slots: [TEX_SLOTS]^Mtl_Texture
		serial := renderer.serial
		for slot_idx in 0 ..< int(texture_count) {
			slots[slot_idx] = renderer.empty
			h := textures[slot_idx]
			if h != 0 && int(h) < len(renderer.textures) && renderer.textures[h].texture != nil {
				renderer.textures[h].bound_serial = serial
				slots[slot_idx] = renderer.textures[h].texture
			}
		}
		msg(
			nil,
			pass,
			"setFragmentTextures:withRange:",
			&slots[0],
			Ns_Range{1, UInt(texture_count)},
		)
	}
	msg(
		nil,
		pass,
		"drawPrimitives:vertexStart:vertexCount:instanceCount:baseInstance:",
		UInt(4),
		UInt(0),
		UInt(4),
		UInt(count),
		UInt(first),
	)
}

// In an open pass: draws texture (premultiplied) 1:1 with its top left at rect's, over what is
// there, inside clip and times opacity. Device pixels, whole numbers.
gpu_copy_texture :: proc(renderer: ^Renderer, texture: u32, rect, clip: [4]f32, opacity: f32) {
	source := texture_of(renderer, texture)
	if renderer.pass == nil || renderer.copy_pipeline == nil || source == nil do return
	if texture != 0 && int(texture) < len(renderer.textures) {
		renderer.textures[texture].bound_serial = renderer.serial
	}

	bounds := pass_bounds(renderer)
	x0 := max(rect[0], clip[0], bounds[0])
	y0 := max(rect[1], clip[1], bounds[1])
	x1 := min(rect[0] + rect[2], clip[0] + clip[2], bounds[2])
	y1 := min(rect[1] + rect[3], clip[1] + clip[3], bounds[3])
	if x1 <= x0 || y1 <= y0 do return

	pass := renderer.pass
	at := [4]f32{rect[0], rect[1], opacity, 0}
	msg(nil, pass, "setRenderPipelineState:", renderer.copy_pipeline)
	pass_set_scissor(renderer, {x0, y0, x1 - x0, y1 - y0})
	msg(nil, pass, "setFragmentTexture:atIndex:", source, UInt(0))
	msg(nil, pass, "setFragmentBytes:length:atIndex:", &at, UInt(size_of(at)), UInt(3))
	msg(nil, pass, "drawPrimitives:vertexStart:vertexCount:", UInt(4), UInt(0), UInt(4))

	pass_set_scissor(renderer, renderer.pass_info.scissor)
	renderer.pass_info.bound_fast = false
	msg(
		nil,
		pass,
		"setRenderPipelineState:",
		renderer.pipeline_replace if renderer.pass_info.replace else renderer.pipeline,
	)
}

// The open pass's drawable area as x0, y0, x1, y1: its scissor within the target.
@(private)
pass_bounds :: proc(renderer: ^Renderer) -> [4]f32 {
	view := renderer.pass_info.view
	bounds := [4]f32{0, 0, view[0], view[1]}
	scissor := renderer.pass_info.scissor
	if scissor[2] > 0 {
		bounds[0] = max(bounds[0], scissor[0])
		bounds[1] = max(bounds[1], scissor[1])
		bounds[2] = min(bounds[2], scissor[0] + scissor[2])
		bounds[3] = min(bounds[3], scissor[1] + scissor[3])
	}
	return bounds
}

// Whole pixels, kept inside the target as Metal requires; empty: the whole target.
@(private)
pass_set_scissor :: proc(renderer: ^Renderer, rect: [4]f32) {
	view := renderer.pass_info.view
	x0, y0, x1, y1 := f32(0), f32(0), view[0], view[1]
	if rect[2] > 0 {
		x0 = clamp(rect[0], 0, view[0])
		y0 = clamp(rect[1], 0, view[1])
		x1 = clamp(rect[0] + rect[2], x0, view[0])
		y1 = clamp(rect[1] + rect[3], y0, view[1])
	}
	// Outside the target: a pixel stands for nothing, as Metal wants an area.
	if x1 <= x0 || y1 <= y0 do x0, y0, x1, y1 = 0, 0, 1, 1
	scissor := Mtl_Scissor{UInt(x0), UInt(y0), UInt(x1 - x0), UInt(y1 - y0)}
	msg(nil, renderer.pass, "setScissorRect:", scissor)
}

// In an open pass: only rect (target pixels, whole numbers) is drawn on from now on, and opacity
// layers draw only what lands there; an empty rect lifts it.
gpu_pass_scissor :: proc(renderer: ^Renderer, rect: [4]f32) -> bool {
	if renderer.pass == nil do return false

	renderer.pass_info.scissor = rect
	pass_set_scissor(renderer, rect)
	return true
}

// In an open pass: whether what is drawn next replaces what it covers instead of blending over it.
gpu_pass_replace :: proc(renderer: ^Renderer, replace: bool) {
	if renderer.pass == nil do return

	renderer.pass_info.replace = replace
	renderer.pass_info.bound_fast = false
	msg(
		nil,
		renderer.pass,
		"setRenderPipelineState:",
		renderer.pipeline_replace if replace else renderer.pipeline,
	)
}

gpu_pass_end :: proc(renderer: ^Renderer) {
	renderer.parked = false
	for renderer.pass != nil && len(renderer.pass_stack) > 0 {
		gpu_layer_end(renderer)
	}
	if renderer.pass != nil {
		end_pass(renderer.pass)
		renderer.pass = nil
	}
}

// Gives back the buffers uploads and batches go through, which a heavy frame grew.
gpu_trim :: proc(renderer: ^Renderer) {
	if len(renderer.uploads) > 0 || renderer.pass != nil do return

	poll_completed(renderer)
	for lease_idx := len(renderer.leases) - 1; lease_idx >= 0; lease_idx -= 1 {
		if renderer.leases[lease_idx].serial > renderer.completed do continue

		release(renderer.leases[lease_idx].buffer)
		unordered_remove(&renderer.leases, lease_idx)
	}
	for lease in ([]^Lease{&renderer.instance_lease, &renderer.fast_lease, &renderer.upload_lease}) {
		if lease.buffer == nil || lease.serial == renderer.serial do continue

		if lease.serial <= renderer.completed {
			release(lease.buffer)
		} else {
			append(&renderer.leases, lease^)
		}
		lease^ = {}
	}
	shrink(&renderer.staging)
	release(renderer.read_buffer)
	renderer.read_buffer = nil
}

// Releases idle GPU buffers, doomed objects, and spare CAMetalLayer drawables. Core Animation
// keeps displaying the last presented frame while all unshown full-size IOSurfaces return to the OS.
gpu_trim_idle :: proc(renderer: ^Renderer) {
	if len(renderer.uploads) > 0 || renderer.pass != nil do return

	if renderer.command_buffer != nil do _ = commit(renderer)
	wait_idle(renderer)
	if renderer.fence != nil {
		release(renderer.fence)
		renderer.fence = nil
	}
	// GPU is completely idle and no command buffer is open: every doomed object is safe to free now.
	for doomed in renderer.doomed {
		delete_key(&renderer.bound, (^Mtl_Buffer)(doomed.object))
		release(doomed.object)
	}
	clear(&renderer.doomed)
	gpu_trim(renderer)

	if renderer.layer != nil && renderer.layer_has_drawables && !renderer.layer_trimmed {
		pool := objc_autoreleasePoolPush()
		tx := class("CATransaction")
		msg(nil, tx, "begin")
		msg(nil, tx, "setDisableActions:", NS.BOOL(true))
		msg(nil, renderer.layer, "setDrawableSize:", NS.Size{1, 1})
		msg(nil, tx, "commit")
		_ = msg(Obj, renderer.layer, "nextDrawable")
		objc_autoreleasePoolPop(pool)
		renderer.layer_trimmed = true
		renderer.layer_has_drawables = false
		renderer.drawable_slot_count = 0
	}
}

gpu_capture :: proc(renderer: ^Renderer) -> (pixels: []u8, w, h: u32, ok: bool) {
	ensure_cmd(renderer)
	flush_uploads(renderer)
	if !renderer.main.cleared do gpu_clear_target(renderer, &renderer.main)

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
	// A caller with its own buffer reads again and again; a new copy buffer each time is slow.
	download: Readback
	if into != nil do download.buffer, renderer.read_buffer = renderer.read_buffer, nil
	defer if into != nil {
		renderer.read_buffer = download.buffer
	} else {
		release(download.buffer)
	}

	if !gpu_download(renderer, handle, {0, 0, max_w, max_h}, &download) do return nil, download.w, download.h, false

	fence := gpu_submit_fenced(renderer)
	if fence == nil do return nil, download.w, download.h, false

	gpu_fence_wait(renderer, fence)
	gpu_fence_release(renderer, fence)
	readbacks_mark(renderer, .Recorded, .Ready)

	pixels, ok = download_pixels(renderer, download, into)
	return pixels, download.w, download.h, ok
}

// Records a copy of the texture into a shared buffer on the frame's command buffer: out.buffer
// when it is there and big enough, else a new one.
// region: x, y and the most width and height to read.
gpu_download :: proc(renderer: ^Renderer, handle: u32, region: [4]u32, out: ^Readback) -> bool {
	command_buffer := ensure_cmd(renderer)
	flush_uploads(renderer)
	if renderer.lost || command_buffer == nil || renderer.download_pipeline == nil do return false
	if handle == 0 || int(handle) >= len(renderer.textures) do return false

	source := &renderer.textures[handle]
	if source.texture == nil || source.format == TEX_R8 do return false
	source.bound_serial = renderer.serial

	if region.x >= source.w || region.y >= source.h do return false
	out.w = min(region[2], source.w - region.x)
	out.h = min(region[3], source.h - region.y)
	bytes := int(out.w * out.h * 4)
	if out.buffer != nil && int(msg(UInt, out.buffer, "length")) < bytes {
		release(out.buffer)
		out.buffer = nil
	}
	if out.buffer == nil do out.buffer = new_buffer(renderer, bytes)
	if out.buffer == nil do return false

	size := [4]u32{region.x, region.y, out.w, out.h}
	pool := objc_autoreleasePoolPush()
	encoder := msg(Obj, command_buffer, "computeCommandEncoder")
	msg(nil, encoder, "setComputePipelineState:", renderer.download_pipeline)
	msg(nil, encoder, "setTexture:atIndex:", source.texture, UInt(0))
	msg(nil, encoder, "setBuffer:offset:atIndex:", out.buffer, UInt(0), UInt(0))
	msg(nil, encoder, "setBytes:length:atIndex:", &size, UInt(size_of(size)), UInt(1))
	groups := Mtl_Size{UInt((out.w + 15) / 16), UInt((out.h + 15) / 16), 1}
	msg(nil, encoder, "dispatchThreadgroups:threadsPerThreadgroup:", groups, Mtl_Size{16, 16, 1})
	msg(nil, encoder, "endEncoding")
	objc_autoreleasePoolPop(pool)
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
	if download.buffer == nil do return nil, false

	pixels = readback_destination(into, int(download.w * download.h * 4)) or_return
	copy(pixels, contents(download.buffer)[:len(pixels)])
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
	if renderer.lost do return
	if renderer.direct_frame {
		if !renderer.main.cleared && renderer.frame_tex != nil {
			gpu_clear_target(renderer, &renderer.main)
		}
		drawable := renderer.frame_drawable
		renderer.frame_drawable = nil
		renderer.frame_tex = nil
		renderer.direct_frame = false
		if command_buffer != nil {
			present_d := drawable if show else nil
			if readbacks_count(renderer, .Recorded) > 0 {
				fence := commit(renderer, present_d)
				msg(nil, fence, "retain")
				if !readbacks_submitted(renderer, fence) do renderer.fence = fence
			} else {
				_ = commit(renderer, present_d)
			}
		}
		release(drawable)
		release_doomed(renderer)
		return
	}
	if !renderer.main.cleared do gpu_clear_target(renderer, &renderer.main)
	if command_buffer == nil do return

	target := renderer.textures[renderer.main.texture]
	hidden := renderer.window == nil || .HIDDEN in sdl.GetWindowFlags(renderer.window)
	drawable: Obj
	if show && !hidden do drawable = present_texture(renderer, target, renderer.main.clear)

	// A hidden window doesn't wait for its last frame: MAX_IN_FLIGHT bounds how far it runs ahead.
	if renderer.window == nil || readbacks_count(renderer, .Recorded) > 0 {
		fence := commit(renderer, drawable)
		msg(nil, fence, "retain")
		if !readbacks_submitted(renderer, fence) do renderer.fence = fence
	} else {
		_ = commit(renderer, drawable)
	}
	release(drawable)
	release_doomed(renderer)
}

// Draws texture into the window layer's next drawable, returning the drawable to present.
present_texture :: proc(renderer: ^Renderer, source: Gpu_Texture, clear_color: sdl.FColor) -> Obj {
	if source.texture == nil || renderer.layer == nil || renderer.present_pipeline == nil do return nil

	if renderer.layer_trimmed {
		metal_layer_set_size(renderer.layer, f64(renderer.frame_w), f64(renderer.frame_h))
		renderer.layer_trimmed = false
		renderer.drawable_slot_count = 0
	}
	wait_start := real_ms()
	pool := objc_autoreleasePoolPush()
	drawable := msg(Obj, renderer.layer, "nextDrawable")
	if drawable != nil do msg(nil, drawable, "retain")
	objc_autoreleasePoolPop(pool)
	renderer.sched.waited += real_ms() - wait_start
	if drawable == nil do return nil
	renderer.layer_has_drawables = true

	window := msg(^Mtl_Texture, drawable, "texture")
	copy_w := min(u32(msg(UInt, window, "width")), source.w)
	copy_h := min(u32(msg(UInt, window, "height")), source.h)
	encoder := begin_pass(renderer, renderer.command_buffer, window, 2, clear_color)
	msg(nil, encoder, "setRenderPipelineState:", renderer.present_pipeline)
	msg(nil, encoder, "setViewport:", Mtl_Viewport{0, 0, f64(copy_w), f64(copy_h), 0, 1})
	msg(nil, encoder, "setFragmentTexture:atIndex:", source.texture, UInt(0))
	msg(nil, encoder, "drawPrimitives:vertexStart:vertexCount:", UInt(4), UInt(0), UInt(4))
	end_pass(encoder)
	return drawable
}

gpu_offscreen_show :: proc(renderer: ^Renderer, window: ^sdl.Window) -> bool {
	if renderer.layer != nil do return true

	renderer.metal_view = sdl.Metal_CreateView(window)
	if renderer.metal_view == nil do return false

	renderer.layer = (Obj)(sdl.Metal_GetLayer(renderer.metal_view))
	layer_setup(renderer)
	return renderer.layer != nil
}

gpu_offscreen_present :: proc(renderer: ^Renderer, texture: u32) {
	if ensure_cmd(renderer) == nil do return

	flush_uploads(renderer)
	if renderer.lost do return
	source: Gpu_Texture
	if texture != 0 && int(texture) < len(renderer.textures) do source = renderer.textures[texture]
	drawable := present_texture(renderer, source, {0, 0, 0, 1})
	renderer.fence = commit(renderer, drawable)
	if renderer.fence != nil do msg(nil, renderer.fence, "retain")
	release(drawable)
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
		doom(renderer, storage.buffer)
		storage.buffer = new_buffer(renderer, (capacity + 3) / 4 * 4)
		storage.capacity = capacity
	} else if offset == 0 && in_use(renderer, storage.buffer) {
		// Writing from the start replaces what frames in flight read: they keep the old buffer.
		doom(renderer, storage.buffer)
		storage.buffer = new_buffer(renderer, (storage.capacity + 3) / 4 * 4)
	}
	if storage.buffer == nil do return

	// Writes append or restart at 0, so what passes recorded before read is left as it was.
	mem.copy(contents(storage.buffer)[offset:], data, size)
}

storage_free :: proc(renderer: ^Renderer, storage: ^Storage) {
	doom(renderer, storage.buffer)
}

// A texture of a decoded image with its mip levels.
gpu_create_image :: proc(renderer: ^Renderer, decoded: ^Decoded) -> u32 {
	texture, shared := new_sampled_texture(
		renderer,
		.RGBA8Unorm,
		u32(decoded.w),
		u32(decoded.h),
		u32(decoded.levels),
	)
	if texture == nil do return 0
	if renderer.oom {
		release(texture)
		return 0
	}

	level_start := 0
	for level in 0 ..< u32(decoded.levels) {
		level_w := max(u32(decoded.w) >> level, 1)
		level_h := max(u32(decoded.h) >> level, 1)
		level_bytes := int(level_w * level_h * 4)
		pixels := decoded.pixels[level_start:][:level_bytes]
		if shared {
			msg(
				nil,
				texture,
				"replaceRegion:mipmapLevel:withBytes:bytesPerRow:",
				Mtl_Region{0, 0, 0, UInt(level_w), UInt(level_h), 1},
				UInt(level),
				raw_data(pixels),
				UInt(level_w * 4),
			)
		} else {
			stage_texture(renderer, texture, .RGBA8Unorm, 0, 0, level_w, level_h, pixels, level)
		}
		level_start += level_bytes
	}

	return new_handle(
		renderer,
		{
			texture = texture,
			w = u32(decoded.w),
			h = u32(decoded.h),
			format = TEX_RGBA8,
			shared = shared,
		},
	)
}

gpu_offscreen_open :: proc(renderer: ^Renderer, density: f32) -> bool {
	device := metal_device_open()
	if device == nil do return false
	if renderer_init(renderer, device, nil, .RGBA8Unorm, density) do return true

	renderer_destroy(renderer)
	release(device)
	return false
}

when DUI_TEST {
	// Metal compiles fast enough to start over.
	gpu_offscreen_restart :: proc(renderer: ^Renderer, density: f32) -> bool {
		offscreen_destroy(renderer)
		return offscreen_init(renderer, density)
	}
}

gpu_offscreen_close :: proc(renderer: ^Renderer) {
	device := renderer.device
	renderer_destroy(renderer)
	release(device)
}

// Sends the frame's commands without presenting; the next frame waits for them.
gpu_submit :: proc(renderer: ^Renderer) {
	if ensure_cmd(renderer) == nil do return
	flush_uploads(renderer)
	if renderer.lost do return
	renderer.fence = commit(renderer)
	if renderer.fence != nil do msg(nil, renderer.fence, "retain")
	release_doomed(renderer)
}

// Submits the frame's command buffer, returning a fence that signals when the GPU is through.
gpu_submit_fenced :: proc(renderer: ^Renderer) -> Gpu_Fence {
	if ensure_cmd(renderer) == nil do return nil
	fence := commit(renderer)
	if fence != nil do msg(nil, fence, "retain")
	return fence
}

gpu_fence_wait :: proc(renderer: ^Renderer, fence: Gpu_Fence) {
	wait_start := real_ms()
	msg(nil, fence, "waitUntilCompleted")
	renderer.sched.waited += real_ms() - wait_start
}

gpu_fence_done :: proc(renderer: ^Renderer, fence: Gpu_Fence) -> bool {
	return msg(UInt, fence, "status") >= 4
}

gpu_fence_release :: proc(renderer: ^Renderer, fence: Gpu_Fence) {
	release(fence)
}

gpu_readback_free :: proc(renderer: ^Renderer, buffer: Readback_Buffer) {
	release(buffer)
}

window_device_open :: proc(win: ^Window) -> bool {
	win.gpu_device = metal_device_open()
	if win.gpu_device == nil {
		fmt.eprintln("dui: no Metal device")
		return false
	}
	return renderer_init(&win.gpu, win.gpu_device, win.window, .BGRA8Unorm, window_density(win))
}

window_device_close :: proc(win: ^Window) {
	release(win.gpu_device)
}


// Around the app's own GPU work: the encoders it makes are autoreleased.
gpu_app_begin :: proc() -> rawptr {
	return objc_autoreleasePoolPush()
}

gpu_app_end :: proc(pool: rawptr) {
	objc_autoreleasePoolPop(pool)
}

gpu_stream_bytes :: proc(renderer: ^Renderer) -> (instances, uploads: int) {
	instances = renderer.instance_lease.size + renderer.fast_lease.size
	uploads = renderer.upload_lease.size
	for lease in renderer.leases do uploads += lease.size
	return
}

// Kept buffers are written in place: nothing is staged.
gpu_buffer_write_staged :: proc(renderer: ^Renderer, bytes: int) -> bool {
	return false
}
