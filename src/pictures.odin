package designobo

import "app:design"
import "app:platform"
import "app:render"
import "base:runtime"
import "core:fmt"
import "core:image"
import "core:image/png"
import "core:os"
import "core:slice"
import "core:time"
import "libs:dui"
import sdl "libs:dui/libs/sdl3"

// Pictures of designs, drawn off screen: `designobo screenshot` and Export draw a frame alone,
// `designobo board` a page. CLI commands also measure with the renderer, for frames that fit their
// content.

// Device pixels per point in the CLI's pictures, whatever the display.
PICTURE_DENSITY :: 2

// How long fonts and images may take before a picture is drawn without them.
PICTURE_WAIT_S :: 15

@(private = "file")
POLL_WAIT :: 2 * time.Millisecond

// The renderer of a CLI command, opened once.
cli_renderer_open :: proc() -> string {
	if render.host.gpu != nil do return ""

	context.allocator = runtime.heap_allocator()
	sdl.SetHint(sdl.HINT_MAC_BACKGROUND_APP, "1")
	_ = sdl.SetHintWithPriority(sdl.HINT_VIDEO_DRIVER, "dummy", .OVERRIDE)
	if !sdl.Init({.VIDEO}) do return "can't reach the display"

	when DUI_TEST do test_gpu_cli()
	if !dui.offscreen_init(&render.own_gpu) do return "can't open the GPU"

	platform.platform_init()
	fonts_init()
	if !renderer_start(&render.own_gpu, {1, 1}, PICTURE_DENSITY, alone = true) {
		return "the renderer failed to start"
	}
	canvas_color_load()
	return ""
}

@(private = "file")
cli_poll :: proc() {
	take_fonts(transaction = false)
	render.host_poll()
}

// --- A frame alone.

Picture :: struct {
	crop:   Maybe([4]f64),
	scale:  f64,
	max:    [2]f64, // scaled down to fit, unless 0
	// Set as it's drawn, the pixels heap allocated.
	w, h:   int,
	pixels: []u8,
	x, y:   int,
	late:   f64,
}

// Starts a picture of frame, which read_design read.
picture_open :: proc(designs: ^Designs, frame: ^Design, picture: ^Picture) {
	expanded := design.expand_frame(frame.doc, &designs.library)
	videos_check(expanded)
	render.picture_start(expanded)
	picture.late = render.real_ms() + PICTURE_WAIT_S * 1000
}

// Draws what it can of the picture, a tile at a time: done once it's whole. A picture of nothing
// is done without pixels.
picture_step :: proc(picture: ^Picture) -> (done: bool) {
	late := render.real_ms() > picture.late
	if fonts_pending() && !late do return false

	if picture.pixels == nil {
		size, settled := render.picture_size()
		if !settled && !late do return false
		if !picture_size(picture, size) do return true
	}

	crop := picture.crop.? or_else {}
	tile_w := min(picture.w - picture.x, render.PICTURE_MAX)
	tile_h := min(picture.h - picture.y, render.PICTURE_MAX)
	left := int(crop[0] * picture.scale + 0.5) + picture.x
	top := int(crop[1] * picture.scale + 0.5) + picture.y
	tile, ready := render.picture_draw(picture.scale, left, top, tile_w, tile_h, force = late)
	if !ready do return false

	for row in 0 ..< tile_h {
		at := ((picture.y + row) * picture.w + picture.x) * 4
		copy(picture.pixels[at:], tile[row * tile_w * 4:][:tile_w * 4])
	}

	picture.x += tile_w
	if picture.x >= picture.w {
		picture.x = 0
		picture.y += tile_h
	}
	return picture.y >= picture.h
}

@(private = "file")
picture_size :: proc(picture: ^Picture, size: [2]f64) -> bool {
	shown := size
	if crop, cropped := picture.crop.?; cropped do shown = {crop[2], crop[3]}

	scaled := shown * picture.scale
	if picture.max != {} {
		picture.scale *= min(1, picture.max.x / scaled.x, picture.max.y / scaled.y)
	}
	picture.w = int(shown.x * picture.scale + 0.5)
	picture.h = int(shown.y * picture.scale + 0.5)
	if picture.w <= 0 || picture.h <= 0 {
		return false
	}

	picture.pixels = make([]u8, picture.w * picture.h * 4, runtime.heap_allocator())
	return picture.pixels != nil
}

// A CLI command's picture of frame.
frame_picture :: proc(
	designs: ^Designs,
	frame: ^Design,
	crop: Maybe([4]f64),
	scale: f64,
	max: [2]f64,
) -> (
	picture: Picture,
	err: string,
) {
	if err = cli_renderer_open(); err != "" do return picture, err
	when DUI_TEST do test_gpu_drawing()

	picture = {
		crop  = crop,
		scale = scale,
		max   = max,
	}
	picture_open(designs, frame, &picture)
	for {
		cli_poll()
		render.frame_begin()
		if picture_step(&picture) do break

		time.sleep(POLL_WAIT)
	}

	if picture.pixels == nil do return picture, "the frame has no size"

	return picture, ""
}

// --- A page, in the scene of a CLI command.

// Puts frame in the scene, to be measured or drawn.
scene_put :: proc(designs: ^Designs, frame: ^Design) -> bool {
	if !read_design(designs, frame) do return false

	expanded := design.expand_frame(frame.doc, &designs.library)
	videos_check(expanded)
	render.put_frame(expanded, frame_root(frame, frame_key(frame.id)))
	return true
}

// layer_box is where one of frame's layers is, in the frame's px.
layer_box :: proc(designs: ^Designs, frame: ^Design, layer: string) -> ([4]f64, string) {
	if err := cli_renderer_open(); err != "" do return {}, err

	node := view_layer(frame, layer)
	scene_put(designs, frame)
	scene_lay_out()

	frame_box, _ := frame_rect(frame.id)
	box, found := render.node_world_rect(node)
	if !found {
		return {}, fmt.aprintf("frame %d has no layer %s (tree %d lists them)", frame.id, layer, frame.id)
	}
	if box[2] <= 0 || box[3] <= 0 do return {}, fmt.aprintf("layer %s has no size", layer)

	return {box[0] - frame_box[0], box[1] - frame_box[1], box[2], box[3]}, ""
}

// Waits for the fonts the scene's layout needs.
scene_lay_out :: proc() {
	late := render.real_ms() + PICTURE_WAIT_S * 1000
	for render.real_ms() < late {
		cli_poll()
		render.layout_dirty_frames()
		if !fonts_pending() && !render.fonts_requested() && render.pending_loads() == 0 {
			return
		}

		time.sleep(POLL_WAIT)
	}
}

// Puts page's frames and arrows in the scene and lays them out, seen whole, or the frames of only.
page_open :: proc(designs: ^Designs, page: i64, only: string, w, h: int) -> string {
	if err := cli_renderer_open(); err != "" do return err

	app.designs = designs
	app.page = page
	app.screen = .Editor
	page_frames()
	for frame in app.frames {
		scene_put(designs, frame)
	}
	order_scene()
	scene_lay_out()

	render.state.css_w = f32(w)
	render.state.css_h = f32(h)
	render.state.pixel_ratio = PICTURE_DENSITY
	board_fit(only)
	return ""
}

// The page page_open opened, drawn: straight RGBA, and its size in pixels.
page_picture :: proc() -> (pixels: []u8, w, h: int) {
	when DUI_TEST do test_gpu_drawing()
	late := render.real_ms() + PICTURE_WAIT_S * 1000
	settled := false
	for {
		cli_poll()
		render.host.capture = settled
		render.render_begin(true)
		draw_board_arrows()
		more := render.render_end()
		if settled do break

		busy :=
			more ||
			fonts_pending() ||
			render.fonts_requested() ||
			render.pending_loads() > 0 ||
			render.state.zooming
		settled = !busy || render.real_ms() > late
		if busy do time.sleep(POLL_WAIT)
	}

	return render.host.pixels, int(render.host.pixels_w), int(render.host.pixels_h)
}

// --- PNG.

// Saves straight RGBA as an opaque PNG.
save_png :: proc(path: string, pixels: []u8, w, h: int) -> bool {
	if dir, _ := os.split_path(path); dir != "" {
		_ = os.make_directory_all(dir)
	}

	for at := 3; at < len(pixels); at += 4 {
		pixels[at] = 255
	}

	png_image := picture_image(pixels, w, h)
	return png.save_to_file(path, &png_image, level = .Fastest) == nil
}

picture_image :: proc(pixels: []u8, w, h: int) -> image.Image {
	bytes := slice.into_dynamic(pixels)
	non_zero_resize(&bytes, len(pixels))
	return {width = w, height = h, channels = 4, depth = 8, pixels = bytes}
}
