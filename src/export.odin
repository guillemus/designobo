package designobo

import "app:applog"
import "app:config"
import "app:design"
import "app:prof"
import "app:render"
import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:thread"
import "libs:dui"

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
	crop: Maybe([4]f64),
}

// What Export draws: a frame whole, or a layer's box in it (crop, in the frame's px).
Export_Item :: struct {
	frame: ^Design,
	name:  string,
	layer: bool,
	crop:  Maybe([4]f64),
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
	when DUI_TEST do test_gpu_app_drawing()

	context.allocator = virtual.arena_allocator(&job.mem)
	if job.designs == nil do job.designs = load_designs(job.project)

	frame := find_design(job.designs, job.frames[job.at].id)
	if frame == nil || !read_design(job.designs, frame) {
		return false
	}

	job.picture.scale = f64(job.scale)
	job.picture.crop = job.frames[job.at].crop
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

	// A scripted run doesn't open the folder: that would show a Finder window.
	if exported > 0 && !dui.scripted(dui_host.ui) {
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

Export_Summary :: struct {
	count:      int,
	selected:   bool,
	layers:     bool,
	components: bool,
}

// export_summary is what the card shows without building the items export_start needs.
export_summary :: proc() -> Export_Summary {
	summary: Export_Summary
	whole := make(map[i64]bool, allocator = tick_alloc())
	whole_count := 0
	for id in app.selection {
		frame := find_design(app.designs, frame_of_node(id))
		if frame == nil || !is_design(frame) || !is_root(id) || whole[frame.id] do continue

		whole[frame.id] = true
		whole_count += 1
	}

	layer_count := 0
	for id in app.selection {
		frame := find_design(app.designs, frame_of_node(id))
		if frame == nil || !is_design(frame) || is_root(id) || whole[frame.id] do continue
		if !read_design(app.designs, frame) do continue

		_, drawn := render.node_world_rect(id)
		if !drawn do continue

		layer_count += 1
	}

	summary.count = whole_count + layer_count
	if summary.count > 0 {
		summary.selected = true
		summary.layers = whole_count == 0
		if layer_count == 0 {
			summary.components = true
			for frame_id in whole {
				if !design_placed(app.designs, frame_id) {
					summary.components = false
					break
				}
			}
		}
		return summary
	}

	summary.count = app.page_designs
	if summary.count == 0 do return summary

	summary.components = true
	for frame in app.frames {
		if is_design(frame) && !design_placed(app.designs, frame.id) {
			summary.components = false
			break
		}
	}
	return summary
}

// export_items are the selected frames whole and the selected layers as their boxes, a frame
// selected whole needing no layers of its own. With nothing selected, every frame of the page.
export_items :: proc() -> (items: [dynamic]Export_Item, selected: bool) {
	items = make([dynamic]Export_Item, tick_alloc())
	whole := make(map[i64]bool, allocator = tick_alloc())
	for id in app.selection {
		frame := find_design(app.designs, frame_of_node(id))
		if frame == nil || !is_design(frame) || !is_root(id) || whole[frame.id] do continue

		whole[frame.id] = true
		append(&items, Export_Item{frame = frame, name = frame.name})
	}

	for id in app.selection {
		frame := find_design(app.designs, frame_of_node(id))
		if frame == nil || !is_design(frame) || is_root(id) || whole[frame.id] do continue
		if !read_design(app.designs, frame) do continue

		rect, drawn := render.node_world_rect(id)
		if !drawn do continue

		origin, _ := frame_rect(frame.id)
		name := layer_name(frame, id)
		crop := [4]f64{rect[0] - origin[0], rect[1] - origin[1], rect[2], rect[3]}
		append(&items, Export_Item{frame = frame, name = name, layer = true, crop = crop})
	}

	if len(items) > 0 do return items, true

	for frame in app.frames {
		if is_design(frame) do append(&items, Export_Item{frame = frame, name = frame.name})
	}
	return items, false
}

export_start :: proc(items: []Export_Item, scale: int) {
	if export_job != nil || len(items) == 0 {
		return
	}

	context.allocator = runtime.heap_allocator()

	home := config.env.home
	page_name := ""
	for listed_page in app.pages {
		if listed_page.id == app.page {
			page_name = listed_page.name
			break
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
	job.frames = make([]Export_Frame, len(items))

	// By lowercase name, as the disk doesn't tell Card from card.
	used := make(map[string]bool, allocator = context.temp_allocator)
	for item, i in items {
		base_name := file_safe(item.name, context.temp_allocator)
		name := base_name
		key := strings.to_lower(name, context.temp_allocator)
		for number := 2; used[key]; number += 1 {
			name = fmt.tprintf("%s %d", base_name, number)
			key = strings.to_lower(name, context.temp_allocator)
		}
		used[key] = true
		job.frames[i] = {item.frame.id, fmt.aprintf("%s/%s.png", folder, name), item.crop}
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

@(private = "file")
layer_name :: proc(frame: ^Design, id: string) -> string {
	if !read_design(app.designs, frame) do return id

	node := node_of(frame, id)
	if node == nil do return id

	base_name := design.base_of(node).name
	if base_name == "" do return id

	return base_name
}
