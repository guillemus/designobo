package renderer

// What the app reads back from the renderer besides drawing.

IO_BUFFER_SIZE :: 4096

// Scratch for strings handed back (hit_test ids, error messages).
io_buffer_data: [IO_BUFFER_SIZE]u8

Stats :: struct {
	frame_ms:        f32, // CPU time of the last frame (layout + batching + GPU calls)
	layout_ms:       f32, // last layout pass
	parse_ms:        f32, // last scene/frame/node parse
	instances:       u32,
	draw_calls:      u32,
	glyphs_drawn:    u32,
	glyphs_rastered: u32, // in the last frame
	atlas_pages:     u32,
	frames:          u32,
	nodes:           u32,
	text_nodes:      u32,
	nodes_visited:   u32,
	scene_bytes:     u32, // heap held by frames (nodes, strings, glyph runs)
	cache_bytes:     u32, // heap held by font/glyph/image caches and the batch
	svgs_rastered:   u32, // in the last frame
	svg_pages:       u32,
	image_bytes:     u32, // GPU bytes of loaded image textures
	images_evicted:  u32, // total, by the image budget
	// Raster diagnostics of the last frame: glyph and svg cells rasterised, the time spent
	// rasterising them and in the end-of-frame flush of the atlases.
	frame_index:     u32,
	raster_px:       u32,
	raster_us:       u32,
	flush_us:        u32,
	budget_hit:      u32,
	max_glyph_px:    u32,
	glyphs_vector:   u32, // glyphs drawn from their curves in the last frame
}

result_code :: proc(err: string) -> i32 {
	if err == "" {
		st.error_len = 0
		return 0
	}
	st.error_len = copy(io_buffer_data[:], err)
	return -1
}
