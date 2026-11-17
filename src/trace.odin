package designobo

import "core:c/libc"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import r "render"

@(private = "file")
trace_file: ^libc.FILE

foreign import libproc "system:System"

@(private = "file")
foreign libproc {
	proc_pid_rusage :: proc(pid: i32, flavor: i32, buffer: rawptr) -> i32 ---
	getpid :: proc() -> i32 ---
}

trace_init :: proc() {
	path := os.get_env("DESIGNOBO_TRACE", context.temp_allocator)
	if path == "" do return
	trace_file = libc.fopen(strings.clone_to_cstring(path, context.temp_allocator), "w")
}

trace_step :: proc(index: int, step: string) {
	if trace_file == nil do return
	trace_write(fmt.tprintf("step\t%.3f\t%d\t%d\t%s\n", wall_ms(), index, footprint(), step))
}

trace_frame :: proc(start: f64, step_ms, frame_ms: f64) {
	if trace_file == nil do return
	s := r.st.stats
	trace_write(
		fmt.tprintf(
			"frame\t%.3f\t%.3f\t%.3f\t%d\t%d\t%d\t%d\t%d\n",
			wall_ms() - (r.real_ms() - start),
			step_ms,
			frame_ms,
			s.instances,
			s.nodes_visited,
			s.draw_calls,
			s.image_bytes,
			footprint(),
		),
	)
}

@(private = "file")
trace_write :: proc(line: string) {
	libc.fwrite(raw_data(line), 1, uint(len(line)), trace_file)
	libc.fflush(trace_file)
}

@(private = "file")
wall_ms :: proc() -> f64 {
	return f64(time.to_unix_nanoseconds(time.now())) / 1e6
}

@(private = "file")
footprint :: proc() -> u64 {
	info: [64]u64
	if proc_pid_rusage(getpid(), 2, &info) != 0 do return 0
	return info[9]
}
