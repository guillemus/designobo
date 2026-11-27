package resvg

Doc :: distinct rawptr

@(default_calling_convention = "c", link_prefix = "resvg_ffi_")
foreign _ {
	parse :: proc(data: [^]u8, len: uint, color: u32) -> Doc ---
	render :: proc(doc: Doc, w, h, y0, rows: u32, out: [^]u8) -> bool ---
	free :: proc(doc: Doc) ---
}
