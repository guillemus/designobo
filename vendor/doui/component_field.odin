package doui

import "base:runtime"
import "core:strings"

UNDO_LIMIT :: 200
UNDO_MERGE_TIME :: 1.0
CARET_BLINK :: 0.53
CARET_CYCLE :: 1.06
EDIT_STATE_TAG :: 0xed17
SELECTION_STATE_TAG :: 0x5e1

Field :: struct {
	placeholder:      string,
	label:            string,
	width:            Size,
	disabled:         bool,
	read_only:        bool,
	max_len:          int,
	autofocus:        bool,
	rows:             int,
	max_rows:         int,
	mono:             bool,
	key:              u64,
	borderless:       bool,
	password:         bool,
	no_context_menu:  bool,
	invalid:          bool,
	dir:              Text_Dir,
	style:            ^Field_Style,
	align:            Align,
	id:               Id,
	prefix:           string,
	suffix:           string,
	select_on_focus:  bool,
	revert_on_escape: bool,
	blur_on_enter:    bool,
}

Edit_Kind :: enum u8 {
	None,
	Insert,
	Delete,
	Other,
}

Undo_Entry :: struct {
	text:   string,
	anchor: int,
	head:   int,
}

Edit_State :: struct {
	anchor:      int,
	head:        int,
	goal_x:      f32,
	has_goal:    bool,
	scroll:      Vec2,
	compose:     [dynamic]u8,
	compose_at:  int,
	undo:        [dynamic]Undo_Entry,
	redo:        [dynamic]Undo_Entry,
	last_kind:   Edit_Kind,
	last_time:   f64,
	last_head:   int,
	blink:       f64,
	drag_mode:   int,
	drag_a:      int,
	drag_b:      int,
	was_focused: bool,
	menu_open:   bool,
	upstream:    bool,
	after:       bool,
	granularity: int,
	bar_grab:    f32,
	original:    [dynamic]u8,
	menu_edit:   bool,
}

@(private)
edit_destroy :: proc(ui: ^Context, data: rawptr) {
	edit_state := (^Edit_State)(data)
	for entry in edit_state.undo {
		delete(entry.text, ui.allocator)
	}
	for entry in edit_state.redo {
		delete(entry.text, ui.allocator)
	}

	delete(edit_state.undo)
	delete(edit_state.redo)
	delete(edit_state.compose)
	delete(edit_state.original)
}

@(private)
Edit_Ctx :: struct {
	ui:        ^Context,
	state:     ^Edit_State,
	buffer:    ^[dynamic]u8,
	style:     Text_Style,
	wrap_w:    f32,
	multiline: bool,
	max_len:   int,
	changed:   bool,
	read_only: bool,
	password:  bool,
	align:     Align,
}

@(private)
ec_text :: proc(edit: ^Edit_Ctx) -> string {
	return string(edit.buffer[:])
}

@(private)
ec_display :: proc(edit: ^Edit_Ctx, text: string) -> string {
	if !edit.password {
		return text
	}
	return mask_text(edit.ui, text)
}

@(private)
ec_mask :: proc(edit: ^Edit_Ctx, offset: int) -> int {
	if !edit.password {
		return offset
	}
	return mask_offset(ec_text(edit), offset)
}

@(private)
ec_unmask :: proc(edit: ^Edit_Ctx, masked_offset: int) -> int {
	if !edit.password {
		return masked_offset
	}
	return unmask_offset(ec_text(edit), masked_offset)
}

@(private)
ec_layout :: proc(edit: ^Edit_Ctx) -> ^Text_Layout {
	max_w: f32 = 0
	if edit.multiline {
		max_w = edit.wrap_w
	}

	display := ec_display(edit, ec_text(edit))
	text_layout := layout_text(edit.ui, display, edit.style, max_w, edit.ui.temp)
	field_align(text_layout, edit.wrap_w, edit.align, edit.multiline)
	return text_layout
}

@(private)
field_align :: proc(text_layout: ^Text_Layout, w: f32, align: Align, multiline: bool) -> f32 {
	align_w := w
	if !multiline {
		align_w = max(w, text_layout.width)
	}
	align_text(text_layout, align_w, align)
	return align_w
}

@(private)
ec_line_bounds :: proc(edit: ^Edit_Ctx, head: int) -> (int, int) {
	upstream := edit.state.upstream && head == edit.state.head
	line_start, line_end := visual_line_bounds(ec_layout(edit), ec_mask(edit, head), upstream)
	return ec_unmask(edit, line_start), ec_unmask(edit, line_end)
}

@(private)
ec_bidi :: proc(edit: ^Edit_Ctx) -> bool {
	return !edit.password && (edit.style.dir == .RTL || has_rtl(ec_text(edit)))
}

@(private)
ec_visual :: proc(edit: ^Edit_Ctx, head: int, right: bool) -> (int, bool, bool) {
	if !ec_bidi(edit) {
		return head, false, false
	}
	upstream := edit.state.upstream && head == edit.state.head
	return visual_step(ec_layout(edit), head, upstream, right, edit.state.after)
}

@(private)
ec_rtl :: proc(edit: ^Edit_Ctx, head: int) -> bool {
	if !ec_bidi(edit) {
		return false
	}
	upstream := edit.state.upstream && head == edit.state.head
	return line_is_rtl(ec_layout(edit), head, upstream)
}

@(private)
ec_hit :: proc(edit: ^Edit_Ctx, pos: Vec2) -> (int, bool) {
	offset, upstream := offset_at_affine(ec_layout(edit), pos)
	return ec_unmask(edit, offset), upstream
}

@(private)
ec_unit :: proc(edit: ^Edit_Ctx, offset: int, granularity: int) -> (int, int) {
	text := ec_text(edit)
	if granularity == 3 {
		return para_start(text, offset), para_end(text, offset)
	}
	if edit.password {
		return 0, len(text)
	}
	return word_at(text, offset)
}

@(private)
push_undo :: proc(edit: ^Edit_Ctx, kind: Edit_Kind) {
	edit_state := edit.state
	ui := edit.ui

	new_kind := kind != edit_state.last_kind || kind == .Other
	paused := ui.time - edit_state.last_time > UNDO_MERGE_TIME
	caret_moved := edit_state.head != edit_state.last_head || edit_state.anchor != edit_state.head
	if new_kind || paused || caret_moved {
		undo_entry := Undo_Entry {
			text   = strings.clone(ec_text(edit), ui.allocator),
			anchor = edit_state.anchor,
			head   = edit_state.head,
		}
		append(&edit_state.undo, undo_entry)

		if len(edit_state.undo) > UNDO_LIMIT {
			delete(edit_state.undo[0].text, ui.allocator)
			ordered_remove(&edit_state.undo, 0)
		}

		for entry in edit_state.redo {
			delete(entry.text, ui.allocator)
		}
		clear(&edit_state.redo)
	}

	edit_state.last_kind = kind
	edit_state.last_time = ui.time
}

@(private)
ec_replace :: proc(edit: ^Edit_Ctx, lo, hi: int, insert: string, kind: Edit_Kind) {
	if edit.read_only do return

	text := normalize_newlines(insert, edit.ui.temp)
	if !edit.multiline && strings.contains_rune(text, '\n') {
		flattened := make([]u8, len(text), edit.ui.temp)
		for i in 0 ..< len(text) {
			flattened[i] = text[i]
			if text[i] == '\n' {
				flattened[i] = ' '
			}
		}
		text = string(flattened)
	}

	if edit.max_len > 0 {
		current := ec_text(edit)
		room := edit.max_len - grapheme_count(current[:lo]) - grapheme_count(current[hi:])
		text = grapheme_prefix(text, max(0, room))
	}

	if lo == hi && len(text) == 0 do return

	push_undo(edit, kind)
	buf_replace(edit.buffer, lo, hi, text)

	edit.state.anchor = lo + len(text)
	edit.state.head = edit.state.anchor
	edit.state.last_head = edit.state.head
	edit.state.has_goal = false
	edit.state.upstream = false
	edit.state.after = false
	edit.state.granularity = 1
	edit.changed = true
}

@(private)
sel_range :: proc(edit_state: ^Edit_State) -> (int, int) {
	return min(edit_state.anchor, edit_state.head), max(edit_state.anchor, edit_state.head)
}

@(private)
ec_move :: proc(edit: ^Edit_Ctx, to: int, extend: bool, upstream := false) {
	edit.state.head = clamp(to, 0, len(edit.buffer))
	if !extend {
		edit.state.anchor = edit.state.head
	}
	edit.state.upstream = upstream
	edit.state.after = false
	edit.state.granularity = 1
}

@(private)
ec_vertical :: proc(edit: ^Edit_Ctx, dir: int, extend: bool) {
	edit_state := edit.state
	if !edit.multiline {
		target := len(edit.buffer)
		if dir < 0 {
			target = 0
		}
		ec_move(edit, target, extend)
		return
	}

	text_layout := ec_layout(edit)
	line_idx := line_of_affine(text_layout, edit_state.head, edit_state.upstream)
	if !edit_state.has_goal {
		edit_state.goal_x = line_x(text_layout, line_idx, edit_state.head)
		edit_state.has_goal = true
	}

	next_line := line_idx + dir
	goal := edit_state.goal_x
	if next_line < 0 {
		ec_move(edit, 0, extend)
	} else if next_line >= len(text_layout.lines) {
		ec_move(edit, len(edit.buffer), extend)
	} else {
		offset, upstream := offset_in_line_affine(text_layout, next_line, goal)
		ec_move(edit, offset, extend, upstream)
	}

	edit_state.has_goal = true
	edit_state.goal_x = goal
}

@(private)
ec_copy :: proc(edit: ^Edit_Ctx) {
	if edit.password do return

	lo, hi := sel_range(edit.state)
	if lo == hi do return

	host := edit.ui.host
	if host.clipboard_set != nil {
		host.clipboard_set(host.user, ec_text(edit)[lo:hi])
	}
}

@(private)
ec_cut :: proc(edit: ^Edit_Ctx) {
	if edit.password do return

	lo, hi := sel_range(edit.state)
	ec_copy(edit)
	if lo != hi && !edit.read_only {
		ec_replace(edit, lo, hi, "", .Other)
	}
}

@(private)
ec_paste :: proc(edit: ^Edit_Ctx) {
	host := edit.ui.host
	if host.clipboard_get == nil || edit.read_only do return

	lo, hi := sel_range(edit.state)
	clipboard := host.clipboard_get(host.user, edit.ui.temp)
	if len(clipboard) > 0 {
		ec_replace(edit, lo, hi, clipboard, .Other)
	}
}

@(private)
ec_select_all :: proc(edit: ^Edit_Ctx) {
	edit.state.anchor = 0
	edit.state.head = len(ec_text(edit))
}

@(private)
ec_key :: proc(edit: ^Edit_Ctx, event: ^Event) -> bool {
	edit_state := edit.state
	text := ec_text(edit)
	mods := event.mods
	is_mac := edit.ui.host.platform == .Mac
	primary := primary_mod(edit.ui)
	word := word_mod(edit.ui)
	shift := .Shift in mods
	base := mods - {.Shift}
	lo, hi := sel_range(edit_state)
	has_selection := lo != hi
	head := edit_state.head

	keep_goal := false
	defer if !keep_goal {
		edit_state.has_goal = false
	}

	#partial switch event.key {
	case .Left, .Right:
		left := event.key == .Left
		switch {
		case base == {}:
			if has_selection && !shift {
				target := hi
				if left {
					target = lo
				}
				ec_move(edit, target, false)
			} else {
				target := next_grapheme(text, head)
				if left {
					target = prev_grapheme(text, head)
				}
				moved, after, ok := ec_visual(edit, head, !left)
				if ok {
					target = moved
				}
				ec_move(edit, target, shift)
				edit_state.after = after
			}
		case base == {word}:
			if ec_rtl(edit, head) {
				left = !left
			}
			target: int
			switch {
			case edit.password:
				target = left ? 0 : len(text)
			case left:
				target = word_left(text, head)
			case edit.ui.host.platform == .Windows:
				target = word_next_start(text, head)
			case:
				target = word_right(text, head)
			}
			ec_move(edit, target, shift)
		case base == {.Cmd} && is_mac:
			line_start, line_end := ec_line_bounds(edit, head)
			if ec_rtl(edit, head) {
				left = !left
			}
			if left {
				ec_move(edit, line_start, shift)
			} else {
				ec_move(edit, line_end, shift, true)
			}
		case:
			return false
		}

	case .Home, .End:
		pos: int
		switch {
		case base == {}:
			line_start, line_end := ec_line_bounds(edit, head)
			pos = line_end
			if event.key == .Home {
				pos = line_start
			}
		case base == {primary} && !is_mac:
			pos = len(text)
			if event.key == .Home {
				pos = 0
			}
		case:
			return false
		}
		ec_move(edit, pos, shift, event.key == .End && base == {})

	case .Up, .Down:
		dir := 1
		if event.key == .Up {
			dir = -1
		}

		switch {
		case base == {}:
			if has_selection && !shift && !edit.multiline {
				target := hi
				if dir < 0 {
					target = lo
				}
				ec_move(edit, target, false)
			} else {
				ec_vertical(edit, dir, shift)
				keep_goal = true
			}
		case base == {.Cmd} && is_mac:
			target := len(text)
			if dir < 0 {
				target = 0
			}
			ec_move(edit, target, shift)
		case base == {.Alt} && is_mac:
			if dir < 0 {
				target := para_start(text, head)
				if target == head && target > 0 {
					target = para_start(text, target - 1)
				}
				ec_move(edit, target, shift)
			} else {
				target := para_end(text, head)
				if target == head && target < len(text) {
					target = para_end(text, target + 1)
				}
				ec_move(edit, target, shift)
			}
		case:
			return false
		}

	case .Backspace:
		if edit.read_only {
			return true
		}

		deletes_selection := base == {} || base == {word} || (is_mac && base == {.Cmd})
		if has_selection && deletes_selection {
			ec_replace(edit, lo, hi, "", .Other)
			return true
		}

		switch {
		case base == {}:
			ec_replace(edit, prev_grapheme(text, head), head, "", .Delete)
		case base == {word}:
			target := word_left(text, head)
			if edit.password {
				target = 0
			}
			ec_replace(edit, target, head, "", .Other)
		case base == {.Cmd} && is_mac:
			line_start, _ := ec_line_bounds(edit, head)
			if line_start == head && line_start > 0 {
				line_start = prev_grapheme(text, line_start)
			}
			ec_replace(edit, line_start, head, "", .Other)
		case:
			return false
		}

	case .Delete:
		if !is_mac && mods == {.Shift} && has_selection {
			ec_cut(edit)
			return true
		}
		if edit.read_only {
			return true
		}

		if has_selection && (base == {} || base == {word} || (is_mac && base == {.Cmd})) {
			ec_replace(edit, lo, hi, "", .Other)
			return true
		}

		switch {
		case base == {}:
			ec_replace(edit, head, next_grapheme(text, head), "", .Delete)
		case base == {word}:
			target := word_right(text, head)
			if edit.password {
				target = len(text)
			} else if edit.ui.host.platform == .Windows {
				target = word_next_start(text, head)
			}
			ec_replace(edit, head, target, "", .Other)
		case base == {.Cmd} && is_mac:
			_, line_end := ec_line_bounds(edit, head)
			if line_end == head && line_end < len(text) {
				line_end = next_grapheme(text, line_end)
			}
			ec_replace(edit, head, line_end, "", .Other)
		case:
			return false
		}

	case .Insert:
		if is_mac {
			return false
		}
		switch mods {
		case {.Ctrl}:
			ec_copy(edit)
		case {.Shift}:
			ec_paste(edit)
		case:
			return false
		}

	case .Enter:
		if base != {} {
			return false
		}
		if edit.multiline {
			ec_replace(edit, lo, hi, "\n", .Other)
			return true
		}
		return false

	case .A, .C, .X, .V, .Z, .Y:
		if is_mac && base == {.Ctrl} && event.key == .A {
			ec_move(edit, para_start(text, head), shift)
			return true
		}
		if base != {primary} {
			return false
		}

		#partial switch event.key {
		case .A:
			if shift {
				return false
			}
			ec_select_all(edit)
		case .C:
			ec_copy(edit)
		case .X:
			ec_cut(edit)
		case .V:
			ec_paste(edit)
		case .Z:
			if shift {
				ec_redo(edit)
			} else {
				ec_undo(edit)
			}
		case .Y:
			ec_redo(edit)
		}

	case .E, .K, .H, .D, .B, .F, .N, .P:
		if !is_mac || base != {.Ctrl} {
			return false
		}
		if shift && (event.key == .K || event.key == .H || event.key == .D) {
			return false
		}

		#partial switch event.key {
		case .E:
			ec_move(edit, para_end(text, head), shift)
		case .K:
			if edit.read_only {
				return true
			}
			end := para_end(text, head)
			if end == head && end < len(text) {
				end += 1
			}
			ec_replace(edit, head, end, "", .Other)
		case .H:
			if has_selection {
				ec_replace(edit, lo, hi, "", .Other)
			} else {
				ec_replace(edit, prev_grapheme(text, head), head, "", .Delete)
			}
		case .D:
			if has_selection {
				ec_replace(edit, lo, hi, "", .Other)
			} else {
				ec_replace(edit, head, next_grapheme(text, head), "", .Delete)
			}
		case .B:
			ec_move(edit, prev_grapheme(text, head), shift)
		case .F:
			ec_move(edit, next_grapheme(text, head), shift)
		case .N:
			ec_vertical(edit, 1, shift)
			keep_goal = true
		case .P:
			ec_vertical(edit, -1, shift)
			keep_goal = true
		}

	case:
		return false
	}
	return true
}

@(private)
ec_undo :: proc(edit: ^Edit_Ctx) {
	edit_state := edit.state
	if edit.read_only || len(edit_state.undo) == 0 do return

	entry := pop(&edit_state.undo)
	current := Undo_Entry {
		text   = strings.clone(ec_text(edit), edit.ui.allocator),
		anchor = edit_state.anchor,
		head   = edit_state.head,
	}
	append(&edit_state.redo, current)

	clear(edit.buffer)
	append(edit.buffer, entry.text)
	edit_state.anchor = entry.anchor
	edit_state.head = entry.head
	delete(entry.text, edit.ui.allocator)

	edit_state.last_kind = .None
	edit_state.upstream = false
	edit_state.after = false
	edit.changed = true
}

@(private)
ec_redo :: proc(edit: ^Edit_Ctx) {
	edit_state := edit.state
	if edit.read_only || len(edit_state.redo) == 0 do return

	entry := pop(&edit_state.redo)
	current := Undo_Entry {
		text   = strings.clone(ec_text(edit), edit.ui.allocator),
		anchor = edit_state.anchor,
		head   = edit_state.head,
	}
	append(&edit_state.undo, current)

	clear(edit.buffer)
	append(edit.buffer, entry.text)
	edit_state.anchor = entry.anchor
	edit_state.head = entry.head
	delete(entry.text, edit.ui.allocator)

	edit_state.last_kind = .None
	edit_state.upstream = false
	edit_state.after = false
	edit.changed = true
}

@(private)
Edit_Action :: enum u8 {
	None,
	Cut,
	Copy,
	Paste,
	Select_All,
}

@(private)
key_hint :: proc(ui: ^Context, key: string) -> string {
	if ui.host.platform == .Mac {
		return strings.concatenate({"⌘", key}, ui.temp)
	}
	return strings.concatenate({"Ctrl+", key}, ui.temp)
}

@(private)
text_menu :: proc(ui: ^Context, editable, cut, copy, paste, all: bool) -> (Edit_Action, bool) {
	action := Edit_Action.None
	open := false

	if context_menu(ui, {key = u64(ui.last_id)}) {
		open = true

		if editable && menu_item(ui, "Cut", {shortcut = key_hint(ui, "X"), disabled = !cut}) {
			action = .Cut
		}
		if menu_item(ui, "Copy", {shortcut = key_hint(ui, "C"), disabled = !copy}) {
			action = .Copy
		}

		can_paste := paste && ui.host.clipboard_get != nil && len(ui.host.clipboard_get(ui.host.user, ui.temp)) > 0
		if editable && menu_item(ui, "Paste", {shortcut = key_hint(ui, "V"), disabled = !can_paste}) {
			action = .Paste
		}

		if editable {
			menu_separator(ui)
		}
		if menu_item(ui, "Select All", {shortcut = key_hint(ui, "A"), disabled = !all}) {
			action = .Select_All
		}
	}
	return action, open
}

@(private)
ec_act :: proc(edit: ^Edit_Ctx, action: Edit_Action) {
	switch action {
	case .None:
	case .Cut:
		ec_cut(edit)
	case .Copy:
		ec_copy(edit)
	case .Paste:
		ec_paste(edit)
	case .Select_All:
		ec_select_all(edit)
	}
}

@(private)
FIELD_TEXT_TAG :: 0xf1e7

@(private)
Field_Draw :: struct {
	text_layout: ^Text_Layout,
	anchor:      int,
	head:        int,
	compose_lo:  int,
	compose_hi:  int,
	scroll:      Vec2,
	padding:     Pad,
	bleed:       Pad,
	placeholder: string,
	focused:     bool,
	caret:       bool,
	empty:       bool,
	multiline:   bool,
	upstream:    bool,
	after:       bool,
	bar_active:  bool,
	align:       Align,
	style:       ^Field_Style,
	scrollbar:   Scrollbar_Style,
}

@(private)
area_bar :: proc(rect: Rect, inner_h, content_h, scroll_y: f32) -> (Rect, Rect, bool) {
	if content_h <= inner_h + 0.5 {
		return {}, {}, false
	}

	track := Rect{rect.x + rect.w - 10, rect.y + 3, 8, rect.h - 6}
	thumb_h := min(track.h, max(20, track.h * inner_h / content_h))
	progress := clamp(scroll_y / (content_h - inner_h), 0, 1)
	thumb := Rect{track.x, track.y + (track.h - thumb_h) * progress, track.w, thumb_h}
	return track, thumb, true
}

@(private)
field_draw :: proc(ui: ^Context, node: ^Node) {
	field_draw := (^Field_Draw)(node.draw_data)
	style := field_draw.style
	padding := field_draw.padding
	bleed := field_draw.bleed
	text_layout := field_draw.text_layout

	inner := Rect {
		node.x + padding.left,
		node.y + padding.top,
		node.w - padding.left - padding.right,
		node.h - padding.top - padding.bottom,
	}
	if !field_draw.multiline && field_draw.scroll.x > 0 {
		bleed.left = min(bleed.left, 0)
	}
	if !field_draw.multiline && text_layout.width - field_draw.scroll.x > inner.w + 0.5 {
		bleed.right = min(bleed.right, 0)
	}
	bounds := Rect {
		node.x - bleed.left,
		node.y - bleed.top,
		node.w + bleed.left + bleed.right,
		node.h + bleed.top + bleed.bottom,
	}
	clip := rect_intersect(node.clip_rect, bounds)
	set_clip(ui, clip, true)

	origin_x := inner.x - field_draw.scroll.x
	origin_y := inner.y - field_draw.scroll.y
	align_w := field_align(text_layout, max(1, inner.w), field_draw.align, field_draw.multiline)
	if !field_draw.multiline {
		origin_y = inner.y + (inner.h - text_layout.line_h) / 2
	}

	if field_draw.focused || field_draw.anchor != field_draw.head {
		selection_color := style.selection_unfocused
		if field_draw.focused {
			selection_color = style.selection
		}
		draw_selection(
			ui,
			text_layout,
			origin_x,
			origin_y,
			field_draw.anchor,
			field_draw.head,
			selection_color,
			style.selection_radius,
			style.selection_pad,
		)
	}

	if field_draw.empty && len(field_draw.placeholder) > 0 {
		placeholder_w: f32 = 0
		if field_draw.multiline {
			placeholder_w = inner.w
		}
		placeholder_layout := layout_text(ui, field_draw.placeholder, node.style, placeholder_w, ui.temp)
		placeholder_align_w := max(inner.w, placeholder_layout.width)
		if field_draw.multiline {
			placeholder_align_w = inner.w
		}
		draw_layout(
			ui,
			placeholder_layout,
			origin_x,
			origin_y,
			placeholder_align_w,
			field_draw.align,
			style.placeholder,
		)
	} else {
		draw_layout(ui, text_layout, origin_x, origin_y, align_w, field_draw.align, node.style.color)
	}

	if field_draw.compose_hi > field_draw.compose_lo {
		for line, line_idx in text_layout.lines {
			underline_y := origin_y + line.y + text_layout.line_h - 3
			for span in range_spans(text_layout, line_idx, field_draw.compose_lo, field_draw.compose_hi, ui.temp) {
				draw_rect(ui, {origin_x + span[0], underline_y, span[1] - span[0], 1.5}, node.style.color)
			}
		}
	}

	if field_draw.caret {
		caret := caret_pos(text_layout, field_draw.head, field_draw.upstream, field_draw.after)
		caret_x := origin_x + caret.x - style.caret_width / 2
		caret_x = max(min(caret_x, clip.x + clip.w - style.caret_width), clip.x)
		caret_rect := Rect{caret_x, origin_y + caret.y + 2, style.caret_width, text_layout.line_h - 4}
		draw_rect(ui, caret_rect, style.caret)
	}

	if field_draw.multiline {
		node_rect := Rect{node.x, node.y, node.w, node.h}
		if _, thumb, ok := area_bar(node_rect, inner.h, text_layout.height, field_draw.scroll.y); ok {
			bar := &field_draw.scrollbar
			bar_w := bar.field_width
			color := bar.thumb
			if field_draw.bar_active {
				bar_w = bar.field_active_width
				color = bar.thumb_hover
			}
			radius: f32 = 0
			if bar.rounded {
				radius = bar_w / 2
			}
			draw_rect(ui, {thumb.x + thumb.w - bar_w - 1, thumb.y, bar_w, thumb.h}, color, radius)
		}
	}

	set_clip(ui, node.clip_rect, node.clip_rect != ui.full_clip)
}

@(private)
Field_Open :: struct {
	id:        Id,
	options:   Field,
	edit:      Edit_Ctx,
	box:       Box,
	draw:      ^Field_Draw,
	style:     Text_Style,
	text_h:    f32,
	ring:      Shadow,
	value:     string,
	lo:        int,
	hi:        int,
	multiline: bool,
	placed:    bool,
}

field :: proc(ui: ^Context, builder: ^strings.Builder, options: Field = {}, loc := #caller_location) -> Result {
	if options.prefix == "" && options.suffix == "" {
		return field_impl(ui, builder, options, false, loc)
	}

	result := field_begin(ui, builder, options, loc)
	if options.prefix != "" {
		text(ui, options.prefix, {nowrap = true})
	}
	field_text(ui)
	if options.suffix != "" {
		text(ui, options.suffix, {nowrap = true})
	}
	field_end(ui)
	return result
}

text_area :: proc(ui: ^Context, builder: ^strings.Builder, options: Field = {}, loc := #caller_location) -> Result {
	return field_impl(ui, builder, options, true, loc)
}

field_begin :: proc(ui: ^Context, builder: ^strings.Builder, options: Field = {}, loc := #caller_location) -> Result {
	result, open := field_core(ui, builder, options, false, true, loc)
	field_style := open.draw.style
	padding := open.draw.padding

	frame := open.box
	frame.dir = .Row
	frame.align = .Center
	frame.gap = field_style.gap
	frame.padding = padding
	frame.text = open.style
	if field_style.adornment.a > 0 {
		frame.text.color = field_style.adornment
	}

	open.text_h = max(0, field_style.height - padding.top - padding.bottom)
	open.draw.padding = {}
	open.draw.bleed = {field_style.gap / 2, padding.top, field_style.gap / 2, padding.bottom}

	node_idx := enter_node(ui, open.id, frame, {.Text_Input})
	field_node(ui, node_idx, open)
	ui.nodes[node_idx].draw_data = open
	return result
}

field_text :: proc(ui: ^Context) {
	frame := field_frame(ui)
	assert(frame != nil, "doui: field_text outside field_begin")
	open := (^Field_Open)(frame.draw_data)
	if open.placed do return

	open.placed = true

	text_box := Box {
		width  = grow(),
		height = fixed(open.text_h),
		text   = open.style,
	}
	node_idx := add_node(ui, sub_id(open.id, FIELD_TEXT_TAG), .Box, text_box, {.Hidden_A11y})
	ui.nodes[node_idx].draw = field_draw
	ui.nodes[node_idx].draw_data = open.draw
}

field_end :: proc(ui: ^Context) {
	frame := field_frame(ui)
	assert(frame != nil, "doui: field_end outside field_begin")
	open := (^Field_Open)(frame.draw_data)
	if !open.placed {
		field_text(ui)
	}
	frame.draw_data = nil
	leave(ui)

	if field_menu(ui, open) {
		open.edit.state.menu_edit = true
	}
}

@(private)
field_frame :: proc(ui: ^Context) -> ^Node {
	for stack_idx := len(ui.stack) - 1; stack_idx >= 0; stack_idx -= 1 {
		node := &ui.nodes[ui.stack[stack_idx]]
		if node.draw_data != nil && node.draw == nil && .Text_Input in node.flags {
			return node
		}
	}
	return nil
}

@(private)
field_impl :: proc(
	ui: ^Context,
	builder: ^strings.Builder,
	options: Field,
	multiline: bool,
	loc: runtime.Source_Code_Location,
) -> Result {
	result, open := field_core(ui, builder, options, multiline, false, loc)
	node_idx := add_node(ui, open.id, .Box, open.box, {.Text_Input})
	field_node(ui, node_idx, open)
	ui.nodes[node_idx].draw = field_draw
	ui.nodes[node_idx].draw_data = open.draw

	ui.last_id = open.id
	ui.last_node = node_idx
	if field_menu(ui, open) {
		result.changed = true
	}
	return result
}

@(private)
field_node :: proc(ui: ^Context, node_idx: i32, open: ^Field_Open) {
	node := &ui.nodes[node_idx]
	options := &open.options
	node.box.shadow = open.ring
	if options.invalid {
		node.a11y.states += {.Invalid}
	}
	if !open.edit.password {
		node.a11y.value = open.value
	}
	node.a11y.placeholder = tclone(ui, options.placeholder)
	node.a11y.sel_start = i32(open.lo)
	node.a11y.sel_end = i32(open.hi)
	if open.multiline {
		node.a11y.states += {.Multiline}
	}
	if options.read_only {
		node.a11y.states += {.Read_Only}
	}
}

@(private)
field_menu :: proc(ui: ^Context, open: ^Field_Open) -> bool {
	edit := &open.edit
	edit_state := edit.state
	edit_state.menu_open = false
	if open.options.no_context_menu || open.options.disabled {
		return false
	}

	selection_lo, selection_hi := sel_range(edit_state)
	has_selection := selection_lo != selection_hi
	can_cut := !edit.password && has_selection && !edit.read_only
	can_copy := !edit.password && has_selection
	can_paste := !edit.read_only
	has_text := len(ec_text(edit)) > 0

	action, menu_open := text_menu(ui, true, can_cut, can_copy, can_paste, has_text)
	edit_state.menu_open = menu_open
	if action == .None {
		return false
	}

	edit.changed = false
	ec_act(edit, action)
	ui.dirty = true
	return edit.changed
}

@(private)
field_snapshot :: proc(edit_state: ^Edit_State, text: string) {
	clear(&edit_state.original)
	append(&edit_state.original, text)
}

@(private)
field_core :: proc(
	ui: ^Context,
	builder: ^strings.Builder,
	options: Field,
	multiline: bool,
	adorned: bool,
	loc: runtime.Source_Code_Location,
) -> (
	Result,
	^Field_Open,
) {
	styles := &ui.styles
	field_style := options.style
	if field_style == nil {
		field_style = &styles.field
	}
	id := options.id
	if id == 0 {
		id = make_id(ui, loc, options.key)
	}
	edit_state, fresh := get_state(ui, sub_id(id, EDIT_STATE_TAG), Edit_State, edit_destroy)
	buffer := &builder.buf

	edit_state.anchor = rune_floor(string(buffer[:]), edit_state.anchor)
	edit_state.head = rune_floor(string(buffer[:]), edit_state.head)
	if fresh {
		edit_state.anchor = len(buffer)
		edit_state.head = len(buffer)
	}

	result := interact(ui, id)
	if result.right_clicked && !options.disabled {
		set_focus(ui, id, false)
		result.focused = true
	}

	parent := current_node(ui)
	style: Text_Style
	if parent != nil {
		style = parent.style
	}
	style = merge_style(style, field_style.text)
	if options.mono {
		style.mono = true
	}
	if options.dir != .Auto {
		style.dir = options.dir
	}

	align := options.align
	if align == .Start {
		align = field_style.align
	}

	padding := field_style.padding
	if options.borderless {
		padding = {}
	}

	previous, has_previous := ui.previous[id]
	area: Rect
	if adorned {
		text_previous, has_text := ui.previous[sub_id(id, FIELD_TEXT_TAG)]
		has_previous = has_previous && has_text
		area = text_previous.rect
	} else if has_previous {
		rect := previous.rect
		area = {
			rect.x + padding.left,
			rect.y + padding.top,
			rect.w - padding.left - padding.right,
			rect.h - padding.top - padding.bottom,
		}
	}

	inner_w: f32 = 200
	if has_previous {
		inner_w = area.w
	}

	password := options.password && !multiline
	edit := Edit_Ctx {
		ui        = ui,
		state     = edit_state,
		buffer    = buffer,
		style     = style,
		wrap_w    = max(1, inner_w),
		multiline = multiline,
		max_len   = options.max_len,
		read_only = options.read_only || options.disabled,
		password  = password,
		align     = align,
	}

	submitted := false
	committed := false
	cancelled := false
	leave_field := false
	focused := result.focused && !options.disabled

	gained_focus := focused && !edit_state.was_focused
	if gained_focus {
		field_snapshot(edit_state, string(buffer[:]))
	}
	if gained_focus && !result.pressed && !result.right_clicked {
		edit_state.anchor = 0
		edit_state.head = len(buffer)
		if multiline && !options.select_on_focus {
			edit_state.anchor = len(buffer)
		}
		edit_state.blink = ui.time
	}

	if !focused && edit_state.was_focused && !edit_state.menu_open {
		edit_state.anchor = edit_state.head
		clear(&edit_state.compose)
		committed = string(buffer[:]) != string(edit_state.original[:])
	}

	edit_state.was_focused = focused || edit_state.menu_open
	if options.autofocus && fresh {
		ui.pending_focus = id
	}

	if ui.a11y_value_id == id && !edit.read_only {
		ec_replace(&edit, 0, len(buffer), ui.a11y_value, .Other)
		ui.a11y_value_id = 0
	}

	line_h := line_height_of(style)
	origin := Vec2{}
	if has_previous {
		origin = {area.x - edit_state.scroll.x, area.y - edit_state.scroll.y}
		if !multiline {
			origin.y = area.y + (area.h - line_h) / 2
		}
	}

	if focused && has_previous {
		bar_track, bar_thumb: Rect
		has_bar: bool
		if multiline && (ui.pointer.pressed[.Left] || edit_state.drag_mode == 4) {
			inner_h := previous.rect.h - padding.top - padding.bottom
			bar_track, bar_thumb, has_bar = area_bar(
				previous.rect,
				inner_h,
				ec_layout(&edit).height,
				edit_state.scroll.y,
			)
		}
		on_bar := has_bar && ui.pointer.pos.x >= bar_track.x

		if result.right_clicked {
			selection_lo, selection_hi := sel_range(edit_state)
			offset, upstream := ec_hit(&edit, ui.pointer.pos - origin)
			if offset < selection_lo || offset > selection_hi {
				edit_state.anchor = offset
				edit_state.head = offset
				edit_state.upstream = upstream
				edit_state.after = false
			}
			edit_state.has_goal = false
			edit_state.blink = ui.time
		} else if result.pressed && ui.pointer.pressed[.Left] && on_bar {
			edit_state.drag_mode = 4
			edit_state.bar_grab = bar_thumb.h / 2
			if ui.pointer.pos.y >= bar_thumb.y && ui.pointer.pos.y <= bar_thumb.y + bar_thumb.h {
				edit_state.bar_grab = ui.pointer.pos.y - bar_thumb.y
			}
		} else if result.pressed && ui.pointer.pressed[.Left] && gained_focus && options.select_on_focus {
			edit_state.anchor = 0
			edit_state.head = len(buffer)
			edit_state.upstream = false
			edit_state.after = false
			edit_state.granularity = 1
			edit_state.drag_mode = 0
			edit_state.has_goal = false
			edit_state.blink = ui.time
		} else if result.pressed && ui.pointer.pressed[.Left] {
			offset, upstream := ec_hit(&edit, ui.pointer.pos - origin)
			clicks := ui.pointer.clicks
			shift := .Shift in ui.mods
			edit_state.upstream = false
			edit_state.after = false

			if clicks >= 3 || clicks == 2 {
				granularity := clicks >= 3 ? 3 : 2
				edit_state.anchor, edit_state.head = ec_unit(&edit, offset, granularity)
				edit_state.drag_mode = granularity
				edit_state.granularity = granularity
				edit_state.drag_a = edit_state.anchor
				edit_state.drag_b = edit_state.head
			} else if shift && edit_state.granularity > 1 {
				unit_start, unit_end := ec_unit(&edit, offset, edit_state.granularity)
				if offset < edit_state.drag_a {
					edit_state.anchor = edit_state.drag_b
					edit_state.head = unit_start
				} else {
					edit_state.anchor = edit_state.drag_a
					edit_state.head = unit_end
				}
				edit_state.drag_mode = edit_state.granularity
			} else {
				if shift {
					edit_state.head = offset
				} else {
					edit_state.anchor = offset
					edit_state.head = offset
				}
				edit_state.upstream = upstream
				edit_state.after = false
				edit_state.granularity = 1
				edit_state.drag_mode = 1
			}

			edit_state.has_goal = false
			edit_state.blink = ui.time
		} else if ui.active == id && ui.pointer.down[.Left] && edit_state.drag_mode == 4 {
			if ui.pointer.moved && has_bar {
				inner_h := previous.rect.h - padding.top - padding.bottom
				max_scroll := ec_layout(&edit).height - inner_h
				span := max(1, bar_track.h - bar_thumb.h)
				progress := (ui.pointer.pos.y - bar_track.y - edit_state.bar_grab) / span
				edit_state.scroll.y = clamp(progress * max_scroll, 0, max_scroll)
				ui.dirty = true
			}
		} else if ui.active == id && ui.pointer.down[.Left] && edit_state.drag_mode != 0 {
			pointer_pos := ui.pointer.pos
			field_rect := previous.rect

			auto_scroll: Vec2
			if !multiline {
				left_edge := area.x
				right_edge := area.x + area.w
				if pointer_pos.x < left_edge {
					auto_scroll.x = pointer_pos.x - left_edge
				}
				if pointer_pos.x > right_edge {
					auto_scroll.x = pointer_pos.x - right_edge
				}
			} else {
				if pointer_pos.y < field_rect.y {
					auto_scroll.y = pointer_pos.y - field_rect.y
				}
				if pointer_pos.y > field_rect.y + field_rect.h {
					auto_scroll.y = pointer_pos.y - (field_rect.y + field_rect.h)
				}
			}

			if auto_scroll != {} {
				edit_state.scroll += auto_scroll * 0.25
				edit_state.scroll.x = max(0, edit_state.scroll.x)
				edit_state.scroll.y = max(0, edit_state.scroll.y)
				wake(ui, ui.time + 1.0 / 60)

				origin = {area.x - edit_state.scroll.x, area.y - edit_state.scroll.y}
				if !multiline {
					origin.y = area.y + (area.h - line_h) / 2
				}
			}

			if ui.pointer.moved || auto_scroll != {} {
				local := pointer_pos - origin
				offset, upstream := ec_hit(&edit, local)
				text := ec_text(&edit)
				above := local.y < 0
				below := local.y >= ec_layout(&edit).height
				if !multiline {
					above = pointer_pos.y < field_rect.y
					below = pointer_pos.y > field_rect.y + field_rect.h
				}
				if above {
					offset, upstream = 0, false
				} else if below {
					offset, upstream = len(text), false
				}

				switch edit_state.drag_mode {
				case 1:
					edit_state.head = offset
					edit_state.upstream = upstream
					edit_state.after = false
				case 2, 3:
					unit_start, unit_end := ec_unit(&edit, offset, edit_state.drag_mode)
					if offset < edit_state.drag_a {
						edit_state.anchor = edit_state.drag_b
						edit_state.head = unit_start
					} else {
						edit_state.anchor = edit_state.drag_a
						edit_state.head = unit_end
					}
				}
				ui.dirty = true
			}
		}

		if !ui.pointer.down[.Left] {
			edit_state.drag_mode = 0
		}

		composing_at_start := len(edit_state.compose) > 0
		for &event in ui.events {
			if event.handled || leave_field do continue

			switch event.kind {
			case .Compose:
				clear(&edit_state.compose)
				append(&edit_state.compose, event.text)
				edit_state.compose_at = clamp(event.cursor, 0, len(event.text))
				event.handled = true
				edit_state.blink = ui.time
				ui.dirty = true
			case .Text:
				clear(&edit_state.compose)
				lo, hi := sel_range(edit_state)

				kind: Edit_Kind = .Insert
				if next_grapheme(event.text, 0) != len(event.text) {
					kind = .Other
				}

				ec_replace(&edit, lo, hi, event.text, kind)
				event.handled = true
				edit_state.blink = ui.time
			case .Key:
				if len(edit_state.compose) > 0 || composing_at_start {
					#partial switch event.key {
					case .Enter, .Backspace, .Left, .Right, .Up, .Down, .Escape, .Delete:
						event.handled = true
						continue
					}
				}

				if event.key == .Enter && !multiline && event.mods == {} {
					submitted = true
					committed = true
					field_snapshot(edit_state, ec_text(&edit))
					leave_field = options.blur_on_enter
					event.handled = true
					continue
				}

				if event.key == .Escape && options.revert_on_escape && event.mods == {} {
					original := string(edit_state.original[:])
					if !edit.read_only && ec_text(&edit) != original {
						ec_replace(&edit, 0, len(buffer), original, .Other)
					}
					cancelled = true
					leave_field = true
					event.handled = true
					continue
				}

				if ec_key(&edit, &event) {
					event.handled = true
					edit_state.blink = ui.time
					ui.dirty = true
				}
			case .A11y:
			}
		}
	}

	if leave_field {
		if ui.focus == id {
			blur(ui)
		}
		focused = false
		result.focused = false
		result.focus_visible = false
		edit_state.was_focused = false
		edit_state.anchor = edit_state.head
		clear(&edit_state.compose)
		ui.dirty = true
	}

	shown_focus := focused || edit_state.menu_open

	text := ec_text(&edit)
	lo, hi := sel_range(edit_state)
	display := ec_display(&edit, text)
	compose_lo := 0
	compose_hi := 0
	caret := ec_mask(&edit, edit_state.head)
	anchor := ec_mask(&edit, edit_state.anchor)

	if len(edit_state.compose) > 0 && focused {
		compose := string(edit_state.compose[:])
		before := ec_display(&edit, text[:lo])
		middle := ec_display(&edit, compose)
		after := ec_display(&edit, text[hi:])
		display = concat3(ui, before, middle, after)

		compose_lo = len(before)
		compose_hi = compose_lo + len(middle)
		caret = compose_lo + len(ec_display(&edit, compose[:edit_state.compose_at]))
		anchor = caret
	}
	upstream := edit_state.upstream && compose_hi == compose_lo
	after := edit_state.after && compose_hi == compose_lo && !password

	layout_w: f32 = 0
	if multiline {
		layout_w = max(1, inner_w)
	}
	text_layout := layout_text(ui, display, style, layout_w, ui.temp)
	field_align(text_layout, max(1, inner_w), align, multiline)
	line_h = text_layout.line_h

	rows := 4
	if options.rows > 0 {
		rows = options.rows
	}
	visible_rows := f32(rows)
	if options.max_rows > rows {
		visible_rows = clamp(f32(len(text_layout.lines)), f32(rows), f32(options.max_rows))
	}
	inner_h := visible_rows * line_h

	if has_previous {
		caret_point := caret_pos(text_layout, caret, upstream, after)
		if !multiline {
			if caret_point.x - edit_state.scroll.x > inner_w {
				edit_state.scroll.x = caret_point.x - inner_w
			}
			if caret_point.x - edit_state.scroll.x < 0 {
				edit_state.scroll.x = caret_point.x
			}

			max_scroll_x := max(0, text_layout.width - inner_w)
			edit_state.scroll.x = clamp(edit_state.scroll.x, 0, max_scroll_x)
			edit_state.scroll.y = 0
		} else {
			dragging_bar := edit_state.drag_mode == 4
			caret_may_move :=
				edit.changed || (!dragging_bar && (result.pressed || ui.pointer.down[.Left])) || key_moved(ui)
			if focused && caret_may_move {
				if caret_point.y - edit_state.scroll.y + line_h > inner_h {
					edit_state.scroll.y = caret_point.y + line_h - inner_h
				}
				if caret_point.y - edit_state.scroll.y < 0 {
					edit_state.scroll.y = caret_point.y
				}
			}
			edit_state.scroll.y = clamp(edit_state.scroll.y, 0, max(0, text_layout.height - inner_h))
			edit_state.scroll.x = 0
		}
	}

	wheel_here := ui.wheel_target == 0 && multiline && is_hovered(ui, id) && ui.pointer.wheel.y != 0
	if wheel_here && has_previous {
		new_scroll := clamp(edit_state.scroll.y - ui.pointer.wheel.y, 0, max(0, text_layout.height - inner_h))
		if new_scroll != edit_state.scroll.y {
			edit_state.scroll.y = new_scroll
			ui.pointer.wheel = {}
			ui.dirty = true
		}
	}

	width := options.width
	if width == {} {
		width = fixed(240)
		if multiline {
			width = grow()
		}
	}

	height := field_style.height
	if multiline {
		height = inner_h + padding.top + padding.bottom
	}

	border := field_style.border
	ring := field_style.ring
	if options.invalid {
		border = field_style.invalid_border
		ring = field_style.invalid_ring
	}
	fill := field_style.fill
	if shown_focus {
		border = options.invalid ? field_style.invalid_border : field_style.focus_border
		if field_style.focus_fill.a > 0 {
			fill = field_style.focus_fill
		}
	} else if !options.disabled && is_hovered(ui, id) {
		if field_style.hover_fill.a > 0 {
			fill = field_style.hover_fill
		}
		if field_style.hover_border.a > 0 && !options.invalid {
			border = field_style.hover_border
		}
	}

	radius := field_style.radius
	border_width := field_style.border_width
	if options.borderless {
		fill = {}
		border = {}
		border_width = 0
	}

	role := Role.Text_Field
	if multiline {
		role = .Text_Area
	}
	if password {
		role = .Password_Field
	}

	open := new(Field_Open, ui.temp)
	open.id = id
	open.options = options
	open.style = style
	open.multiline = multiline
	open.lo = lo
	open.hi = hi
	if !password {
		open.value = tclone(ui, text)
	}
	open.box = Box {
		width        = width,
		height       = fixed(height),
		fill         = fill,
		border       = border,
		border_width = border_width,
		radius       = radius,
		clickable    = true,
		focusable    = !options.disabled,
		disabled     = options.disabled,
		cursor       = .Text,
		role         = role,
		label        = options.label,
		text         = style,
	}
	if shown_focus && !options.borderless && ring.a > 0 && field_style.ring_spread > 0 {
		open.ring = {
			color  = ring,
			spread = field_style.ring_spread,
		}
	}

	caret_on := false
	composing := focused && len(edit_state.compose) > 0
	caret_visible := (focused && ui.window_focused && lo == hi) || composing
	if caret_visible {
		phase := ui.time - edit_state.blink
		cycle := phase - f64(int(phase / CARET_CYCLE)) * CARET_CYCLE
		caret_on = cycle < CARET_BLINK

		until_toggle := CARET_CYCLE - cycle
		if cycle < CARET_BLINK {
			until_toggle = CARET_BLINK - cycle
		}
		next := ui.time + until_toggle
		wake(ui, next + 0.001)
	}

	open.draw = new(Field_Draw, ui.temp)
	open.draw^ = {
		text_layout = text_layout,
		anchor      = anchor,
		head        = caret,
		compose_lo  = compose_lo,
		compose_hi  = compose_hi,
		scroll      = edit_state.scroll,
		padding     = padding,
		bleed       = {-border_width, -border_width, -border_width, -border_width},
		placeholder = tclone(ui, options.placeholder),
		focused     = shown_focus,
		caret       = caret_on,
		empty       = len(display) == 0,
		multiline   = multiline,
		upstream    = upstream,
		after       = after,
		align       = align,
		style       = new_clone(field_style^, ui.temp),
		scrollbar   = styles.scrollbar,
		bar_active  = edit_state.drag_mode ==
			4 || (is_hovered(ui, id) && has_previous && ui.pointer.pos.x >= previous.rect.x + previous.rect.w - 10),
	}
	if !shown_focus {
		open.draw.anchor = open.draw.head
	}

	if focused && has_previous {
		caret_point := caret_pos(text_layout, caret, upstream, after)
		origin_y := area.y - edit_state.scroll.y
		if !multiline {
			origin_y = area.y + (area.h - line_h) / 2
		}
		caret_x := area.x - edit_state.scroll.x + caret_point.x
		ui.ime = {
			active = true,
			rect   = {caret_x, origin_y + caret_point.y, 2, line_h},
		}
	}

	if edit.changed {
		ui.dirty = true
	}
	result.id = id
	result.changed = edit.changed || edit_state.menu_edit
	edit_state.menu_edit = false
	result.submitted = submitted
	result.committed = committed
	result.cancelled = cancelled
	open.edit = edit
	return result, open
}

@(private)
key_moved :: proc(ui: ^Context) -> bool {
	for event in ui.events {
		if event.kind == .Key && event.handled {
			return true
		}
	}
	return false
}

concat3 :: proc(ui: ^Context, a, b, c: string) -> string {
	buffer := make([]u8, len(a) + len(b) + len(c), ui.temp)
	copy(buffer, a)
	copy(buffer[len(a):], b)
	copy(buffer[len(a) + len(b):], c)
	return string(buffer)
}

Sel_State :: struct {
	anchor:      int,
	head:        int,
	drag_mode:   int,
	drag_a:      int,
	drag_b:      int,
	menu_open:   bool,
	granularity: int,
	goal_x:      f32,
	has_goal:    bool,
}

@(private)
sel_copy :: proc(ui: ^Context, text: string, selection: ^Sel_State) {
	lo := min(selection.anchor, selection.head)
	hi := max(selection.anchor, selection.head)
	if lo < hi && ui.host.clipboard_set != nil {
		ui.host.clipboard_set(ui.host.user, text[lo:hi])
	}
}

@(private)
selection_layout :: proc(ui: ^Context, node: ^Node, wrap_w: f32) -> ^Text_Layout {
	max_w: f32 = 0
	if node.wrap {
		max_w = wrap_w
	}
	text_layout := layout_text(ui, node.text, node.style, max_w, ui.temp)
	align_text(text_layout, wrap_w, node.text_align)
	return text_layout
}

@(private)
sel_keys :: proc(ui: ^Context, node: ^Node, selection: ^Sel_State, wrap_w: f32) {
	text := node.text
	primary := primary_mod(ui)
	word := word_mod(ui)
	is_mac := ui.host.platform == .Mac

	if key_pressed(ui, .A, {primary}) {
		selection.anchor = 0
		selection.head = len(text)
	}
	if key_pressed(ui, .C, {primary}) {
		sel_copy(ui, text, selection)
	}

	head := selection.head
	vertical := false
	switch {
	case key_pressed(ui, .Left, {.Shift}):
		head = prev_grapheme(text, head)
	case key_pressed(ui, .Right, {.Shift}):
		head = next_grapheme(text, head)
	case key_pressed(ui, .Left, {.Shift, word}):
		head = word_left(text, head)
	case key_pressed(ui, .Right, {.Shift, word}):
		head = word_right(text, head)
	case key_pressed(ui, .Home, {.Shift}), is_mac && key_pressed(ui, .Left, {.Shift, .Cmd}):
		head, _ = visual_line_bounds(selection_layout(ui, node, wrap_w), head)
	case key_pressed(ui, .End, {.Shift}), is_mac && key_pressed(ui, .Right, {.Shift, .Cmd}):
		_, head = visual_line_bounds(selection_layout(ui, node, wrap_w), head)
	case is_mac && key_pressed(ui, .Up, {.Shift, .Cmd}), !is_mac && key_pressed(ui, .Home, {.Shift, primary}):
		head = 0
	case is_mac && key_pressed(ui, .Down, {.Shift, .Cmd}), !is_mac && key_pressed(ui, .End, {.Shift, primary}):
		head = len(text)
	case key_pressed(ui, .Up, {.Shift}), key_peek(ui, .Down, {.Shift}):
		down := key_pressed(ui, .Down, {.Shift})
		text_layout := selection_layout(ui, node, wrap_w)
		line_idx := line_of(text_layout, head)
		if !selection.has_goal {
			selection.goal_x = line_x(text_layout, line_idx, head)
		}
		next_line := line_idx + (down ? 1 : -1)
		switch {
		case next_line < 0:
			head = 0
		case next_line >= len(text_layout.lines):
			head = len(text)
		case:
			head = offset_in_line(text_layout, next_line, selection.goal_x)
		}
		vertical = true
	case:
		return
	}

	selection.head = head
	selection.has_goal = vertical
	selection.granularity = 1
	ui.dirty = true
}

@(private)
selectable_text :: proc(ui: ^Context, node_idx: i32, result: Result, menu: bool) {
	node := &ui.nodes[node_idx]
	selection, _ := get_state(ui, sub_id(node.id, SELECTION_STATE_TAG), Sel_State)
	text := node.text
	selection.anchor = min(selection.anchor, len(text))
	selection.head = min(selection.head, len(text))
	previous, ok := ui.previous[node.id]

	result := result
	if result.right_clicked {
		set_focus(ui, node.id, false)
		result.focused = true
	}

	wrap_w: f32
	if ok {
		wrap_w = previous.rect.w - node.box.padding.left - node.box.padding.right
	}

	if ok && result.focused {
		origin := Vec2{previous.rect.x + node.box.padding.left, previous.rect.y + node.box.padding.top}

		if result.right_clicked {
			lo := min(selection.anchor, selection.head)
			hi := max(selection.anchor, selection.head)
			offset := offset_at(selection_layout(ui, node, wrap_w), ui.pointer.pos - origin)
			if offset < lo || offset > hi {
				selection.anchor = offset
				selection.head = offset
			}
		} else if result.pressed && ui.pointer.pressed[.Left] {
			text_layout := selection_layout(ui, node, wrap_w)
			offset := offset_at(text_layout, ui.pointer.pos - origin)
			selection.has_goal = false
			switch {
			case ui.pointer.clicks >= 3:
				selection.anchor = para_start(text, offset)
				selection.head = para_end(text, offset)
				selection.drag_mode = 3
				selection.granularity = 3
			case ui.pointer.clicks == 2:
				word_start, word_end := word_at(text, offset)
				selection.anchor = word_start
				selection.head = word_end
				selection.drag_mode = 2
				selection.granularity = 2
			case .Shift in ui.mods && selection.granularity > 1:
				unit_start, unit_end := word_at(text, offset)
				if selection.granularity == 3 {
					unit_start, unit_end = para_start(text, offset), para_end(text, offset)
				}
				if offset < selection.drag_a {
					selection.anchor = selection.drag_b
					selection.head = unit_start
				} else {
					selection.anchor = selection.drag_a
					selection.head = unit_end
				}
				selection.drag_mode = selection.granularity
			case:
				if .Shift in ui.mods {
					selection.head = offset
				} else {
					selection.anchor = offset
					selection.head = offset
				}
				selection.drag_mode = 1
				selection.granularity = 1
			}
			if selection.drag_mode == 1 || ui.pointer.clicks >= 2 {
				selection.drag_a = min(selection.anchor, selection.head)
				selection.drag_b = max(selection.anchor, selection.head)
			}
		} else if ui.active == node.id && ui.pointer.down[.Left] && ui.pointer.moved && selection.drag_mode != 0 {
			text_layout := selection_layout(ui, node, wrap_w)
			offset := offset_at(text_layout, ui.pointer.pos - origin)
			switch selection.drag_mode {
			case 1:
				selection.head = offset
			case 2:
				word_start, word_end := word_at(text, offset)
				if offset < selection.drag_a {
					selection.anchor = selection.drag_b
					selection.head = word_start
				} else {
					selection.anchor = selection.drag_a
					selection.head = word_end
				}
			case 3:
				if offset < selection.drag_a {
					selection.anchor = selection.drag_b
					selection.head = para_start(text, offset)
				} else {
					selection.anchor = selection.drag_a
					selection.head = para_end(text, offset)
				}
			}
			ui.dirty = true
		}
	}

	if !ui.pointer.down[.Left] {
		selection.drag_mode = 0
	}
	if result.focused {
		sel_keys(ui, node, selection, wrap_w)
	}

	keep := selection.menu_open
	selection.menu_open = false
	if menu {
		lo := min(selection.anchor, selection.head)
		hi := max(selection.anchor, selection.head)
		action, open := text_menu(ui, false, false, lo < hi, false, len(text) > 0)
		selection.menu_open = open

		#partial switch action {
		case .Copy:
			sel_copy(ui, text, selection)
		case .Select_All:
			selection.anchor = 0
			selection.head = len(text)
			ui.dirty = true
		}
	}

	if !result.focused && !keep && !selection.menu_open {
		selection.anchor = selection.head
	}
	node.a11y.sel_start = i32(min(selection.anchor, selection.head))
	node.a11y.sel_end = i32(max(selection.anchor, selection.head))
}

@(private)
paint_text_selection :: proc(ui: ^Context, node: ^Node, x, y: f32) {
	selection := peek_state(ui, sub_id(node.id, SELECTION_STATE_TAG), Sel_State)
	if selection == nil || selection.anchor == selection.head do return

	draw_selection(ui, node.layout, x, y, selection.anchor, selection.head, ui.styles.selection)
}

text_selection :: proc(ui: ^Context, id: Id) -> (int, int) {
	selection := peek_state(ui, sub_id(id, SELECTION_STATE_TAG), Sel_State)
	if selection == nil {
		return 0, 0
	}
	return min(selection.anchor, selection.head), max(selection.anchor, selection.head)
}

field_selection :: proc(ui: ^Context, id: Id) -> (int, int) {
	edit_state := peek_state(ui, sub_id(id, EDIT_STATE_TAG), Edit_State)
	if edit_state == nil {
		return 0, 0
	}
	return min(edit_state.anchor, edit_state.head), max(edit_state.anchor, edit_state.head)
}

composing :: proc(ui: ^Context) -> bool {
	for event in ui.events {
		if event.kind == .Compose && !event.handled && len(event.text) > 0 {
			return true
		}
	}
	edit_state := peek_state(ui, sub_id(ui.focus, EDIT_STATE_TAG), Edit_State)
	return edit_state != nil && len(edit_state.compose) > 0
}

set_field_selection :: proc(ui: ^Context, id: Id, anchor, head: int) {
	edit_state := peek_state(ui, sub_id(id, EDIT_STATE_TAG), Edit_State)
	if edit_state == nil do return

	edit_state.anchor = anchor
	edit_state.head = head
}
