package renderer

// resvg (Rust, in doui's libdoui.a) parses svg markup and rasterises it into premultiplied RGBA.
foreign import svgr "../../vendor/doui/libdoui.a"

Svgr_Doc :: distinct rawptr

@(default_calling_convention = "c")
foreign svgr {
	// color = currentColor as 0xRRGGBBAA. nil when the markup is not a valid svg.
	svgr_parse :: proc(data: [^]u8, len: uint, color: u32) -> Svgr_Doc ---
	// Overwrites out (w*rows*4 bytes) with rows y0..y0+rows of the svg scaled to w*h. false, out
	// cleared, when the svg can't be drawn: geometry too large for tiny-skia, or a panic.
	svgr_render :: proc(doc: Svgr_Doc, w, h, y0, rows: u32, out: [^]u8) -> bool ---
	svgr_free :: proc(doc: Svgr_Doc) ---
}
