package dui

Region_State :: struct {
	captured: [Mouse_Button]bool,
	last:     Vec2,
	tracking: bool,
	// The IME holds marked text for this region.
	marked:   bool,
}

REGION_STATE_TAG :: 0x7e610

@(private)
pointer_zoomed :: proc(pointer: Pointer) -> bool {
	return pointer.zoom != 0 && pointer.zoom != 1
}

@(private)
region_trampoline :: proc(ui: ^UI, node: ^Node) {
	slots := ([^]rawptr)(ui.node_extras[node.extra_idx].draw_data)
	draw := (^Draw_Proc)(&slots[0])^
	data := slots[1]
	rect := Rect{node.x, node.y, node.w, node.h}
	clip := ui.paint_clip
	around_radii := ui.paint_clip_radii

	ui.paint_clip, ui.paint_clip_radii = node_clip(ui, node, clip)
	set_clip(ui, ui.paint_clip, true, ui.paint_clip_radii)
	ui.drawing_region, ui.drawing_region_rect = node.id, rect
	if draw != nil do draw(ui, rect, data)
	draw_clips_close(ui)
	ui.drawing_region = 0
	ui.paint_clip = clip
	ui.paint_clip_radii = around_radii
	restore_clip(ui, clip)
}

region :: proc {
	region_typed,
	region_plain,
	region_bare,
}

region_typed :: proc(
	ui: ^UI,
	box: Box,
	draw: proc(ui: ^UI, rect: Rect, data: ^$T),
	data: ^T,
	loc := #caller_location,
) -> Region {
	return region_raw(ui, box, transmute(Draw_Proc)draw, data, loc)
}

region_plain :: proc(
	ui: ^UI,
	box: Box,
	draw: proc(ui: ^UI, rect: Rect),
	loc := #caller_location,
) -> Region {
	return region_raw(ui, box, draw_plain_tramp, rawptr(draw), loc)
}

region_bare :: proc(ui: ^UI, box: Box, loc := #caller_location) -> Region {
	return region_raw(ui, box, nil, nil, loc)
}

// Hands this frame's wheel, which region r took and left unused, to the scroll area around it.
pass_wheel :: proc(ui: ^UI, r: Region) {
	if r.wheel == {} do return

	ui.wheel_passed += r.wheel
	ui.wheel_passed_precise = r.precise
	ui.wheel_passed_by = r.id
	ui.dirty = true
}

region_raw :: proc(
	ui: ^UI,
	box: Box,
	draw: Draw_Proc = nil,
	data: rawptr = nil,
	loc := #caller_location,
) -> Region {
	id := make_id(ui, loc, box.key)
	region_box := box
	region_box.clip = true
	region_box.clickable = true
	new_node_idx := add_node(ui, id, .Box, region_box, {.Region})

	slots := make([]rawptr, 2, ui.temp)
	(^Draw_Proc)(&slots[0])^ = draw
	slots[1] = data

	node_set_draw(ui, new_node_idx, region_trampoline, &slots[0])
	ui.last_id = id
	ui.last_node = new_node_idx

	out: Region
	out.result = interact(ui, id)
	out.hovered = pointer_over(ui, id) && !box.disabled
	out.mods = ui.mods
	out.zoom = 1

	region_state, _ := get_state(ui, sub_id(id, REGION_STATE_TAG), Region_State)
	if ui.text_region_last != id do region_state.marked = false
	pointer := &ui.pointer
	pos := local_point(ui, id, pointer.raw_pos)
	out.pointer = pos - {out.rect.x, out.rect.y}

	captured := false
	for button in Mouse_Button {
		if pointer.pressed[button] && out.hovered {
			out.went_down[button] = true
			region_state.captured[button] = true
		}

		if region_state.captured[button] && !pointer.down[button] {
			out.went_up[button] = true
			region_state.captured[button] = false
		}

		out.held[button] = region_state.captured[button] || out.went_up[button]
		captured = captured || region_state.captured[button]
	}

	tracking := out.hovered || captured || out.went_up != {}
	if tracking {
		ui.watch.position = true
		if region_state.tracking {
			out.delta = pos - region_state.last
		}
		region_state.last = pos
	}
	region_state.tracking = tracking

	if ui.wheel_target == id && pointer.wheel != {} {
		out.wheel = pointer.wheel
		out.precise = pointer.wheel_precise
		pointer.wheel = {}
	}

	if tracking && pointer_zoomed(pointer^) {
		out.zoom = pointer.zoom
		pointer.zoom = 1
	}
	if tracking && pointer.pinch != .None {
		out.pinch = pointer.pinch
		pointer.pinch = .None
	}

	dragged := captured && out.delta != {}
	moved := dragged || out.wheel != {} || out.zoom != 1 || out.pinch != .None
	if moved || out.went_down != {} || out.went_up != {} {
		ui.dirty = true
	}

	return out
}

// The text a region's own editor shows, for the IME: the text being edited, its selection and
// marked (composing) range in UTF-8 bytes, and the caret rect in region coordinates, where the
// IME puts its candidate window. An empty marked range means nothing is marked.
Text_Input :: struct {
	text:      string,
	selection: [2]int,
	marked:    [2]int,
	caret:     Rect,
}

Text_Edit_Kind :: enum u8 {
	// Replace range with text and leave the caret after it; nothing stays marked.
	Insert,
	// Replace range with text and mark it, selecting selected (bytes into text). Empty text
	// removes the marked text.
	Mark,
	// Keep the marked text as typed; nothing stays marked.
	Unmark,
}

// One change the IME asks of the editor, as NSTextInputClient's insertText:replacementRange:,
// setMarkedText:selectedRange:replacementRange: and unmarkText. range is in bytes of the text as
// it stands after the edits before it.
Text_Edit :: struct {
	kind:     Text_Edit_Kind,
	range:    [2]int,
	text:     string,
	selected: [2]int,
}

// Makes the focused region r a text input: the IME follows input.caret, and this frame's typed,
// composed and committed text comes back as edits, in order. Read keys (key_pressed) before
// calling it: a frame holds at most one key, and never one typed after the text. While r is
// focused, app shortcuts leave it the keys a text field takes. When r loses focus with text
// marked, the edits hold an Unmark.
region_text_input :: proc(ui: ^UI, r: Region, input: Text_Input) -> []Text_Edit {
	edits := make([dynamic]Text_Edit, 0, 4, ui.temp)
	if r.id == 0 do return edits[:]

	region_state, _ := get_state(ui, sub_id(r.id, REGION_STATE_TAG), Region_State)
	length := len(input.text)
	selection := byte_range(input.selection, length)
	marked := byte_range(input.marked, length)
	has_marked := marked[0] != marked[1]

	if ui.focus != r.id {
		if has_marked do append(&edits, Text_Edit{kind = .Unmark, range = marked})
		if region_state.marked {
			region_state.marked = false
			ui.ime.reset = true
		}
		return edits[:]
	}

	// The app ended the composition itself, so the IME forgets it.
	if region_state.marked && !has_marked {
		region_state.marked = false
		ui.ime.reset = true
	}

	ui.text_region = r.id
	ui.ime.active = true
	ui.ime.text = true
	caret := input.caret
	ui.ime.rect = {r.rect.x + caret.x, r.rect.y + caret.y, max(caret.w, 1), caret.h}

	for &event in ui.events {
		if event.handled do continue

		#partial switch event.kind {
		case .Compose:
			event.handled = true
			if len(event.text) == 0 {
				region_state.marked = false
				if !has_marked do continue

				append(&edits, Text_Edit{kind = .Mark, range = marked})
				selection = {marked[0], marked[0]}
				marked = {}
				has_marked = false
				continue
			}

			replaced := has_marked ? marked : selection
			lo := clamp(event.cursor, 0, len(event.text))
			hi := clamp(lo + event.selected, lo, len(event.text))
			append(
				&edits,
				Text_Edit{kind = .Mark, range = replaced, text = event.text, selected = {lo, hi}},
			)
			marked = {replaced[0], replaced[0] + len(event.text)}
			selection = {replaced[0] + lo, replaced[0] + hi}
			has_marked = true
			region_state.marked = true
		case .Text:
			event.handled = true
			replaced := has_marked ? marked : selection
			append(&edits, Text_Edit{kind = .Insert, range = replaced, text = event.text})
			caret_at := replaced[0] + len(event.text)
			selection = {caret_at, caret_at}
			marked = {}
			has_marked = false
			region_state.marked = false
		}
	}

	if len(edits) > 0 do ui.dirty = true
	return edits[:]
}

// Applies edit to text and moves input's selection and marked range as the IME means, for an
// editor that keeps its text in one buffer. input.text then views text.
text_edit_apply :: proc(text: ^[dynamic]u8, input: ^Text_Input, edit: Text_Edit) {
	replaced := byte_range(edit.range, len(text))
	switch edit.kind {
	case .Insert, .Mark:
		remove_range(text, replaced[0], replaced[1])
		inject_at(text, replaced[0], edit.text)

		lo := replaced[0]
		hi := lo + len(edit.text)
		if edit.kind == .Insert {
			input.selection = {hi, hi}
			input.marked = {}
		} else if lo == hi {
			input.selection = {lo, lo}
			input.marked = {}
		} else {
			selected := byte_range(edit.selected, len(edit.text))
			input.selection = {lo + selected[0], lo + selected[1]}
			input.marked = {lo, hi}
		}

		selection := input.selection
		marked := input.marked
		invariant(selection[0] <= selection[1] && selection[1] <= len(text), "dui: applied text selection is outside the text")
		invariant(marked[0] <= marked[1] && marked[1] <= len(text), "dui: applied marked range is outside the text")
	case .Unmark:
		input.marked = {}
	}
	input.text = string(text[:])
}

@(private)
byte_range :: proc(range: [2]int, length: int) -> [2]int {
	lo := clamp(min(range[0], range[1]), 0, length)
	hi := clamp(max(range[0], range[1]), 0, length)
	return {lo, hi}
}

// Files dropped on region r this frame, and where they landed in r. Calling it each frame tells
// the OS that r takes file drops, so a file dragged over it shows the copy cursor.
region_dropped_files :: proc(ui: ^UI, r: Region) -> (paths: []string, at: Vec2) {
	if r.id == 0 do return nil, {}

	if ui.drag_over && top_hit(ui, ui.drag_over_pos) == r.id {
		ui.shell.drop.files_read = true
	}

	shell := &ui.shell
	if len(shell.dropped) == 0 || top_hit(ui, shell.drop_at) != r.id {
		return nil, {}
	}
	return shell.dropped[:], local_point(ui, r.id, shell.drop_at) - {r.rect.x, r.rect.y}
}

// The topmost element last frame drew at pos.
@(private)
top_hit :: proc(ui: ^UI, pos: Vec2) -> Id {
	for hit_idx := len(ui.prev_hits) - 1; hit_idx >= 0; hit_idx -= 1 {
		hit := ui.prev_hits[hit_idx]
		local := hit_local(ui, hit, pos) or_continue
		if rect_contains(hit.rect, local) && in_rounded(hit, local) do return hit.id
	}
	return 0
}
