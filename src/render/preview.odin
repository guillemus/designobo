package renderer

import "../prof"
import "base:runtime"
import "core:math"
import "core:slice"
import "core:strings"

PREVIEW_MAX_PX :: 512
PREVIEW_PAGE_SIZE :: 2048
PREVIEW_BASE_PAGES :: 4
PREVIEW_DETAIL_PAGES :: 6
PREVIEW_BATCH_MAX :: 32 << 10
PREVIEW_BUCKETS :: [?]f32{32, 45, 64, 90, 128, 181, 256, 362, 512}
PREVIEW_BASE_SIZES :: [?]f32{64, 45, 32}
PREVIEW_BASE_FILL :: 0.8
PREVIEW_SLOT_WASTE :: 2
VERSION_FRESH :: u64(1) << 63

Tier :: enum u8 {
	Base,
	Detail,
}

Pic :: struct {
	page:       i32,
	x, y:       i32,
	w, h:       i32,
	scale:      f32,
	bucket:     f32,
	version:    u64,
	loads:      u64,
	used:       u64,
	incomplete: bool,
	retry:      bool,
}

NO_PIC :: Pic {
	page = -1,
}

Fail_Kind :: enum u8 {
	None,
	Incomplete,
	Room,
}

Pic_Fail :: struct {
	kind:    Fail_Kind,
	version: u64,
	bucket:  f32,
	loads:   u64,
	freed:   u64,
}

Screen_Pics :: struct {
	key:     string,
	entry:   i32,
	live:    bool,
	shown:   bool,
	seen:    bool,
	left:    u64,
	pic_ms:  f32,
	live_ms: f32,
	need:    f32,
	pics:    [Tier]Pic,
	fail:    [Tier]Pic_Fail,
}

Pic_Shelf :: struct {
	y, h:   i32,
	slot_w: i32,
	used:   i32,
	owners: [dynamic]i32,
}

Pic_Page :: struct {
	texture: u32,
	shelves: [dynamic]Pic_Shelf,
	top:     i32,
	fresh:   bool,
}

Pic_Tier :: struct {
	pages:     [dynamic]Pic_Page,
	max_pages: int,
	freed:     u64,
	cands:     [dynamic]Pic_Cand,
	exhausted: bool,
}

Pic_Cand :: struct {
	screen: i32,
	page:   i32,
	y:      i32,
	rank:   u64,
}

Preview_Draw :: struct {
	tier:         Tier,
	page:         int,
	first, count: int,
	fill:         bool,
}

Want :: struct {
	key:       string,
	near, mid: f32,
}

Previews :: struct {
	tiers:      [Tier]Pic_Tier,
	screens:    [dynamic]Screen_Pics,
	screen_ids: map[string]i32,
	free_ids:   [dynamic]i32,
	batch:      Batch,
	draws:      [dynamic]Preview_Draw,
	off:        bool,
	wanted:     [dynamic]Want,
	base_px:    f32,
	plan_dirty: bool,
	build:      u64,
	prev_build: u64,
	versions:   u64,
	room_short: bool,
	denied:     int,
}

@(private = "file")
Pic_Want :: struct {
	i:  int,
	d:  f32,
	rb: Rect,
}

previews_init :: proc(p: ^Previews) {
	a := context.allocator
	p.tiers[.Base] = {
		pages     = make([dynamic]Pic_Page, 0, PREVIEW_BASE_PAGES, a),
		max_pages = PREVIEW_BASE_PAGES,
		cands     = make([dynamic]Pic_Cand, 0, 256, a),
	}
	p.tiers[.Detail] = {
		pages     = make([dynamic]Pic_Page, 0, PREVIEW_DETAIL_PAGES, a),
		max_pages = PREVIEW_DETAIL_PAGES,
		cands     = make([dynamic]Pic_Cand, 0, 256, a),
	}
	p.screens = make([dynamic]Screen_Pics, 0, 256, a)
	p.screen_ids = make(map[string]i32, 256, a)
	p.free_ids = make([dynamic]i32, 0, 64, a)
	batch_init(&p.batch, a)
	p.draws = make([dynamic]Preview_Draw, 0, 64, a)
	p.wanted = make([dynamic]Want, 0, 64, a)
	p.base_px = PREVIEW_BASE_SIZES[0]
}

fresh_version :: proc() -> u64 {
	st.preview.versions += 1
	return VERSION_FRESH | st.preview.versions
}

screen_attach :: proc(key: string) -> i32 {
	p := &st.preview
	if id, ok := p.screen_ids[key]; ok {
		s := &p.screens[id]
		if !s.live do p.plan_dirty = true
		s.live = true
		return id
	}

	id: i32
	if n := len(p.free_ids); n > 0 {
		id = p.free_ids[n - 1]
		pop(&p.free_ids)
	} else {
		append(&p.screens, Screen_Pics{})
		id = i32(len(p.screens) - 1)
	}
	k := strings.clone(key, st.alloc)
	p.screens[id] = Screen_Pics {
		key = k,
		live = true,
		pics = {.Base = NO_PIC, .Detail = NO_PIC},
	}
	p.screen_ids[k] = id
	p.plan_dirty = true
	return id
}

screen_detach :: proc(id: i32) {
	p := &st.preview
	if id < 0 || int(id) >= len(p.screens) do return
	s := &p.screens[id]
	if !s.live do return
	s.live = false
	s.left = st.frame_index
	p.plan_dirty = true
	if s.pics[.Base].page < 0 && s.pics[.Detail].page < 0 do screen_forget(id)
}

@(private = "file")
screen_forget :: proc(id: i32) {
	p := &st.preview
	s := &p.screens[id]
	live_free(s.entry)
	delete_key(&p.screen_ids, s.key)
	delete(s.key, st.alloc)
	s^ = {}
	append(&p.free_ids, id)
}

@(private = "file")
screen_of :: proc(fr: ^Frame) -> ^Screen_Pics {
	return &st.preview.screens[fr.pic]
}

previews_begin_frame :: proc(p: ^Previews) {
	for w in p.wanted do delete(w.key, st.alloc)
	clear(&p.wanted)
	previews_strip()
	if p.plan_dirty do preview_plan()
}

previews_build_begin :: proc() {
	p := &st.preview
	p.prev_build = p.build
	p.build = st.frame_index
	p.room_short = false
	for &t in p.tiers {
		t.exhausted = false
	}
}

previews_build_end :: proc() {
	p := &st.preview
	if !p.room_short do return
	t := &p.tiers[.Detail]
	for &pg, pi in t.pages {
		for &sh in pg.shelves {
			for o in sh.owners {
				if o < 0 do continue
				s := &p.screens[o]
				pic := &s.pics[.Detail]
				if pic.page == i32(pi) && pic.used < p.build && pic.used >= p.prev_build && s.pics[.Base].page >= 0 {
					st.more_frames = true
					return
				}
			}
		}
	}
}

@(private = "file")
preview_plan :: proc() {
	p := &st.preview
	p.plan_dirty = false
	budget := f64(PREVIEW_BASE_PAGES) * f64(PREVIEW_PAGE_SIZE * PREVIEW_PAGE_SIZE) * PREVIEW_BASE_FILL
	for b in PREVIEW_BASE_SIZES {
		p.base_px = b
		area: f64
		for &fr in st.frames {
			r := fr.nodes[0].bounds
			if r.w <= 0 || r.h <= 0 do continue
			pw, ph := pic_size(r, b)
			area += f64(slot_dim(pw + 2)) * f64(slot_dim(ph + 2))
		}
		if area <= budget do break
	}
}

@(private = "file")
pic_size :: proc(b: Rect, bucket: f32) -> (w, h: i32) {
	s := bucket / max(b.w, b.h)
	return i32(math.ceil(b.w * s)), i32(math.ceil(b.h * s))
}

@(private = "file")
slot_dim :: proc(n: i32) -> i32 {
	q: i32 = n <= 128 ? 4 : n <= 256 ? 8 : 16
	return (n + q - 1) / q * q
}

preview_room :: proc(p: ^Previews, fr: ^Frame) -> bool {
	if len(p.batch.instances) >= PREVIEW_BATCH_MAX do return false
	n := len(p.batch.instances)
	flush := sched_pics_ms(n + 2 * len(fr.nodes)) - sched_pics_ms(n)
	return sched_room_ms(.Picture, max(sched_estimate(.Picture, len(fr.nodes)), screen_cost(fr, false)) + flush)
}

screen_cost :: proc(fr: ^Frame, live: bool) -> f64 {
	if fr.pic < 0 || int(fr.pic) >= len(st.preview.screens) do return 0
	s := &st.preview.screens[fr.pic]
	return f64(live ? s.live_ms : s.pic_ms) * 1.1
}

preview_bucket :: proc(px: f32) -> f32 {
	for b in PREVIEW_BUCKETS do if px <= b do return b
	return PREVIEW_MAX_PX
}

@(private = "file")
pic_fits :: proc(pic: Pic, need: f32) -> bool {
	return pic.bucket >= need && pic.bucket < need * 2
}

@(private = "file")
pic_settled :: proc(pic: Pic) -> bool {
	return !(pic.incomplete && (pic.retry || pic.loads != st.loads))
}

@(private = "file")
pic_sharp :: proc(pic: Pic, fr: ^Frame, need: f32) -> bool {
	return pic.page >= 0 && pic.version == fr.version && pic_fits(pic, need) && pic_settled(pic)
}

@(private = "file")
pic_better :: proc(a, b: Pic, fr: ^Frame, need: f32) -> bool {
	if b.page < 0 do return a.page >= 0
	if a.page < 0 do return false
	if (a.version == fr.version) != (b.version == fr.version) do return a.version == fr.version
	if pic_fits(a, need) != pic_fits(b, need) do return pic_fits(a, need)
	if a.bucket < need || b.bucket < need do return a.bucket > b.bucket
	return a.bucket < b.bucket
}

@(private = "file")
pic_best :: proc(s: ^Screen_Pics, fr: ^Frame, need: f32) -> (Pic, Tier) {
	base, detail := s.pics[.Base], s.pics[.Detail]
	if pic_better(detail, base, fr, need) do return detail, .Detail
	return base, .Base
}

@(private = "file")
base_bucket :: proc(need: f32) -> f32 {
	return min(need, st.preview.base_px)
}

@(private = "file")
base_ok :: proc(s: ^Screen_Pics, fr: ^Frame, need: f32) -> bool {
	pic := s.pics[.Base]
	b := base_bucket(need)
	if pic.page >= 0 && pic.version == fr.version && pic_settled(pic) {
		if need <= st.preview.base_px ? pic_fits(pic, need) : pic.bucket <= st.preview.base_px do return true
	}
	f := s.fail[.Base]
	switch f.kind {
	case .None:
	case .Incomplete:
		return f.version == fr.version && f.bucket == b && f.loads == st.loads
	case .Room:
		return f.freed == st.preview.tiers[.Base].freed
	}
	return false
}

@(private = "file")
detail_ok :: proc(s: ^Screen_Pics, fr: ^Frame, need: f32) -> bool {
	if need <= st.preview.base_px || pic_sharp(s.pics[.Detail], fr, need) do return true
	f := s.fail[.Detail]
	#partial switch f.kind {
	case .Incomplete:
		return f.version == fr.version && f.bucket == need && f.loads == st.loads
	case .Room:
		return st.preview.tiers[.Detail].exhausted
	}
	return false
}

@(private = "file")
push_placeholder :: proc(fr: ^Frame, rb: Rect) {
	probe.kind = .Flat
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
push_pic :: proc(fr: ^Frame, s: ^Screen_Pics, rb: Rect, pic: Pic, tier: Tier) {
	p := &st.preview
	s.pics[tier].used = st.frame_index
	s.shown = true
	s.seen = true
	page := &p.tiers[tier].pages[pic.page]
	b := fr.nodes[0].bounds
	inv := 1.0 / f32(PREVIEW_PAGE_SIZE)
	x, y := f32(pic.x), f32(pic.y)
	slot := batch_slot(&st.batch, page.texture)
	batch_push(
		&st.batch,
		Instance {
			rect = {rb.x, rb.y, rb.w, rb.h},
			clip = NO_CLIP,
			uv = {x * inv, y * inv, (x + b.w * pic.scale) * inv, (y + b.h * pic.scale) * inv},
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
	s := screen_of(fr)
	s.need = preview_bucket(long)
	b := fr.nodes[0].bounds
	if b.w <= 0 || b.h <= 0 do return false
	if p.off || (len(morphs) > 0 && morph_of(frame_id(fr)) != nil) {
		s.shown = true
		return false
	}
	if long > PREVIEW_MAX_PX || len(fr.nodes) == 1 {
		if !st.zooming {
			if !base_ok(s, fr, PREVIEW_MAX_PX * 2) do pic_render(fr, .Base, p.base_px)
			if long > PREVIEW_MAX_PX && !detail_ok(screen_of(fr), fr, PREVIEW_MAX_PX) do pic_render(fr, .Detail, PREVIEW_MAX_PX)
		}
		s = screen_of(fr)
		s.shown = true
		if s.pics[.Detail].page >= 0 do s.pics[.Detail].used = st.frame_index
		return false
	}

	need := preview_bucket(long)
	pic, tier := pic_best(s, fr, need)
	if pic.page >= 0 && st.zooming {
		if !pic_sharp(pic, fr, need) do st.more_frames = true
	} else {
		if !base_ok(s, fr, need) do pic_render(fr, .Base, base_bucket(need))
		s = screen_of(fr)
		if !detail_ok(s, fr, need) do pic_render(fr, .Detail, need)
		s = screen_of(fr)
		pic, tier = pic_best(s, fr, need)
	}

	if pic.page < 0 {
		if s.shown {
			return false
		}
		push_placeholder(fr, rb)
		return true
	}

	sharp := pic_sharp(pic, fr, need)
	if sharp && fr.lazy && base_ok(s, fr, need) do fr.strip = true
	probe.kind = sharp ? .Sharp : .Soft
	push_pic(fr, s, rb, pic, tier)
	return true
}

preview_fallback :: proc(fr: ^Frame, rb: Rect) -> bool {
	s := screen_of(fr)
	need := preview_bucket(max(rb.w, rb.h))
	pic, tier := pic_best(s, fr, need)
	if pic.page < 0 {
		if s.seen || s.entry > 0 do return false
		push_placeholder(fr, rb)
		return true
	}
	probe.kind = .Soft
	push_pic(fr, s, rb, pic, tier)
	return true
}

@(private = "file")
stub_draw :: proc(fr: ^Frame, rb: Rect) {
	s := screen_of(fr)
	long := max(rb.w, rb.h)
	need := preview_bucket(long)
	s.need = need
	pic, tier := pic_best(s, fr, need)
	sharp := pic_sharp(pic, fr, need) && long <= PREVIEW_MAX_PX
	if pic.page < 0 || long > PREVIEW_MAX_PX || (!st.zooming && (!sharp || !base_ok(s, fr, need))) {
		want_frame(fr, rb)
	} else if st.zooming && !sharp {
		st.more_frames = true
	}

	if pic.page >= 0 {
		probe.kind = sharp ? .Sharp : .Soft
		push_pic(fr, s, rb, pic, tier)
	} else {
		push_placeholder(fr, rb)
	}
}

previews_centre_first :: proc(view: Rect) {
	p := &st.preview
	if p.denied == 0 || p.off || len(morphs) > 0 do return
	p.denied = 0
	cx, cy := view.x + view.w / 2, view.y + view.h / 2
	wants := make([dynamic]Pic_Want, 0, 64, context.temp_allocator)
	for &fr, i in st.frames {
		if fr.stub || len(fr.nodes) <= 1 || frame_hidden(&fr) do continue
		rb := xform_rect(frame_xform(&fr), fr.nodes[0].bounds)
		if !rect_overlaps(rb, view) || max(rb.w, rb.h) > PREVIEW_MAX_PX || rb.w < 3 && rb.h < 3 do continue
		dx, dy := rb.x + rb.w / 2 - cx, rb.y + rb.h / 2 - cy
		append(&wants, Pic_Want{i, dx * dx + dy * dy, rb})
	}
	slice.sort_by(wants[:], proc(a, b: Pic_Want) -> bool {return a.d < b.d})
	for w in wants {
		fr := &st.frames[w.i]
		need := preview_bucket(max(w.rb.w, w.rb.h))
		s := screen_of(fr)
		pic, _ := pic_best(s, fr, need)
		if pic.page >= 0 && st.zooming do continue
		if !base_ok(s, fr, need) do pic_render(fr, .Base, base_bucket(need))
		s = screen_of(fr)
		if !detail_ok(s, fr, need) do pic_render(fr, .Detail, need)
		if p.denied > 0 do return
	}
}

probe_pictured :: proc() -> int {
	n := 0
	for &fr in st.frames {
		if !fr.stub {
			n += 1
		} else if s := screen_of(&fr); s.pics[.Base].page >= 0 || s.pics[.Detail].page >= 0 {
			n += 1
		}
	}
	return n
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

take_wanted :: proc(allocator := context.allocator) -> (keys: []string, fresh: bool) {
	p := &st.preview
	fresh = p.build == st.frame_index
	slice.sort_by(p.wanted[:], proc(a, b: Want) -> bool {return a.near < b.near || a.near == b.near && a.mid < b.mid})
	out := make([]string, len(p.wanted), allocator)
	for w, i in p.wanted {
		out[i] = strings.clone(w.key, allocator)
		delete(w.key, st.alloc)
	}
	clear(&p.wanted)
	return out, fresh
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
stub_make :: proc(n: Node, kids: bool, id, name: string, x, y: f64, version: u64) -> Frame {
	alloc := runtime.heap_allocator()
	fr: Frame
	fr.heap = true
	fr.nodes = make([dynamic]Node, 0, 1, alloc)
	fr.strings = make([dynamic]u8, 0, len(id) + len(name), alloc)
	fr.dirty = false
	fr.stub = true
	fr.stub_kids = kids
	fr.x, fr.y = x, y
	fr.version = version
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
	install_frame(stub_make(n, kids, root.id, root.name, root.x, root.y, root.version))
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
		if !sched_room(.Strip) {
			st.more_frames = true
			return
		}
		fr.strip = false
		if !fr.lazy || fr.stub || fr.dirty do continue

		sched_unit_begin(.Strip)
		s := stub_make(fr.nodes[0], len(fr.nodes) > 1, frame_id(fr), str_get(fr, fr.name), fr.x, fr.y, fr.version)
		s.uid, s.gen, s.raised, s.pic = fr.uid, fr.gen, fr.raised, fr.pic
		swap_frame(i, s)
		sched_unit_end()
	}
}

@(private = "file")
pic_render :: proc(fr: ^Frame, tier: Tier, bucket: f32) {
	p := &st.preview
	if !preview_room(p, fr) {
		st.more_frames = true
		p.denied += 1
		return
	}

	b := fr.nodes[0].bounds
	sc := bucket / max(b.w, b.h)
	pw, ph := pic_size(b, bucket)
	id := fr.pic
	page, x, y, ok := tier_alloc(tier, pw + 2, ph + 2, id)
	s := &p.screens[id]
	if !ok {
		s.fail[tier] = {
			kind  = .Room,
			freed = p.tiers[tier].freed,
		}
		if tier == .Detail do p.room_short = true
		return
	}

	sched_unit_begin(.Picture)
	defer sched_unit_end(len(fr.nodes))
	mark := sched_mark()
	defer p.screens[id].pic_ms = sched_own_ms(mark)
	sw, sh := slot_dim(pw + 2), slot_dim(ph + 2)

	saved := st.batch
	st.batch = p.batch
	first := len(st.batch.cmds)
	st.batch.cur = {
		first = len(st.batch.instances),
	}
	batch_push(
		&st.batch,
		Instance {
			rect = {f32(x), f32(y), f32(sw), f32(sh)},
			clip = {f32(x), f32(y), f32(sw), f32(sh)},
			params = {0, 0, 0, 1},
			meta = {u8(Instance_Kind.Rect), u8(Instance_Fill.Solid), 0, 0},
		},
	)
	batch_close(&st.batch)
	append(&p.draws, Preview_Draw{tier, int(page), first, 1, true})

	cx, cy := f32(x + 1), f32(y + 1)
	t := Xform {
		ox      = cx - b.x * sc,
		oy      = cy - b.y * sc,
		scale   = sc,
		scale_y = sc,
	}
	cell := Rect{cx, cy, f32(pw), f32(ph)}

	more, unready := st.more_frames, st.unready
	st.more_frames = false
	first = len(st.batch.cmds)
	draw_frame(fr, t, cell, clip = {cell.x, cell.y, cell.w, cell.h})
	batch_close(&st.batch)
	p.batch = st.batch
	st.batch = saved
	append(&p.draws, Preview_Draw{tier, int(page), first, len(p.batch.cmds) - first, false})

	budget := st.more_frames
	st.more_frames = more || budget

	pic := Pic {
		page       = page,
		x          = i32(cx),
		y          = i32(cy),
		w          = pw,
		h          = ph,
		scale      = sc,
		bucket     = bucket,
		version    = fr.version,
		loads      = st.loads,
		incomplete = budget || st.unready != unready || fr.text_pending,
		retry      = budget,
	}

	old := s.pics[tier]
	publish := old.page < 0 || !pic.incomplete || (!pic.retry && (old.version != pic.version || old.incomplete))
	if !publish {
		tier_free(tier, page, pic.x - 1, pic.y - 1)
		if !pic.retry {
			s.fail[tier] = {
				kind    = .Incomplete,
				version = pic.version,
				bucket  = bucket,
				loads   = st.loads,
			}
		}
		return
	}

	if old.page >= 0 do tier_free(tier, old.page, old.x - 1, old.y - 1)
	s.pics[tier] = pic
	s.fail[tier] = {}
}

@(private = "file")
tier_alloc :: proc(tier: Tier, w, h: i32, owner: i32) -> (page, x, y: i32, ok: bool) {
	t := &st.preview.tiers[tier]
	sw, sh := slot_dim(w), slot_dim(h)
	if page, x, y, ok = tier_take(t, sw, sh, owner); ok do return
	if t.exhausted do return

	tier_candidates(tier, sw, sh)
	for c in t.cands {
		if c.screen >= 0 {
			pic := st.preview.screens[c.screen].pics[tier]
			if pic.page != c.page || pic.y - 1 != c.y do continue
			pic_evict(tier, c.screen)
		} else {
			shelf_evict(tier, c.page, c.y)
		}
		if page, x, y, ok = tier_take(t, sw, sh, owner); ok do return
	}
	t.exhausted = true
	return
}

@(private = "file")
pic_evict :: proc(tier: Tier, id: i32) {
	s := &st.preview.screens[id]
	pic := s.pics[tier]
	s.pics[tier] = NO_PIC
	tier_free(tier, pic.page, pic.x - 1, pic.y - 1)
	if !s.live && s.pics[.Base].page < 0 && s.pics[.Detail].page < 0 do screen_forget(id)
}

@(private = "file")
shelf_evict :: proc(tier: Tier, page, y: i32) {
	pg := &st.preview.tiers[tier].pages[page]
	for &sh in pg.shelves {
		if sh.y != y || sh.slot_w == 0 do continue
		owners := slice.clone(sh.owners[:], context.temp_allocator)
		for o in owners do if o >= 0 do pic_evict(tier, o)
		return
	}
}

@(private = "file")
pic_evictable :: proc(s: ^Screen_Pics, tier: Tier) -> bool {
	if !s.live do return true
	if tier == .Base do return false
	return(
		s.pics[.Base].page >= 0 &&
		(s.pics[.Detail].used < st.preview.prev_build || !pic_fits(s.pics[.Detail], s.need)) \
	)
}

@(private = "file")
pic_rank :: proc(s: ^Screen_Pics, tier: Tier) -> u64 {
	return s.live ? (u64(1) << 62) + s.pics[tier].used : s.left
}

@(private = "file")
tier_candidates :: proc(tier: Tier, sw, sh: i32) {
	p := &st.preview
	t := &p.tiers[tier]
	clear(&t.cands)
	for &pg, pi in t.pages {
		for &shelf in pg.shelves {
			if shelf.slot_w == 0 do continue
			fits :=
				shelf.slot_w >= sw && shelf.h >= sh && f32(shelf.slot_w * shelf.h) <= f32(sw * sh) * PREVIEW_SLOT_WASTE
			whole := !fits
			top: u64
			for o in shelf.owners {
				if o < 0 do continue
				s := &p.screens[o]
				if !pic_evictable(s, tier) {
					whole = false
					continue
				}
				rank := pic_rank(s, tier)
				top = max(top, rank)
				if fits do append(&t.cands, Pic_Cand{o, i32(pi), shelf.y, rank})
			}
			if whole do append(&t.cands, Pic_Cand{-1, i32(pi), shelf.y, top})
		}
	}
	slice.sort_by(t.cands[:], proc(a, b: Pic_Cand) -> bool {return a.rank < b.rank})
}

@(private = "file")
tier_take :: proc(t: ^Pic_Tier, sw, sh: i32, owner: i32) -> (page, x, y: i32, ok: bool) {
	best: ^Pic_Shelf
	best_page: int
	for &pg, pi in t.pages {
		for &s in pg.shelves {
			if s.slot_w < sw || s.h < sh || s.used >= i32(len(s.owners)) do continue
			if f32(s.slot_w * s.h) > f32(sw * sh) * PREVIEW_SLOT_WASTE do continue
			if best == nil || s.slot_w * s.h < best.slot_w * best.h do best, best_page = &s, pi
		}
	}
	if best != nil {
		for &o, k in best.owners {
			if o >= 0 do continue
			o = owner
			best.used += 1
			return i32(best_page), i32(k) * best.slot_w, best.y, true
		}
	}

	for &pg, pi in t.pages {
		if k, found := page_shelf(&pg, sw, sh); found {
			return i32(pi), 0, shelf_claim(&pg, k, owner), true
		}
	}

	if len(t.pages) < t.max_pages {
		append(
			&t.pages,
			Pic_Page {
				texture = gpu_create_texture(PREVIEW_PAGE_SIZE, PREVIEW_PAGE_SIZE, TEX_RGBA8),
				shelves = make([dynamic]Pic_Shelf, 0, 32, st.alloc),
				fresh = true,
			},
		)
		pg := &t.pages[len(t.pages) - 1]
		if k, found := page_shelf(pg, sw, sh); found {
			return i32(len(t.pages) - 1), 0, shelf_claim(pg, k, owner), true
		}
	}
	return
}

@(private = "file")
page_shelf :: proc(pg: ^Pic_Page, sw, sh: i32) -> (index: int, ok: bool) {
	for &s, i in pg.shelves {
		if s.slot_w != 0 || s.h < sh do continue
		if s.h > sh + sh / 2 + 8 {
			rest := Pic_Shelf {
				y = s.y + sh,
				h = s.h - sh,
			}
			s.h = sh
			inject_at(&pg.shelves, i + 1, rest)
		}
		shelf_init(&pg.shelves[i], sw)
		return i, true
	}

	if pg.top + sh > PREVIEW_PAGE_SIZE do return
	append(&pg.shelves, Pic_Shelf{y = pg.top, h = sh})
	pg.top += sh
	shelf_init(&pg.shelves[len(pg.shelves) - 1], sw)
	return len(pg.shelves) - 1, true
}

@(private = "file")
shelf_init :: proc(s: ^Pic_Shelf, sw: i32) {
	s.slot_w = sw
	s.used = 0
	if s.owners == nil do s.owners = make([dynamic]i32, 0, PREVIEW_PAGE_SIZE / sw, st.alloc)
	resize(&s.owners, int(PREVIEW_PAGE_SIZE / sw))
	for &o in s.owners do o = -1
}

@(private = "file")
shelf_claim :: proc(pg: ^Pic_Page, k: int, owner: i32) -> i32 {
	s := &pg.shelves[k]
	s.owners[0] = owner
	s.used = 1
	return s.y
}

@(private = "file")
tier_free :: proc(tier: Tier, page, x, y: i32) {
	t := &st.preview.tiers[tier]
	t.freed += 1
	t.exhausted = false
	pg := &t.pages[page]
	for &s, i in pg.shelves {
		if s.y != y || s.slot_w == 0 do continue
		k := x / s.slot_w
		if k < 0 || int(k) >= len(s.owners) || s.owners[k] < 0 do return
		s.owners[k] = -1
		s.used -= 1
		if s.used == 0 do shelf_release(pg, i)
		return
	}
}

@(private = "file")
shelf_release :: proc(pg: ^Pic_Page, i: int) {
	pg.shelves[i].slot_w = 0
	clear(&pg.shelves[i].owners)
	i := i
	if i + 1 < len(pg.shelves) && pg.shelves[i + 1].slot_w == 0 {
		pg.shelves[i].h += pg.shelves[i + 1].h
		delete(pg.shelves[i + 1].owners)
		ordered_remove(&pg.shelves, i + 1)
	}
	if i > 0 && pg.shelves[i - 1].slot_w == 0 {
		pg.shelves[i - 1].h += pg.shelves[i].h
		delete(pg.shelves[i].owners)
		ordered_remove(&pg.shelves, i)
		i -= 1
	}
	if i == len(pg.shelves) - 1 {
		pg.top = pg.shelves[i].y
		delete(pg.shelves[i].owners)
		pop(&pg.shelves)
	}
}

previews_flush :: proc() {
	prof.zone("previews flush")
	p := &st.preview
	if len(p.draws) == 0 do return

	gpu_preview_upload(raw_data(p.batch.instances), len(p.batch.instances) * size_of(Instance))

	for tier in Tier {
		for &pg, pi in p.tiers[tier].pages {
			started := false
			for d in p.draws {
				if d.page != pi || d.tier != tier do continue
				if !started {
					gpu_preview_begin(pg.texture, pg.fresh)
					pg.fresh = false
					started = true
				}
				for &cmd in p.batch.cmds[d.first:][:d.count] {
					if d.fill {
						gpu_preview_fill(i32(cmd.first), i32(cmd.count))
					} else {
						gpu_draw(i32(cmd.first), i32(cmd.count), &cmd.textures[0], i32(cmd.used))
					}
				}
			}
			if started do gpu_pass_end()
		}
	}

	st.stats.instances += u32(len(p.batch.instances))
	batch_begin(&p.batch)
	clear(&p.draws)
}

preview_memory :: proc() -> (base, detail: int, base_pages, detail_pages: int) {
	p := &st.preview
	n := PREVIEW_PAGE_SIZE * PREVIEW_PAGE_SIZE * 4
	base_pages, detail_pages = len(p.tiers[.Base].pages), len(p.tiers[.Detail].pages)
	return base_pages * n, detail_pages * n, base_pages, detail_pages
}
