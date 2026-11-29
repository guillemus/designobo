#+build !js
#+private
package dui

import "base:runtime"
import "core:mem"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import objc "core:sys/darwin/ObjectiveC"
import AK "vendor:darwin/AppKit"

HTML_TYPE :: "public.html"
FILE_URL_TYPE :: "public.file-url"

// Set by scripts: the clipboard is a private pasteboard per run.
clip_scripted: bool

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
on_provide :: proc "c" (self: NS.id, cmd: NS.SEL, board: ^AK.Pasteboard, item: ^AK.PasteboardItem, type: ^NS.String) {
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
		class = objc.objc_allocateClassPair(objc.objc_lookUpClass("NSObject"), "DuiClipProvider", 0)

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

board_image :: proc(board: ^AK.Pasteboard, allocator: mem.Allocator) -> (bytes: []u8, mime: string) {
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

// The text of an HTML fragment: tags dropped, entities decoded, blocks on their own lines.
html_text :: proc(html: string, allocator: mem.Allocator) -> string {
	out := strings.builder_make(allocator)
	cursor := 0
	for cursor < len(html) {
		char := html[cursor]
		switch char {
		case '<':
			end := strings.index_byte(html[cursor:], '>')
			if end < 0 {
				cursor = len(html)
				continue
			}
			tag_body := html[cursor + 1:cursor + end]
			trimmed := strings.trim_left(tag_body, "/")
			tag := strings.to_lower(trimmed, context.temp_allocator)
			name := tag
			if space := strings.index_any(tag, " \t\n/"); space >= 0 {
				name = tag[:space]
			}
			switch name {
			case "br":
				strings.write_byte(&out, '\n')
			case "p", "div", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6":
				if html[cursor + 1] == '/' {
					strings.write_byte(&out, '\n')
				}
			case "script", "style":
				if html[cursor + 1] != '/' {
					rest_lower := strings.to_lower(html[cursor:], context.temp_allocator)
					close_offset := strings.index(rest_lower, "</")
					if close_offset > 0 {
						cursor += close_offset
						continue
					}
				}
			}
			cursor += end + 1
		case '&':
			end := strings.index_byte(html[cursor:], ';')
			entity := ""
			if end > 0 && end < 10 {
				entity = html[cursor + 1:cursor + end]
			}
			replaced := true
			switch entity {
			case "amp":
				strings.write_byte(&out, '&')
			case "lt":
				strings.write_byte(&out, '<')
			case "gt":
				strings.write_byte(&out, '>')
			case "quot":
				strings.write_byte(&out, '"')
			case "apos", "#39":
				strings.write_byte(&out, '\'')
			case "nbsp":
				strings.write_byte(&out, ' ')
			case:
				replaced = false
			}
			if replaced {
				cursor += end + 1
			} else {
				strings.write_byte(&out, '&')
				cursor += 1
			}
		case:
			strings.write_byte(&out, char)
			cursor += 1
		}
	}
	text := strings.to_string(out)
	return strings.trim_right(text, "\n")
}
