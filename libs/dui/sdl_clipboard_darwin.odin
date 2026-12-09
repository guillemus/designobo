#+build !js
#+private
package dui

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import objc "core:sys/darwin/ObjectiveC"
import AK "vendor:darwin/AppKit"

HTML_TYPE :: "public.html"
FILE_URL_TYPE :: "public.file-url"
CONCEALED_TYPE :: "org.nspasteboard.ConcealedType"
UTF8_TYPE :: "public.utf8-plain-text"

clip_read_text :: proc(allocator: mem.Allocator) -> string {
	return board_text(clip_board(), allocator)
}

clip_write :: proc(text, html: string) {
	board_write(clip_board(), text, html)
}

clip_read_files :: proc(allocator: mem.Allocator) -> []string {
	return board_files(clip_board(), allocator)
}

clip_count :: proc() -> int {
	return int(clip_board()->changeCount())
}

clip_read_image :: proc(allocator: mem.Allocator) -> (bytes: []u8, mime: string) {
	return board_image(clip_board(), allocator)
}

clip_write_image_data :: proc(bytes: []u8, mime: string) {
	board_write_image(clip_board(), bytes, mime)
}

// The pasteboard dui uses: the general one, or the script's private one so parallel runs don't
// share it.
clip_board :: proc() -> ^AK.Pasteboard {
	when DUI_TEST {
		if clip_scripted do return script_clip_board()
	}

	return AK.Pasteboard.generalPasteboard()
}

// Plain text, else the text of HTML put there by apps that offer only rich text.
board_text :: proc(board: ^AK.Pasteboard, allocator: mem.Allocator) -> string {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	if data := board->dataForType(pb_str(UTF8_TYPE)); data != nil {
		utf8_text := string(([^]u8)(data->bytes())[:data->length()])
		return strings.clone(utf8_text, allocator)
	}
	if text := board->stringForType(AK.PasteboardTypeString); text != nil {
		return strings.clone(text->odinString(), allocator)
	}
	if data := board->dataForType(pb_str(HTML_TYPE)); data != nil {
		html_bytes := string(([^]u8)(data->bytes())[:data->length()])
		return html_text(html_bytes, allocator)
	}
	return ""
}

// A copy promises its text and HTML; the pasteboard asks the provider for them only when
// something pastes, and tells it when another copy replaced them.
Clip_Promise :: struct {
	text:     string,
	html:     string,
	board:    ^AK.Pasteboard,
	item:     ^AK.PasteboardItem,
	count:    int,
	calls:    int,
	// Set by tests: the provider answers with no data.
	fail:     bool,
	provider: ^NS.Object,
	ctx:      runtime.Context,
}

clip_promise: Clip_Promise

@(private = "file")
on_provide :: proc "c" (
	self: NS.id,
	cmd: NS.SEL,
	board: ^AK.Pasteboard,
	item: ^AK.PasteboardItem,
	type: ^NS.String,
) {
	context = clip_promise.ctx
	if (^NS.Object)(self) != clip_promise.provider || item != clip_promise.item {
		return
	}

	clip_promise.calls += 1
	if clip_promise.fail do return

	promised := clip_promise.text
	if type->odinString() == HTML_TYPE {
		promised = clip_promise.html
	}
	bytes := transmute([]u8)promised
	data := NS.Data.dataWithBytes(raw_data(bytes), NS.UInteger(len(bytes)))
	_ = item->setData(data, type)
}

// Each copy has its own provider, so a late call for an earlier copy changes nothing.
@(private = "file")
on_provider_done :: proc "c" (self: NS.id, cmd: NS.SEL, board: ^AK.Pasteboard) {
	context = clip_promise.ctx
	if (^NS.Object)(self) == clip_promise.provider {
		clip_promise_free()
		clip_promise.provider = nil
	}
	(^NS.Object)(self)->autorelease()
}

@(private = "file")
clip_promise_free :: proc() {
	delete(clip_promise.text)
	delete(clip_promise.html)
	if clip_promise.item != nil {
		clip_promise.item->release()
	}
	if clip_promise.board != nil {
		clip_promise.board->release()
	}
	clip_promise.text = ""
	clip_promise.html = ""
	clip_promise.item = nil
	clip_promise.board = nil
}

board_write :: proc(board: ^AK.Pasteboard, text, html: string) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	@(static) class: objc.Class
	if class == nil {
		class = objc.objc_allocateClassPair(
			objc.objc_lookUpClass("NSObject"),
			"DuiClipProvider",
			0,
		)

		provide_sel := objc.sel_registerName("pasteboard:item:provideDataForType:")
		objc.class_addMethod(class, provide_sel, objc.IMP(rawptr(on_provide)), "v@:@@@")

		finished_sel := objc.sel_registerName("pasteboardFinishedWithDataProvider:")
		objc.class_addMethod(class, finished_sel, objc.IMP(rawptr(on_provider_done)), "v@:@")

		provider_protocol := objc.objc_getProtocol("NSPasteboardItemDataProvider")
		objc.class_addProtocol(class, provider_protocol)
		objc.objc_registerClassPair(class)
	}
	clip_promise.ctx = context
	board->clearContents()
	clip_promise_free()
	clip_promise.provider = (^NS.Object)(objc.class_createInstance(class, 0))
	clip_promise.text = strings.clone(text)
	clip_promise.html = strings.clone(html)
	clip_promise.calls = 0
	board->retain()
	clip_promise.board = board

	types := [2]NS.id{pb_str(UTF8_TYPE), pb_str(HTML_TYPE)}
	item := NS.new(AK.PasteboardItem)
	type_count: NS.UInteger = 1
	if html != "" {
		type_count = 2
	}
	array := NS.Array.arrayWithObjects(raw_data(types[:]), type_count)
	_ = item->setDataProvider((^AK.PasteboardItemDataProvider)(clip_promise.provider), array)
	clip_promise.item = item
	items := [1]NS.id{item}
	items_array := NS.Array.arrayWithObjects(raw_data(items[:]), 1)
	_ = board->writeObjects(items_array)
	clip_promise.count = int(board->changeCount())
}

// Hands the pasteboard the promised data while the app can still provide it.
clip_promise_resolve :: proc() {
	board := clip_promise.board
	if board == nil do return

	if int(board->changeCount()) == clip_promise.count && !clip_promise.fail {
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()
		text := clip_promise.text
		html := clip_promise.html
		// Clearing tells the provider it is done; it must not free the text being written.
		clip_promise.provider = nil
		board->clearContents()
		board->setString(pb_str(text), AK.PasteboardTypeString)
		if html != "" {
			bytes := transmute([]u8)html
			data := NS.Data.dataWithBytes(raw_data(bytes), NS.UInteger(len(bytes)))
			board->setData(data, pb_str(HTML_TYPE))
		}
	}
	clip_promise_free()
}

board_files :: proc(board: ^AK.Pasteboard, allocator: mem.Allocator) -> []string {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	items := board->pasteboardItems()
	if items == nil do return nil

	files := make([dynamic]string, 0, items->count(), allocator)
	for item_idx in 0 ..< items->count() {
		item := (^AK.PasteboardItem)(items->objectAtIndex(item_idx))
		url_text := item->stringForType(pb_str(FILE_URL_TYPE))
		if url_text == nil do continue

		url := NS.URL.alloc()->initWithString(url_text)
		defer url->release()
		if path := url->path(); path != nil {
			append(&files, strings.clone(path->odinString(), allocator))
		}
	}
	return files[:]
}

// Clipboard image types as MIME names, with the pasteboard type of each, in the order read.
CLIP_IMAGE_TYPES := [?][2]string {
	{"image/png", "public.png"},
	{"image/tiff", "public.tiff"},
	{"image/jpeg", "public.jpeg"},
	{"image/gif", "com.compuserve.gif"},
	{"image/webp", "org.webmproject.webp"},
	{"image/heic", "public.heic"},
}

board_image :: proc(
	board: ^AK.Pasteboard,
	allocator: mem.Allocator,
) -> (
	bytes: []u8,
	mime: string,
) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	for type in CLIP_IMAGE_TYPES {
		data := board->dataForType(pb_str(type[1]))
		if data == nil || data->length() == 0 do continue

		bytes = make([]u8, int(data->length()), allocator)
		copy(bytes, ([^]u8)(data->bytes())[:len(bytes)])
		return bytes, type[0]
	}
	return nil, ""
}

// Writes the image under its type; mime is a MIME name or a pasteboard type.
board_write_image :: proc(board: ^AK.Pasteboard, bytes: []u8, mime: string) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	type := mime
	for known in CLIP_IMAGE_TYPES {
		if known[0] == mime do type = known[1]
	}
	board->clearContents()
	clip_promise_free()
	data := NS.Data.dataWithBytes(raw_data(bytes), NS.UInteger(len(bytes)))
	board->setData(data, pb_str(type))
}

// The script's private pasteboard, so parallel test runs don't share the general one.
script_board: struct {
	board: ^AK.Pasteboard,
	owned: bool,
}

script_clip_board :: proc() -> ^AK.Pasteboard {
	if script_board.board != nil do return script_board.board

	name := script_args.pasteboard
	if name != "" {
		script_board.board = AK.Pasteboard.pasteboardWithName(pb_str(name))
	} else {
		script_board.board = AK.Pasteboard.pasteboardWithUniqueName()
		script_board.owned = true
	}

	script_board.board->retain()
	return script_board.board
}

// A pasteboard named by --dui-pasteboard outlives the app so the runner can check it after exit.
script_clip_close :: proc() {
	if script_board.board != nil {
		if script_board.owned {
			script_board.board->releaseGlobally()
		}
		script_board.board->release()
	}
	script_board = {}
	script_clip = {}
}

@(private)
script_clip_read :: proc(app: bool, allocator := context.allocator) -> string {
	if app do script_clip.app_reads += 1

	return board_text(script_clip_board(), allocator)
}

@(private)
clip_write_string :: proc(text: string) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	board := script_clip_board()
	board->clearContents()
	board->setString(pb_str(text), AK.PasteboardTypeString)
}

@(private)
clip_write_data :: proc(bytes: []u8, type: string) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	board := script_clip_board()
	board->clearContents()
	data := NS.Data.dataWithBytes(raw_data(bytes), NS.UInteger(len(bytes)))
	board->setData(data, pb_str(type))
}

@(private)
clip_write_files :: proc(host: ^Sdl_Host, step: string, paths: []string) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	urls := make([]NS.id, len(paths), context.temp_allocator)
	for path, path_idx in paths {
		if !os.exists(path) {
			report(host, false, step, fmt.tprintf("no file %s", path))
			return
		}

		full, _ := filepath.abs(path, context.temp_allocator)
		urls[path_idx] = NS.URL.fileURLWithPath(pb_str(full))
	}

	board := script_clip_board()
	board->clearContents()
	url_array := NS.Array.arrayWithObjects(raw_data(urls), NS.UInteger(len(urls)))
	if !board->writeObjects(url_array) {
		report(host, false, step, "pasteboard refused the files")
	}
}

@(private)
clip_write_image :: proc(host: ^Sdl_Host, step: string, path: string) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	png := NS.Data.dataWithContentsOfFile(pb_str(path))
	if png == nil {
		report(host, false, step, "no such image")
		return
	}

	image := AK.Image.alloc()->initWithData(png)
	if image == nil {
		report(host, false, step, "not an image")
		return
	}

	defer image->release()

	board := script_clip_board()
	board->clearContents()
	board->setData(png, AK.PasteboardTypePNG)
	board->setData(image->TIFFRepresentation(), AK.PasteboardTypeTIFF)
}

@(private)
clip_types :: proc() -> []string {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	types := script_clip_board()->types()
	if types == nil do return {}

	names := make([]string, types->count(), context.temp_allocator)
	for &name, type_idx in names {
		ns_name := (^NS.String)(types->objectAtIndex(NS.UInteger(type_idx)))
		name = strings.clone(ns_name->odinString(), context.temp_allocator)
	}
	return names
}

@(private)
pasteboard_type :: proc(name: string) -> string {
	switch strings.to_lower(name, context.temp_allocator) {
	case "text/plain", "cf_unicodetext", "utf8_string":
		return UTF8_TYPE
	case "text/html", "html format":
		return "public.html"
	case "text/rtf", "rich text format":
		return "public.rtf"
	case "image/png", "png":
		return "public.png"
	case "image/tiff", "cf_dib":
		return "public.tiff"
	case "text/uri-list", "cf_hdrop":
		return "public.file-url"
	}

	return name
}

@(private)
pb_str :: proc(text: string) -> ^NS.String {
	return NS.String.alloc()->initWithOdinString(text)->autorelease()
}
