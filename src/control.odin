package designobo

import "app:applog"
import "app:config"
import "app:render"
import "core:fmt"
import "core:log"
import "core:net"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "core:time"
import "libs:dui"
import sdl "libs:dui/libs/sdl3"

// In test builds (DUI_TEST), DESIGNOBO_CONTROL=1 (or a port) lets another program drive the app as it runs:
// `designobo ctl STEP...` sends script steps (script.odin) and prints what they said once
// they're done. Between calls the app idles as it does for a person.

CONTROL_PORT :: 47431

Control :: struct {
	enabled:  bool,
	lock:     sync.Mutex,
	asked:    string,
	answered: sync.Sema,
	reply:    strings.Builder,
	running:  bool,
	started:  f64,
	quit:     bool,
	ticks:    int,
	work_ms:  f64,
	slowest:  f64,
}

control: Control

control_port :: proc() -> int {
	port_setting := config.env.control
	port, ok := strconv.parse_int(port_setting)
	if ok && port > 1 do return port

	return CONTROL_PORT
}

control_wanted :: proc() -> bool {
	return DUI_TEST && config.env.control != ""
}

@(private = "file")
CONTROL_LISTEN_TRIES :: 50

@(private = "file")
CONTROL_RECEIVE_BUFFER_SIZE :: 1 << 20

@(private = "file")
CTL_DIAL_TRIES :: 3000

@(private = "file")
CTL_REPLY_TIMEOUT :: 600 * time.Second

control_init :: proc() {
	if !control_wanted() do return

	control.enabled = true
	port := control_port()

	socket, err := net.listen_tcp({net.IP4_Loopback, port})
	for try := 1; err != nil; try += 1 {
		if try == CONTROL_LISTEN_TRIES {
			log.errorf("can't listen on port %d: %v", port, err)
			os.exit(1)
		}

		time.sleep(100 * time.Millisecond)
		socket, err = net.listen_tcp({net.IP4_Loopback, port})
	}

	posix.fcntl(posix.FD(socket), .SETFD, i32(posix.FD_CLOEXEC))
	fmt.printfln("designobo: controlled on port %d", port)
	thread.create_and_start_with_poly_data(
		socket,
		control_serve,
		init_context = applog.thread_context(),
		self_cleanup = true,
	)
}

@(private = "file")
control_serve :: proc(socket: net.TCP_Socket) {
	request_buf := make([]u8, CONTROL_RECEIVE_BUFFER_SIZE)
	for {
		client, _ := net.accept_tcp(socket) or_continue

		// Or ffmpeg, started by a record step meanwhile, keeps the reply's connection open.
		posix.fcntl(posix.FD(client), .SETFD, i32(posix.FD_CLOEXEC))

		received := 0
		for received < len(request_buf) {
			chunk_size, receive_err := net.recv_tcp(client, request_buf[received:])
			if receive_err != nil || chunk_size == 0 {
				break
			}

			received += chunk_size
			if control_request_whole(string(request_buf[:received])) do break
		}

		asked := string(request_buf[:received])
		over_http := control_is_http(asked)
		if over_http {
			steps, ok := control_http_steps(asked)
			if !ok {
				net.close(client)
				continue
			}
			asked = steps
		}

		// Nothing to run would never be answered.
		if strings.trim_space(asked) == "" {
			net.close(client)
			continue
		}

		sync.mutex_lock(&control.lock)
		// Not copied: this thread waits for the answer before reading into request_buf again.
		control.asked = strings.trim_space(asked)
		sync.mutex_unlock(&control.lock)

		wake_event: sdl.Event
		wake_event.type = .USER
		_ = sdl.PushEvent(&wake_event)
		sync.sema_wait(&control.answered)

		answer := strings.to_string(control.reply)
		if over_http {
			answer = fmt.tprintf(
				"HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s",
				len(answer),
				answer,
			)
		}
		unsent := transmute([]u8)answer
		for len(unsent) > 0 {
			sent := net.send_tcp(client, unsent) or_break

			unsent = unsent[sent:]
		}

		net.close(client)
		free_all(context.temp_allocator)
	}
}

@(private = "file")
control_is_http :: proc(request: string) -> bool {
	return strings.contains_rune(request, '\r') || strings.contains(request, " HTTP/")
}

// Steps end with a line break, and an HTTP request once its body is in.
@(private = "file")
control_request_whole :: proc(request: string) -> bool {
	if !control_is_http(request) do return strings.has_suffix(request, "\n")

	head, separator, body := strings.partition(request, "\r\n\r\n")
	if separator == "" do return false

	length, _ := strconv.parse_int(control_http_header(head, "content-length"))
	return len(body) >= length
}

@(private = "file")
control_http_header :: proc(head, name: string) -> string {
	rest := head
	for line in strings.split_lines_iterator(&rest) {
		key, _, value := strings.partition(line, ":")
		if strings.equal_fold(key, name) do return strings.trim_space(value)
	}
	return ""
}

// The headless tests post their steps, which is quicker than a `designobo ctl` each. A web page
// can't: it may send neither the header, without asking first, nor another Host.
@(private = "file")
control_http_steps :: proc(request: string) -> (string, bool) {
	head, _, body := strings.partition(request, "\r\n\r\n")
	allowed := control_http_header(head, "x-designobo-control") == "1"
	host := control_http_header(head, "host")
	if !allowed || host != fmt.tprintf("127.0.0.1:%d", control_port()) do return "", false

	return body, true
}

// The harness's output: the reply while a ctl call runs, else stdout.
script_print :: proc(text: string) {
	if control.running {
		strings.write_string(&control.reply, text)
	} else {
		_, _ = os.write_string(os.stdout, text)
	}
}

// Between frames: takes up steps that came in.
control_poll :: proc() -> bool {
	if !control.enabled || control.running {
		return false
	}

	sync.mutex_lock(&control.lock)
	asked := control.asked
	control.asked = ""
	sync.mutex_unlock(&control.lock)

	if asked == "" do return false

	strings.builder_reset(&control.reply)
	control.started = render.real_ms()
	control.ticks = 0
	control.work_ms = 0
	control.slowest = 0
	control.running = true
	dui.script_run(dui_host.ui, asked)
	return true
}

// After each frame: notes how frames went.
control_frame :: proc(work_ms: f64) {
	if !control.running do return

	control.ticks += 1
	control.work_ms += work_ms
	control.slowest = max(control.slowest, work_ms)
}

// The steps ran out: the reply goes back, and the app waits for more.
control_done :: proc(_: ^dui.UI, _: rawptr) {
	if control.running {
		control.running = false
		tick_count := max(control.ticks, 1)
		elapsed_ms := render.real_ms() - control.started
		average_work_ms := control.work_ms / f64(tick_count)
		fmt.sbprintfln(
			&control.reply,
			"done in %.0f ms: %d frames, %.2f ms of work a frame on average, slowest %.2f ms",
			elapsed_ms,
			control.ticks,
			average_work_ms,
			control.slowest,
		)
		sync.sema_post(&control.answered)
	}
	if control.quit do app_quit()
}

// `designobo ctl STEP...`: sends the steps to the app listening and prints its reply.
ctl_main :: proc() -> int {
	if len(os.args) < 3 {
		fmt.eprintln("usage: designobo ctl STEP... (to an app run with DESIGNOBO_CONTROL=1)")
		return 2
	}

	steps := strings.join(os.args[2:], ";", context.temp_allocator)
	line := fmt.tprintf("%s\n", steps)

	socket: net.TCP_Socket
	for try := 0;; try += 1 {
		dialed, err := net.dial_tcp_from_endpoint({net.IP4_Loopback, control_port()})
		if err == nil {
			socket = dialed
			break
		}

		if try == CTL_DIAL_TRIES {
			fmt.eprintfln("designobo: nothing listens on port %d: %v", control_port(), err)
			return 1
		}

		time.sleep(10 * time.Millisecond)
	}

	defer net.close(socket)
	_ = net.set_option(socket, .Receive_Timeout, CTL_REPLY_TIMEOUT)
	_, _ = net.send_tcp(socket, transmute([]u8)line)

	reply_buf: [16 * 1024]u8
	reply: strings.Builder
	for {
		received, err := net.recv_tcp(socket, reply_buf[:])
		if err != nil || received == 0 {
			break
		}

		os.write(os.stdout, reply_buf[:received])
		strings.write_bytes(&reply, reply_buf[:received])
	}

	// A step that failed fails the command, so a shell script stops there.
	for line in strings.split_lines(strings.to_string(reply), context.temp_allocator) {
		if strings.has_prefix(line, "FAIL") do return 1
	}

	return 0
}
