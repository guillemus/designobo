#+build !js
#+private
package doui

import "core:math"
import "core:mem"
import "core:strings"
import sdl "vendor/sdl3"

Image_Source :: proc(src: string, allocator: mem.Allocator) -> ([]u8, bool)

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
	device: ^sdl.GPUDevice,
	window: ^sdl.Window,
	format: sdl.GPUTextureFormat,
	density: f32,
) -> bool {
	renderer.density = density
	renderer.clip = NO_CLIP
	gpu_device_init(renderer, device, window, format)
	if !gpu_init(renderer) {
		return false
	}

	ramps_init(renderer, &renderer.ramps, ramps_reset, context.allocator)
	batch_init(&renderer.batch, context.allocator)
	images_init(renderer)
	renderer.sched.staging = &renderer.staging
	refresh_rate(renderer)
	return text_init(renderer)
}

refresh_rate :: proc(renderer: ^Renderer) {
	hz: f32
	if mode := sdl.GetCurrentDisplayMode(sdl.GetDisplayForWindow(renderer.window)); mode != nil {
		hz = mode.refresh_rate
	}
	sched_set_rate(&renderer.sched, f64(hz))
}

renderer_frame_begin :: proc(renderer: ^Renderer) -> (arrived: bool) {
	sched_begin(&renderer.sched, false)
	return images_poll(renderer)
}

renderer_frame_end :: proc(renderer: ^Renderer) -> (more: bool) {
	refused := sched_end(&renderer.sched)
	return refused || renderer.partial || images_waiting(renderer)
}

renderer_destroy :: proc(renderer: ^Renderer) {
	images_destroy(renderer)
	svgs_destroy(renderer)
	gpu_device_destroy(renderer)
	text_destroy(renderer)
	batch_destroy(&renderer.batch)
	ramps_destroy(&renderer.ramps)
	delete(renderer.groups)
	delete(renderer.group_textures)
}

push_instance :: proc(renderer: ^Renderer, instance: Instance) {
	batch_push(&renderer.batch, instance)
}

push_texture :: proc(renderer: ^Renderer, texture: u32, rect: Rect, uv: [4]f32, radius, opacity: f32, clip: [4]f32) {
	if texture == 0 || opacity <= 0 || rect.w <= 0 || rect.h <= 0 do return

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
	batch_flush(renderer, current_target(renderer))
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
group_texture :: proc(renderer: ^Renderer, depth: int) -> u32 {
	for len(renderer.group_textures) <= depth {
		append(&renderer.group_textures, 0)
	}

	texture := renderer.group_textures[depth]
	existing := renderer.textures[texture]
	if texture != 0 && (existing.w != renderer.frame_w || existing.h != renderer.frame_h) {
		gpu_delete_texture(renderer, texture)
		texture = 0
	}
	if texture == 0 {
		texture = gpu_create_target(renderer, renderer.frame_w, renderer.frame_h)
		renderer.group_textures[depth] = texture
	}
	return texture
}

@(private)
begin_group :: proc(renderer: ^Renderer, opacity: f32) {
	flush(renderer)
	texture := group_texture(renderer, len(renderer.groups))
	append(&renderer.groups, Group{target = {texture = texture}, opacity = opacity})
}

@(private)
end_group :: proc(renderer: ^Renderer) {
	flush(renderer)
	group := pop(&renderer.groups)
	full := Rect{0, 0, f32(renderer.frame_w), f32(renderer.frame_h)}
	push_texture(renderer, group.target.texture, full, {0, 0, 1, 1}, 0, group.opacity, NO_CLIP)
}

@(private)
gpu_draw_host :: proc(renderer: ^Renderer, command: Command) {
	if renderer.draw_host == nil do return

	flush(renderer)
	renderer.draw_host(renderer, scale_rect(command.rect, renderer.density), renderer.density, command.user)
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
	if width < 3 {
		style += 4
	}
	return style
}

render :: proc(renderer: ^Renderer, commands: []Command, clear_color: Color) {
	zone(.Render)

	density := renderer.density
	width, height: i32
	_ = sdl.GetWindowSizeInPixels(renderer.window, &width, &height)
	background := sdl.FColor{f32(clear_color.r) / 255, f32(clear_color.g) / 255, f32(clear_color.b) / 255, 1}
	gpu_begin_frame(renderer, width, height, background)
	batch_begin(&renderer.batch)
	renderer.clip = NO_CLIP
	renderer.partial = false
	text_begin_frame(renderer)

	for command in commands {
		switch command.kind {
		case .Rect:
			rect := scale_rect(command.rect, density)
			sides := command.border_sides
			push_rect(
				renderer,
				rect,
				command.color,
				command.radius * density,
				command.border,
				command.border_width * density,
				[4]f32{sides.top, sides.right, sides.bottom, sides.left} * density,
				stroke_style(command),
				command.gradient,
			)

		case .Shadow:
			rect := scale_rect(command.rect, density)
			push_shadow(renderer, rect, command.radius * density, command.width * density, command.color)

		case .Line:
			push_line(renderer, command.a * density, command.b * density, command.width * density, command.color)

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
			if len(renderer.groups) > 0 {
				end_group(renderer)
			}

		case .Host:
			gpu_draw_host(renderer, command)
		}
	}

	for len(renderer.groups) > 0 {
		end_group(renderer)
	}
	flush(renderer)
	text_end_frame(renderer)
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
	if !ok {
		return false
	}

	surface := sdl.CreateSurfaceFrom(i32(width), i32(height), .RGBA32, raw_data(pixels), i32(width * 4))
	if surface == nil {
		return false
	}
	defer sdl.DestroySurface(surface)

	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	return sdl.SavePNG(surface, cpath)
}
