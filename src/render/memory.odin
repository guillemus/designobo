package renderer

import "app:prof"
import "core:mem/virtual"
import "libs:dui"

Mem_Line :: struct {
	area:  string,
	name:  string,
	bytes: int,
	count: int,
}

arena_committed :: proc(virtual_arena: ^virtual.Arena) -> int {
	committed := 0
	for block := virtual_arena.curr_block; block != nil; block = block.prev {
		committed += int(block.committed)
	}

	return committed
}

memory_report :: proc(out: ^[dynamic]Mem_Line) {
	texture_bytes :: proc(handle: u32, with_mips := false) -> int {
		if texture_of(handle) == nil do return 0

		gpu_texture := host.gpu.textures[handle]
		bytes_per_pixel := 4
		if gpu_texture.format == TEX_R8 do bytes_per_pixel = 1

		size := int(gpu_texture.w) * int(gpu_texture.h) * bytes_per_pixel
		if with_mips do return size * 4 / 3

		return size
	}

	seen := make(map[u32]bool, context.temp_allocator)
	report_shelf :: proc(
		out: ^[dynamic]Mem_Line,
		seen: ^map[u32]bool,
		name: string,
		shelf: ^Shelf_Pages,
	) {
		shelf_bytes := 0
		for page in shelf.pages {
			shelf_bytes += texture_bytes(page.texture)
			seen[page.texture] = true
		}

		append(out, Mem_Line{"gpu", name, shelf_bytes, len(shelf.pages)})
	}

	gpu_first_line := len(out)
	gpu := host.gpu
	append(out, Mem_Line{"gpu", "render target", texture_bytes(host.own_target), 1})
	seen[host.own_target] = true
	append(out, Mem_Line{"gpu", "scene instances", host.scene.capacity, 1})
	instance_bytes, upload_bytes := dui.stream_buffer_bytes(gpu)
	append(out, Mem_Line{"gpu", "pass instances", instance_bytes, 1})
	storage_bytes := host.storage[0].capacity + host.storage[1].capacity
	append(out, Mem_Line{"gpu", "curve storage", storage_bytes, 2})
	append(out, Mem_Line{"gpu", "upload buffers", upload_bytes, 1})

	live_bytes, live_entries := live_memory()
	bake_bytes := 0
	bake_count := 0
	for &entry in state.lives.entries {
		bake_bytes += entry.bake.bytes
		bake_count += len(entry.bake.blurs)
		for blur in entry.bake.blurs do seen[blur.texture] = true
		if entry.bake.base.texture != 0 {
			bake_count += 1
			seen[entry.bake.base.texture] = true
		}
		if entry.bake.shadows.texture != 0 {
			bake_count += 1
			seen[entry.bake.shadows.texture] = true
		}
	}
	append(out, Mem_Line{"gpu", "live screen instances", live_bytes - bake_bytes, live_entries})
	append(out, Mem_Line{"gpu", "baked blurs", bake_bytes, bake_count})
	append(out, Mem_Line{"gpu", "bake target", texture_bytes(state.bakes.target), 1})
	seen[state.bakes.target] = true

	report_shelf(out, &seen, "glyph atlas", &state.atlas.shelf)
	report_shelf(out, &seen, "color glyph atlas", &state.color_atlas.shelf)
	report_shelf(out, &seen, "svg atlas", &state.svg_cache.shelf)

	for tier in Tier {
		tier_pages := state.preview.tiers[tier].pages
		tier_bytes := 0
		for page in tier_pages {
			tier_bytes += texture_bytes(page.texture)
			seen[page.texture] = true
		}

		tier_name := "frame previews detail"
		if tier == .Base do tier_name = "frame previews base"
		append(out, Mem_Line{"gpu", tier_name, tier_bytes, len(tier_pages)})
	}
	append(out, Mem_Line{"gpu", "preview instances", host.previews.capacity, 1})

	svg_bytes := 0
	svg_count := 0
	for _, entry in state.svg_cache.entries {
		if entry.page >= 0 || seen[entry.texture] {
			continue
		}

		svg_bytes += texture_bytes(entry.texture)
		svg_count += 1
		seen[entry.texture] = true
	}
	append(out, Mem_Line{"gpu", "svg textures", svg_bytes, svg_count})

	image_bytes := 0
	image_count := 0
	for image in state.images.list {
		if image.texture == 0 || seen[image.texture] {
			continue
		}

		image_bytes += texture_bytes(image.texture, true)
		image_count += 1
		seen[image.texture] = true
	}
	append(out, Mem_Line{"gpu", "images with mips", image_bytes, image_count})

	append(out, Mem_Line{"gpu", "gradient ramps", texture_bytes(state.ramps.texture), 1})
	seen[state.ramps.texture] = true

	other_bytes := 0
	other_count := 0
	for gpu_texture, handle in gpu.textures {
		if gpu_texture.texture == nil || seen[u32(handle)] {
			continue
		}

		other_bytes += texture_bytes(u32(handle))
		other_count += 1
	}
	append(out, Mem_Line{"gpu", "other textures", other_bytes, other_count})

	gpu_total := 0
	for line in out[gpu_first_line:] {
		gpu_total += line.bytes
	}
	append(out, Mem_Line{"gpu", "total we allocated", gpu_total, 0})
	append(out, Mem_Line{"gpu", "metal device total", prof.gpu_allocated(), 0})

	fields: [16]int
	arena_used := 0
	arena_committed_bytes := 0
	arena_reserved := 0
	for &frame in state.frames {
		fields[0] += cap(frame.nodes) * size_of(Node)
		fields[1] += cap(frame.strings)
		fields[2] += cap(frame.glyphs) * size_of(Glyph)
		fields[3] += cap(frame.lines) * size_of(Text_Line)
		fields[4] += cap(frame.decorations) * size_of(Decoration_Rect)
		fields[5] += cap(frame.spans) * size_of(Span)
		fields[6] += cap(frame.fills) * size_of(Fill_Layer)
		fields[7] += cap(frame.shadows) * size_of(Shadow)
		fields[7] += cap(frame.corners) * size_of(Corners)
		fields[7] += cap(frame.percents) * size_of(Percents)
		fields[8] += cap(frame.transforms) * size_of(Transform_Fn)
		fields[9] += (cap(frame.paint) + cap(frame.paint_pos)) * size_of(u32)
		fields[9] += cap(frame.warps) * size_of(Warp)
		fields[10] += cap(frame.tracks) * size_of(Track) + cap(frame.grid) * size_of(f32)
		fields[11] += len(frame.nodes) * size_of(Node)
		fields[12] += len(frame.glyphs) * size_of(Glyph)
		fields[13] += len(frame.nodes)
		fields[14] += cap(frame.texts) * size_of(Text_Info)
		fields[15] += len(frame.texts)
		fields[10] += cap(frame.grids) * size_of(Grid_Info)
		fields[10] += cap(frame.effects) * size_of(Effect)
		fields[10] += cap(frame.clip_points) * size_of([2]Len)
		if frame.arena != nil {
			arena_used += int(frame.arena.total_used)
			arena_committed_bytes += arena_committed(frame.arena)
			arena_reserved += int(frame.arena.total_reserved)
		}
	}

	frame_count := len(state.frames)
	stub_count := 0
	lazy_count := 0
	for &frame in state.frames {
		if frame.stub {
			stub_count += 1
		}
		if frame.lazy && !frame.stub {
			lazy_count += 1
		}
	}

	append(out, Mem_Line{"frames", "stub frames", 0, stub_count})
	append(out, Mem_Line{"frames", "lazy frames in full", 0, lazy_count})
	append(
		out,
		Mem_Line{"frames", "other frames in full", 0, frame_count - stub_count - lazy_count},
	)
	append(out, Mem_Line{"frames", "nodes (cap)", fields[0], fields[13]})
	append(out, Mem_Line{"frames", "nodes (len)", fields[11], fields[13]})
	append(out, Mem_Line{"frames", "texts", fields[14], fields[15]})
	append(out, Mem_Line{"frames", "strings", fields[1], frame_count})
	append(out, Mem_Line{"frames", "glyphs (cap)", fields[2], 0})
	append(out, Mem_Line{"frames", "glyphs (len)", fields[12], fields[12] / size_of(Glyph)})
	append(out, Mem_Line{"frames", "lines", fields[3], 0})
	append(out, Mem_Line{"frames", "decos", fields[4], 0})
	append(out, Mem_Line{"frames", "spans", fields[5], 0})
	append(out, Mem_Line{"frames", "fills", fields[6], 0})
	append(out, Mem_Line{"frames", "shadows", fields[7], 0})
	append(out, Mem_Line{"frames", "transforms", fields[8], 0})
	append(out, Mem_Line{"frames", "paint order", fields[9], 0})
	append(out, Mem_Line{"frames", "grid", fields[10], 0})

	live_array_bytes := 0
	for field_bytes in fields[:11] {
		live_array_bytes += field_bytes
	}
	live_array_bytes += fields[14]

	append(out, Mem_Line{"frames", "arrays live (cap)", live_array_bytes, frame_count})
	append(out, Mem_Line{"frames", "arena used", arena_used, frame_count})
	append(out, Mem_Line{"frames", "arena committed", arena_committed_bytes, frame_count})
	append(out, Mem_Line{"frames", "arena reserved", arena_reserved, frame_count})

	batch_instance_bytes := cap(state.batch.instances) * size_of(Instance)
	append(
		out,
		Mem_Line{"renderer", "batch instances", batch_instance_bytes, len(state.batch.instances)},
	)

	cached_instance_bytes := cap(state.cache.batch.instances) * size_of(Instance)
	append(
		out,
		Mem_Line {
			"renderer",
			"cached scene instances",
			cached_instance_bytes,
			len(state.cache.batch.instances),
		},
	)

	append(out, Mem_Line{"renderer", "upload staging", cap(gpu.staging), 0})

	curve_bytes := cap(state.glyph_store.curves) * size_of([4]f32)
	band_bytes := cap(state.glyph_store.bands) * size_of(u32)
	append(
		out,
		Mem_Line {
			"renderer",
			"glyph curves + bands",
			curve_bytes + band_bytes,
			len(state.glyph_store.glyphs),
		},
	)

	mirror_bytes := 0
	for page in state.atlas.pages {
		mirror_bytes += len(page.data)
	}
	for page in state.color_atlas.pages {
		mirror_bytes += len(page.data)
	}
	for page in state.svg_cache.pages {
		mirror_bytes += len(page.data)
	}
	append(out, Mem_Line{"renderer", "atlas cpu mirrors", mirror_bytes, 0})

	shaped_pool_bytes := cap(state.shaper.pool) * size_of(Shaped_Glyph)
	append(
		out,
		Mem_Line{"renderer", "shaped glyph pool", shaped_pool_bytes, len(state.shaper.cache)},
	)

	node_id_entry_size := size_of(string) + size_of(Node_Ref) + 8
	node_id_bytes := ids_cap(&state.node_ids) * node_id_entry_size
	append(out, Mem_Line{"renderer", "node ids", node_id_bytes, ids_len(&state.node_ids)})
}
