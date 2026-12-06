package dui

import NS "core:sys/darwin/Foundation"

// Metal objects dui hands to apps doing their own GPU work (Gpu_Region, Draw_Target). Cast them
// to vendor:darwin/Metal's types to use them, e.g. (^MTL.Device)(gpu.device).
@(objc_class = "MTLDevice")
Mtl_Device :: struct {
	using _: NS.Object,
}

@(objc_class = "MTLCommandBuffer")
Mtl_Command_Buffer :: struct {
	using _: NS.Object,
}

@(objc_class = "MTLTexture")
Mtl_Texture :: struct {
	using _: NS.Object,
}

@(objc_class = "MTLBuffer")
Mtl_Buffer :: struct {
	using _: NS.Object,
}

Mtl_Pixel_Format :: enum NS.UInteger {
	Invalid    = 0,
	R8Unorm    = 10,
	RGBA8Unorm = 70,
	BGRA8Unorm = 80,
}
