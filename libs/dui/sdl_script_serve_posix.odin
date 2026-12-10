#+build darwin, linux
#+private
package dui

import "core:strings"
import "core:sys/posix"

// sdl_script_serve.odin's output files and time limit: the standard descriptors point at the
// check's files, and SIGALRM ends a check that hangs.
@(private = "file")
serve_std: [2]posix.FD

serve_std_save :: proc() {
	serve_std = {posix.dup(1), posix.dup(2)}
}

serve_std_to :: proc(out, err: string) {
	serve_redirect(1, out)
	serve_redirect(2, err)
}

serve_std_back :: proc() {
	posix.dup2(serve_std[0], 1)
	posix.dup2(serve_std[1], 2)
}

serve_alarm :: proc(seconds: uint) {
	posix.alarm(u32(seconds))
}

@(private = "file")
serve_redirect :: proc(fd: posix.FD, path: string) {
	file := posix.open(
		strings.clone_to_cstring(path, context.temp_allocator),
		{.CREAT, .WRONLY, .TRUNC},
		{.IRUSR, .IWUSR, .IRGRP, .IROTH},
	)
	posix.dup2(file, fd)
	posix.close(file)
}
