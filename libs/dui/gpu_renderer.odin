#+build !js
#+private
package dui

import "core:math"
import "core:strings"
import sdl "libs/sdl3"

@(private)
Group :: struct {
	target:  Target,
	opacity: f32,
}

HOLD_MAX_MS :: 150

LINE_CAP_EXTENSION :: 0.35
MIN_LINE_LENGTH :: 0.001
QUAD_PAD :: 1

renderer_init :: proc(
	renderer: ^Renderer,
	device: Native_Device,
	window: ^sdl.Window,
	format: Native_Format,
	density: f32,
) -> bool {
	renderer.density = density
	renderer.clip = NO_CLIP
	if renderer.generation == 0 do renderer.generation = 1
	gpu_device_init(renderer, device, window, format)
	if !gpu_init(renderer) do return false

	ramps_init(renderer, &renderer.ramps, ramps_reset, context.allocator)
	batch_init(&renderer.batch, context.allocator)
	images_init(renderer)
	renderer.sched.staging = &renderer.staging
	refresh_rate(renderer)
	return text_init(renderer)
}

refresh_rate :: proc(renderer: ^Renderer) {
	hz := renderer.hz
	if hz <= 0 {
		mode := sdl.GetCurrentDisplayMode(sdl.GetDisplayForWindow(renderer.window))
		if mode != nil do hz = f64(mode.refresh_rate)
	}
	sched_set_rate(&renderer.sched, hz)
}

renderer_frame_begin :: proc(
	renderer: ^Renderer,
	busy := false,
	start := -1.0,
) -> (
	arrived: bool,
) {
	sched_begin(&renderer.sched, busy, start)
	texture_read_poll(renderer)
	return images_poll(renderer)
}

renderer_frame_end :: proc(renderer: ^Renderer) -> (more: bool) {
	refused := sched_end(&renderer.sched)
	renderer.oom = false
	waiting := renderer.gpu_again || len(renderer.readbacks) > 0 || images_waiting(renderer)
	return refused || renderer.partial || waiting
}

renderer_destroy :: proc(renderer: ^Renderer) {
	readbacks_finish(renderer)
	delete(renderer.layer_stack)
	delete(renderer.gpu_regions)
	images_destroy(renderer)
	svgs_destroy(renderer)
	gpu_device_destroy(renderer)
	text_destroy(renderer)
	batch_destroy(&renderer.batch)
	ramps_destroy(&renderer.ramps)
	delete(renderer.groups)
	delete(renderer.group_textures)
	delete(renderer.frames)
	delete(renderer.warp_textures)
}

@(private)
scale_rect :: proc(rect: Rect, density: f32) -> Rect {
	return {rect.x * density, rect.y * density, rect.w * density, rect.h * density}
}

@(private)
current_target :: proc(renderer: ^Renderer) -> ^Target {
	if group_count := len(renderer.groups); group_count > 0 {
		return &renderer.groups[group_count - 1].target
	}
	return &renderer.main
}

@(private)
flush :: proc(renderer: ^Renderer) {
	sched_unit_begin(&renderer.sched, UNIT_UPLOAD)
	text_upload(renderer)
	sched_unit_end(&renderer.sched)
	space := renderer.batch.space
	batch_flush(renderer, current_target(renderer))
	renderer.batch.space = space
}

@(private)
gpu_set_clip :: proc(renderer: ^Renderer, rect: Rect) {
	if rect.w < 0 {
		renderer.clip = NO_CLIP
		return
	}

	density := renderer.density
	x0 := math.floor(rect.x * density)
	y0 := math.floor(rect.y * density)
	x1 := math.ceil((rect.x + rect.w) * density)
	y1 := math.ceil((rect.y + rect.h) * density)
	renderer.clip = {x0, y0, max(0, x1 - x0), max(0, y1 - y0)}
}

@(private)
group_texture :: proc(renderer: ^Renderer, depth: int, w, h: u32) -> u32 {
	for len(renderer.group_textures) <= depth {
		append(&renderer.group_textures, 0)
	}

	texture := renderer.group_textures[depth]
	existing := renderer.textures[texture]
	size_changed := existing.w != w || existing.h != h
	if texture != 0 && size_changed {
		gpu_delete_texture(renderer, texture)
		texture = 0
	}
	if texture == 0 {
		texture = gpu_create_target(renderer, w, h)
		renderer.group_textures[depth] = texture
	}
	return texture
}

// An opacity group takes the size and camera of the target it opens in: the frame's, or a warped
// transform's (gpu_transform.odin).
@(private)
begin_group :: proc(renderer: ^Renderer, opacity: f32) {
	flush(renderer)
	outer := current_target(renderer)
	w, h := renderer.frame_w, renderer.frame_h
	if outer.camera.scale != 0 {
		w, h = renderer.textures[outer.texture].w, renderer.textures[outer.texture].h
	}
	texture := group_texture(renderer, len(renderer.groups), w, h)
	group := Group {
		target = {texture = texture, camera = outer.camera},
		opacity = opacity,
	}
	append(&renderer.groups, group)
}

@(private)
end_group :: proc(renderer: ^Renderer) {
	flush(renderer)
	group := pop(&renderer.groups)
	size := renderer.textures[group.target.texture]
	full := Rect{0, 0, f32(size.w), f32(size.h)}
	if camera := group.target.camera; camera.scale != 0 {
		full.x, full.y = -camera.offset.x, -camera.offset.y
	}
	space := renderer.batch.space
	renderer.batch.space = DEVICE_SPACE
	push_texture(renderer, group.target.texture, full, {0, 0, 1, 1}, 0, group.opacity, NO_CLIP)
	renderer.batch.space = space
}

@(private)
gpu_draw_host :: proc(renderer: ^Renderer, command: Command) {
	if renderer.draw_host == nil do return

	flush(renderer)
	pool := gpu_app_begin()
	renderer.draw_host(
		renderer,
		scale_rect(command.rect, renderer.density),
		renderer.density,
		command.user,
	)
	gpu_app_end(pool)
}

@(private)
stroke_style :: proc(command: Command) -> u16 {
	style: u16
	switch command.border_style {
	case .Solid:
		return 0
	case .Dashed:
		style = 1
	case .Dotted:
		style = 2
	}

	sides := command.border_sides
	width := command.border_width
	if sides != {} {
		width = max(sides.left, sides.top, sides.right, sides.bottom)
	}

	if width < 3 do style += 4

	return style
}

render :: proc(renderer: ^Renderer, commands: []Command, clear_color: Color, size := [2]i32{}) {
	zone(.Render)

	density := renderer.density
	width, height := size.x, size.y
	if renderer.window != nil do _ = sdl.GetWindowSizeInPixels(renderer.window, &width, &height)
	if renderer.window != nil && renderer.scale > 0 {
		_ = sdl.GetWindowSize(renderer.window, &width, &height)
		scale := renderer.scale / window_units(renderer.window)
		width = i32(math.round(f32(width) * scale))
		height = i32(math.round(f32(height) * scale))
	}
	background := sdl.FColor {
		f32(clear_color.r) / 255,
		f32(clear_color.g) / 255,
		f32(clear_color.b) / 255,
		f32(clear_color.a) / 255,
	}
	gpu_begin_frame(renderer, width, height, background)
	batch_begin(&renderer.batch)
	renderer.clip = NO_CLIP
	clear(&renderer.frames)
	renderer.world = mat3_scale(density, density)
	renderer.partial = false
	text_begin_frame(renderer)
	renderer.images.frame = renderer.frame
	gpu_regions_prepare(renderer, commands)

	for command in commands {
		switch command.kind {
		case .Rect:
			rect := scale_rect(command.rect, renderer.density)
			sides := command.border_sides
			push_rect(
				renderer,
				rect,
				command.color,
				command.radius * renderer.density,
				command.border,
				command.border_width * renderer.density,
				[4]f32{sides.top, sides.right, sides.bottom, sides.left} * renderer.density,
				stroke_style(command),
				command.gradient,
			)

		case .Shadow:
			rect := scale_rect(command.rect, renderer.density)
			push_shadow(
				renderer,
				rect,
				command.radius * renderer.density,
				command.width * renderer.density,
				command.color,
			)

		case .Line:
			push_line(
				renderer,
				command.a * renderer.density,
				command.b * renderer.density,
				command.width * renderer.density,
				command.color,
			)

		case .Text:
			gpu_draw_text(renderer, command)

		case .Clip:
			gpu_set_clip(renderer, command.rect)

		case .Image:
			gpu_draw_image(renderer, command)

		case .Svg:
			gpu_draw_svg(renderer, command)

		case .Group_Begin:
			begin_group(renderer, command.opacity)

		case .Group_End:
			if len(renderer.groups) > 0 do end_group(renderer)

		case .Host:
			gpu_draw_host(renderer, command)

		case .Gpu:
			gpu_region_draw(renderer, command)

		case .Transform_Begin:
			transform_begin(renderer, command)

		case .Transform_End:
			if len(renderer.frames) > 0 do transform_end(renderer)
		}
	}

	for len(renderer.frames) > 0 {
		transform_end(renderer)
	}
	for len(renderer.groups) > 0 {
		end_group(renderer)
	}
	flush(renderer)
	text_end_frame(renderer)
	gpu_regions_end_frame(renderer)
	images_end_frame(renderer)
	svgs_end_frame(renderer)

	if !renderer.partial {
		renderer.held = false
		renderer.held_since = 0
		return
	}

	now := real_ms()
	if renderer.held_since == 0 {
		renderer.held_since = now
	}
	renderer.held = now - renderer.held_since <= HOLD_MAX_MS
}

present :: proc(renderer: ^Renderer) {
	gpu_end_frame(renderer, !renderer.held)
}

screenshot :: proc(renderer: ^Renderer, path: string) -> bool {
	pixels, width, height, ok := gpu_capture(renderer)
	if !ok do return false

	surface := sdl.CreateSurfaceFrom(
		i32(width),
		i32(height),
		.RGBA32,
		raw_data(pixels),
		i32(width * 4),
	)
	if surface == nil do return false

	defer sdl.DestroySurface(surface)

	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	return sdl.SavePNG(surface, cpath)
}
