#+build !darwin
package designobo

import sdl "../vendor/doui/vendor/sdl3"
import "core:net"
import "core:strings"

clipboard_files :: proc() -> [dynamic]string {
	paths := make([dynamic]string, tick_alloc())
	if !sdl.HasClipboardData("text/uri-list") {
		return paths
	}

	data_size: uint
	data := sdl.GetClipboardData("text/uri-list", &data_size)
	if data == nil {
		return paths
	}
	defer sdl.free(data)

	uri_list := string(([^]u8)(data)[:data_size])
	for line in strings.split_lines_iterator(&uri_list) {
		url := strings.trim_space(line)
		if !strings.has_prefix(url, "file://") {
			continue
		}

		encoded_path := strings.trim_prefix(url, "file://")
		decoded_path := net.percent_decode(encoded_path, tick_alloc()) or_continue
		path := strings.trim_suffix(decoded_path, "/")
		append(&paths, path)
	}

	return paths
}
