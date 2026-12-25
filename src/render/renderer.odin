package renderer

import "app:prof"
import "base:runtime"
import "core:hash"
import "core:hash/xxhash"
import "core:math"
import "core:mem"
import "core:slice"
import "libs:dui"
import ft "libs:dui/libs/freetype"

State :: struct {
	allocator:                 runtime.Allocator, // what the caches allocate from
	freetype:                  ft.FT_Library,
	css_w, css_h, pixel_ratio: f32,
	// edge_density is how many edges boxes snap to in a CSS px; 0 for the screen's pixel_ratio.
	edge_density:              f32,
	camera:                    Camera,
	background:                Color,
	frames:                    [dynamic]Frame,
	node_ids:                  Id_Index,
	styles:                    [dynamic]Font_Style,
	style_ids:                 map[string]int,
	fonts:                     [dynamic]Font,
	files:                     [dynamic]Font_File,
	ui_font:                   int,
	images:                    dui.Image_Cache,
	decoder:                   dui.Decoder,
	image_used:                [dynamic]bool, // sweep mark, by image id
	image_missing:             [dynamic]bool, // whether its last load failed, by image id
	svgs:                      [dynamic]Svg,
	svg_ids:                   map[string]int,
	svg_free:                  [dynamic]int,
	shaper:                    Shaper,
	text:                      Text_Scratch,
	batch:                     Batch,
	atlas:                     Atlas,
	glyph_store:               Glyph_Store,
	color_atlas:               Color_Atlas,
	svg_cache:                 Svg_Cache,
	ramps:                     Ramps,
	preview:                   Previews,
	next_uid:                  u64,
	loads:                     u64,
	recovered_at:              u64, // loads when a missing image last came after all
	unready:                   int,
	missing_drawn:             int, // boxes drawn grey for an image that's missing
	hover:                     [dynamic]u8, // '\n' separated ids, owned copies
	selection:                 [dynamic]u8,
	selected:                  map[string]struct{},
	around:                    [dynamic]u8, // '\n' separated ids outlined like a hover: what holds the selection
	presence:                  [dynamic]u8, // '\n' separated "id" or "id\tcolor" lines
	saving:                    [dynamic]u8, // '\n' separated ids with a change the server hasn't answered
	options:                   Options,
	solo:                      [dynamic]u8, // draw only the frame holding this node id
	editor:                    Editor,
	text_edit:                 Text_Edit,
	broken_runs:               [dynamic]Broken_Run,
	clip_stack:                [dynamic]Clip_Frame,
	// Text drawn in one color instead of its own: shadows and background-clip: text masks.
	ink:                       Maybe(Color),
	ink_span:                  u16, // 1 + the only span of the text it draws, 0 for all of them
	ink_box:                   u16, // 1 + the inline box of the text it draws, 0 for all of it
	// The first layer depth free for effect passes while drawing a node.
	free_depth:                i32,
	alone:                     Frame, // the picture being drawn (picture.odin)

	// Holds JSON parse temporaries; reset after every load so a scene update never leaks.
	parse_arena:               mem.Dynamic_Arena,
	dirty:                     bool,
	sweep:                     bool, // the scene changed: release images and svgs nothing references
	frame_index:               u64,
	label_spans:               [dynamic]Span4,
	frame_bounds:              [dynamic]Span4, // with label_spans, what each frame covers
	swept_at:                  f64,
	sweep_index:               int,
	frame_start:               f64,
	glyph_budget_hit:          bool,
	ui_text:                   bool, // UI text is drawing: its glyphs skip the frame budget, so no word shows half drawn
	more_frames:               bool, // something was drawn below final quality: ask for another frame
	zooming:                   bool,
	zoom_seen:                 f64,
	camera_target:             Camera,
	page_screens:              int,
	error_len:                 int,
	stats:                     Stats,
	scene_gen:                 u64,
	layout_gen:                u64,
	resource_gen:              u64,
	content_gen:               u64,
	texture_stamps:            [dynamic]u64,
	base_gen:                  u64,
	lives:                     Lives,
	partial:                   bool,
	scene_live:                bool,
	moving:                    bool,
	camera_seen:               Camera,
	previous_camera:           Camera,
	snap:                      Camera_Snap,
	flushes:                   u64,
	cache:                     Scene_Cache,
	layer:                     Scene_Layer,
	cell_magnification:        f32,
	cell_gap:                  bool,
	recording:                 bool,
	picturing:                 bool,
	bakes:                     Bakes,
	// The bake being recorded, and the one whose blurs the live recording draws.
	baking, baked:             ^Bake,
	// Set where a blur reads the pixels around it (Live_Entry.reads_around).
	reads_around:              bool,
}

Scene_Cache :: struct {
	batch:                     Batch,
	textures:                  [dynamic]u32,
	solo:                      [dynamic]u8,
	camera:                    Camera,
	css_w, css_h, pixel_ratio: f32,
	options:                   Options,
	view:                      Rect,
	scene_gen:                 u64,
	resource_gen:              u64,
	reuse_transform:           [4]f32,
	valid:                     bool,
	final:                     bool,
	partial:                   bool,
	uploaded:                  bool,
	pending:                   bool,
	refs:                      [dynamic]Live_Ref,
	builds:                    u64,
	reads_around:              bool,
}

SCENE_MARGIN :: 0.25

Option :: enum u32 {
	Hide_Labels     = 0,
	Hide_Highlights = 1,
	Readonly        = 2, // no resize handles
}
Options :: bit_set[Option;u32]

state: State

Node_Ref :: struct {
	frame: u32,
	node:  u32,
}

renderer_init :: proc(css_w, css_h, pixel_ratio: f32) -> bool {
	threads_init()

	state.css_w = css_w
	state.css_h = css_h
	state.pixel_ratio = pixel_ratio
	state.camera = {0, 0, 1}
	state.background = {243, 244, 246, 255}

	allocator := context.allocator
	state.allocator = allocator
	if ft.FT_Init_FreeType(&state.freetype) != 0 {
		return false
	}

	state.frames = make([dynamic]Frame, 0, 64, allocator)
	state.node_ids = ids_make(allocator)
	state.styles = make([dynamic]Font_Style, 0, 32, allocator)
	state.style_ids = make(map[string]int, 32, allocator)
	state.fonts = make([dynamic]Font, 0, 64, allocator)
	state.files = make([dynamic]Font_File, 0, 64, allocator)
	images_init(allocator)
	state.svgs = make([dynamic]Svg, 0, 64, allocator)
	state.svg_ids = make(map[string]int, 64, allocator)
	state.svg_free = make([dynamic]int, 0, 16, allocator)
	state.hover = make([dynamic]u8, 0, 256, allocator)
	state.selection = make([dynamic]u8, 0, 1024, allocator)
	state.selected = make(map[string]struct{}, 64, allocator)
	state.around = make([dynamic]u8, 0, 256, allocator)
	state.presence = make([dynamic]u8, 0, 256, allocator)
	state.saving = make([dynamic]u8, 0, 256, allocator)
	state.solo = make([dynamic]u8, 0, 64, allocator)
	state.clip_stack = make([dynamic]Clip_Frame, 0, 256, allocator)
	state.texture_stamps = make([dynamic]u64, 0, 256, allocator)
	state.layout_gen = max(u64)

	editor_init()
	mem.dynamic_arena_init(&state.parse_arena, allocator, allocator, block_size = 1 << 20)

	batch_init(&state.batch, allocator)
	batch_init(&state.cache.batch, allocator)
	state.cache.textures = make([dynamic]u32, 0, 64, allocator)
	state.cache.solo = make([dynamic]u8, 0, 64, allocator)
	state.cache.refs = make([dynamic]Live_Ref, 0, 64, allocator)
	atlas_init(&state.atlas, allocator)
	glyph_store_init(&state.glyph_store, allocator)
	color_atlas_init(&state.color_atlas, allocator)
	svg_cache_init(&state.svg_cache)
	previews_init(&state.preview)
	lives_init()
	bakes_init()
	state.sweep_index = -1
	ramps_init(&state.ramps, ramps_full, allocator)
	units_init()

	shaping_begin()
	shaper_init(&state.shaper, state.allocator)
	shaping_end()
	text_scratch_init(&state.text, state.allocator)

	state.ui_font = font_intern("Funnel Display", 500, false)
	scene_changed()

	return true
}

scene_changed :: proc "contextless" () {
	main_only()

	state.dirty = true
	state.scene_gen += 1
	state.content_gen += 1
}

scene_moved :: proc "contextless" () {
	main_only()

	state.dirty = true
	state.scene_gen += 1
}

ramps_full :: proc() {
	frame_flush()
	ramps_restart()
}

ramps_restart :: proc() {
	main_only()

	ramps_reset(&state.ramps)
	state.base_gen += 1
	resources_changed()
}

resources_changed :: proc "contextless" () {
	main_only()

	state.resource_gen += 1
}

// Alone (tests, tools): a frame into the offscreen target, with the scene when asked.
render_begin :: proc(scene: bool) {
	frame_begin()
	device_w := i32(state.css_w * state.pixel_ratio + 0.5)
	device_h := i32(state.css_h * state.pixel_ratio + 0.5)
	gpu_begin_frame(device_w, device_h, state.background)
	if scene do scene_push()
}

// Once a frame before anything draws: budgets, caches and layout.
frame_begin :: proc() {
	main_only()

	prof.zone("frame begin")
	state.frame_start = host_now()
	state.frame_index += 1
	state.images.frame = state.frame_index
	state.glyph_budget_hit = false
	state.more_frames = false

	target_zoom := state.camera_target.zoom
	state.zooming =
		state.camera.zoom != state.zoom_seen ||
		(target_zoom > 0 && target_zoom != state.camera.zoom)
	state.zoom_seen = state.camera.zoom

	state.stats.instances = 0
	state.stats.draw_calls = 0
	state.stats.glyphs_rastered = 0
	state.stats.svgs_rastered = 0
	state.stats.glyphs_drawn = 0
	state.stats.glyphs_vector = 0
	state.stats.nodes_visited = 0
	state.stats.raster_px = 0
	state.stats.raster_us = 0
	state.stats.flush_us = 0
	state.stats.wait_us = 0
	state.stats.layer_moves = 0
	state.stats.max_glyph_px = 0

	since_sweep := state.frame_start - state.swept_at
	sweep_due := since_sweep > SWEEP_INTERVAL_MS || state.frame_start < state.swept_at
	if state.sweep && state.sweep_index < 0 && sweep_due {
		state.swept_at = state.frame_start
		sweep_start()
	}

	if state.sweep_index >= 0 do sweep_step()

	{
		prof.zone("shape cache trim")
		shape_cache_trim()
	}
	{
		prof.zone("layout")
		layout_dirty_frames()
	}

	state.moving = state.camera != state.camera_seen || state.zooming
	state.camera_seen = state.camera

	batch_begin(&state.batch)
	svg_cache_begin_frame()
	atlas_begin_frame(&state.atlas)
	glyph_store_begin_frame(&state.glyph_store)
	color_atlas_begin_frame(&state.color_atlas)
	previews_begin_frame(&state.preview)
	state.cache.pending = false
}

// The scene with its labels and highlights, drawn at the next flush.
scene_push :: proc() {
	main_only()

	if !scene_reuse() do scene_build()

	state.cache.pending = true
	lives_update()
	device_w := f32(i32(state.css_w * state.pixel_ratio + 0.5))
	device_h := f32(i32(state.css_h * state.pixel_ratio + 0.5))
	draw_labels({0, 0, device_w, device_h})

	if .Hide_Highlights not_in state.options do draw_highlights()

	state.previous_camera = state.camera
}

// In the app, from a dui region's prepare or draw_host: what follows draws on dui's frame into
// target, whose top left is at origin (device px) in the window.
draw_begin :: proc(target: dui.Texture, origin: [2]f32, clear: Maybe(Color) = nil) {
	gpu_target_begin(target, origin, clear)
	batch_begin(&state.batch)
}

draw_end :: proc() {
	frame_flush()
	gpu_target_end()
}

// Ends a draw without drawing what was batched, leaving the texture as it was.
draw_skip :: proc() {
	batch_begin(&state.batch)
	state.cache.pending = false
	host.clear = nil
	gpu_target_end()
}

// What the scene and the batch would draw: an equal mark draws the same pixels. Not settled when
// something is still coming (rasters to upload, pictures to render, a better frame wanted).
draw_mark :: proc() -> (mark: u64, settled: bool) {
	settled =
		len(host.gpu.uploads) == 0 &&
		len(state.preview.batch.instances) == 0 &&
		len(state.bakes.draws) == 0 &&
		!state.more_frames
	batch := &state.batch
	mark = xxhash.XXH3_64(slice.to_bytes(batch.instances[:]))
	mark = xxhash.XXH3_64(slice.to_bytes(batch.commands[:]), mark)
	mark = hash.fnv64a(mem.ptr_to_bytes(&batch.current), mark)

	cache := &state.cache
	mark = hash.fnv64a(slice.to_bytes(cache.refs[:]), mark)
	for ref in cache.refs {
		if ref.entry < 0 do continue

		entry := &state.lives.entries[ref.entry]
		words := [5]u64 {
			u64(entry.gen),
			entry.version,
			u64(entry.edits),
			u64(entry.count),
			u64(entry.buffer.handle),
		}
		mark = hash.fnv64a(mem.ptr_to_bytes(&words), mark)
	}
	words := [7]u64 {
		cache.builds,
		u64(transmute(u32)cache.reuse_transform[0]),
		u64(transmute(u32)cache.reuse_transform[1]),
		u64(transmute(u32)cache.reuse_transform[2]),
		state.resource_gen,
		state.base_gen,
		u64(state.cache.pending),
	}
	mark = hash.fnv64a(mem.ptr_to_bytes(&words), mark)

	return playback_mark(mark), settled
}

scene_margin :: proc() -> f32 {
	if !state.moving || state.zooming || state.cache.partial {
		return 0
	}

	device_scale := state.camera.zoom * f64(state.pixel_ratio)
	moved_x := abs(state.camera.x - state.previous_camera.x) * device_scale
	moved_y := abs(state.camera.y - state.previous_camera.y) * device_scale
	too_far_x := moved_x * 4 > f64(state.css_w * state.pixel_ratio * SCENE_MARGIN)
	too_far_y := moved_y * 4 > f64(state.css_h * state.pixel_ratio * SCENE_MARGIN)
	if too_far_x || too_far_y do return 0

	return SCENE_MARGIN
}

scene_build :: proc() {
	prof.zone("scene build")
	cache := &state.cache
	device_w := state.css_w * state.pixel_ratio
	device_h := state.css_h * state.pixel_ratio
	margin := scene_margin()
	view := Rect {
		-device_w * margin,
		-device_h * margin,
		device_w * (1 + 2 * margin),
		device_h * (1 + 2 * margin),
	}

	had_more_frames := state.more_frames
	state.more_frames = false
	state.partial = false
	state.scene_live = false
	flushes_before := state.flushes

	state.batch, cache.batch = cache.batch, state.batch
	batch_begin(&state.batch)
	clear(&cache.refs)
	if probe.on {
		clear(&probe.notes)
		probe.builds += 1
	}

	state.reads_around = false
	previews_build_begin()
	draw_scene(view)
	previews_build_end()
	cache.reads_around = state.reads_around
	batch_close(&state.batch)
	state.batch, cache.batch = cache.batch, state.batch

	cache.camera = state.camera
	cache.css_w = state.css_w
	cache.css_h = state.css_h
	cache.pixel_ratio = state.pixel_ratio
	cache.options = state.options
	clear(&cache.solo)
	append(&cache.solo, ..state.solo[:])
	cache.view = view
	cache.scene_gen = state.scene_gen
	cache.resource_gen = state.resource_gen
	cache.reuse_transform = {1, 0, 0, 0}
	cache.partial = state.partial
	cache.final = !state.more_frames
	cache.valid = state.flushes == flushes_before && !state.scene_live && !state.partial
	cache.uploaded = false
	cache.builds += 1

	clear(&cache.textures)
	for &command in cache.batch.commands {
		for texture in command.textures[:command.used] {
			if !slice.contains(cache.textures[:], texture) {
				append(&cache.textures, texture)
			}
		}
	}

	state.more_frames ||= had_more_frames
}

scene_reuse :: proc() -> bool {
	cache := &state.cache
	if !cache.valid ||
	   cache.scene_gen != state.scene_gen ||
	   cache.resource_gen != state.resource_gen {
		return false
	}

	same_size :=
		cache.css_w == state.css_w &&
		cache.css_h == state.css_h &&
		cache.pixel_ratio == state.pixel_ratio
	if !same_size || cache.options != state.options {
		return false
	}

	if string(cache.solo[:]) != string(state.solo[:]) {
		return false
	}

	if !cache.final do return false

	reuse_transform := [4]f32{1, 0, 0, 0}
	if state.camera != cache.camera {
		if !state.moving do return false

		if state.camera.zoom != cache.camera.zoom {
			return false
		}

		pixel_ratio := f64(state.pixel_ratio)
		offset_x := (cache.camera.x - state.camera.x) * state.camera.zoom * pixel_ratio
		offset_y := (cache.camera.y - state.camera.y) * state.camera.zoom * pixel_ratio
		offset_x = math.round(offset_x)
		offset_y = math.round(offset_y)

		device_w := f64(state.css_w * state.pixel_ratio)
		device_h := f64(state.css_h * state.pixel_ratio)
		view := cache.view
		uncovered_left := -offset_x < f64(view.x)
		uncovered_top := -offset_y < f64(view.y)
		uncovered_right := device_w - offset_x > f64(view.x + view.w)
		uncovered_bottom := device_h - offset_y > f64(view.y + view.h)
		if uncovered_left || uncovered_top || uncovered_right || uncovered_bottom {
			return false
		}

		reuse_transform = {1, f32(offset_x), f32(offset_y), 0}
	}

	cache.reuse_transform = reuse_transform
	if reuse_transform != {1, 0, 0, 0} {
		state.more_frames = true
	}

	scene_touch()

	return true
}

scene_touch :: proc() {
	touch_textures(state.cache.textures[:])

	live_textures := make([dynamic]u32, 0, 32, context.temp_allocator)
	for ref in state.cache.refs {
		if ref.entry < 0 || int(ref.entry) >= len(state.lives.entries) {
			continue
		}

		live_entry := &state.lives.entries[ref.entry]
		for texture in live_entry.textures {
			append(&live_textures, texture[0])
		}
	}

	if len(live_textures) > 0 do touch_textures(live_textures[:])
}

touch_textures :: proc(textures: []u32) {
	if len(textures) == 0 || state.frame_index == 0 do return

	stamps := &state.texture_stamps
	highest := 0
	for texture in textures {
		if int(texture) > highest do highest = int(texture)
	}
	if highest >= len(stamps^) do resize(stamps, highest + 1)

	any_new := false
	for texture in textures {
		if stamps[texture] == state.frame_index do continue
		stamps[texture] = state.frame_index
		any_new = true
	}
	if !any_new do return

	touched :: proc(texture: u32) -> bool {
		if int(texture) >= len(state.texture_stamps) do return false
		return state.texture_stamps[texture] == state.frame_index
	}

	touch_pages :: proc(shelf: ^Shelf_Pages) {
		for &page in shelf.pages {
			if touched(page.texture) do page.last_frame = state.frame_index
		}
	}

	touch_pages(&state.atlas.shelf)
	touch_pages(&state.color_atlas.shelf)
	touch_pages(&state.svg_cache.shelf)

	for &image in state.images.list {
		if image.texture != 0 && touched(image.texture) {
			image.last_frame = state.frame_index
		}
	}

	for _, &entry in state.svg_cache.entries {
		if entry.page < 0 && touched(entry.texture) {
			entry.last_frame = state.frame_index
		}
	}
}

scene_draw :: proc() {
	prof.zone("scene draw")
	cache := &state.cache
	batch := &cache.batch
	if len(batch.instances) == 0 && len(cache.refs) == 0 || host.target == 0 {
		return
	}

	if !cache.uploaded {
		dui.buffer_write(host.gpu, &host.scene, batch.instances[:])
		cache.uploaded = true
	}

	state.stats.instances += u32(len(batch.instances))
	state.stats.draw_calls += u32(len(batch.commands))
	if layer_draw() do return

	camera := host_camera(cache.reuse_transform)
	clear_color := host_clear_take()
	own := host_own()
	if !dui.pass_begin(host.gpu, host.target, camera, clear_color, own, buffer = &host.scene) {
		return
	}

	scene_commands()
	dui.pass_end(host.gpu)
}

// In a pass on the scene's buffer: its commands with the live screens in between.
scene_commands :: proc() {
	cache := &state.cache
	ref_index := 0
	for &command, command_index in cache.batch.commands {
		skip := false
		for ref_index < len(cache.refs) && int(cache.refs[ref_index].command) <= command_index {
			ref := &cache.refs[ref_index]
			if ref.entry >= 0 {
				live_entry := &state.lives.entries[ref.entry]
				live_draw(live_entry, ref.transform)
				if ref.fallback && int(ref.command) == command_index {
					skip = true
				}
			}

			ref_index += 1
		}

		if skip do continue

		dui.draw_commands(host.gpu, {command})
	}

	for ; ref_index < len(cache.refs); ref_index += 1 {
		ref := &cache.refs[ref_index]
		if ref.entry < 0 do continue

		live_draw(&state.lives.entries[ref.entry], ref.transform)
	}
}

render_end :: proc() -> bool {
	frame_flush()
	gpu_end_frame()
	return frame_end()
}

// After the frame's command buffer was submitted. Returns whether something was drawn below
// final quality and wants another frame.
frame_end :: proc() -> bool {
	prof.zone("frame end")
	{
		prof.zone("images")
		dui.image_cache_end_frame(&state.images)
	}
	tints_download()

	state.dirty = false
	state.stats.frame_index = u32(state.frame_index)
	state.stats.budget_hit = u32(state.glyph_budget_hit)
	state.stats.frame_ms = f32(host_now() - state.frame_start)
	state.stats.atlas_pages = u32(len(state.atlas.pages))
	state.stats.svg_pages = u32(len(state.svg_cache.pages))
	state.stats.image_bytes = u32(state.images.bytes)
	state.stats.images_evicted = u32(state.images.evicted)
	state.stats.cache_bytes = u32(cache_bytes())

	// Image and font loads re-request frames from the host, so only pending rasters keep us going.
	return state.more_frames
}

// A scene change is a chance for resources that failed before (a network blip) to load. Images are
// asked for here, as the screens showing them are only drawn again once they have come.
retry_failed_resources :: proc() {
	for &image, id in state.images.list {
		if image.state != .Failed do continue

		image.state = .Idle
		drawn_px := max(image.need, image.need_last)
		dui.image_cache_draw(&state.images, id, drawn_px)
	}

	fonts_retry_failed()
}

// Uploads the rasters of the frame and draws everything batched so far, in order; later
// instances go into a fresh batch drawn on top.
frame_flush :: proc() {
	prof.zone("flush")
	flush_start := host_now()
	dui.sched_unit_begin(sched, dui.UNIT_UPLOAD)
	atlas_upload(&state.atlas)
	svg_uploads_flush()
	glyph_store_upload(&state.glyph_store)
	color_atlas_render(&state.color_atlas)
	dui.sched_unit_end(sched)

	preview_count := len(state.preview.batch.instances)
	// Rasters and pictures can change textures the scene's last pixels read.
	if len(host.gpu.uploads) > 0 || preview_count > 0 do state.layer.stale = true
	if preview_count > 0 {
		dui.sched_unit_begin(sched, unit_pics)
		previews_flush()
		dui.sched_unit_end(sched, preview_count >> 6)
	} else {
		previews_flush()
	}
	bakes_flush()

	state.stats.flush_us += u32((host_now() - flush_start) * 1000)
	state.flushes += 1

	if state.cache.pending {
		state.cache.pending = false
		scene_draw()
	}

	batch_flush(&state.batch)
	state.stats.instances += u32(len(state.batch.instances))
	state.stats.draw_calls += u32(len(state.batch.commands))

	batch_begin(&state.batch)
}

// Font and image loads still in flight. Together with frame() returning 0 this means the
// last frame shows everything that is visible at its final quality.
pending_loads :: proc() -> int {
	pending := 0

	for &style in state.styles {
		if style.state == .Loading || style.retrying {
			pending += 1
		}
	}

	for &file in state.files {
		if file.state == .Loading || file.retrying {
			pending += 1
		}
	}

	for &image in state.images.list {
		if image.state == .Loading || image.upgrading {
			pending += 1
		}
	}

	return pending
}

// Mark and sweep over every node: images and svgs no frame references any more give back
// their textures and registry slots, so replacing scenes over and over stays bounded.
SWEEP_FRAME_MS :: 1.0
SWEEP_INTERVAL_MS :: 500
SWEEP_NODES :: 256

sweep_start :: proc() {
	state.sweep = false
	state.sweep_index = 0

	slice.fill(state.image_used[:], false)

	for &svg in state.svgs {
		svg.used = false
	}
}

sweep_restart :: proc() {
	if state.sweep_index < 0 do return

	state.sweep_index = -1
	state.sweep = true
}

sweep_mark :: proc(frame: ^Frame) {
	if state.sweep_index < 0 do return

	for &node in frame.nodes {
		if node.image >= 0 {
			state.image_used[node.image] = true
		}

		if node.svg >= 0 {
			state.svgs[node.svg].used = true
		}
	}

	for &layer in frame.fills {
		if layer.image >= 0 {
			state.image_used[layer.image] = true
		}
	}
}

@(private = "file")
sweep_step :: proc() {
	for state.sweep_index < len(state.frames) {
		// Most screens are stubs of one node: asking for each would cost more than marking it.
		end := state.sweep_index
		node_count := 0
		for end < len(state.frames) && node_count < SWEEP_NODES {
			node_count += len(state.frames[end].nodes)
			end += 1
		}

		// Without a scheduler, as in tests and the CLI, nothing starts the count over each frame.
		sweep_spent := sched.on && sched.spent_by[unit_sweep] > SWEEP_FRAME_MS
		if sweep_spent || !dui.sched_room(sched, unit_sweep, node_count) {
			state.more_frames = true
			return
		}

		dui.sched_unit_begin(sched, unit_sweep)
		for &frame in state.frames[state.sweep_index:end] {
			sweep_mark(&frame)
		}
		dui.sched_unit_end(sched, node_count)
		state.sweep_index = end
	}

	sweep_mark(&state.alone)
	state.sweep_index = -1

	for &image, i in state.images.list {
		// Pictures of screens that are stubs now may still wait for a missing one.
		wanted := state.image_used[i] || state.image_missing[i]
		if !wanted && image.src != "" {
			image_release(i)
		}
	}

	for &svg, svg_index in state.svgs {
		if !svg.used && !svg.pinned && svg.key != "" {
			svg_release(svg_index)
		}
	}
}
