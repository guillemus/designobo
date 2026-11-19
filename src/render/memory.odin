package renderer

import "base:intrinsics"
import "core:mem/virtual"

foreign import metal "system:Metal.framework"

@(objc_class = "NSObject")
@(private = "file")
Mtl_Device :: struct {
	using _: intrinsics.objc_object,
}

@(private = "file")
foreign metal {
	MTLCreateSystemDefaultDevice :: proc() -> ^Mtl_Device ---
}

Mem_Line :: struct {
	area:  string,
	name:  string,
	bytes: int,
	count: int,
}

arena_committed :: proc(a: ^virtual.Arena) -> int {
	n := 0
	for b := a.curr_block; b != nil; b = b.prev do n += int(b.committed)
	return n
}

gpu_allocated :: proc() -> int {
	dev := MTLCreateSystemDefaultDevice()
	if dev == nil do return 0
	defer intrinsics.objc_send(nil, dev, "release")
	return int(intrinsics.objc_send(uint, dev, "currentAllocatedSize"))
}

memory_report :: proc(out: ^[dynamic]Mem_Line) {
	tex_bytes :: proc(h: u32, mips := false) -> int {
		if h == 0 || int(h) >= len(host.textures) || host.textures[h].tex == nil do return 0
		t := host.textures[h]
		n := int(t.w) * int(t.h) * (t.format == TEX_RGBA8 ? 4 : 1)
		return mips ? n * 4 / 3 : n
	}

	seen := make(map[u32]bool, context.temp_allocator)
	pages :: proc(out: ^[dynamic]Mem_Line, seen: ^map[u32]bool, name: string, sp: ^Shelf_Pages) {
		n := 0
		for p in sp.pages {
			n += tex_bytes(p.texture)
			seen[p.texture] = true
		}
		append(out, Mem_Line{"gpu", name, n, len(sp.pages)})
	}

	gpu := len(out)
	append(out, Mem_Line{"gpu", "render target", int(host.target_w) * int(host.target_h) * 4, 1})
	append(out, Mem_Line{"gpu", "scene instances", host.scene_cap, 1})
	append(out, Mem_Line{"gpu", "pass instances", host.instances_cap, 1})
	append(out, Mem_Line{"gpu", "atlas pass instances", host.atlas_cap, 1})
	append(out, Mem_Line{"gpu", "curve storage", host.storage_cap[0] + host.storage_cap[1], 2})
	append(out, Mem_Line{"gpu", "upload transfer", host.transfer_cap, 1})
	append(out, Mem_Line{"gpu", "direct upload transfer", host.direct != nil ? host.direct_cap : 0, host.direct != nil ? 1 : 0})
	live_bytes, live_entries := live_memory()
	append(out, Mem_Line{"gpu", "live screen instances", live_bytes, live_entries})
	pages(out, &seen, "glyph atlas", &st.atlas.shelf)
	pages(out, &seen, "color glyph atlas", &st.color_atlas.shelf)
	pages(out, &seen, "svg atlas", &st.svg_cache.shelf)
	for tier in Tier {
		n := 0
		for pg in st.preview.tiers[tier].pages {
			n += tex_bytes(pg.texture)
			seen[pg.texture] = true
		}
		append(
			out,
			Mem_Line {
				"gpu",
				tier == .Base ? "frame previews base" : "frame previews detail",
				n,
				len(st.preview.tiers[tier].pages),
			},
		)
	}
	append(out, Mem_Line{"gpu", "preview instances", host.preview_cap, 1})

	big, bigs := 0, 0
	for _, e in st.svg_cache.entries do if e.page < 0 && !seen[e.texture] {
		big += tex_bytes(e.texture)
		bigs += 1
		seen[e.texture] = true
	}
	append(out, Mem_Line{"gpu", "svg textures", big, bigs})

	imgs, nimg := 0, 0
	for im in st.images do if im.texture != 0 && !seen[im.texture] {
		imgs += tex_bytes(im.texture, true)
		nimg += 1
		seen[im.texture] = true
	}
	append(out, Mem_Line{"gpu", "images with mips", imgs, nimg})

	append(out, Mem_Line{"gpu", "gradient ramps", tex_bytes(st.ramps.texture), 1})
	seen[st.ramps.texture] = true

	other, nother := 0, 0
	for t, h in host.textures do if t.tex != nil && !seen[u32(h)] {
		other += tex_bytes(u32(h))
		nother += 1
	}
	append(out, Mem_Line{"gpu", "other textures", other, nother})

	ours := 0
	for l in out[gpu:] do ours += l.bytes
	append(out, Mem_Line{"gpu", "total we allocated", ours, 0})
	append(out, Mem_Line{"gpu", "metal device total", gpu_allocated(), 0})

	fields: [16]int
	used, committed, reserved := 0, 0, 0
	for &fr in st.frames {
		fields[0] += cap(fr.nodes) * size_of(Node)
		fields[1] += cap(fr.strings)
		fields[2] += cap(fr.glyphs) * size_of(Glyph)
		fields[3] += cap(fr.lines) * size_of(Text_Line)
		fields[4] += cap(fr.decos) * size_of(Deco)
		fields[5] += cap(fr.spans) * size_of(Span)
		fields[6] += cap(fr.gradients) * size_of(Gradient)
		fields[7] += cap(fr.shadows) * size_of(Shadow)
		fields[8] += cap(fr.transforms) * size_of(Transform_Fn)
		fields[9] += (cap(fr.paint) + cap(fr.paint_pos)) * size_of(u32)
		fields[10] += cap(fr.tracks) * size_of(Track) + cap(fr.grid) * size_of(f32)
		fields[11] += len(fr.nodes) * size_of(Node)
		fields[12] += len(fr.glyphs) * size_of(Glyph)
		fields[13] += len(fr.nodes)
		fields[14] += cap(fr.texts) * size_of(Text_Info)
		fields[15] += len(fr.texts)
		fields[10] += cap(fr.grids) * size_of(Grid_Info)
		if fr.arena != nil {
			used += int(fr.arena.total_used)
			committed += arena_committed(fr.arena)
			reserved += int(fr.arena.total_reserved)
		}
	}
	n := len(st.frames)
	stubs, lazy := 0, 0
	for &fr in st.frames {
		if fr.stub do stubs += 1
		if fr.lazy && !fr.stub do lazy += 1
	}
	append(out, Mem_Line{"frames", "stub frames", 0, stubs})
	append(out, Mem_Line{"frames", "lazy frames in full", 0, lazy})
	append(out, Mem_Line{"frames", "other frames in full", 0, n - stubs - lazy})
	append(out, Mem_Line{"frames", "nodes (cap)", fields[0], fields[13]})
	append(out, Mem_Line{"frames", "nodes (len)", fields[11], fields[13]})
	append(out, Mem_Line{"frames", "texts", fields[14], fields[15]})
	append(out, Mem_Line{"frames", "strings", fields[1], n})
	append(out, Mem_Line{"frames", "glyphs (cap)", fields[2], 0})
	append(out, Mem_Line{"frames", "glyphs (len)", fields[12], fields[12] / size_of(Glyph)})
	append(out, Mem_Line{"frames", "lines", fields[3], 0})
	append(out, Mem_Line{"frames", "decos", fields[4], 0})
	append(out, Mem_Line{"frames", "spans", fields[5], 0})
	append(out, Mem_Line{"frames", "gradients", fields[6], 0})
	append(out, Mem_Line{"frames", "shadows", fields[7], 0})
	append(out, Mem_Line{"frames", "transforms", fields[8], 0})
	append(out, Mem_Line{"frames", "paint order", fields[9], 0})
	append(out, Mem_Line{"frames", "grid", fields[10], 0})
	live := 0
	for v in fields[:11] do live += v
	live += fields[14]
	append(out, Mem_Line{"frames", "arrays live (cap)", live, n})
	append(out, Mem_Line{"frames", "arena used", used, n})
	append(out, Mem_Line{"frames", "arena committed", committed, n})
	append(out, Mem_Line{"frames", "arena reserved", reserved, n})

	append(
		out,
		Mem_Line{"renderer", "batch instances", cap(st.batch.instances) * size_of(Instance), len(st.batch.instances)},
	)
	append(
		out,
		Mem_Line {
			"renderer",
			"cached scene instances",
			cap(st.cache.batch.instances) * size_of(Instance),
			len(st.cache.batch.instances),
		},
	)
	append(out, Mem_Line{"renderer", "upload staging", cap(host.staging), 0})
	append(
		out,
		Mem_Line {
			"renderer",
			"glyph curves + bands",
			cap(st.glyph_store.curves) * size_of([4]f32) + cap(st.glyph_store.bands) * size_of(u32),
			len(st.glyph_store.glyphs),
		},
	)
	mirror := 0
	for p in st.atlas.pages do mirror += len(p.data)
	for p in st.color_atlas.pages do mirror += len(p.data)
	for p in st.svg_cache.pages do mirror += len(p.data)
	append(out, Mem_Line{"renderer", "atlas cpu mirrors", mirror, 0})
	append(
		out,
		Mem_Line{"renderer", "shaped glyph pool", cap(st.shaper.pool) * size_of(Shaped_Glyph), len(st.shaper.cache)},
	)
	append(
		out,
		Mem_Line {
			"renderer",
			"node ids",
			ids_cap(&st.node_ids) * (size_of(string) + size_of(Node_Ref) + 8),
			ids_len(&st.node_ids),
		},
	)
}
