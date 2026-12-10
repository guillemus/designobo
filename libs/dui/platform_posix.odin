#+build darwin, linux
#+private
package dui

import "core:sys/posix"

// The process primitives the harness and the trace need, here for macOS and Linux and in
// platform_windows.odin for Windows.

when ODIN_OS == .Linux {
	foreign import libc "system:c"

	@(default_calling_convention = "c")
	foreign libc {
		flock :: proc(fd: i32, operation: i32) -> i32 ---
	}
}

@(private = "file")
transition_fd: posix.FD = -1

// Takes, without waiting, the lock test apps share to take turns at window transitions.
transition_lock :: proc() -> bool {
	LOCK_EX :: 2
	LOCK_NB :: 4
	if transition_fd < 0 {
		transition_fd = posix.open(
			"/tmp/dui-window-transition.lock",
			{.CREAT, .RDWR},
			{.IRUSR, .IWUSR},
		)
	}
	return transition_fd >= 0 && flock(i32(transition_fd), LOCK_EX | LOCK_NB) == 0
}

transition_unlock :: proc() {
	LOCK_UN :: 8
	if transition_fd < 0 do return
	_ = flock(i32(transition_fd), LOCK_UN)
	posix.close(transition_fd)
	transition_fd = -1
}

// Ends the process at once, as a crash would.
kill_self :: proc() {
	posix.kill(posix.getpid(), .SIGKILL)
}

thread_cpu_ns :: proc() -> i64 {
	spec: posix.timespec
	posix.clock_gettime(.THREAD_CPUTIME_ID, &spec)
	return i64(spec.tv_sec) * 1_000_000_000 + i64(spec.tv_nsec)
}
