#+build !darwin
#+build !js
#+build !windows
#+private
package dui

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import sdl "libs/sdl3"

// The clipboard through SDL, under MIME types.
HTML_TYPE :: "text/html"
FILE_URL_TYPE :: "text/uri-list"
CONCEALED_TYPE :: "x-kde-passwordManagerHint"
UTF8_TYPE :: "text/plain;charset=utf-8"

// What SDL itself offers text under, so every X11 and Wayland client finds it.
TEXT_TYPES := [?]cstring{UTF8_TYPE, "text/plain", "UTF8_STRING", "TEXT", "STRING"}

CLIP_IMAGE_MIMES := [?]string {
	"image/png",
	"image/tiff",
	"image/jpeg",
	"image/gif",
	"image/webp",
	"image/heic",
}

// One write to the clipboard. SDL asks for its data only when something pastes, and frees it with
// cleanup when another write replaces it.
Clip_Offer :: struct {
	text:   string,
	html:   string,
	data:   []u8,
	mime:   string,
	mime_c: cstring,
	app:    bool,
	ctx:    runtime.Context,
	types:  [dynamic]cstring,
}

// The app's latest copy: how often the clipboard asked for it, and whether it answers (tests).
Clip_Promise :: struct {
	offer: ^Clip_Offer,
	calls: int,
	fail:  bool,
}

clip_promise: Clip_Promise

clip_changes: int
clip_watching: bool

clip_read_text :: proc(allocator: mem.Allocator) -> string {
	// By length, as a C string would end at a NUL in the text.
	if text, ok := clip_get(UTF8_TYPE, context.temp_allocator); ok {
		return strings.clone(string(text), allocator)
	}
	// Our own copy offers UTF-8, so its provider failed: the other types would ask it again.
	if clip_promise.offer != nil do return ""
	if sdl.HasClipboardText() {
		text := sdl.GetClipboardText()
		defer sdl.free(text)
		return strings.clone(string(cstring(text)), allocator)
	}
	if html, ok := clip_get(HTML_TYPE, context.temp_allocator); ok {
		return html_text(string(html), allocator)
	}
	return ""
}

clip_write :: proc(text, html: string) {
	offer := clip_offer()
	offer.text = strings.clone(text)
	offer.html = strings.clone(html)
	offer.app = true
	append(&offer.types, ..TEXT_TYPES[:])
	if html != "" do append(&offer.types, HTML_TYPE)
	clip_promise.offer = offer
	clip_promise.calls = 0
	clip_offer_set(offer)
}

clip_read_files :: proc(allocator: mem.Allocator) -> []string {
	list, ok := clip_get(FILE_URL_TYPE, context.temp_allocator)
	if !ok do return nil

	files := make([dynamic]string, allocator)
	for line in strings.split_lines(string(list), context.temp_allocator) {
		uri := strings.trim_space(line)
		if uri == "" || uri[0] == '#' || !strings.has_prefix(uri, "file://") do continue

		path := uri[len("file://"):]
		if slash := strings.index_byte(path, '/'); slash > 0 do path = path[slash:]
		append(&files, percent_decode(path, allocator))
	}
	return files[:]
}

// SDL reports a new primary selection as a clipboard update; it is not one, so it isn't counted.
clip_write_primary :: proc(text: string) {
	clip_primary_writing = true
	_ = sdl.SetPrimarySelectionText(strings.clone_to_cstring(text, context.temp_allocator))
	clip_primary_writing = false
}

clip_primary_writing: bool

// SDL has no change count; its clipboard events count the changes instead.
clip_count :: proc() -> int {
	if !clip_watching {
		clip_watching = true
		_ = sdl.AddEventWatch(clip_watch_event, nil)
	}
	return clip_changes
}

clip_read_image :: proc(allocator: mem.Allocator) -> (bytes: []u8, mime: string) {
	for type in CLIP_IMAGE_MIMES {
		if data, ok := clip_get(type, allocator); ok && len(data) > 0 {
			return data, type
		}
	}
	return nil, ""
}

clip_write_image_data :: proc(bytes: []u8, mime: string) {
	offer := clip_offer()
	offer.data = make([]u8, len(bytes))
	copy(offer.data, bytes)
	clip_offer_mime(offer, mime)
	clip_offer_set(offer)
}

// X11 and Wayland clipboards end with the app; SDL hands them to a clipboard manager if one runs.
clip_promise_resolve :: proc() {}

script_clip_read :: proc(app: bool, allocator := context.allocator) -> string {
	if app do script_clip.app_reads += 1
	return clip_read_text(allocator)
}

script_clip_close :: proc() {
	_ = sdl.ClearClipboardData()
	clip_promise = {}
	script_clip = {}
}

clip_write_string :: proc(text: string) {
	_ = sdl.SetClipboardText(strings.clone_to_cstring(text, context.temp_allocator))
}

clip_write_data :: proc(bytes: []u8, type: string) {
	offer := clip_offer()
	offer.data = make([]u8, len(bytes))
	copy(offer.data, bytes)
	if type == UTF8_TYPE {
		offer.mime = strings.clone(type)
		append(&offer.types, ..TEXT_TYPES[:])
	} else {
		clip_offer_mime(offer, type)
	}
	clip_offer_set(offer)
}

clip_write_files :: proc(host: ^Sdl_Host, step: string, paths: []string) {
	list := strings.builder_make(context.temp_allocator)
	for path in paths {
		if !os.exists(path) {
			report(host, false, step, fmt.tprintf("no file %s", path))
			return
		}
		full, _ := filepath.abs(path, context.temp_allocator)
		strings.write_string(&list, "file://")
		percent_encode(&list, full)
		strings.write_string(&list, "\r\n")
	}
	clip_write_data(list.buf[:], FILE_URL_TYPE)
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
	clip_write_data(bytes, "image/png")
}

clip_types :: proc() -> []string {
	count: uint
	types := sdl.GetClipboardMimeTypes(&count)
	if types == nil do return {}
	defer sdl.free(types)

	names := make([]string, int(count), context.temp_allocator)
	for &name, type_idx in names {
		name = strings.clone(string(cstring(types[type_idx])), context.temp_allocator)
	}
	return names
}

pasteboard_type :: proc(name: string) -> string {
	switch strings.to_lower(name, context.temp_allocator) {
	case "text/plain", "cf_unicodetext", "utf8_string", "public.utf8-plain-text":
		return UTF8_TYPE
	case "text/html", "html format", "public.html":
		return HTML_TYPE
	case "text/rtf", "rich text format", "public.rtf":
		return "text/rtf"
	case "image/png", "png", "public.png":
		return "image/png"
	case "image/tiff", "cf_dib", "public.tiff":
		return "image/tiff"
	case "text/uri-list", "cf_hdrop", "public.file-url":
		return FILE_URL_TYPE
	}
	return name
}

@(private = "file")
clip_get :: proc(mime: string, allocator: mem.Allocator) -> ([]u8, bool) {
	cmime := strings.clone_to_cstring(mime, context.temp_allocator)
	// No HasClipboardData first: on X11 it fetches the data too, asking a provider twice.
	size: uint
	data := sdl.GetClipboardData(cmime, &size)
	if data == nil do return nil, false
	defer sdl.free(data)

	bytes := make([]u8, int(size), allocator)
	copy(bytes, ([^]u8)(data)[:size])
	return bytes, true
}

@(private = "file")
clip_offer :: proc() -> ^Clip_Offer {
	offer := new(Clip_Offer)
	offer.ctx = context
	offer.types = make([dynamic]cstring)
	return offer
}

@(private = "file")
clip_offer_mime :: proc(offer: ^Clip_Offer, mime: string) {
	offer.mime = strings.clone(mime)
	offer.mime_c = strings.clone_to_cstring(mime)
	append(&offer.types, offer.mime_c)
}

@(private = "file")
clip_offer_set :: proc(offer: ^Clip_Offer) {
	if !sdl.SetClipboardData(
		clip_provide,
		clip_cleanup,
		offer,
		raw_data(offer.types),
		uint(len(offer.types)),
	) {
		clip_cleanup(offer)
	}
}

@(private = "file")
clip_provide :: proc "c" (userdata: rawptr, mime_type: cstring, size: ^uint) -> rawptr {
	offer := (^Clip_Offer)(userdata)
	context = offer.ctx
	if offer.app {
		if offer != clip_promise.offer do return nil
		clip_promise.calls += 1
		if clip_promise.fail do return nil
	}

	bytes: []u8
	mime := string(mime_type)
	switch {
	case mime == HTML_TYPE && offer.html != "":
		bytes = transmute([]u8)offer.html
	case offer.app:
		bytes = transmute([]u8)offer.text
	case:
		bytes = offer.data
	}
	size^ = uint(len(bytes))
	if len(bytes) == 0 do return rawptr(&EMPTY)
	return raw_data(bytes)
}

@(private = "file")
EMPTY: u8

@(private = "file")
clip_cleanup :: proc "c" (userdata: rawptr) {
	offer := (^Clip_Offer)(userdata)
	context = offer.ctx
	if clip_promise.offer == offer do clip_promise.offer = nil
	delete(offer.text)
	delete(offer.html)
	delete(offer.data)
	delete(offer.mime)
	delete(offer.mime_c)
	delete(offer.types)
	free(offer)
}

@(private = "file")
clip_watch_event :: proc "c" (userdata: rawptr, event: ^sdl.Event) -> bool {
	if event.type == .CLIPBOARD_UPDATE && !clip_primary_writing do clip_changes += 1
	return true
}

@(private = "file")
percent_encode :: proc(b: ^strings.Builder, path: string) {
	for c in transmute([]u8)path {
		switch c {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '/', '-', '_', '.', '~':
			strings.write_byte(b, c)
		case:
			fmt.sbprintf(b, "%%%02X", c)
		}
	}
}

@(private = "file")
percent_decode :: proc(text: string, allocator: mem.Allocator) -> string {
	out := strings.builder_make(allocator)
	for i := 0; i < len(text); i += 1 {
		if text[i] == '%' && i + 2 < len(text) {
			hi, lo := hex_value(text[i + 1]), hex_value(text[i + 2])
			if hi >= 0 && lo >= 0 {
				strings.write_byte(&out, u8(hi * 16 + lo))
				i += 2
				continue
			}
		}
		strings.write_byte(&out, text[i])
	}
	return strings.to_string(out)
}

@(private = "file")
hex_value :: proc(c: u8) -> int {
	switch c {
	case '0' ..= '9':
		return int(c - '0')
	case 'a' ..= 'f':
		return int(c - 'a' + 10)
	case 'A' ..= 'F':
		return int(c - 'A' + 10)
	}
	return -1
}
