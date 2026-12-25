#+build !js
package dui

import "core:math"
import "core:slice"
import sdl "libs/sdl3"

// What a canvas app draws with besides the UI: the renderer's batch, textures, kept GPU buffers,
// the frame scheduler and the shaper.

Shaped_Flag :: enum u8 {
	Space, // collapsible blank: hangs at line ends
	Break_Before, // a line may break before this glyph (UAX #14)
	Grapheme_Start, // first glyph of a user-perceived character
	Hidden, // nothing to draw: controls, tabs, or text no font has
}
Shaped_Flags :: bit_set[Shaped_Flag;u8]

Shaped_Glyph :: struct {
	id:                 u32,
	cluster:            u32, // byte offset in the paragraph of the glyph's first codepoint
	advance:            f32, // em
	offset_x, offset_y: f32, // em, offset_y up
	face:               u16,
	level:              u8, // bidi embedding level: even is left to right
	flags:              Shaped_Flags,
}

// A paragraph's glyphs in logical order; shaped_glyphs reads them. Valid until the next frame.
Shaped_Text :: struct {
	first, count: u32,
	base_level:   u8, // 1 when the paragraph is right to left
}

// A byte range of the paragraph set in one font, with interned OpenType features (font_features).
Shape_Run :: struct {
	from, to: int,
	font:     Font,
	features: u16,
}

Shape_Options :: struct {
	direction:    Text_Dir,
	no_ligatures: bool,
	// Every glyph at the direction's level: for text already split into bidi runs.
	no_bidi:      bool,
}

Texture :: u32

Texture_Format :: enum u8 {
	R8,
	RGBA8,
}

// How instances map to the target: device = position * scale + offset.
Camera :: struct {
	scale:  f32,
	offset: [2]f32,
}

CAMERA_NONE :: Camera{1, {0, 0}}

// The GPU objects apps doing their own GPU work get (region_gpu, draw_host): Metal's on macOS
// (cast them to vendor:darwin/Metal types), SDL_GPU's elsewhere.
when ODIN_OS == .Darwin {
	Native_Device :: ^Mtl_Device
	Native_Command_Buffer :: ^Mtl_Command_Buffer
	Native_Texture :: ^Mtl_Texture
	Native_Format :: Mtl_Pixel_Format
	Native_Buffer :: ^Mtl_Buffer
} else {
	Native_Device :: ^sdl.GPUDevice
	Native_Command_Buffer :: ^sdl.GPUCommandBuffer
	Native_Texture :: ^sdl.GPUTexture
	Native_Format :: sdl.GPUTextureFormat
	Native_Buffer :: ^sdl.GPUBuffer
}


// The renderer drawing the UI: its window's, or offscreen_ui's; nil outside the native host.
renderer_of :: proc(ui: ^UI) -> ^Renderer {
	if ui.host.shape == shape_tramp do return window_renderer(&(^Sdl_Host)(ui.host.user).win)
	if ui.host.shape == window_shape do return window_renderer((^Window)(ui.host.user))
	if ui.host.shape == gpu_shape do return (^Renderer)(ui.host.user)
	return nil
}

// The frame just painted lacks some text or pictures, which the next ones add: a test's capture of
// the window waits for them.
renderer_unfinished :: proc(renderer: ^Renderer) -> bool {
	return renderer.partial || image_cache_loading(&renderer.images)
}

// What a draw_host callback draws into: the window or an opacity group, in device pixels. dui's
// own pass is closed then, so record your passes on gpu_texture into command_buffer, loading
// what it holds; don't submit. generation is Gpu_Region.generation.
Draw_Target :: struct {
	texture:        Texture,
	size:           [2]u32,
	clip:           [4]f32,
	density:        f32,
	device:         Native_Device,
	command_buffer: Native_Command_Buffer,
	gpu_texture:    Native_Texture,
	format:         Native_Format,
	generation:     u32,
}

draw_target :: proc(renderer: ^Renderer) -> Draw_Target {
	target := current_target(renderer)
	gpu_texture := renderer.textures[target.texture]
	native_tex := gpu_texture.texture
	w, h := gpu_texture.w, gpu_texture.h
	when ODIN_OS == .Darwin {
		if target == &renderer.main && renderer.direct_frame {
			native_tex = renderer.frame_tex
			w, h = renderer.frame_w, renderer.frame_h
		}
	}
	return {
		texture = target.texture,
		size = {w, h},
		clip = renderer.clip,
		density = renderer.density,
		device = renderer.device,
		command_buffer = ensure_cmd(renderer),
		gpu_texture = native_tex,
		format = renderer.format,
		generation = renderer.generation,
	}
}

// The frame's timing, in milliseconds of SDL_GetTicksNS. For your own work in the frame, use the
// renderer's scheduler: sched_kind once, then sched_room before and sched_unit_begin/end around
// each unit.
Frame_Timing :: struct {
	// The frame budget: 1000 / Window.hz, else the display's refresh rate.
	period_ms: f64,
	start_ms:  f64,
	// Spent waiting on the GPU and the swapchain this frame.
	waited_ms: f64,
	// Left of the budget for more work now.
	left_ms:   f64,
}

frame_timing :: proc(renderer: ^Renderer) -> Frame_Timing {
	sched := &renderer.sched
	return {sched.period, sched.start, sched.waited, sched_left(sched)}
}

// Textures

texture_create :: proc(renderer: ^Renderer, w, h: int, format := Texture_Format.RGBA8) -> Texture {
	return gpu_create_texture(renderer, i32(w), i32(h), TEX_R8 if format == .R8 else TEX_RGBA8)
}

// A texture passes draw into and the batch then samples (push_texture), kept across frames.
target_create :: proc(renderer: ^Renderer, w, h: int) -> Texture {
	return gpu_create_target(renderer, u32(w), u32(h))
}

// Pixels row after row, 1 byte (R8) or 4 (RGBA8) each, sent before the next pass.
texture_upload :: proc(renderer: ^Renderer, texture: Texture, x, y, w, h: int, pixels: []u8) {
	if int(texture) >= len(renderer.textures) do return

	format := renderer.textures[texture].format
	bytes_per_pixel := 1 if format == TEX_R8 else 4
	if len(pixels) < w * h * bytes_per_pixel do return

	gpu_texture_upload(renderer, texture, i32(x), i32(y), i32(w), i32(h), format, raw_data(pixels))
}

texture_destroy :: proc(renderer: ^Renderer, texture: Texture) {
	gpu_delete_texture(renderer, texture)
}

texture_size :: proc(renderer: ^Renderer, texture: Texture) -> [2]int {
	if texture == 0 || int(texture) >= len(renderer.textures) do return {}

	return {int(renderer.textures[texture].w), int(renderer.textures[texture].h)}
}

// Changes when the texture is replaced or its cells reused (atlas pages): what was recorded from
// it is stale.
texture_gen :: proc(renderer: ^Renderer, texture: Texture) -> u32 {
	return gpu_texture_gen(renderer, texture)
}

// Says the texture's cells were reused, for an atlas of your own: texture_gen changes.
texture_bump :: proc(renderer: ^Renderer, texture: Texture) {
	gpu_texture_bump(renderer, texture)
}

// A texture of a decoded image with its mip levels.
texture_create_image :: proc(renderer: ^Renderer, decoded: ^Decoded) -> Texture {
	return renderer_image_upload(renderer, decoded)
}

// The texture of opacity layer `depth` (0 is the outermost), at least w*h, for layers in a batch
// of your own: batch_layer opens it, and an instance of kind Layer composites it. 0 when it can't
// be made.
layer_texture :: proc(renderer: ^Renderer, depth: int, w, h: int) -> Texture {
	return gpu_layer_texture(renderer, depth, i32(w), i32(h))
}

// Recording

// Pushes go into `batch` until record_end, e.g. to keep them in a Gpu_Buffer.
record_begin :: proc(renderer: ^Renderer, batch: ^Batch) {
	renderer.batch, batch^ = batch^, renderer.batch
	batch_begin(&renderer.batch)
	renderer.recording += 1
}

record_end :: proc(renderer: ^Renderer, batch: ^Batch) {
	batch_close(&renderer.batch)
	renderer.batch, batch^ = batch^, renderer.batch
	renderer.recording -= 1
}

device_clip_set :: proc(renderer: ^Renderer, clip_px: [4]f32) -> (previous: [4]f32) {
	previous = renderer.clip
	renderer.clip = clip_px
	renderer.clip_radii = {}
	return previous
}

space_set :: proc(renderer: ^Renderer, space: Space) -> (previous: Space) {
	previous = renderer.batch.space
	renderer.batch.space = space
	return previous
}

// Draws what follows up to opacity_layer_end into an offscreen layer, composited with its opacity. Layers
// open and close within one batch.
opacity_layer_begin :: proc(renderer: ^Renderer, rect_px: [4]f32) -> bool {
	depth := len(renderer.layer_stack)
	x0, y0 := math.floor(rect_px[0]), math.floor(rect_px[1])
	x1, y1 := math.ceil(rect_px[0] + rect_px[2]), math.ceil(rect_px[1] + rect_px[3])
	rect := [4]f32{x0, y0, x1 - x0, y1 - y0}
	if rect[2] <= 0 || rect[3] <= 0 do return false

	texture := gpu_layer_texture(renderer, depth, i32(rect[2]), i32(rect[3]))
	if texture == 0 do return false

	batch_layer(&renderer.batch, i32(depth + 1), rect)
	append(&renderer.layer_stack, Open_Layer{texture, rect, renderer.batch.space})
	renderer.batch.space = DEVICE_SPACE
	return true
}

opacity_layer_end :: proc(renderer: ^Renderer, opacity: f32) {
	if len(renderer.layer_stack) == 0 do return

	layer := pop(&renderer.layer_stack)
	batch_layer(&renderer.batch, -1)
	renderer.batch.space = DEVICE_SPACE
	rect := layer.rect
	composite := Instance {
		rect       = rect,
		clip       = renderer.clip,
		clip_radii = renderer.clip_radii,
		uv         = {0, 0, rect[2], rect[3]},
		color0     = {255, 255, 255, 255},
		params     = {0, 0, 0, opacity},
		meta       = {u8(Instance_Kind.Layer), 0, batch_slot(&renderer.batch, layer.texture), 0},
	}
	batch_push(&renderer.batch, composite)
	renderer.batch.space = layer.space
}

// An image by its source (Config.image_source), loaded on first use; drawn once ready.
push_image :: proc(
	renderer: ^Renderer,
	src: string,
	rect_px: Rect,
	uv := Rect{0, 0, 1, 1},
	radius: f32 = 0,
	opacity: f32 = 1,
) -> Image_Info {
	info := gpu_image_info(renderer, src)
	command := Command {
		kind    = .Image,
		rect    = unscale_rect(rect_px, renderer.density),
		uv      = uv,
		image   = src,
		radius  = radius / renderer.density,
		opacity = opacity,
	}
	gpu_draw_image(renderer, command)
	return info
}

// SVG markup rasterised at its drawn size; one-color icons take `color`.
push_svg :: proc(
	renderer: ^Renderer,
	markup: string,
	rect_px: Rect,
	color: Color = {},
	opacity: f32 = 1,
) {
	command := Command {
		kind    = .Svg,
		rect    = unscale_rect(rect_px, renderer.density),
		text    = markup,
		color   = color,
		opacity = opacity,
	}
	gpu_draw_svg(renderer, command)
}

// Glyphs from shaped_glyphs in the order given, from the pen at the baseline, `em` device px.
push_glyphs :: proc(
	renderer: ^Renderer,
	glyphs: []Shaped_Glyph,
	pen: [2]f32,
	em: f32,
	color: Color,
) -> (
	end: [2]f32,
) {
	pen := pen
	for glyph in glyphs {
		if .Hidden not_in glyph.flags {
			x := pen.x + glyph.offset_x * em
			y := pen.y - glyph.offset_y * em
			push_glyph(renderer, int(glyph.face), glyph.id, em, x, y, color)
		}
		pen.x += glyph.advance * em
	}
	return pen
}

// Passes

// A buffer the shader reads glyph curves or bands from.
Storage :: struct {
	buffer:   Native_Buffer,
	capacity: int,
}

// For an app that builds instances with its own gradients and glyph curves instead of pushing
// them through dui: what its passes read in place of dui's ramp and glyph store. Zero takes dui's.
Pass_Own :: struct {
	ramp:   Texture,
	curves: Storage,
	bands:  Storage,
}

// Writes data at offset in a storage of `capacity` bytes, making or growing the buffer first.
storage_upload :: proc(
	renderer: ^Renderer,
	storage: ^Storage,
	offset: int,
	data: []u8,
	capacity: int,
) {
	if len(data) == 0 do return

	gpu_storage_upload(renderer, storage, offset, raw_data(data), len(data), capacity)
}

storage_destroy :: proc(renderer: ^Renderer, storage: ^Storage) {
	storage_free(renderer, storage)
	storage^ = {}
}

@(private = "file")
pass_open_on :: proc(
	renderer: ^Renderer,
	target: Texture,
	camera: Camera,
	clear: Maybe(Color),
	own: Pass_Own,
	replace: bool,
	instances: rawptr,
	size: int,
	buffer: ^Gpu_Buffer = nil,
) -> bool {
	if renderer.recording > 0 || len(renderer.layer_stack) > 0 do return false

	target_ptr := current_target(renderer)
	if target == 0 || target == target_ptr.texture {
		flush(renderer)
	} else {
		text_upload(renderer)
	}
	other: Target
	if target != 0 && target != target_ptr.texture {
		other = {
			texture = target,
			cleared = true,
		}
		target_ptr = &other
	}
	if color, ok := clear.?; ok {
		target_ptr.cleared = false
		target_ptr.clear = {
			f32(color.r) / 255,
			f32(color.g) / 255,
			f32(color.b) / 255,
			f32(color.a) / 255,
		}
	}
	if !gpu_pass_begin(renderer, target_ptr, instances, size, camera_words(camera), own, replace) do return false

	if buffer != nil do gpu_pass_use_buffer(renderer, buffer.handle)
	return true
}

// Opens a pass on target (0: the one the UI draws in) after sending what was uploaded; with
// `clear` it starts from that color, else from what the target holds. On the UI's target, what
// was pushed so far is drawn first, so a draw_host callback's own draws keep their place. Not
// while recording or inside an opacity layer. With `replace`, what is drawn replaces what it
// covers instead of blending over it. With `buffer`, draw_commands draws from its instances.
pass_begin :: proc(
	renderer: ^Renderer,
	target: Texture = 0,
	camera := CAMERA_NONE,
	clear: Maybe(Color) = nil,
	own := Pass_Own{},
	replace := false,
	buffer: ^Gpu_Buffer = nil,
) -> bool {
	return pass_open_on(renderer, target, camera, clear, own, replace, nil, 0, buffer)
}

// In a pass opened with a buffer: draw commands over its instances, opacity layer markers
// included, so a pass can interleave them with draw_buffer.
draw_commands :: proc(renderer: ^Renderer, commands: []Draw_Command) {
	gpu_commands(renderer, commands)
}

// In an open pass: switches between blending and replacing, e.g. to empty cells of an atlas page
// before drawing into them.
pass_replace :: proc(renderer: ^Renderer, replace: bool) {
	gpu_pass_replace(renderer, replace)
}

// In an open pass: only rect (device pixels of the target, whole numbers) is drawn on from now
// on, an empty rect lifts it. False where the backend can't, so draw everything instead.
pass_scissor :: proc(renderer: ^Renderer, rect: [4]f32) -> bool {
	return gpu_pass_scissor(renderer, rect)
}

// In an open pass: draws texture (premultiplied) 1:1 with its top left at `at` (device pixels,
// whole numbers), over what is there, inside clip, times opacity. Metal only.
pass_copy :: proc(
	renderer: ^Renderer,
	texture: Texture,
	at: [2]f32,
	clip: [4]f32,
	opacity: f32 = 1,
) {
	size := texture_size(renderer, texture)
	gpu_copy_texture(renderer, texture, {at.x, at.y, f32(size.x), f32(size.y)}, clip, opacity)
}

pass_end :: proc(renderer: ^Renderer) {
	gpu_pass_end(renderer)
}

// Draws a batch now in a pass of its own.
draw_batch :: proc(
	renderer: ^Renderer,
	batch: ^Batch,
	target: Texture = 0,
	camera := CAMERA_NONE,
	clear: Maybe(Color) = nil,
	own := Pass_Own{},
	replace := false,
) {
	batch_close(batch)
	if len(batch.instances) == 0 && clear == nil do return

	size := len(batch.instances) * size_of(Instance)
	if pass_open_on(
		renderer,
		target,
		camera,
		clear,
		own,
		replace,
		raw_data(batch.instances),
		size,
	) {
		gpu_commands(renderer, batch.commands[:])
		pass_end(renderer)
	}
}

// Kept buffers: instances uploaded once and drawn every frame, with any camera.

Gpu_Buffer :: struct {
	handle:   u32,
	capacity: int,
	count:    int,
	commands: [dynamic]Draw_Command,
	textures: [dynamic][2]u32,
	gens:     [2]u64,
}

buffer_upload :: proc(renderer: ^Renderer, buffer: ^Gpu_Buffer, batch: ^Batch) {
	batch_close(batch)
	clear(&buffer.commands)
	clear(&buffer.textures)
	append(&buffer.commands, ..batch.commands[:])
	for &command in batch.commands {
		for texture in command.textures[:command.used] {
			entry := [2]u32{texture, gpu_texture_gen(renderer, texture)}
			if !slice.contains(buffer.textures[:], entry) do append(&buffer.textures, entry)
		}
	}
	buffer.count = len(batch.instances)
	buffer.gens = {renderer.store.gen, renderer.ramps.gen}
	gpu_buffer_upload(
		renderer,
		&buffer.handle,
		&buffer.capacity,
		raw_data(batch.instances),
		buffer.count * size_of(Instance),
	)
}

// Uploads only instances, for a buffer whose draw commands you keep yourself and hand to
// draw_buffer: buffer_valid and buffer_touch know nothing of what it draws from.
buffer_write :: proc(renderer: ^Renderer, buffer: ^Gpu_Buffer, instances: []Instance) {
	buffer.count = len(instances)
	gpu_buffer_upload(
		renderer,
		&buffer.handle,
		&buffer.capacity,
		raw_data(instances),
		len(instances) * size_of(Instance),
	)
}

// Whether buffer_write of bytes now costs a copy through the staging memory sched_stage_ms
// prices, beside the write itself.
buffer_write_staged :: proc(renderer: ^Renderer, bytes: int) -> bool {
	return renderer.device != nil && gpu_buffer_write_staged(renderer, bytes)
}

// Whether what the buffer draws from is still there: no texture replaced, no atlas page reused.
buffer_valid :: proc(renderer: ^Renderer, buffer: ^Gpu_Buffer) -> bool {
	if buffer.handle == 0 || buffer.gens != {renderer.store.gen, renderer.ramps.gen} do return false

	for entry in buffer.textures {
		if gpu_texture_gen(renderer, entry[0]) != entry[1] do return false
	}
	return true
}

// Keeps the atlas pages and images the buffer draws from for this frame.
buffer_touch :: proc(renderer: ^Renderer, buffer: ^Gpu_Buffer) {
	touch :: proc(atlas: ^Atlas, textures: [][2]u32, frame: u64) {
		for &page in atlas.pages {
			for entry in textures {
				if entry[0] == page.texture do page.last_frame = frame
			}
		}
	}

	touch(&renderer.atlas, buffer.textures[:], renderer.frame)
	touch(&renderer.emoji, buffer.textures[:], renderer.frame)
	for &image in renderer.images.list {
		for entry in buffer.textures {
			if image.texture != 0 && entry[0] == image.texture do image.last_frame = renderer.images.frame
		}
	}
}

// In an open pass: the buffer's own draw commands, or the ones given.
draw_buffer :: proc(
	renderer: ^Renderer,
	buffer: ^Gpu_Buffer,
	camera := CAMERA_NONE,
	commands: []Draw_Command = nil,
) {
	drawn := commands if commands != nil else buffer.commands[:]
	gpu_draw_buffer(renderer, buffer.handle, camera_words(camera), drawn)
}

buffer_destroy :: proc(renderer: ^Renderer, buffer: ^Gpu_Buffer) {
	gpu_buffer_free(renderer, buffer.handle)
	delete(buffer.commands)
	delete(buffer.textures)
	buffer^ = {}
}

// Fonts and shaping

// A style from one font file on disk.
font_load :: proc(renderer: ^Renderer, path: cstring, weight := 400, italic := false) -> Font {
	return add_font(renderer, path, u16(weight), italic)
}

// A file tried, after the text's own fonts, for characters they lack.
font_fallback_load :: proc(renderer: ^Renderer, path: cstring) {
	add_fallback(renderer, path)
}

// A style from font bytes the app keeps alive as long as the renderer; `key` names the file, so
// loading the same key again reuses it.
font_load_bytes :: proc(
	renderer: ^Renderer,
	key: string,
	data: []u8,
	weight := 400,
	italic := false,
) -> Font {
	fonts := &renderer.fonts
	file := file_intern_bytes(fonts, key, data)
	append(&fonts.fonts, face_intern(fonts, file, u16(weight), italic))
	return Font(len(fonts.fonts) - 1)
}

font_fallback_bytes :: proc(renderer: ^Renderer, key: string, data: []u8) {
	fonts := &renderer.fonts
	file := file_intern_bytes(fonts, key, data)
	if len(fonts.files[file].data) > 0 do append(&fonts.fallbacks, file)
}

// Ascent, descent and line gap in em.
font_line_metrics :: proc(renderer: ^Renderer, font: Font) -> (ascent, descent, line_gap: f32) {
	return font_metrics(&renderer.fonts, font)
}

font_features :: proc(renderer: ^Renderer, features: string) -> u16 {
	return feature_intern(&renderer.shaper, features)
}

shape_text :: proc(
	renderer: ^Renderer,
	text: string,
	runs: []Shape_Run,
	options := Shape_Options{},
) -> Shaped_Text {
	return shape_paragraph(renderer, text, runs, options)
}

// One run in one font.
shape_plain :: proc(
	renderer: ^Renderer,
	font: Font,
	text: string,
	options := Shape_Options{},
) -> Shaped_Text {
	runs := [1]Shape_Run{{0, len(text), font, 0}}
	return shape_paragraph(renderer, text, runs[:], options)
}

shaped_glyphs :: proc(renderer: ^Renderer, shaped: Shaped_Text) -> []Shaped_Glyph {
	return pool_glyphs(&renderer.shaper, shaped)
}

// Width in em.
glyphs_width :: proc(glyphs: []Shaped_Glyph) -> f32 {
	width: f32
	for glyph in glyphs {
		width += glyph.advance
	}
	return width
}

// The visual order of a line's glyphs from their levels (UAX #9 L2): indices into `levels`.
bidi_visual_order :: proc(levels: []u8, order: []int) {
	visual_order(levels, order)
}

@(private)
Open_Layer :: struct {
	texture: u32,
	rect:    [4]f32,
	space:   Space,
}

@(private)
camera_words :: proc(camera: Camera) -> [4]f32 {
	return {camera.scale, camera.offset.x, camera.offset.y, 0}
}

@(private)
unscale_rect :: proc(rect: Rect, density: f32) -> Rect {
	return {rect.x / density, rect.y / density, rect.w / density, rect.h / density}
}

// A renderer with a GPU device of its own and no window: exports, thumbnails and tests draw with
// draw_batch into targets and read them back. SDL's video must be initialised (on the main
// thread); without a device only fonts and shaping work, and it returns false.
offscreen_init :: proc(renderer: ^Renderer, density: f32 = 1) -> (gpu: bool) {
	if gpu_offscreen_open(renderer, density) do return true

	renderer^ = {}
	renderer.density = density
	renderer.clip = NO_CLIP
	batch_init(&renderer.batch, context.allocator)
	_ = text_init(renderer)
	return false
}

// Paints UI commands (Output.commands) into the renderer's own w*h target, regions drawn with
// region_gpu included, and returns the target for texture_read.
offscreen_render :: proc(
	renderer: ^Renderer,
	commands: []Command,
	w, h: int,
	clear := Color{},
) -> Texture {
	if renderer.device == nil do return 0

	render(renderer, commands, clear, {i32(w), i32(h)}, direct = false, force_present = true)
	if !renderer.main.cleared do gpu_clear_target(renderer, &renderer.main)
	return renderer.main.texture
}

// Starts a frame you draw yourself on an offscreen renderer, with passes and draw_batch instead of
// offscreen_render; end it with texture_read or offscreen_submit.
offscreen_frame :: proc(renderer: ^Renderer) {
	text_begin_frame(renderer)
	renderer.images.frame = renderer.frame
}

// Sends the frame to the GPU without reading anything back. The next frame waits for it.
offscreen_submit :: proc(renderer: ^Renderer) {
	if renderer.device == nil do return

	text_upload(renderer)
	gpu_submit(renderer)
}

// Shows an offscreen renderer's frames in window, which has no UI of dui's: offscreen_present puts
// a target in it. False when the window can't take them.
offscreen_show :: proc(renderer: ^Renderer, window: ^sdl.Window) -> bool {
	if renderer.device == nil do return false

	return gpu_offscreen_show(renderer, window)
}

// offscreen_submit that also shows target's top left in the window offscreen_show gave, waiting
// for the display's refresh.
offscreen_present :: proc(renderer: ^Renderer, target: Texture) {
	if renderer.device == nil do return

	text_upload(renderer)
	gpu_offscreen_present(renderer, target)
}

// Bytes of the buffers batches' instances and uploads go through (renderer_trim gives them back).
stream_buffer_bytes :: proc(renderer: ^Renderer) -> (instances, uploads: int) {
	if renderer.device == nil do return 0, 0

	return gpu_stream_bytes(renderer)
}

// Gives back the buffers uploads and batches go through, which a heavy frame grew; they grow
// again as needed. Between frames.
renderer_trim :: proc(renderer: ^Renderer) {
	gpu_trim(renderer)
}

when DUI_TEST {
	// Empties an offscreen renderer as if it was opened again, fonts included, but keeps its device and
	// compiled shaders: with software Vulkan those take seconds to make.
	offscreen_restart :: proc(renderer: ^Renderer, density: f32 = 1) -> (gpu: bool) {
		return gpu_offscreen_restart(renderer, density)
	}
}

offscreen_destroy :: proc(renderer: ^Renderer) {
	gpu_offscreen_close(renderer)
	renderer^ = {}
}

// Waits for the GPU and returns a target's pixels, straight RGBA, in the temp allocator. Reading
// frame after frame, give `into` (at least w*h*4 bytes): the pixels go there, and on macOS the
// GPU's copy buffer is kept for the next read until renderer_trim.
texture_read :: proc(
	renderer: ^Renderer,
	texture: Texture,
	into: []u8 = nil,
) -> (
	pixels: []u8,
	w, h: int,
	ok: bool,
) {
	text_upload(renderer)
	pixels_read, read_w, read_h, read_ok := gpu_read_texture(
		renderer,
		texture,
		max(u32),
		max(u32),
		into,
	)
	release_doomed(renderer)
	return pixels_read, int(read_w), int(read_h), read_ok
}
