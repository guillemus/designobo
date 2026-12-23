package renderer

import "app:prof"
import "base:runtime"
import "core:math"
import "core:slice"
import "core:slice/heap"
import "core:strings"
import "libs:dui"

PREVIEW_MAX_PX :: 512
PICTURES_FROM :: 500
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
	missing:    bool, // it has an image that failed to load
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
	pages:      [dynamic]Pic_Page,
	max_pages:  int,
	freed:      u64,
	candidates: [dynamic]Pic_Candidate,
	exhausted:  bool,
}

Pic_Candidate :: struct {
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
	any_strip:  bool,
	build:      u64,
	prev_build: u64,
	versions:   u64,
	room_short: bool,
	denied:     int,
}

@(private = "file")
Pic_Want :: struct {
	frame_slot: int,
	distance:   f32,
	bounds:     Rect,
}

previews_init :: proc(previews: ^Previews) {
	allocator := context.allocator
	previews.tiers[.Base] = {
		pages      = make([dynamic]Pic_Page, 0, PREVIEW_BASE_PAGES, allocator),
		max_pages  = PREVIEW_BASE_PAGES,
		candidates = make([dynamic]Pic_Candidate, 0, 256, allocator),
	}
	previews.tiers[.Detail] = {
		pages      = make([dynamic]Pic_Page, 0, PREVIEW_DETAIL_PAGES, allocator),
		max_pages  = PREVIEW_DETAIL_PAGES,
		candidates = make([dynamic]Pic_Candidate, 0, 256, allocator),
	}

	previews.screens = make([dynamic]Screen_Pics, 0, 256, allocator)
	previews.screen_ids = make(map[string]i32, 256, allocator)
	previews.free_ids = make([dynamic]i32, 0, 64, allocator)
	batch_init(&previews.batch, allocator)
	previews.draws = make([dynamic]Preview_Draw, 0, 64, allocator)
	previews.wanted = make([dynamic]Want, 0, 64, allocator)
	previews.base_px = PREVIEW_BASE_SIZES[0]
	previews.any_strip = false
}

fresh_version :: proc() -> u64 {
	main_only()

	state.preview.versions += 1
	return VERSION_FRESH | state.preview.versions
}

screen_attach :: proc(key: string) -> i32 {
	main_only()

	previews := &state.preview
	if existing_id, ok := previews.screen_ids[key]; ok {
		screen := &previews.screens[existing_id]
		if !screen.live do previews.plan_dirty = true

		screen.live = true
		return existing_id
	}

	id: i32
	if free_count := len(previews.free_ids); free_count > 0 {
		id = previews.free_ids[free_count - 1]
		pop(&previews.free_ids)
	} else {
		append(&previews.screens, Screen_Pics{})
		id = i32(len(previews.screens) - 1)
	}

	owned_key := strings.clone(key, state.allocator)
	previews.screens[id] = Screen_Pics {
		key = owned_key,
		live = true,
		pics = {.Base = NO_PIC, .Detail = NO_PIC},
	}
	previews.screen_ids[owned_key] = id
	previews.plan_dirty = true
	return id
}

screen_detach :: proc(id: i32) {
	main_only()

	previews := &state.preview
	if id < 0 || int(id) >= len(previews.screens) {
		return
	}

	screen := &previews.screens[id]
	if !screen.live do return

	screen.live = false
	screen.left = state.frame_index
	previews.plan_dirty = true

	has_no_pics := screen.pics[.Base].page < 0 && screen.pics[.Detail].page < 0
	if has_no_pics do screen_forget(id)
}

@(private = "file")
screen_forget :: proc(id: i32) {
	previews := &state.preview
	screen := &previews.screens[id]
	live_free(screen.entry)
	delete_key(&previews.screen_ids, screen.key)
	delete(screen.key, state.allocator)
	screen^ = {}
	append(&previews.free_ids, id)
}

@(private = "file")
screen_of :: proc(frame: ^Frame) -> ^Screen_Pics {
	return &state.preview.screens[frame.pic]
}

previews_begin_frame :: proc(previews: ^Previews) {
	for want in previews.wanted {
		delete(want.key, state.allocator)
	}
	clear(&previews.wanted)

	previews_strip()

	if previews.plan_dirty do preview_plan()
}

previews_build_begin :: proc() {
	previews := &state.preview
	previews.prev_build = previews.build
	previews.build = state.frame_index
	previews.room_short = false

	for &pic_tier in previews.tiers {
		pic_tier.exhausted = false
	}
}

previews_build_end :: proc() {
	previews := &state.preview
	if !previews.room_short do return

	detail_tier := &previews.tiers[.Detail]
	for &pic_page, page_idx in detail_tier.pages {
		for &shelf in pic_page.shelves {
			for owner in shelf.owners {
				if owner < 0 do continue

				screen := &previews.screens[owner]
				pic := &screen.pics[.Detail]
				on_this_page := pic.page == i32(page_idx)
				used_last_build := pic.used < previews.build && pic.used >= previews.prev_build
				has_base := screen.pics[.Base].page >= 0
				if on_this_page && used_last_build && has_base {
					state.more_frames = true
					return
				}
			}
		}
	}
}

@(private = "file")
preview_plan :: proc() {
	previews := &state.preview
	previews.plan_dirty = false
	budget :=
		f64(PREVIEW_BASE_PAGES) * f64(PREVIEW_PAGE_SIZE * PREVIEW_PAGE_SIZE) * PREVIEW_BASE_FILL

	for base_size in PREVIEW_BASE_SIZES {
		previews.base_px = base_size
		area: f64

		for &frame in state.frames {
			bounds := frame.nodes[0].bounds
			if bounds.w <= 0 || bounds.h <= 0 {
				continue
			}

			pic_w, pic_h := pic_size(bounds, base_size)
			slot_w := slot_dim(pic_w + 2)
			slot_h := slot_dim(pic_h + 2)
			area += f64(slot_w) * f64(slot_h)
		}

		if area <= budget do break
	}
}

@(private = "file")
pic_size :: proc(bounds: Rect, bucket: f32) -> (w, h: i32) {
	scale := bucket / max(bounds.w, bounds.h)
	w = i32(math.ceil(bounds.w * scale))
	h = i32(math.ceil(bounds.h * scale))
	return w, h
}

@(private = "file")
slot_dim :: proc(size: i32) -> i32 {
	step: i32 = 16
	if size <= 128 {
		step = 4
	} else if size <= 256 {
		step = 8
	}

	return (size + step - 1) / step * step
}

preview_room :: proc(previews: ^Previews, frame: ^Frame) -> bool {
	if len(previews.batch.instances) >= PREVIEW_BATCH_MAX {
		return false
	}

	instance_count := len(previews.batch.instances)
	flush_ms :=
		sched_pics_ms(instance_count + 2 * len(frame.nodes)) - sched_pics_ms(instance_count)
	estimate_ms := max(
		dui.sched_estimate(sched, unit_picture, len(frame.nodes)),
		screen_cost(frame, false),
	)
	return dui.sched_room_ms(sched, unit_picture, estimate_ms + flush_ms)
}

screen_cost :: proc(frame: ^Frame, live: bool) -> f64 {
	if frame.pic < 0 || int(frame.pic) >= len(state.preview.screens) {
		return 0
	}

	screen := &state.preview.screens[frame.pic]
	cost_ms := screen.pic_ms
	if live do cost_ms = screen.live_ms

	return f64(cost_ms) * 1.1
}

preview_bucket :: proc(px: f32) -> f32 {
	for bucket in PREVIEW_BUCKETS {
		if px <= bucket do return bucket
	}

	return PREVIEW_MAX_PX
}

@(private = "file")
pic_fits :: proc(pic: Pic, need: f32) -> bool {
	return pic.bucket >= need && pic.bucket < need * 2
}

@(private = "file")
pic_settled :: proc(pic: Pic) -> bool {
	still_coming := pic.incomplete && (pic.retry || pic.loads != state.loads)
	return !still_coming && !image_recovered(pic.missing, pic.loads)
}

@(private = "file")
pic_sharp :: proc(pic: Pic, frame: ^Frame, need: f32) -> bool {
	is_current := pic.page >= 0 && pic.version == frame.version
	return is_current && pic_fits(pic, need) && pic_settled(pic)
}

@(private = "file")
pic_better :: proc(a, b: Pic, frame: ^Frame, need: f32) -> bool {
	if b.page < 0 do return a.page >= 0

	if a.page < 0 do return false

	a_current := a.version == frame.version
	b_current := b.version == frame.version
	if a_current != b_current do return a_current

	a_fits := pic_fits(a, need)
	if a_fits != pic_fits(b, need) {
		return a_fits
	}

	if a.bucket < need || b.bucket < need {
		return a.bucket > b.bucket
	}

	return a.bucket < b.bucket
}

@(private = "file")
pic_best :: proc(screen: ^Screen_Pics, frame: ^Frame, need: f32) -> (Pic, Tier) {
	base := screen.pics[.Base]
	detail := screen.pics[.Detail]
	if pic_better(detail, base, frame, need) {
		return detail, .Detail
	}

	return base, .Base
}

@(private = "file")
base_bucket :: proc(need: f32) -> f32 {
	return min(need, state.preview.base_px)
}

@(private = "file")
base_ok :: proc(screen: ^Screen_Pics, frame: ^Frame, need: f32) -> bool {
	pic := screen.pics[.Base]
	bucket := base_bucket(need)

	if pic.page >= 0 && pic.version == frame.version && pic_settled(pic) {
		good_enough := pic.bucket <= state.preview.base_px
		if need <= state.preview.base_px {
			good_enough = pic_fits(pic, need)
		}

		if good_enough do return true
	}

	fail := screen.fail[.Base]
	switch fail.kind {
	case .None:
	case .Incomplete:
		return fail.version == frame.version && fail.bucket == bucket && fail.loads == state.loads
	case .Room:
		return fail.freed == state.preview.tiers[.Base].freed
	}

	return false
}

@(private = "file")
detail_ok :: proc(screen: ^Screen_Pics, frame: ^Frame, need: f32) -> bool {
	if need <= state.preview.base_px || pic_sharp(screen.pics[.Detail], frame, need) {
		return true
	}

	fail := screen.fail[.Detail]
	#partial switch fail.kind {
	case .Incomplete:
		return fail.version == frame.version && fail.bucket == need && fail.loads == state.loads
	case .Room:
		return state.preview.tiers[.Detail].exhausted
	}

	return false
}

@(private = "file")
push_placeholder :: proc(frame: ^Frame, rect: Rect) {
	probe.kind = .Flat
	color := shown_fill(frame)
	if tint_known(frame) do color = frame.tint

	placeholder := Instance {
		rect   = {rect.x, rect.y, rect.w, rect.h},
		clip   = NO_CLIP,
		color0 = color,
		params = {1, 0, 0, 1},
		meta   = {u8(Instance_Kind.Rect), u8(Instance_Fill.Solid), 0, 0},
	}
	batch_push(&state.batch, placeholder)
}

@(private = "file")
push_pic :: proc(frame: ^Frame, screen: ^Screen_Pics, rect: Rect, pic: Pic, tier: Tier) {
	previews := &state.preview
	screen.pics[tier].used = state.frame_index
	screen.shown = true
	screen.seen = true

	page := &previews.tiers[tier].pages[pic.page]
	bounds := frame.nodes[0].bounds
	texel := 1.0 / f32(PREVIEW_PAGE_SIZE)
	pic_x := f32(pic.x)
	pic_y := f32(pic.y)
	slot := batch_slot(&state.batch, page.texture)

	pic_instance := Instance {
		rect   = {rect.x, rect.y, rect.w, rect.h},
		clip   = NO_CLIP,
		uv     = {
			pic_x * texel,
			pic_y * texel,
			(pic_x + bounds.w * pic.scale) * texel,
			(pic_y + bounds.h * pic.scale) * texel,
		},
		params = {1, 0, 0, 1},
		meta   = {u8(Instance_Kind.Rect), u8(Instance_Fill.Image), slot, 0},
	}
	batch_push(&state.batch, pic_instance)
}

preview_draw :: proc(frame: ^Frame, rect: Rect) -> bool {
	if frame.stub {
		stub_draw(frame, rect)
		return true
	}

	previews := &state.preview
	long_side := max(rect.w, rect.h)
	screen := screen_of(frame)
	screen.need = pic_need(frame, long_side)

	bounds := frame.nodes[0].bounds
	if bounds.w <= 0 || bounds.h <= 0 {
		return false
	}

	if previews.off || !pictures_on() {
		screen.shown = true
		return false
	}

	if long_side > PREVIEW_MAX_PX || len(frame.nodes) == 1 {
		if !base_ok(screen, frame, PREVIEW_MAX_PX * 2) {
			pic_render(frame, .Base, previews.base_px)
		}

		if long_side > PREVIEW_MAX_PX {
			screen = screen_of(frame)
			if !detail_ok(screen, frame, PREVIEW_MAX_PX) {
				pic_render(frame, .Detail, PREVIEW_MAX_PX)
			}
		}

		screen = screen_of(frame)
		screen.shown = true
		if screen.pics[.Detail].page >= 0 {
			screen.pics[.Detail].used = state.frame_index
		}
		return false
	}

	need := screen.need
	if !base_ok(screen, frame, need) {
		pic_render(frame, .Base, base_bucket(need))
	}

	screen = screen_of(frame)
	if !detail_ok(screen, frame, need) {
		pic_render(frame, .Detail, need)
	}

	screen = screen_of(frame)
	pic, tier := pic_best(screen, frame, need)

	if pic.page < 0 {
		if screen.shown do return false

		push_placeholder(frame, rect)
		return true
	}

	sharp := pic_sharp(pic, frame, need)
	// A stub uses no images, so stripping a frame that waits for one would drop it half loaded and
	// start over, for ever.
	waiting := pic.incomplete && pending_loads() > 0
	can_strip := frame.lazy && !waiting && !grows(frame, need)
	if sharp && can_strip && base_ok(screen, frame, need) {
		frame.strip = true
		previews.any_strip = true
	}

	probe.kind = .Soft
	if sharp || pic_sharp(pic, frame, preview_bucket(long_side)) {
		probe.kind = .Sharp
	}

	push_pic(frame, screen, rect, pic, tier)
	return true
}

@(private = "file")
target_px :: proc(frame: ^Frame) -> f32 {
	target := state.camera_target
	if target.zoom <= state.camera.zoom {
		return 0
	}

	rect := xform_rect(frame_xform(frame, target), frame.nodes[0].bounds)
	view := Rect{0, 0, state.css_w * state.pixel_ratio, state.css_h * state.pixel_ratio}
	if !rect_overlaps(rect, view) do return 0

	return max(rect.w, rect.h)
}

@(private = "file")
pic_need :: proc(frame: ^Frame, long_side: f32) -> f32 {
	return preview_bucket(clamp(target_px(frame), long_side, long_side * 2))
}

@(private = "file")
grows :: proc(frame: ^Frame, need: f32) -> bool {
	return target_px(frame) > need
}

pictures_on :: proc() -> bool {
	return state.page_screens >= PICTURES_FROM
}

preview_fallback :: proc(frame: ^Frame, rect: Rect) -> bool {
	screen := screen_of(frame)
	need := preview_bucket(max(rect.w, rect.h))
	pic, tier := pic_best(screen, frame, need)
	if pic.page < 0 || !pictures_on() {
		if screen.entry > 0 || (screen.seen && pictures_on()) {
			return false
		}

		push_placeholder(frame, rect)
		return true
	}

	probe.kind = .Soft
	push_pic(frame, screen, rect, pic, tier)
	return true
}

@(private = "file")
stub_draw :: proc(frame: ^Frame, rect: Rect) {
	if !pictures_on() {
		want_frame(frame, rect)
		push_placeholder(frame, rect)
		return
	}

	screen := screen_of(frame)
	long_side := max(rect.w, rect.h)
	need := pic_need(frame, long_side)
	screen.need = need

	pic, tier := pic_best(screen, frame, need)
	sharp := pic_sharp(pic, frame, need) && long_side <= PREVIEW_MAX_PX

	wants_render :=
		pic.page < 0 || long_side > PREVIEW_MAX_PX || !sharp || !base_ok(screen, frame, need)
	wants_render ||= grows(frame, need)
	if wants_render do want_frame(frame, rect)

	if pic.page >= 0 {
		probe.kind = .Soft
		if sharp ||
		   (pic_sharp(pic, frame, preview_bucket(long_side)) && long_side <= PREVIEW_MAX_PX) {
			probe.kind = .Sharp
		}

		push_pic(frame, screen, rect, pic, tier)
	} else {
		push_placeholder(frame, rect)
	}
}

previews_centre_first :: proc(view: Rect) {
	previews := &state.preview
	if previews.denied == 0 || previews.off || !pictures_on() {
		return
	}

	previews.denied = 0
	centre_x := view.x + view.w / 2
	centre_y := view.y + view.h / 2
	wants := make([dynamic]Pic_Want, 0, 64, context.temp_allocator)

	for &frame, frame_idx in state.frames {
		if frame.stub || len(frame.nodes) <= 1 {
			continue
		}

		bounds := xform_rect(frame_xform(&frame), frame.nodes[0].bounds)
		too_big := max(bounds.w, bounds.h) > PREVIEW_MAX_PX
		too_small := bounds.w < 3 && bounds.h < 3
		if !rect_overlaps(bounds, view) || too_big || too_small {
			continue
		}

		dx := bounds.x + bounds.w / 2 - centre_x
		dy := bounds.y + bounds.h / 2 - centre_y
		want := Pic_Want {
			frame_slot = frame_idx,
			distance   = dx * dx + dy * dy,
			bounds     = bounds,
		}
		append(&wants, want)
	}

	closer :: proc(a, b: Pic_Want) -> bool {
		return a.distance < b.distance
	}
	slice.sort_by(wants[:], closer)

	for want in wants {
		frame := &state.frames[want.frame_slot]
		need := pic_need(frame, max(want.bounds.w, want.bounds.h))
		screen := screen_of(frame)
		if !base_ok(screen, frame, need) {
			pic_render(frame, .Base, base_bucket(need))
		}

		screen = screen_of(frame)
		if !detail_ok(screen, frame, need) {
			pic_render(frame, .Detail, need)
		}

		if previews.denied > 0 do return
	}
}

probe_pictured :: proc() -> int {
	pictured := 0
	for &frame in state.frames {
		if !frame.stub {
			pictured += 1
			continue
		}

		screen := screen_of(&frame)
		if screen.pics[.Base].page >= 0 || screen.pics[.Detail].page >= 0 {
			pictured += 1
		}
	}

	return pictured
}

@(private = "file")
want_frame :: proc(frame: ^Frame, rect: Rect) {
	centre_x := state.css_w * state.pixel_ratio / 2
	centre_y := state.css_h * state.pixel_ratio / 2
	gap_x := max(rect.x - centre_x, centre_x - (rect.x + rect.w), 0)
	gap_y := max(rect.y - centre_y, centre_y - (rect.y + rect.h), 0)
	mid_x := rect.x + rect.w / 2 - centre_x
	mid_y := rect.y + rect.h / 2 - centre_y

	want := Want {
		key  = strings.clone(frame_id(frame), state.allocator),
		near = gap_x * gap_x + gap_y * gap_y,
		mid  = mid_x * mid_x + mid_y * mid_y,
	}
	append(&state.preview.wanted, want)
	state.more_frames = true
}

take_wanted :: proc(allocator := context.allocator) -> (keys: []string, fresh: bool) {
	previews := &state.preview
	fresh = previews.build == state.frame_index

	nearer :: proc(a, b: Want) -> bool {
		return a.near < b.near || (a.near == b.near && a.mid < b.mid)
	}
	slice.sort_by(previews.wanted[:], nearer)

	keys = make([]string, len(previews.wanted), allocator)
	for want, i in previews.wanted {
		keys[i] = strings.clone(want.key, allocator)
		delete(want.key, state.allocator)
	}

	clear(&previews.wanted)
	return keys, fresh
}

frame_is_stub :: proc(slot: int) -> bool {
	return slot >= 0 && slot < len(state.frames) && state.frames[slot].stub
}

frame_has_kids :: proc(slot: int) -> bool {
	if slot < 0 || slot >= len(state.frames) {
		return false
	}

	frame := &state.frames[slot]
	if frame.stub do return frame.stub_kids

	return len(frame.nodes) > 1
}

@(private = "file")
stub_make :: proc(
	root_node: Node,
	kids: bool,
	id, name: string,
	x, y: f64,
	version: u64,
) -> Frame {
	allocator := runtime.heap_allocator()
	frame: Frame
	frame.heap = true
	frame.nodes = make([dynamic]Node, 0, 1, allocator)
	frame.strings = make([dynamic]u8, 0, len(id) + len(name), allocator)
	frame.dirty = false
	frame.stub = true
	frame.stub_kids = kids
	frame.x = x
	frame.y = y
	frame.version = version

	fill: Color
	fill_kind := Fill_Kind.None
	if root_node.fill_kind == .Solid {
		fill = root_node.fill
		fill_kind = .Solid
	}

	stub_root := Node {
		kind      = .Box,
		w_mode    = .Fixed,
		h_mode    = .Fixed,
		w         = root_node.box.w,
		h         = root_node.box.h,
		box       = root_node.box,
		bounds    = root_node.bounds,
		fill      = fill,
		fill_kind = fill_kind,
		opacity   = 1,
		end       = 1,
		image     = -1,
		svg       = -1,
		xform     = XFORM_IDENTITY,
	}
	append(&frame.nodes, stub_root)

	frame.nodes[0].id = str_put(&frame, id)
	frame.name = str_put(&frame, name)
	return frame
}

put_stub :: proc(root_node: Node, kids: bool, root: Frame_Root) -> bool {
	if root_node.bounds.w <= 0 || root_node.bounds.h <= 0 {
		return false
	}

	stub := stub_make(root_node, kids, root.id, root.name, root.x, root.y, root.version)
	install_frame(stub)
	return true
}

put_card :: proc(w, h: f32, fill: Color, root: Frame_Root) -> bool {
	card_node: Node
	card_node.box = {0, 0, w, h}
	card_node.bounds = card_node.box
	card_node.fill = fill
	card_node.fill_kind = .Solid
	return put_stub(card_node, true, root)
}

@(private = "file")
previews_strip :: proc() {
	previews := &state.preview
	if !previews.any_strip do return

	previews.any_strip = false

	for slot in 0 ..< len(state.frames) {
		frame := &state.frames[slot]
		if !frame.strip do continue

		if !dui.sched_room(sched, unit_strip) {
			previews.any_strip = true
			state.more_frames = true
			return
		}

		frame.strip = false
		if !frame.lazy || frame.stub || frame.dirty {
			continue
		}

		dui.sched_unit_begin(sched, unit_strip)
		prof.zone("strip frame")
		has_kids := len(frame.nodes) > 1
		root_id := frame_id(frame)
		name := str_get(frame, frame.name)
		stub_root := frame.nodes[0]
		stub_root.fill = shown_fill(frame)
		stub := stub_make(stub_root, has_kids, root_id, name, frame.x, frame.y, frame.version)
		stub.uid = frame.uid
		stub.gen = frame.gen
		stub.raised = frame.raised
		stub.pic = frame.pic
		swap_frame(slot, stub)
		dui.sched_unit_end(sched)
	}
}

@(private = "file")
pic_render :: proc(frame: ^Frame, tier: Tier, bucket: f32) {
	previews := &state.preview
	if !preview_room(previews, frame) {
		state.more_frames = true
		previews.denied += 1
		return
	}

	bounds := frame.nodes[0].bounds
	scale := bucket / max(bounds.w, bounds.h)
	pic_w, pic_h := pic_size(bounds, bucket)
	id := frame.pic
	page, x, y, ok := tier_alloc(tier, pic_w + 2, pic_h + 2, id)
	screen := &previews.screens[id]
	if !ok {
		screen.fail[tier] = {
			kind  = .Room,
			freed = previews.tiers[tier].freed,
		}
		if tier == .Detail do previews.room_short = true
		return
	}

	dui.sched_unit_begin(sched, unit_picture)
	defer dui.sched_unit_end(sched, len(frame.nodes))
	mark := dui.sched_mark(sched)
	defer previews.screens[id].pic_ms = dui.sched_own_ms(sched, mark)
	slot_w := slot_dim(pic_w + 2)
	slot_h := slot_dim(pic_h + 2)

	saved_batch := state.batch
	state.batch = previews.batch
	first := len(state.batch.commands)
	state.batch.current = {
		first = len(state.batch.instances),
	}

	clear_slot := Instance {
		rect   = {f32(x), f32(y), f32(slot_w), f32(slot_h)},
		clip   = {f32(x), f32(y), f32(slot_w), f32(slot_h)},
		params = {0, 0, 0, 1},
		meta   = {u8(Instance_Kind.Rect), u8(Instance_Fill.Solid), 0, 0},
	}
	batch_push(&state.batch, clear_slot)
	batch_close(&state.batch)

	clear_draw := Preview_Draw {
		tier  = tier,
		page  = int(page),
		first = first,
		count = 1,
		fill  = true,
	}
	append(&previews.draws, clear_draw)

	cell_x := f32(x + 1)
	cell_y := f32(y + 1)
	transform := Xform {
		offset_x = cell_x - bounds.x * scale,
		offset_y = cell_y - bounds.y * scale,
		scale    = scale,
		scale_y  = scale,
	}
	cell := Rect{cell_x, cell_y, f32(pic_w), f32(pic_h)}

	more_frames_before := state.more_frames
	unready_before := state.unready
	missing_before := state.missing_drawn
	state.more_frames = false
	first = len(state.batch.commands)
	state.picturing = true
	draw_frame(frame, transform, cell, clip = {cell.x, cell.y, cell.w, cell.h})
	state.picturing = false
	batch_close(&state.batch)
	previews.batch = state.batch
	state.batch = saved_batch

	frame_draw := Preview_Draw {
		tier  = tier,
		page  = int(page),
		first = first,
		count = len(previews.batch.commands) - first,
		fill  = false,
	}
	append(&previews.draws, frame_draw)

	needs_more_frames := state.more_frames
	state.more_frames = more_frames_before || needs_more_frames

	pic := Pic {
		page       = page,
		x          = i32(cell_x),
		y          = i32(cell_y),
		w          = pic_w,
		h          = pic_h,
		scale      = scale,
		bucket     = bucket,
		version    = frame.version,
		loads      = state.loads,
		incomplete = needs_more_frames || state.unready != unready_before || frame.text_pending,
		retry      = needs_more_frames,
		missing    = state.missing_drawn != missing_before,
	}

	old_pic := screen.pics[tier]
	replaces_stale := !pic.retry && (old_pic.version != pic.version || old_pic.incomplete)
	publish := old_pic.page < 0 || !pic.incomplete || replaces_stale
	if !publish {
		tier_free(tier, page, pic.x - 1, pic.y - 1)
		if !pic.retry {
			screen.fail[tier] = {
				kind    = .Incomplete,
				version = pic.version,
				bucket  = bucket,
				loads   = state.loads,
			}
		}
		return
	}

	if old_pic.page >= 0 {
		tier_free(tier, old_pic.page, old_pic.x - 1, old_pic.y - 1)
	}

	screen.pics[tier] = pic
	screen.fail[tier] = {}
	if tier == .Base do tint_ask(frame, pic)
}

@(private = "file")
tier_alloc :: proc(tier: Tier, w, h: i32, owner: i32) -> (page, x, y: i32, ok: bool) {
	pic_tier := &state.preview.tiers[tier]
	slot_w := slot_dim(w)
	slot_h := slot_dim(h)

	page, x, y, ok = tier_take(pic_tier, slot_w, slot_h, owner)
	if ok do return page, x, y, true

	if pic_tier.exhausted do return 0, 0, 0, false

	tier_candidates(tier, slot_w, slot_h)
	// The first one or two make room: a heap finds them without sorting the rest.
	by_rank_down :: proc(a, b: Pic_Candidate) -> bool {
		return a.rank > b.rank
	}
	heap.make(pic_tier.candidates[:], by_rank_down)
	for len(pic_tier.candidates) > 0 {
		heap.pop(pic_tier.candidates[:], by_rank_down)
		candidate := pop(&pic_tier.candidates)
		if candidate.screen >= 0 {
			pic := state.preview.screens[candidate.screen].pics[tier]
			if pic.page != candidate.page || pic.y - 1 != candidate.y {
				continue
			}

			pic_evict(tier, candidate.screen)
		} else {
			shelf_evict(tier, candidate.page, candidate.y)
		}

		page, x, y, ok = tier_take(pic_tier, slot_w, slot_h, owner)
		if ok do return page, x, y, true
	}

	pic_tier.exhausted = true
	return 0, 0, 0, false
}

@(private = "file")
pic_evict :: proc(tier: Tier, id: i32) {
	screen := &state.preview.screens[id]
	pic := screen.pics[tier]
	screen.pics[tier] = NO_PIC
	tier_free(tier, pic.page, pic.x - 1, pic.y - 1)

	has_no_pics := screen.pics[.Base].page < 0 && screen.pics[.Detail].page < 0
	if !screen.live && has_no_pics do screen_forget(id)
}

@(private = "file")
shelf_evict :: proc(tier: Tier, page, y: i32) {
	pic_page := &state.preview.tiers[tier].pages[page]
	for &shelf in pic_page.shelves {
		if shelf.y != y || shelf.slot_w == 0 {
			continue
		}

		owners := slice.clone(shelf.owners[:], context.temp_allocator)
		for owner in owners {
			if owner >= 0 do pic_evict(tier, owner)
		}
		return
	}
}

@(private = "file")
pic_evictable :: proc(screen: ^Screen_Pics, tier: Tier) -> bool {
	if !screen.live do return true

	if tier == .Base do return false

	has_base := screen.pics[.Base].page >= 0
	detail := screen.pics[.Detail]
	detail_unneeded := detail.used < state.preview.prev_build || !pic_fits(detail, screen.need)
	return has_base && detail_unneeded
}

@(private = "file")
pic_rank :: proc(screen: ^Screen_Pics, tier: Tier) -> u64 {
	if screen.live {
		return (u64(1) << 62) + screen.pics[tier].used
	}

	return screen.left
}

@(private = "file")
tier_candidates :: proc(tier: Tier, slot_w, slot_h: i32) {
	previews := &state.preview
	pic_tier := &previews.tiers[tier]
	clear(&pic_tier.candidates)

	for &pic_page, page_idx in pic_tier.pages {
		for &shelf in pic_page.shelves {
			if shelf.slot_w == 0 do continue

			shelf_area := f32(shelf.slot_w * shelf.h)
			max_area := f32(slot_w * slot_h) * PREVIEW_SLOT_WASTE
			fits := shelf.slot_w >= slot_w && shelf.h >= slot_h && shelf_area <= max_area
			whole := !fits
			top_rank: u64

			for owner in shelf.owners {
				if owner < 0 do continue

				screen := &previews.screens[owner]
				if !pic_evictable(screen, tier) {
					whole = false
					continue
				}

				rank := pic_rank(screen, tier)
				top_rank = max(top_rank, rank)
				if fits {
					candidate := Pic_Candidate {
						screen = owner,
						page   = i32(page_idx),
						y      = shelf.y,
						rank   = rank,
					}
					append(&pic_tier.candidates, candidate)
				}
			}

			if whole {
				whole_shelf := Pic_Candidate {
					screen = -1,
					page   = i32(page_idx),
					y      = shelf.y,
					rank   = top_rank,
				}
				append(&pic_tier.candidates, whole_shelf)
			}
		}
	}

}

@(private = "file")
tier_take :: proc(
	pic_tier: ^Pic_Tier,
	slot_w, slot_h: i32,
	owner: i32,
) -> (
	page, x, y: i32,
	ok: bool,
) {
	best: ^Pic_Shelf
	best_page: int

	for &pic_page, page_idx in pic_tier.pages {
		for &shelf in pic_page.shelves {
			too_small := shelf.slot_w < slot_w || shelf.h < slot_h
			full := shelf.used >= i32(len(shelf.owners))
			if too_small || full do continue

			wasteful := f32(shelf.slot_w * shelf.h) > f32(slot_w * slot_h) * PREVIEW_SLOT_WASTE
			if wasteful do continue

			smaller := best == nil || shelf.slot_w * shelf.h < best.slot_w * best.h
			if smaller {
				best = &shelf
				best_page = page_idx
			}
		}
	}

	if best != nil {
		for &slot_owner, slot_idx in best.owners {
			if slot_owner >= 0 do continue

			slot_owner = owner
			best.used += 1
			return i32(best_page), i32(slot_idx) * best.slot_w, best.y, true
		}
	}

	for &pic_page, page_idx in pic_tier.pages {
		if shelf_idx, found := page_shelf(&pic_page, slot_w, slot_h); found {
			shelf_y := shelf_claim(&pic_page, shelf_idx, owner)
			return i32(page_idx), 0, shelf_y, true
		}
	}

	if len(pic_tier.pages) < pic_tier.max_pages {
		new_page := Pic_Page {
			texture = gpu_create_texture(PREVIEW_PAGE_SIZE, PREVIEW_PAGE_SIZE, TEX_TARGET),
			shelves = make([dynamic]Pic_Shelf, 0, 32, state.allocator),
			fresh   = true,
		}
		append(&pic_tier.pages, new_page)

		new_page_idx := len(pic_tier.pages) - 1
		pic_page := &pic_tier.pages[new_page_idx]
		if shelf_idx, found := page_shelf(pic_page, slot_w, slot_h); found {
			shelf_y := shelf_claim(pic_page, shelf_idx, owner)
			return i32(new_page_idx), 0, shelf_y, true
		}
	}

	return 0, 0, 0, false
}

@(private = "file")
page_shelf :: proc(pic_page: ^Pic_Page, slot_w, slot_h: i32) -> (index: int, ok: bool) {
	for &shelf, shelf_idx in pic_page.shelves {
		if shelf.slot_w != 0 || shelf.h < slot_h {
			continue
		}

		if shelf.h > slot_h + slot_h / 2 + 8 {
			rest := Pic_Shelf {
				y = shelf.y + slot_h,
				h = shelf.h - slot_h,
			}
			shelf.h = slot_h
			inject_at(&pic_page.shelves, shelf_idx + 1, rest)
		}

		shelf_init(&pic_page.shelves[shelf_idx], slot_w)
		return shelf_idx, true
	}

	if pic_page.top + slot_h > PREVIEW_PAGE_SIZE {
		return 0, false
	}

	new_shelf := Pic_Shelf {
		y = pic_page.top,
		h = slot_h,
	}
	append(&pic_page.shelves, new_shelf)
	pic_page.top += slot_h

	new_shelf_idx := len(pic_page.shelves) - 1
	shelf_init(&pic_page.shelves[new_shelf_idx], slot_w)
	return new_shelf_idx, true
}

@(private = "file")
shelf_init :: proc(shelf: ^Pic_Shelf, slot_w: i32) {
	shelf.slot_w = slot_w
	shelf.used = 0

	slot_count := PREVIEW_PAGE_SIZE / slot_w
	if shelf.owners == nil {
		shelf.owners = make([dynamic]i32, 0, slot_count, state.allocator)
	}

	resize(&shelf.owners, int(slot_count))
	for &owner in shelf.owners {
		owner = -1
	}
}

@(private = "file")
shelf_claim :: proc(pic_page: ^Pic_Page, shelf_idx: int, owner: i32) -> i32 {
	shelf := &pic_page.shelves[shelf_idx]
	shelf.owners[0] = owner
	shelf.used = 1
	return shelf.y
}

@(private = "file")
tier_free :: proc(tier: Tier, page, x, y: i32) {
	pic_tier := &state.preview.tiers[tier]
	pic_tier.freed += 1
	pic_tier.exhausted = false

	pic_page := &pic_tier.pages[page]
	for &shelf, shelf_idx in pic_page.shelves {
		if shelf.y != y || shelf.slot_w == 0 {
			continue
		}

		slot_idx := x / shelf.slot_w
		out_of_range := slot_idx < 0 || int(slot_idx) >= len(shelf.owners)
		if out_of_range || shelf.owners[slot_idx] < 0 {
			return
		}

		shelf.owners[slot_idx] = -1
		shelf.used -= 1
		if shelf.used == 0 do shelf_release(pic_page, shelf_idx)
		return
	}
}

@(private = "file")
shelf_release :: proc(pic_page: ^Pic_Page, shelf_idx: int) {
	pic_page.shelves[shelf_idx].slot_w = 0
	clear(&pic_page.shelves[shelf_idx].owners)
	shelf_idx := shelf_idx

	next_idx := shelf_idx + 1
	if next_idx < len(pic_page.shelves) && pic_page.shelves[next_idx].slot_w == 0 {
		pic_page.shelves[shelf_idx].h += pic_page.shelves[next_idx].h
		delete(pic_page.shelves[next_idx].owners)
		ordered_remove(&pic_page.shelves, next_idx)
	}

	if shelf_idx > 0 && pic_page.shelves[shelf_idx - 1].slot_w == 0 {
		pic_page.shelves[shelf_idx - 1].h += pic_page.shelves[shelf_idx].h
		delete(pic_page.shelves[shelf_idx].owners)
		ordered_remove(&pic_page.shelves, shelf_idx)
		shelf_idx -= 1
	}

	if shelf_idx == len(pic_page.shelves) - 1 {
		pic_page.top = pic_page.shelves[shelf_idx].y
		delete(pic_page.shelves[shelf_idx].owners)
		pop(&pic_page.shelves)
	}
}

previews_flush :: proc() {
	prof.zone("previews flush")
	previews := &state.preview
	if len(previews.draws) == 0 do return

	dui.buffer_write(host.gpu, &host.previews, previews.batch.instances[:])

	for tier in Tier {
		for &pic_page, page_idx in previews.tiers[tier].pages {
			started := false

			for draw in previews.draws {
				if draw.page != page_idx || draw.tier != tier {
					continue
				}

				if !started {
					clear_color: Maybe(Color)
					if pic_page.fresh do clear_color = Color{}
					own := host_own()
					started = dui.pass_begin(
						host.gpu,
						pic_page.texture,
						clear = clear_color,
						own = own,
						buffer = &host.previews,
					)
					if !started do break
					pic_page.fresh = false
				}

				// A fill empties the picture's cell before it is drawn again.
				if draw.fill do dui.pass_replace(host.gpu, true)
				for command in previews.batch.commands[draw.first:][:draw.count] {
					drawn := command
					if draw.fill do drawn.used = 0
					dui.draw_commands(host.gpu, {drawn})
				}
				if draw.fill do dui.pass_replace(host.gpu, false)
			}

			if started do dui.pass_end(host.gpu)
		}
	}

	state.stats.instances += u32(len(previews.batch.instances))
	batch_begin(&previews.batch)
	clear(&previews.draws)
}

// Drops the pictures and live recordings of screens no frame shows, and the page textures that
// leaves empty. A page's pictures are kept when it closes, to come back to it fast: this is for
// when the canvas closes.
previews_forget :: proc() {
	previews := &state.preview
	if len(previews.draws) > 0 do return

	for id in 0 ..< i32(len(previews.screens)) {
		for tier in Tier {
			// Evicting a screen's last picture forgets it, which zeroes the record.
			screen := previews.screens[id]
			gone := screen.live || screen.key == ""
			if !gone && screen.pics[tier].page >= 0 do pic_evict(tier, id)
		}
	}

	for &pic_tier in previews.tiers {
		for len(pic_tier.pages) > 0 {
			last := &pic_tier.pages[len(pic_tier.pages) - 1]
			in_use := false
			for shelf in last.shelves {
				if shelf.used > 0 do in_use = true
			}
			if in_use do break

			gpu_delete_texture(last.texture)
			for shelf in last.shelves {
				delete(shelf.owners)
			}
			delete(last.shelves)
			pop(&pic_tier.pages)
		}
		pic_tier.exhausted = false
	}

	previews.plan_dirty = true
}

preview_memory :: proc() -> (base, detail: int, base_pages, detail_pages: int) {
	previews := &state.preview
	page_bytes := PREVIEW_PAGE_SIZE * PREVIEW_PAGE_SIZE * 4
	base_pages = len(previews.tiers[.Base].pages)
	detail_pages = len(previews.tiers[.Detail].pages)
	return base_pages * page_bytes, detail_pages * page_bytes, base_pages, detail_pages
}
