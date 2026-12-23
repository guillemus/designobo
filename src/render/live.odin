package renderer

import "app:prof"
import "core:math"
import "core:slice"
import "libs:dui"

LIVE_BUDGET :: 96 << 20
LIVE_LEFT_BUDGET :: 16 << 20
LIVE_MARGIN :: 0.5
LIVE_EDGE :: 0.2
LIVE_ZOOM_DRIFT :: 2.0
LIVE_MAGNIFY :: 1.1
LIVE_AHEAD :: 1.5
LIVE_AHEAD_MAX :: 4.0
LIVE_RESERVE :: 0.4

Live_Entry :: struct {
	screen:        i32,
	version:       u64,
	gen:           u32,
	edits:         u32,
	playback:      u32, // playback_id
	x, y:          f64,
	camera:        Camera,
	pixel_ratio:   f32,
	cover:         Rect,
	content:       u64,
	base:          u64,
	loads:         u64,
	incomplete:    bool,
	retry:         bool,
	missing:       bool, // it has an image that failed to load
	buffer:        dui.Gpu_Buffer, // its own draw commands are in commands
	count:         int,
	commands:      [dynamic]Draw_Command,
	textures:      [dynamic][2]u32,
	used:          u64,
	magnification: f32,
	gap:           bool,
	// A blur in it reads the pixels around it.
	reads_around:  bool,
	bake:          Bake,
}

Live_Ref :: struct {
	command:   i32,
	fallback:  bool,
	slot:      i32,
	uid:       u64,
	entry:     i32,
	transform: [4]f32,
}

Live_Want :: struct {
	ref:      i32,
	class:    u8,
	distance: f32,
	estimate: f64,
}

Lives :: struct {
	entries: [dynamic]Live_Entry,
	free:    [dynamic]i32,
	scratch: Batch,
	bytes:   int,
	wants:   [dynamic]Live_Want,
	waiting: bool,
}

Live_State :: enum u8 {
	Exact,
	Inexact,
	Retry,
	Stale,
	Magnified,
	Invalid,
	Edited,
	Missing,
}

lives_init :: proc() {
	lives := &state.lives
	lives.entries = make([dynamic]Live_Entry, 0, 64, state.allocator)
	lives.free = make([dynamic]i32, 0, 64, state.allocator)
	lives.wants = make([dynamic]Live_Want, 0, 64, state.allocator)
	batch_init(&lives.scratch, state.allocator)
}

live_entry_of :: proc(frame: ^Frame) -> ^Live_Entry {
	if frame.pic < 0 || int(frame.pic) >= len(state.preview.screens) {
		return nil
	}

	entry_id := state.preview.screens[frame.pic].entry
	if entry_id <= 0 do return nil

	return &state.lives.entries[entry_id - 1]
}

live_free :: proc(id: i32) {
	if id <= 0 do return

	lives := &state.lives
	entry := &lives.entries[id - 1]
	lives.bytes -= entry.buffer.capacity + entry.bake.bytes
	dui.buffer_destroy(host.gpu, &entry.buffer)
	bake_free(&entry.bake)
	delete(entry.commands)
	delete(entry.textures)

	screen_in_range := entry.screen >= 0 && int(entry.screen) < len(state.preview.screens)
	if screen_in_range && state.preview.screens[entry.screen].entry == id {
		state.preview.screens[entry.screen].entry = 0
	}

	entry^ = {
		screen = -1,
	}
	append(&lives.free, id)
}

lives_clear :: proc() {
	for &entry, i in state.lives.entries {
		if entry.screen >= 0 || entry.buffer.handle != 0 {
			live_free(i32(i + 1))
		}
	}
}

live_transform :: proc(
	entry: ^Live_Entry,
	frame: ^Frame,
) -> (
	transform: [4]f32,
	scale: f64,
	offset_x, offset_y: f64,
) {
	device_zoom := state.camera.zoom * f64(state.pixel_ratio)
	scale = state.camera.zoom / entry.camera.zoom
	offset_x = ((entry.camera.x - entry.x) - (state.camera.x - frame.x)) * device_zoom
	offset_y = ((entry.camera.y - entry.y) - (state.camera.y - frame.y)) * device_zoom
	if scale == 1 {
		offset_x = math.round(offset_x)
		offset_y = math.round(offset_y)
	}

	transform = {f32(scale), f32(offset_x), f32(offset_y), 0}
	return transform, scale, offset_x, offset_y
}

@(private = "file")
live_valid :: proc(entry: ^Live_Entry) -> bool {
	if entry.base != state.base_gen || entry.pixel_ratio != state.pixel_ratio {
		return false
	}

	for texture in entry.textures {
		if gpu_texture_gen(texture[0]) != texture[1] {
			return false
		}
	}

	return bake_valid(&entry.bake)
}

live_state :: proc(frame: ^Frame, frame_rect: Rect) -> (Live_State, [4]f32) {
	entry := live_entry_of(frame)
	if entry == nil {
		return .Missing, {}
	}

	edited :=
		entry.version != frame.version || entry.gen != frame.gen || entry.edits != frame.edits
	if edited || entry.playback != playback_id(frame) {
		return .Edited, {}
	}

	if !live_valid(entry) {
		return .Invalid, {}
	}

	transform, scale, offset_x, offset_y := live_transform(entry, frame)

	screen_w := state.css_w * state.pixel_ratio
	screen_h := state.css_h * state.pixel_ratio
	visible := rect_intersect(frame_rect, {0, 0, screen_w, screen_h})
	near_edge := false
	if visible.w > 0 && visible.h > 0 {
		scale_f := f32(scale)
		inner := Rect {
			(visible.x - f32(offset_x)) / scale_f,
			(visible.y - f32(offset_y)) / scale_f,
			visible.w / scale_f,
			visible.h / scale_f,
		}

		cover := entry.cover
		outside_cover :=
			inner.x < cover.x - 1 ||
			inner.y < cover.y - 1 ||
			inner.x + inner.w > cover.x + cover.w + 1 ||
			inner.y + inner.h > cover.y + cover.h + 1
		if outside_cover do return .Invalid, transform

		edge_x := screen_w * LIVE_EDGE / scale_f
		edge_y := screen_h * LIVE_EDGE / scale_f
		whole := Rect {
			(frame_rect.x - f32(offset_x)) / scale_f,
			(frame_rect.y - f32(offset_y)) / scale_f,
			frame_rect.w / scale_f,
			frame_rect.h / scale_f,
		}

		near_left := cover.x > whole.x + 1 && inner.x - edge_x < cover.x
		near_top := cover.y > whole.y + 1 && inner.y - edge_y < cover.y
		near_right :=
			cover.x + cover.w < whole.x + whole.w - 1 &&
			inner.x + inner.w + edge_x > cover.x + cover.w
		near_bottom :=
			cover.y + cover.h < whole.y + whole.h - 1 &&
			inner.y + inner.h + edge_y > cover.y + cover.h
		near_edge = near_left || near_top || near_right || near_bottom
	}

	magnified := entry.gap || scale * f64(entry.magnification) > LIVE_MAGNIFY
	if magnified do return .Magnified, transform

	if near_edge do return .Stale, transform

	if entry.content != state.content_gen {
		return .Stale, transform
	}

	if entry.incomplete && entry.loads != state.loads {
		return .Stale, transform
	}

	if image_recovered(entry.missing, entry.loads) {
		return .Stale, transform
	}

	if scale * live_ahead() < 1 / LIVE_ZOOM_DRIFT {
		return .Stale, transform
	}

	if entry.incomplete && entry.retry {
		return .Retry, transform
	}

	off_pixel_x := abs(offset_x - math.round(offset_x)) > 1e-3
	off_pixel_y := abs(offset_y - math.round(offset_y)) > 1e-3
	if scale != 1 || off_pixel_x || off_pixel_y {
		return .Inexact, transform
	}

	return .Exact, transform
}

live_drawable :: proc(live_status: Live_State) -> bool {
	return live_status <= .Magnified
}

live_ahead :: proc() -> f64 {
	if !state.zooming || state.camera_target.zoom <= state.camera.zoom {
		return 1
	}

	return clamp(state.camera_target.zoom / state.camera.zoom, 1, LIVE_AHEAD_MAX)
}

live_ref :: proc(frame: ^Frame, slot: int, frame_rect: Rect, fallback: bool) {
	live_status, transform := live_state(frame, frame_rect)

	entry: i32 = -1
	if live_drawable(live_status) {
		entry = state.preview.screens[frame.pic].entry - 1
		state.lives.entries[entry].used = state.frame_index
	}

	command := i32(len(state.batch.commands))
	if fallback do command -= 1

	new_ref := Live_Ref {
		command   = command,
		fallback  = fallback,
		slot      = i32(slot),
		uid       = frame.uid,
		entry     = entry,
		transform = transform,
	}
	append(&state.cache.refs, new_ref)
}

@(private = "file")
live_emit :: proc(frame: ^Frame, keep: bool) -> i32 {
	lives := &state.lives
	screen := &state.preview.screens[frame.pic]
	entry_id := screen.entry
	if entry_id <= 0 {
		if free_count := len(lives.free); free_count > 0 {
			entry_id = lives.free[free_count - 1]
			pop(&lives.free)
		} else {
			append(&lives.entries, Live_Entry{screen = -1})
			entry_id = i32(len(lives.entries))
		}

		screen.entry = entry_id
		new_entry := &lives.entries[entry_id - 1]
		new_entry.screen = frame.pic
		new_entry.commands = make([dynamic]Draw_Command, 0, 4, state.allocator)
		new_entry.textures = make([dynamic][2]u32, 0, 8, state.allocator)
	}

	dui.sched_unit_begin(sched, unit_live)
	defer dui.sched_unit_end(sched, len(frame.nodes))
	mark := dui.sched_mark(sched)
	defer state.preview.screens[frame.pic].live_ms = dui.sched_own_ms(sched, mark)

	previous := &lives.entries[entry_id - 1]
	had_camera := previous.camera.zoom > 0
	zoom_ahead := live_ahead()
	if !had_camera do zoom_ahead = min(zoom_ahead, LIVE_AHEAD)

	live_camera := state.camera
	live_camera.zoom = min(live_camera.zoom * zoom_ahead, MAX_ZOOM)
	if keep && state.zooming do live_camera = previous.camera

	zoom_ratio := f32(live_camera.zoom / state.camera.zoom)
	device_zoom := live_camera.zoom * f64(state.pixel_ratio)
	frame_transform := frame_xform(frame, live_camera)
	frame_rect := xform_rect(frame_transform, frame.nodes[0].bounds)
	view_w := state.css_w * state.pixel_ratio * zoom_ratio
	view_h := state.css_h * state.pixel_ratio * zoom_ratio
	view_x := f32((state.camera.x - live_camera.x) * device_zoom)
	view_y := f32((state.camera.y - live_camera.y) * device_zoom)
	view := Rect {
		view_x - view_w * LIVE_MARGIN,
		view_y - view_h * LIVE_MARGIN,
		view_w * (1 + 2 * LIVE_MARGIN),
		view_h * (1 + 2 * LIVE_MARGIN),
	}
	padded_frame_rect := Rect {
		frame_rect.x - 2,
		frame_rect.y - 2,
		frame_rect.w + 4,
		frame_rect.h + 4,
	}
	cover := rect_intersect(padded_frame_rect, view)

	bake := &previous.bake
	lives.bytes -= bake.bytes
	bake_update(frame, bake)
	bake.bytes -= shadow_bake_bytes(&bake.shadows)
	shadow_bake_update(frame, &bake.shadows, frame_transform, cover)
	bake.bytes += shadow_bake_bytes(&bake.shadows)
	lives.bytes += bake.bytes

	saved_batch := state.batch
	state.batch = lives.scratch
	batch_begin(&state.batch)

	more_frames := state.more_frames
	unready := state.unready
	missing_drawn := state.missing_drawn
	partial := state.partial
	state.more_frames = false
	state.partial = false
	state.cell_magnification = 0
	state.cell_gap = false
	state.reads_around = false

	state.recording = true
	state.baked = bake
	draw_frame(frame, frame_transform, cover)
	state.baked = nil
	state.recording = false
	batch_close(&state.batch)

	shadows := &bake.shadows
	retry := state.more_frames || state.partial || bake.retry || shadows.retry
	waits := state.unready != unready || frame.text_pending
	waits ||= bake.incomplete || shadows.incomplete
	incomplete := retry || waits
	state.more_frames = more_frames || state.more_frames
	state.partial = partial
	lives.scratch = state.batch
	state.batch = saved_batch

	entry := &lives.entries[entry_id - 1]
	recorded := &lives.scratch
	old_capacity := entry.buffer.capacity
	dui.buffer_write(host.gpu, &entry.buffer, recorded.instances[:])
	lives.bytes += entry.buffer.capacity - old_capacity

	clear(&entry.commands)
	append(&entry.commands, ..recorded.commands[:])

	clear(&entry.textures)
	for &command in recorded.commands {
		for texture in command.textures[:command.used] {
			seen := false
			for known in entry.textures {
				if known[0] == texture {
					seen = true
				}
			}

			if !seen {
				append(&entry.textures, [2]u32{texture, gpu_texture_gen(texture)})
			}
		}
	}

	entry.version = frame.version
	entry.gen = frame.gen
	entry.edits = frame.edits
	entry.playback = playback_id(frame)
	entry.x = frame.x
	entry.y = frame.y
	entry.camera = live_camera
	entry.pixel_ratio = state.pixel_ratio
	entry.cover = cover
	entry.content = state.content_gen
	entry.base = state.base_gen
	entry.loads = state.loads
	entry.incomplete = incomplete
	entry.retry = retry
	entry.missing = state.missing_drawn != missing_drawn || bake.missing
	entry.count = len(recorded.instances)
	entry.magnification = max(state.cell_magnification, 1)
	entry.gap = state.cell_gap
	entry.reads_around = state.reads_around
	screen.seen = true
	entry.used = state.frame_index

	return entry_id - 1
}

lives_update :: proc() {
	prof.zone("lives")
	cache := &state.cache
	lives := &state.lives
	if len(cache.refs) == 0 do return

	clear(&lives.wants)
	screen_w := state.css_w * state.pixel_ratio
	screen_h := state.css_h * state.pixel_ratio
	center_x := screen_w / 2
	center_y := screen_h / 2
	settled := !state.moving && !state.zooming
	waiting := false

	for &ref, ref_idx in cache.refs {
		ref.entry = -1
		if int(ref.slot) >= len(state.frames) {
			continue
		}

		frame := &state.frames[ref.slot]
		if frame.uid != ref.uid || frame.stub || len(frame.nodes) == 0 {
			continue
		}

		frame_rect := xform_rect(frame_xform(frame), frame.nodes[0].bounds)
		live_status, transform := live_state(frame, frame_rect)
		if live_drawable(live_status) {
			ref.entry = state.preview.screens[frame.pic].entry - 1
			ref.transform = transform
			lives.entries[ref.entry].used = state.frame_index
			state.preview.screens[frame.pic].seen = true
		}

		class: u8
		switch live_status {
		case .Exact:
			continue
		case .Inexact:
			waiting = true
			if !settled do continue

			class = 4
		case .Retry:
			waiting = true
			if state.zooming do continue

			class = 3
		case .Stale:
			waiting = true
			class = 3
		case .Magnified:
			waiting = true
			class = 2
			if transform[0] > LIVE_MAGNIFY do class = 1
		case .Invalid, .Missing:
			waiting = true
			class = 0
			if ref.fallback do class = 1
		case .Edited:
			waiting = true
			class = 0
		}

		distance_x := frame_rect.x + frame_rect.w / 2 - center_x
		distance_y := frame_rect.y + frame_rect.h / 2 - center_y
		draw_cost := dui.sched_estimate(sched, unit_live, len(frame.nodes))
		estimate := max(draw_cost, screen_cost(frame, true), screen_cost(frame, false))
		want := Live_Want {
			i32(ref_idx),
			class,
			distance_x * distance_x + distance_y * distance_y,
			estimate,
		}
		append(&lives.wants, want)
	}

	by_class_then_distance :: proc(a, b: Live_Want) -> bool {
		if a.class != b.class {
			return a.class < b.class
		}

		return a.distance < b.distance
	}
	slice.sort_by(lives.wants[:], by_class_then_distance)

	reserved_ms: f64
	for want in lives.wants {
		if want.class == 1 do reserved_ms += want.estimate
	}

	out_of_time := false
	for want in lives.wants {
		if want.class == 1 do reserved_ms -= want.estimate

		ref := &cache.refs[want.ref]
		frame := &state.frames[ref.slot]
		previous := live_entry_of(frame)
		bytes := len(frame.nodes) * 4 * size_of(Instance)
		if previous != nil {
			bytes = previous.count * size_of(Instance)
		}

		staging_ms: f64 = 0
		gpu := host.gpu
		if dui.buffer_write_staged(gpu, bytes) {
			staged_bytes := len(gpu.staging)
			staging_ms =
				dui.sched_stage_ms(sched, staged_bytes + bytes) -
				dui.sched_stage_ms(sched, staged_bytes)
		}

		estimate := want.estimate + staging_ms
		if want.class > 0 && !dui.sched_room_ms(sched, unit_live, estimate) {
			out_of_time = true
			break
		}

		sched.reserve = clamp(reserved_ms, 0, dui.sched_budget(sched) * LIVE_RESERVE)
		ref.entry = live_emit(frame, want.class == 2)
		sched.reserve = 0

		entry := &lives.entries[ref.entry]
		ref.transform, _, _, _ = live_transform(entry, frame)
	}

	if out_of_time || waiting do state.more_frames = true

	lives.waiting = out_of_time || waiting
	lives_touch()
	lives_trim()
	bakes_trim()
}

@(private = "file")
lives_touch :: proc() {
	textures := make([dynamic]u32, 0, 32, context.temp_allocator)
	for ref in state.cache.refs {
		if ref.entry < 0 do continue

		entry := &state.lives.entries[ref.entry]
		for texture in entry.textures {
			append(&textures, texture[0])
		}
	}

	if len(textures) > 0 do touch_textures(textures[:])
}

@(private = "file")
lives_trim :: proc() {
	lives := &state.lives
	for {
		left_bytes := 0
		oldest := -1
		oldest_left := -1
		for &entry, i in lives.entries {
			if entry.screen < 0 || entry.used >= state.frame_index {
				continue
			}

			if oldest < 0 || entry.used < lives.entries[oldest].used {
				oldest = i
			}

			if state.preview.screens[entry.screen].live {
				continue
			}

			left_bytes += entry.buffer.capacity + entry.bake.bytes
			if oldest_left < 0 || entry.used < lives.entries[oldest_left].used {
				oldest_left = i
			}
		}

		if lives.bytes > LIVE_BUDGET && oldest >= 0 {
			live_free(i32(oldest + 1))
		} else if left_bytes > LIVE_LEFT_BUDGET && oldest_left >= 0 {
			live_free(i32(oldest_left + 1))
		} else {
			return
		}
	}
}

live_memory :: proc() -> (bytes, entries: int) {
	entry_count := 0
	for &entry in state.lives.entries {
		if entry.screen >= 0 do entry_count += 1
	}

	return state.lives.bytes, entry_count
}

live_mag_stats :: proc() -> (max_scale, max_magnification: f32, drawn, over: int) {
	screen_rect := Rect{0, 0, state.css_w * state.pixel_ratio, state.css_h * state.pixel_ratio}
	for ref in state.cache.refs {
		if ref.entry < 0 || int(ref.slot) >= len(state.frames) {
			continue
		}

		frame := &state.frames[ref.slot]
		if frame.uid != ref.uid || len(frame.nodes) == 0 {
			continue
		}

		frame_rect := xform_rect(frame_xform(frame), frame.nodes[0].bounds)
		if !rect_overlaps(frame_rect, screen_rect) do continue

		entry := &state.lives.entries[ref.entry]
		scale := ref.transform[0]
		magnification := scale * entry.magnification
		max_scale = max(max_scale, scale)
		max_magnification = max(max_magnification, magnification)
		drawn += 1
		if entry.gap || magnification > LIVE_MAGNIFY {
			over += 1
		}
	}

	return max_scale, max_magnification, drawn, over
}

// Draws a live screen's instances in the open scene pass.
live_draw :: proc(entry: ^Live_Entry, transform: [4]f32) {
	dui.draw_buffer(host.gpu, &entry.buffer, host_camera(transform), entry.commands[:])
	state.stats.instances += u32(entry.count)
	state.stats.draw_calls += u32(len(entry.commands))
}
