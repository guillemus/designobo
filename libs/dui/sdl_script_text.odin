#+build !js
#+private
package dui

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import AK "vendor:darwin/AppKit"

// The script clipboard is a private named pasteboard, so parallel test runs don't share the system one.
Script_Clip :: struct {
	board:     ^AK.Pasteboard,
	owned:     bool,
	app_reads: int,
	fail:      bool,
}

script_clip: Script_Clip

CONCEALED_TYPE :: "org.nspasteboard.ConcealedType"
UTF8_TYPE :: "public.utf8-plain-text"

@(private)
script_text :: proc(host: ^Sdl_Host, command, arg: string) -> bool {
	step := fmt.tprintf("%s %s", command, arg)
	switch command {
	case "expect-marked", "expect-caret-row", "expect-caret", "expect-anchor", "expect-placeholder":
		parts := strings.split_n(arg, "|", 2, context.temp_allocator)
		if len(parts) != 2 {
			report(host, false, step, "bad step")
			return true
		}

		check_field(host, command, parts[0], parts[1], step)

	case "expect-caret-in-view", "expect-caret-centred":
		check_field(host, command, arg, "", step)

	case "clip-other":
		clip_write_string(unescape(arg))

	case "clip-html":
		clip_write_data(transmute([]u8)unescape(arg), "public.html")

	case "clip-hex":
		bytes, ok := parse_hex(arg)
		if !ok {
			report(host, false, step, "bad hex")
			return true
		}

		clip_write_data(bytes, UTF8_TYPE)

	case "clip-size":
		upper_arg := strings.to_upper(arg, context.temp_allocator)
		megabytes, ok := strconv.parse_f64(strings.trim_suffix(upper_arg, "MB"))
		if !ok || megabytes <= 0 {
			report(host, false, step, "bad size")
			return true
		}

		text := make([]u8, int(megabytes * 1024 * 1024))
		defer delete(text)
		for &b, i in text {
			b = 'a' + u8(i % 26)
			if i % 80 == 79 do b = '\n'
		}

		clip_write_data(text, UTF8_TYPE)

	case "clip-files":
		clip_write_files(host, step, strings.split(arg, "|", context.temp_allocator))

	case "clip-image":
		clip_write_image(host, step, arg)

	case "clip-fail":
		script_clip.fail = arg == "on"

	case "clip-fail-provider":
		clip_promise.fail = arg == "on"

	case "expect-clip-reads":
		want, _ := strconv.parse_int(arg)
		report(host, script_clip.app_reads == want, step, fmt.tprint(script_clip.app_reads))

	case "expect-clip-changes", "expect-clip-own":
		watch := host.ui.clip_watch
		want, _ := strconv.parse_int(arg)
		got := watch.own
		if command == "expect-clip-changes" do got = watch.changes

		if !watch.watching {
			report(host, false, step, "the app does not watch the clipboard (clipboard_changed)")
		} else {
			report(host, got == want, step, fmt.tprint(got))
		}

	case "expect-clip-provider":
		want, _ := strconv.parse_int(arg)
		report(host, clip_promise.calls == want, step, fmt.tprint(clip_promise.calls))

	case "expect-clip-safe":
		concealed := clip_has_type(CONCEALED_TYPE)
		text := script_clip_read(false, context.temp_allocator)
		ok := concealed || !strings.contains(text, unescape(arg))
		shown_text := text
		if concealed do shown_text = "concealed"
		report(host, ok, step, shown_text)

	case "expect-clip-persisted":
	// Checked by tests/behaviours.nu once the app has exited.

	case "expect-pasteboard", "expect-pasteboard-not":
		want := pasteboard_type(arg)
		has := clip_has_type(want)
		report(
			host,
			has == (command == "expect-pasteboard"),
			step,
			strings.join(clip_types(), " ", context.temp_allocator),
		)

	case "expect-primary":
		got := window_primary_get(nil, context.temp_allocator)
		report(host, got == unescape(arg), step, got)

	case "expect-files":
		check_files(host, step, arg)

	case:
		return false
	}

	return true
}

@(private)
script_clip_board :: proc() -> ^AK.Pasteboard {
	if script_clip.board != nil do return script_clip.board

	name := script_args.pasteboard
	if name != "" {
		script_clip.board = AK.Pasteboard.pasteboardWithName(pb_str(name))
	} else {
		script_clip.board = AK.Pasteboard.pasteboardWithUniqueName()
		script_clip.owned = true
	}

	script_clip.board->retain()
	return script_clip.board
}

// A pasteboard named by --dui-pasteboard outlives the app so the runner can check it after exit.
@(private)
script_clip_close :: proc() {
	if script_clip.board == nil do return

	if script_clip.owned {
		script_clip.board->releaseGlobally()
	}
	script_clip.board->release()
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
clip_has_type :: proc(type: string) -> bool {
	for name in clip_types() {
		if name == type do return true
	}
	return false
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
parse_hex :: proc(text: string) -> ([]u8, bool) {
	if len(text) % 2 != 0 do return nil, false

	bytes := make([]u8, len(text) / 2, context.temp_allocator)
	for &b, byte_idx in bytes {
		start := byte_idx * 2
		value, ok := strconv.parse_uint(text[start:start + 2], 16)
		if !ok do return nil, false

		b = u8(value)
	}
	return bytes, true
}

@(private)
Field_View :: struct {
	draw:  ^Field_Draw,
	edit:  ^Edit_State,
	inner: Rect,
}

@(private)
find_field :: proc(host: ^Sdl_Host, spec: string) -> (Field_View, bool) {
	a11y_node, found := find_label(host.out.a11y, strings.trim_prefix(spec, "@"))
	if !found do return {}, false

	text_id := sub_id(a11y_node.id, FIELD_TEXT_TAG)
	for &node in host.ui.nodes {
		if node.draw != field_draw || node.draw_data == nil {
			continue
		}
		if node.id != a11y_node.id && node.id != text_id {
			continue
		}

		field_draw := (^Field_Draw)(node.draw_data)
		padding := field_draw.padding
		inner := Rect {
			node.x + padding.left,
			node.y + padding.top,
			node.w - padding.left - padding.right,
			node.h - padding.top - padding.bottom,
		}
		edit_id := sub_id(a11y_node.id, EDIT_STATE_TAG)
		edit := peek_state(&host.ui, edit_id, Edit_State)
		return {field_draw, edit, inner}, true
	}

	return {}, false
}

@(private)
check_field :: proc(host: ^Sdl_Host, command, spec, want: string, step: string) {
	view, found := find_field(host, spec)
	if !found {
		report(host, false, step, "no such field")
		return
	}

	field_draw := view.draw
	text_layout := field_draw.text_layout
	line_h := text_layout.line_h
	caret := caret_pos(text_layout, field_draw.head, field_draw.upstream, field_draw.after)
	caret_x := view.inner.x - field_draw.scroll.x + caret.x
	caret_y := view.inner.y - field_draw.scroll.y + caret.y
	if !field_draw.multiline {
		caret_y = view.inner.y + (view.inner.h - line_h) / 2
	}

	switch command {
	case "expect-marked":
		got := "none"
		if field_draw.compose_hi > field_draw.compose_lo {
			got = text_layout.text[field_draw.compose_lo:field_draw.compose_hi]
		}
		report(host, got == want, step, got)

	case "expect-caret":
		got := "hidden"
		if field_draw.caret do got = "shown"
		report(host, got == want, step, got)

	case "expect-caret-row":
		row := 0
		if len(text_layout.lines) > 0 {
			row = line_of_affine(text_layout, field_draw.head, field_draw.upstream)
		}
		want_row, _ := strconv.parse_int(want)
		report(host, row == want_row, step, fmt.tprint(row))

	case "expect-caret-in-view":
		inner := view.inner
		in_x := caret_x >= inner.x - 1 && caret_x <= inner.x + inner.w + 1
		in_y := caret_y >= inner.y - 1 && caret_y + line_h <= inner.y + inner.h + 1
		got := fmt.tprintf(
			"caret %.0f,%.0f in %.0f,%.0f %.0fx%.0f",
			caret_x,
			caret_y,
			inner.x,
			inner.y,
			inner.w,
			inner.h,
		)
		report(host, in_x && in_y, step, got)

	case "expect-caret-centred":
		middle := view.inner.y + view.inner.h / 2
		off := caret_y + line_h / 2 - middle
		detail := fmt.tprintf("%.0f px from the middle, row %.0f px", off, line_h)
		report(host, abs(off) <= line_h, step, detail)

	case "expect-anchor":
		if view.edit == nil {
			report(host, false, step, "no edit state")
			return
		}

		want_anchor, _ := strconv.parse_int(want)
		report(host, view.edit.anchor == want_anchor, step, fmt.tprint(view.edit.anchor))

	case "expect-placeholder":
		got := "none"
		if field_draw.empty && len(field_draw.placeholder) > 0 {
			got = field_draw.placeholder
		}
		report(host, got == want, step, got)
	}
}

@(private)
pb_str :: proc(text: string) -> ^NS.String {
	return NS.String.alloc()->initWithOdinString(text)->autorelease()
}

// The files a paste in the app gets: N|name|name, the names in order.
@(private = "file")
check_files :: proc(host: ^Sdl_Host, step, arg: string) {
	parts := strings.split(arg, "|", context.temp_allocator)
	files := clipboard_files(&host.ui)
	names := make([dynamic]string, context.temp_allocator)
	for file in files {
		_, name := filepath.split(file)
		append(&names, name)
	}

	want, _ := strconv.parse_int(parts[0])
	ok := len(files) == want
	for name, name_idx in parts[1:] {
		if name_idx >= len(names) || names[name_idx] != name {
			ok = false
		}
	}

	joined_names := strings.join(names[:], "|", context.temp_allocator)
	report(host, ok, step, fmt.tprintf("%d|%s", len(files), joined_names))
}
