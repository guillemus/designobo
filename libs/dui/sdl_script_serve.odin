#+build !js
#+private
package dui

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import sdl "libs/sdl3"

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
	serve_std_save()
	for line in strings.split_lines(string(bytes)) {
		if line == "" do continue
		// What a run leaves that serve_reset can't put back ends the batch; the rest run alone.
		if os_serve_stuck() do break

		fields := strings.split(line, "\t")
		log := fields[0]
		args := make([]string, len(fields))
		args[0] = program
		copy(args[1:], fields[1:])
		os.args = args

		serve_reset()
		serve_std_to(fmt.tprintf("%s.out", log), fmt.tprintf("%s.err", log))
		start := time.tick_now()
		serve_alarm(SERVE_CHECK_SECONDS)
		// odin test builds have no main to call.
		when !ODIN_TEST do intrinsics.__entry_point()
		serve_alarm(0)
		ms := int(time.duration_milliseconds(time.tick_since(start)))
		serve_std_back()
		_ = os.write_entire_file(
			fmt.tprintf("%s.code", log),
			transmute([]u8)fmt.tprintf("%d %d\n", serve.code, ms),
		)
		free_all(context.temp_allocator)
	}
	when DUI_TEST do serve_text_shutdown()
	return 0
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
	if windowless do _ = sdl.ResetHint(sdl.HINT_VIDEO_DRIVER)
	windowless = false
	script_clip_close()
	delete(no_gpu_clip)
	no_gpu_clip = ""
	no_gpu_clip_count = 0
	clip_scripted = false
	clip_promise = {}
	os_drag = {}
	pointer_held = {}
	momentum_stop()
	script_app_reset()
	access_reset()
	display_reset()
	os_serve_reset()
}
