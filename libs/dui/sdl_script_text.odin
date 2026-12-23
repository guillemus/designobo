#+build !js
#+private
package dui

import "core:fmt"
import "core:path/filepath"
import "core:strconv"
import "core:strings"

// The script's clipboard: on macOS a private pasteboard per run, elsewhere the system one (each
// Linux test run has its own X display; Windows runs share the desktop's). The OS files
// (sdl_clipboard_*.odin) read and write it.
Script_Clip :: struct {
	app_reads: int,
	fail:      bool,
}

script_clip: Script_Clip

@(private)
script_text :: proc(host: ^Sdl_Host, command, arg: string) -> bool {
	step := fmt.tprintf("%s %s", command, arg)
	switch command {
	case "expect-marked",
	     "expect-caret-row",
	     "expect-caret",
	     "expect-anchor",
	     "expect-placeholder":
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
		clip_write_data(transmute([]u8)unescape(arg), HTML_TYPE)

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
		ex := node_extra(&host.ui, &node)
		if ex == nil || ex.draw != field_draw || ex.draw_data == nil {
			continue
		}
		if node.id != a11y_node.id && node.id != text_id {
			continue
		}

		field_draw := (^Field_Draw)(ex.draw_data)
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

// The target @field^cN[+dx]: where the caret sits at text offset N (bytes, as in expect-sel), moved
// dx across, so a step can point at a character whatever the font. ^aN places it by the text after
// N, which differs where a bidi run starts or ends.
@(private)
text_offset_point :: proc(
	host: ^Sdl_Host,
	label, arg: string,
	after: bool,
	spec: string,
) -> (
	[2]f32,
	bool,
) {
	offset_text, dx_text := arg, ""
	if sign_idx := strings.index_any(arg, "+-"); sign_idx > 0 {
		offset_text, dx_text = arg[:sign_idx], arg[sign_idx:]
	}
	offset, offset_ok := strconv.parse_int(offset_text)
	dx, dx_ok := strconv.parse_f32(dx_text)
	view, found := find_field(host, label)
	if !offset_ok || (dx_text != "" && !dx_ok) || !found {
		out_println("FAIL target", spec, "not found")
		host.script.fails += 1
		return {}, false
	}

	field_draw := view.draw
	text_layout := field_draw.text_layout
	offset = clamp(offset, 0, len(text_layout.text))
	caret := caret_pos(text_layout, offset, after = after)
	x := view.inner.x - field_draw.scroll.x + caret.x + dx
	y := view.inner.y - field_draw.scroll.y + caret.y + text_layout.line_h / 2
	if !field_draw.multiline {
		y = view.inner.y + view.inner.h / 2
	}
	return {x, y}, true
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
		if line_count(text_layout) > 0 {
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
