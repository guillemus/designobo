package dui

import "core:slice"
import "core:strings"

Sel_Frame :: struct {
	node:  i32,
	items: int,
}

Sel_Pt :: struct {
	id:  Id,
	off: int,
}

@(private)
Sel_Pending :: enum {
	None,
	Copy,
	All,
	To_Start,
	To_End,
}

@(private)
Region_Sel :: struct {
	anchor:      Sel_Pt,
	head:        Sel_Pt,
	mode:        int,
	drag_a:      Sel_Pt,
	drag_b:      Sel_Pt,
	pending:     Sel_Pending,
	menu_open:   bool,
	granularity: int,
	goal_x:      f32,
	has_goal:    bool,
	primary_a:   Sel_Pt,
	primary_b:   Sel_Pt,
	// Where in the text the pointer holding it was last found.
	held_at:     Sel_Pt,
	// When dragging past an edge last scrolled.
	auto_time:   f64,
}

REGION_TAG :: 0x5e1ec
SEL_MODE_CHAR :: 1
SEL_MODE_WORD :: 2
SEL_MODE_LINE :: 3
SEL_ROW_WEIGHT :: 100000
AUTOSCROLL_MAX_STEP :: 80
AUTOSCROLL_SPEED :: 0.5
AUTOSCROLL_WAKE :: 0.016

@(private)
region_state :: proc(ui: ^UI, id: Id) -> ^Region_Sel {
	region, _ := get_state(ui, sub_id(id, REGION_TAG), Region_Sel)
	return region
}

@(private)
region_begin_ptr :: proc(
	ui: ^UI,
	id: Id,
	#by_ptr box: Box,
	dir_override: Maybe(Dir) = nil,
	default_grid := false,
) {
	new_node_idx := enter_node_ptr(
		ui,
		id,
		box,
		{.Clickable, .Focusable, .Hit, .Selectable, .No_Tab},
		dir_override,
		default_grid,
	)

	region := region_state(ui, id)
	if region.anchor.id != 0 {
		append(&ui.sel_pins, region.anchor.id)
		append(&ui.sel_pins, region.head.id)
	}

	append(&ui.sel_regions, Sel_Frame{node = new_node_idx, items = len(ui.sel_items)})
}

@(private)
region_begin :: proc(ui: ^UI, id: Id, #by_ptr box: Box) {
	region_begin_ptr(ui, id, box)
}

@(private)
sel_register :: #force_inline proc(ui: ^UI, node_idx: i32) {
	if len(ui.sel_regions) > 0 do append(&ui.sel_items, node_idx)
}

@(private)
sel_index :: proc(ui: ^UI, items: []i32, id: Id) -> int {
	for node_idx, item_idx in items {
		if ui.nodes[node_idx].id == id do return item_idx
	}
	return -1
}

@(private)
sel_before :: proc(ui: ^UI, items: []i32, a, b: Sel_Pt) -> bool {
	a_idx := sel_index(ui, items, a.id)
	b_idx := sel_index(ui, items, b.id)
	if a_idx != b_idx do return a_idx < b_idx

	return a.off < b.off
}

@(private)
sel_text_w :: proc(node: ^Node, rect: Rect) -> f32 {
	return rect.w - node.pad.left - node.pad.right
}

@(private)
sel_offset :: proc(ui: ^UI, node: ^Node, rect: Rect, pos: Vec2) -> int {
	nt := node_text(ui, node)
	if nt == nil do return 0

	text_w := sel_text_w(node, rect)
	text_origin := Vec2{rect.x + node.pad.left, rect.y + node.pad.top}
	local := pos - text_origin

	if nt.spans != nil {
		wrap_w: f32 = 0
		if .Wrap in node.bits do wrap_w = max(text_w, 1)

		rich_layout := layout_rich_node(ui, node, wrap_w)
		return rich_offset_at(ui, rich_layout, local, text_w, node.text_align)
	}

	wrap_w: f32 = 0
	if .Wrap in node.bits do wrap_w = text_w

	text_layout := layout_text(ui, nt.text, nt.style, wrap_w, ui.temp)
	align_text(text_layout, text_w, node.text_align)
	return offset_at(text_layout, local)
}

@(private)
distance_outside :: proc(value, start, size: f32) -> f32 {
	if value < start do return start - value
	if value > start + size do return value - start - size

	return 0
}

@(private)
sel_hit :: proc(ui: ^UI, items: []i32, pos: Vec2) -> (Sel_Pt, bool) {
	best_idx: i32 = -1
	best_distance := max(f32)
	best_rect: Rect

	for node_idx in items {
		node_id := ui.nodes[node_idx].id
		previous := prev_get(ui, node_id) or_continue
		rect := previous.rect

		distance_y := distance_outside(pos.y, rect.y, rect.h)
		distance_x := distance_outside(pos.x, rect.x, rect.w)
		distance := distance_y * SEL_ROW_WEIGHT + distance_x
		if distance < best_distance {
			best_distance = distance
			best_idx = node_idx
			best_rect = rect
		}
	}

	if best_idx < 0 do return {}, false

	node := &ui.nodes[best_idx]
	if pos.y < best_rect.y do return {node.id, 0}, true

	if pos.y > best_rect.y + best_rect.h {
		nt := node_text(ui, node)
		nlen := len(nt.text) if nt != nil else 0
		return {node.id, nlen}, true
	}

	nt := node_text(ui, node)
	text_len := len(nt.text) if nt != nil else 0
	off := sel_offset(ui, node, best_rect, pos)
	invariant(off >= 0 && off <= text_len, "dui: hit-tested text offset is out of range")
	return {node.id, off}, true
}

@(private)
sel_over_text :: proc(ui: ^UI, items: []i32, pos: Vec2) -> bool {
	for node_idx in items {
		node := &ui.nodes[node_idx]
		previous := prev_get(ui, node.id) or_continue
		if !rect_contains(previous.rect, pos) do continue

		nt := node_text(ui, node)
		if nt == nil do continue

		text_w := sel_text_w(node, previous.rect)
		text_origin := Vec2{previous.rect.x + node.pad.left, previous.rect.y + node.pad.top}
		local := pos - text_origin

		if nt.spans != nil {
			wrap_w: f32 = 0
			if .Wrap in node.bits do wrap_w = max(text_w, 1)

			rich_layout := layout_rich_node(ui, node, wrap_w)
			for line in rich_layout.lines {
				line_x := rich_line_x(rich_layout, line, text_w, node.text_align)
				inside_y := local.y >= line.y && local.y < line.y + line.h
				inside_x := local.x >= line_x && local.x < line_x + line.width
				if inside_y && inside_x do return true
			}
			continue
		}

		wrap_w: f32 = 0
		if .Wrap in node.bits do wrap_w = text_w

		text_layout := layout_text(ui, nt.text, nt.style, wrap_w, ui.temp)
		align_text(text_layout, text_w, node.text_align)
		for line in text_layout.lines {
			line_x := line.x
			inside_y := local.y >= line.y && local.y < line.y + text_layout.line_h
			inside_x := local.x >= line_x && local.x < line_x + line.width
			if inside_y && inside_x do return true
		}
	}
	return false
}

@(private)
sel_word :: proc(ui: ^UI, items: []i32, point: Sel_Pt, mode: int) -> (Sel_Pt, Sel_Pt) {
	item_idx := sel_index(ui, items, point.id)
	if item_idx < 0 do return point, point

	node_idx := items[item_idx]
	nt := node_text(ui, &ui.nodes[node_idx])
	text := nt.text if nt != nil else ""
	at := min(point.off, len(text))
	if mode == SEL_MODE_LINE {
		return {point.id, para_start(text, at)}, {point.id, para_end(text, at)}
	}

	word_start, word_end := word_at(text, at)
	return {point.id, word_start}, {point.id, word_end}
}

@(private)
sel_autoscroll :: proc(ui: ^UI, region: ^Region_Sel) {
	for stack_idx := len(ui.stack) - 1; stack_idx >= 0; stack_idx -= 1 {
		node_idx := ui.stack[stack_idx]
		node := &ui.nodes[node_idx]
		if .Scroll_Y not_in node.flags do continue

		previous, ok := prev_get(ui, node.id)
		scroll := scroll_state(ui, node.id)
		if !ok || scroll == nil do return

		pointer_y := pointer_pos(ui).y
		overshoot: f32
		if pointer_y < previous.rect.y {
			overshoot = pointer_y - previous.rect.y
		}
		if pointer_y > previous.rect.y + previous.rect.h {
			overshoot = pointer_y - previous.rect.y - previous.rect.h
		}
		if overshoot == 0 do return

		max_scroll := max_offset(scroll)
		step := clamp(overshoot, -AUTOSCROLL_MAX_STEP, AUTOSCROLL_MAX_STEP) * AUTOSCROLL_SPEED
		new_offset := clamp(scroll.offset.y + step, 0, max_scroll.y)
		if new_offset == scroll.offset.y do return

		// At its own pace, not once a build: each would scroll on and select more.
		if ui.time < region.auto_time + AUTOSCROLL_WAKE {
			wake(ui, region.auto_time + AUTOSCROLL_WAKE)
			return
		}
		region.auto_time = ui.time
		scroll.offset.y = new_offset
		scroll.last_active = ui.time
		ui.dirty = true
		wake(ui, ui.time + AUTOSCROLL_WAKE)
		return
	}
}

@(private)
region_end :: proc(ui: ^UI) {
	invariant(len(ui.sel_regions) > 0, "dui: region_end called with no selection region open")
	frame := pop(&ui.sel_regions)
	invariant(frame.items >= 0 && frame.items <= len(ui.sel_items), "dui: selection frame items index is out of range")
	region_node := frame.node
	items := ui.sel_items[frame.items:]
	id := ui.nodes[region_node].id
	region := region_state(ui, id)

	ui.last_id = id
	ui.last_node = region_node
	result := interact(ui, id)
	if result.right_clicked {
		set_focus(ui, id, false)
		result.focused = true
	}

	// A selection cleared while the button is held ends the drag too, until the next press.
	anchor_gone := sel_index(ui, items, region.anchor.id) < 0
	head_gone := sel_index(ui, items, region.head.id) < 0
	if region.anchor.id != 0 && (anchor_gone || head_gone) {
		region.anchor = {}
		region.head = {}
		region.mode = 0
	}

	pressed_outside := (ui.pointer.pressed[.Left] || ui.pointer.pressed[.Right]) && !result.hovered
	focus_outside := ui.focus != 0 && ui.focus != id && !is_inside(ui, ui.focus, id)
	if region.anchor.id != 0 && !region.menu_open && (pressed_outside || focus_outside) {
		region.anchor = {}
		region.head = {}
		region.mode = 0
		ui.dirty = true
	}

	if result.pressed && ui.pointer.pressed[.Left] {
		if point, ok := sel_hit(ui, items, pointer_pos(ui)); ok {
			region.has_goal = false
			switch {
			case ui.pointer.clicks >= 2:
				mode := SEL_MODE_WORD
				if ui.pointer.clicks >= 3 do mode = SEL_MODE_LINE
				region.anchor, region.head = sel_word(ui, items, point, mode)
				region.mode = mode
				region.granularity = mode
				region.drag_a = region.anchor
				region.drag_b = region.head
			case .Shift in ui.mods && region.anchor.id != 0 && region.granularity > SEL_MODE_CHAR:
				unit_start, unit_end := sel_word(ui, items, point, region.granularity)
				if sel_before(ui, items, unit_start, region.drag_a) {
					region.anchor = region.drag_b
					region.head = unit_start
				} else {
					region.anchor = region.drag_a
					region.head = unit_end
				}
				region.mode = region.granularity
			case:
				if .Shift in ui.mods && region.anchor.id != 0 {
					region.head = point
				} else {
					region.anchor = point
					region.head = point
				}
				region.mode = SEL_MODE_CHAR
				region.granularity = SEL_MODE_CHAR
				region.drag_a = region.anchor
				region.drag_b = region.head
			}
		}
	} else if ui.active == id && ui.pointer.down[.Left] && region.mode != 0 {
		sel_autoscroll(ui, region)
		// In every build, as the wheel may move the text under a pointer that is still.
		if point, ok := sel_hit(ui, items, pointer_pos(ui)); ok {
			region.held_at = point
			before := [2]Sel_Pt{region.anchor, region.head}
			if region.mode == SEL_MODE_CHAR {
				region.head = point
			} else {
				word_start, word_end := sel_word(ui, items, point, region.mode)
				if sel_before(ui, items, word_start, region.drag_a) {
					region.anchor = region.drag_b
					region.head = word_start
				} else {
					region.anchor = region.drag_a
					region.head = word_end
				}
			}
			if before != {region.anchor, region.head} do ui.dirty = true
		}
	}

	if !ui.pointer.down[.Left] do region.mode = 0

	region_node_ptr := &ui.nodes[region_node]
	selecting := ui.active == id && region.mode != 0
	if region_node_ptr.cursor == .Default || selecting {
		// Whether the pointer is over text waits for where this build puts it.
		if (selecting || result.hovered) && ui.cursor_region == 0 {
			ui.cursor_region = id
			ui.cursor_items = slice.clone(items, ui.temp)
			ui.cursor_held = selecting && !ui.pointer.pressed[.Left]
		}
	}

	has_selection := region.anchor.id != 0 && region.anchor != region.head
	if result.focused || ui.focus == 0 {
		primary := primary_mod(ui)
		if has_selection && key_pressed(ui, .C, {primary}) {
			region.pending = .Copy
		}
		if key_pressed(ui, .A, {primary}) {
			region.pending = .All
		}
	}

	if result.focused && region.anchor.id != 0 {
		region_keys(ui, items, region)
	}

	menu_action, menu_open := text_menu(ui, {copy = has_selection, all = len(items) > 0})
	region.menu_open = menu_open
	#partial switch menu_action {
	case .Copy:
		region.pending = .Copy
	case .Select_All:
		region.pending = .All
	}

	if region.pending != .None {
		if ui.no_cull || ui.cull_disabled {
			if len(items) > 0 {
				first_node := &ui.nodes[items[0]]
				first := Sel_Pt{first_node.id, 0}
				last_node_idx := items[len(items) - 1]
				last_node := &ui.nodes[last_node_idx]
				last_nt := node_text(ui, last_node)
				last := Sel_Pt{last_node.id, len(last_nt.text) if last_nt != nil else 0}
				#partial switch region.pending {
				case .All:
					region.anchor = first
					region.head = last
				case .To_Start:
					region.head = first
				case .To_End:
					region.head = last
				}
			}

			if region.pending == .Copy {
				sel_copy_region(ui, items, region)
			}
			region.pending = .None
			ui.dirty = true
		} else {
			ui.full_next = true
			ui.dirty = true
		}
	}

	// On Linux the selection is the PRIMARY selection, for a middle click to paste.
	if ui.host.platform == .Linux && ui.host.primary_set != nil && has_selection {
		if region.anchor != region.primary_a || region.head != region.primary_b {
			text, _, ok := sel_region_text(ui, items, region)
			if ok && len(text) > 0 {
				ui.host.primary_set(ui.host.user, text)
				region.primary_a = region.anchor
				region.primary_b = region.head
			}
		}
	}

	invariant((region.anchor.id == 0) == (region.head.id == 0), "dui: selection anchor and head are not cleared together")
	sel_mark(ui, items, region)
}

@(private)
region_range :: proc(ui: ^UI, items: []i32, region: ^Region_Sel) -> (int, int, Sel_Pt, Sel_Pt) {
	if region.anchor.id == 0 || region.anchor == region.head {
		return -1, -1, {}, {}
	}

	start := region.anchor
	end := region.head
	if sel_before(ui, items, end, start) {
		start, end = end, start
	}

	start_idx := sel_index(ui, items, start.id)
	end_idx := sel_index(ui, items, end.id)
	invariant(start_idx >= 0 && end_idx >= 0, "dui: a selection endpoint is not in the region's items")
	invariant(start_idx <= end_idx, "dui: selection range is reversed")
	invariant(start_idx < len(items) && end_idx < len(items), "dui: selection range item is out of bounds")
	return start_idx, end_idx, start, end
}

@(private)
item_bounds :: proc(
	item_idx, start_idx, end_idx: int,
	start, end: Sel_Pt,
	text_len: int,
) -> (
	int,
	int,
) {
	lo := 0
	if item_idx == start_idx do lo = start.off

	hi := text_len
	if item_idx == end_idx do hi = end.off

	return lo, hi
}

@(private)
sel_mark :: proc(ui: ^UI, items: []i32, region: ^Region_Sel) {
	start_idx, end_idx, start, end := region_range(ui, items, region)
	if start_idx < 0 || end_idx < 0 {
		return
	}

	for item_idx in start_idx ..= end_idx {
		node_idx := items[item_idx]
		node := &ui.nodes[node_idx]
		nt := node_text_mut(ui, node)
		text_len := len(nt.text)
		lo, hi := item_bounds(item_idx, start_idx, end_idx, start, end, text_len)
		nt.sel_lo = i32(clamp(lo, 0, text_len))
		nt.sel_hi = i32(clamp(hi, 0, text_len))
		invariant(nt.sel_lo >= 0 && nt.sel_lo <= nt.sel_hi && int(nt.sel_hi) <= text_len, "dui: marked selection range is out of the text")
	}
}

@(private)
sel_copy_region :: proc(ui: ^UI, items: []i32, region: ^Region_Sel) {
	if text, html, ok := sel_region_text(ui, items, region); ok {
		set_clipboard(ui, text, html)
	}
}

@(private)
sel_region_text :: proc(ui: ^UI, items: []i32, region: ^Region_Sel) -> (string, string, bool) {
	start_idx, end_idx, start, end := region_range(ui, items, region)
	if start_idx < 0 || end_idx < 0 {
		return "", "", false
	}

	copied := strings.builder_make(ui.temp)
	html := strings.builder_make(ui.temp)
	styled := false
	for item_idx in start_idx ..= end_idx {
		node_idx := items[item_idx]
		node := &ui.nodes[node_idx]
		nt := node_text(ui, node)
		text := nt.text if nt != nil else ""
		spans := nt.spans if nt != nil else nil
		part_start, part_end := item_bounds(item_idx, start_idx, end_idx, start, end, len(text))
		part_start = clamp(part_start, 0, len(text))
		part_end = clamp(part_end, part_start, len(text))

		if item_idx > start_idx {
			separator := sel_separator(ui, items[item_idx - 1], node_idx)
			strings.write_string(&copied, separator)
			html_separator := "<br>"
			if separator == "\t" do html_separator = " "
			strings.write_string(&html, html_separator)
		}

		part_text := text[part_start:part_end]
		strings.write_string(&copied, part_text)
		if part := spans_html(ui, spans, part_start, part_end); part != "" {
			strings.write_string(&html, part)
			styled = true
		} else {
			write_html_text(&html, part_text)
		}
	}

	html_text := ""
	if styled do html_text = strings.to_string(html)

	return strings.to_string(copied), html_text, true
}

@(private)
sel_separator :: proc(ui: ^UI, before_idx, after_idx: i32) -> string {
	before_node := &ui.nodes[before_idx]
	after_node := &ui.nodes[after_idx]
	bnt := node_text(ui, before_node)
	size := bnt.style.size if bnt != nil else 0
	if size <= 0 do size = ui.styles.text.size

	if before_node.parent >= 0 && before_node.parent == after_node.parent {
		parent := &ui.nodes[before_node.parent]
		if parent.dir == .Row do return "\t"
		if parent.gap >= size * 0.75 do return "\n\n"

		return "\n"
	}

	before, before_ok := prev_get(ui, before_node.id)
	after, after_ok := prev_get(ui, after_node.id)
	if !before_ok || !after_ok {
		return "\n"
	}

	a := before.rect
	b := after.rect
	same_row := b.y < a.y + a.h && a.y < b.y + b.h && b.x >= a.x + a.w - 0.5
	if same_row do return "\t"

	if b.y - (a.y + a.h) >= size * 0.75 {
		return "\n\n"
	}

	return "\n"
}

@(private)
sel_caret :: proc(ui: ^UI, items: []i32, point: Sel_Pt) -> (Vec2, f32, bool) {
	item_idx := sel_index(ui, items, point.id)
	if item_idx < 0 do return {}, 0, false

	node_idx := items[item_idx]
	node := &ui.nodes[node_idx]
	previous, has_previous := prev_get(ui, node.id)
	if !has_previous do return {}, 0, false

	nt := node_text(ui, node)
	if nt == nil do return {}, 0, false

	rect := previous.rect
	text_w := sel_text_w(node, rect)
	origin := Vec2{rect.x + node.pad.left, rect.y + node.pad.top}

	if nt.spans != nil {
		wrap_w: f32 = 0
		if .Wrap in node.bits do wrap_w = max(text_w, 1)

		rich_layout := layout_rich_node(ui, node, wrap_w)
		for pass in 0 ..< 2 {
			for line in rich_layout.lines {
				for frag in rich_layout.frags[line.first:line.first + line.count] {
					span_base := int(rich_layout.base[frag.span])
					start := span_base + int(frag.start)
					end := span_base + int(frag.end)
					inside := point.off > start && point.off <= end
					if pass == 1 {
						inside = point.off >= start && point.off <= end
					}
					if !inside do continue

					x := rich_line_x(rich_layout, line, text_w, node.text_align) + frag.x
					x += rich_frag_x(ui, rich_layout, frag, i32(point.off - span_base))
					return origin + {x, line.y}, line.h, true
				}
			}
		}

		if len(rich_layout.lines) > 0 {
			line := rich_layout.lines[len(rich_layout.lines) - 1]
			return origin + {0, line.y}, line.h, true
		}

		return origin, line_height_of(nt.style), true
	}

	wrap_w: f32 = 0
	if .Wrap in node.bits do wrap_w = text_w

	text_layout := layout_text(ui, nt.text, nt.style, wrap_w, ui.temp)
	align_text(text_layout, text_w, node.text_align)
	caret := caret_pos(text_layout, point.off)
	return origin + caret, text_layout.line_h, true
}

@(private)
sel_step :: proc(ui: ^UI, items: []i32, point: Sel_Pt, forward: bool, word: bool) -> Sel_Pt {
	item_idx := sel_index(ui, items, point.id)
	if item_idx < 0 do return point

	node_idx := items[item_idx]
	nt := node_text(ui, &ui.nodes[node_idx])
	text := nt.text if nt != nil else ""
	at := min(point.off, len(text))

	if forward && at >= len(text) && item_idx + 1 < len(items) {
		next_idx := items[item_idx + 1]
		next := &ui.nodes[next_idx]
		if !word do return {next.id, 0}

		nnt := node_text(ui, next)
		ntext := nnt.text if nnt != nil else ""
		return {next.id, word_right(ntext, 0)}
	}

	if !forward && at <= 0 && item_idx > 0 {
		previous_idx := items[item_idx - 1]
		previous := &ui.nodes[previous_idx]
		pnt := node_text(ui, previous)
		ptext := pnt.text if pnt != nil else ""
		previous_end := len(ptext)
		if !word do return {previous.id, previous_end}

		return {previous.id, word_left(ptext, previous_end)}
	}

	switch {
	case forward && word:
		return {point.id, word_right(text, at)}
	case forward:
		return {point.id, next_grapheme(text, at)}
	case word:
		return {point.id, word_left(text, at)}
	}

	return {point.id, prev_grapheme(text, at)}
}

@(private)
sel_line_edge :: proc(ui: ^UI, items: []i32, point: Sel_Pt, to_end: bool) -> Sel_Pt {
	item_idx := sel_index(ui, items, point.id)
	caret, line_h, ok := sel_caret(ui, items, point)
	if !ok do return point

	node_idx := items[item_idx]
	node := &ui.nodes[node_idx]
	rect := prev_get(ui, node.id).rect
	y := caret.y + line_h / 2
	left := sel_offset(ui, node, rect, {rect.x - 1, y})
	right := sel_offset(ui, node, rect, {rect.x + rect.w + 1, y})

	off := min(left, right)
	if to_end do off = max(left, right)
	if to_end && .Wrap not_in node.bits {
		nt := node_text(ui, node)
		if nt != nil do off = para_end(nt.text, point.off)
	}

	return {point.id, off}
}

@(private)
region_keys :: proc(ui: ^UI, items: []i32, region: ^Region_Sel) {
	is_mac := ui.host.platform == .Mac
	word := word_mod(ui)
	primary := primary_mod(ui)
	head := region.head
	vertical := false

	switch {
	case key_pressed(ui, .Left, {.Shift}):
		head = sel_step(ui, items, head, false, false)
	case key_pressed(ui, .Right, {.Shift}):
		head = sel_step(ui, items, head, true, false)
	case key_pressed(ui, .Left, {.Shift, word}):
		head = sel_step(ui, items, head, false, true)
	case key_pressed(ui, .Right, {.Shift, word}):
		head = sel_step(ui, items, head, true, true)
	case key_pressed(ui, .Home, {.Shift}), is_mac && key_pressed(ui, .Left, {.Shift, .Cmd}):
		head = sel_line_edge(ui, items, head, false)
	case key_pressed(ui, .End, {.Shift}), is_mac && key_pressed(ui, .Right, {.Shift, .Cmd}):
		head = sel_line_edge(ui, items, head, true)
	case is_mac &&
	     key_pressed(ui, .Up, {.Shift, .Cmd}),
	     !is_mac &&
	     key_pressed(ui, .Home, {.Shift, primary}):
		region.pending = .To_Start
	case is_mac &&
	     key_pressed(ui, .Down, {.Shift, .Cmd}),
	     !is_mac &&
	     key_pressed(ui, .End, {.Shift, primary}):
		region.pending = .To_End
	case key_pressed(ui, .Up, {.Shift}), key_peek(ui, .Down, {.Shift}):
		down := key_pressed(ui, .Down, {.Shift})
		caret, line_h, ok := sel_caret(ui, items, head)
		if !ok do return

		if !region.has_goal do region.goal_x = caret.x

		target_y := caret.y - line_h / 2
		if down do target_y = caret.y + line_h * 1.5

		if point, hit := sel_hit(ui, items, {region.goal_x, target_y}); hit {
			item_idx := sel_index(ui, items, point.id)
			node_idx := items[item_idx]
			node := &ui.nodes[node_idx]
			rect := prev_get(ui, node.id).rect
			inside_y := clamp(target_y, rect.y + 1, rect.y + rect.h - 1)
			head = {point.id, sel_offset(ui, node, rect, {region.goal_x, inside_y})}
		}
		vertical = true
	case:
		return
	}

	region.has_goal = vertical
	region.granularity = SEL_MODE_CHAR
	region.head = head
	ui.dirty = true
}

@(private)
rich_line_x :: proc(rich_layout: ^Rich_Layout, line: Rich_Line, w: f32, align: Align) -> f32 {
	switch align {
	case .Start, .Stretch:
		if line.rtl do return max(0, w - line.width)

		return 0
	case .Center:
		return (w - line.width) / 2
	case .End:
		if line.rtl do return 0

		return w - line.width
	}

	return 0
}

@(private)
rich_frag_x :: proc(ui: ^UI, rich_layout: ^Rich_Layout, frag: Rich_Frag, at: i32) -> f32 {
	rtl := frag.level & 1 == 1
	if at <= frag.start {
		if rtl do return frag.w

		return 0
	}

	if at >= frag.end {
		if rtl do return 0

		return frag.w
	}

	run := rich_layout.runs[frag.span]
	span_text := rich_layout.spans[frag.span].text
	if rtl {
		frag_text := span_text[frag.start:frag.end]
		shaped := shape(ui, run.font, run.size, frag_text, true)
		return cluster_x(shaped, int(at - frag.start))
	}

	prefix := span_text[frag.start:at]
	return shape(ui, run.font, run.size, prefix).width
}

rich_offset_at :: proc(
	ui: ^UI,
	rich_layout: ^Rich_Layout,
	pos: Vec2,
	w: f32,
	align: Align,
) -> int {
	if len(rich_layout.lines) == 0 do return 0

	line_idx := len(rich_layout.lines) - 1
	for line, i in rich_layout.lines {
		if pos.y < line.y + line.h {
			line_idx = i
			break
		}
	}

	line := rich_layout.lines[line_idx]
	if line.count == 0 {
		if line.first > 0 {
			previous_frag := rich_layout.frags[line.first - 1]
			return int(rich_layout.base[previous_frag.span] + previous_frag.end)
		}

		return 0
	}

	x := pos.x - rich_line_x(rich_layout, line, w, align)
	frags := rich_layout.frags[line.first:line.first + line.count]
	first_frag := frags[0]
	if x <= first_frag.x {
		edge := first_frag.start
		if first_frag.level & 1 == 1 do edge = first_frag.end
		return int(rich_layout.base[first_frag.span] + edge)
	}

	for frag in frags {
		if x >= frag.x + frag.w do continue

		rtl := frag.level & 1 == 1
		run := rich_layout.runs[frag.span]
		frag_text := rich_layout.spans[frag.span].text[frag.start:frag.end]
		shaped := shape(ui, run.font, run.size, frag_text, rtl)
		span_base := rich_layout.base[frag.span]
		for cluster in shaped.clusters {
			middle := cluster.x + cluster.w / 2
			if (!rtl && x - frag.x < middle) || (rtl && x - frag.x > middle) {
				return int(span_base + frag.start + cluster.offset)
			}
		}
		return int(span_base + frag.end)
	}

	last_frag := frags[len(frags) - 1]
	edge := last_frag.end
	if last_frag.level & 1 == 1 do edge = last_frag.start
	return int(rich_layout.base[last_frag.span] + edge)
}

draw_rich_selection :: proc(
	ui: ^UI,
	rich_layout: ^Rich_Layout,
	x, y, w: f32,
	align: Align,
	lo, hi: i32,
	color: Color,
) {
	for line in rich_layout.lines {
		line_x := x + rich_line_x(rich_layout, line, w, align)
		for frag in rich_layout.frags[line.first:line.first + line.count] {
			span_base := rich_layout.base[frag.span]
			sel_start := max(lo, span_base + frag.start)
			sel_end := min(hi, span_base + frag.end)
			if sel_start >= sel_end do continue

			start_x := rich_frag_x(ui, rich_layout, frag, sel_start - span_base)
			end_x := rich_frag_x(ui, rich_layout, frag, sel_end - span_base)
			left := min(start_x, end_x)
			draw_rect(
				ui,
				{line_x + frag.x + left, y + line.y, abs(end_x - start_x), line.h},
				color,
			)
		}
	}
}
