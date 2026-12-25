package designobo

import "app:applog"
import "app:config"
import "app:db"
import "app:prof"
import "base:runtime"
import "core:net"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:thread"
import "core:time"
import sdl "libs:dui/libs/sdl3"

// Each open app listens on the first of these ports that is free: several can be open, each on a
// database of its own. A write tells them all, and they keep the messages about theirs.
NOTIFY_PORT :: 47432
NOTIFY_PORTS :: 16
NOTIFY_BUFFER_SIZE :: 4096

@(private = "file")
notify_first_port :: proc() -> int {
	if DUI_TEST && config.env.notify > 0 do return config.env.notify

	return NOTIFY_PORT
}

Notify :: struct {
	db_file: string,
}

notify: Notify

notify_db_file :: proc(allocator := context.allocator) -> string {
	db_path := db.path()

	db_path_cstring := strings.clone_to_cstring(db_path, context.temp_allocator)
	real_path := posix.realpath(db_path_cstring)
	if real_path != nil {
		defer posix.free(real_path)
		return strings.clone_from_cstring(real_path, allocator)
	}

	absolute_path :=
		os.get_absolute_path(db_path, allocator) or_else strings.clone(db_path, allocator)
	return absolute_path
}

notify_listen :: proc() {
	if db.path() == ":memory:" do return

	listen_socket: net.TCP_Socket
	err: net.Network_Error
	for i in 0 ..< NOTIFY_PORTS {
		listen_socket, err = net.listen_tcp({net.IP4_Loopback, notify_first_port() + i})
		if err == nil do break
	}
	if err != nil do return

	posix.fcntl(posix.FD(listen_socket), .SETFD, i32(posix.FD_CLOEXEC))
	notify.db_file = notify_db_file(runtime.heap_allocator())
	thread.create_and_start_with_poly_data(
		listen_socket,
		notify_serve,
		init_context = applog.thread_context(),
		self_cleanup = true,
	)
}

@(private = "file")
notify_serve :: proc(listen_socket: net.TCP_Socket) {
	context.allocator = runtime.heap_allocator()
	prof.thread_label("notify")
	buffer: [NOTIFY_BUFFER_SIZE]u8

	for {
		client, _, accept_err := net.accept_tcp(listen_socket)
		if accept_err != nil {
			time.sleep(100 * time.Millisecond)
			continue
		}

		posix.fcntl(posix.FD(client), .SETFD, i32(posix.FD_CLOEXEC))
		_ = net.set_option(client, .Receive_Timeout, time.Second)

		received := 0
		for received < len(buffer) {
			chunk_size, recv_err := net.recv_tcp(client, buffer[received:])
			if recv_err != nil || chunk_size == 0 {
				break
			}

			received += chunk_size
			if buffer[received - 1] == '\n' {
				break
			}
		}
		net.close(client)

		message := strings.trim_space(string(buffer[:received]))
		if message != notify.db_file do continue

		wake := sdl.Event {
			type = .USER,
		}
		_ = sdl.PushEvent(&wake)
	}
}

notify_post :: proc() {
	db_file := notify_db_file(context.temp_allocator)
	message := strings.concatenate({db_file, "\n"}, context.temp_allocator)

	for i in 0 ..< NOTIFY_PORTS {
		connection, err := net.dial_tcp_from_endpoint({net.IP4_Loopback, notify_first_port() + i})
		if err != nil do continue

		_, _ = net.send_tcp(connection, transmute([]u8)message)
		net.close(connection)
	}
}
