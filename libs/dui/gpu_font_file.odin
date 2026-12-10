#+build !js
#+build !windows
#+private
package dui

import "core:c"
import "core:sys/posix"

@(private)
font_file_read :: proc(path: cstring) -> (data: []u8, mapped: bool) {
	fd := posix.open(path, {})
	if fd < 0 do return nil, false

	defer posix.close(fd)

	info: posix.stat_t
	if posix.fstat(fd, &info) != .OK || info.st_size <= 0 {
		return nil, false
	}

	size := int(info.st_size)
	address := posix.mmap(nil, c.size_t(size), {.READ}, {.PRIVATE}, fd, 0)
	if address == posix.MAP_FAILED do return nil, false

	return ([^]u8)(address)[:size], true
}

@(private)
font_file_free :: proc(data: []u8, mapped: bool) {
	if mapped && len(data) > 0 {
		posix.munmap(raw_data(data), c.size_t(len(data)))
	} else {
		delete(data)
	}
}
