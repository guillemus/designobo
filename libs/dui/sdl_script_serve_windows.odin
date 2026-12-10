#+private
package dui

import "base:intrinsics"
import "core:os"
import "core:thread"
import "core:time"

// sdl_script_serve.odin's output files and time limit. Odin's os.stdout and os.stderr are what
// dui and fmt write to, so they're swapped for the check's files; Windows has no alarm, so a
// thread ends the process once a check runs past its deadline.
@(private = "file")
serve_std: [2]^os.File

@(private = "file")
serve_files: [2]^os.File

@(private = "file")
serve_deadline: i64

@(private = "file")
serve_watcher: ^thread.Thread

serve_std_save :: proc() {
	serve_std = {os.stdout, os.stderr}
}

serve_std_to :: proc(out, err: string) {
	for path, i in ([2]string{out, err}) {
		file, open_err := os.create(path)
		serve_files[i] = file if open_err == nil else nil
	}
	if serve_files[0] != nil do os.stdout = serve_files[0]
	if serve_files[1] != nil do os.stderr = serve_files[1]
}

serve_std_back :: proc() {
	os.stdout, os.stderr = serve_std[0], serve_std[1]
	for &file in serve_files {
		if file != nil do os.close(file)
		file = nil
	}
}

serve_alarm :: proc(seconds: uint) {
	if serve_watcher == nil {
		serve_watcher = thread.create_and_start(proc() {
			for {
				time.sleep(200 * time.Millisecond)
				deadline := intrinsics.atomic_load(&serve_deadline)
				if deadline != 0 && time.tick_now()._nsec > deadline do kill_self()
			}
		})
	}
	deadline: i64 = 0
	if seconds > 0 do deadline = time.tick_now()._nsec + i64(seconds) * i64(time.Second)
	intrinsics.atomic_store(&serve_deadline, deadline)
}
