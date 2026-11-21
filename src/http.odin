package designobo

import "base:runtime"
import "core:c"
import "core:strings"
import "core:sync"
import curl "vendor:curl"

@(private = "file")
http_once: sync.Once

@(private = "file")
HTTP_CONNECT_TIMEOUT_SECONDS :: 10

@(private = "file")
HTTP_TIMEOUT_SECONDS :: 60

http_get :: proc(url: string, allocator := context.allocator) -> ([]u8, bool) {
	sync.once_do(&http_once, proc() {
		curl.global_init(curl.GLOBAL_DEFAULT)
	})

	handle := curl.easy_init()
	if handle == nil {
		return nil, false
	}
	defer curl.easy_cleanup(handle)

	body := make([dynamic]u8, allocator)
	write_body :: proc "c" (data: [^]byte, size, count: c.size_t, user: rawptr) -> c.size_t {
		context = runtime.default_context()
		out := (^[dynamic]u8)(user)
		byte_count := size * count
		append(out, ..data[:byte_count])
		return byte_count
	}

	url_cstring := strings.clone_to_cstring(url, context.temp_allocator)
	curl.easy_setopt(handle, .URL, url_cstring)
	curl.easy_setopt(handle, .FOLLOWLOCATION, c.long(1))
	curl.easy_setopt(handle, .FAILONERROR, c.long(1))
	curl.easy_setopt(handle, .NOSIGNAL, c.long(1))
	curl.easy_setopt(handle, .CONNECTTIMEOUT, c.long(HTTP_CONNECT_TIMEOUT_SECONDS))
	curl.easy_setopt(handle, .TIMEOUT, c.long(HTTP_TIMEOUT_SECONDS))
	curl.easy_setopt(handle, .USERAGENT, cstring("Designobo"))
	curl.easy_setopt(handle, .WRITEFUNCTION, write_body)
	curl.easy_setopt(handle, .WRITEDATA, &body)

	if curl.easy_perform(handle) != .E_OK {
		delete(body)
		return nil, false
	}

	return body[:], true
}
