package dui

import "base:runtime"

MEMO_MAX_AGE :: 4

@(private)
Memo_Frame :: struct {
	cache:             ^Memo_Cache,
	node_idx:          i32,
	layers_before:     int,
	next_frame_before: bool,
	wake_at_before:    f64,
	has_gpu_before:    bool,
	box_motion_before: i32,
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
	forced_colors: bool,
	see_through:   bool,
	// Layout results.
	pref_w, min_w: f32,
	pref_h, min_h: f32,
	x, y, w, h:    f32,
	clip:          Rect,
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
	a11y:          [dynamic]A11y_Node,
	a11y_parents:  [dynamic]i32,
	a11y_strings:  [dynamic]u8,
	state_ids:     [dynamic]Id,
	focus_ids:     [dynamic]Id,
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
	delete(cache.focus_ids)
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

@(private)
hash_box_memo :: proc(box: ^Box) -> u64 {
	h: u64 = 0x9e3779b97f4a7c15
	h = mix(h, u64(box.dir) | (u64(box.align) << 8) | (u64(box.justify) << 16) | (u64(box.position) << 24) | (u64(box.wrap) << 32) | (u64(box.clip) << 33) | (u64(box.disabled) << 34) | (u64(box.hidden) << 35))
	h = mix(h, u64(box.width.kind) | (u64(transmute(u32)box.width.value) << 32))
	h = mix(h, u64(transmute(u32)box.width.min) | (u64(transmute(u32)box.width.max) << 32))
	h = mix(h, u64(box.height.kind) | (u64(transmute(u32)box.height.value) << 32))
	h = mix(h, u64(transmute(u32)box.height.min) | (u64(transmute(u32)box.height.max) << 32))
	h = mix(h, u64(transmute(u32)box.padding.left) | (u64(transmute(u32)box.padding.top) << 32))
	h = mix(h, u64(transmute(u32)box.padding.right) | (u64(transmute(u32)box.padding.bottom) << 32))
	h = mix(h, u64(transmute(u32)box.gap) | (u64(transmute(u32)box.radius) << 32))
	h = mix(h, u64(transmute(u32)box.fill) | (u64(transmute(u32)box.border) << 32))
	h = mix(h, u64(transmute(u32)box.border_width) | (u64(transmute(u32)box.opacity) << 32))
	h = mix(h, u64(box.role) | (u64(box.cursor) << 8) | (u64(box.material) << 16) | (u64(box.border_style) << 24))
	if len(box.label) > 0 do h = mix(h, hash_string(box.label))
	return h
}

@(private)
memo_has_id :: proc(ids: []Id, target: Id) -> bool {
	if target == 0 do return false
	for id in ids {
		if id == target do return true
	}
	return false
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
	if cache.forced_colors != ui.system.forced_colors do return false
	if cache.see_through != ui.see_through do return false
	if ui.drag.active || len(ui.sel_regions) > 0 || ui.locale.pseudo || ui.check_skips do return false

	if cache.has_focusable {
		if memo_has_id(cache.focus_ids[:], ui.focus) || memo_has_id(cache.focus_ids[:], ui.focus_before) {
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
	}

	return true
}

@(private)
memo_end :: #force_inline proc(ui: ^UI, hash: u64, box: Box, loc: runtime.Source_Code_Location, ok: bool) {
	if ok do memo_leave(ui)
}

// Caches the subtree inside this box while `hash` and its environment (size, clip, styles,
// pointer/focus state) stay unchanged. Returns true when the body should be built, false on a
// cache hit (replaying layout, paint commands, hit targets, and a11y nodes directly).
@(require_results, deferred_in_out = memo_end)
memo :: proc(ui: ^UI, hash: u64, box: Box = {}, loc := #caller_location) -> bool {
	b := box
	id := make_id(ui, loc, b.key)
	if try_cull_fast(ui, id, b.position, b.width, b.span) do return false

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
	if !self_dynamic && cache != nil && memo_can_hit(ui, cache, hash, box_hash) {
		node_idx, _ := add_node_ptr(ui, id, .Box, b)
		node := &ui.nodes[node_idx]
		node.bits += {.Memo_Hit}
		cache.last_frame = ui.frame
		for sid in cache.state_ids {
			if entry, exists := &ui.states[sid]; exists {
				entry.frame = ui.frame
			}
		}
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
		cache.focus_ids = make([dynamic]Id, 0, 8, ui.allocator)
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
			cache             = cache,
			node_idx          = node_idx,
			layers_before     = len(ui.layers),
			next_frame_before = ui.next_frame,
			wake_at_before    = ui.wake_at,
			has_gpu_before    = ui.has_gpu_region,
			box_motion_before = ui.box_motion_count,
			text_style        = parent_style,
		},
	)
	return true
}

@(private)
memo_leave :: proc(ui: ^UI) {
	top_idx := ui.stack[len(ui.stack) - 1]
	is_record := .Memo_Record in ui.nodes[top_idx].bits
	leave_box(ui)
	if !is_record || len(ui.memo_stack) == 0 do return

	mf := pop(&ui.memo_stack)
	cache := mf.cache
	node := &ui.nodes[mf.node_idx]

	live :=
		cache.has_live ||
		len(ui.layers) != mf.layers_before ||
		(ui.next_frame && !mf.next_frame_before) ||
		ui.wake_at != mf.wake_at_before ||
		(ui.has_gpu_region && !mf.has_gpu_before) ||
		ui.box_motion_count != mf.box_motion_before

	has_hit := false
	has_focusable := false
	clear(&cache.focus_ids)
	clear(&cache.state_ids)

	if !live {
		LIVE_FLAGS :: Node_Flags{.Layer, .Scroll_X, .Scroll_Y, .Culled, .Rows, .Text_Input, .Selectable, .Drags}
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
			if n.flags & LIVE_FLAGS != {} || n.bits & LIVE_BITS != {} {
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
			if n.id in ui.states {
				append(&cache.state_ids, n.id)
			}
		}
	}

	cache.has_live = live
	cache.has_hit = has_hit
	cache.has_focusable = has_focusable
	cache.text_style = mf.text_style
	cache.text_scale = ui.system.text_scale
	cache.density = ui.density
	cache.rtl = ui.rtl
	cache.inert = ui.inert > 0
	cache.forced_colors = ui.system.forced_colors
	cache.see_through = ui.see_through
	if live {
		node.bits -= {.Memo_Record}
	}
}

@(private)
memo_record_paint :: proc(
	ui: ^UI,
	node_idx: i32,
	rect, clip: Rect,
	cmd_start, hit_start: int,
) {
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

	cache.x, cache.y, cache.w, cache.h = rect.x, rect.y, rect.w, rect.h
	cache.clip = clip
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

	hits := ui.hits[hit_start:]
	resize(&cache.hits, len(hits))
	copy(cache.hits[:], hits)

	child_count := int(node.end - node_idx)
	resize(&cache.child_prevs, child_count)
	if child_count > 0 {
		copy(cache.child_prevs[:], ui.current[node_idx + 1:node.end + 1])
	}
}

@(private)
memo_replay_paint :: proc(ui: ^UI, node_idx: i32, rect, clip: Rect, parent: Id) -> bool {
	node := &ui.nodes[node_idx]
	cache, ok := ui.memos[node.id]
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
		abs(clip.h - cache.clip.h) <= 0.01
	if !same_clip {
		inside_now :=
			rect.x >= clip.x &&
			rect.y >= clip.y &&
			rect.x + rect.w <= clip.x + clip.w &&
			rect.y + rect.h <= clip.y + clip.h
		inside_old :=
			cache.x >= cache.clip.x &&
			cache.y >= cache.clip.y &&
			cache.x + cache.w <= cache.clip.x + cache.clip.w &&
			cache.y + cache.h <= cache.clip.y + cache.clip.h
		if !inside_now || !inside_old {
			cache.valid = false
			ui.dirty = true
			return false
		}
	}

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
	}

	// Replay child Prev entries.
	if len(cache.child_prevs) > 0 {
		base := len(ui.current)
		non_zero_resize(&ui.current, base + len(cache.child_prevs))
		for i in 0 ..< len(cache.child_prevs) {
			p := cache.child_prevs[i]
			if moved {
				p.rect.x += dx
				p.rect.y += dy
			}
			p.clip = clip
			p.scroller = ui.paint_scroller
			p.scroll_offset = ui.paint_scroll
			p.frame = ui.paint_frame
			ui.current[base + i] = p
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
					if c.rect.w < 0 || c.rect == cache.clip {
						c.rect = clip if clip != ui.full_clip else Rect{0, 0, -1, -1}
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

	src := ui.a11y[a11y_start:]
	total_str := 0
	for &a in src {
		if a.live != .Default && a.live != .Off ||
		   a.role == .Status || a.role == .Log || a.role == .Alert ||
		   len(a.described_by) > 0 || len(a.actions) > 0 || len(a.lines) > 0 || len(a.runs) > 0 {
			cache.has_live = true
			cache.valid = false
			return
		}
		total_str += len(a.label) + len(a.role_name) + len(a.value) + len(a.description) +
			len(a.value_text) + len(a.placeholder) + len(a.shortcut)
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

	for i in 0 ..< len(src) {
		a := src[i]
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
		cache.a11y[i] = a
	}

	cache.valid = true
}

@(private)
memo_replay_a11y :: proc(ui: ^UI, node_idx: i32, parent: i32) {
	node := &ui.nodes[node_idx]
	cache, ok := ui.memos[node.id]
	if !ok || len(cache.a11y) == 0 do return

	dx := node.x - cache.x
	dy := node.y - cache.y
	moved := abs(dx) > 0.001 || abs(dy) > 0.001

	base := len(ui.a11y)
	if base + len(cache.a11y) > cap(ui.a11y) {
		reserve(&ui.a11y, max(base + len(cache.a11y), cap(ui.a11y) * 2))
	}
	non_zero_resize(&ui.a11y, base + len(cache.a11y))
	for i in 0 ..< len(cache.a11y) {
		a := cache.a11y[i]
		rel_p := cache.a11y_parents[i]
		a.parent = parent if rel_p < 0 else i32(base) + rel_p
		if moved && a.rect.w > 0 && a.rect.h > 0 {
			a.rect.x += dx
			a.rect.y += dy
		}
		ui.a11y[base + i] = a
	}
}
