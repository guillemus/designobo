#+private
package dui

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import win "core:sys/windows"
import "core:time"
import sdl "libs/sdl3"

// The Windows clipboard, natively rather than through SDL, which offers text only as
// CF_UNICODETEXT, renders it at copy time and hears other apps' copies only on activation.
// A copy promises CF_UNICODETEXT, "HTML Format" and a UTF-8 format for other dui apps;
// Windows asks for each one when something pastes it (WM_RENDERFORMAT).
HTML_TYPE :: "HTML Format"
FILE_URL_TYPE :: "CF_HDROP"
CONCEALED_TYPE :: "ExcludeClipboardContentFromMonitorProcessing"
UTF8_TYPE :: "CF_UNICODETEXT"
// Exact text between dui apps, NULs included: its byte count, then the bytes.
DUI_TEXT_TYPE :: "dui UTF-8 text"

Clip_Offer :: struct {
	text: string,
	html: string,
	ctx:  runtime.Context,
}

// How often the clipboard asked for the app's latest copy, and whether it answers (tests).
Clip_Promise :: struct {
	calls: int,
	fail:  bool,
}

clip_promise: Clip_Promise

// The app's copy the clipboard holds, until another write replaces it (WM_DESTROYCLIPBOARD).
@(private = "file")
clip_held: ^Clip_Offer

@(private = "file")
clip_window: win.HWND

// Rendering a promised format bumps the clipboard's sequence number on some Windows versions; it
// is not a change.
@(private = "file")
clip_render_bumps: u32

@(private = "file")
Clip_Formats :: struct {
	html, dui_text, png: u32,
}

@(private = "file")
clip_formats: Clip_Formats

clip_read_text :: proc(allocator: mem.Allocator) -> string {
	if !clip_open() do return ""
	defer win.CloseClipboard()

	if win.IsClipboardFormatAvailable(clip_formats.dui_text) {
		// Our own promise's provider failed if this is empty: the other formats would ask it again.
		data := clip_data(clip_formats.dui_text)
		if len(data) < 8 do return ""
		size := min(int((^u64le)(raw_data(data))^), len(data) - 8)
		return strings.clone(string(data[8:][:size]), allocator)
	}
	if data := clip_data(win.CF_UNICODETEXT); data != nil {
		return text_from_utf16(data, allocator)
	}
	if data := clip_data(clip_formats.html); data != nil {
		return html_text(html_fragment(c_text(data)), allocator)
	}
	return ""
}

clip_write :: proc(text, html: string) {
	if !clip_open() do return
	defer win.CloseClipboard()

	// Before the new offer is held: this frees the one it replaces.
	win.EmptyClipboard()
	offer := new(Clip_Offer)
	offer.text = strings.clone(text)
	offer.html = strings.clone(html)
	offer.ctx = context
	clip_held = offer
	clip_promise.calls = 0
	win.SetClipboardData(clip_formats.dui_text, nil)
	win.SetClipboardData(win.CF_UNICODETEXT, nil)
	if html != "" do win.SetClipboardData(clip_formats.html, nil)
}

clip_read_files :: proc(allocator: mem.Allocator) -> []string {
	if !clip_open() do return nil
	defer win.CloseClipboard()

	drop := win.HDROP(win.GetClipboardData(win.CF_HDROP))
	if drop == nil do return nil

	count := win.DragQueryFileW(drop, max(u32), nil, 0)
	files := make([dynamic]string, 0, count, allocator)
	for file_idx in 0 ..< count {
		length := win.DragQueryFileW(drop, file_idx, nil, 0)
		name := make([]u16, length + 1, context.temp_allocator)
		win.DragQueryFileW(drop, file_idx, raw_data(name), length + 1)
		path, _ := win.utf16_to_utf8(name[:length], allocator)
		append(&files, path)
	}
	return files[:]
}

// No primary selection on Windows; SDL keeps one for the app.
clip_write_primary :: proc(text: string) {
	_ = sdl.SetPrimarySelectionText(strings.clone_to_cstring(text, context.temp_allocator))
}

clip_count :: proc() -> int {
	clip_setup()
	return int(win.GetClipboardSequenceNumber() - clip_render_bumps)
}

clip_read_image :: proc(allocator: mem.Allocator) -> (bytes: []u8, mime: string) {
	if !clip_open() do return nil, ""
	defer win.CloseClipboard()

	if data := clip_data(clip_formats.png); len(data) > 0 {
		return clone_bytes(data, allocator), "image/png"
	}
	// Many Windows apps copy an image only as a bitmap, read here as a BMP file.
	for format in ([?]u32{win.CF_DIBV5, win.CF_DIB}) {
		if data := clip_data(format); len(data) > 0 {
			if bmp := bmp_from_dib(data, allocator); bmp != nil do return bmp, "image/bmp"
		}
	}
	return nil, ""
}

clip_write_image_data :: proc(bytes: []u8, mime: string) {
	clip_setup() // registers clip_formats, read below
	switch mime {
	case "image/png":
		clip_put(clip_formats.png, bytes)
	case "image/bmp":
		if len(bytes) > 14 do clip_put(win.CF_DIB, bytes[14:])
	}
}

// Hands Windows the promised formats while the app can still provide them.
clip_promise_resolve :: proc() {
	clip_render_all()
}

script_clip_read :: proc(app: bool, allocator := context.allocator) -> string {
	if app do script_clip.app_reads += 1
	return clip_read_text(allocator)
}

// Empties what a script's app left on the system clipboard, and only that: scripts run beside each
// other. An app run without one keeps its last copy.
script_clip_close :: proc() {
	ours := clip_window != nil && win.GetClipboardOwner() == clip_window
	if clip_scripted && ours && clip_open() {
		win.EmptyClipboard()
		win.CloseClipboard()
	}
	clip_promise = {}
	script_clip = {}
}

// As another Windows app copies text: CF_UNICODETEXT with CRLF line ends, ending at a NUL.
clip_write_string :: proc(text: string) {
	clip_put(win.CF_UNICODETEXT, nil, text)
}

clip_write_data :: proc(bytes: []u8, type: string) {
	clip_setup() // registers clip_formats, read below
	switch type {
	case UTF8_TYPE:
		clip_write_string(string(bytes))
	case HTML_TYPE:
		html := cf_html(string(bytes), context.temp_allocator)
		clip_put(clip_formats.html, transmute([]u8)html)
	case "image/png":
		clip_put(clip_formats.png, bytes)
	}
}

// CF_HDROP: a DROPFILES header with wide paths, then the list of NUL-ended paths and one more NUL.
clip_write_files :: proc(host: ^Sdl_Host, step: string, paths: []string) {
	list := make([dynamic]u16, context.temp_allocator)
	header := [5]u32{20, 0, 0, 0, 1}
	append(&list, ..([^]u16)(&header[0])[:10])
	for path in paths {
		if !os.exists(path) {
			report(host, false, step, fmt.tprintf("no file %s", path))
			return
		}
		full, _ := filepath.abs(path, context.temp_allocator)
		append(&list, ..win.utf8_to_utf16(full, context.temp_allocator))
		append(&list, 0)
	}
	append(&list, 0)
	clip_put(win.CF_HDROP, mem.slice_to_bytes(list[:]))
}

clip_write_image :: proc(host: ^Sdl_Host, step: string, path: string) {
	bytes, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		report(host, false, step, "no such image")
		return
	}
	if len(bytes) < 8 || string(bytes[:8]) != "\x89PNG\r\n\x1a\n" {
		report(host, false, step, "not an image")
		return
	}
	clip_put(clip_formats.png, bytes)
}

clip_types :: proc() -> []string {
	if !clip_open() do return {}
	defer win.CloseClipboard()

	names := make([dynamic]string, context.temp_allocator)
	for format := win.EnumClipboardFormats(0);
	    format != 0;
	    format = win.EnumClipboardFormats(format) {
		append(&names, format_name(format))
	}
	return names[:]
}

pasteboard_type :: proc(name: string) -> string {
	switch strings.to_lower(name, context.temp_allocator) {
	case "text/plain", "cf_unicodetext", "utf8_string", "public.utf8-plain-text":
		return UTF8_TYPE
	case "text/html", "html format", "public.html":
		return HTML_TYPE
	case "text/rtf", "rich text format", "public.rtf":
		return "Rich Text Format"
	case "image/png", "png", "public.png":
		return "PNG"
	case "image/tiff", "cf_dib", "public.tiff":
		return "CF_DIB"
	case "text/uri-list", "cf_hdrop", "public.file-url":
		return FILE_URL_TYPE
	}
	return name
}

// A hidden message-only window owns the app's copies, renders them when asked and hears every
// clipboard change, which it passes on to SDL's loop to wake the app.
@(private = "file")
clip_setup :: proc() {
	if clip_window != nil do return

	clip_formats = {
		html     = win.RegisterClipboardFormatW(win.L(HTML_TYPE)),
		dui_text = win.RegisterClipboardFormatW(win.L(DUI_TEXT_TYPE)),
		png      = win.RegisterClipboardFormatW(win.L("PNG")),
	}
	instance := win.HINSTANCE(win.GetModuleHandleW(nil))
	class := win.WNDCLASSEXW {
		cbSize        = size_of(win.WNDCLASSEXW),
		lpfnWndProc   = on_clip_message,
		hInstance     = instance,
		lpszClassName = win.L("DuiClipboard"),
	}
	win.RegisterClassExW(&class)
	clip_window = win.CreateWindowExW(
		0,
		class.lpszClassName,
		nil,
		0,
		0,
		0,
		0,
		0,
		win.HWND_MESSAGE,
		nil,
		instance,
		nil,
	)
	win.AddClipboardFormatListener(clip_window)
}

// Opened for our window, retried while another app has the clipboard open.
@(private = "file")
clip_open :: proc() -> bool {
	clip_setup()
	for _ in 0 ..< 10 {
		if win.OpenClipboard(clip_window) do return true
		time.sleep(10 * time.Millisecond)
	}
	return false
}

// A format's bytes while the clipboard is open; nil when it has none.
@(private = "file")
clip_data :: proc(format: u32) -> []u8 {
	handle := win.HGLOBAL(win.GetClipboardData(format))
	if handle == nil do return nil

	data := win.GlobalLock(handle)
	if data == nil do return nil

	// The clipboard keeps the memory until it changes, and it can't change while we hold it open.
	win.GlobalUnlock(handle)
	return ([^]u8)(data)[:win.GlobalSize(win.LPVOID(handle))]
}

// Replaces the clipboard with one format, as another app's copy does; text is UTF-16 with CRLF.
@(private = "file")
clip_put :: proc(format: u32, bytes: []u8, text := "") {
	handle := format == win.CF_UNICODETEXT ? global_utf16(text) : global_bytes(bytes)
	if handle == nil || !clip_open() do return
	defer win.CloseClipboard()

	win.EmptyClipboard()
	if win.SetClipboardData(format, handle) == nil do win.GlobalFree(win.LPVOID(handle))
}

@(private = "file")
on_clip_message :: proc "system" (
	window: win.HWND,
	message: win.UINT,
	wparam: win.WPARAM,
	lparam: win.LPARAM,
) -> win.LRESULT {
	switch message {
	case win.WM_RENDERFORMAT:
		if clip_held != nil {
			context = clip_held.ctx
			clip_render(clip_held, u32(wparam))
		}
		return 0

	case win.WM_RENDERALLFORMATS:
		context = runtime.default_context()
		clip_render_all()
		return 0

	case win.WM_DESTROYCLIPBOARD:
		if offer := clip_held; offer != nil {
			context = offer.ctx
			clip_held = nil
			delete(offer.text)
			delete(offer.html)
			free(offer)
		}
		return 0

	case win.WM_CLIPBOARDUPDATE:
		context = runtime.default_context()
		event: sdl.Event
		event.type = .CLIPBOARD_UPDATE
		_ = sdl.PushEvent(&event)
		return 0
	}
	return win.DefWindowProcW(window, message, wparam, lparam)
}

// Renders one promised format while Windows holds the clipboard open for whoever asked.
@(private = "file")
clip_render :: proc(offer: ^Clip_Offer, format: u32) {
	clip_promise.calls += 1
	if clip_promise.fail do return

	handle: win.HANDLE
	switch format {
	case win.CF_UNICODETEXT:
		handle = global_utf16(offer.text)
	case clip_formats.html:
		handle = global_bytes(transmute([]u8)cf_html(offer.html, context.temp_allocator))
	case clip_formats.dui_text:
		size := u64le(len(offer.text))
		handle = global_bytes(mem.ptr_to_bytes(&size), transmute([]u8)offer.text)
	}
	if handle == nil do return

	before := win.GetClipboardSequenceNumber()
	if win.SetClipboardData(format, handle) == nil {
		win.GlobalFree(win.LPVOID(handle))
	}
	clip_render_bumps += win.GetClipboardSequenceNumber() - before
}

// Renders every format the app's copy still owes, as it quits or as Windows asks.
@(private = "file")
clip_render_all :: proc() {
	offer := clip_held
	if offer == nil || clip_promise.fail || !clip_open() do return
	defer win.CloseClipboard()

	if win.GetClipboardOwner() != clip_window do return

	context = offer.ctx
	clip_render(offer, clip_formats.dui_text)
	clip_render(offer, win.CF_UNICODETEXT)
	if offer.html != "" do clip_render(offer, clip_formats.html)
}

// Global memory for the clipboard holding the parts one after the other.
@(private = "file")
global_bytes :: proc(parts: ..[]u8) -> win.HANDLE {
	size := 0
	for part in parts do size += len(part)
	handle := win.GlobalAlloc(win.GMEM_MOVEABLE, uint(max(size, 1)))
	if handle == nil do return nil

	data := ([^]u8)(win.GlobalLock(win.HGLOBAL(handle)))
	at := 0
	for part in parts {
		copy(data[at:size], part)
		at += len(part)
	}
	win.GlobalUnlock(win.HGLOBAL(handle))
	return win.HANDLE(handle)
}

// CF_UNICODETEXT: the text in UTF-16 with CRLF line ends and a NUL at the end.
@(private = "file")
global_utf16 :: proc(text: string) -> win.HANDLE {
	crlf := text
	if bare := bare_newlines(text); bare > 0 {
		out := make([]u8, len(text) + bare)
		crlf = string(out)
		at := 0
		rest := text
		for len(rest) > 0 {
			newline := strings.index_byte(rest, '\n')
			if newline < 0 {
				copy(out[at:], rest)
				break
			}
			copy(out[at:], rest[:newline])
			at += newline
			if newline == 0 || rest[newline - 1] != '\r' {
				out[at] = '\r'
				at += 1
			}
			out[at] = '\n'
			at += 1
			rest = rest[newline + 1:]
		}
	}
	defer if raw_data(crlf) != raw_data(text) do delete(crlf)

	utf8 := (win.LPSTR)(raw_data(crlf))
	units := win.MultiByteToWideChar(win.CP_UTF8, 0, utf8, i32(len(crlf)), nil, 0)
	handle := win.GlobalAlloc(win.GMEM_MOVEABLE, uint(units + 1) * 2)
	if handle == nil do return nil

	wide := ([^]u16)(win.GlobalLock(win.HGLOBAL(handle)))
	win.MultiByteToWideChar(win.CP_UTF8, 0, utf8, i32(len(crlf)), &wide[0], units)
	wide[units] = 0
	win.GlobalUnlock(win.HGLOBAL(handle))
	return win.HANDLE(handle)
}

@(private = "file")
bare_newlines :: proc(text: string) -> int {
	count := 0
	at := 0
	for {
		newline := strings.index_byte(text[at:], '\n')
		if newline < 0 do return count
		at += newline
		if at == 0 || text[at - 1] != '\r' do count += 1
		at += 1
	}
}

// CF_UNICODETEXT as UTF-8 with \n line ends. The text ends at its first NUL, as every Windows app
// reads it.
@(private = "file")
text_from_utf16 :: proc(data: []u8, allocator: mem.Allocator) -> string {
	wide := ([^]u16)(raw_data(data))[:len(data) / 2]
	for unit, unit_idx in wide {
		if unit == 0 {
			wide = wide[:unit_idx]
			break
		}
	}
	if len(wide) == 0 do return ""

	utf16 := win.wstring(raw_data(wide))
	size := win.WideCharToMultiByte(win.CP_UTF8, 0, utf16, i32(len(wide)), nil, 0, nil, nil)
	if size <= 0 do return ""

	out := make([]u8, size, allocator)
	win.WideCharToMultiByte(win.CP_UTF8, 0, utf16, i32(len(wide)), &out[0], size, nil, nil)

	// CRLF to LF in place, a run at a time.
	kept := 0
	read := 0
	for read < len(out) {
		cr := strings.index_byte(string(out[read:]), '\r')
		if cr < 0 {
			copy(out[kept:], out[read:])
			kept += len(out) - read
			break
		}
		copy(out[kept:], out[read:read + cr])
		kept += cr
		read += cr + 1
		if read >= len(out) || out[read] != '\n' {
			out[kept] = '\r'
			kept += 1
		}
	}
	return string(out[:kept])
}

// CF_HTML: a header giving the byte offsets of the document and of the fragment within it.
@(private = "file")
cf_html :: proc(fragment: string, allocator: mem.Allocator) -> string {
	HEADER :: "Version:0.9\r\nStartHTML:%010d\r\nEndHTML:%010d\r\nStartFragment:%010d\r\nEndFragment:%010d\r\n"
	BEFORE :: "<html><body>\r\n<!--StartFragment-->"
	AFTER :: "<!--EndFragment-->\r\n</body></html>"
	header_size := len(fmt.tprintf(HEADER, 0, 0, 0, 0))
	start_fragment := header_size + len(BEFORE)
	end_fragment := start_fragment + len(fragment)
	return fmt.aprintf(
		HEADER + BEFORE + "%s" + AFTER,
		header_size,
		end_fragment + len(AFTER),
		start_fragment,
		end_fragment,
		fragment,
		allocator = allocator,
	)
}

// The fragment a CF_HTML document marks, else its whole HTML part.
@(private = "file")
html_fragment :: proc(data: string) -> string {
	start, end := header_offset(data, "StartFragment:"), header_offset(data, "EndFragment:")
	if start < 0 || end < start || end > len(data) {
		start, end = header_offset(data, "StartHTML:"), header_offset(data, "EndHTML:")
	}
	if start < 0 || end < start || end > len(data) do return data
	return data[start:end]
}

@(private = "file")
header_offset :: proc(data, key: string) -> int {
	at := strings.index(data, key)
	if at < 0 do return -1

	digits := data[at + len(key):]
	end := 0
	for end < len(digits) && digits[end] >= '0' && digits[end] <= '9' do end += 1
	value, ok := strconv.parse_int(digits[:end])
	return value if ok else -1
}

// Bytes up to the first NUL, as C strings on the clipboard end.
@(private = "file")
c_text :: proc(data: []u8) -> string {
	end := strings.index_byte(string(data), 0)
	return string(data[:end]) if end >= 0 else string(data)
}

@(private = "file")
clone_bytes :: proc(data: []u8, allocator: mem.Allocator) -> []u8 {
	out := make([]u8, len(data), allocator)
	copy(out, data)
	return out
}

@(private = "file")
Bmp_File_Header :: struct #packed {
	type:     [2]u8,
	size:     u32le,
	reserved: u32le,
	offset:   u32le,
}

// A BMP file from a DIB: the file header before the DIB's header, colour table and pixels.
@(private = "file")
bmp_from_dib :: proc(dib: []u8, allocator: mem.Allocator) -> []u8 {
	if len(dib) < 40 do return nil

	header_size := int((^u32le)(&dib[0])^)
	bit_count := int((^u16le)(&dib[14])^)
	compression := int((^u32le)(&dib[16])^)
	colors_used := int((^u32le)(&dib[32])^)
	table := colors_used * 4
	switch compression {
	case 0:
		if bit_count <= 8 && colors_used == 0 do table = (1 << uint(bit_count)) * 4
	case 3:
		if header_size == 40 do table = 12
	case 6:
		if header_size == 40 do table = 16
	}
	if header_size + table > len(dib) do return nil

	bmp := make([]u8, 14 + len(dib), allocator)
	file_header := Bmp_File_Header{{'B', 'M'}, u32le(len(bmp)), 0, u32le(14 + header_size + table)}
	copy(bmp, mem.ptr_to_bytes(&file_header))
	copy(bmp[14:], dib)
	return bmp
}

@(private = "file")
format_name :: proc(format: u32) -> string {
	switch format {
	case 1:
		return "CF_TEXT"
	case 2:
		return "CF_BITMAP"
	case 7:
		return "CF_OEMTEXT"
	case win.CF_DIB:
		return "CF_DIB"
	case win.CF_UNICODETEXT:
		return "CF_UNICODETEXT"
	case win.CF_HDROP:
		return "CF_HDROP"
	case 16:
		return "CF_LOCALE"
	case win.CF_DIBV5:
		return "CF_DIBV5"
	}
	name: [256]u16
	length := win.GetClipboardFormatNameW(format, &name[0], len(name))
	if length <= 0 do return fmt.tprintf("format %d", format)
	text, _ := win.utf16_to_utf8(name[:length], context.temp_allocator)
	return text
}
