package renderer

import sdl "../../vendor/doui/vendor/sdl3"

TEX_R8 :: 0
TEX_RGBA8 :: 1

// Textures one draw can sample besides the gradient ramp: ramp + 15 is the 16 sampled textures
// per shader stage SDL's GPU API allows. More distinct textures split the batch.
TEX_SLOTS :: 15

Attrib_Format :: enum i32 {
	Float32x4 = 0,
	Unorm8x4  = 1,
	Uint8x4   = 2,
	Uint16x2  = 3,
}

// Describes the instance layout to the host and builds the pipeline.
gpu_init :: proc() -> bool {
	gpu_attrib(0, .Float32x4, offset_of(Instance, rect))
	gpu_attrib(1, .Float32x4, offset_of(Instance, radii))
	gpu_attrib(2, .Float32x4, offset_of(Instance, clip))
	gpu_attrib(3, .Float32x4, offset_of(Instance, clip_radii))
	gpu_attrib(4, .Float32x4, offset_of(Instance, uv))
	gpu_attrib(5, .Unorm8x4, offset_of(Instance, color0))
	gpu_attrib(6, .Unorm8x4, offset_of(Instance, color1))
	gpu_attrib(7, .Float32x4, offset_of(Instance, params))
	gpu_attrib(8, .Uint8x4, offset_of(Instance, meta))
	gpu_attrib(9, .Uint16x2, offset_of(Instance, extra))
	gpu_attrib(10, .Float32x4, offset_of(Instance, xform))
	gpu_attrib(11, .Float32x4, offset_of(Instance, clip_xform))
	gpu_attrib(12, .Float32x4, offset_of(Instance, outer))
	gpu_attrib(13, .Float32x4, offset_of(Instance, radii_y))
	gpu_attrib(14, .Float32x4, offset_of(Instance, clip_radii_y))

	return gpu_create_pipeline(SHADER, size_of(Instance), TEX_SLOTS)
}

// gpu.wgsl translated by msl.nu for Metal and spv.nu for Vulkan. Fragment bindings: textures 0 the
// gradient ramp, 1.. the TEX_SLOTS textures of the draw, all through sampler 0; then the glyph
// curve and band storage (curves.odin). Instances are a per-instance vertex buffer.
when ODIN_OS == .Darwin {
	SHADER :: #load("gpu.metal", string)
	SHADER_FORMAT :: sdl.GPUShaderFormat{.MSL}
} else {
	SHADER :: #load("gpu.spv", string)
	SHADER_FORMAT :: sdl.GPUShaderFormat{.SPIRV}
}
