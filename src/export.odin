package designobo

import "app:applog"
import "app:prof"
import "app:render"
import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:thread"

// Export: a PNG per frame, drawn off screen a tile a frame, saved by a thread.

Export_Job :: struct {
	folder:  string,
	project: i64,
	frames:  []Export_Frame,
	scale:   int,
	at:      int,
	failed:  int,
	// The project as saved, read in mem as the job starts.
	designs: ^Designs,
	mem:     virtual.Arena,
	picture: Picture,
	saver:   ^thread.Thread,
	saved:   bool,
}

Export_Frame :: struct {
	id:   i64,
	path: string,
}

export_job: ^Export_Job

export_running :: proc() -> bool {
	return export_job != nil
}

// Draws what fits of the export in this frame, before anything else draws.
export_step :: proc() {
	job := export_job
	if job == nil do return

	clock.busy = true
	if job.saver != nil {
		if !thread.is_done(job.saver) do return

		export_next(job, job.saved)
	}

	if job.at >= len(job.frames) {
		export_finish()
		return
	}

	if job.picture.late == 0 && !export_open(job) {
		export_next(job, false)
		return
	}

	if !picture_step(&job.picture) do return

	render.picture_stop()
	if job.picture.pixels == nil {
		export_next(job, false)
		return
	}

	job.saver = thread.create_and_start_with_poly_data(
		job,
		export_save,
		init_context = applog.thread_context(),
	)
}

@(private = "file")
export_open :: proc(job: ^Export_Job) -> bool {
	context.allocator = virtual.arena_allocator(&job.mem)
	if job.designs == nil do job.designs = load_designs(job.project)

	frame := find_design(job.designs, job.frames[job.at].id)
	if frame == nil || !read_design(job.designs, frame) {
		return false
	}

	job.picture.scale = f64(job.scale)
	picture_open(job.designs, frame, &job.picture)
	return true
}

@(private = "file")
export_save :: proc(job: ^Export_Job) {
	prof.thread_label("export")
	context.allocator = runtime.heap_allocator()
	picture := &job.picture
	job.saved = save_png(job.frames[job.at].path, picture.pixels, picture.w, picture.h)
}

@(private = "file")
export_next :: proc(job: ^Export_Job, ok: bool) {
	if job.saver != nil {
		thread.destroy(job.saver)
		job.saver = nil
	}
	delete(job.picture.pixels, runtime.heap_allocator())
	job.picture = {}
	if !ok do job.failed += 1
	job.at += 1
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
	delete(job.folder)
	virtual.arena_destroy(&job.mem)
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
		if !already do append(&frames, frame)
	}

	if len(frames) > 0 do return frames, true

	for frame in app.frames {
		if is_design(frame) do append(&frames, frame)
	}
	return frames, false
}

export_start :: proc(frames: []^Design, scale: int) {
	if export_job != nil || len(frames) == 0 {
		return
	}

	context.allocator = runtime.heap_allocator()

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
		return
	}

	job := new(Export_Job)
	job.folder = folder
	job.project = app.project.id
	job.scale = scale
	job.frames = make([]Export_Frame, len(frames))

	used := make(map[string]int, allocator = context.temp_allocator)
	for frame, i in frames {
		name := file_safe(frame.name, context.temp_allocator)
		used[name] += 1
		if used[name] > 1 {
			name = fmt.tprintf("%s %d", name, used[name])
		}
		job.frames[i] = {frame.id, fmt.aprintf("%s/%s.png", folder, name)}
	}

	export_job = job
}

file_safe :: proc(name: string, allocator: runtime.Allocator) -> string {
	trimmed := strings.trim_space(name)
	if trimmed == "" do return "Untitled"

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
