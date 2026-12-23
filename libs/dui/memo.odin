package dui

import "base:runtime"
import "core:mem"
import "core:slice"

MEMO_MAX_AGE :: 4

@(private)
Memo_Frame :: struct {
	cache:             ^Memo_Cache,
	node_idx:          i32,
	layers_before:     int,
	wakes_before:      int,
	has_gpu_before:    bool,
	box_motion_before: i32,
	stops_before:      int,
	states_before:     int,
	hidden_before:     int,
	text_style:        Text_Style,
}

@(private)
Memo_Cache :: struct {
	id:            Id,
	hash:          u64,
	box_hash:      u64,
	last_frame:    u64,
	painted_frame: u64,
	valid:         bool,
	// Environment fingerprint when recorded.
	text_style:    Text_Style,
	text_scale:    f32,
	density:       f32,
	rtl:           bool,
	inert:         bool,
	disabled:      bool,
	forced_colors: bool,
	see_through:   bool,
	// Layout results.
	pref_w, min_w: f32,
	pref_h, min_h: f32,
	x, y, w, h:    f32,
	place:         Memo_Place,
	clip:          Rect,
	clip_radii:    [4]f32,
	// None of it was outside the clip when recorded, so it can show again anywhere.
	whole:         bool,
	// How far what is in it sticks out of its box: left, top, right, bottom.
	sticks_out:    [4]f32,
	scroll_offset: Vec2,
	// Subtree flags.
	has_hit:       bool,
	has_focusable: bool,
	has_live:      bool,
	// Owned cached outputs.
	commands:      [dynamic]Command,
	gradients:     [dynamic]Gradient,
	cmd_strings:   [dynamic]u8,
	hits:          [dynamic]Hit,
	child_prevs:   [dynamic]Prev,
	// Where the last two replays put child_prevs: by frame parity, as ui.current alternates.
	prevs_kept:    [2]Prevs_Kept,
	a11y:          [dynamic]A11y_Node,
	a11y_parents:  [dynamic]i32,
	a11y_strings:  [dynamic]u8,
	a11y_has_set:  bool,
	// Where the last build put its a11y nodes, which the next build finds still there.
	a11y_kept:     A11y_Kept,
	state_ids:     [dynamic]Id,
	hidden_states: [dynamic]Id,
	focus_ids:     [dynamic]Id,
	focus_stops:   [dynamic]Focus_Entry,
}

// Where a memoized part was before rounding to device pixels: its size, how far past a pixel it was,
// and how much further it can be, from room[0] to room[1], with all in it rounding along with it.
@(private)
Memo_Place :: struct {
	size: Vec2,
	past: Vec2,
	room: [2]Vec2,
}

@(private)
Prevs_Kept :: struct {
	frame:       u64,
	at:          int,
	data:        rawptr,
	gen:         u64,
	pos:         [2]u32,
	clip:        [4]u32,
	scroller:    Id,
	scroll:      [2]u32,
	paint_frame: i32,
}

@(private)
A11y_Kept :: struct {
	frame:  u64,
	at:     int,
	parent: i32,
	pos:    [2]u32,
	clip:   [4]u32,
}

@(private)
memo_free :: proc(ui: ^UI, cache: ^Memo_Cache) {
	delete(cache.commands)
	delete(cache.gradients)
	delete(cache.cmd_strings)
	delete(cache.hits)
	delete(cache.child_prevs)
	delete(cache.a11y)
	delete(cache.a11y_parents)
	delete(cache.a11y_strings)
	delete(cache.state_ids)
	delete(cache.hidden_states)
	delete(cache.focus_ids)
	delete(cache.focus_stops)
	free(cache, ui.allocator)
}

@(private)
memos_destroy :: proc(ui: ^UI) {
	for _, cache in ui.memos {
		memo_free(ui, cache)
	}
	delete(ui.memos)
	delete(ui.memo_stack)
}

@(private)
gc_memos :: proc(ui: ^UI) {
	if len(ui.memos) == 0 do return

	dead: [dynamic]Id
	for id, cache in ui.memos {
		if cache.last_frame + MEMO_MAX_AGE < ui.frame {
			if dead == nil do dead = make([dynamic]Id, 0, 8, ui.temp)
			append(&dead, id)
		}
	}
	for id in dead {
		cache := ui.memos[id]
		delete_key(&ui.memos, id)
		memo_free(ui, cache)
	}
}

// Invalidates a specific memoized subtree so its body rebuilds on the next frame.
memo_invalidate :: proc(ui: ^UI, id: Id) {
	if cache, ok := ui.memos[id]; ok {
		cache.valid = false
	}
}

// Invalidates all memoized subtrees.
memo_clear :: proc(ui: ^UI) {
	for _, cache in ui.memos {
		cache.valid = false
	}
}

// Every byte of the box, so a field added to Box counts without being named here. What a string or
// a slice holds stands in for where it is.
@(private)
hash_box_memo :: proc(box: ^Box) -> u64 {
	plain := box^
	hash := hash_string(plain.image)
	for text in ([4]string{plain.svg, plain.role_name, plain.label, string(slice.to_bytes(plain.columns))}) {
		hash = mix(hash, hash_string(text))
	}
	plain.image = {}
	plain.svg = {}
	plain.role_name = {}
	plain.label = {}
	plain.columns = {}
	return mix(hash, hash_string(string(mem.ptr_to_bytes(&plain))))
}

@(private)
memo_has_id :: proc(ids: []Id, target: Id) -> bool {
	if target == 0 do return false
	for id in ids {
		if id == target do return true
	}
	return false
}

// A disabled box disables what it holds as it is built.
@(private)
memo_parent_disabled :: proc(ui: ^UI) -> bool {
	parent := parent_index(ui)
	return parent >= 0 && .Disabled in ui.nodes[parent].flags
}

@(private)
memo_can_hit :: proc(ui: ^UI, cache: ^Memo_Cache, hash, box_hash: u64) -> bool {
	if !cache.valid || cache.has_live do return false
	if cache.hash != hash || cache.box_hash != box_hash do return false
	if cache.text_style != current_text_style(ui) do return false
	if cache.text_scale != ui.system.text_scale do return false
	if cache.density != ui.density do return false
	if cache.rtl != ui.rtl do return false
	if cache.inert != (ui.inert > 0) do return false
	if cache.disabled != memo_parent_disabled(ui) do return false
	if cache.forced_colors != ui.system.forced_colors do return false
	if cache.see_through != ui.see_through do return false
	if ui.reveal != 0 && cache.has_focusable do return false
	if !cache.whole && len(ui.cull_stack) > 0 {
		// What was cut off at the view's edge may come into it.
		if ui.cull_stack[len(ui.cull_stack) - 1].scroll_offset != cache.scroll_offset do return false
	}
	if ui.drag.active || len(ui.sel_regions) > 0 || ui.locale.pseudo || ui.check_skips do return false

	if cache.has_focusable || cache.has_hit {
		// Assistive technology may be acting on a control inside, which must run to take it.
		for &ev in ui.events {
			if ev.kind == .A11y do return false
		}
	}
	if cache.has_focusable {
		if memo_has_id(cache.focus_ids[:], ui.focus) ||
		   memo_has_id(cache.focus_ids[:], ui.focus_before) {
			return false
		}
		for &ev in ui.events {
			if ev.kind == .Key && (ev.key == .Tab || ev.key == .F6) {
				return false
			}
		}
	}

	if cache.has_hit {
		if memo_has_id(cache.focus_ids[:], ui.hot) ||
		   memo_has_id(cache.focus_ids[:], ui.active) ||
		   memo_has_id(cache.focus_ids[:], ui.right_target) {
			return false
		}
		pad_rect := Rect{cache.x - 2, cache.y - 2, cache.w + 4, cache.h + 4}
		if pointer_in(ui, pad_rect) do return false
		if ui.pointer.wheel != {} do return false
		// A tip stays hidden until its control sees the pointer leave.
		for target in ui.tooltip.suppressed {
			if is_inside(ui, target, cache.id) do return false
		}
	}

	// What it held was freed while it was away, so it starts anew.
	for id in cache.state_ids {
		if id not_in ui.states do return false
	}
	return true
}

// Out of view a changed hash still says that the size may have changed.
@(private)
memo_try_cull :: proc(ui: ^UI, id: Id, hash: u64, box: Box) -> bool {
	if box.translate != {} do return false
	if cache, ok := ui.memos[id]; ok && cache.hash != hash do return false

	version := mix(hash, cull_version(box.height))
	return try_cull_fast(ui, id, box.position, box.width, box.span, version)
}

@(private)
memo_end :: #force_inline proc(
	ui: ^UI,
	hash: u64,
	box: Box,
	loc: runtime.Source_Code_Location,
	ok: bool,
) {
	if ok do memo_leave(ui)
}

// Caches the subtree inside this box while `hash` and its environment (size, clip, styles,
// pointer/focus state) stay unchanged. Returns true when the body should be built, false on a
// cache hit (replaying layout, paint commands, hit targets, and a11y nodes directly).
@(require_results, deferred_in_out = memo_end)
memo :: proc(ui: ^UI, hash: u64, box: Box = {}, loc := #caller_location) -> bool {
	b := box
	id := make_id(ui, loc, b.key)
	if memo_try_cull(ui, id, hash, b) do return false

	// Nested memo inside a recording outer memo acts as a plain box so the outer memo captures it.
	if len(ui.memo_stack) > 0 {
		return enter_box_ptr(ui, id, b)
	}

	// Don't memoize a container that itself has interactive looks, transforms, opacity, scroll, or draws.
	self_dynamic :=
		b.select_text ||
		b.hover != {} ||
		b.pressed != {} ||
		b.focus != {} ||
		b.disabled_look != {} ||
		b.transition != {} ||
		b.transform != {} ||
		(b.opacity > 0 && b.opacity < 1) ||
		len(b.image) > 0 ||
		len(b.svg) > 0 ||
		b.material != .None

	box_hash := hash_box_memo(&b)
	cache := ui.memos[id]
	if cache != nil {
		invariant(cache.id == id, "dui: memo cache is stored under another id")
	}
	if !self_dynamic && cache != nil && memo_can_hit(ui, cache, hash, box_hash) {
		node_idx, _ := add_node_ptr(ui, id, .Box, b)
		node := &ui.nodes[node_idx]
		node.bits += {.Memo_Hit}
		append(&ui.memo_nodes, node_idx)
		// The controls inside, whose hover the body would have asked for.
		for hit_id in cache.focus_ids do watch_hover(ui, hit_id)
		// And where focus can go: the nearest one takes it when the focused control goes away.
		for stop in cache.focus_stops {
			entry := stop
			entry.node = node_idx
			append(&ui.focus_order, entry)
		}
		cache.last_frame = ui.frame
		for sid in cache.state_ids {
			if entry, exists := &ui.states[sid]; exists {
				entry.frame = ui.frame
			}
		}
		append(&ui.hidden_states, ..cache.hidden_states[:])
		ui.last_id = id
		ui.last_node = node_idx
		return false
	}

	if cache == nil {
		cache = new(Memo_Cache, ui.allocator)
		cache.id = id
		cache.commands = make([dynamic]Command, 0, 16, ui.allocator)
		cache.gradients = make([dynamic]Gradient, 0, 0, ui.allocator)
		cache.cmd_strings = make([dynamic]u8, 0, 64, ui.allocator)
		cache.hits = make([dynamic]Hit, 0, 8, ui.allocator)
		cache.child_prevs = make([dynamic]Prev, 0, 16, ui.allocator)
		cache.a11y = make([dynamic]A11y_Node, 0, 8, ui.allocator)
		cache.a11y_parents = make([dynamic]i32, 0, 8, ui.allocator)
		cache.a11y_strings = make([dynamic]u8, 0, 64, ui.allocator)
		cache.state_ids = make([dynamic]Id, 0, 8, ui.allocator)
		cache.hidden_states = make([dynamic]Id, 0, 0, ui.allocator)
		cache.focus_ids = make([dynamic]Id, 0, 8, ui.allocator)
		cache.focus_stops = make([dynamic]Focus_Entry, 0, 0, ui.allocator)
		if ui.memos == nil {
			ui.memos = make(map[Id]^Memo_Cache, 8, ui.allocator)
		}
		ui.memos[id] = cache
	}

	cache.valid = false
	cache.hash = hash
	cache.box_hash = box_hash
	cache.last_frame = ui.frame
	cache.has_live = self_dynamic

	parent_style := current_text_style(ui)
	ok := enter_box_ptr(ui, id, b)
	if !ok do return false

	node_idx := ui.stack[len(ui.stack) - 1]
	ui.nodes[node_idx].bits += {.Memo_Record}
	if ui.memo_stack == nil {
		ui.memo_stack = make([dynamic]Memo_Frame, 0, 4, ui.allocator)
	}
	append(
		&ui.memo_stack,
		Memo_Frame {
			cache = cache,
			node_idx = node_idx,
			layers_before = len(ui.layers),
			wakes_before = ui.wakes,
			has_gpu_before = ui.has_gpu_region,
			box_motion_before = ui.box_motion_count,
			stops_before = len(ui.focus_order),
			states_before = len(ui.memo_states),
			hidden_before = len(ui.hidden_states),
			text_style = parent_style,
		},
	)
	return true
}

@(private)
memo_leave :: proc(ui: ^UI) {
	top_idx := ui.stack[len(ui.stack) - 1]
	is_record := .Memo_Record in ui.nodes[top_idx].bits
	leave_box(ui)
	if is_record {
		invariant(len(ui.memo_stack) > 0, "dui: memo stack is empty when a memo box closes")
	}
	if !is_record || len(ui.memo_stack) == 0 do return

	mf := pop(&ui.memo_stack)
	invariant(mf.node_idx == top_idx, "dui: memo frame does not match the box that closed")
	cache := mf.cache
	node := &ui.nodes[mf.node_idx]

	// Built lit up by a control in it that may be gone by now, and won't be when it's built again.
	lit := is_inside(ui, ui.hot, cache.id) || is_inside(ui, ui.active, cache.id)
	live :=
		cache.has_live ||
		lit ||
		len(ui.layers) != mf.layers_before ||
		ui.wakes != mf.wakes_before ||
		(ui.has_gpu_region && !mf.has_gpu_before) ||
		ui.box_motion_count != mf.box_motion_before

	has_hit := false
	has_focusable := false
	clear(&cache.focus_ids)
	clear(&cache.state_ids)
	clear(&cache.hidden_states)
	clear(&cache.focus_stops)

	if !live {
		LIVE_FLAGS :: Node_Flags {
			.Layer,
			.Scroll_X,
			.Scroll_Y,
			.Culled,
			.Rows,
			.Text_Input,
			.Selectable,
			.Drags,
		}
		LIVE_BITS :: Node_Bits {
			.Select_Text,
			.Has_Transform,
			.Has_Transition,
			.Has_Opacity,
			.Has_Draw,
			.Has_Image,
			.Has_Svg,
			.Has_Material,
			.Has_Size_Trans,
			.Has_Pos_Trans,
		}
		for idx in mf.node_idx ..= node.end {
			n := &ui.nodes[idx]
			interacting :=
				n.id == ui.hot || n.id == ui.active || n.id == ui.focus || n.id == ui.right_target
			if interacting || n.flags & LIVE_FLAGS != {} || n.bits & LIVE_BITS != {} {
				live = true
				break
			}
			if .Hit in n.flags || .Clickable in n.flags {
				has_hit = true
				append(&cache.focus_ids, n.id)
			}
			if .Focusable in n.flags {
				has_focusable = true
				if .Hit not_in n.flags && .Clickable not_in n.flags {
					append(&cache.focus_ids, n.id)
				}
			}
		}
	}

	if !live {
		append(&cache.focus_stops, ..ui.focus_order[mf.stops_before:])
		append(&cache.state_ids, ..ui.memo_states[mf.states_before:])
		append(&cache.hidden_states, ..ui.hidden_states[mf.hidden_before:])
	}
	cache.has_live = live
	if live {
		invariant(!cache.valid, "dui: live memo is marked valid")
	}
	cache.has_hit = has_hit
	cache.has_focusable = has_focusable
	cache.text_style = mf.text_style
	cache.text_scale = ui.system.text_scale
	cache.density = ui.density
	cache.rtl = ui.rtl
	cache.inert = ui.inert > 0
	cache.disabled = memo_parent_disabled(ui)
	cache.forced_colors = ui.system.forced_colors
	cache.see_through = ui.see_through
	if live {
		invariant(.Memo_Record in node.bits, "dui: live memo lost its record flag")
		node.bits -= {.Memo_Record}
		return
	}
	append(&ui.memo_nodes, mf.node_idx)
}

// Before rounding to pixels: notes where a part is recorded, and builds one again when what is in
// it would round otherwise than its box from where it is now.
@(private)
memo_check_place :: proc(ui: ^UI, node_idx: i32, density: f32) {
	node := &ui.nodes[node_idx]
	cache := ui.memos[node.id]
	past := memo_past_pixel({node.x, node.y}, density)
	if .Memo_Hit in node.bits {
		place := &cache.place
		moved := past - place.past
		resized := Vec2{node.w, node.h} - place.size
		same_size := abs(resized.x) < 1e-3 && abs(resized.y) < 1e-3
		fits_x := moved.x == 0 || (moved.x >= place.room[0].x && moved.x < place.room[1].x)
		fits_y := moved.y == 0 || (moved.y >= place.room[0].y && moved.y < place.room[1].y)
		if !same_size || !fits_x || !fits_y do cache.valid = false
		return
	}

	room := [2]Vec2{{-1, -1}, {1, 1}}
	for &inner in ui.nodes[node_idx:node.end + 1] {
		corners := [2]Vec2{{inner.x, inner.y}, {inner.x + inner.w, inner.y + inner.h}}
		// Text keeps its size, so only where it starts is rounded.
		count := 1 if inner.kind == .Text else 2
		for corner in corners[:count] {
			corner_past := memo_past_pixel(corner, density)
			room[0].x = max(room[0].x, -0.5 - corner_past.x)
			room[0].y = max(room[0].y, -0.5 - corner_past.y)
			room[1].x = min(room[1].x, 0.5 - corner_past.x)
			room[1].y = min(room[1].y, 0.5 - corner_past.y)
		}
	}
	cache.place = {{node.w, node.h}, past, room}
}

// How far past the device pixel it rounds to a point is, from -0.5 up to 0.5.
@(private = "file")
memo_past_pixel :: #force_inline proc(point: Vec2, density: f32) -> Vec2 {
	scaled := point * density
	return {scaled.x - round_f32(scaled.x), scaled.y - round_f32(scaled.y)}
}

@(private)
rect_inside :: proc(rect, clip: Rect) -> bool {
	return(
		rect.x >= clip.x &&
		rect.y >= clip.y &&
		rect.x + rect.w <= clip.x + clip.w &&
		rect.y + rect.h <= clip.y + clip.h \
	)
}

// Clear of the clip's edges and of its rounded corners.
@(private)
rect_uncut :: proc(ui: ^UI, rect, clip: Rect) -> bool {
	if !rect_inside(rect, clip) do return false

	return clip_radii_inside(clip, ui.paint_clip_radii, rect) == {}
}

@(private)
memo_record_paint :: proc(ui: ^UI, node_idx: i32, rect, clip: Rect, cmd_start, hit_start: int) {
	node := &ui.nodes[node_idx]
	cache, ok := ui.memos[node.id]
	if !ok || cache.has_live do return

	cmds := ui.commands[cmd_start:]
	// Bail out if any command kind isn't safe to replay directly.
	total_str := 0
	grad_count := 0
	for &c in cmds {
		#partial switch c.kind {
		case .Rect:
			if c.gradient != nil do grad_count += 1
		case .Text:
			total_str += len(c.text)
		case .Line, .Clip, .Shadow:
		case:
			cache.has_live = true
			cache.valid = false
			return
		}
	}

	// Text that only now got cut off, or no longer is, gains or loses its tip in the next build.
	for &inner in ui.nodes[node_idx + 1:node.end + 1] {
		if .Truncation_Tip not_in inner.bits do continue
		if (.Truncated in inner.flags) == (.Hit in inner.flags) do continue

		cache.has_live = true
		cache.valid = false
		return
	}

	cache.x, cache.y, cache.w, cache.h = rect.x, rect.y, rect.w, rect.h
	cache.clip = clip
	cache.clip_radii = ui.paint_clip_radii
	cache.scroll_offset = ui.paint_scroll
	cache.whole = rect_uncut(ui, rect, clip)
	cache.sticks_out = {}
	for prev in ui.current[node_idx + 1:node.end + 1] {
		if !cache.whole do break
		cache.whole = rect_uncut(ui, prev.rect, clip)
		out := &cache.sticks_out
		out[0] = max(out[0], rect.x - prev.rect.x)
		out[1] = max(out[1], rect.y - prev.rect.y)
		out[2] = max(out[2], prev.rect.x + prev.rect.w - rect.x - rect.w)
		out[3] = max(out[3], prev.rect.y + prev.rect.h - rect.y - rect.h)
	}
	cache.painted_frame = ui.frame

	// Copy commands, owning all text strings and gradients in cache buffers.
	resize(&cache.commands, len(cmds))
	resize(&cache.cmd_strings, total_str)
	resize(&cache.gradients, grad_count)
	str_at := 0
	grad_at := 0
	for i in 0 ..< len(cmds) {
		c := cmds[i]
		#partial switch c.kind {
		case .Rect:
			if c.gradient != nil {
				cache.gradients[grad_at] = c.gradient^
				c.gradient = &cache.gradients[grad_at]
				grad_at += 1
			}
		case .Text:
			n := len(c.text)
			if n > 0 {
				copy(cache.cmd_strings[str_at:str_at + n], c.text)
				c.text = string(cache.cmd_strings[str_at:str_at + n])
				str_at += n
			}
		}
		cache.commands[i] = c
	}
	invariant(str_at == total_str, "dui: copied memo strings do not match their total")
	invariant(grad_at == grad_count, "dui: copied memo gradients do not match their total")

	hits := ui.hits[hit_start:]
	resize(&cache.hits, len(hits))
	copy(cache.hits[:], hits)

	child_count := int(node.end - node_idx)
	cache.prevs_kept = {}
	resize(&cache.child_prevs, child_count)
	if child_count > 0 {
		copy(cache.child_prevs[:], ui.current[node_idx + 1:node.end + 1])
	}
}

@(private)
memo_child_prev :: #force_inline proc(
	ui: ^UI,
	cache: ^Memo_Cache,
	i: int,
	moved: bool,
	dx, dy: f32,
	clip: Rect,
) -> Prev {
	p := cache.child_prevs[i]
	if moved {
		p.rect.x += dx
		p.rect.y += dy
	}
	p.clip = clip
	p.scroller = ui.paint_scroller
	p.scroll_offset = ui.paint_scroll
	p.frame = ui.paint_frame
	return p
}

@(private)
memo_replay_paint :: proc(ui: ^UI, node_idx: i32, rect, clip: Rect, parent: Id) -> bool {
	node := &ui.nodes[node_idx]

	// Write wrapper's own Prev entry.
	parent_width := node.w
	if node.parent >= 0 do parent_width = ui.nodes[node.parent].w
	ui.current[node_idx] = Prev {
		id            = node.id,
		parent        = parent,
		scroller      = ui.paint_scroller,
		rect          = rect,
		clip          = clip,
		scroll_offset = ui.paint_scroll,
		parent_width  = parent_width,
		flags         = node.flags,
		frame         = ui.paint_frame,
		cursor        = node.cursor,
		snapped       = node.snapped,
	}

	cache, ok := ui.memos[node.id]
	if ok && cache.valid {
		invariant(!cache.has_live, "dui: live memo is replayed as valid")
	}
	if !ok || !cache.valid || cache.has_live {
		ui.dirty = true
		return false
	}
	if abs(rect.w - cache.w) > 0.01 || abs(rect.h - cache.h) > 0.01 {
		cache.valid = false
		ui.dirty = true
		return false
	}

	dx := rect.x - cache.x
	dy := rect.y - cache.y
	moved := abs(dx) > 0.001 || abs(dy) > 0.001
	same_clip :=
		abs(clip.x - cache.clip.x) <= 0.01 &&
		abs(clip.y - cache.clip.y) <= 0.01 &&
		abs(clip.w - cache.clip.w) <= 0.01 &&
		abs(clip.h - cache.clip.h) <= 0.01 &&
		ui.paint_clip_radii == cache.clip_radii
	cut_then := moved && !cache.whole
	out := cache.sticks_out
	all := Rect {
		rect.x - out[0],
		rect.y - out[1],
		rect.w + out[0] + out[2],
		rect.h + out[1] + out[3],
	}
	cut_now := !same_clip && (!cache.whole || !rect_uncut(ui, all, clip))
	if cut_then || cut_now {
		cache.valid = false
		ui.dirty = true
		return false
	}

	// Replay child Prev entries.
	if len(cache.child_prevs) > 0 {
		base := len(ui.current)
		non_zero_resize(&ui.current, base + len(cache.child_prevs))
		kept := Prevs_Kept {
			frame       = ui.frame,
			at          = base,
			data        = raw_data(ui.current),
			gen         = ui.prev_gen,
			pos         = transmute([2]u32)Vec2{rect.x, rect.y},
			clip        = transmute([4]u32)clip,
			scroller    = ui.paint_scroller,
			scroll      = transmute([2]u32)ui.paint_scroll,
			paint_frame = ui.paint_frame,
		}
		// The same ids as last frame in the same place, which prev_swap need not look at.
		last_frame := cache.prevs_kept[(ui.frame - 1) & 1]
		if last_frame.frame != 0 && last_frame.frame + 1 == ui.frame && last_frame.at == base {
			append(&ui.prev_same, [2]int{base, base + len(cache.child_prevs)})
		}
		// ui.current two frames ago, the same array, got the same records in the same place.
		slot := &cache.prevs_kept[ui.frame & 1]
		last := slot^
		slot^ = kept
		written := last.frame != 0 && last.frame + 2 == ui.frame
		last.frame = ui.frame
		if !written || last != kept {
			for i in 0 ..< len(cache.child_prevs) {
				ui.current[base + i] = memo_child_prev(ui, cache, i, moved, dx, dy, clip)
			}
		}
		when DUI_ASSERTS {
			for i in 0 ..< len(cache.child_prevs) {
				p := memo_child_prev(ui, cache, i, moved, dx, dy, clip)
				invariant(ui.current[base + i] == p, "dui: a kept memo record differs from its memo's")
			}
		}
	}

	// Replay Hit entries.
	if len(cache.hits) > 0 {
		for h in cache.hits {
			r := h.rect
			if moved {
				r.x += dx
				r.y += dy
			}
			r = rect_intersect(r, clip)
			if r.w > 0 && r.h > 0 {
				h2 := h
				h2.rect = r
				h2.frame = ui.paint_frame
				append(&ui.hits, h2)
			}
		}
	}

	// Replay draw commands.
	if len(cache.commands) > 0 {
		base := len(ui.commands)
		if base + len(cache.commands) > cap(ui.commands) {
			reserve(&ui.commands, max(base + len(cache.commands), cap(ui.commands) * 2))
		}
		non_zero_resize(&ui.commands, base + len(cache.commands))
		dst := ui.commands[base:]
		if !moved && same_clip {
			copy(dst, cache.commands[:])
		} else {
			for i in 0 ..< len(cache.commands) {
				c := cache.commands[i]
				#partial switch c.kind {
				case .Clip:
					outside := c.rect == cache.clip && c.clip_radii == cache.clip_radii
					if c.rect.w < 0 || outside {
						c.rect = clip
						c.clip_radii = ui.paint_clip_radii
						if clip == ui.full_clip && c.clip_radii == {} {
							c.rect = {0, 0, -1, -1}
						}
					} else {
						c.rect.x += dx
						c.rect.y += dy
						c.rect = rect_intersect(c.rect, clip)
					}
				case .Line:
					c.a.x += dx
					c.a.y += dy
					c.b.x += dx
					c.b.y += dy
				case .Group_Begin:
					if c.rect.w > 0 && c.rect.h > 0 {
						c.rect.x += dx
						c.rect.y += dy
						c.rect = rect_intersect(c.rect, clip)
						if c.rect.w <= 0 || c.rect.h <= 0 {
							c.rect = {-1, -1, -1, -1}
						}
					}
				case:
					c.rect.x += dx
					c.rect.y += dy
				}
				dst[i] = c
			}
		}
	}
	return true
}

@(private)
memo_record_a11y :: proc(ui: ^UI, node_idx: i32, a11y_start: int) {
	node := &ui.nodes[node_idx]
	cache, ok := ui.memos[node.id]
	if !ok || cache.has_live || cache.painted_frame != ui.frame do return
	invariant(cache.id == node.id, "dui: memo cache is stored under another id")

	src := ui.a11y[a11y_start:]
	total_str := 0
	for &a in src {
		if a.live != .Default && a.live != .Off ||
		   a.role == .Status ||
		   a.role == .Log ||
		   a.role == .Alert ||
		   len(a.described_by) > 0 ||
		   len(a.actions) > 0 ||
		   len(a.lines) > 0 ||
		   len(a.runs) > 0 {
			cache.has_live = true
			cache.valid = false
			return
		}
		total_str +=
			len(a.label) +
			len(a.role_name) +
			len(a.value) +
			len(a.description) +
			len(a.value_text) +
			len(a.placeholder) +
			len(a.shortcut)
	}

	resize(&cache.a11y, len(src))
	resize(&cache.a11y_parents, len(src))
	resize(&cache.a11y_strings, total_str)
	str_at := 0

	clone_into :: #force_inline proc(buf: []u8, at: ^int, s: string) -> string {
		n := len(s)
		if n == 0 do return ""
		copy(buf[at^:at^ + n], s)
		res := string(buf[at^:at^ + n])
		at^ += n
		return res
	}

	copy(cache.a11y[:], src)
	cache.a11y_has_set = false
	for &a, i in cache.a11y {
		rel_p := a.parent - i32(a11y_start)
		if rel_p < 0 do rel_p = -1
		cache.a11y_parents[i] = rel_p

		a.label = clone_into(cache.a11y_strings[:], &str_at, a.label)
		a.role_name = clone_into(cache.a11y_strings[:], &str_at, a.role_name)
		a.value = clone_into(cache.a11y_strings[:], &str_at, a.value)
		a.description = clone_into(cache.a11y_strings[:], &str_at, a.description)
		a.value_text = clone_into(cache.a11y_strings[:], &str_at, a.value_text)
		a.placeholder = clone_into(cache.a11y_strings[:], &str_at, a.placeholder)
		a.shortcut = clone_into(cache.a11y_strings[:], &str_at, a.shortcut)
		if a.role in SET_ROLES || a.place.pos > 0 do cache.a11y_has_set = true
	}
	invariant(str_at == total_str, "dui: cloned a11y strings do not match their total")

	cache.a11y_kept = {}
	cache.valid = true
}

@(private)
memo_replay_a11y :: proc(ui: ^UI, node_idx: i32, parent: i32, wf: ^A11y_Walk_Flags) {
	node := &ui.nodes[node_idx]
	cache, ok := ui.memos[node.id]
	if !ok || len(cache.a11y) == 0 do return

	dx := node.x - cache.x
	dy := node.y - cache.y
	moved := abs(dx) > 0.001 || abs(dy) > 0.001
	clip := ui.full_clip
	if int(node_idx) < len(ui.previous) && ui.previous[node_idx].id == node.id {
		clip = ui.previous[node_idx].clip
	}

	invariant(
		len(cache.a11y_parents) == len(cache.a11y),
		"dui: memo a11y parents do not match its a11y nodes",
	)
	when DUI_ASSERTS {
		for i in 0 ..< len(cache.a11y_parents) {
			rel_p := cache.a11y_parents[i]
			invariant(
				rel_p == -1 || (rel_p >= 0 && int(rel_p) < i),
				"dui: cached a11y parent is not an earlier node",
			)
		}
	}
	base := len(ui.a11y)
	if cache.a11y_has_set do wf.has_set = true

	// The last build put the same nodes in the same place, and nothing has written there since.
	kept := A11y_Kept {
		frame  = ui.frame,
		at     = base,
		parent = parent,
		pos    = transmute([2]u32)Vec2{node.x, node.y},
		clip   = transmute([4]u32)clip,
	}
	last := cache.a11y_kept
	cache.a11y_kept = kept
	last_build := last.frame != 0 && last.frame + 1 == ui.frame
	last.frame = ui.frame
	still_there := raw_data(ui.a11y) == wf.kept_data && base + len(cache.a11y) <= wf.kept_len
	if last_build && last == kept && still_there {
		non_zero_resize(&ui.a11y, base + len(cache.a11y))
		invariant(raw_data(ui.a11y) == wf.kept_data, "dui: kept a11y nodes moved")
		when DUI_ASSERTS {
			for i in 0 ..< len(cache.a11y) {
				a := cache.a11y[i]
				memo_a11y_place(&a, cache.a11y_parents[i], base, parent, moved, dx, dy, clip)
				kept_node := &ui.a11y[base + i]
				if a.role in SET_ROLES || a.place.pos > 0 {
					a.pos = kept_node.pos
					a.size = kept_node.size
				}
				invariant(
					runtime.memory_compare(&a, kept_node, size_of(A11y_Node)) == 0,
					"dui: a kept a11y node differs from its memo's",
				)
			}
		}
		if !cache.a11y_has_set {
			append(&wf.kept, [2]int{base, base + len(cache.a11y)})
		}
		return
	}

	if base + len(cache.a11y) > cap(ui.a11y) {
		reserve(&ui.a11y, max(base + len(cache.a11y), cap(ui.a11y) * 2))
	}
	non_zero_resize(&ui.a11y, base + len(cache.a11y))
	copy(ui.a11y[base:], cache.a11y[:])
	for &a, i in ui.a11y[base:] {
		memo_a11y_place(&a, cache.a11y_parents[i], base, parent, moved, dx, dy, clip)
	}
}

// Where a memo's a11y node goes in this build: its parent and its rect.
@(private)
memo_a11y_place :: #force_inline proc(
	a: ^A11y_Node,
	rel_p: i32,
	base: int,
	parent: i32,
	moved: bool,
	dx, dy: f32,
	clip: Rect,
) {
	a.parent = parent if rel_p < 0 else i32(base) + rel_p
	if moved && a.rect.w > 0 && a.rect.h > 0 {
		a.rect.x += dx
		a.rect.y += dy
		a.rect = rect_intersect(a.rect, clip)
		if a.rect.w <= 0 || a.rect.h <= 0 {
			a.rect.w = 0
			a.rect.h = 0
		}
	}
}
