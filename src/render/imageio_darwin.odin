package renderer

import "../prof"
import "core:c"

// Image decoding through macOS's ImageIO: every format the system reads, scaled down while it
// decodes (as the browser's createImageBitmap did), into premultiplied sRGB RGBA.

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
	kCFTypeDictionaryKeyCallBacks: [6]rawptr
	kCFTypeDictionaryValueCallBacks: [5]rawptr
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

image_size :: proc(bytes: []u8) -> (w, h: int, density: int, ok: bool) {
	if len(bytes) == 0 do return
	data := CFDataCreate(nil, raw_data(bytes), c.long(len(bytes)))
	if data == nil do return
	defer CFRelease(data)
	src := CGImageSourceCreateWithData(data, nil)
	if src == nil do return
	defer CFRelease(src)
	props := CGImageSourceCopyPropertiesAtIndex(src, 0, nil)
	if props == nil do return
	defer CFRelease(props)

	number :: proc(props, key: CFTypeRef) -> f64 {
		v: f64
		if n := CFDictionaryGetValue(props, key); n != nil && CFNumberGetValue(n, K_CF_NUMBER_DOUBLE, &v) do return v
		return 0
	}

	w, h = int(number(props, kCGImagePropertyPixelWidth)), int(number(props, kCGImagePropertyPixelHeight))
	if w <= 0 || h <= 0 do return 0, 0, 0, false
	if o := int(number(props, kCGImagePropertyOrientation)); o >= 5 && o <= 8 do w, h = h, w

	density = 1
	ratio := number(props, kCGImagePropertyDPIWidth) / 72
	for k in 2 ..= 3 do if abs(ratio - f64(k)) < 0.02 do density = k
	return w, h, density, true
}

// Decodes bytes of any image format, its longest side at most max_px (0 = as is).
decode_image :: proc(bytes: []u8, max_px: int, allocator := context.allocator) -> (pixels: []u8, w, h: int, ok: bool) {
	prof.zone("decode image")
	if len(bytes) == 0 {
		return
	}

	data := CFDataCreate(nil, raw_data(bytes), c.long(len(bytes)))
	if data == nil {
		return
	}
	defer CFRelease(data)
	src := CGImageSourceCreateWithData(data, nil)
	if src == nil {
		return
	}
	defer CFRelease(src)

	image: CGImageRef
	if max_px > 0 {
		px := c.int(max_px)
		num := CFNumberCreate(nil, K_CF_NUMBER_INT, &px)
		defer CFRelease(num)
		keys := [3]CFTypeRef {
			kCGImageSourceCreateThumbnailFromImageAlways,
			kCGImageSourceThumbnailMaxPixelSize,
			kCGImageSourceCreateThumbnailWithTransform,
		}
		values := [3]CFTypeRef{kCFBooleanTrue, num, kCFBooleanTrue}
		opts := CFDictionaryCreate(
			nil,
			&keys[0],
			&values[0],
			3,
			&kCFTypeDictionaryKeyCallBacks,
			&kCFTypeDictionaryValueCallBacks,
		)
		defer CFRelease(opts)
		image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts)
	} else {
		image = CGImageSourceCreateImageAtIndex(src, 0, nil)
	}
	if image == nil {
		return
	}
	defer CGImageRelease(image)
	w, h = int(CGImageGetWidth(image)), int(CGImageGetHeight(image))
	if w <= 0 || h <= 0 {
		return
	}

	pixels = make([]u8, w * h * 4, allocator)
	cs := CGColorSpaceCreateWithName(kCGColorSpaceSRGB)
	defer CGColorSpaceRelease(cs)

	ctx := CGBitmapContextCreate(
		raw_data(pixels),
		c.size_t(w),
		c.size_t(h),
		8,
		c.size_t(w * 4),
		cs,
		K_CG_IMAGE_ALPHA_PREMULTIPLIED_LAST | K_CG_BITMAP_BYTE_ORDER_32_BIG,
	)

	if ctx == nil {
		delete(pixels, allocator)
		return nil, 0, 0, false
	}

	CGContextDrawImage(ctx, {0, 0, c.double(w), c.double(h)}, image)
	CGContextRelease(ctx)
	return pixels, w, h, true
}

scale_rgba :: proc(src: []u8, sw, sh: int, dst: []u8, dw, dh: int) {
	s := vImage_Buffer{raw_data(src), c.ulong(sh), c.ulong(sw), c.size_t(sw * 4)}
	d := vImage_Buffer{raw_data(dst), c.ulong(dh), c.ulong(dw), c.size_t(dw * 4)}
	vImageScale_ARGB8888(&s, &d, nil, K_VIMAGE_HIGH_QUALITY_RESAMPLING)
}
