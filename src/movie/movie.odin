package movie

import "base:intrinsics"
import "core:log"
import "core:os"
import "core:path/filepath"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import objc "core:sys/darwin/ObjectiveC"
import "libs:dui"
import CM "vendor:darwin/CoreMedia"

// Video files through AVFoundation, which decodes what macOS plays: mp4 and mov. A Movie plays one
// file, with its sound, and gives its current frame as a Metal texture over the decoder's own
// memory, so no pixel is copied.

foreign import avfoundation "system:AVFoundation.framework"
foreign import corevideo "system:CoreVideo.framework"
foreign import corefoundation "system:CoreFoundation.framework"
foreign import quartzcore "system:QuartzCore.framework"
foreign import coregraphics "system:CoreGraphics.framework"
foreign import appkit "system:AppKit.framework"

Obj :: ^NS.Object
msg :: intrinsics.objc_send

foreign avfoundation {
	AVMediaTypeVideo: Obj
	AVMediaCharacteristicContainsHDRVideo: Obj
	AVVideoColorPrimaries_ITU_R_709_2: Obj
	AVVideoTransferFunction_ITU_R_709_2: Obj
	AVVideoYCbCrMatrix_ITU_R_709_2: Obj
}

foreign appkit {
	NSImageCompressionFactor: Obj
}

@(default_calling_convention = "c")
foreign coregraphics {
	CGImageCreateCopyWithColorSpace :: proc(image, space: rawptr) -> rawptr ---
	CGImageGetWidth :: proc(image: rawptr) -> uint ---
	CGImageGetHeight :: proc(image: rawptr) -> uint ---
}

@(default_calling_convention = "c")
foreign corevideo {
	kCVPixelBufferPixelFormatTypeKey: Obj
	kCVPixelBufferMetalCompatibilityKey: Obj
	CVMetalTextureCacheCreate :: proc(allocator, attributes: rawptr, device: dui.Native_Device, texture_attributes: rawptr, cache: ^rawptr) -> i32 ---
	CVMetalTextureCacheCreateTextureFromImage :: proc(allocator, cache, image: rawptr, attributes: rawptr, format: dui.Native_Format, w, h, plane: uint, texture: ^rawptr) -> i32 ---
	CVMetalTextureCacheFlush :: proc(cache: rawptr, options: u64) ---
	CVMetalTextureGetTexture :: proc(texture: rawptr) -> dui.Native_Texture ---
	CVPixelBufferGetWidth :: proc(buffer: rawptr) -> uint ---
	CVPixelBufferGetHeight :: proc(buffer: rawptr) -> uint ---
}

@(default_calling_convention = "c")
foreign corefoundation {
	CFRelease :: proc(object: rawptr) ---
}

@(default_calling_convention = "c")
foreign quartzcore {
	CACurrentMediaTime :: proc() -> f64 ---
}

PIXEL_FORMAT_BGRA :: 0x42475241 // 'BGRA'

// Frames kept while the GPU may still read them: the ones in flight, the one shown and one spare.
FRAMES_HELD :: 4

TIME_SCALE :: 60_000

STILL_QUALITY :: 0.9

Error :: enum u8 {
	None,
	Missing,
	Wrong_Type, // a kind of file macOS doesn't play, as webm
	Unplayable, // broken, without video, or in a codec macOS lacks
}

Movie :: struct {
	player:        Obj,
	item:          Obj,
	output:        Obj,
	cache:         rawptr,
	held:          [FRAMES_HELD]rawptr, // CVMetalTextures, which keep the decoder's memory
	held_at:       int,
	unconvertible: bool,
	seconds:       f64,
	// The size of the last frame.
	w, h:          int,
}

movie_open :: proc(path: string, device: dui.Native_Device) -> (movie: Movie, err: Error) {
	NS.scoped_autoreleasepool()

	asset, track, open_err := asset_open(path)
	if open_err != nil do return {}, open_err

	if CVMetalTextureCacheCreate(nil, nil, device, nil, &movie.cache) != 0 {
		return {}, .Unplayable
	}

	movie.seconds = CM.TimeGetSeconds(msg(CM.Time, asset, "duration"))

	attributes := msg(Obj, class("NSMutableDictionary"), "dictionary")
	format := msg(Obj, class("NSNumber"), "numberWithInt:", i32(PIXEL_FORMAT_BGRA))
	metal := msg(Obj, class("NSNumber"), "numberWithBool:", NS.BOOL(true))
	msg(nil, attributes, "setObject:forKey:", format, kCVPixelBufferPixelFormatTypeKey)
	msg(nil, attributes, "setObject:forKey:", metal, kCVPixelBufferMetalCompatibilityKey)

	output := msg(Obj, class("AVPlayerItemVideoOutput"), "alloc")
	movie.output = msg(Obj, output, "initWithPixelBufferAttributes:", attributes)
	item := msg(Obj, class("AVPlayerItem"), "playerItemWithAsset:", asset)
	movie.item = msg(Obj, item, "retain")
	msg(nil, item, "addOutput:", movie.output)
	if composition := asset_composition(asset, track); composition != nil {
		msg(nil, item, "setVideoComposition:", composition)
	}

	player := msg(Obj, class("AVPlayer"), "alloc")
	movie.player = msg(Obj, player, "initWithPlayerItem:", item)
	// The last frame stays at the end.
	msg(nil, movie.player, "setActionAtItemEnd:", NS.Integer(1))
	return movie, nil
}

movie_close :: proc(movie: ^Movie) {
	NS.scoped_autoreleasepool()

	msg(nil, movie.player, "pause")
	msg(nil, movie.item, "removeOutput:", movie.output)
	msg(nil, movie.player, "release")
	msg(nil, movie.item, "release")
	msg(nil, movie.output, "release")
	for held in movie.held {
		if held != nil do CFRelease(held)
	}
	CFRelease(movie.cache)
	movie^ = {}
}

movie_play :: proc(movie: ^Movie) {
	msg(nil, movie.player, "play")
}

movie_pause :: proc(movie: ^Movie) {
	msg(nil, movie.player, "pause")
}

movie_time :: proc(movie: ^Movie) -> f64 {
	return CM.TimeGetSeconds(msg(CM.Time, movie.player, "currentTime"))
}

movie_seek :: proc(movie: ^Movie, seconds: f64) {
	time := CM.TimeMakeWithSeconds(clamp(seconds, 0, movie.seconds), TIME_SCALE)
	exact := CM.TimeMakeWithSeconds(0, TIME_SCALE)
	msg(nil, movie.player, "seekToTime:toleranceBefore:toleranceAfter:", time, exact, exact)
}

movie_mute :: proc(movie: ^Movie, muted: bool) {
	msg(nil, movie.player, "setMuted:", NS.BOOL(muted))
}

// Whether it plays or is about to: false once it reaches its end.
movie_playing :: proc(movie: ^Movie) -> bool {
	return msg(f32, movie.player, "rate") != 0
}

// Whether the file stopped playing for good.
movie_failed :: proc(movie: ^Movie) -> bool {
	FAILED :: 2
	if msg(NS.Integer, movie.item, "status") != FAILED do return false

	NS.scoped_autoreleasepool()
	log.warn("a video stopped playing:", error_text(msg(Obj, movie.item, "error")))
	return true
}

// The frame to show now, nil when it's the one given last.
movie_frame :: proc(movie: ^Movie) -> dui.Native_Texture {
	NS.scoped_autoreleasepool()

	time := msg(CM.Time, movie.output, "itemTimeForHostTime:", CACurrentMediaTime())
	if !msg(NS.BOOL, movie.output, "hasNewPixelBufferForItemTime:", time) do return nil

	buffer := msg(
		rawptr,
		movie.output,
		"copyPixelBufferForItemTime:itemTimeForDisplay:",
		time,
		rawptr(nil),
	)
	if buffer == nil do return nil
	defer CFRelease(buffer)

	w := CVPixelBufferGetWidth(buffer)
	h := CVPixelBufferGetHeight(buffer)
	texture: rawptr
	status := CVMetalTextureCacheCreateTextureFromImage(
		nil,
		movie.cache,
		buffer,
		nil,
		.BGRA8Unorm,
		w,
		h,
		0,
		&texture,
	)
	movie.unconvertible = status != 0
	if movie.unconvertible do return nil

	movie.w = int(w)
	movie.h = int(h)
	oldest := movie.held[movie.held_at]
	if oldest != nil do CFRelease(oldest)
	movie.held[movie.held_at] = texture
	movie.held_at = (movie.held_at + 1) % FRAMES_HELD
	CVMetalTextureCacheFlush(movie.cache, 0)
	return CVMetalTextureGetTexture(texture)
}

// Still is the first frame of a video as a JPEG, upright, in the size the video plays in.
Still :: struct {
	jpeg: []u8,
	w, h: int,
}

still_take :: proc(path: string, allocator := context.allocator) -> (still: Still, err: Error) {
	NS.scoped_autoreleasepool()

	asset, track, open_err := asset_open(path)
	if open_err != nil do return {}, open_err

	generator := msg(Obj, class("AVAssetImageGenerator"), "assetImageGeneratorWithAsset:", asset)
	msg(nil, generator, "setAppliesPreferredTrackTransform:", NS.BOOL(true))
	if composition := asset_composition(asset, track); composition != nil {
		msg(nil, generator, "setVideoComposition:", composition)
	}

	failure: Obj
	image := msg(
		rawptr,
		generator,
		"copyCGImageAtTime:actualTime:error:",
		CM.TimeMakeWithSeconds(0, TIME_SCALE),
		rawptr(nil),
		&failure,
	)
	if image == nil {
		log.warn("no still of a video:", error_text(failure))
		return {}, .Unplayable
	}
	defer CFRelease(image)

	// Playing shows the decoder's pixels as they are, so the still names them sRGB instead of
	// converting them. The space comes from AppKit because dui declares kCGColorSpaceSRGB, and a
	// second declaration of a foreign variable doesn't link in the single-module build that ships.
	srgb := msg(Obj, class("NSColorSpace"), "sRGBColorSpace")
	space := msg(rawptr, srgb, "CGColorSpace")
	if plain := CGImageCreateCopyWithColorSpace(image, space); plain != nil {
		CFRelease(image)
		image = plain
	}

	JPEG :: 3
	quality := msg(Obj, class("NSNumber"), "numberWithDouble:", f64(STILL_QUALITY))
	properties := msg(
		Obj,
		class("NSDictionary"),
		"dictionaryWithObject:forKey:",
		quality,
		NSImageCompressionFactor,
	)
	bitmap := msg(Obj, class("NSBitmapImageRep"), "alloc")
	bitmap = msg(Obj, bitmap, "initWithCGImage:", image)
	defer msg(nil, bitmap, "release")
	data := msg(Obj, bitmap, "representationUsingType:properties:", NS.UInteger(JPEG), properties)
	if data == nil do return {}, .Unplayable

	still.jpeg = data_bytes(data, allocator)
	still.w = int(CGImageGetWidth(image))
	still.h = int(CGImageGetHeight(image))
	return still, nil
}

// bookmark_make is a macOS bookmark of the file at path, nil without one. It finds the file again
// after it's moved or renamed.
bookmark_make :: proc(path: string, allocator := context.allocator) -> []u8 {
	NS.scoped_autoreleasepool()

	data := msg(
		Obj,
		file_url(path),
		"bookmarkDataWithOptions:includingResourceValuesForKeys:relativeToURL:error:",
		NS.UInteger(0),
		Obj(nil),
		Obj(nil),
		rawptr(nil),
	)
	if data == nil do return nil

	return data_bytes(data, allocator)
}

// bookmark_path is where the bookmark's file is now, "" when it's gone or in the Trash.
bookmark_path :: proc(bookmark: []u8, allocator := context.allocator) -> string {
	NS.scoped_autoreleasepool()

	WITHOUT_UI :: 1 << 8
	WITHOUT_MOUNTING :: 1 << 9
	data := msg(
		Obj,
		class("NSData"),
		"dataWithBytes:length:",
		raw_data(bookmark),
		NS.UInteger(len(bookmark)),
	)
	url := msg(
		Obj,
		class("NSURL"),
		"URLByResolvingBookmarkData:options:relativeToURL:bookmarkDataIsStale:error:",
		data,
		NS.UInteger(WITHOUT_UI | WITHOUT_MOUNTING),
		Obj(nil),
		rawptr(nil),
		rawptr(nil),
	)
	if url == nil do return ""

	path := string(msg(cstring, url, "fileSystemRepresentation"))
	if strings.contains(path, "/.Trash/") || !os.exists(path) do return ""

	return strings.clone(path, allocator)
}

// Video files by their extension, also those macOS can't play, which get an error that says so.
path_is_video :: proc(path: string) -> bool {
	switch extension(path) {
	case ".mp4", ".m4v", ".mov", ".webm", ".mkv", ".avi", ".wmv", ".flv", ".ogv":
		return true
	}

	return false
}

@(private)
extension :: proc(path: string) -> string {
	return strings.to_lower(filepath.ext(path), context.temp_allocator)
}

@(private)
asset_open :: proc(path: string) -> (asset, track: Obj, err: Error) {
	if !os.exists(path) do return nil, nil, .Missing

	asset = msg(Obj, class("AVURLAsset"), "URLAssetWithURL:options:", file_url(path), Obj(nil))
	tracks := msg(Obj, asset, "tracksWithMediaType:", AVMediaTypeVideo)
	track = msg(Obj, tracks, "firstObject")
	if track != nil && bool(msg(NS.BOOL, asset, "isPlayable")) do return asset, track, nil

	switch extension(path) {
	case ".mp4", ".m4v", ".mov":
		return nil, nil, .Unplayable
	}

	return nil, nil, .Wrong_Type
}

// The composition that turns a video upright and brings HDR to the screen's plain colours, which
// AVPlayerItemVideoOutput leaves to its reader; nil when the frames are fine as they are.
@(private)
asset_composition :: proc(asset, track: Obj) -> Obj {
	Transform :: struct {
		a, b, c, d, x, y: f64,
	}
	turned := msg(Transform, track, "preferredTransform")
	upright := turned.a == 1 && turned.b == 0 && turned.c == 0 && turned.d == 1
	hdr := msg(NS.BOOL, track, "hasMediaCharacteristic:", AVMediaCharacteristicContainsHDRVideo)
	if upright && !hdr do return nil

	composition := msg(
		Obj,
		class("AVMutableVideoComposition"),
		"videoCompositionWithPropertiesOfAsset:",
		asset,
	)
	msg(nil, composition, "setColorPrimaries:", AVVideoColorPrimaries_ITU_R_709_2)
	msg(nil, composition, "setColorTransferFunction:", AVVideoTransferFunction_ITU_R_709_2)
	msg(nil, composition, "setColorYCbCrMatrix:", AVVideoYCbCrMatrix_ITU_R_709_2)
	return composition
}

@(private)
error_text :: proc(error: Obj) -> string {
	if error == nil do return "no reason given"

	description := msg(Obj, error, "localizedDescription")
	return strings.clone_from(msg(cstring, description, "UTF8String"), context.temp_allocator)
}

@(private)
data_bytes :: proc(data: Obj, allocator := context.allocator) -> []u8 {
	length := int(msg(NS.UInteger, data, "length"))
	bytes := make([]u8, length, allocator)
	copy(bytes, (msg([^]u8, data, "bytes"))[:length])
	return bytes
}

@(private)
file_url :: proc(path: string) -> Obj {
	text := strings.clone_to_cstring(path, context.temp_allocator)
	name := msg(Obj, class("NSString"), "stringWithUTF8String:", text)
	return msg(Obj, class("NSURL"), "fileURLWithPath:", name)
}

@(private)
class :: proc(name: cstring) -> Obj {
	return (Obj)(objc.objc_lookUpClass(name))
}
