#+build !js
package dui

// A UI with no window, shaped and drawn by an offscreen renderer (offscreen_init), with
// dui.run's default fonts. Images are file paths unless renderer.image_source reads them.
offscreen_ui :: proc(ui: ^UI, renderer: ^Renderer) {
	ui_init(ui, {user = renderer, platform = .Mac, shape = gpu_shape, image = offscreen_image})
	ui.density = renderer.density
	ui.fonts = load_fonts(renderer, {})
}

// After offscreen_render: true while the render lacked images or glyphs, so build and render the
// frame again.
offscreen_waiting :: proc(renderer: ^Renderer) -> bool {
	arrived := image_cache_poll(&renderer.images)
	return arrived || renderer.partial || decode_pending(renderer.images.decoder) > 0
}

@(private = "file")
offscreen_image :: proc(user: rawptr, src: string) -> Image_Info {
	return gpu_image_info((^Renderer)(user), src)
}

// Another font for Text_Style.font, at a weight of a variable font, e.g. 900.
offscreen_font :: proc(renderer: ^Renderer, path: cstring, weight: u16 = 400) -> Font {
	return add_font(renderer, path, weight)
}
