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
	handle := http_handle()
	if handle == nil {
		return nil, false
	}
	defer curl.easy_cleanup(handle)

	return http_get_on(handle, url, allocator)
}

http_handle :: proc() -> ^curl.CURL {
	sync.once_do(&http_once, proc() {
		curl.global_init(curl.GLOBAL_DEFAULT)
	})
	return curl.easy_init()
}

// A GET on a handle kept between calls, so it reuses the open connection to the same host.
http_get_on :: proc(
	handle: ^curl.CURL,
	url: string,
	allocator := context.allocator,
) -> (
	[]u8,
	bool,
) {
	curl.easy_reset(handle)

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

http_post_json :: proc(
	url, body: string,
	allocator := context.allocator,
) -> (
	status: int,
	response: []u8,
	ok: bool,
) {
	sync.once_do(&http_once, proc() {
		curl.global_init(curl.GLOBAL_DEFAULT)
	})

	handle := curl.easy_init()
	if handle == nil {
		return 0, nil, false
	}
	defer curl.easy_cleanup(handle)

	headers := curl.slist_append(nil, "Content-Type: application/json")
	headers = curl.slist_append(headers, "Accept: application/json")
	defer curl.slist_free_all(headers)

	out := make([dynamic]u8, allocator)
	write_body :: proc "c" (data: [^]byte, size, count: c.size_t, user: rawptr) -> c.size_t {
		context = runtime.default_context()
		out := (^[dynamic]u8)(user)
		byte_count := size * count
		append(out, ..data[:byte_count])
		return byte_count
	}

	url_cstring := strings.clone_to_cstring(url, context.temp_allocator)
	body_cstring := strings.clone_to_cstring(body, context.temp_allocator)
	curl.easy_setopt(handle, .URL, url_cstring)
	curl.easy_setopt(handle, .HTTPHEADER, headers)
	curl.easy_setopt(handle, .POSTFIELDS, body_cstring)
	curl.easy_setopt(handle, .POSTFIELDSIZE, c.long(len(body)))
	curl.easy_setopt(handle, .NOSIGNAL, c.long(1))
	curl.easy_setopt(handle, .CONNECTTIMEOUT, c.long(HTTP_CONNECT_TIMEOUT_SECONDS))
	curl.easy_setopt(handle, .TIMEOUT, c.long(HTTP_TIMEOUT_SECONDS))
	curl.easy_setopt(handle, .USERAGENT, cstring("Designobo"))
	curl.easy_setopt(handle, .WRITEFUNCTION, write_body)
	curl.easy_setopt(handle, .WRITEDATA, &out)

	if curl.easy_perform(handle) != .E_OK {
		delete(out)
		return 0, nil, false
	}

	code: c.long
	curl.easy_getinfo(handle, .RESPONSE_CODE, &code)
	return int(code), out[:], true
}
