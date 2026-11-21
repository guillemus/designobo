#+build !darwin
package designobo

import "core:net"
import "core:strings"
import sdl "vendor:sdl3"

clipboard_files :: proc() -> [dynamic]string {
	out := make([dynamic]string, frame_alloc())
	if !sdl.HasClipboardData("text/uri-list") do return out

	n: uint
	p := sdl.GetClipboardData("text/uri-list", &n)
	if p == nil do return out
	defer sdl.free(p)

	list := string(([^]u8)(p)[:n])
	for line in strings.split_lines_iterator(&list) {
		url := strings.trim_space(line)
		if !strings.has_prefix(url, "file://") do continue
		path, ok := net.percent_decode(strings.trim_prefix(url, "file://"), frame_alloc())
		path = strings.trim_suffix(path, "/")
		if ok do append(&out, path)
	}
	return out
}
