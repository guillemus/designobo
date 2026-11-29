package designobo

import "app:applog"
import "app:db"
import "app:look"
import "app:render"
import "base:runtime"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"

EXPORT_WINDOW_MAX :: [2]f32{1600, 1200}

Export_Job :: struct {
	binary, db_path, folder: string,
	frames:                  []Export_Frame,
	scale:                   int,
	done:                    int,
	failed:                  int,
	finished:                bool,
}

Export_Frame :: struct {
	id:     i64,
	path:   string,
	pixels: [2]int,
	window: [2]int,
}

export_job: ^Export_Job

export_running :: proc() -> bool {
	if export_job == nil {
		return false
	}

	if !sync.atomic_load(&export_job.finished) {
		wake_in(0.25)
		return true
	}

	export_finish()
	return false
}

@(private = "file")
export_finish :: proc() {
	job := export_job
	export_job = nil

	exported := len(job.frames) - job.failed
	switch {
	case exported == 0:
		toast("Couldn't export the frames")
	case job.failed > 0:
		toast(
			tprintf("Exported %d of %d frames to Downloads/Designobo", exported, len(job.frames)),
		)
	case exported == 1:
		toast("Exported 1 frame to Downloads/Designobo")
	case:
		toast(tprintf("Exported %d frames to Downloads/Designobo", exported))
	}

	if exported > 0 {
		open_url(tprintf("file://%s", job.folder))
	}

	context.allocator = runtime.heap_allocator()
	for frame in job.frames {
		delete(frame.path)
	}
	delete(job.frames)
	delete(job.binary)
	delete(job.db_path)
	delete(job.folder)
	free(job)
}

export_frames :: proc() -> (frames: [dynamic]^Design, selected: bool) {
	frames = make([dynamic]^Design, tick_alloc())
	for id in app.selection {
		frame := find_design(app.designs, frame_of_node(id))
		if frame == nil || !is_design(frame) {
			continue
		}

		already := false
		for listed in frames {
			already ||= listed.id == frame.id
		}
		if !already {
			append(&frames, frame)
		}
	}

	if len(frames) > 0 {
		return frames, true
	}

	for frame in app.frames {
		if is_design(frame) {
			append(&frames, frame)
		}
	}
	return frames, false
}

export_start :: proc(frames: []^Design, scale: int) {
	if export_job != nil || len(frames) == 0 {
		return
	}

	context.allocator = runtime.heap_allocator()

	binary, binary_err := os.get_executable_path(context.allocator)
	if binary_err != nil {
		toast("Can't find the app to export with")
		return
	}

	home := os.get_env("HOME", context.temp_allocator)
	page_name := ""
	for listed_page in app.pages {
		if listed_page.id == app.page {
			page_name = listed_page.name
		}
	}

	folder := fmt.aprintf(
		"%s/Downloads/Designobo/%s · %s",
		home,
		file_safe(app.project.name, context.temp_allocator),
		file_safe(page_name, context.temp_allocator),
	)
	if make_err := os.make_directory_all(folder); make_err != nil {
		toast(tprintf("Can't make %s", folder))
		delete(folder)
		delete(binary)
		return
	}

	job := new(Export_Job)
	job.binary = binary
	job.db_path = strings.clone(db.path())
	job.folder = folder
	job.scale = scale
	job.frames = make([]Export_Frame, len(frames))

	used := make(map[string]int, allocator = context.temp_allocator)
	for frame, i in frames {
		name := file_safe(frame.name, context.temp_allocator)
		used[name] += 1
		if used[name] > 1 {
			name = fmt.tprintf("%s %d", name, used[name])
		}
		box, _ := render.node_world_rect(frame_key(frame.id))
		pixels := [2]int {
			max(int(math.round(box[2] * f64(scale))), 1),
			max(int(math.round(box[3] * f64(scale))), 1),
		}
		ratio := look.pixel_ratio()
		window := [2]f32{f32(pixels.x) / ratio, f32(pixels.y) / ratio}
		fit := min(1, EXPORT_WINDOW_MAX.x / window.x, EXPORT_WINDOW_MAX.y / window.y)
		window_size := [2]int {
			max(int(math.ceil(window.x * fit)), 1),
			max(int(math.ceil(window.y * fit)), 1),
		}
		job.frames[i] = {frame.id, fmt.aprintf("%s/%s.png", folder, name), pixels, window_size}
	}

	export_job = job
	thread.create_and_start_with_poly_data(
		job,
		export_run,
		init_context = applog.thread_context(),
		self_cleanup = true,
	)
	wake_in(0.25)
}

@(private = "file")
export_run :: proc(job: ^Export_Job) {
	env, _ := os.environ(context.temp_allocator)
	env_list := make([dynamic]string, context.temp_allocator)
	for entry in env {
		if strings.has_prefix(entry, "DESIGNOBO_") {
			continue
		}
		append(&env_list, entry)
	}
	append(&env_list, fmt.tprintf("DESIGNOBO_DB=%s", job.db_path))
	append(&env_list, "DESIGNOBO_HZ=60")

	for frame in job.frames {
		_ = os.remove(frame.path)
		steps := fmt.tprintf(
			"bare:%d;idle;shotsize:%dx%d;shot:%s;quit",
			frame.id,
			frame.pixels.x,
			frame.pixels.y,
			frame.path,
		)
		frame_env := make([dynamic]string, context.temp_allocator)
		append(&frame_env, ..env_list[:])
		append(&frame_env, fmt.tprintf("DESIGNOBO_SIZE=%dx%d", frame.window.x, frame.window.y))
		append(&frame_env, fmt.tprintf("DESIGNOBO_DO=%s", steps))

		description := os.Process_Desc {
			command = {job.binary},
			env     = frame_env[:],
		}

		process, start_err := os.process_start(description)
		if start_err != nil {
			sync.atomic_add(&job.failed, 1)
			continue
		}

		state, wait_err := os.process_wait(process)
		if wait_err != nil || !state.success || !os.exists(frame.path) {
			sync.atomic_add(&job.failed, 1)
		}
		sync.atomic_add(&job.done, 1)
	}

	sync.atomic_store(&job.finished, true)
}

file_safe :: proc(name: string, allocator: runtime.Allocator) -> string {
	trimmed := strings.trim_space(name)
	if trimmed == "" {
		return "Untitled"
	}

	builder := strings.builder_make(allocator)
	for character in trimmed {
		switch character {
		case '/', ':', ';', '\\', 0:
			strings.write_rune(&builder, '-')
		case:
			strings.write_rune(&builder, character)
		}
	}
	return strings.to_string(builder)
}
