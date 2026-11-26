#+build !js
package doui

import "core:math"
import sdl "vendor/sdl3"

Draw_Host :: proc(renderer: ^Renderer, rect_px: Rect, density: f32, user: rawptr)

Renderer :: struct {
	device:         ^sdl.GPUDevice,
	window:         ^sdl.Window,
	format:         sdl.GPUTextureFormat,
	pipeline:       ^sdl.GPUGraphicsPipeline,
	attribs:        [dynamic]sdl.GPUVertexAttribute,
	sampler:        ^sdl.GPUSampler,
	textures:       [dynamic]Gpu_Texture,
	free_handles:   [dynamic]u32,
	doomed:         [dynamic]^sdl.GPUTexture,
	doomed_buffers: [dynamic]^sdl.GPUBuffer,
	empty:          ^sdl.GPUTexture,
	empty_storage:  ^sdl.GPUBuffer,
	instances:      ^sdl.GPUBuffer,
	instances_cap:  int,
	staging:        [dynamic]u8,
	uploads:        [dynamic]Upload,
	transfer:       ^sdl.GPUTransferBuffer,
	transfer_cap:   int,
	command_buffer: ^sdl.GPUCommandBuffer,
	pass:           ^sdl.GPURenderPass,
	fence:          ^sdl.GPUFence,
	main:           Target,
	frame_w:        u32,
	frame_h:        u32,
	ramps:          Ramps,
	batch:          Batch,
	density:        f32,
	clip:           [4]f32,
	groups:         [dynamic]Group,
	group_textures: [dynamic]u32,
	fonts:          Fonts,
	shaper:         Shaper,
	atlas:          Atlas,
	emoji:          Atlas,
	store:          Glyph_Store,
	raster_scratch: Raster_Scratch,
	frame:          u64,
	storage:        [2]^sdl.GPUBuffer,
	storage_cap:    [2]int,
	images:         Images,
	svgs:           Svgs,
	image_source:   Image_Source,
	draw_host:      Draw_Host,
	sched:          Scheduler,
	partial:        bool,
	held:           bool,
	held_since:     f64,
}

push_rect :: proc(
	renderer: ^Renderer,
	rect: Rect,
	fill: Color,
	radius: f32 = 0,
	border: Color = {},
	border_width: f32 = 0,
	sides: [4]f32 = {},
	style: u16 = 0,
	gradient: ^Gradient = nil,
) {
	per_side := sides != {}
	stroke_width := border_width
	if per_side {
		stroke_width = max(sides[0], sides[1], sides[2], sides[3])
	}
	if border.a == 0 {
		stroke_width = 0
	}
	has_gradient := gradient != nil && gradient.count > 0
	if fill.a == 0 && !has_gradient && stroke_width <= 0 do return
	if rect.w <= 0 || rect.h <= 0 do return

	fill_kind := Instance_Fill.None
	if fill.a > 0 {
		fill_kind = .Solid
	}

	instance := Instance {
		rect   = {rect.x, rect.y, rect.w, rect.h},
		radii  = radius,
		clip   = renderer.clip,
		color0 = fill,
		color1 = border,
		params = {QUAD_PAD, stroke_width, 0, 1},
		meta   = {u8(Instance_Kind.Rect), u8(fill_kind), 0, u8(Stroke_Align.Inside)},
		extra  = {0, style},
	}

	if has_gradient {
		instance.meta[1] = u8(Instance_Fill.Gradient)
		instance.uv = gradient_line(gradient.angle, rect.w, rect.h)
		instance.extra.x = ramp_row(renderer, &renderer.ramps, gradient)
		if per_side && stroke_width > 0 {
			gradient_fill := instance
			gradient_fill.params.y = 0
			batch_push(&renderer.batch, gradient_fill)
			instance.meta[1] = u8(Instance_Fill.None)
		}
	}

	if per_side && stroke_width > 0 {
		instance.meta[3] = u8(Stroke_Align.Sides)
		instance.uv = sides
	}
	batch_push(&renderer.batch, instance)
}

push_shadow :: proc(renderer: ^Renderer, rect: Rect, radius, blur: f32, color: Color) {
	if color.a == 0 || rect.w <= 0 || rect.h <= 0 do return

	sigma := blur * 0.5
	instance := Instance {
		rect   = {rect.x, rect.y, rect.w, rect.h},
		radii  = radius,
		clip   = renderer.clip,
		uv     = {-1e6, -1e6, 0, 0},
		color0 = color,
		params = {3 * sigma + QUAD_PAD, 0, sigma, 1},
		meta   = {u8(Instance_Kind.Shadow), 0, 0, 0},
	}
	batch_push(&renderer.batch, instance)
}

push_line :: proc(renderer: ^Renderer, from, to: [2]f32, width: f32, color: Color) {
	delta := to - from
	length := math.sqrt(delta.x * delta.x + delta.y * delta.y)
	if length < MIN_LINE_LENGTH || color.a == 0 || width <= 0 do return

	tangent := delta / length
	normal := [2]f32{-tangent.y, tangent.x}
	extension := width * LINE_CAP_EXTENSION
	local_x := from.x * tangent.x + from.y * tangent.y
	local_y := from.x * normal.x + from.y * normal.y

	instance := Instance {
		rect   = {local_x - extension, local_y - width / 2, length + 2 * extension, width},
		clip   = renderer.clip,
		color0 = color,
		params = {QUAD_PAD, 0, 0, 1},
		meta   = {u8(Instance_Kind.Rect), u8(Instance_Fill.Solid), 0, 0},
	}

	saved_space := renderer.batch.space
	renderer.batch.space.xform = {tangent.x, tangent.y, normal.x, normal.y}
	batch_push(&renderer.batch, instance)
	renderer.batch.space = saved_space
}
