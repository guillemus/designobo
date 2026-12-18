#+build !js
#+private
package dui

import "core:mem"
import "core:strings"

// The system clipboard behind window_clipboard. Each OS file (sdl_clipboard_darwin.odin,
// sdl_clipboard_windows.odin, and sdl_clipboard_other.odin through SDL) has clip_read_text, clip_write, clip_read_files, clip_count,
// clip_read_image, clip_write_image_data and clip_promise_resolve, and for scripts
// script_clip_read, script_clip_close, clip_write_string, clip_write_data, clip_write_files,
// clip_write_image, clip_types and pasteboard_type.

// Set by scripts: the clipboard is the script's own.
clip_scripted: bool
no_gpu_clip: string
no_gpu_clip_count: int

clip_has_type :: proc(type: string) -> bool {
	for name in clip_types() {
		if name == type do return true
	}
	return false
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
