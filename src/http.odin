package designobo

import "base:runtime"
import "core:c"
import "core:strings"
import "core:sync"
import curl "vendor:curl"

@(private = "file")
http_once: sync.Once

http_get :: proc(url: string, allocator := context.allocator) -> ([]u8, bool) {
	sync.once_do(&http_once, proc() {curl.global_init(curl.GLOBAL_DEFAULT)})
	h := curl.easy_init()
	if h == nil do return nil, false
	defer curl.easy_cleanup(h)

	buf := make([dynamic]u8, allocator)
	write :: proc "c" (data: [^]byte, size, n: c.size_t, user: rawptr) -> c.size_t {
		context = runtime.default_context()
		out := (^[dynamic]u8)(user)
		append(out, ..data[:size * n])
		return size * n
	}

	curl.easy_setopt(h, .URL, strings.clone_to_cstring(url, context.temp_allocator))
	curl.easy_setopt(h, .FOLLOWLOCATION, c.long(1))
	curl.easy_setopt(h, .FAILONERROR, c.long(1))
	curl.easy_setopt(h, .NOSIGNAL, c.long(1))
	curl.easy_setopt(h, .CONNECTTIMEOUT, c.long(10))
	curl.easy_setopt(h, .TIMEOUT, c.long(60))
	curl.easy_setopt(h, .USERAGENT, cstring("Designobo"))
	curl.easy_setopt(h, .WRITEFUNCTION, write)
	curl.easy_setopt(h, .WRITEDATA, &buf)

	if curl.easy_perform(h) != .E_OK {
		delete(buf)
		return nil, false
	}

	return buf[:], true
}
