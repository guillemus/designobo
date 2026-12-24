package dui

import "base:runtime"
import "core:math/linalg"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

UNDO_LIMIT :: 200
// Bytes of undo history a field keeps; its newest step is kept even past it.
UNDO_BYTES :: 1 << 20
UNDO_MERGE_TIME :: 1.0
// A field lays its text out as one line, so a pasted dump would hang it; Qt's QLineEdit caps it alike.
FIELD_MAX_LEN :: 32767
CARET_BLINK :: 0.53
EDIT_STATE_TAG :: 0xed17
SELECTION_STATE_TAG :: 0x5e1

Field :: struct {
	placeholder:      string,
	label:            string,
	width:            Size,
	disabled:         bool,
	read_only:        bool,
	// In UTF-16 units, as HTML's maxlength. 0 is FIELD_MAX_LEN in a field and none in a text area;
	// -1 is none.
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
	// Escape empties a non-empty field and keeps focus, as in a search field.
	clear_on_escape:  bool,
	no_drag:          bool,
	// Smart quotes and dashes. Default: on for mac text areas, off for passwords and mono fields.
	substitutions:    Toggle,
	// Sees each key before the field acts on it; returning true suppresses the field's default.
	key_hook:         proc(data: rawptr, key: Key, mods: Mods) -> bool,
	// Sees pasted text first. handled: false pastes as usual; true inserts replacement, if any.
	paste_hook:       proc(data: rawptr, text: string) -> (replacement: string, handled: bool),
	hook_data:        rawptr,
	// Read by AT after the name and value.
	description:      string,
	required:         bool,
	// A search field: AT announces it as one.
	search:           bool,
	// A visible caption that names the field; clicking it focuses the field.
	labelled_by:      Id,
}

// Default leaves the choice to the field kind and platform.
Toggle :: enum u8 {
	Default,
	On,
	Off,
}

Edit_Kind :: enum u8 {
	None,
	Insert,
	Delete,
	Other,
	Kill,
}

@(private)
Scroll_Req :: enum u8 {
	None,
	Start,
	End,
	Page_Up,
	Page_Down,
	Center,
}

Undo_Caret :: struct {
	anchor:   int,
	head:     int,
	upstream: bool,
	after:    bool,
}

// One replacement: bytes at ..< at + len(removed) became inserted.
Undo_Edit :: struct {
	at:       int,
	removed:  [dynamic]u8,
	inserted: [dynamic]u8,
}

// The edits of one undo step, in the order they were made.
Undo_Step :: struct {
	edits:  [dynamic]Undo_Edit,
	before: Undo_Caret,
	after:  Undo_Caret,
}

Edit_State :: struct {
	anchor:      int,
	head:        int,
	goal_x:      f32,
	has_goal:    bool,
	scroll:      Vec2,
	// How far down a text area's text can go, as last built; 0 when it all shows.
	scroll_max:  f32,
	compose:     [dynamic]u8,
	compose_at:  int,
	undo:        [dynamic]Undo_Step,
	redo:        [dynamic]Undo_Step,
	undo_bytes:  int,
	// Of the text the history leads to: the app may change the text between frames.
	undo_hash:   u64,
	// The history leads to layout.text instead, so there is no need to hash a huge text each key.
	undo_kept:   bool,
	layout:      Field_Layout,
	last_kind:   Edit_Kind,
	last_time:   f64,
	last_head:   int,
	blink:       f64,
	blink_sel:   [2]int,
	drag_mode:   int,
	drag_a:      int,
	drag_b:      int,
	was_focused: bool,
	menu_open:   bool,
	upstream:    bool,
	after:       bool,
	granularity: int,
	bar_grab:    f32,
	// When dragging past an edge last scrolled.
	auto_time:   f64,
	original:    [dynamic]u8,
	menu_edit:   bool,
	committed:   [dynamic]u8,
	drop_at:     int,
	commit_time: f64,
	keep_sel:    bool,
	read_only:   bool,
	text_len:    int,
	view_at_end: bool,
	primary:     [2]int,
	// Smart quotes and dashes as the user set them from the context menu: 1 on, -1 off.
	smart:       i8,
}

@(private)
edit_destroy :: proc(ui: ^UI, data: rawptr) {
	edit_state := (^Edit_State)(data)
	for &step in edit_state.undo {
		undo_step_free(&step)
	}

	for &step in edit_state.redo {
		undo_step_free(&step)
	}

	delete(edit_state.undo)
	delete(edit_state.redo)
	delete(edit_state.compose)
	delete(edit_state.original)
	delete(edit_state.committed)
	field_layout_destroy(&edit_state.layout)
}

@(private)
Edit_Ctx :: struct {
	ui:         ^UI,
	state:      ^Edit_State,
	buffer:     ^[dynamic]u8,
	style:      Text_Style,
	wrap_w:     f32,
	multiline:  bool,
	max_len:    int,
	changed:    bool,
	composed:   bool,
	read_only:  bool,
	password:   bool,
	align:      Align,
	view_h:     f32,
	scroll_req: Scroll_Req,
	paste_hook: proc(data: rawptr, text: string) -> (string, bool),
	hook_data:  rawptr,
	smart:      bool,
	// Whether the field keeps its layout between builds, and may still change it in this one.
	keeps:      bool,
	// Whether the kept layout is known to be of what the buffer holds.
	synced:     bool,
}

// Smart quotes and dashes for typed text at lo; returns the text to insert and where it starts.
@(private)
smart_substitute :: proc(text: string, lo: int, typed: string) -> (string, int) {
	before, _ := utf8.decode_last_rune_in_string(text[:lo])
	opening :=
		lo == 0 || strings.is_space(before) || strings.contains_rune("([{“‘—–-/", before)
	switch typed {
	case "\"":
		quote := "”"
		if opening do quote = "“"
		return quote, lo
	case "'":
		quote := "’"
		if opening do quote = "‘"
		return quote, lo
	case "-":
		if before == '-' do return "—", lo - 1
	}

	return typed, lo
}

@(private)
ec_text :: proc(edit: ^Edit_Ctx) -> string {
	return string(edit.buffer[:])
}

@(private)
ec_display :: proc(edit: ^Edit_Ctx, text: string) -> string {
	if !edit.password do return text

	return mask_text(edit.ui, text)
}

@(private)
ec_mask :: proc(edit: ^Edit_Ctx, offset: int) -> int {
	if !edit.password do return offset

	return mask_offset(ec_text(edit), offset)
}

@(private)
ec_unmask :: proc(edit: ^Edit_Ctx, masked_offset: int) -> int {
	if !edit.password do return masked_offset

	return unmask_offset(ec_text(edit), masked_offset)
}

@(private)
ec_layout :: proc(edit: ^Edit_Ctx) -> ^Text_Layout {
	max_w: f32 = 0
	if edit.multiline do max_w = edit.wrap_w
	if ec_keeps(edit) {
		ec_sync_buffer(edit)
		text_layout := field_layout_view(&edit.state.layout)
		field_align(text_layout, edit.wrap_w, edit.align, edit.multiline)
		return text_layout
	}

	display := ec_display(edit, ec_text(edit))
	text_layout := layout_text(edit.ui, display, edit.style, max_w, edit.ui.temp)
	field_align(text_layout, edit.wrap_w, edit.align, edit.multiline)
	return text_layout
}

@(private)
ec_keeps :: proc(edit: ^Edit_Ctx) -> bool {
	return edit.keeps && len(edit.buffer) <= FIELD_LAYOUT_TEXT_MAX
}

@(private)
ec_sync_buffer :: proc(edit: ^Edit_Ctx) {
	if edit.synced do return

	ec_sync(edit, ec_text(edit))
	edit.synced = true
}

// Brings the kept layout to text: the buffer, or the buffer with marked text in it.
@(private)
ec_sync :: proc(edit: ^Edit_Ctx, text: string) {
	edit_state := edit.state
	kept := &edit_state.layout
	change := text_difference(string(kept.text[:]), text)
	if edit_state.undo_kept && text_changed(change) {
		edit_state.undo_hash = hash_string(string(kept.text[:]))
		edit_state.undo_kept = false
	}

	field_layout_sync(edit.ui, kept, text, change, edit.style, edit.wrap_w)
	when DUI_ASSERTS do field_layout_check(kept, edit.style)
}

// Changes the buffer, and the kept layout with it.
@(private)
ec_buf_replace :: proc(edit: ^Edit_Ctx, lo, hi: int, insert: string) {
	if !ec_keeps(edit) {
		buf_replace(edit.buffer, lo, hi, insert)
		edit.synced = false
		return
	}

	ec_sync_buffer(edit)
	buf_replace(edit.buffer, lo, hi, insert)
	edit.synced = ec_keeps(edit)
	if edit.synced do field_layout_replace(&edit.state.layout, lo, hi, insert)
}

// The history now leads to what the buffer holds.
@(private)
undo_mark :: proc(edit: ^Edit_Ctx) {
	edit.state.undo_kept = edit.synced
	if !edit.synced do edit.state.undo_hash = hash_string(ec_text(edit))
}

@(private)
undo_fits :: proc(edit: ^Edit_Ctx) -> bool {
	edit_state := edit.state
	if ec_keeps(edit) do ec_sync_buffer(edit)
	if !edit_state.undo_kept do return hash_string(ec_text(edit)) == edit_state.undo_hash

	return edit.synced || string(edit_state.layout.text[:]) == ec_text(edit)
}

@(private)
field_align :: proc(text_layout: ^Text_Layout, w: f32, align: Align, multiline: bool) -> f32 {
	align_w := w
	if !multiline do align_w = max(w, text_layout.width)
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
ec_has_rtl :: proc(edit: ^Edit_Ctx) -> bool {
	if ec_keeps(edit) && edit.synced do return edit.state.layout.bidi_lines > 0

	return has_rtl(ec_text(edit))
}

@(private)
ec_bidi :: proc(edit: ^Edit_Ctx) -> bool {
	return !edit.password && (edit.style.dir == .RTL || ec_has_rtl(edit))
}

@(private)
ec_visual :: proc(edit: ^Edit_Ctx, head: int, right: bool) -> (int, bool, bool) {
	if !ec_bidi(edit) do return head, false, false

	upstream := edit.state.upstream && head == edit.state.head
	return visual_step(ec_layout(edit), head, upstream, right, edit.state.after)
}

@(private)
ec_rtl :: proc(edit: ^Edit_Ctx, head: int) -> bool {
	if !ec_bidi(edit) do return false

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
	if edit.password do return 0, len(text)

	return word_at(text, offset)
}

@(private)
push_undo :: proc(edit: ^Edit_Ctx, kind: Edit_Kind) {
	edit_state := edit.state
	ui := edit.ui

	undo_check(edit)

	new_kind := kind != edit_state.last_kind || kind == .Other
	paused := ui.time - edit_state.last_time > UNDO_MERGE_TIME
	caret_moved := edit_state.head != edit_state.last_head || edit_state.anchor != edit_state.head
	if new_kind || paused || caret_moved || len(edit_state.undo) == 0 {
		step := Undo_Step {
			edits  = make([dynamic]Undo_Edit, 0, 1, ui.allocator),
			before = ec_caret(edit),
		}
		append(&edit_state.undo, step)
		edit_state.undo_bytes += size_of(Undo_Step)

		for &redo_step in edit_state.redo {
			edit_state.undo_bytes -= undo_step_bytes(&redo_step)
			undo_step_free(&redo_step)
		}

		clear(&edit_state.redo)
		undo_trim(edit_state)
	}

	edit_state.last_kind = kind
	edit_state.last_time = ui.time
}

// Replaces lo..<hi with insert as part of the open undo step. Typing and deleting next to the
// step's last edit grow that edit, so a typed run costs its bytes rather than an edit per key.
@(private)
ec_splice :: proc(edit: ^Edit_Ctx, lo, hi: int, insert: string) {
	edit_state := edit.state
	invariant(len(edit_state.undo) > 0, "dui: edited text with no undo step")
	removed := ec_text(edit)[lo:hi]
	step := &edit_state.undo[len(edit_state.undo) - 1]

	last: ^Undo_Edit
	if len(step.edits) > 0 do last = &step.edits[len(step.edits) - 1]
	deleting := len(insert) == 0
	if last != nil do edit_state.undo_bytes -= undo_edit_bytes(last)

	switch {
	case last != nil && lo == hi && lo == last.at + len(last.inserted):
		append(&last.inserted, insert)
	case last != nil &&
	     deleting &&
	     lo >= last.at &&
	     hi == last.at + len(last.inserted) &&
	     len(last.inserted) > 0:
		resize(&last.inserted, lo - last.at)
	case last != nil && deleting && len(last.inserted) == 0 && hi == last.at:
		inject_at(&last.removed, 0, removed)
		last.at = lo
	case last != nil && deleting && len(last.inserted) == 0 && lo == last.at:
		append(&last.removed, removed)
	case:
		if last != nil do edit_state.undo_bytes += undo_edit_bytes(last)
		undo_edit := Undo_Edit {
			at       = lo,
			removed  = make([dynamic]u8, 0, len(removed), edit.ui.allocator),
			inserted = make([dynamic]u8, 0, len(insert), edit.ui.allocator),
		}
		append(&undo_edit.removed, removed)
		append(&undo_edit.inserted, insert)
		append(&step.edits, undo_edit)
		last = &step.edits[len(step.edits) - 1]
	}

	edit_state.undo_bytes += undo_edit_bytes(last)
	ec_buf_replace(edit, lo, hi, insert)
	undo_mark(edit)
	undo_trim(edit_state)
}

// The app changed the text since the history was made, so the history no longer fits it.
@(private)
undo_check :: proc(edit: ^Edit_Ctx) {
	edit_state := edit.state
	if len(edit_state.undo) == 0 && len(edit_state.redo) == 0 do return
	if undo_fits(edit) do return

	for &step in edit_state.undo {
		undo_step_free(&step)
	}

	for &step in edit_state.redo {
		undo_step_free(&step)
	}

	clear(&edit_state.undo)
	clear(&edit_state.redo)
	edit_state.undo_bytes = 0
}

@(private)
undo_trim :: proc(edit_state: ^Edit_State) {
	for len(edit_state.undo) > 1 &&
	    (len(edit_state.undo) > UNDO_LIMIT || edit_state.undo_bytes > UNDO_BYTES) {
		edit_state.undo_bytes -= undo_step_bytes(&edit_state.undo[0])
		undo_step_free(&edit_state.undo[0])
		ordered_remove(&edit_state.undo, 0)
	}

	invariant(len(edit_state.undo) <= UNDO_LIMIT, "dui: undo history is over its limit")
	when DUI_ASSERTS {
		history_bytes := 0
		for &step in edit_state.undo {
			history_bytes += undo_step_bytes(&step)
		}
		for &step in edit_state.redo {
			history_bytes += undo_step_bytes(&step)
		}
		invariant(history_bytes == edit_state.undo_bytes, "dui: undo byte count disagrees with the history")
	}
}

@(private)
undo_edit_bytes :: proc(undo_edit: ^Undo_Edit) -> int {
	return size_of(Undo_Edit) + len(undo_edit.removed) + len(undo_edit.inserted)
}

@(private)
undo_step_bytes :: proc(step: ^Undo_Step) -> int {
	bytes := size_of(Undo_Step)
	for &undo_edit in step.edits {
		bytes += undo_edit_bytes(&undo_edit)
	}
	return bytes
}

@(private)
undo_step_free :: proc(step: ^Undo_Step) {
	for undo_edit in step.edits {
		delete(undo_edit.removed)
		delete(undo_edit.inserted)
	}
	delete(step.edits)
}

@(private)
ec_caret :: proc(edit: ^Edit_Ctx) -> Undo_Caret {
	return {edit.state.anchor, edit.state.head, edit.state.upstream, edit.state.after}
}

@(private)
ec_set_caret :: proc(edit: ^Edit_Ctx, caret: Undo_Caret) {
	edit.state.anchor = caret.anchor
	edit.state.head = caret.head
	edit.state.upstream = caret.upstream
	edit.state.after = caret.after
}

@(private)
ec_replace :: proc(edit: ^Edit_Ctx, lo, hi: int, insert: string, kind: Edit_Kind) {
	if edit.read_only do return

	// A UTF-16 unit takes at most 3 UTF-8 bytes, so a paste far past max_len is cut before cleaning
	// walks all of it.
	insert := insert
	if edit.max_len > 0 && len(insert) > 3 * edit.max_len + 3 {
		cut := 3 * edit.max_len + 3
		for cut > 0 && insert[cut] & 0xc0 == 0x80 do cut -= 1
		insert = insert[:cut]
	}

	text := clean_text(insert, edit.ui.temp)
	if !edit.multiline && strings.contains_rune(text, '\n') {
		flattened := make([]u8, len(text), edit.ui.temp)
		for i in 0 ..< len(text) {
			flattened[i] = text[i]
			if text[i] == '\n' do flattened[i] = ' '
		}

		text = string(flattened)
	}

	lo, hi := lo, hi
	// A visual selection across a direction boundary replaces each of its ranges: the text goes in
	// the first, the others are deleted.
	ranges: [][2]int
	selection_lo := min(edit.state.anchor, edit.state.head)
	selection_hi := max(edit.state.anchor, edit.state.head)
	if lo != hi && lo == selection_lo && hi == selection_hi {
		ranges = ec_ranges(edit)
	}

	removed := 0
	if len(ranges) > 0 {
		for range in ranges[1:] {
			removed += utf16_len(ec_text(edit)[range[0]:range[1]])
		}

		lo = ranges[0][0]
		hi = ranges[0][1]
	}

	if edit.max_len > 0 {
		current := ec_text(edit)
		room := edit.max_len - utf16_len(current[:lo]) - utf16_len(current[hi:]) + removed
		text = utf16_prefix(text, max(0, room))
	}

	if lo == hi && len(text) == 0 && len(ranges) <= 1 {
		return
	}

	push_undo(edit, kind)
	if len(ranges) > 1 {
		#reverse for range in ranges[1:] {
			ec_splice(edit, range[0], range[1], "")
		}
	}

	ec_splice(edit, lo, hi, text)

	edit.state.anchor = lo + len(text)
	edit.state.head = edit.state.anchor
	invariant(edit.state.head <= len(ec_text(edit)), "dui: caret after a replacement is outside the text")
	edit.state.last_head = edit.state.head
	edit.state.has_goal = false
	edit.state.upstream = false
	edit.state.after = false
	edit.state.granularity = 1
	edit.changed = true
}

// The logical ranges a selection covers. A selection within one line that crosses a direction
// boundary is visual: it holds the characters drawn between its two ends, which can be several
// logical ranges, in logical order.
@(private)
ec_ranges :: proc(edit: ^Edit_Ctx) -> [][2]int {
	lo, hi := sel_range(edit.state)
	single := make([][2]int, 1, edit.ui.temp)
	single[0] = {lo, hi}
	if lo == hi || !ec_bidi(edit) {
		return single
	}

	text_layout := ec_layout(edit)
	if line_count(text_layout) == 0 do return single

	anchor := edit.state.anchor
	head := edit.state.head
	line_idx := line_of(text_layout, anchor)
	if line_of_affine(text_layout, head, edit.state.upstream) != line_idx {
		return single
	}

	line := line_at(text_layout, line_idx)
	if !is_bidi(line) do return single
	// All of it, whatever is drawn between the places its two ends are at.
	if lo <= line.start && hi >= line.end do return single

	x0 := offset_x(line, anchor)
	x1 := offset_x(line, head, edit.state.after)
	if x0 > x1 do x0, x1 = x1, x0

	ranges := make([dynamic][2]int, 0, 4, edit.ui.temp)
	text := text_layout.text
	for offset := line.start; offset < line.end; {
		next := next_grapheme(text, offset)
		spans := range_spans(text_layout, line_idx, offset, next)
		if len(spans) > 0 {
			middle := (spans[0][0] + spans[0][1]) / 2
			if middle > x0 && middle < x1 {
				count := len(ranges)
				if count > 0 && ranges[count - 1][1] == offset {
					ranges[count - 1][1] = next
				} else {
					append(&ranges, [2]int{offset, next})
				}
			}
		}

		offset = next
	}

	if len(ranges) == 0 do return single

	when DUI_ASSERTS {
		text_len := len(ec_text(edit))
		last_end := 0
		for range in ranges {
			invariant(range[0] >= last_end, "dui: text ranges are out of order")
			invariant(range[0] <= range[1] && range[1] <= text_len, "dui: text range is outside the text")
			last_end = range[1]
		}
	}
	return ranges[:]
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
		if dir < 0 do target = 0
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
	} else if next_line >= line_count(text_layout) {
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

	builder := strings.builder_make(edit.ui.temp)
	for range in ec_ranges(edit) {
		strings.write_string(&builder, ec_text(edit)[range[0]:range[1]])
	}

	set_clipboard(edit.ui, strings.to_string(builder))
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
	if host.clipboard_get == nil || edit.read_only {
		return
	}

	lo, hi := sel_range(edit.state)
	clipboard := host.clipboard_get(host.user, edit.ui.temp)
	if edit.paste_hook != nil {
		replacement, handled := edit.paste_hook(edit.hook_data, clipboard)
		// The hook may have changed the app's text.
		edit.synced = false
		if handled do clipboard = replacement
	}
	if len(clipboard) > 0 {
		ec_replace(edit, lo, hi, clipboard, .Other)
	}
}

@(private)
ec_select_all :: proc(edit: ^Edit_Ctx) {
	edit.state.anchor = 0
	edit.state.head = len(ec_text(edit))
}

// The kind of move a key made, as an AT reads it: Home is a line move to the beginning, and so on.
@(private)
selection_note :: proc(edit: ^Edit_Ctx, event: ^Event, id: Id) -> Selection_Note {
	base := event.mods - {.Shift}
	change: Selection_Change = .Move
	if .Shift in event.mods do change = .Extend
	note := Selection_Note {
		id     = id,
		change = change,
	}

	#partial switch event.key {
	case .Left, .Right:
		switch base {
		case {}:
			note.granularity = .Character
		case {word_mod(edit.ui)}:
			note.granularity = .Word
		case:
			note.granularity = .Line
		}
	case .Home, .End:
		note.granularity = .Document
		if base == {} do note.granularity = .Line
	case .Up, .Down:
		note.granularity = .Document
		if base == {} && edit.multiline {
			note.granularity = .Line
		}
	case .A:
		note.granularity = .All
	}

	back := event.key == .Left || event.key == .Up || event.key == .Home
	if note.granularity == .Line || note.granularity == .Document {
		note.direction = .End
		if back do note.direction = .Beginning
	} else if note.granularity != .All {
		note.direction = .Next
		if back do note.direction = .Previous
	}

	return note
}

@(private)
ec_word_move :: proc(edit: ^Edit_Ctx, left: bool, extend: bool) {
	text := ec_text(edit)
	head := edit.state.head
	target: int
	switch {
	case edit.password:
		target = len(text)
		if left do target = 0
	case left:
		target = word_left(text, head)
	case edit.ui.host.platform == .Windows:
		target = word_next_start(text, head)
	case:
		target = word_right(text, head)
	}

	anchor := edit.state.anchor
	if extend && ((head > anchor && target < anchor) || (head < anchor && target > anchor)) {
		target = anchor
	}

	ec_move(edit, target, extend)
}

// Moves the caret by the viewport height minus one line, keeping the goal column.
@(private)
ec_page :: proc(edit: ^Edit_Ctx, dir: int, extend: bool) {
	if !edit.multiline {
		target := len(edit.buffer)
		if dir < 0 do target = 0
		ec_move(edit, target, extend)
		return
	}

	edit_state := edit.state
	text_layout := ec_layout(edit)
	line_h := max(1, text_layout.line_h)
	line_idx := line_of_affine(text_layout, edit_state.head, edit_state.upstream)
	if !edit_state.has_goal {
		edit_state.goal_x = line_x(text_layout, line_idx, edit_state.head)
	}

	goal := edit_state.goal_x

	rows := max(1, int((edit.view_h - line_h) / line_h + 0.5))
	next_line := line_idx + dir * rows
	switch {
	case next_line < 0:
		ec_move(edit, 0, extend)
	case next_line >= line_count(text_layout):
		ec_move(edit, len(edit.buffer), extend)
	case:
		offset, upstream := offset_in_line_affine(text_layout, next_line, goal)
		ec_move(edit, offset, extend, upstream)
	}

	edit_state.has_goal = true
	edit_state.goal_x = goal
}

// Where Backspace deletes back to: a trailing combining mark goes alone, unless the cluster is an emoji sequence.
@(private)
backspace_target :: proc(text: string, head: int) -> int {
	start := prev_grapheme(text, head)
	cluster := text[start:head]
	last, size := utf8.decode_last_rune_in_string(cluster)
	selector := (last >= 0xfe00 && last <= 0xfe0f) || (last >= 0xe0100 && last <= 0xe01ef)
	is_mark := (unicode.is_nonspacing_mark(last) || unicode.is_enclosing_mark(last)) && !selector
	emoji := strings.contains_rune(cluster, 0x200d) || strings.contains_rune(cluster, 0xfe0f)
	if size < len(cluster) && is_mark && !emoji {
		return head - size
	}

	return start
}

@(private)
ec_backspace :: proc(edit: ^Edit_Ctx, decompose: bool) {
	text := ec_text(edit)
	head := edit.state.head
	if head == 0 do return

	if decompose {
		last_rune, size := utf8.decode_last_rune_in_string(text[:head])
		if base, ok := decompose_last(last_rune); ok {
			buf: [4]u8
			encoded, encoded_len := utf8.encode_rune(base)
			copy(buf[:], encoded[:encoded_len])
			ec_replace(edit, head - size, head, string(buf[:encoded_len]), .Delete)
			return
		}
	}

	ec_replace(edit, backspace_target(text, head), head, "", .Delete)
}

@(private)
ec_kill :: proc(edit: ^Edit_Ctx, lo, hi: int) {
	if lo >= hi do return

	ui := edit.ui
	edit_state := edit.state
	appending := edit_state.last_kind == .Kill && edit_state.last_head == edit_state.head
	if !appending do clear(&ui.kill_ring)

	append(&ui.kill_ring, ec_text(edit)[lo:hi])
	ec_replace(edit, lo, hi, "", .Kill)
}

@(private)
ec_transpose :: proc(edit: ^Edit_Ctx) {
	text := ec_text(edit)
	head := edit.state.head
	if head == 0 || text[head - 1] == '\n' && (head >= len(text) || text[head] == '\n') {
		return
	}

	mid := head
	if head >= len(text) || text[head] == '\n' {
		mid = prev_grapheme(text, head)
	}

	before := prev_grapheme(text, mid)
	after := next_grapheme(text, mid)
	if before == mid || after == mid || text[before] == '\n' || text[mid] == '\n' {
		return
	}

	swapped := concat3(edit.ui, text[mid:after], text[before:mid], "")
	ec_replace(edit, before, after, swapped, .Other)
}

@(private)
ec_newline :: proc(edit: ^Edit_Ctx, keep_caret := false) {
	lo, hi := sel_range(edit.state)
	ec_replace(edit, lo, hi, "\n", .Other)
	if keep_caret && edit.changed {
		edit.state.anchor = lo
		edit.state.head = lo
		edit.state.last_head = lo
	}
}

// Emacs keys of the macOS text system (Ctrl and Ctrl+Option).
@(private)
ec_emacs :: proc(edit: ^Edit_Ctx, key: Key, shift, option: bool) -> bool {
	edit_state := edit.state
	text := ec_text(edit)
	head := edit_state.head
	lo, hi := sel_range(edit_state)

	if option {
		#partial switch key {
		case .B:
			ec_word_move(edit, true, shift)
		case .F:
			ec_word_move(edit, false, shift)
		case:
			return false
		}

		return true
	}

	if shift {
		#partial switch key {
		case .K, .H, .D, .T, .O, .Y, .L:
			return false
		}
	}

	#partial switch key {
	case .A:
		ec_move(edit, para_start(text, head), shift)
	case .E:
		ec_move(edit, para_end(text, head), shift)
	case .B:
		ec_move(edit, prev_grapheme(text, head), shift)
	case .F:
		ec_move(edit, next_grapheme(text, head), shift)
	case .N:
		ec_vertical(edit, 1, shift)
		return true
	case .P:
		ec_vertical(edit, -1, shift)
		return true
	case .V:
		ec_page(edit, 1, shift)
		return true
	case .L:
		edit.scroll_req = .Center
	case .H, .D, .K, .T, .O, .Y:
		if edit.read_only do return true

		#partial switch key {
		case .H:
			if lo != hi {
				ec_replace(edit, lo, hi, "", .Other)
			} else {
				ec_backspace(edit, false)
			}
		case .D:
			if lo != hi {
				ec_replace(edit, lo, hi, "", .Other)
			} else {
				ec_replace(edit, head, next_grapheme(text, head), "", .Delete)
			}
		case .K:
			end := para_end(text, head)
			if end == head && end < len(text) {
				end += 1
			}

			ec_kill(edit, head, end)
		case .T:
			ec_transpose(edit)
		case .O:
			if edit.multiline {
				ec_newline(edit, true)
			}
		case .Y:
			if len(edit.ui.kill_ring) > 0 {
				ec_replace(edit, lo, hi, string(edit.ui.kill_ring[:]), .Other)
			}
		}
	case:
		return false
	}

	edit_state.has_goal = false
	return true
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

	if is_mac && (base == {.Ctrl} || base == {.Ctrl, .Alt}) {
		#partial switch event.key {
		case .A, .B, .D, .E, .F, .H, .K, .L, .N, .O, .P, .T, .V, .Y:
			keep_goal = event.key == .N || event.key == .P || event.key == .V
			return ec_emacs(edit, event.key, shift, .Alt in base)
		}
	}

	if edit.read_only && mods == {} {
		#partial switch event.key {
		case .Left, .Right, .Up, .Down:
			return false
		}
	}

	#partial switch event.key {
	case .Left, .Right:
		left := event.key == .Left
		switch {
		case base == {}:
			if has_selection && !shift {
				target := hi
				if left do target = lo
				// A visual selection collapses to its visual edge.
				if len(ec_ranges(edit)) > 1 {
					line := line_at(ec_layout(edit), line_of(ec_layout(edit), edit_state.anchor))
					anchor_x := offset_x(line, edit_state.anchor)
					head_x := offset_x(line, head, edit_state.after)
					target = head
					if (anchor_x < head_x) == left do target = edit_state.anchor
				}

				ec_move(edit, target, false)
			} else {
				target := next_grapheme(text, head)
				if left do target = prev_grapheme(text, head)
				moved, after, ok := ec_visual(edit, head, !left)
				if ok do target = moved
				ec_move(edit, target, shift)
				edit_state.after = after
			}
		case base == {word}:
			if ec_rtl(edit, head) do left = !left
			ec_word_move(edit, left, shift)
		case is_mac && (base == {.Cmd} || base == {.Ctrl}):
			line_start, line_end := ec_line_bounds(edit, head)
			if ec_rtl(edit, head) do left = !left
			if left {
				ec_move(edit, line_start, shift)
			} else {
				ec_move(edit, line_end, shift, true)
			}
		case:
			return false
		}

	case .Home, .End:
		to_end := event.key == .End
		switch {
		case base == {} && is_mac && edit.multiline:
			if shift {
				target := 0
				if to_end do target = len(text)
				ec_move(edit, target, true)
			} else {
				edit.scroll_req = .Start
				if to_end do edit.scroll_req = .End
			}
		case base == {}:
			line_start, line_end := ec_line_bounds(edit, head)
			target := line_start
			if to_end do target = line_end
			ec_move(edit, target, shift, to_end)
		case base == {primary} && !is_mac:
			target := 0
			if to_end do target = len(text)
			ec_move(edit, target, shift)
		case:
			return false
		}

	case .Page_Up, .Page_Down:
		dir := 1
		if event.key == .Page_Up do dir = -1
		switch {
		case is_mac && base == {} && shift, is_mac && base == {.Alt}, !is_mac && base == {}:
			ec_page(edit, dir, shift)
			keep_goal = true
		case is_mac && (base == {} || base == {.Ctrl}) && edit.multiline:
			edit.scroll_req = .Page_Down
			if dir < 0 do edit.scroll_req = .Page_Up
		case:
			return false
		}

	case .Up, .Down:
		dir := 1
		if event.key == .Up do dir = -1

		switch {
		case base == {} && !edit.multiline && !is_mac:
			return false
		case base == {}:
			if has_selection && !shift {
				edge := hi
				if dir < 0 do edge = lo
				ec_move(edit, edge, false)
			}

			ec_vertical(edit, dir, shift)
			keep_goal = true
		case base == {.Cmd} && is_mac:
			target := len(text)
			if dir < 0 do target = 0
			ec_move(edit, target, shift)
		case (base == {.Alt} && is_mac) || (base == {.Ctrl} && !is_mac && shift):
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
		decompose := is_mac && base == {.Ctrl}
		deletes_selection :=
			base == {} ||
			base == {word} ||
			decompose ||
			(is_mac && (base == {.Cmd} || base == {.Ctrl, .Alt})) ||
			(!is_mac && base == {.Alt})
		if !deletes_selection do return false

		if edit.read_only do return true

		if has_selection {
			ec_replace(edit, lo, hi, "", .Other)
			return true
		}

		switch {
		case base == {}:
			if len(text) == 0 do return false

			ec_backspace(edit, false)
		case decompose:
			ec_backspace(edit, true)
		case base == {word} || base == {.Ctrl, .Alt}:
			target := word_left(text, head)
			if edit.password do target = 0
			ec_replace(edit, target, head, "", .Other)
		case:
			line_start, _ := ec_line_bounds(edit, head)
			if line_start == head && line_start > 0 {
				line_start = prev_grapheme(text, line_start)
			}

			ec_replace(edit, line_start, head, "", .Other)
		}

	case .Delete:
		if !is_mac && mods == {.Shift} && has_selection {
			ec_cut(edit)
			return true
		}
		if edit.read_only do return true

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
		if is_mac do return false

		switch mods {
		case {.Ctrl}:
			ec_copy(edit)
		case {.Shift}:
			ec_paste(edit)
		case:
			return false
		}

	case .Enter:
		newline := base == {} || (is_mac && (base == {.Ctrl} || base == {.Alt}))
		if !newline do return false

		if edit.multiline {
			ec_newline(edit)
			return true
		}

		return is_mac && base == {.Alt}

	case .Tab:
		if !is_mac || base != {.Alt} {
			return false
		}

		ec_replace(edit, lo, hi, "\t", .Insert)

	case .A, .C, .X, .V, .Z, .Y:
		plain_paste := event.key == .V && shift && base == {primary, .Alt}
		if base != {primary} && !plain_paste {
			return false
		}

		#partial switch event.key {
		case .A:
			if shift do return false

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

	case:
		return false
	}

	return true
}

@(private)
ec_undo :: proc(edit: ^Edit_Ctx) {
	edit_state := edit.state
	if edit.read_only do return
	undo_check(edit)
	if len(edit_state.undo) == 0 do return

	step := pop(&edit_state.undo)
	step.after = ec_caret(edit)
	#reverse for undo_edit in step.edits {
		ec_buf_replace(
			edit,
			undo_edit.at,
			undo_edit.at + len(undo_edit.inserted),
			string(undo_edit.removed[:]),
		)
	}
	append(&edit_state.redo, step)

	ec_set_caret(edit, step.before)
	invariant(edit_state.anchor >= 0 && edit_state.anchor <= len(ec_text(edit)), "dui: undone caret anchor is outside the text")
	invariant(edit_state.head >= 0 && edit_state.head <= len(ec_text(edit)), "dui: undone caret head is outside the text")
	undo_mark(edit)
	edit_state.last_kind = .None
	edit.changed = true
}

@(private)
ec_redo :: proc(edit: ^Edit_Ctx) {
	edit_state := edit.state
	if edit.read_only do return
	undo_check(edit)
	if len(edit_state.redo) == 0 do return

	step := pop(&edit_state.redo)
	step.before = ec_caret(edit)
	for undo_edit in step.edits {
		ec_buf_replace(
			edit,
			undo_edit.at,
			undo_edit.at + len(undo_edit.removed),
			string(undo_edit.inserted[:]),
		)
	}
	append(&edit_state.undo, step)

	ec_set_caret(edit, step.after)
	invariant(edit_state.anchor >= 0 && edit_state.anchor <= len(ec_text(edit)), "dui: redone caret anchor is outside the text")
	invariant(edit_state.head >= 0 && edit_state.head <= len(ec_text(edit)), "dui: redone caret head is outside the text")
	undo_mark(edit)
	edit_state.last_kind = .None
	edit.changed = true
}

@(private)
Edit_Action :: enum u8 {
	None,
	Cut,
	Copy,
	Paste,
	Select_All,
	Undo,
	Redo,
	Delete,
	Upper,
	Lower,
	Capitalize,
	Substitutions_Panel,
	Smart,
}

// Commands an app's Edit menu sends to the text field being edited.
Edit_Command :: enum u8 {
	Undo,
	Redo,
	Cut,
	Copy,
	Paste,
	Delete,
	Select_All,
}

Edit_Commands :: bit_set[Edit_Command]

// What the focused text field can do now. While a menu or menu button has focus, it is the field
// focused before, as a native Edit menu sees the first responder. Call it as the menu opens.
edit_commands :: proc(ui: ^UI) -> Edit_Commands {
	if ui.edit_target == 0 do return {}

	caps := ui.edit_caps
	if .Paste in caps &&
	   (ui.host.clipboard_get == nil || len(ui.host.clipboard_get(ui.host.user, ui.temp)) == 0) {
		caps -= {.Paste}
	}

	return caps
}

// Runs an Edit menu command on the field edit_commands describes, as its keyboard shortcut would.
edit_command :: proc(ui: ^UI, command: Edit_Command) {
	if command not_in ui.edit_caps do return

	ui.edit_queued = command
	ui.dirty = true
}

// The standard Edit menu items, enabled by edit_commands. Call inside a menu.
edit_menu_items :: proc(ui: ^UI) {
	can := edit_commands(ui)
	redo_hint := "Ctrl+Y"
	if ui.host.platform == .Mac do redo_hint = "⇧⌘Z"

	items := [?]struct {
		label:   string,
		command: Edit_Command,
		hint:    string,
	} {
		{"Undo", .Undo, key_hint(ui, "Z")},
		{"Redo", .Redo, redo_hint},
		{"Cut", .Cut, key_hint(ui, "X")},
		{"Copy", .Copy, key_hint(ui, "C")},
		{"Paste", .Paste, key_hint(ui, "V")},
		{"Delete", .Delete, ""},
		{"Select All", .Select_All, key_hint(ui, "A")},
	}

	for item in items {
		if item.command == .Cut || item.command == .Select_All {
			menu_separator(ui)
		}

		if menu_item(
			ui,
			item.label,
			{shortcut = item.hint, disabled = item.command not_in can, key = u64(item.command)},
		) {
			edit_command(ui, item.command)
		}
	}
}

@(private)
edit_target_update :: proc(ui: ^UI) {
	if ui.edit_target == 0 || ui.focus == ui.edit_target {
		return
	}

	if ui.focus == 0 {
		if !menu_open(ui) do ui.edit_target = 0
		return
	}

	node_idx := find_node_back(ui, ui.focus)
	if node_idx < 0 do return

	node := &ui.nodes[node_idx]
	a11y := node_a11y(ui, node)
	role := node_role(ui, node)
	is_popup := (a11y != nil && .Has_Popup in a11y.states) || role == .Menu_Item || role == .Menu
	if is_popup || menu_open(ui) {
		return
	}

	ui.edit_target = 0
}

@(private)
edit_caps_of :: proc(can: Text_Menu) -> Edit_Commands {
	caps: Edit_Commands
	if can.undo do caps += {.Undo}
	if can.redo do caps += {.Redo}
	if can.cut do caps += {.Cut}
	if can.copy do caps += {.Copy}
	if can.paste do caps += {.Paste}
	if can.delete do caps += {.Delete}
	if can.all do caps += {.Select_All}

	return caps
}

@(private)
EDIT_ACTIONS := [Edit_Command]Edit_Action {
	.Undo       = .Undo,
	.Redo       = .Redo,
	.Cut        = .Cut,
	.Copy       = .Copy,
	.Paste      = .Paste,
	.Delete     = .Delete,
	.Select_All = .Select_All,
}

// What a field's context menu can do right now; selectable text only copies.
@(private)
Text_Menu :: struct {
	editable:      bool,
	undo:          bool,
	redo:          bool,
	cut:           bool,
	copy:          bool,
	paste:         bool,
	delete:        bool,
	all:           bool,
	// A field on a Mac that offers Substitutions.
	substitutions: bool,
	smart:         bool,
}

@(private)
key_hint :: proc(ui: ^UI, key: string) -> string {
	if ui.host.platform == .Mac {
		return strings.concatenate({"⌘", key}, ui.temp)
	}

	return strings.concatenate({"Ctrl+", key}, ui.temp)
}

@(private)
text_menu :: proc(ui: ^UI, can: Text_Menu) -> (action: Edit_Action, open: bool) {
	editable := can.editable

	if context_menu(ui, {key = u64(ui.last_id)}) {
		open = true
		mac := ui.host.platform == .Mac && can.substitutions && ui.host.substitutions_panel != nil

		if editable {
			if menu_item(ui, "Undo", {shortcut = key_hint(ui, "Z"), disabled = !can.undo}) {
				action = .Undo
			}

			redo_hint := "Ctrl+Y"
			if ui.host.platform == .Mac do redo_hint = "⇧⌘Z"
			if menu_item(ui, "Redo", {shortcut = redo_hint, disabled = !can.redo}) {
				action = .Redo
			}

			menu_separator(ui)
		}

		if editable && menu_item(ui, "Cut", {shortcut = key_hint(ui, "X"), disabled = !can.cut}) {
			action = .Cut
		}
		if menu_item(ui, "Copy", {shortcut = key_hint(ui, "C"), disabled = !can.copy}) {
			action = .Copy
		}

		can_paste :=
			can.paste &&
			ui.host.clipboard_get != nil &&
			len(ui.host.clipboard_get(ui.host.user, ui.temp)) > 0
		if editable &&
		   menu_item(ui, "Paste", {shortcut = key_hint(ui, "V"), disabled = !can_paste}) {
			action = .Paste
		}
		if editable && menu_item(ui, "Delete", {disabled = !can.delete}) {
			action = .Delete
		}

		if editable do menu_separator(ui)

		if menu_item(ui, "Select All", {shortcut = key_hint(ui, "A"), disabled = !can.all}) {
			action = .Select_All
		}

		if editable && ui.host.platform == .Mac {
			menu_separator(ui)
			if mac {
				if submenu(ui, "Substitutions") {
					if menu_item(ui, "Show Substitutions") {
						action = .Substitutions_Panel
					}

					menu_separator(ui)
					smart := can.smart
					if menu_check(ui, "Smart Quotes and Dashes", &smart) {
						action = .Smart
					}
				}
			}
			if submenu(ui, "Transformations", {disabled = !can.delete}) {
				if menu_item(ui, "Make Upper Case") do action = .Upper
				if menu_item(ui, "Make Lower Case") do action = .Lower
				if menu_item(ui, "Capitalize") do action = .Capitalize
			}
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
	case .Undo:
		ec_undo(edit)
	case .Redo:
		ec_redo(edit)
	case .Delete:
		lo, hi := sel_range(edit.state)
		ec_replace(edit, lo, hi, "", .Other)
	case .Substitutions_Panel, .Smart:
	case .Upper, .Lower, .Capitalize:
		lo, hi := sel_range(edit.state)
		selected := ec_text(edit)[lo:hi]
		changed: string
		#partial switch action {
		case .Upper:
			changed = strings.to_upper(selected, edit.ui.temp)
		case .Lower:
			changed = strings.to_lower(selected, edit.ui.temp)
		case:
			changed = capitalize(selected, edit.ui.temp)
		}

		ec_replace(edit, lo, hi, changed, .Other)
		edit.state.anchor = lo
	}
}

@(private)
capitalize :: proc(text: string, allocator := context.temp_allocator) -> string {
	builder := strings.builder_make(0, len(text), allocator)
	start := true
	for r in text {
		if unicode.is_letter(r) {
			letter := unicode.to_lower(r)
			if start do letter = unicode.to_upper(r)
			strings.write_rune(&builder, letter)
			start = false
		} else {
			strings.write_rune(&builder, r)
			start = unicode.is_space(r)
		}
	}

	return strings.to_string(builder)
}

@(private)
TEXT_DRAG_SLOP :: 4

// Drag auto-scroll speed, in points per second per point the pointer is past the edge.
@(private)
AUTOSCROLL_RATE :: 7
@(private)
AUTOSCROLL_STEP :: 1.0 / 60

// Whether local (relative to the text origin) lies on the drawn selection.
@(private)
ec_on_selection :: proc(edit: ^Edit_Ctx, local: Vec2) -> bool {
	lo, hi := sel_range(edit.state)
	if lo == hi do return false

	text_layout := ec_layout(edit)
	rows := [2]int{0, line_count(text_layout)}
	if edit.multiline {
		if local.y < 0 || local.y >= text_layout.height do return false

		row := min(int(local.y / text_layout.line_h), rows[1] - 1)
		rows = {row, row + 1}
	}
	for line_idx in rows[0] ..< rows[1] {
		for span in range_spans(text_layout, line_idx, ec_mask(edit, lo), ec_mask(edit, hi), edit.ui.temp) {
			if local.x >= span[0] && local.x < span[1] {
				return true
			}
		}
	}

	return false
}

// Moves (or copies) the selected text to at as one undo step and selects it there.
@(private)
ec_drop_text :: proc(edit: ^Edit_Ctx, lo, hi, at: int, copy_text: bool) {
	if edit.read_only || lo >= hi {
		return
	}

	moved := strings.clone(ec_text(edit)[lo:hi], edit.ui.temp)
	at := at

	edit.state.last_kind = .None
	push_undo(edit, .Other)
	if !copy_text {
		ec_splice(edit, lo, hi, "")
		if at > hi do at -= hi - lo
	}

	ec_splice(edit, at, at, moved)
	edit.state.anchor = at
	edit.state.head = at + len(moved)
	invariant(edit.state.head <= len(ec_text(edit)), "dui: dropped text selection is outside the text")
	edit.state.last_head = edit.state.head
	edit.state.has_goal = false
	edit.state.upstream = false
	edit.state.after = false
	edit.changed = true
}

// A lone spacing accent, as a dead key shows while it waits for the next letter.
@(private)
dead_key_marked :: proc(marked: string) -> bool {
	r, size := utf8.decode_rune_in_string(marked)
	if size != len(marked) do return false

	switch r {
	case '`',
	     '^',
	     '~',
	     '"',
	     '\'',
	     '´',
	     '¨',
	     '¯',
	     '¸',
	     'ˆ',
	     'ˇ',
	     '˘',
	     '˙',
	     '˚',
	     '˛',
	     '˜',
	     '˝':
		return true
	}

	return false
}

// Ends the composition: commit inserts the marked text over the selection, cancel drops it.
// The IME is told to forget its marked text, and the commit it may still send is skipped.
@(private)
ec_end_compose :: proc(edit: ^Edit_Ctx, commit: bool) {
	edit_state := edit.state
	if len(edit_state.compose) == 0 do return

	if commit {
		lo, hi := sel_range(edit_state)
		ec_replace(edit, lo, hi, string(edit_state.compose[:]), .Other)
		clear(&edit_state.committed)
		append(&edit_state.committed, ..edit_state.compose[:])
		edit_state.commit_time = edit.ui.time
	}

	clear(&edit_state.compose)
	edit.ui.ime.reset = true
	edit.ui.dirty = true
}

@(private)
FIELD_TEXT_TAG :: 0xf1e7
SEARCH_ICON_TAG :: 0x5ea7

@(private)
Field_Draw :: struct {
	text_layout: ^Text_Layout,
	// The width the text was wrapped and scrolled for: the field's as of the frame before.
	built_w:     f32,
	// Set for a visual selection of more than one logical range.
	ranges:      [][2]int,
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
	caret_wake:  f64,
	empty:       bool,
	multiline:   bool,
	upstream:    bool,
	after:       bool,
	bar_active:  bool,
	drop:        int,
	align:       Align,
	style:       ^Field_Style,
	scrollbar:   Scrollbar_Style,
}

@(private)
area_bar :: proc(rect: Rect, inner_h, content_h, scroll_y: f32) -> (Rect, Rect, bool) {
	if content_h <= inner_h + 0.5 do return {}, {}, false

	track := Rect{rect.x + rect.w - 10, rect.y + 3, 8, rect.h - 6}
	thumb_h := min(track.h, max(20, track.h * inner_h / content_h))
	progress := clamp(scroll_y / (content_h - inner_h), 0, 1)
	thumb := Rect{track.x, track.y + (track.h - thumb_h) * progress, track.w, thumb_h}
	return track, thumb, true
}

@(private)
field_origin :: proc(node: ^Node, field_draw: ^Field_Draw) -> (x, y, align_w: f32) {
	padding := field_draw.padding
	text_layout := field_draw.text_layout
	inner_x := node.x + padding.left
	inner_y := node.y + padding.top
	inner_w := node.w - padding.left - padding.right
	inner_h := node.h - padding.top - padding.bottom
	x = inner_x - field_draw.scroll.x
	y = inner_y - field_draw.scroll.y
	align_w = field_align(text_layout, max(1, inner_w), field_draw.align, field_draw.multiline)
	if !field_draw.multiline {
		y = inner_y + (inner_h - text_layout.line_h) / 2
	}

	return x, y, align_w
}

@(private)
A11Y_LINES_MAX :: 1 << 18

// One box per visual line of a field's value, with its grapheme boxes, for AT text queries.
@(private)
field_a11y_lines :: proc(ui: ^UI, node: ^Node, value: string) -> []A11y_Line {
	// Huge values fall back to per-line runs, so a pasted dump does not stall every frame.
	ex := node_extra(ui, node)
	if ex == nil || ex.draw != field_draw || ex.draw_data == nil || len(value) > A11Y_LINES_MAX {
		return nil
	}

	field_draw := (^Field_Draw)(ex.draw_data)
	text_layout := field_draw.text_layout
	if text_layout == nil || text_layout.text != value || line_count(text_layout) == 0 {
		return nil
	}

	origin_x, origin_y, _ := field_origin(node, field_draw)
	lines := make([]A11y_Line, line_count(text_layout), ui.temp)
	// Lines of one paragraph share its shape, whose clusters the walk passes in order.
	walked_para := -1
	cluster_idx := 0
	for line_idx in 0 ..< len(lines) {
		line := line_at(text_layout, line_idx)
		if line.para_start != walked_para {
			walked_para = line.para_start
			cluster_idx = 0
		}
		// A line that isn't wrapped ends before its newline, which goes with it.
		end := line.end
		if !line.soft && end < len(value) do end += 1

		left := origin_x + line.x
		chars := make([dynamic]A11y_Char, 0, end - line.start, ui.temp)
		for at := line.start; at < end; {
			next := next_grapheme(value, at)
			char := A11y_Char {
				len = u8(min(next - at, 255)),
			}
			if at < line.end && is_bidi(line) {
				// A caret where the direction turns stands at one run's edge: take where the grapheme is drawn.
				spans := range_spans(text_layout, line_idx, at, min(next, line.end), ui.temp)
				// Split across runs, a grapheme is where its first character is drawn.
				if len(spans) > 1 {
					_, first_size := utf8.decode_rune_in_string(value[at:])
					spans = range_spans(text_layout, line_idx, at, at + first_size, ui.temp)
				}
				if len(spans) > 0 {
					char.x = spans[0][0] - line.x
					char.w = spans[len(spans) - 1][1] - spans[0][0]
				}
			} else if at < line.end {
				a := offset_x_forward(line, at, &cluster_idx)
				b := offset_x_forward(line, min(next, line.end), &cluster_idx)
				char.x = min(a, b) - line.x
				char.w = abs(b - a)
			} else {
				char.x = line.width
			}

			append(&chars, char)
			at = next
		}

		lines[line_idx] = {
			start = i32(line.start),
			end   = i32(end),
			rect  = {left, origin_y + line.y, line.width, text_layout.line_h},
			chars = chars[:],
		}
	}

	when DUI_ASSERTS {
		invariant(lines[0].start == 0, "dui: field a11y lines don't start at the start of the value")
		for line, line_idx in lines {
			invariant(line.start <= line.end, "dui: field a11y line ends before it starts")
			if line_idx > 0 {
				invariant(line.start == lines[line_idx - 1].end, "dui: field a11y lines don't tile the value")
			}
		}
	}

	return lines
}

@(private)
field_draw :: proc(ui: ^UI, node: ^Node) {
	field_draw := (^Field_Draw)(ui.node_extras[node.extra_idx].draw_data)
	style := field_draw.style
	node_text_style := node_style(ui, node)
	padding := field_draw.padding
	bleed := field_draw.bleed
	text_layout := field_draw.text_layout

	inner := Rect {
		node.x + padding.left,
		node.y + padding.top,
		node.w - padding.left - padding.right,
		node.h - padding.top - padding.bottom,
	}
	if abs(inner.w - field_draw.built_w) > 0.5 {
		ui.dirty = true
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
	saved_clip := ui.paint_clip
	clip := rect_intersect(saved_clip, bounds)
	set_clip(ui, clip, true, clip_radii_inside(saved_clip, ui.paint_clip_radii, clip))

	origin_x, origin_y, align_w := field_origin(node, field_draw)
	// By the field's own box rather than the clip, as a memo may paint this again somewhere else.
	rows := ALL_ROWS
	if field_draw.multiline {
		rows = rows_between(text_layout, origin_y, bounds.y, bounds.y + bounds.h)
	}

	if field_draw.focused || field_draw.anchor != field_draw.head {
		selection_color := style.selection_unfocused
		if field_draw.focused do selection_color = style.selection
		if len(field_draw.ranges) > 1 && field_draw.anchor != field_draw.head {
			for range in field_draw.ranges {
				draw_selection(
					ui,
					text_layout,
					origin_x,
					origin_y,
					range[0],
					range[1],
					selection_color,
					style.selection_radius,
					style.selection_pad,
					rows,
				)
			}
		} else {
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
				rows,
			)
		}
	}

	if field_draw.empty && len(field_draw.placeholder) > 0 {
		placeholder_w: f32 = 0
		if field_draw.multiline do placeholder_w = inner.w
		placeholder_layout := layout_text(
			ui,
			field_draw.placeholder,
			node_text_style,
			placeholder_w,
			ui.temp,
		)
		placeholder_align_w := max(inner.w, placeholder_layout.width)
		if field_draw.multiline do placeholder_align_w = inner.w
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
		draw_layout(
			ui,
			text_layout,
			origin_x,
			origin_y,
			align_w,
			field_draw.align,
			node_text_style.color,
			rows,
		)
	}

	if field_draw.compose_hi > field_draw.compose_lo {
		first := max(rows[0], line_of(text_layout, field_draw.compose_lo))
		last := min(rows[1], line_of(text_layout, field_draw.compose_hi) + 1)
		for line_idx in first ..< last {
			line := line_at(text_layout, line_idx)
			underline_y := origin_y + line.y + text_layout.line_h - 3
			for span in range_spans(text_layout, line_idx, field_draw.compose_lo, field_draw.compose_hi, ui.temp) {
				draw_rect(
					ui,
					{origin_x + span[0], underline_y, span[1] - span[0], 1.5},
					node_text_style.color,
				)
			}
		}
	}

	if field_draw.drop > 0 {
		drop := caret_pos(text_layout, field_draw.drop - 1)
		drop_x := max(
			min(origin_x + drop.x - style.caret_width / 2, clip.x + clip.w - style.caret_width),
			clip.x,
		)
		draw_rect(
			ui,
			{drop_x, origin_y + drop.y + 2, style.caret_width, text_layout.line_h - 4},
			style.caret,
		)
	}

	wake_unawaited(ui, field_draw.caret_wake)
	if field_draw.caret {
		caret := caret_pos(text_layout, field_draw.head, field_draw.upstream, field_draw.after)
		caret_x := origin_x + caret.x - style.caret_width / 2
		caret_x = max(min(caret_x, clip.x + clip.w - style.caret_width), clip.x)
		caret_rect := Rect {
			caret_x,
			origin_y + caret.y + 2,
			style.caret_width,
			text_layout.line_h - 4,
		}
		draw_rect(ui, caret_rect, style.caret)
	}

	if field_draw.multiline {
		node_rect := Rect{node.x, node.y, node.w, node.h}
		_, thumb, has_bar := area_bar(node_rect, inner.h, text_layout.height, field_draw.scroll.y)
		if has_bar {
			bar := &field_draw.scrollbar
			bar_w := bar.field_width
			color := bar.thumb
			if field_draw.bar_active {
				bar_w = bar.field_active_width
				color = bar.thumb_hover
			}

			radius: f32 = 0
			if bar.rounded do radius = bar_w / 2
			draw_rect(ui, {thumb.x + thumb.w - bar_w - 1, thumb.y, bar_w, thumb.h}, color, radius)
		}
	}

	restore_clip(ui, saved_clip)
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
	marked:    string,
	lo:        int,
	hi:        int,
	multiline: bool,
	placed:    bool,
}

field :: proc(
	ui: ^UI,
	builder: ^strings.Builder,
	options: Field = {},
	loc := #caller_location,
) -> Result {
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

text_area :: proc(
	ui: ^UI,
	builder: ^strings.Builder,
	options: Field = {},
	loc := #caller_location,
) -> Result {
	return field_impl(ui, builder, options, true, loc)
}

field_begin :: proc(
	ui: ^UI,
	builder: ^strings.Builder,
	options: Field = {},
	loc := #caller_location,
) -> Result {
	return field_begin_as(ui, builder, options, .None, loc)
}

// A search field: a magnifier at the leading edge, a clear button while it has text, and
// Escape empties it. Enter keeps the text and sets submitted.
search_field :: proc(
	ui: ^UI,
	builder: ^strings.Builder,
	options: Field = {},
	loc := #caller_location,
) -> Result {
	options := options
	if options.label == "" do options.label = "Search"
	if options.placeholder == "" do options.placeholder = "Search"
	options.clear_on_escape = true

	result := field_begin_as(ui, builder, options, .Search_Field, loc)

	size := ui.styles.icon_size
	glass_idx := add_node(
		ui,
		sub_id(result.id, SEARCH_ICON_TAG),
		.Box,
		Box{width = fixed(size), height = fixed(size), role = .Image, label = "Search"},
	)

	glass_draw := new(Icon_Draw, ui.temp)
	glass_draw^ = {.Search, {}}
	node_set_draw(ui, glass_idx, icon_node_draw, glass_draw)

	field_text(ui)
	if strings.builder_len(builder^) > 0 && !options.disabled && !options.read_only {
		clear_button := Button {
			focusable = false,
			key       = u64(result.id),
		}
		if icon_button(ui, .Close, "Clear search", clear_button).clicked {
			strings.builder_reset(builder)
			focus(ui, result.id)
			result.changed = true
		}
	}

	field_end(ui)
	return result
}

@(private)
field_begin_as :: proc(
	ui: ^UI,
	builder: ^strings.Builder,
	options: Field,
	role: Role,
	loc: runtime.Source_Code_Location,
) -> Result {
	result, open := field_core(ui, builder, options, false, true, loc)
	if role != .None do open.box.role = role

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
	node_extra_mut(ui, &ui.nodes[node_idx]).draw_data = open
	return result
}

field_text :: proc(ui: ^UI) {
	frame := field_frame(ui)
	assert(frame != nil, "dui: field_text outside field_begin")
	open := (^Field_Open)(ui.node_extras[frame.extra_idx].draw_data)
	if open.placed do return

	open.placed = true

	text_box := Box {
		width  = grow(),
		height = fixed(open.text_h),
		text   = open.style,
	}
	node_idx := add_node(ui, sub_id(open.id, FIELD_TEXT_TAG), .Box, text_box, {.Hidden_A11y})
	node_set_draw(ui, node_idx, field_draw, open.draw)
}

field_end :: proc(ui: ^UI) {
	frame := field_frame(ui)
	assert(frame != nil, "dui: field_end outside field_begin")
	open := (^Field_Open)(ui.node_extras[frame.extra_idx].draw_data)
	if !open.placed do field_text(ui)
	ui.node_extras[frame.extra_idx].draw_data = nil
	leave(ui)

	if field_menu(ui, open) {
		open.edit.state.menu_edit = true
	}
}

@(private)
field_frame :: proc(ui: ^UI) -> ^Node {
	for stack_idx := len(ui.stack) - 1; stack_idx >= 0; stack_idx -= 1 {
		node := &ui.nodes[ui.stack[stack_idx]]
		ex := node_extra(ui, node)
		if ex != nil && ex.draw_data != nil && ex.draw == nil && .Text_Input in node.flags {
			return node
		}
	}

	return nil
}

@(private)
field_impl :: proc(
	ui: ^UI,
	builder: ^strings.Builder,
	options: Field,
	multiline: bool,
	loc: runtime.Source_Code_Location,
) -> Result {
	result, open := field_core(ui, builder, options, multiline, false, loc)
	node_idx := add_node(ui, open.id, .Box, open.box, {.Text_Input})
	field_node(ui, node_idx, open)
	node_set_draw(ui, node_idx, field_draw, open.draw)

	ui.last_id = open.id
	ui.last_node = node_idx
	if field_menu(ui, open) do result.changed = true

	return result
}

@(private)
field_node :: proc(ui: ^UI, node_idx: i32, open: ^Field_Open) {
	node := &ui.nodes[node_idx]
	options := &open.options
	if open.ring.color.a > 0 {
		ex := node_extra_mut(ui, node)
		ex.shadow = open.ring
		node.bits += {.Has_Shadow}
	}
	a11y := node_a11y_mut(ui, node)
	if options.invalid do a11y.states += {.Invalid}
	if !open.edit.password {
		a11y.value = open.value
		a11y.marked = open.marked
	}

	a11y.placeholder = tclone(ui, options.placeholder)
	a11y.sel_start = i32(open.lo)
	a11y.sel_end = i32(open.hi)
	if open.multiline do a11y.states += {.Multiline}
	if options.read_only do a11y.states += {.Read_Only}
	if options.required do a11y.states += {.Required}
	a11y.description = tclone(ui, options.description)
	a11y.search = options.search
	if caption := options.labelled_by; caption != 0 {
		a11y.labelled_by = caption
		for caption_idx := node_idx - 1; caption_idx >= 0; caption_idx -= 1 {
			if ui.nodes[caption_idx].id == caption {
				ui.nodes[caption_idx].flags += {.Hit}
				break
			}
		}

		if ui.pointer.pressed[.Left] && hot_node(ui) == caption && !options.disabled {
			set_focus(ui, open.id, false)
		}
	}
}

@(private)
field_can :: proc(edit: ^Edit_Ctx) -> Text_Menu {
	edit_state := edit.state
	selection_lo, selection_hi := sel_range(edit_state)
	has_selection := selection_lo != selection_hi
	editable := !edit.read_only
	all_selected := selection_lo == 0 && selection_hi == len(ec_text(edit))
	return {
		editable = true,
		undo = editable && len(edit_state.undo) > 0,
		redo = editable && len(edit_state.redo) > 0,
		cut = !edit.password && has_selection && editable,
		copy = !edit.password && has_selection,
		paste = editable,
		delete = has_selection && editable,
		all = len(ec_text(edit)) > 0 && !all_selected,
	}
}

@(private)
field_menu :: proc(ui: ^UI, open: ^Field_Open) -> bool {
	edit := &open.edit
	edit_state := edit.state
	// The field's ring, drawn before this, goes by it.
	was_open := edit_state.menu_open
	defer if edit_state.menu_open != was_open do ui.dirty = true

	edit_state.menu_open = false
	if open.options.no_context_menu || open.options.disabled {
		return false
	}

	can := field_can(edit)
	can.substitutions = !edit.password
	can.smart = edit.smart

	action, menu_open := text_menu(ui, can)
	edit_state.menu_open = menu_open
	if action == .None do return false

	edit.changed = false
	host := ui.host
	#partial switch action {
	case .Substitutions_Panel:
		if host.substitutions_panel != nil do host.substitutions_panel(host.user)
	case .Smart:
		edit_state.smart = 1
		if edit.smart do edit_state.smart = -1
	case:
		ec_act(edit, action)
	}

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
	ui: ^UI,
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
	if field_style == nil do field_style = &styles.field

	id := options.id
	if id == 0 do id = make_id(ui, loc, options.key)

	edit_state, fresh := get_state(ui, sub_id(id, EDIT_STATE_TAG), Edit_State, edit_destroy)
	buffer := &builder.buf

	// When the app changes the text and the caret was at the end, the caret and view stay pinned there.
	pinned :=
		!fresh &&
		len(buffer) != edit_state.text_len &&
		edit_state.head == edit_state.text_len &&
		edit_state.anchor == edit_state.head
	pinned &&= !multiline || edit_state.view_at_end
	if pinned {
		edit_state.anchor = len(buffer)
		edit_state.head = len(buffer)
	}

	edit_state.anchor = rune_floor(string(buffer[:]), edit_state.anchor)
	edit_state.head = rune_floor(string(buffer[:]), edit_state.head)
	edit_state.drag_a = rune_floor(string(buffer[:]), edit_state.drag_a)
	edit_state.drag_b = rune_floor(string(buffer[:]), edit_state.drag_b)
	if fresh {
		edit_state.anchor = len(buffer)
		edit_state.head = len(buffer)
	}

	result := interact(ui, id)
	if result.right_clicked && !options.disabled {
		set_focus(ui, id, false)
		result.focused = true
	}

	style := current_text_style(ui)
	style = merge_style(style, field_style.text)
	if options.mono do style.mono = true
	if options.dir != .Auto do style.dir = options.dir

	align := options.align
	if align == .Start do align = field_style.align

	padding := field_style.padding
	if options.borderless do padding = {}

	previous, has_previous := prev_get(ui, id)
	area: Rect
	if adorned {
		text_previous, has_text := prev_get(ui, sub_id(id, FIELD_TEXT_TAG))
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
	if has_previous do inner_w = area.w

	password := options.password && !multiline
	smart := options.substitutions == .On
	if options.substitutions == .Default {
		smart = multiline && !options.mono && ui.host.platform == .Mac
	}
	if edit_state.smart != 0 do smart = edit_state.smart > 0
	smart &&= !password

	max_len := options.max_len
	if max_len == 0 && !multiline do max_len = FIELD_MAX_LEN

	edit := Edit_Ctx {
		ui         = ui,
		state      = edit_state,
		buffer     = buffer,
		style      = style,
		wrap_w     = max(1, inner_w),
		multiline  = multiline,
		max_len    = max_len,
		read_only  = options.read_only || options.disabled,
		password   = password,
		align      = align,
		view_h     = area.h,
		paste_hook = options.paste_hook,
		hook_data  = options.hook_data,
		smart      = smart,
		keeps      = multiline && edit_state.layout.taken != ui.frame,
	}
	if multiline do edit_state.layout.taken = ui.frame

	submitted := false
	committed := false
	cancelled := false
	leave_field := false
	focused := result.focused && !options.disabled

	gained_focus := focused && !edit_state.was_focused
	if gained_focus {
		field_snapshot(edit_state, string(buffer[:]))
	}

	kept := edit_state.keep_sel || edit_state.anchor != edit_state.head
	if gained_focus && !result.pressed && !result.right_clicked && !kept {
		edit_state.anchor = 0
		edit_state.head = len(buffer)
		if multiline && !options.select_on_focus {
			edit_state.anchor = len(buffer)
		}

		edit_state.blink = ui.time
	}

	if focused && !ui.window_focused {
		ec_end_compose(&edit, true)
	}
	if !focused && edit_state.was_focused && !edit_state.menu_open {
		ec_end_compose(&edit, true)
		committed = string(buffer[:]) != string(edit_state.original[:])
	}
	// A drag ends with the focus: the release that would end it goes unseen.
	if !focused && edit_state.drag_mode != 0 {
		if edit_state.drag_mode == 6 do drag_out_end(ui, .None)
		edit_state.drag_mode = 0
		edit_state.drop_at = -1
	}

	edit_state.keep_sel = false
	edit_state.read_only = edit.read_only
	edit_state.was_focused = focused || edit_state.menu_open

	if options.autofocus && fresh && ui.autofocus_req == 0 {
		ui.autofocus_req = id
	}

	if ui.a11y_value_id == id && !edit.read_only {
		ec_replace(&edit, 0, len(buffer), ui.a11y_value, .Other)
		ui.a11y_value_id = 0
	}
	if ui.a11y_select_id == id {
		edit_state.anchor = clamp(ui.a11y_select[0], 0, len(buffer))
		edit_state.head = clamp(ui.a11y_select[1], 0, len(buffer))
		edit_state.has_goal = false
		ui.a11y_select_id = 0
	}
	if ui.a11y_insert_id == id && !edit.read_only {
		lo, hi := sel_range(edit_state)
		ec_replace(&edit, lo, hi, ui.a11y_insert, .Other)
		ui.a11y_insert_id = 0
	}

	line_h := line_height_of(style)
	origin := Vec2{}
	if has_previous {
		origin = {area.x - edit_state.scroll.x, area.y - edit_state.scroll.y}
		if !multiline {
			origin.y = area.y + (area.h - line_h) / 2
		}
	}

	if has_previous &&
	   ui.drag_over &&
	   rect_contains(previous.rect, local_point(ui, id, ui.drag_over_pos)) {
		takes := !edit.read_only && !options.disabled
		if !takes do ui.drag_over_cursor = .Not_Allowed
		drop_offer(ui, id, takes)
	}

	dropping := ui.drag_over && ui.shell.drop.hover == id
	if has_previous && !options.disabled {
		for &event in ui.events {
			if event.kind != .Drop_Text ||
			   event.handled ||
			   !rect_contains(previous.rect, local_point(ui, id, event.pos)) {
				continue
			}

			event.handled = true
			if edit.read_only do continue

			at, _ := ec_hit(&edit, local_point(ui, id, event.pos) - origin)
			ec_end_compose(&edit, true)
			ec_replace(&edit, at, at, event.text, .Other)
			if focused {
				edit_state.anchor = at
			} else {
				set_focus(ui, id, false)
				edit_state.keep_sel = true
			}
		}
	}

	command, queued := ui.edit_queued.?
	if queued && ui.edit_target == id && has_previous && !options.disabled {
		ui.edit_queued = nil
		ec_end_compose(&edit, true)
		ec_act(&edit, EDIT_ACTIONS[command])
		set_focus(ui, id, false)
		edit_state.keep_sel = true
		ui.dirty = true
	}

	middle_paste :=
		ui.host.platform == .Linux && ui.host.primary_get != nil && ui.pointer.pressed[.Middle]
	if has_previous &&
	   middle_paste &&
	   !options.disabled &&
	   !edit.read_only &&
	   rect_contains(previous.rect, pointer_local(ui, id)) {
		primary := ui.host.primary_get(ui.host.user, ui.temp)
		if len(primary) > 0 {
			at, _ := ec_hit(&edit, pointer_local(ui, id) - origin)
			ec_end_compose(&edit, true)
			ec_replace(&edit, at, at, primary, .Other)
			if !focused {
				set_focus(ui, id, false)
				edit_state.keep_sel = true
			}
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

		on_bar := has_bar && pointer_local(ui, id).x >= bar_track.x

		if result.right_clicked {
			ec_end_compose(&edit, true)
			selection_lo, selection_hi := sel_range(edit_state)
			offset, upstream := ec_hit(&edit, pointer_local(ui, id) - origin)
			outside := offset < selection_lo || offset > selection_hi
			if selection_lo != selection_hi && outside {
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
			if pointer_local(ui, id).y >= bar_thumb.y &&
			   pointer_local(ui, id).y <= bar_thumb.y + bar_thumb.h {
				edit_state.bar_grab = pointer_local(ui, id).y - bar_thumb.y
			}
		} else if result.pressed &&
		   ui.pointer.pressed[.Left] &&
		   gained_focus &&
		   options.select_on_focus {
			edit_state.anchor = 0
			edit_state.head = len(buffer)
			edit_state.upstream = false
			edit_state.after = false
			edit_state.granularity = 1
			edit_state.drag_mode = 0
			edit_state.has_goal = false
			edit_state.blink = ui.time
		} else if result.pressed && ui.pointer.pressed[.Left] {
			ec_end_compose(&edit, true)
			offset, upstream := ec_hit(&edit, pointer_local(ui, id) - origin)
			clicks := ui.pointer.clicks
			shift := .Shift in ui.mods
			edit_state.upstream = false
			edit_state.after = false

			edit_state.last_kind = .None
			can_drag := !options.no_drag && !edit.read_only && !password
			if clicks == 1 &&
			   !shift &&
			   can_drag &&
			   ec_on_selection(&edit, pointer_local(ui, id) - origin) {
				edit_state.drag_mode = 5
				edit_state.drag_a = offset
			} else if clicks == 2 && shift {
				unit_start, unit_end := ec_unit(&edit, offset, 2)
				edit_state.head = unit_end
				if offset < edit_state.anchor do edit_state.head = unit_start
				edit_state.drag_mode = 2
				edit_state.granularity = 2
				edit_state.drag_a = edit_state.anchor
				edit_state.drag_b = edit_state.anchor
			} else if clicks >= 3 || clicks == 2 {
				granularity := 2
				if clicks >= 3 do granularity = 3
				edit_state.anchor, edit_state.head = ec_unit(&edit, offset, granularity)
				edit_state.drag_mode = granularity
				edit_state.granularity = granularity
				edit_state.drag_a = edit_state.anchor
				edit_state.drag_b = edit_state.head
			} else if shift && edit_state.granularity > 1 {
				invariant(edit_state.drag_a <= len(ec_text(&edit)), "dui: field drag start is outside the text")
				invariant(edit_state.drag_b <= len(ec_text(&edit)), "dui: field drag end is outside the text")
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
				if ui.pointer.first_mouse do edit_state.drag_mode = 0
			}

			edit_state.has_goal = false
			edit_state.blink = ui.time
			ui.selection_note = {id, .Unknown, .Unknown, .Discontiguous}
		} else if ui.active == id && ui.pointer.down[.Left] && edit_state.drag_mode == 4 {
			if pointer_moved(ui) && has_bar {
				inner_h := previous.rect.h - padding.top - padding.bottom
				max_scroll := ec_layout(&edit).height - inner_h
				span := max(1, bar_track.h - bar_thumb.h)
				progress := (pointer_local(ui, id).y - bar_track.y - edit_state.bar_grab) / span
				edit_state.scroll.y = clamp(progress * max_scroll, 0, max_scroll)
				ui.dirty = true
			}
		} else if ui.active == id && ui.pointer.down[.Left] && edit_state.drag_mode >= 5 {
			if edit_state.drag_mode == 5 &&
			   linalg.length(pointer_local(ui, id) - ui.pointer.press_pos) > TEXT_DRAG_SLOP {
				edit_state.drag_mode = 6
				drag_out_start(ui)
			}

			mode_before := edit_state.drag_mode
			drop_before := edit_state.drop_at
			edit_state.drop_at = -1
			// Mode 7: the drag was cancelled with Escape or handed to the OS; it ends at release.
			if edit_state.drag_mode == 6 {
				for &event in ui.events {
					if event.handled || event.kind != .Key || event.key != .Escape {
						continue
					}

					event.handled = true
					edit_state.drag_mode = 7
					drag_out_end(ui, .None)
				}
			}

			pos := pointer_local(ui, id)
			// Without a platform to take it, a drag out of the window stays the field's until let go.
			if edit_state.drag_mode == 6 &&
			   ui.host.os_drag &&
			   (pos.x < 0 || pos.y < 0 || pos.x >= ui.size.x || pos.y >= ui.size.y) {
				lo, hi := sel_range(edit_state)
				drag_out_leave(ui, ec_text(&edit)[lo:hi], previous.rect)
				edit_state.drag_mode = 7
			}

			if edit_state.drag_mode == 6 && rect_contains(previous.rect, pointer_local(ui, id)) {
				drop, _ := ec_hit(&edit, pointer_local(ui, id) - origin)
				lo, hi := sel_range(edit_state)
				if drop < lo || drop > hi {
					edit_state.drop_at = drop
				}
			}

			if mode_before != edit_state.drag_mode || drop_before != edit_state.drop_at {
				ui.dirty = true
			}
		} else if ui.active == id && ui.pointer.down[.Left] && edit_state.drag_mode != 0 {
			drag_at := pointer_local(ui, id)
			field_rect := previous.rect

			auto_scroll: Vec2
			if !multiline {
				left_edge := area.x
				right_edge := area.x + area.w
				if drag_at.x < left_edge {
					auto_scroll.x = drag_at.x - left_edge
				}
				if drag_at.x > right_edge {
					auto_scroll.x = drag_at.x - right_edge
				}
			} else {
				if drag_at.y < field_rect.y {
					auto_scroll.y = drag_at.y - field_rect.y
				}
				if drag_at.y > field_rect.y + field_rect.h {
					auto_scroll.y = drag_at.y - (field_rect.y + field_rect.h)
				}
			}

			// At its own pace, not once a build: each would scroll on and select more.
			steps := auto_scroll != {} && ui.time >= edit_state.auto_time + AUTOSCROLL_STEP
			if steps {
				dt := f32(clamp(ui.time - edit_state.auto_time, 0, 0.05))
				edit_state.auto_time = ui.time
				edit_state.scroll += auto_scroll * dt * AUTOSCROLL_RATE
				edit_state.scroll.x = max(0, edit_state.scroll.x)
				edit_state.scroll.y = max(0, edit_state.scroll.y)

				origin = {area.x - edit_state.scroll.x, area.y - edit_state.scroll.y}
				if !multiline {
					origin.y = area.y + (area.h - line_h) / 2
				}
			}

			if auto_scroll != {} do wake(ui, edit_state.auto_time + AUTOSCROLL_STEP)

			if pointer_moved(ui) || steps {
				before := [2]int{edit_state.anchor, edit_state.head}
				local := drag_at - origin
				if !multiline {
					// Past the edge the head stays at the visible edge; auto-scroll moves the view.
					local.x = clamp(drag_at.x, area.x, area.x + area.w) - origin.x
				}

				offset, upstream := ec_hit(&edit, local)
				text := ec_text(&edit)
				above := local.y < 0
				below := local.y >= ec_layout(&edit).height
				if !multiline {
					above = drag_at.y < field_rect.y
					below = drag_at.y > field_rect.y + field_rect.h
				}
				if above {
					offset = 0
					upstream = false
				} else if below {
					offset = len(text)
					upstream = false
				}

				switch edit_state.drag_mode {
				case 1:
					edit_state.head = offset
					edit_state.upstream = upstream
					edit_state.after = false
				case 2, 3:
					invariant(edit_state.drag_a <= len(text), "dui: field drag start is outside the text")
					invariant(edit_state.drag_b <= len(text), "dui: field drag end is outside the text")
					unit_start, unit_end := ec_unit(&edit, offset, edit_state.drag_mode)
					if offset < edit_state.drag_a {
						edit_state.anchor = edit_state.drag_b
						edit_state.head = unit_start
					} else {
						edit_state.anchor = edit_state.drag_a
						edit_state.head = unit_end
					}
				}

				if before != {edit_state.anchor, edit_state.head} {
					ui.dirty = true
				}
			}
		}

		if !ui.pointer.down[.Left] {
			switch edit_state.drag_mode {
			case 5:
				ec_move(&edit, edit_state.drag_a, false)
			case 6:
				operation := Drag_Operation.None
				if edit_state.drop_at >= 0 {
					copy_mod: Mod = .Ctrl
					if ui.host.platform == .Mac do copy_mod = .Alt
					copying := copy_mod in ui.mods

					lo, hi := sel_range(edit_state)
					ec_drop_text(&edit, lo, hi, edit_state.drop_at, copying)

					operation = .Move
					if copying do operation = .Copy
				}

				drag_out_end(ui, operation)
			}

			edit_state.drag_mode = 0
			edit_state.drop_at = -1
		}

		composing_at_start := len(edit_state.compose) > 0
		for &event in ui.events {
			if event.handled || leave_field {
				continue
			}

			switch event.kind {
			case .Compose:
				event.handled = true
				if password do continue

				clear(&edit_state.committed)
				clear(&edit_state.compose)
				append(&edit_state.compose, event.text)
				edit_state.compose_at = clamp(event.cursor, 0, len(event.text))
				edit.composed = true
				event.handled = true
				edit_state.blink = ui.time
				ui.dirty = true
			case .Text:
				recommit :=
					string(edit_state.committed[:]) == event.text &&
					ui.time - edit_state.commit_time < 0.25
				clear(&edit_state.committed)
				if recommit && len(edit_state.compose) == 0 {
					event.handled = true
					continue
				}

				clear(&edit_state.compose)
				if edit_state.drag_mode == 6 {
					drag_out_end(ui, .None)
					edit_state.drop_at = -1
				}
				edit_state.drag_mode = 0
				lo, hi := sel_range(edit_state)

				kind: Edit_Kind = .Insert
				if next_grapheme(event.text, 0) != len(event.text) {
					kind = .Other
				}

				text := event.text
				if smart {
					text, lo = smart_substitute(ec_text(&edit), lo, text)
				}

				ec_replace(&edit, lo, hi, text, kind)
				ui.pointer.typing = true
				event.handled = true
				edit_state.blink = ui.time
			case .Key:
				if len(edit_state.compose) > 0 {
					shortcut_mods := event.mods & {.Cmd, .Ctrl}
					shortcut := false
					switch {
					case event.key ==
					     .Escape,
					     event.key == .Z &&
					     shortcut_mods == {primary_mod(ui)}:
						ec_end_compose(&edit, false)
					case event.key == .Enter && shortcut_mods == {}:
						ec_end_compose(&edit, true)
					case primary_mod(ui) in shortcut_mods &&
					     dead_key_marked(string(edit_state.compose[:])):
						// A pending dead key gives way to the shortcut; an input method keeps its composition.
						ec_end_compose(&edit, true)
						shortcut = true
					}

					if !shortcut {
						event.handled = true
						continue
					}
				}

				if options.key_hook != nil {
					hooked := options.key_hook(options.hook_data, event.key, event.mods)
					edit.synced = false
					if hooked {
						event.handled = true
						continue
					}
				}

				if composing_at_start {
					#partial switch event.key {
					case .Enter, .Backspace, .Left, .Right, .Up, .Down, .Escape, .Delete:
						event.handled = true
						continue
					}
				}

				if event.key == .Enter && !multiline && event.mods == {} {
					ui.submit_from = id
					submitted = true
					committed = true
					field_snapshot(edit_state, ec_text(&edit))
					leave_field = options.blur_on_enter
					event.handled = true
					continue
				}

				if event.key == .Escape &&
				   options.clear_on_escape &&
				   event.mods == {} &&
				   len(buffer) > 0 &&
				   !edit.read_only {
					ec_replace(&edit, 0, len(buffer), "", .Other)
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

				before := [2]int{edit_state.anchor, edit_state.head}
				edited := edit.changed
				edit.changed = false
				if ec_key(&edit, &event) {
					if !edit.changed && before != {edit_state.anchor, edit_state.head} {
						ui.selection_note = selection_note(&edit, &event, id)
					}

					edit.changed ||= edited
					event.handled = true
					edit_state.blink = ui.time
					ui.dirty = true
				}
			case .A11y, .Drop_Text:
			}
		}
	}
	if focused && ui.commit_compose {
		ec_end_compose(&edit, true)
	}

	if leave_field {
		if ui.focus == id do blur(ui)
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
	invariant(edit_state.anchor >= 0 && edit_state.anchor <= len(text), "dui: field caret anchor is outside the text")
	invariant(edit_state.head >= 0 && edit_state.head <= len(text), "dui: field caret head is outside the text")
	lo, hi := sel_range(edit_state)
	display := ec_display(&edit, text)
	compose_lo := 0
	compose_hi := 0
	caret := ec_mask(&edit, edit_state.head)
	anchor := ec_mask(&edit, edit_state.anchor)

	composing := len(edit_state.compose) > 0 && focused
	if composing {
		compose := string(edit_state.compose[:])
		before := ec_display(&edit, text[:lo])
		middle := ec_display(&edit, compose)
		after := ec_display(&edit, text[hi:])
		display = concat3(ui, before, middle, after)

		compose_lo = len(before)
		compose_hi = compose_lo + len(middle)
		invariant(edit_state.compose_at >= 0 && edit_state.compose_at <= len(compose), "dui: compose caret is outside the marked text")
		caret = compose_lo + len(ec_display(&edit, compose[:edit_state.compose_at]))
		anchor = caret
	}

	invariant(compose_lo <= compose_hi && compose_hi <= len(display), "dui: marked range is outside the drawn text")
	invariant(caret >= 0 && caret <= len(display), "dui: drawn caret is outside the drawn text")
	invariant(anchor >= 0 && anchor <= len(display), "dui: drawn anchor is outside the drawn text")

	upstream := edit_state.upstream && compose_hi == compose_lo
	after := edit_state.after && compose_hi == compose_lo && !password

	layout_w: f32 = 0
	if multiline do layout_w = max(1, inner_w)
	text_layout: ^Text_Layout
	if composing {
		edit.synced = false
		if ec_keeps(&edit) && len(display) <= FIELD_LAYOUT_TEXT_MAX {
			ec_sync(&edit, display)
			text_layout = field_layout_view(&edit_state.layout)
		} else {
			text_layout = layout_text(ui, display, style, layout_w, ui.temp)
		}
	} else if ec_keeps(&edit) {
		text_layout = ec_layout(&edit)
	} else {
		text_layout = layout_text(ui, display, style, layout_w, ui.temp)
	}
	field_align(text_layout, max(1, inner_w), align, multiline)
	line_h = text_layout.line_h

	rows := 4
	if options.rows > 0 do rows = options.rows
	visible_rows := f32(rows)
	if options.max_rows > rows {
		visible_rows = clamp(f32(line_count(text_layout)), f32(rows), f32(options.max_rows))
	}

	inner_h := visible_rows * line_h

	if has_previous {
		caret_point := caret_pos(text_layout, caret, upstream, after)
		if !multiline && !shown_focus {
			edit_state.scroll.x = 0
			if style.dir == .RTL {
				edit_state.scroll.x = max(0, text_layout.width - inner_w)
			}

			edit_state.scroll.y = 0
		} else if !multiline {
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
				edit.changed ||
				edit.composed ||
				(!dragging_bar && (result.pressed || ui.pointer.down[.Left])) ||
				key_moved(ui)
			if pinned && edit.scroll_req == .None {
				edit.scroll_req = .End
			}

			switch edit.scroll_req {
			case .None:
			case .Start:
				edit_state.scroll.y = 0
			case .End:
				edit_state.scroll.y = text_layout.height
			case .Page_Up:
				edit_state.scroll.y -= max(line_h, inner_h - line_h)
			case .Page_Down:
				edit_state.scroll.y += max(line_h, inner_h - line_h)
			case .Center:
				edit_state.scroll.y = caret_point.y + line_h / 2 - inner_h / 2
			}

			if focused && caret_may_move && edit.scroll_req == .None {
				if caret_point.y - edit_state.scroll.y + line_h > inner_h {
					edit_state.scroll.y = caret_point.y + line_h - inner_h
				}
				if caret_point.y - edit_state.scroll.y < 0 {
					edit_state.scroll.y = caret_point.y
				}
			}

			edit_state.scroll.y = clamp(
				edit_state.scroll.y,
				0,
				max(0, text_layout.height - inner_h),
			)
			edit_state.scroll.x = 0
			edit_state.view_at_end = edit_state.scroll.y >= text_layout.height - inner_h - 1
		}
	}

	edit_state.scroll_max = 0
	if multiline do edit_state.scroll_max = max(0, text_layout.height - inner_h)
	if ui.wheel_target == id && ui.pointer.wheel.y != 0 && has_previous {
		new_scroll := clamp(edit_state.scroll.y - ui.pointer.wheel.y, 0, edit_state.scroll_max)
		if new_scroll != edit_state.scroll.y {
			edit_state.scroll.y = new_scroll
			edit_state.view_at_end = new_scroll >= text_layout.height - inner_h - 1
			ui.pointer.wheel = {}
			ui.dirty = true
		}
	}

	width := options.width
	if width == {} {
		width = fixed(240)
		if multiline do width = grow()
	}

	height := field_style.height * ui.system.text_scale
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
	if shown_focus && ui.window_focused {
		border = field_style.focus_border
		if options.invalid do border = field_style.invalid_border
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
	if multiline do role = .Text_Area
	if password do role = .Password_Field

	open := new(Field_Open, ui.temp)
	open.id = id
	open.options = options
	open.style = style
	open.multiline = multiline
	open.lo = lo
	open.hi = hi
	if !password {
		// The kept text stays as it is until the field's next build.
		if edit.synced {
			open.value = text_layout.text
		} else {
			open.value = tclone(ui, text)
		}
		if len(edit_state.compose) > 0 && focused {
			open.marked = tclone(ui, string(edit_state.compose[:]))
		}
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

	ring_visible := shown_focus && ui.window_focused || dropping
	if ring_visible && !options.borderless && ring.a > 0 && field_style.ring_spread > 0 {
		open.ring = {
			color  = ring,
			spread = field_style.ring_spread,
		}
	}

	if focused {
		ui.app_menu.edit_next = {
			text      = true,
			editable  = !options.read_only,
			selection = lo != hi && !password,
			undo      = len(edit_state.undo) > 0,
			redo      = len(edit_state.redo) > 0,
			typing    = edit_state.last_kind == .Insert || edit_state.last_kind == .Delete,
		}
	}

	// Any caret move restarts the blink with the caret shown, whatever moved it.
	shown_sel := [2]int{edit_state.anchor, edit_state.head}
	if shown_sel != edit_state.blink_sel {
		edit_state.blink_sel = shown_sel
		edit_state.blink = ui.time
	}

	caret_on := false
	caret_wake: f64
	caret_visible := focused && ui.window_focused && lo == hi && !composing
	if caret_visible {
		blink := ui.system.caret_blink
		if blink <= 0 {
			caret_on = true
		} else {
			period := blink * 2
			phase := ui.time - edit_state.blink
			cycle := phase - f64(int(phase / period)) * period
			caret_on = cycle < blink

			until_toggle := period - cycle
			if cycle < blink do until_toggle = blink - cycle
			caret_wake = ui.time + until_toggle + 0.001
		}
	}

	drop := 0
	if edit_state.drag_mode == 6 && edit_state.drop_at >= 0 {
		drop = ec_mask(&edit, edit_state.drop_at) + 1
	}

	bar_active := edit_state.drag_mode == 4
	if !bar_active && has_previous && is_hovered(ui, id) {
		bar_active = pointer_local(ui, id).x >= previous.rect.x + previous.rect.w - 10
	}

	open.draw = new(Field_Draw, ui.temp)
	open.draw^ = {
		text_layout = text_layout,
		built_w     = inner_w,
		anchor      = anchor,
		head        = caret,
		compose_lo  = compose_lo,
		compose_hi  = compose_hi,
		scroll      = edit_state.scroll,
		padding     = padding,
		bleed       = {-border_width, -border_width, -border_width, -border_width},
		placeholder = tclone(ui, options.placeholder),
		focused     = shown_focus || dropping,
		caret       = caret_on,
		caret_wake  = caret_wake,
		empty       = len(display) == 0,
		multiline   = multiline,
		upstream    = upstream,
		after       = after,
		align       = align,
		style       = new_clone(field_style^, ui.temp),
		scrollbar   = styles.scrollbar,
		drop        = drop,
		bar_active  = bar_active,
	}

	if !shown_focus {
		open.draw.anchor = open.draw.head
	} else if anchor != caret {
		open.draw.ranges = ec_ranges(&edit)
	}

	if focused && has_previous {
		caret_point := caret_pos(text_layout, caret, upstream, after)
		origin_y := area.y - edit_state.scroll.y
		if !multiline {
			origin_y = area.y + (area.h - line_h) / 2
		}

		caret_x := area.x - edit_state.scroll.x + caret_point.x
		if !edit.read_only {
			ui.ime.active = !password
			ui.ime.text = true
			ui.ime.rect = {caret_x, origin_y + caret_point.y, 2, line_h}
		}

		ui.ime.secure ||= password
	}

	if focused {
		ui.edit_target = id
		ui.edit_caps = edit_caps_of(field_can(&edit))
	}

	if focused && !password && ui.host.platform == .Linux && ui.host.primary_set != nil {
		sel_lo, sel_hi := sel_range(edit_state)
		if sel_lo != sel_hi && edit_state.primary != {sel_lo, sel_hi} {
			ui.host.primary_set(ui.host.user, string(buffer[sel_lo:sel_hi]))
		}

		edit_state.primary = {sel_lo, sel_hi}
	}

	if edit.changed do ui.dirty = true

	edit_state.text_len = len(buffer)
	result.id = id
	result.changed = edit.changed || edit_state.menu_edit
	edit_state.menu_edit = false
	result.submitted = submitted
	result.committed = committed
	result.cancelled = cancelled

	// What is drawn reads the kept layout, so an edit from the menu leaves it to the next build.
	edit.keeps = false
	open.edit = edit
	return result, open
}

@(private)
key_moved :: proc(ui: ^UI) -> bool {
	for event in ui.events {
		if event.kind == .Key && event.handled {
			return true
		}
	}

	return false
}

concat3 :: proc(ui: ^UI, a, b, c: string) -> string {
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
	// the range last put on the PRIMARY selection (Linux)
	primary:     [2]int,
}

@(private)
sel_copy :: proc(ui: ^UI, text: string, selection: ^Sel_State, spans: []Span = nil) {
	lo := min(selection.anchor, selection.head)
	hi := max(selection.anchor, selection.head)
	if lo < hi {
		set_clipboard(ui, text[lo:hi], spans_html(ui, spans, lo, hi))
	}
}

@(private)
selection_layout :: proc(ui: ^UI, node: ^Node, wrap_w: f32) -> ^Text_Layout {
	nt := node_text(ui, node)
	max_w: f32 = 0
	if .Wrap in node.bits do max_w = wrap_w

	text_layout := layout_text(ui, nt.text, nt.style, max_w, ui.temp)
	align_text(text_layout, wrap_w, node.text_align)
	return text_layout
}

@(private)
sel_keys :: proc(ui: ^UI, node: ^Node, selection: ^Sel_State, wrap_w: f32) {
	nt := node_text(ui, node)
	text := nt.text
	primary := primary_mod(ui)
	word := word_mod(ui)
	is_mac := ui.host.platform == .Mac

	if key_pressed(ui, .A, {primary}) {
		selection.anchor = 0
		selection.head = len(text)
	}

	if selection.anchor != selection.head && key_pressed(ui, .C, {primary}) {
		sel_copy(ui, text, selection, nt.spans)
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
	case is_mac &&
	     key_pressed(ui, .Up, {.Shift, .Cmd}),
	     !is_mac &&
	     key_pressed(ui, .Home, {.Shift, primary}):
		head = 0
	case is_mac &&
	     key_pressed(ui, .Down, {.Shift, .Cmd}),
	     !is_mac &&
	     key_pressed(ui, .End, {.Shift, primary}):
		head = len(text)
	case key_pressed(ui, .Up, {.Shift}), key_peek(ui, .Down, {.Shift}):
		down := key_pressed(ui, .Down, {.Shift})
		text_layout := selection_layout(ui, node, wrap_w)
		line_idx := line_of(text_layout, head)
		if !selection.has_goal {
			selection.goal_x = line_x(text_layout, line_idx, head)
		}

		line_step := -1
		if down do line_step = 1
		next_line := line_idx + line_step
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
selectable_text :: proc(ui: ^UI, node_idx: i32, result: Result, menu: bool) {
	node := &ui.nodes[node_idx]
	selection, _ := get_state(ui, sub_id(node.id, SELECTION_STATE_TAG), Sel_State)
	nt := node_text(ui, node)
	text := nt.text
	selection.anchor = min(selection.anchor, len(text))
	selection.head = min(selection.head, len(text))
	selection.drag_a = min(selection.drag_a, len(text))
	selection.drag_b = min(selection.drag_b, len(text))
	previous, ok := prev_get(ui, node.id)

	result := result
	if result.right_clicked {
		set_focus(ui, node.id, false)
		result.focused = true
	}

	wrap_w: f32
	if ok {
		wrap_w = previous.rect.w - node.pad.left - node.pad.right
	}

	if ok && result.focused {
		origin := Vec2{previous.rect.x + node.pad.left, previous.rect.y + node.pad.top}

		if result.right_clicked {
			lo := min(selection.anchor, selection.head)
			hi := max(selection.anchor, selection.head)
			offset := offset_at(
				selection_layout(ui, node, wrap_w),
				pointer_local(ui, node.id) - origin,
			)
			if offset < lo || offset > hi {
				selection.anchor = offset
				selection.head = offset
			}
		} else if result.pressed && ui.pointer.pressed[.Left] {
			text_layout := selection_layout(ui, node, wrap_w)
			offset := offset_at(text_layout, pointer_local(ui, node.id) - origin)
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
					unit_start = para_start(text, offset)
					unit_end = para_end(text, offset)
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
		} else if ui.active == node.id &&
		   ui.pointer.down[.Left] &&
		   pointer_moved(ui) &&
		   selection.drag_mode != 0 {
			text_layout := selection_layout(ui, node, wrap_w)
			offset := offset_at(text_layout, pointer_local(ui, node.id) - origin)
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

	if !ui.pointer.down[.Left] do selection.drag_mode = 0
	if result.focused do sel_keys(ui, node, selection, wrap_w)

	keep := selection.menu_open
	selection.menu_open = false
	if menu {
		lo := min(selection.anchor, selection.head)
		hi := max(selection.anchor, selection.head)
		action, open := text_menu(ui, {copy = lo < hi, all = len(text) > 0 && hi - lo < len(text)})
		selection.menu_open = open

		#partial switch action {
		case .Copy:
			sel_copy(ui, text, selection, nt.spans)
		case .Select_All:
			selection.anchor = 0
			selection.head = len(text)
			ui.dirty = true
		}
	}

	if !result.focused && !keep && !selection.menu_open {
		selection.anchor = selection.head
	}

	invariant(selection.anchor >= 0 && selection.anchor <= len(text), "dui: text selection anchor is outside the text")
	invariant(selection.head >= 0 && selection.head <= len(text), "dui: text selection head is outside the text")
	invariant(selection.drag_a >= 0 && selection.drag_a <= len(text), "dui: text selection drag start is outside the text")
	invariant(selection.drag_b >= 0 && selection.drag_b <= len(text), "dui: text selection drag end is outside the text")

	// On Linux the selection is the PRIMARY selection, for a middle click to paste.
	if result.focused && ui.host.platform == .Linux && ui.host.primary_set != nil {
		lo := min(selection.anchor, selection.head)
		hi := max(selection.anchor, selection.head)
		if lo != hi && selection.primary != {lo, hi} {
			ui.host.primary_set(ui.host.user, text[lo:hi])
		}
		selection.primary = {lo, hi}
	}

	node_a11y := node_a11y_mut(ui, node)
	node_a11y.sel_start = i32(min(selection.anchor, selection.head))
	node_a11y.sel_end = i32(max(selection.anchor, selection.head))
}

@(private)
paint_text_selection :: proc(ui: ^UI, node: ^Node, x, y: f32) {
	selection := peek_state(ui, sub_id(node.id, SELECTION_STATE_TAG), Sel_State)
	if selection == nil || selection.anchor == selection.head {
		return
	}

	nt := node_text(ui, node)
	if nt == nil || nt.layout == nil do return
	draw_selection(ui, nt.layout, x, y, selection.anchor, selection.head, ui.styles.selection)
}

text_selection :: proc(ui: ^UI, id: Id) -> (int, int) {
	selection := peek_state(ui, sub_id(id, SELECTION_STATE_TAG), Sel_State)
	if selection == nil do return 0, 0

	return min(selection.anchor, selection.head), max(selection.anchor, selection.head)
}

field_selection :: proc(ui: ^UI, id: Id) -> (int, int) {
	edit_state := peek_state(ui, sub_id(id, EDIT_STATE_TAG), Edit_State)
	if edit_state == nil do return 0, 0

	return min(edit_state.anchor, edit_state.head), max(edit_state.anchor, edit_state.head)
}

composing :: proc(ui: ^UI) -> bool {
	for event in ui.events {
		if event.kind == .Compose && !event.handled && len(event.text) > 0 {
			return true
		}
	}

	region_state := peek_state(ui, sub_id(ui.focus, REGION_STATE_TAG), Region_State)
	if region_state != nil && region_state.marked do return true

	edit_state := peek_state(ui, sub_id(ui.focus, EDIT_STATE_TAG), Edit_State)
	return edit_state != nil && len(edit_state.compose) > 0
}

set_field_selection :: proc(ui: ^UI, id: Id, anchor, head: int) {
	edit_state := peek_state(ui, sub_id(id, EDIT_STATE_TAG), Edit_State)
	if edit_state == nil do return

	edit_state.anchor = anchor
	edit_state.head = head
	edit_state.keep_sel = true
}
