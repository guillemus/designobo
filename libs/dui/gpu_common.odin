#+build !js
#+private
package dui

import sdl "libs/sdl3"

// What both GPU backends share: texture handles, targets and draw command dispatch.

LAYER_DEPTH :: 8
LAYER_MAX :: 8192

CAMERA_IDENTITY :: [4]f32{1, 0, 0, 0}

Target :: struct {
	texture: u32,
	cleared: bool,
	clear:   sdl.FColor,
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

// Runs a batch's draw commands in the open pass, layer markers included.
gpu_commands :: proc(renderer: ^Renderer, commands: []Draw_Command) {
	for &command in commands {
		switch {
		case command.layer > 0:
			gpu_layer_begin(renderer, int(command.layer) - 1, command.layer_rect)
		case command.layer < 0:
			gpu_layer_end(renderer)
		case:
			gpu_draw(renderer, i32(command.first), i32(command.count), &command.textures[0], i32(command.used))
		}
	}
}
