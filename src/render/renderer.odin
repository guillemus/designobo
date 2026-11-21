package renderer

import "../prof"
import "base:runtime"
import "core:math"
import "core:mem"
import "core:slice"

State :: struct {
	alloc:             runtime.Allocator, // what the caches allocate from
	ft:                FT_Library,
	css_w, css_h, dpr: f32,
	cam:               Camera,
	background:        Color,
	frames:            [dynamic]Frame,
	node_ids:          Id_Index,
	styles:            [dynamic]Font_Style,
	style_ids:         map[string]int,
	fonts:             [dynamic]Font,
	files:             [dynamic]Font_File,
	ui_font:           int,
	images:            [dynamic]Image,
	image_ids:         map[string]int,
	image_free:        [dynamic]int,
	image_ticket:      u32,
	image_bytes:       int,
	image_budget:      int,
	svgs:              [dynamic]Svg,
	svg_ids:           map[string]int,
	svg_free:          [dynamic]int,
	shaper:            Shaper,
	text:              Text_Scratch,
	batch:             Batch,
	atlas:             Atlas,
	glyph_store:       Glyph_Store,
	color_atlas:       Color_Atlas,
	svg_cache:         Svg_Cache,
	ramps:             Ramps,
	preview:           Previews,
	next_uid:          u64,
	loads:             u64,
	unready:           int,
	hover:             [dynamic]u8, // '\n' separated ids, owned copies
	selection:         [dynamic]u8,
	presence:          [dynamic]u8, // '\n' separated "id" or "id\tcolor" lines
	saving:            [dynamic]u8, // '\n' separated ids with a change the server hasn't answered
	options:           Options,
	solo:              [dynamic]u8, // draw only the frame holding this node id
	ed:                Editor,
	te:                Text_Edit,
	clip_stack:        [dynamic]Clip_Frame,

	// Holds JSON parse temporaries; reset after every load so a scene update never leaks.
	parse_arena:       mem.Dynamic_Arena,
	dirty:             bool,
	sweep:             bool, // the scene changed: release images and svgs nothing references
	frame_index:       u64,
	label_spans:       [dynamic]Span4,
	label_spans_at:    u64,
	swept_at:          f64,
	sweep_at:          int,
	frame_start:       f64,
	glyph_budget_hit:  bool,
	more_frames:       bool, // something was drawn below final quality: ask for another frame
	zooming:           bool, // the zoom changed within ZOOM_SETTLE_MS
	zoom_seen:         f64,
	zoom_changed_at:   f64,
	zoom_rate:         f64,
	error_len:         int,
	stats:             Stats,
	scene_gen:         u64,
	resource_gen:      u64,
	content_gen:       u64,
	base_gen:          u64,
	lives:             Lives,
	partial:           bool,
	scene_live:        bool,
	moving:            bool,
	cam_seen:          Camera,
	cam_prev:          Camera,
	cam_moved_at:      f64,
	flushes:           u64,
	cache:             Scene_Cache,
	cell_mag:          f32,
	cell_gap:          bool,
	recording:         bool,
}

Scene_Cache :: struct {
	batch:             Batch,
	textures:          [dynamic]u32,
	solo:              [dynamic]u8,
	cam:               Camera,
	css_w, css_h, dpr: f32,
	options:           Options,
	view:              Rect,
	scene_gen:         u64,
	resource_gen:      u64,
	xf:                [4]f32,
	valid:             bool,
	final:             bool,
	partial:           bool,
	uploaded:          bool,
	pending:           bool,
	refs:              [dynamic]Live_Ref,
}

SCENE_MARGIN :: 0.25
SCENE_ZOOM_REUSE :: 1.25

Option :: enum u32 {
	Hide_Labels     = 0,
	Hide_Highlights = 1,
	Readonly        = 2, // no resize handles
}
Options :: bit_set[Option;u32]

st: State

// A zoom unchanged for this long is settled and text is rasterised at its exact size.
ZOOM_SETTLE_MS :: 80
ZOOM_FIRST_STEP_MS :: 16

Node_Ref :: struct {
	frame: u32,
	node:  u32,
}

renderer_init :: proc(css_w, css_h, dpr: f32) -> bool {
	st.css_w, st.css_h, st.dpr = css_w, css_h, dpr
	st.cam = {0, 0, 1}
	st.background = {243, 244, 246, 255}

	a := context.allocator
	st.alloc = a
	if FT_Init_FreeType(&st.ft) != 0 {
		return false
	}

	st.frames = make([dynamic]Frame, 0, 64, a)
	st.node_ids = ids_make(a)
	st.styles = make([dynamic]Font_Style, 0, 32, a)
	st.style_ids = make(map[string]int, 32, a)
	st.fonts = make([dynamic]Font, 0, 64, a)
	st.files = make([dynamic]Font_File, 0, 64, a)
	st.images = make([dynamic]Image, 0, 64, a)
	st.image_ids = make(map[string]int, 64, a)
	st.image_free = make([dynamic]int, 0, 16, a)
	st.image_budget = IMAGE_BUDGET_DEFAULT
	st.svgs = make([dynamic]Svg, 0, 64, a)
	st.svg_ids = make(map[string]int, 64, a)
	st.svg_free = make([dynamic]int, 0, 16, a)
	st.hover = make([dynamic]u8, 0, 256, a)
	st.selection = make([dynamic]u8, 0, 1024, a)
	st.presence = make([dynamic]u8, 0, 256, a)
	st.saving = make([dynamic]u8, 0, 256, a)
	st.solo = make([dynamic]u8, 0, 64, a)
	st.clip_stack = make([dynamic]Clip_Frame, 0, 256, a)

	editor_init()
	mem.dynamic_arena_init(&st.parse_arena, a, a, block_size = 1 << 20)

	if !gpu_init() {
		return false
	}
	batch_init(&st.batch, a)
	batch_init(&st.cache.batch, a)
	st.cache.textures = make([dynamic]u32, 0, 64, a)
	st.cache.solo = make([dynamic]u8, 0, 64, a)
	st.cache.refs = make([dynamic]Live_Ref, 0, 64, a)
	atlas_init(&st.atlas, a)
	glyph_store_init(&st.glyph_store, a)
	color_atlas_init(&st.color_atlas, a)
	svg_cache_init(&st.svg_cache)
	previews_init(&st.preview)
	lives_init()
	st.sweep_at = -1
	ramps_init(&st.ramps, a)
	shaper_init(&st.shaper)
	text_scratch_init(&st.text)

	st.ui_font = font_intern("Funnel Display", 500, false)
	scene_changed()
	return true
}

scene_changed :: proc "contextless" () {
	st.dirty = true
	st.scene_gen += 1
	st.content_gen += 1
}

scene_moved :: proc "contextless" () {
	st.dirty = true
	st.scene_gen += 1
}

resources_changed :: proc "contextless" () {
	st.resource_gen += 1
}

render_begin :: proc(scene: bool) {
	prof.zone("render begin")
	st.frame_start = host_now()
	st.frame_index += 1
	st.glyph_budget_hit = false
	st.more_frames = false

	if st.cam.zoom != st.zoom_seen {
		if st.zoom_seen > 0 {
			dt := st.zooming ? max(st.frame_start - st.zoom_changed_at, 1) : ZOOM_FIRST_STEP_MS
			rate := math.ln(st.cam.zoom / st.zoom_seen) / dt
			st.zoom_rate = st.zooming ? (st.zoom_rate + rate) / 2 : rate
		}
		st.zoom_seen = st.cam.zoom
		st.zoom_changed_at = st.frame_start
	}

	st.zooming = st.frame_start - st.zoom_changed_at < ZOOM_SETTLE_MS
	if !st.zooming do st.zoom_rate = 0

	st.stats.instances = 0
	st.stats.draw_calls = 0
	st.stats.glyphs_rastered = 0
	st.stats.svgs_rastered = 0
	st.stats.glyphs_drawn = 0
	st.stats.glyphs_vector = 0
	st.stats.nodes_visited = 0
	st.stats.raster_px = 0
	st.stats.raster_us = 0
	st.stats.flush_us = 0
	st.stats.wait_us = 0
	st.stats.max_glyph_px = 0

	if st.sweep && st.sweep_at < 0 && (st.frame_start - st.swept_at > 500 || st.frame_start < st.swept_at) {
		st.swept_at = st.frame_start
		sweep_start()
	}
	if st.sweep_at >= 0 do sweep_step()

	{
		prof.zone("shape cache trim")
		shape_cache_trim()
	}
	{
		prof.zone("layout")
		layout_dirty_frames()
	}

	if st.cam != st.cam_seen {
		st.cam_seen = st.cam
		st.cam_moved_at = st.frame_start
	}

	st.moving = st.frame_start - st.cam_moved_at < ZOOM_SETTLE_MS

	w := i32(st.css_w * st.dpr + 0.5)
	h := i32(st.css_h * st.dpr + 0.5)
	bg := st.background
	gpu_begin_frame(w, h, f32(bg.r) / 255, f32(bg.g) / 255, f32(bg.b) / 255, f32(bg.a) / 255)

	batch_begin(&st.batch)
	svg_cache_begin_frame()
	atlas_begin_frame(&st.atlas)
	glyph_store_begin_frame(&st.glyph_store)
	color_atlas_begin_frame(&st.color_atlas)
	previews_begin_frame(&st.preview)
	st.cache.pending = false

	if scene {
		if !scene_reuse() {
			scene_build()
		}
		st.cache.pending = true
		draw_labels({0, 0, f32(w), f32(h)})

		if .Hide_Highlights not_in st.options {
			draw_highlights()
		}
	}

	st.cam_prev = st.cam
}

scene_margin :: proc() -> f32 {
	if !st.moving || st.cache.partial || st.cam_prev.zoom <= 0 {
		return 0
	}

	r := st.cam.zoom / st.cam_prev.zoom
	r = max(r, 1 / r)
	if r * r > SCENE_ZOOM_REUSE {
		return 0
	}

	d := st.cam.zoom * f64(st.dpr)
	dx := abs(st.cam.x - st.cam_prev.x) * d
	dy := abs(st.cam.y - st.cam_prev.y) * d
	if dx * 4 > f64(st.css_w * st.dpr * SCENE_MARGIN) || dy * 4 > f64(st.css_h * st.dpr * SCENE_MARGIN) {
		return 0
	}

	return SCENE_MARGIN
}

scene_build :: proc() {
	prof.zone("scene build")
	c := &st.cache
	w, h := st.css_w * st.dpr, st.css_h * st.dpr
	m := scene_margin()
	view := Rect{-w * m, -h * m, w * (1 + 2 * m), h * (1 + 2 * m)}

	more := st.more_frames
	st.more_frames = false
	st.partial = false
	st.scene_live = false
	flushes := st.flushes

	st.batch, c.batch = c.batch, st.batch
	batch_begin(&st.batch)
	clear(&c.refs)
	if probe.on {
		clear(&probe.notes)
		probe.builds += 1
	}
	previews_build_begin()
	draw_scene(view)
	previews_build_end()
	batch_close(&st.batch)
	st.batch, c.batch = c.batch, st.batch

	c.cam = st.cam
	c.css_w, c.css_h, c.dpr = st.css_w, st.css_h, st.dpr
	c.options = st.options
	clear(&c.solo)
	append(&c.solo, ..st.solo[:])
	c.view = view
	c.scene_gen = st.scene_gen
	c.resource_gen = st.resource_gen
	c.xf = {1, 0, 0, 0}
	c.partial = st.partial
	c.final = !st.more_frames
	c.valid = st.flushes == flushes && !st.scene_live && !st.partial
	c.uploaded = false

	clear(&c.textures)
	for &cmd in c.batch.cmds {
		for t in cmd.textures[:cmd.used] {
			if !slice.contains(c.textures[:], t) {
				append(&c.textures, t)
			}
		}
	}

	st.more_frames ||= more
}

scene_reuse :: proc() -> bool {
	c := &st.cache
	if !c.valid || c.scene_gen != st.scene_gen || c.resource_gen != st.resource_gen {
		return false
	}

	if c.css_w != st.css_w || c.css_h != st.css_h || c.dpr != st.dpr || c.options != st.options {
		return false
	}

	if string(c.solo[:]) != string(st.solo[:]) {
		return false
	}

	xf := [4]f32{1, 0, 0, 0}
	if st.cam != c.cam {
		if !st.moving {
			return false
		}

		s := st.cam.zoom / c.cam.zoom
		if s > SCENE_ZOOM_REUSE || s < 1 / SCENE_ZOOM_REUSE {
			return false
		}

		d := f64(st.dpr)
		ox := (c.cam.x - st.cam.x) * st.cam.zoom * d
		oy := (c.cam.y - st.cam.y) * st.cam.zoom * d
		if s == 1 {
			ox, oy = math.round(ox), math.round(oy)
		}

		w, h := f64(st.css_w * st.dpr), f64(st.css_h * st.dpr)
		v := c.view
		if -ox / s < f64(v.x) || -oy / s < f64(v.y) || (w - ox) / s > f64(v.x + v.w) || (h - oy) / s > f64(v.y + v.h) {
			return false
		}

		xf = {f32(s), f32(ox), f32(oy), 0}
	} else if !c.final && !st.moving {
		return false
	}

	c.xf = xf
	if !c.final || xf != {1, 0, 0, 0} {
		st.more_frames = true
	}

	scene_touch()
	return true
}

scene_touch :: proc() {
	touch_textures(st.cache.textures[:])
	texs := make([dynamic]u32, 0, 32, context.temp_allocator)
	for ref in st.cache.refs {
		if ref.entry < 0 || int(ref.entry) >= len(st.lives.entries) do continue
		for t in st.lives.entries[ref.entry].texs do append(&texs, t[0])
	}
	if len(texs) > 0 do touch_textures(texs[:])
}

touch_textures :: proc(textures: []u32) {
	touch :: proc(sp: ^Shelf_Pages, textures: []u32) {
		for &p in sp.pages {
			if slice.contains(textures, p.texture) {
				p.last_frame = st.frame_index
			}
		}
	}

	touch(&st.atlas.shelf, textures)
	touch(&st.color_atlas.shelf, textures)
	touch(&st.svg_cache.shelf, textures)

	for &img in st.images {
		if img.texture != 0 && slice.contains(textures, img.texture) {
			img.last_frame = st.frame_index
		}
	}

	for _, &e in st.svg_cache.entries {
		if e.page < 0 && slice.contains(textures, e.texture) {
			e.last_frame = st.frame_index
		}
	}
}

scene_draw :: proc(w, h: f32) {
	prof.zone("scene draw")
	c := &st.cache
	b := &c.batch
	if len(b.instances) == 0 && len(c.refs) == 0 {
		return
	}

	if !c.uploaded {
		gpu_scene_upload(raw_data(b.instances), len(b.instances) * size_of(Instance))
		c.uploaded = true
	}

	gpu_pass_begin(w, h, st.ramps.texture, nil, 0, c.xf)
	r := 0
	for &cmd, i in b.cmds {
		skip := false
		for r < len(c.refs) && int(c.refs[r].cmd) <= i {
			ref := &c.refs[r]
			if ref.entry >= 0 {
				e := &st.lives.entries[ref.entry]
				gpu_draw_buffer(e.buffer, ref.cam, e.cmds[:])
				st.stats.instances += u32(e.count)
				st.stats.draw_calls += u32(len(e.cmds))
				if ref.fallback && int(ref.cmd) == i do skip = true
			}
			r += 1
		}
		if skip do continue
		gpu_draw(i32(cmd.first), i32(cmd.count), &cmd.textures[0], i32(cmd.used))
	}
	for ; r < len(c.refs); r += 1 {
		ref := &c.refs[r]
		if ref.entry < 0 do continue
		e := &st.lives.entries[ref.entry]
		gpu_draw_buffer(e.buffer, ref.cam, e.cmds[:])
		st.stats.instances += u32(e.count)
		st.stats.draw_calls += u32(len(e.cmds))
	}
	gpu_pass_end()
	st.stats.instances += u32(len(b.instances))
	st.stats.draw_calls += u32(len(b.cmds))
}

render_end :: proc() -> bool {
	prof.zone("render end")
	if st.cache.pending do lives_update()
	frame_flush()
	{
		prof.zone("images")
		images_retune()
		images_enforce_budget()
	}
	gpu_end_frame()

	st.dirty = false
	st.stats.frame_index = u32(st.frame_index)
	st.stats.budget_hit = u32(st.glyph_budget_hit)
	st.stats.frame_ms = f32(host_now() - st.frame_start)
	st.stats.atlas_pages = u32(len(st.atlas.pages))
	st.stats.svg_pages = u32(len(st.svg_cache.pages))
	st.stats.image_bytes = u32(st.image_bytes)
	st.stats.cache_bytes = u32(cache_bytes())

	// Image and font loads re-request frames from the host, so only pending rasters keep us going.
	return st.more_frames
}

// A scene change is a chance for resources that failed before (a network blip) to load: images
// retry the next time they are drawn, fonts right away.
retry_failed_resources :: proc() {
	for &img in st.images {
		if img.state == .Failed {
			img.state = .Idle
		}
	}

	fonts_retry_failed()
}

// Uploads the rasters of the frame and draws everything batched so far, in order; later
// instances go into a fresh batch drawn on top.
frame_flush :: proc() {
	prof.zone("flush")
	t0 := host_now()
	sched_unit_begin(.Upload)
	atlas_upload(&st.atlas)
	glyph_store_upload(&st.glyph_store)
	color_atlas_render(&st.color_atlas)
	sched_unit_end()
	if n := len(st.preview.batch.instances); n > 0 {
		sched_unit_begin(.Pics)
		previews_flush()
		sched_unit_end(n >> 6)
	} else {
		previews_flush()
	}

	st.stats.flush_us += u32((host_now() - t0) * 1000)
	st.flushes += 1
	w, h := f32(i32(st.css_w * st.dpr + 0.5)), f32(i32(st.css_h * st.dpr + 0.5))
	if st.cache.pending {
		st.cache.pending = false
		scene_draw(w, h)
	}

	batch_flush(&st.batch, w, h)
	st.stats.instances += u32(len(st.batch.instances))
	st.stats.draw_calls += u32(len(st.batch.cmds))

	batch_begin(&st.batch)
}

// Font and image loads still in flight. Together with frame() returning 0 this means the
// last frame shows everything that is visible at its final quality.
pending_loads :: proc() -> int {
	n := 0

	for &s in st.styles {
		if s.state == .Loading || s.retrying {
			n += 1
		}
	}

	for &f in st.files {
		if f.state == .Loading || f.retrying {
			n += 1
		}
	}

	for &img in st.images {
		if (img.state == .Loading || img.upgrading) && !img.orphan {
			n += 1
		}
	}

	return n
}

// Mark and sweep over every node: images and svgs no frame references any more give back
// their textures and registry slots, so replacing scenes over and over stays bounded.
SWEEP_FRAME_MS :: 1.0

sweep_start :: proc() {
	st.sweep = false
	st.sweep_at = 0
	for &img in st.images do img.used = false
	for &s in st.svgs do s.used = false
}

sweep_restart :: proc() {
	if st.sweep_at < 0 do return
	st.sweep_at = -1
	st.sweep = true
}

sweep_mark :: proc(fr: ^Frame) {
	if st.sweep_at < 0 do return
	for &n in fr.nodes {
		if n.image >= 0 do st.images[n.image].used = true
		if n.svg >= 0 do st.svgs[n.svg].used = true
	}
}

@(private = "file")
sweep_step :: proc() {
	for st.sweep_at < len(st.frames) {
		fr := &st.frames[st.sweep_at]
		if sched.spent_by[.Sweep] > SWEEP_FRAME_MS || !sched_room(.Sweep, len(fr.nodes)) {
			st.more_frames = true
			return
		}
		sched_unit_begin(.Sweep)
		sweep_mark(fr)
		sched_unit_end(len(fr.nodes))
		st.sweep_at += 1
	}
	st.sweep_at = -1

	for &img, i in st.images {
		if !img.used && img.url != "" && !img.orphan {
			image_release(i)
		}
	}

	for &s, i in st.svgs {
		if !s.used && !s.pinned && s.key != "" {
			svg_release(i)
		}
	}
}
