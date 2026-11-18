package renderer

import "core:math"
import "core:slice"
import "core:strings"

PREVIEW_MAX_PX :: 512
PREVIEW_PAGE_SIZE :: 2048
PREVIEW_MAX_PAGES :: 6
PREVIEW_BUDGET_MS :: 6
PREVIEW_BATCH_MAX :: 32 << 10
PREVIEW_BUCKETS :: [?]f32{32, 45, 64, 90, 128, 181, 256, 362, 512}
PREVIEW_BASE :: f32(64)
PREVIEW_BASE_PAGES :: 3

Preview :: struct {
	page:       i32,
	page_gen:   u32,
	frame_gen:  u32,
	x, y, w, h: i32,
	scale:      f32,
	bucket:     f32,
	loads:      u64,
	incomplete: bool,
	retry:      bool,
	carried:    bool,
}

Preview_Draw :: struct {
	page:         int,
	first, count: int,
}

Want :: struct {
	key:       string,
	near, mid: f32,
}

Previews :: struct {
	using shelf: Shelf_Pages,
	entries:     map[u64]Preview,
	base:        map[u64]Preview,
	batch:       Batch,
	draws:       [dynamic]Preview_Draw,
	cleared:     [dynamic]u32,
	spent:       f64,
	off:         bool,
	wanted:      [dynamic]Want,
}

previews_init :: proc(p: ^Previews) {
	a := context.allocator
	shelf_pages_init(&p.shelf, PREVIEW_MAX_PAGES, PREVIEW_PAGE_SIZE, TEX_RGBA8, false, a)
	p.entries = make(map[u64]Preview, 256, a)
	p.base = make(map[u64]Preview, 256, a)
	batch_init(&p.batch, a)
	p.draws = make([dynamic]Preview_Draw, 0, 64, a)
	p.cleared = make([dynamic]u32, 0, PREVIEW_MAX_PAGES, a)
	p.wanted = make([dynamic]Want, 0, 64, a)
}

previews_begin_frame :: proc(p: ^Previews) {
	p.spent = 0
	for w in p.wanted do delete(w.key, st.alloc)
	clear(&p.wanted)
	previews_strip()

	if len(p.entries) <= 2 * len(st.frames) + 64 do return

	live := make(map[u64]struct{}, len(st.frames), context.temp_allocator)
	for &fr in st.frames do live[fr.uid] = {}

	stale := make([dynamic]u64, 0, len(p.entries), context.temp_allocator)
	for uid in p.entries do if uid not_in live do append(&stale, uid)
	for uid in stale do delete_key(&p.entries, uid)
	clear(&stale)
	for uid in p.base do if uid not_in live do append(&stale, uid)
	for uid in stale do delete_key(&p.base, uid)
}

preview_room :: proc(p: ^Previews) -> bool {
	return p.spent < PREVIEW_BUDGET_MS && len(p.batch.instances) < PREVIEW_BATCH_MAX
}

preview_bucket :: proc(px: f32) -> f32 {
	for b in PREVIEW_BUCKETS do if px <= b do return b
	return PREVIEW_MAX_PX
}

preview_carry :: proc(from, to: u64) {
	p := &st.preview
	if e, ok := p.entries[from]; ok {
		e.carried = true
		p.entries[to] = e
	}
	if e, ok := p.base[from]; ok {
		e.carried = true
		p.base[to] = e
	}
}

@(private = "file")
preview_entry :: proc(fr: ^Frame) -> (e: Preview, usable: bool) {
	p := &st.preview
	if e, usable = entry_usable(fr, p.entries); usable do return
	return entry_usable(fr, p.base)
}

@(private = "file")
entry_usable :: proc(fr: ^Frame, m: map[u64]Preview) -> (e: Preview, usable: bool) {
	p := &st.preview
	has: bool
	e, has = m[fr.uid]
	if !has || (e.frame_gen != fr.gen && !e.carried) do return e, false
	return e, int(e.page) < len(p.pages) && p.pages[e.page].gen == e.page_gen
}

@(private = "file")
push_placeholder :: proc(fr: ^Frame, rb: Rect) {
	batch_push(
		&st.batch,
		Instance {
			rect = {rb.x, rb.y, rb.w, rb.h},
			clip = NO_CLIP,
			color0 = fr.nodes[0].fill,
			params = {1, 0, 0, 1},
			meta = {u8(Instance_Kind.Rect), u8(Instance_Fill.Solid), 0, 0},
		},
	)
}

@(private = "file")
push_preview :: proc(fr: ^Frame, rb: Rect, e: Preview) {
	page := &st.preview.pages[e.page]
	page.last_frame = st.frame_index
	b := fr.nodes[0].bounds
	inv := 1.0 / f32(PREVIEW_PAGE_SIZE)
	x, y := f32(e.x), f32(e.y)
	slot := batch_slot(&st.batch, page.texture)
	batch_push(
		&st.batch,
		Instance {
			rect = {rb.x, rb.y, rb.w, rb.h},
			clip = NO_CLIP,
			uv = {x * inv, y * inv, (x + b.w * e.scale) * inv, (y + b.h * e.scale) * inv},
			params = {1, 0, 0, 1},
			meta = {u8(Instance_Kind.Rect), u8(Instance_Fill.Image), slot, 0},
		},
	)
}

preview_draw :: proc(fr: ^Frame, rb: Rect) -> bool {
	if fr.stub {
		stub_draw(fr, rb)
		return true
	}

	p := &st.preview
	long := max(rb.w, rb.h)
	if p.off || long > PREVIEW_MAX_PX do return false
	if len(fr.nodes) == 1 do return false
	if len(morphs) > 0 && morph_of(frame_id(fr)) != nil do return false

	b := fr.nodes[0].bounds
	if b.w <= 0 || b.h <= 0 do return false

	bucket := preview_bucket(long)
	e, usable := preview_entry(fr)
	fresh := usable && !e.carried && e.bucket == bucket && !(e.incomplete && (e.retry || e.loads != st.loads))

	if !fresh && !(usable && st.zooming) {
		if preview_room(p) {
			if r, ok := preview_render(fr, bucket); ok {
				e, usable, fresh = r, true, true
			}
		}
	}

	if !fresh do st.more_frames = true
	if !usable {
		if preview_room(p) do return false
		push_placeholder(fr, rb)
		return true
	}

	if fresh && fr.lazy && !e.retry do fr.strip = true
	push_preview(fr, rb, e)
	return true
}

@(private = "file")
stub_draw :: proc(fr: ^Frame, rb: Rect) {
	e, usable := preview_entry(fr)
	long := max(rb.w, rb.h)
	bucket := preview_bucket(long)
	stale := bucket > e.bucket || bucket * 2 <= e.bucket || (e.incomplete && e.loads != st.loads)
	if !usable || long > PREVIEW_MAX_PX || (!st.zooming && stale) {
		want_frame(fr, rb)
	}

	if usable {
		push_preview(fr, rb, e)
	} else {
		push_placeholder(fr, rb)
	}
}

@(private = "file")
want_frame :: proc(fr: ^Frame, rb: Rect) {
	cx, cy := st.css_w * st.dpr / 2, st.css_h * st.dpr / 2
	dx := max(rb.x - cx, cx - (rb.x + rb.w), 0)
	dy := max(rb.y - cy, cy - (rb.y + rb.h), 0)
	mx, my := rb.x + rb.w / 2 - cx, rb.y + rb.h / 2 - cy
	append(&st.preview.wanted, Want{strings.clone(frame_id(fr), st.alloc), dx * dx + dy * dy, mx * mx + my * my})
	st.more_frames = true
}

take_wanted :: proc(allocator := context.allocator) -> []string {
	p := &st.preview
	slice.sort_by(p.wanted[:], proc(a, b: Want) -> bool {return a.near < b.near || a.near == b.near && a.mid < b.mid})
	out := make([]string, len(p.wanted), allocator)
	for w, i in p.wanted {
		out[i] = strings.clone(w.key, allocator)
		delete(w.key, st.alloc)
	}
	clear(&p.wanted)
	return out
}

frame_is_stub :: proc(i: int) -> bool {
	return i >= 0 && i < len(st.frames) && st.frames[i].stub
}

frame_has_kids :: proc(i: int) -> bool {
	if i < 0 || i >= len(st.frames) do return false
	fr := &st.frames[i]
	return fr.stub ? fr.stub_kids : len(fr.nodes) > 1
}

frame_set_lazy :: proc(i: int, lazy: bool) {
	if i < 0 || i >= len(st.frames) do return
	st.frames[i].lazy = lazy
	st.frames[i].strip = false
}

@(private = "file")
stub_make :: proc(n: Node, kids: bool, id, name: string, x, y: f64) -> Frame {
	fr := frame_make(small = true)
	fr.dirty = false
	fr.stub = true
	fr.stub_kids = kids
	fr.x, fr.y = x, y
	append(
		&fr.nodes,
		Node {
			kind = .Box,
			w_mode = .Fixed,
			h_mode = .Fixed,
			w = n.box.w,
			h = n.box.h,
			box = n.box,
			bounds = n.bounds,
			fill = n.fill_kind == .Solid ? n.fill : {},
			fill_kind = n.fill_kind == .Solid ? .Solid : .None,
			opacity = 1,
			end = 1,
			image = -1,
			svg = -1,
			xf = XFORM_IDENTITY,
		},
	)
	fr.nodes[0].id = str_put(&fr, id)
	fr.name = str_put(&fr, name)
	return fr
}

put_stub :: proc(n: Node, kids: bool, root: Frame_Root) -> bool {
	if n.bounds.w <= 0 || n.bounds.h <= 0 do return false
	install_frame(stub_make(n, kids, root.id, root.name, root.x, root.y))
	return true
}

put_card :: proc(w, h: f32, fill: Color, root: Frame_Root) -> bool {
	n: Node
	n.box = {0, 0, w, h}
	n.bounds = n.box
	n.fill = fill
	n.fill_kind = .Solid
	return put_stub(n, true, root)
}

@(private = "file")
previews_strip :: proc() {
	for i in 0 ..< len(st.frames) {
		fr := &st.frames[i]
		if !fr.strip do continue
		fr.strip = false
		if !fr.lazy || fr.stub || fr.dirty do continue
		e, usable := preview_entry(fr)
		if !usable || e.carried || e.retry do continue

		s := stub_make(fr.nodes[0], len(fr.nodes) > 1, frame_id(fr), str_get(fr, fr.name), fr.x, fr.y)
		s.uid, s.gen, s.raised = fr.uid, fr.gen, fr.raised
		install_frame(s)
	}
}

@(private = "file")
preview_render :: proc(fr: ^Frame, bucket: f32) -> (e: Preview, ok: bool) {
	p := &st.preview
	b := fr.nodes[0].bounds
	s := bucket / max(b.w, b.h)
	pw, ph := i32(math.ceil(b.w * s)), i32(math.ceil(b.h * s))

	page: int
	x, y: i32
	base := bucket <= PREVIEW_BASE
	page, x, y = shelf_alloc(
		&p.shelf,
		pw + 2,
		ph + 2,
		base ? 0 : PREVIEW_BASE_PAGES,
		base ? PREVIEW_BASE_PAGES : -1,
	) or_return
	p.pages[page].last_frame = st.frame_index
	for len(p.cleared) < len(p.pages) do append(&p.cleared, 0)

	t0 := host_now()
	cx, cy := f32(x + 1), f32(y + 1)
	t := Xform {
		ox      = cx - b.x * s,
		oy      = cy - b.y * s,
		scale   = s,
		scale_y = s,
	}
	cell := Rect{cx, cy, f32(pw), f32(ph)}

	more, unready := st.more_frames, st.unready
	st.more_frames = false

	saved := st.batch
	st.batch = p.batch
	first := len(st.batch.cmds)
	st.batch.cur = {
		first = len(st.batch.instances),
	}
	draw_frame(fr, t, cell, clip = {cell.x, cell.y, cell.w, cell.h})
	batch_close(&st.batch)
	p.batch = st.batch
	st.batch = saved

	append(&p.draws, Preview_Draw{page, first, len(p.batch.cmds) - first})

	budget := st.more_frames
	st.more_frames = more || budget
	p.spent += (host_now() - t0)

	e = Preview {
		page       = i32(page),
		page_gen   = p.pages[page].gen,
		frame_gen  = fr.gen,
		x          = i32(cx),
		y          = i32(cy),
		w          = pw,
		h          = ph,
		scale      = s,
		bucket     = bucket,
		loads      = st.loads,
		incomplete = budget || st.unready != unready || fr.text_pending,
		retry      = budget,
	}
	p.entries[fr.uid] = e
	if base {
		p.base[fr.uid] = e
	} else if _, has := entry_usable(fr, p.base); !has && !e.incomplete && preview_room(p) {
		preview_render(fr, PREVIEW_BASE)
		p.entries[fr.uid] = e
	}
	return e, true
}

previews_flush :: proc() {
	p := &st.preview
	if len(p.draws) == 0 do return

	gpu_preview_upload(raw_data(p.batch.instances), len(p.batch.instances) * size_of(Instance))

	for page in 0 ..< len(p.pages) {
		started := false
		for d in p.draws {
			if d.page != page do continue
			if !started {
				pg := &p.pages[page]
				gpu_preview_begin(pg.texture, p.cleared[page] != pg.gen + 1)
				p.cleared[page] = pg.gen + 1
				started = true
			}
			for &cmd in p.batch.cmds[d.first:][:d.count] {
				gpu_draw(i32(cmd.first), i32(cmd.count), &cmd.textures[0], i32(cmd.used))
			}
		}
		if started do gpu_pass_end()
	}

	st.stats.instances += u32(len(p.batch.instances))
	batch_begin(&p.batch)
	clear(&p.draws)
}
