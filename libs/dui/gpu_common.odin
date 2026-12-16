#+build !js
#+private
package dui

import "core:math"
import sdl "libs/sdl3"

// What both GPU backends share: texture handles, targets and draw command dispatch.

LAYER_DEPTH :: 16
LAYER_MAX :: 8192
// Texels past a layer pass's rect that it clears, for blurs and filtering to read.
LAYER_PAD :: 32

CAMERA_IDENTITY :: [4]f32{1, 0, 0, 0}

Target :: struct {
	texture: u32,
	cleared: bool,
	clear:   sdl.FColor,
	// Where instances land in the texture; zero is CAMERA_NONE.
	camera:  Camera,
}

@(private)
new_handle :: proc(renderer: ^Renderer, gpu_texture: Gpu_Texture) -> u32 {
	if free_count := len(renderer.free_handles); free_count > 0 {
		handle := pop(&renderer.free_handles)
		renderer.textures[handle] = gpu_texture
		renderer.texture_gens[handle] += 1
		return handle
	}

	append(&renderer.textures, gpu_texture)
	append(&renderer.texture_gens, 1)
	return u32(len(renderer.textures) - 1)
}

gpu_texture_gen :: proc(renderer: ^Renderer, texture: u32) -> u32 {
	if int(texture) < len(renderer.texture_gens) do return renderer.texture_gens[texture]

	return 0
}

// A texture whose pixels changed under the cells drawn from it (an atlas page reused).
gpu_texture_bump :: proc(renderer: ^Renderer, texture: u32) {
	if int(texture) < len(renderer.texture_gens) do renderer.texture_gens[texture] += 1
}

Backdrop_Region :: struct {
	src_x, src_y, dst_x, dst_y, w, h: u32,
}

// The target pixels under rect, through the pass's camera (view: target size, then scale and
// offset at 4..6), clamped to the target and to the layer texture they are copied into.
backdrop_region :: proc(view: [8]f32, rect: [4]f32, layer: Gpu_Texture) -> Backdrop_Region {
	scale := view[4] if view[4] != 0 else 1
	x := int(math.floor(rect[0] * scale + view[5]))
	y := int(math.floor(rect[1] * scale + view[6]))
	w := int(math.ceil(rect[2]))
	h := int(math.ceil(rect[3]))

	dst_x := max(0, -x)
	dst_y := max(0, -y)
	src_x := max(0, x)
	src_y := max(0, y)
	w = min(w - dst_x, int(view[0]) - src_x, int(layer.w) - dst_x)
	h = min(h - dst_y, int(view[1]) - src_y, int(layer.h) - dst_y)
	if w <= 0 || h <= 0 do return {}

	return {u32(src_x), u32(src_y), u32(dst_x), u32(dst_y), u32(w), u32(h)}
}

// Runs a batch's draw commands in the open pass, layer markers included.
gpu_commands :: proc(renderer: ^Renderer, commands: []Draw_Command) {
	for &command, index in commands {
		// A pass under a layer that ends stays shut when the next command opens a pass anyway.
		next_opens := false
		if index + 1 < len(commands) {
			next := commands[index + 1]
			next_opens = next.layer > 0 || next.backdrop > 0
		}
		switch {
		case command.layer > 0:
			scale := command.layer_scale if command.layer_scale > 0 else 1
			texture := command.target
			depth := int(command.layer) - 1
			if texture == 0 && depth < LAYER_DEPTH do texture = renderer.layers[depth]
			gpu_layer_begin(renderer, texture, command.layer_rect, scale, command.reach)
		case command.layer < 0:
			gpu_layer_end(renderer, reopen = !next_opens)
		case command.backdrop > 0:
			gpu_backdrop_copy(
				renderer,
				int(command.backdrop) - 1,
				command.layer_rect,
				reopen = !next_opens,
			)
		case command.copy != 0:
			gpu_copy_texture(
				renderer,
				command.copy,
				command.layer_rect,
				command.copy_clip,
				command.copy_opacity,
			)
		case command.fast:
			gpu_draw_fast(
				renderer,
				i32(command.first),
				i32(command.count),
				&command.textures[0],
				i32(command.used),
			)
		case:
			gpu_draw(
				renderer,
				i32(command.first),
				i32(command.count),
				&command.textures[0],
				i32(command.used),
			)
		}
	}
}
