#+build !js
#+private
package dui

import sdl "libs/sdl3"

TEX_R8 :: 0
TEX_RGBA8 :: 1
TEX_TARGET :: 2

TEX_SLOTS :: 15

Attrib_Format :: enum i32 {
	Float32x4 = 0,
	Unorm8x4  = 1,
	Uint8x4   = 2,
	Uint16x2  = 3,
}

gpu_init :: proc(renderer: ^Renderer) -> bool {
	gpu_attrib(renderer, 0, .Float32x4, offset_of(Instance, rect))
	gpu_attrib(renderer, 1, .Float32x4, offset_of(Instance, radii))
	gpu_attrib(renderer, 2, .Float32x4, offset_of(Instance, clip))
	gpu_attrib(renderer, 3, .Float32x4, offset_of(Instance, clip_radii))
	gpu_attrib(renderer, 4, .Float32x4, offset_of(Instance, uv))
	gpu_attrib(renderer, 5, .Unorm8x4, offset_of(Instance, color0))
	gpu_attrib(renderer, 6, .Unorm8x4, offset_of(Instance, color1))
	gpu_attrib(renderer, 7, .Float32x4, offset_of(Instance, params))
	gpu_attrib(renderer, 8, .Uint8x4, offset_of(Instance, meta))
	gpu_attrib(renderer, 9, .Uint16x2, offset_of(Instance, extra))
	gpu_attrib(renderer, 10, .Float32x4, offset_of(Instance, xform))
	gpu_attrib(renderer, 11, .Float32x4, offset_of(Instance, clip_xform))
	gpu_attrib(renderer, 12, .Float32x4, offset_of(Instance, outer))
	gpu_attrib(renderer, 13, .Float32x4, offset_of(Instance, radii_y))
	gpu_attrib(renderer, 14, .Float32x4, offset_of(Instance, clip_radii_y))

	return gpu_create_pipeline(renderer, size_of(Instance), TEX_SLOTS)
}

// Metal on macOS (scripts/msl.nu), Vulkan elsewhere (scripts/spirv.nu), both from gpu.wgsl.
when ODIN_OS == .Darwin {
	SHADER_VERTEX :: #load("gpu.metal", string)
	SHADER_FRAGMENT :: SHADER_VERTEX
	SHADER_ENTRIES :: [2]cstring{"vs", "fs"}
	SHADER_FORMAT :: sdl.GPUShaderFormat{.MSL}
} else {
	SHADER_VERTEX :: #load("gpu.vert.spv", string)
	SHADER_FRAGMENT :: #load("gpu.frag.spv", string)
	SHADER_ENTRIES :: [2]cstring{"main", "main"}
	SHADER_FORMAT :: sdl.GPUShaderFormat{.SPIRV}
}
