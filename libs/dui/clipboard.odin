package dui

import "core:strings"

@(private)
Clip_Watch :: struct {
	watching:  bool,
	seen:      int,
	own_count: int,
	changes:   int,
	own:       int,
	text:      string,
	fresh:     bool,
}

// Files on the clipboard, as the Finder puts them there when you copy files.
clipboard_files :: proc(ui: ^Context) -> []string {
	if ui.host.clipboard_files == nil do return nil

	return ui.host.clipboard_files(ui.host.user, ui.temp)
}

// The image on the clipboard as encoded bytes, PNG first, with its MIME type; nil when none.
clipboard_image :: proc(ui: ^Context) -> (bytes: []u8, mime: string) {
	if ui.host.clipboard_image == nil do return nil, ""

	return ui.host.clipboard_image(ui.host.user, ui.temp)
}

// Puts an encoded image on the clipboard; mime names its format, such as "image/png".
set_clipboard_image :: proc(ui: ^Context, bytes: []u8, mime: string) {
	host := ui.host
	if host.clipboard_set_image == nil do return

	host.clipboard_set_image(host.user, bytes, mime)
	if host.clipboard_count != nil {
		ui.clip_watch.own_count = host.clipboard_count(host.user)
	}
}

// Watches the clipboard: true in the frame after another app put something new on it, with its
// text. The text is read once per change, and the app's own copies are not reported.
clipboard_changed :: proc(ui: ^Context) -> (text: string, changed: bool) {
	watch := &ui.clip_watch
	if !watch.watching {
		watch.watching = true
		if ui.host.clipboard_count != nil {
			watch.seen = ui.host.clipboard_count(ui.host.user)
		}
	}

	return watch.text, watch.fresh
}

// Writes the clipboard for a copy, with HTML when the copied text has styles.
@(private)
set_clipboard :: proc(ui: ^Context, text: string, html := "") {
	host := ui.host
	if html != "" && host.clipboard_set_html != nil {
		host.clipboard_set_html(host.user, text, html)
	} else if host.clipboard_set != nil {
		host.clipboard_set(host.user, text)
	} else {
		return
	}

	if host.clipboard_count != nil {
		ui.clip_watch.own_count = host.clipboard_count(host.user)
	}
}

@(private)
clip_watch_frame :: proc(ui: ^Context) {
	watch := &ui.clip_watch
	watch.fresh = false
	if !watch.watching || ui.host.clipboard_count == nil do return

	count := ui.host.clipboard_count(ui.host.user)
	if count == watch.seen do return

	watch.seen = count
	if count == watch.own_count {
		watch.own += 1
		return
	}

	watch.changes += 1
	delete(watch.text, ui.allocator)
	watch.text = ""
	if ui.host.clipboard_get != nil {
		watch.text = ui.host.clipboard_get(ui.host.user, ui.allocator)
	}

	watch.fresh = true
	ui.dirty = true
}

// HTML for the styled spans covering text[range_start:range_end], or "" when none is styled.
@(private)
spans_html :: proc(ui: ^Context, spans: []Span, range_start, range_end: int) -> string {
	if len(spans) == 0 do return ""

	styled := false
	out := strings.builder_make(ui.temp)
	offset := 0
	for span in spans {
		start := max(offset, range_start)
		end := min(offset + len(span.text), range_end)
		offset += len(span.text)
		if start >= end do continue

		bold := span.style.weight >= .Bold
		italic := span.style.italic
		mono := span.style.mono
		styled ||= bold || italic || mono

		if bold do strings.write_string(&out, "<b>")
		if italic do strings.write_string(&out, "<i>")
		if mono do strings.write_string(&out, "<code>")

		base := offset - len(span.text)
		write_html_text(&out, span.text[start - base:end - base])

		if mono do strings.write_string(&out, "</code>")
		if italic do strings.write_string(&out, "</i>")
		if bold do strings.write_string(&out, "</b>")
	}

	html := ""
	if styled do html = strings.to_string(out)

	return html
}

@(private)
write_html_text :: proc(out: ^strings.Builder, text: string) {
	for char in text {
		switch char {
		case '<':
			strings.write_string(out, "&lt;")
		case '>':
			strings.write_string(out, "&gt;")
		case '&':
			strings.write_string(out, "&amp;")
		case '\n':
			strings.write_string(out, "<br>")
		case:
			strings.write_rune(out, char)
		}
	}
}
