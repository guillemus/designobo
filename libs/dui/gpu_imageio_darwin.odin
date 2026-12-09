#+build !js
#+private
package dui

import "core:c"
import CF "core:sys/darwin/CoreFoundation"

foreign import accelerate "system:Accelerate.framework"
foreign import corefoundation "system:CoreFoundation.framework"
foreign import coregraphics "system:CoreGraphics.framework"
foreign import imageio "system:ImageIO.framework"

vImage_Buffer :: struct {
	data:      rawptr,
	height:    c.ulong,
	width:     c.ulong,
	row_bytes: c.size_t,
}

K_VIMAGE_HIGH_QUALITY_RESAMPLING :: 32

@(default_calling_convention = "c")
foreign accelerate {
	vImageScale_ARGB8888 :: proc(src, dest: ^vImage_Buffer, temp: rawptr, flags: u32) -> c.long ---
}

CFTypeRef :: distinct rawptr
CGImageRef :: distinct rawptr
CGContextRef :: distinct rawptr
CGColorSpaceRef :: distinct rawptr

CGRect :: struct {
	x, y, w, h: c.double,
}

@(default_calling_convention = "c")
foreign corefoundation {
	kCFBooleanTrue: CFTypeRef
	CFDataCreate :: proc(alloc: rawptr, bytes: [^]u8, length: c.long) -> CFTypeRef ---
	CFNumberCreate :: proc(alloc: rawptr, type: c.long, value: rawptr) -> CFTypeRef ---
	CFDictionaryCreate :: proc(alloc: rawptr, keys: [^]CFTypeRef, values: [^]CFTypeRef, n: c.long, key_cb: rawptr, value_cb: rawptr) -> CFTypeRef ---
	CFRelease :: proc(ref: CFTypeRef) ---
	CFDictionaryGetValue :: proc(dict: CFTypeRef, key: CFTypeRef) -> CFTypeRef ---
	CFNumberGetValue :: proc(num: CFTypeRef, type: c.long, value: rawptr) -> b8 ---
}

@(default_calling_convention = "c")
foreign coregraphics {
	kCGColorSpaceSRGB: CFTypeRef
	CGColorSpaceCreateWithName :: proc(name: CFTypeRef) -> CGColorSpaceRef ---
	CGColorSpaceRelease :: proc(cs: CGColorSpaceRef) ---
	CGBitmapContextCreate :: proc(data: rawptr, w, h, bits: c.size_t, row: c.size_t, cs: CGColorSpaceRef, info: u32) -> CGContextRef ---
	CGContextDrawImage :: proc(ctx: CGContextRef, rect: CGRect, image: CGImageRef) ---
	CGContextRelease :: proc(ctx: CGContextRef) ---
	CGImageGetWidth :: proc(image: CGImageRef) -> c.size_t ---
	CGImageGetHeight :: proc(image: CGImageRef) -> c.size_t ---
	CGImageRelease :: proc(image: CGImageRef) ---
}

@(default_calling_convention = "c")
foreign imageio {
	kCGImageSourceCreateThumbnailFromImageAlways: CFTypeRef
	kCGImageSourceThumbnailMaxPixelSize: CFTypeRef
	kCGImageSourceCreateThumbnailWithTransform: CFTypeRef
	kCGImagePropertyPixelWidth: CFTypeRef
	kCGImagePropertyPixelHeight: CFTypeRef
	kCGImagePropertyOrientation: CFTypeRef
	kCGImagePropertyDPIWidth: CFTypeRef
	CGImageSourceCopyPropertiesAtIndex :: proc(src: CFTypeRef, index: c.size_t, options: CFTypeRef) -> CFTypeRef ---
	CGImageSourceCreateWithData :: proc(data: CFTypeRef, options: CFTypeRef) -> CFTypeRef ---
	CGImageSourceCreateThumbnailAtIndex :: proc(src: CFTypeRef, index: c.size_t, options: CFTypeRef) -> CGImageRef ---
	CGImageSourceCreateImageAtIndex :: proc(src: CFTypeRef, index: c.size_t, options: CFTypeRef) -> CGImageRef ---
}

K_CF_NUMBER_INT :: 9
K_CF_NUMBER_DOUBLE :: 13
K_CG_IMAGE_ALPHA_PREMULTIPLIED_LAST :: 1
K_CG_BITMAP_BYTE_ORDER_32_BIG :: 4 << 12

ORIENTATION_ROTATED_FIRST :: 5
ORIENTATION_ROTATED_LAST :: 8
BASE_DPI :: 72
DENSITY_TOLERANCE :: 0.02

image_size :: proc(bytes: []u8) -> (w, h: int, density: int, ok: bool) {
	if len(bytes) == 0 do return 0, 0, 0, false

	data := CFDataCreate(nil, raw_data(bytes), c.long(len(bytes)))
	if data == nil do return 0, 0, 0, false

	defer CFRelease(data)

	source := CGImageSourceCreateWithData(data, nil)
	if source == nil do return 0, 0, 0, false

	defer CFRelease(source)

	properties := CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
	if properties == nil do return 0, 0, 0, false

	defer CFRelease(properties)

	number :: proc(dictionary, key: CFTypeRef) -> f64 {
		value: f64
		number_ref := CFDictionaryGetValue(dictionary, key)
		if number_ref != nil && CFNumberGetValue(number_ref, K_CF_NUMBER_DOUBLE, &value) {
			return value
		}

		return 0
	}

	w = int(number(properties, kCGImagePropertyPixelWidth))
	h = int(number(properties, kCGImagePropertyPixelHeight))
	if w <= 0 || h <= 0 do return 0, 0, 0, false

	orientation := int(number(properties, kCGImagePropertyOrientation))
	if orientation >= ORIENTATION_ROTATED_FIRST && orientation <= ORIENTATION_ROTATED_LAST {
		w, h = h, w
	}

	density = 1
	ratio := number(properties, kCGImagePropertyDPIWidth) / BASE_DPI
	for candidate in 2 ..= 3 {
		if abs(ratio - f64(candidate)) < DENSITY_TOLERANCE {
			density = candidate
		}
	}

	return w, h, density, true
}

decode_image :: proc(
	bytes: []u8,
	max_px: int,
	allocator := context.allocator,
) -> (
	pixels: []u8,
	w, h: int,
	ok: bool,
) {
	if len(bytes) == 0 do return nil, 0, 0, false

	data := CFDataCreate(nil, raw_data(bytes), c.long(len(bytes)))
	if data == nil do return nil, 0, 0, false

	defer CFRelease(data)

	source := CGImageSourceCreateWithData(data, nil)
	if source == nil do return nil, 0, 0, false

	defer CFRelease(source)

	image: CGImageRef
	if max_px > 0 {
		max_px_c := c.int(max_px)
		max_px_number := CFNumberCreate(nil, K_CF_NUMBER_INT, &max_px_c)
		defer CFRelease(max_px_number)

		keys := [3]CFTypeRef {
			kCGImageSourceCreateThumbnailFromImageAlways,
			kCGImageSourceThumbnailMaxPixelSize,
			kCGImageSourceCreateThumbnailWithTransform,
		}
		values := [3]CFTypeRef{kCFBooleanTrue, max_px_number, kCFBooleanTrue}
		options := CFDictionaryCreate(
			nil,
			&keys[0],
			&values[0],
			3,
			&CF.kTypeDictionaryKeyCallBacks,
			&CF.kTypeDictionaryValueCallBacks,
		)
		defer CFRelease(options)

		image = CGImageSourceCreateThumbnailAtIndex(source, 0, options)
	} else {
		image = CGImageSourceCreateImageAtIndex(source, 0, nil)
	}

	if image == nil do return nil, 0, 0, false

	defer CGImageRelease(image)

	w = int(CGImageGetWidth(image))
	h = int(CGImageGetHeight(image))
	if w <= 0 || h <= 0 do return nil, w, h, false

	pixels = make([]u8, w * h * 4, allocator)
	color_space := CGColorSpaceCreateWithName(kCGColorSpaceSRGB)
	defer CGColorSpaceRelease(color_space)

	bitmap_context := CGBitmapContextCreate(
		raw_data(pixels),
		c.size_t(w),
		c.size_t(h),
		8,
		c.size_t(w * 4),
		color_space,
		K_CG_IMAGE_ALPHA_PREMULTIPLIED_LAST | K_CG_BITMAP_BYTE_ORDER_32_BIG,
	)

	if bitmap_context == nil {
		delete(pixels, allocator)
		return nil, 0, 0, false
	}

	CGContextDrawImage(bitmap_context, {0, 0, c.double(w), c.double(h)}, image)
	CGContextRelease(bitmap_context)

	return pixels, w, h, true
}

scale_rgba :: proc(src: []u8, sw, sh: int, dst: []u8, dw, dh: int) {
	source_buffer := vImage_Buffer{raw_data(src), c.ulong(sh), c.ulong(sw), c.size_t(sw * 4)}
	dest_buffer := vImage_Buffer{raw_data(dst), c.ulong(dh), c.ulong(dw), c.size_t(dw * 4)}
	vImageScale_ARGB8888(&source_buffer, &dest_buffer, nil, K_VIMAGE_HIGH_QUALITY_RESAMPLING)
}
