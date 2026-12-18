#+build !js
#+private
package dui

import "core:math"
import "core:strings"
import resvg "libs/resvg"

SVG_ATLAS_MAX :: 256
SVG_EXACT_MAX :: 128
SVG_RASTER_CAP :: 2048
SVG_BIG_BUDGET :: 64 << 20
SVG_BIG_KEEP :: 16 << 20
SVG_BIG_IDLE :: 60
SVG_BAND_PX :: 32 << 10
SVG_PIXELS_PER_WEIGHT :: 4096
SVG_IDLE_FRAMES :: 600
SVG_SWEEP_EVERY :: 30
SVG_ESTIMATE_MARGIN :: 1.25
SVG_BAND_MS_DECAY :: 0.8
SVG_MASK_COLOR :: 0xffffffff

Svg_Source :: struct {
	markup: string,
	mask:   bool,
	uses:   int,
}

Svg :: struct {
	source:     int,
	color:      Color,
	doc:        resvg.Doc,
	failed:     bool,
	live:       bool,
	latest:     u64,
	band_ms:    f32,
	last_frame: u64,
}

Svg_Raster :: struct {
	texture:    u32,
	page:       i32,
	gen:        u32,
	x, y, w, h: i32,
	rows:       i32,
	last_frame: u64,
	band_ms:    f32,
}

Svgs :: struct {
	sources:     [dynamic]Svg_Source,
	source_free: [dynamic]int,
	source_ids:  map[string]int,
	list:        [dynamic]Svg,
	free:        [dynamic]int,
	ids:         map[u64]int,
	rasters:     map[u64]Svg_Raster,
	big_bytes:   int,
	pixels:      [dynamic]u8,
	coverage:    [dynamic]u8,
	rastered:    int,
}

svgs_destroy :: proc(renderer: ^Renderer) {
	svgs := &renderer.svgs
	for svg in svgs.list {
		if svg.doc != nil {
			resvg.free(svg.doc)
		}
	}
	for _, raster in svgs.rasters {
		if raster.page < 0 {
			gpu_delete_texture(renderer, raster.texture)
		}
	}
	for source in svgs.sources {
		delete(source.markup)
	}
	delete(svgs.sources)
	delete(svgs.source_free)
	delete(svgs.source_ids)
	delete(svgs.list)
	delete(svgs.free)
	delete(svgs.ids)
	delete(svgs.rasters)
	delete(svgs.pixels)
	delete(svgs.coverage)
}

@(private)
svg_color_u32 :: proc(color: Color) -> u32 {
	return u32(color.r) << 24 | u32(color.g) << 16 | u32(color.b) << 8 | u32(color.a)
}

@(private)
svg_name_char :: proc(c: u8) -> bool {
	return(
		(c >= 'a' && c <= 'z') ||
		(c >= 'A' && c <= 'Z') ||
		(c >= '0' && c <= '9') ||
		c == '-' ||
		c == '_' \
	)
}

@(private)
svg_paint_value :: proc(markup: string, at: int) -> (value: string, found: bool) {
	rest := markup[at:]
	trimmed := strings.trim_left(rest, " \t\r\n")
	if len(trimmed) == 0 do return "", false

	switch trimmed[0] {
	case '=':
		quoted := strings.trim_left(trimmed[1:], " \t\r\n")
		if len(quoted) == 0 || (quoted[0] != '"' && quoted[0] != '\'') {
			return "", false
		}

		close_idx := strings.index_byte(quoted[1:], quoted[0])
		if close_idx < 0 do return quoted[1:], true

		return quoted[1:][:close_idx], true
	case ':':
		declared := trimmed[1:]
		end := strings.index_any(declared, ";\"'}<")
		if end < 0 do end = len(declared)

		return declared[:end], true
	}
	return "", false
}

@(private)
svg_plain_paint :: proc(value: string) -> bool {
	paint := strings.trim_space(value)
	paint = strings.trim_space(strings.trim_suffix(paint, "!important"))
	plain := [?]string{"currentColor", "none", "inherit", "transparent"}
	for allowed in plain {
		if strings.equal_fold(paint, allowed) do return true
	}
	return false
}

svg_is_mask :: proc(markup: string) -> bool {
	PAINTS :: [?]string{"fill", "stroke", "stop-color", "flood-color", "lighting-color", "color"}
	BANNED :: [?]string{"<image", "<foreignObject", "<mask", "<filter", "<feImage", "<pattern"}

	for banned in BANNED {
		if strings.contains(markup, banned) do return false
	}

	root_start := strings.index(markup, "<svg")
	if root_start < 0 do return false

	root_end := strings.index_byte(markup[root_start:], '>')
	if root_end < 0 do return false

	root_tag := markup[root_start:][:root_end]
	root_fill := false

	for name in PAINTS {
		search_start := 0
		for search_start < len(markup) {
			match_idx := strings.index(markup[search_start:], name)
			if match_idx < 0 do break

			start := search_start + match_idx
			end := start + len(name)
			search_start = end

			bounded_before := start == 0 || !svg_name_char(markup[start - 1])
			bounded_after := end >= len(markup) || !svg_name_char(markup[end])
			if !bounded_before || !bounded_after do continue

			value, found := svg_paint_value(markup, end)
			if !found do continue

			if !svg_plain_paint(value) do return false

			if name == "fill" && start > root_start && start < root_start + len(root_tag) {
				root_fill = true
			}
		}
	}
	return root_fill
}

@(private)
svg_intern :: proc(renderer: ^Renderer, markup: string, color: Color) -> int {
	svgs := &renderer.svgs
	source_idx, known := svgs.source_ids[markup]
	if !known {
		source := Svg_Source {
			markup = strings.clone(markup),
			mask   = svg_is_mask(markup),
		}
		if len(svgs.source_free) > 0 {
			source_idx = pop(&svgs.source_free)
			svgs.sources[source_idx] = source
		} else {
			append(&svgs.sources, source)
			source_idx = len(svgs.sources) - 1
		}
		svgs.source_ids[source.markup] = source_idx
	}

	source := &svgs.sources[source_idx]
	variant := color
	if source.mask do variant = {}

	key := u64(source_idx) << 32 | u64(svg_color_u32(variant))
	if id, found := svgs.ids[key]; found {
		invariant(svgs.list[id].live, "dui: svg id map points at a dead svg")
		invariant(svgs.list[id].source == source_idx, "dui: svg id map points at another source")
		svgs.list[id].last_frame = renderer.frame
		return id
	}

	svg := Svg {
		source     = source_idx,
		color      = variant,
		live       = true,
		last_frame = renderer.frame,
	}
	id: int
	if len(svgs.free) > 0 {
		id = pop(&svgs.free)
		svgs.list[id] = svg
	} else {
		append(&svgs.list, svg)
		id = len(svgs.list) - 1
	}
	svgs.ids[key] = id
	source.uses += 1
	return id
}

@(private)
svg_release :: proc(renderer: ^Renderer, id: int) {
	svgs := &renderer.svgs
	svg := &svgs.list[id]
	if svg.doc != nil {
		resvg.free(svg.doc)
	}

	svg_key := u64(svg.source) << 32 | u64(svg_color_u32(svg.color))
	delete_key(&svgs.ids, svg_key)
	source := &svgs.sources[svg.source]
	source.uses -= 1
	invariant(source.uses >= 0, "dui: svg source released more often than used")
	if source.uses <= 0 {
		delete_key(&svgs.source_ids, source.markup)
		delete(source.markup)
		source^ = {}
		append(&svgs.source_free, svg.source)
	}
	svg^ = {}
}

svg_raster_size :: proc(box_w, box_h: f32) -> (raster_w, raster_h: i32, exact: bool) {
	longest_side := max(box_w, box_h)
	if longest_side <= SVG_EXACT_MAX {
		exact_w := max(i32(math.round(box_w)), 1)
		exact_h := max(i32(math.round(box_h)), 1)
		return exact_w, exact_h, true
	}

	steps := math.ceil(math.log2(longest_side / SVG_EXACT_MAX) * 8)
	target := min(SVG_EXACT_MAX * math.pow(2, steps / 8), SVG_RASTER_CAP)
	scale := target / longest_side
	scaled_w := max(i32(math.round(box_w * scale)), 1)
	scaled_h := max(i32(math.round(box_h * scale)), 1)
	return scaled_w, scaled_h, false
}

@(private)
svg_atlas :: proc(renderer: ^Renderer, mask: bool) -> ^Atlas {
	if mask do return &renderer.atlas

	return &renderer.emoji
}

@(private)
svg_raster_valid :: proc(renderer: ^Renderer, raster: Svg_Raster, mask: bool) -> bool {
	if raster.page < 0 do return true

	atlas := svg_atlas(renderer, mask)
	return int(raster.page) < len(atlas.pages) && atlas.pages[raster.page].gen == raster.gen
}

@(private)
svg_touch :: proc(renderer: ^Renderer, raster: ^Svg_Raster, mask: bool) {
	raster.last_frame = renderer.frame
	if raster.page >= 0 {
		atlas := svg_atlas(renderer, mask)
		atlas.pages[raster.page].last_frame = renderer.frame
	}
}

@(private)
svg_fallback :: proc(renderer: ^Renderer, svg: ^Svg, mask: bool) -> (Svg_Raster, bool) {
	renderer.partial = true
	if svg.latest == 0 do return {}, false

	latest, found := &renderer.svgs.rasters[svg.latest]
	if !found || !svg_raster_valid(renderer, latest^, mask) || latest.rows < latest.h {
		return {}, false
	}

	svg_touch(renderer, latest, mask)
	return latest^, true
}

@(private)
svg_raster :: proc(
	renderer: ^Renderer,
	id: int,
	mask: bool,
	raster_w, raster_h: i32,
) -> (
	Svg_Raster,
	bool,
) {
	svgs := &renderer.svgs
	svg := &svgs.list[id]
	key := u64(id) << 40 | u64(raster_w) << 20 | u64(raster_h)

	cached, found := &svgs.rasters[key]
	if found && svg_raster_valid(renderer, cached^, mask) {
		svg_touch(renderer, cached, mask)
		if cached.rows == cached.h do return cached^, true

		return svg_draw_bands(renderer, svg, mask, key, cached)
	}

	if raster_w > SVG_ATLAS_MAX || raster_h > SVG_ATLAS_MAX {
		return svg_raster_big(renderer, svg, mask, key, raster_w, raster_h)
	}

	weight := int(raster_w * raster_h) / SVG_PIXELS_PER_WEIGHT
	if !sched_room(&renderer.sched, UNIT_SVG, weight) {
		return svg_fallback(renderer, svg, mask)
	}

	atlas := svg_atlas(renderer, mask)
	page_idx, x, y, allocated := shelf_alloc(renderer, atlas, raster_w, raster_h)
	if !allocated {
		return svg_raster_big(renderer, svg, mask, key, raster_w, raster_h)
	}

	page := &atlas.pages[page_idx]
	page.last_frame = renderer.frame
	raster := Svg_Raster {
		texture    = page.texture,
		page       = i32(page_idx),
		gen        = page.gen,
		x          = x,
		y          = y,
		w          = raster_w,
		h          = raster_h,
		last_frame = renderer.frame,
	}
	svg_draw_rows(renderer, svg, mask, &raster, raster_h)
	svgs.rasters[key] = raster
	svg.latest = key
	return raster, true
}

// The icon in a texture of its own.
@(private)
svg_raster_big :: proc(
	renderer: ^Renderer,
	svg: ^Svg,
	mask: bool,
	key: u64,
	raster_w, raster_h: i32,
) -> (
	Svg_Raster,
	bool,
) {
	svgs := &renderer.svgs
	format := i32(TEX_RGBA8)
	bytes_per_pixel := 4
	if mask {
		format = TEX_R8
		bytes_per_pixel = 1
	}
	raster_bytes := int(raster_w) * int(raster_h) * bytes_per_pixel
	svg_evict_big(renderer, raster_bytes)

	texture := gpu_create_texture(renderer, raster_w, raster_h, format)
	if texture == 0 {
		return svg_fallback(renderer, svg, mask)
	}

	big_raster := Svg_Raster {
		texture    = texture,
		page       = -1,
		w          = raster_w,
		h          = raster_h,
		last_frame = renderer.frame,
	}
	svgs.rasters[key] = big_raster
	svgs.big_bytes += raster_bytes
	return svg_draw_bands(renderer, svg, mask, key, &svgs.rasters[key])
}

@(private)
svg_draw_bands :: proc(
	renderer: ^Renderer,
	svg: ^Svg,
	mask: bool,
	key: u64,
	raster: ^Svg_Raster,
) -> (
	Svg_Raster,
	bool,
) {
	band_rows := max(SVG_BAND_PX / raster.w, 1)
	for raster.rows < raster.h {
		estimated_ms := svg.band_ms
		if raster.band_ms > 0 do estimated_ms = raster.band_ms

		has_room: bool
		if estimated_ms > 0 {
			has_room = sched_room_ms(
				&renderer.sched,
				UNIT_SVG,
				f64(estimated_ms) * SVG_ESTIMATE_MARGIN,
			)
		} else {
			has_room = sched_room(
				&renderer.sched,
				UNIT_SVG,
				int(band_rows * raster.w) / SVG_PIXELS_PER_WEIGHT,
			)
		}
		if !has_room do break

		svg_draw_rows(renderer, svg, mask, raster, band_rows)
	}

	if raster.rows == raster.h {
		svg.latest = key
		return raster^, true
	}

	return svg_fallback(renderer, svg, mask)
}

@(private)
svg_draw_rows :: proc(renderer: ^Renderer, svg: ^Svg, mask: bool, raster: ^Svg_Raster, rows: i32) {
	svgs := &renderer.svgs
	row_count := min(rows, raster.h - raster.rows)
	invariant(raster.rows >= 0 && raster.rows < raster.h, "dui: svg row band starts outside the raster")
	start_ms := real_ms()
	sched_unit_begin(&renderer.sched, UNIT_SVG)
	defer sched_unit_end(&renderer.sched, int(row_count * raster.w) / SVG_PIXELS_PER_WEIGHT)

	pixel_count := int(raster.w) * int(row_count)
	resize(&svgs.pixels, pixel_count * 4)
	drawn := resvg.render(
		svg.doc,
		u32(raster.w),
		u32(raster.h),
		u32(raster.rows),
		u32(row_count),
		raw_data(svgs.pixels),
	)
	svg.failed ||= !drawn

	source := svgs.pixels[:]
	bytes_per_pixel := 4
	format := i32(TEX_RGBA8)
	if mask {
		resize(&svgs.coverage, pixel_count)
		for pixel_idx in 0 ..< pixel_count {
			svgs.coverage[pixel_idx] = svgs.pixels[pixel_idx * 4 + 3]
		}
		source = svgs.coverage[:]
		bytes_per_pixel = 1
		format = TEX_R8
	}

	if raster.page >= 0 {
		atlas := svg_atlas(renderer, mask)
		page := &atlas.pages[raster.page]
		invariant(raster.x >= 0 && raster.y >= 0, "dui: svg cell starts outside its page")
		invariant(raster.x + raster.w <= page.size && raster.y + raster.h <= page.size, "dui: svg cell does not fit in its page")
		if len(page.data) == 0 {
			gpu_texture_upload(
				renderer,
				page.texture,
				raster.x,
				raster.y + raster.rows,
				raster.w,
				row_count,
				format,
				raw_data(source),
			)
		} else {
			row_bytes := int(raster.w) * bytes_per_pixel
			for row in 0 ..< int(row_count) {
				page_row := int(raster.y + raster.rows) + row
				row_start := (page_row * int(page.size) + int(raster.x)) * bytes_per_pixel
				copy(page.data[row_start:][:row_bytes], source[row * row_bytes:][:row_bytes])
			}
			page.dirty_y0 = min(page.dirty_y0, raster.y + raster.rows)
			page.dirty_y1 = max(page.dirty_y1, raster.y + raster.rows + row_count)
		}
	} else {
		gpu_texture_upload(
			renderer,
			raster.texture,
			0,
			raster.rows,
			raster.w,
			row_count,
			format,
			raw_data(source),
		)
	}

	raster.rows += row_count
	raster.band_ms = f32(real_ms() - start_ms)
	svg.band_ms = max(svg.band_ms * SVG_BAND_MS_DECAY, raster.band_ms)
	if raster.rows == raster.h {
		svgs.rastered += 1
	}
}

@(private)
svg_big_bytes :: proc(raster: Svg_Raster, mask: bool) -> int {
	bytes_per_pixel := 4
	if mask do bytes_per_pixel = 1

	return int(raster.w) * int(raster.h) * bytes_per_pixel
}

@(private)
svg_key_mask :: proc(renderer: ^Renderer, key: u64) -> bool {
	svgs := &renderer.svgs
	svg := svgs.list[int(key >> 40)]
	return svg.live && svgs.sources[svg.source].mask
}

@(private)
svg_drop_raster :: proc(renderer: ^Renderer, key: u64, mask: bool) {
	svgs := &renderer.svgs
	raster := svgs.rasters[key]
	if raster.page < 0 {
		gpu_delete_texture(renderer, raster.texture)
		svgs.big_bytes -= svg_big_bytes(raster, mask)
		invariant(svgs.big_bytes >= 0, "dui: svg big raster bytes went negative")
	}
	delete_key(&svgs.rasters, key)
}

@(private)
svg_evict_big :: proc(renderer: ^Renderer, need: int) {
	svgs := &renderer.svgs
	for svgs.big_bytes + need > SVG_BIG_BUDGET {
		oldest_key: u64
		oldest_frame := renderer.frame
		for key, raster in svgs.rasters {
			if raster.page < 0 && raster.last_frame < oldest_frame {
				oldest_key = key
				oldest_frame = raster.last_frame
			}
		}
		if oldest_key == 0 do return

		svg_drop_raster(renderer, oldest_key, svg_key_mask(renderer, oldest_key))
	}
}

svgs_end_frame :: proc(renderer: ^Renderer) {
	if renderer.frame % SVG_SWEEP_EVERY != 0 do return

	svgs := &renderer.svgs
	released := make([dynamic]int, 0, 8, context.temp_allocator)
	for svg, id in svgs.list {
		if svg.live && svg.last_frame + SVG_IDLE_FRAMES < renderer.frame {
			append(&released, id)
		}
	}

	dead := make([dynamic]u64, 0, 16, context.temp_allocator)
	for key, raster in svgs.rasters {
		id := int(key >> 40)
		svg := svgs.list[id]
		mask := svg.live && svgs.sources[svg.source].mask
		idle := svg.live && svg.last_frame + SVG_IDLE_FRAMES < renderer.frame
		stale := !svg_raster_valid(renderer, raster, mask)
		big_idle :=
			raster.page < 0 &&
			svgs.big_bytes > SVG_BIG_KEEP &&
			raster.last_frame + SVG_BIG_IDLE < renderer.frame
		if !svg.live || idle || stale || big_idle {
			append(&dead, key)
		}
	}

	for key in dead {
		svg := &svgs.list[int(key >> 40)]
		if svg.latest == key do svg.latest = 0

		svg_drop_raster(renderer, key, svg_key_mask(renderer, key))
	}

	for id in released {
		svg_release(renderer, id)
		append(&svgs.free, id)
	}
}

@(private)
gpu_draw_svg :: proc(renderer: ^Renderer, command: Command) {
	if command.opacity <= 0 || len(command.text) == 0 {
		return
	}

	rect := scale_rect(command.rect, renderer.density)
	clip := renderer.clip
	outside :=
		rect.x > clip.x + clip.z ||
		rect.y > clip.y + clip.w ||
		rect.x + rect.w < clip.x ||
		rect.y + rect.h < clip.y
	if rect.w <= 0 || rect.h <= 0 || outside {
		return
	}

	svgs := &renderer.svgs
	id := svg_intern(renderer, command.text, command.color)
	svg := &svgs.list[id]
	mask := svgs.sources[svg.source].mask
	if mask && command.color.a == 0 do return

	if svg.doc == nil && !svg.failed {
		markup := svgs.sources[svg.source].markup
		current_color := u32(SVG_MASK_COLOR)
		if !mask {
			current_color = svg_color_u32(svg.color)
		}
		svg.doc = resvg.parse(raw_data(markup), uint(len(markup)), current_color)
		svg.failed = svg.doc == nil
	}
	if svg.failed do return

	raster_w, raster_h, exact := svg_raster_size(rect.w, rect.h)
	raster, ok := svg_raster(renderer, id, mask, raster_w, raster_h)
	if !ok do return

	draw_rect := rect
	if exact && raster.w == raster_w && raster.h == raster_h {
		draw_rect = {math.round(rect.x), math.round(rect.y), f32(raster_w), f32(raster_h)}
	}

	texture_w := f32(raster.w)
	texture_h := f32(raster.h)
	if raster.page >= 0 {
		page_size := f32(svg_atlas(renderer, mask).pages[raster.page].size)
		texture_w = page_size
		texture_h = page_size
	}

	slot := batch_slot(&renderer.batch, raster.texture)
	instance := Instance {
		rect       = {draw_rect.x, draw_rect.y, draw_rect.w, draw_rect.h},
		clip       = clip,
		clip_radii = renderer.clip_radii,
		uv         = {
			f32(raster.x) / texture_w,
			f32(raster.y) / texture_h,
			f32(raster.x + raster.w) / texture_w,
			f32(raster.y + raster.h) / texture_h,
		},
		color0     = {255, 255, 255, 255},
		params     = {0, 0, 0, command.opacity},
		meta       = {u8(Instance_Kind.Color_Cell), 0, slot, 0},
	}
	if mask {
		instance.color0 = command.color
		instance.params.y = 1
		instance.meta.x = u8(Instance_Kind.Glyph)
	}
	batch_push(&renderer.batch, instance)
}
