package designobo

import "base:runtime"
import "core:net"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:thread"
import "core:time"
import "db"
import r "render"
import sdl "vendor:sdl3"

NOTIFY_PORT :: 47432

Notify :: struct {
	library: string,
}

notify: Notify

notify_library :: proc(allocator := context.allocator) -> string {
	p := db.path()
	if real := posix.realpath(strings.clone_to_cstring(p, context.temp_allocator)); real != nil {
		defer posix.free(real)
		return strings.clone_from_cstring(real, allocator)
	}
	if abs, err := os.get_absolute_path(p, allocator); err == nil do return abs
	return strings.clone(p, allocator)
}

notify_listen :: proc() {
	if db.path() == ":memory:" do return
	sock, err := net.listen_tcp({net.IP4_Loopback, NOTIFY_PORT})
	if err != nil do return

	posix.fcntl(posix.FD(sock), .SETFD, i32(posix.FD_CLOEXEC))
	notify.library = notify_library(runtime.heap_allocator())
	thread.create_and_start_with_poly_data(sock, notify_serve, self_cleanup = true)
}

@(private = "file")
notify_serve :: proc(sock: net.TCP_Socket) {
	context.allocator = runtime.heap_allocator()
	r.thread_label("notify")
	buf: [4096]u8

	for {
		c, _, err := net.accept_tcp(sock)
		if err != nil {
			time.sleep(100 * time.Millisecond)
			continue
		}

		posix.fcntl(posix.FD(c), .SETFD, i32(posix.FD_CLOEXEC))
		_ = net.set_option(c, .Receive_Timeout, time.Second)

		n := 0
		for n < len(buf) {
			k, rerr := net.recv_tcp(c, buf[n:])
			if rerr != nil || k == 0 do break
			n += k
			if buf[n - 1] == '\n' do break
		}
		net.close(c)

		if strings.trim_space(string(buf[:n])) != notify.library do continue

		wake := sdl.Event {
			type = .USER,
		}
		_ = sdl.PushEvent(&wake)
	}
}

notify_post :: proc() {
	c, err := net.dial_tcp_from_endpoint({net.IP4_Loopback, NOTIFY_PORT})
	if err != nil do return
	defer net.close(c)

	msg := strings.concatenate({notify_library(context.temp_allocator), "\n"}, context.temp_allocator)
	_, _ = net.send_tcp(c, transmute([]u8)msg)
}
