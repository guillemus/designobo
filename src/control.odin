package designobo

import "core:fmt"
import "core:net"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "core:time"
import r "render"
import sdl "vendor:sdl3"

// DESIGNOBO_CONTROL=1 (or a port) lets another program drive the app as it runs:
// `designobo ctl STEP...` sends script steps (script.odin) and prints what they said once
// they're done. Between calls the app idles as it does for a person.

CONTROL_PORT :: 47431

Control :: struct {
	on:       bool,
	lock:     sync.Mutex,
	asked:    string,
	answered: sync.Sema,
	reply:    strings.Builder,
	running:  bool,
	started:  f64,
	quit:     bool,
	frames:   int,
	work:     f64,
	slowest:  f64,
}

control: Control

control_port :: proc() -> int {
	v := os.get_env("DESIGNOBO_CONTROL", context.temp_allocator)
	if p, ok := strconv.parse_int(v); ok && p > 1 do return p
	return CONTROL_PORT
}

control_wanted :: proc() -> bool {
	return os.get_env("DESIGNOBO_CONTROL", context.temp_allocator) != ""
}

control_init :: proc() {
	if !control_wanted() do return

	control.on = true
	port := control_port()

	sock, err := net.listen_tcp({net.IP4_Loopback, port})
	for try := 1; err != nil; try += 1 {
		if try == 50 {
			fmt.eprintfln("designobo: can't listen on port %d: %v", port, err)
			os.exit(1)
		}

		time.sleep(100 * time.Millisecond)
		sock, err = net.listen_tcp({net.IP4_Loopback, port})
	}

	posix.fcntl(posix.FD(sock), .SETFD, i32(posix.FD_CLOEXEC))
	fmt.printfln("designobo: controlled on port %d", port)
	thread.create_and_start_with_poly_data(sock, control_serve, self_cleanup = true)
}

@(private = "file")
control_serve :: proc(sock: net.TCP_Socket) {
	buf := make([]u8, 1 << 20)
	for {
		c, _, err := net.accept_tcp(sock)
		if err != nil do continue

		// Or ffmpeg, started by a record step meanwhile, keeps the reply's connection open.
		posix.fcntl(posix.FD(c), .SETFD, i32(posix.FD_CLOEXEC))

		n := 0
		for n < len(buf) {
			k, rerr := net.recv_tcp(c, buf[n:])
			if rerr != nil || k == 0 do break
			n += k
			if buf[n - 1] == '\n' do break
		}

		if asked := string(buf[:n]); strings.contains_rune(asked, '\r') || strings.contains(asked, " HTTP/") {
			net.close(c)
			continue
		}

		sync.mutex_lock(&control.lock)
		// Not copied: this thread waits for the answer before reading into buf again.
		control.asked = strings.trim_space(string(buf[:n]))
		sync.mutex_unlock(&control.lock)

		e: sdl.Event
		e.type = .USER
		_ = sdl.PushEvent(&e)
		sync.sema_wait(&control.answered)

		out := transmute([]u8)strings.to_string(control.reply)
		for len(out) > 0 {
			k, serr := net.send_tcp(c, out)
			if serr != nil do break
			out = out[k:]
		}

		net.close(c)
	}
}

say :: proc(format: string, args: ..any) {
	if control.on do fmt.sbprintfln(&control.reply, format, ..args)
	else do fmt.printfln(format, ..args)
	log_line(format, ..args)
}

// Runs after each frame: takes up steps that came in, notes how frames went.
control_frame :: proc(work_ms: f64) {
	if !control.on do return

	if control.running {
		control.frames += 1
		control.work += work_ms
		control.slowest = max(control.slowest, work_ms)
		return
	}

	sync.mutex_lock(&control.lock)
	asked := control.asked
	control.asked = ""
	sync.mutex_unlock(&control.lock)

	if asked == "" do return

	script_load(asked)
	strings.builder_reset(&control.reply)
	control.started = r.real_ms()
	control.frames, control.work, control.slowest = 0, 0, 0
	control.running = true
}

control_done :: proc() {
	script.on = false
	control.running = false

	nf := max(control.frames, 1)
	fmt.sbprintfln(
		&control.reply,
		"done in %.0f ms: %d frames, %.2f ms of work a frame on average, slowest %.2f ms",
		r.real_ms() - control.started,
		control.frames,
		control.work / f64(nf),
		control.slowest,
	)

	sync.sema_post(&control.answered)
	if control.quit do plat.quit = true
}

// `designobo ctl STEP...`: sends the steps to the app listening and prints its reply.
ctl_main :: proc() -> int {
	if len(os.args) < 3 {
		fmt.eprintln("usage: designobo ctl STEP... (to an app run with DESIGNOBO_CONTROL=1)")
		return 2
	}

	line := fmt.tprintf("%s\n", strings.join(os.args[2:], ";", context.temp_allocator))

	sock: net.TCP_Socket
	for try := 0;; try += 1 {
		s, err := net.dial_tcp_from_endpoint({net.IP4_Loopback, control_port()})
		if err == nil {
			sock = s
			break
		}

		if try == 3000 {
			fmt.eprintfln("designobo: nothing listens on port %d: %v", control_port(), err)
			return 1
		}

		time.sleep(10 * time.Millisecond)
	}

	defer net.close(sock)
	_ = net.set_option(sock, .Receive_Timeout, 600 * time.Second)
	_, _ = net.send_tcp(sock, transmute([]u8)line)

	buf: [16 * 1024]u8
	out: strings.Builder
	for {
		k, err := net.recv_tcp(sock, buf[:])
		if err != nil || k == 0 do break
		os.write(os.stdout, buf[:k])
		strings.write_bytes(&out, buf[:k])
	}

	// A step that failed (script.odin's fail) fails the command, so a shell script stops there.
	return strings.contains(strings.to_string(out), "error: ") ? 1 : 0
}
