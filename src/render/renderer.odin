package renderer

import "base:runtime"
import "core:mem"

State :: struct {
	alloc:             runtime.Allocator, // what the caches allocate from
	ft:                FT_Library,
	css_w, css_h, dpr: f32,
	cam:               Camera,
	background:        Color,
	frames:            [dynamic]Frame,
	node_ids:          map[string]Node_Ref, // keys are owned clones
	styles:            [dynamic]Font_Style,
	style_ids:         map[string]int,
	fonts:             [dynamic]Font,
	files:             [dynamic]Font_File,
	ui_font:           int,
	images:            [dynamic]Image,
	image_ids:         map[string]int,
	image_free:        [dynamic]int,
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
	frame_start:       f64,
	glyph_budget_hit:  bool,
	more_frames:       bool, // something was drawn below final quality: ask for another frame
	zooming:           bool, // the zoom changed within ZOOM_SETTLE_MS
	zoom_seen:         f64,
	zoom_changed_at:   f64,
	raster_count:      int, // glyphs and svgs rasterised this frame
	raster_start:      f64, // when the first of them started
	error_len:         int,
	stats:             Stats,
}

Option :: enum u32 {
	Hide_Labels     = 0,
	Hide_Highlights = 1,
	Readonly        = 2, // no resize handles
}
Options :: bit_set[Option;u32]

st: State

// A zoom unchanged for this long is settled and text is rasterised at its exact size.
ZOOM_SETTLE_MS :: 80

Node_Ref :: struct {
	frame: u32,
	node:  u32,
}

mem_scratch :: #force_inline proc() -> mem.Allocator {
	return mem.dynamic_arena_allocator(&st.parse_arena)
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
	st.node_ids = make(map[string]Node_Ref, 1024, a)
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
	atlas_init(&st.atlas, a)
	glyph_store_init(&st.glyph_store, a)
	color_atlas_init(&st.color_atlas, a)
	svg_cache_init(&st.svg_cache)
	ramps_init(&st.ramps, a)
	shaper_init(&st.shaper)
	text_scratch_init(&st.text)

	st.ui_font = font_intern("Funnel Display", 500, false)
	st.dirty = true
	return true
}

// The host lost its GPU device and got a new one: every handle is gone. Rebuild the pipeline
// and forget all textures; atlases refill and images reload as frames need them.
gpu_reset :: proc() -> bool {
	if !gpu_init() {
		return false
	}
	atlas_drop(&st.atlas)
	glyph_store_drop(&st.glyph_store)
	color_atlas_drop(&st.color_atlas)
	svg_cache_drop(&st.svg_cache)
	ramps_restore(&st.ramps)
	for &img in st.images {
		if img.state == .Ready {
			img.texture, img.w, img.h, img.state, img.upgrading = 0, 0, 0, .Idle, false
		}
	}
	st.image_bytes = 0
	st.dirty = true
	return true
}

// The app draws its own chrome between render_begin and render_end, on top of the scene.
render_frame :: proc() -> bool {
	render_begin(true)
	return render_end()
}

render_begin :: proc(scene: bool) {
	st.frame_start = host_now()
	st.frame_index += 1
	st.glyph_budget_hit = false
	st.more_frames = false
	if st.cam.zoom != st.zoom_seen {
		st.zoom_seen = st.cam.zoom
		st.zoom_changed_at = st.frame_start
	}
	st.zooming = st.frame_start - st.zoom_changed_at < ZOOM_SETTLE_MS
	st.raster_count = 0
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
	st.stats.max_glyph_px = 0

	if st.sweep {
		sweep_resources()
	}
	shape_cache_trim()
	layout_dirty_frames()

	w := i32(st.css_w * st.dpr + 0.5)
	h := i32(st.css_h * st.dpr + 0.5)
	bg := st.background
	gpu_begin_frame(w, h, f32(bg.r) / 255, f32(bg.g) / 255, f32(bg.b) / 255, f32(bg.a) / 255)

	batch_begin(&st.batch)
	svg_cache_begin_frame()
	if scene {
		draw_scene()
		if .Hide_Highlights not_in st.options {
			draw_highlights()
		}
	} else {
		atlas_begin_frame(&st.atlas)
		glyph_store_begin_frame(&st.glyph_store)
		color_atlas_begin_frame(&st.color_atlas)
	}
}

render_end :: proc() -> bool {
	frame_flush()
	images_enforce_budget()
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
	t0 := host_now()
	atlas_upload(&st.atlas)
	glyph_store_upload(&st.glyph_store)
	color_atlas_render(&st.color_atlas)
	st.stats.flush_us += u32((host_now() - t0) * 1000)
	batch_flush(&st.batch, f32(i32(st.css_w * st.dpr + 0.5)), f32(i32(st.css_h * st.dpr + 0.5)))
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
sweep_resources :: proc() {
	st.sweep = false
	for &img in st.images {
		img.used = false
	}
	for &s in st.svgs {
		s.used = false
	}
	for &fr in st.frames {
		for &n in fr.nodes {
			if n.image >= 0 {
				st.images[n.image].used = true
			}
			if n.svg >= 0 {
				st.svgs[n.svg].used = true
			}
		}
	}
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
