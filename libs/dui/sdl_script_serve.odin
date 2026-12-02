#+build darwin
#+private
package dui

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"

// --dui-serve=FILE runs many checks in one process, which saves the launch each would cost: a
// line of FILE is a log path then the check's arguments, tab apart. Each check runs the app's
// main again, with the harness's state put back as a fresh process has it. It writes LOG.out and
// LOG.err, then LOG.code ("exit-code ms") once done; a check with no LOG.code didn't finish, and
// neither did those after it.
serve: struct {
	on:   bool,
	code: int,
}

SERVE_CHECK_SECONDS :: 60

serve_batch :: proc() -> string {
	for arg in os.args[1:] {
		if strings.has_prefix(arg, "--dui-serve=") do return arg[len("--dui-serve="):]
	}
	return ""
}

serve_run :: proc(batch: string) -> int {
	serve.on = true
	bytes, err := os.read_entire_file(batch, context.allocator)
	if err != nil {
		fmt.eprintln("can't read", batch)
		return 1
	}

	program := os.args[0]
	stdout_fd, stderr_fd := posix.dup(1), posix.dup(2)
	for line in strings.split_lines(string(bytes)) {
		if line == "" do continue
		// What a run leaves that serve_reset can't put back ends the batch; the rest run alone.
		if ax_watched() || windows_attached() > 0 do break

		fields := strings.split(line, "\t")
		log := fields[0]
		args := make([]string, len(fields))
		args[0] = program
		copy(args[1:], fields[1:])
		os.args = args

		serve_reset()
		serve_redirect(1, fmt.tprintf("%s.out", log))
		serve_redirect(2, fmt.tprintf("%s.err", log))
		start := time.tick_now()
		posix.alarm(SERVE_CHECK_SECONDS)
		// odin test builds have no main to call.
		when !ODIN_TEST do intrinsics.__entry_point()
		posix.alarm(0)
		ms := int(time.duration_milliseconds(time.tick_since(start)))
		posix.dup2(stdout_fd, 1)
		posix.dup2(stderr_fd, 2)
		_ = os.write_entire_file(fmt.tprintf("%s.code", log), transmute([]u8)fmt.tprintf("%d %d\n", serve.code, ms))
		free_all(context.temp_allocator)
	}
	return 0
}

serve_redirect :: proc(fd: posix.FD, path: string) {
	file := posix.open(
		strings.clone_to_cstring(path, context.temp_allocator),
		{.CREAT, .WRONLY, .TRUNC},
		{.IRUSR, .IWUSR, .IRGRP, .IROTH},
	)
	posix.dup2(file, fd)
	posix.close(file)
}

// The harness's state between runs, as a fresh process starts with it. What is set up once per
// process (swizzled methods, registered classes, observers that look up the current window) stays.
serve_reset :: proc() {
	script_args = {}
	script_hooks = {}
	script_keys_state = {}
	layout_script = {}
	settled_step = 0
	secure_input_hook = nil
	layout_shifted_hook = nil
	file_panel_denied = false
	clip_scripted = false
	clip_promise = {}
	script_clip_close()
	os_drag = {}
	pointer_held = {}
	momentum_stop()
	clear(&wheel_notes)
	script_app_reset()
	access_reset()
	display_reset()
	drag_reset()
	panel_reset()
	menu_popup_reset()
	pinch_reset()
	table_attrs_reset()
	reopen_reset()
}
