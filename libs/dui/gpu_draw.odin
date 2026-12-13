#+build !js
package dui

import "core:math"
import sdl "libs/sdl3"

Draw_Host :: proc(renderer: ^Renderer, rect_px: Rect, density: f32, user: rawptr)

@(private)
Prev_Cmd :: struct {
	hash: u64,
	rect: [4]f32, // device px: x0, y0, x1, y1
}

Renderer :: struct {
	// The GPU API's side: SDL_GPU (gpu_sdl.odin) or Metal on macOS (gpu_metal.odin).
	using backend:  Gpu_Backend,
	window:         ^sdl.Window,
	textures:       [dynamic]Gpu_Texture,
	texture_gens:   [dynamic]u32,
	free_handles:   [dynamic]u32,
	staging:        [dynamic]u8,
	view:           [8]f32,
	layers:         [LAYER_DEPTH]u32,
	layer_stack:    [dynamic]Open_Layer,
	main:           Target,
	main_scissor:   [4]f32,
	prev_cmds:      [dynamic]Prev_Cmd,
	cur_cmds:       [dynamic]Prev_Cmd,
	prev_valid:     bool,
	prev_w:         u32,
	prev_h:         u32,
	prev_clear:     Color,
	prev_density:   f32,
	prev_atlas_gen: u32,
	prev_emoji_gen: u32,
	screen_valid:   bool,
	frame_skipped:  bool,
	frame_w:        u32,
	frame_h:        u32,
	ramps:          Ramps,
	batch:          Batch,
	density:        f32,
	clip:           [4]f32,
	groups:         [dynamic]Group,
	group_textures: [dynamic]u32,
	// Box.transform: the open transforms, and from the commands' px to device px.
	frames:         [dynamic]Draw_Frame,
	world:          Mat3,
	warp_textures:  [dynamic]u32,
	fonts:          Fonts,
	shaper:         Shaper,
	atlas:          Atlas,
	emoji:          Atlas,
	store:          Glyph_Store,
	raster_scratch: Raster_Scratch,
	frame:          u64,
	storage:        [2]Storage,
	images:         Image_Cache,
	svgs:           Svgs,
	image_source:   Image_Source,
	draw_host:      Draw_Host,
	gpu_regions:    [dynamic]Gpu_Region_Slot,
	readbacks:      [dynamic]Readback,
	gpu_again:      bool,
	sched:          Scheduler,
	partial:        bool,
	held:           bool,
	held_since:     f64,
	scale:          f32,
	// The app is zooming: glyphs reuse rasters of a nearby size until it settles.
	zooming:        bool,
	recording:      int,
	oom:            bool,
	// The device stopped working; the host recreates it.
	lost:           bool,
	// Goes up each time the host recreates the device; starts at 1.
	generation:     u32,
	// Frames per second the scheduler budgets for, instead of the display's refresh rate.
	hz:             f64,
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
	if border.a == 0 do stroke_width = 0

	has_gradient := gradient != nil && gradient.count > 0
	if fill.a == 0 && !has_gradient && stroke_width <= 0 {
		return
	}
	if rect.w <= 0 || rect.h <= 0 do return

	fill_kind := Instance_Fill.None
	if fill.a > 0 do fill_kind = .Solid

	if !has_gradient && !(per_side && stroke_width > 0) {
		batch := &renderer.batch
		r := [4]f32{rect.x, rect.y, rect.w, rect.h}
		c := renderer.clip
		if shift := batch.space.shift; shift != {} {
			r.xy += shift
			if c.z < 1e8 do c.xy += shift
		}
		if style == 0 && batch_can_fast(batch) {
			dst := batch_alloc_fast(batch)
			dst^ = Fast_Quad {
				rect   = r,
				clip   = c,
				uv     = {radius, stroke_width, 0, 0},
				color0 = fill,
				color1 = border,
				meta   = {u8(Fast_Kind.Rect), 0, 1 if fill.a > 0 else 0, 0},
			}
			return
		}
		dst := batch_alloc(batch)
		dst^ = Instance {
			rect       = r,
			radii      = radius,
			clip       = c,
			color0     = fill,
			color1     = border,
			params     = {QUAD_PAD, stroke_width, 0, 1},
			meta       = {u8(Instance_Kind.Rect), u8(fill_kind), 0, u8(Stroke_Align.Inside)},
			extra      = {0, style},
			xform      = batch.space.xform,
			clip_xform = batch.space.clip_xform,
			outer      = batch.space.outer,
		}
		return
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
	if color.a == 0 || rect.w <= 0 || rect.h <= 0 {
		return
	}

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
	if length < MIN_LINE_LENGTH || color.a == 0 || width <= 0 {
		return
	}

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

	// In a transformed space the line turns within it: device = xform * turn * local.
	saved_space := renderer.batch.space
	shift := saved_space.shift
	start := from + shift
	instance.rect.xy = {
		start.x * tangent.x + start.y * tangent.y - extension,
		start.x * normal.x + start.y * normal.y - width / 2,
	}
	if shift != {} && instance.clip.z < 1e8 do instance.clip.xy += shift
	renderer.batch.space.xform = mat2_mul(
		saved_space.xform,
		{tangent.x, tangent.y, normal.x, normal.y},
	)
	renderer.batch.space.shift = {}
	batch_push(&renderer.batch, instance)
	renderer.batch.space = saved_space
}

push_instance :: proc(renderer: ^Renderer, instance: Instance) {
	batch_push(&renderer.batch, instance)
}

push_texture :: proc(
	renderer: ^Renderer,
	texture: u32,
	rect: Rect,
	uv: [4]f32,
	radius, opacity: f32,
	clip: [4]f32,
) {
	if texture == 0 || opacity <= 0 || rect.w <= 0 || rect.h <= 0 {
		return
	}

	slot := batch_slot(&renderer.batch, texture)
	instance := Instance {
		rect   = {rect.x, rect.y, rect.w, rect.h},
		radii  = radius,
		clip   = clip,
		uv     = uv,
		params = {QUAD_PAD, 0, 0, opacity},
		meta   = {u8(Instance_Kind.Rect), u8(Instance_Fill.Image), slot, 0},
	}
	batch_push(&renderer.batch, instance)
}
