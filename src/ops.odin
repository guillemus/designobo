#+feature dynamic-literals
package designobo

import "app:design"
import "app:render"
import "core:math"
import "core:strings"

// The edits the canvas and panels make, each as one undoable change of the frames' designs,
// through the same operations the CLI uses.

// Nodes of the selection grouped by the frame they are in.
Frame_Nodes :: struct {
	frame: i64,
	nodes: [dynamic]string,
	whole: bool,
}

@(private = "file")
DUPLICATE_FRAME_GAP :: 40

@(private = "file")
DUPLICATE_LAYER_OFFSET :: 10

@(private = "file")
FALLBACK_FRAME_WIDTH :: 400

group_by_frame :: proc(ids: []string) -> [dynamic]Frame_Nodes {
	groups := make([dynamic]Frame_Nodes, tick_alloc())
	for id in ids {
		frame_id := frame_of_node(id)
		if frame_id == 0 do continue

		group: ^Frame_Nodes
		for &existing in groups {
			if existing.frame == frame_id do group = &existing
		}
		if group == nil {
			append(
				&groups,
				Frame_Nodes{frame = frame_id, nodes = make([dynamic]string, tick_alloc())},
			)
			group = &groups[len(groups) - 1]
		}

		append(&group.nodes, id)
		group.whole ||= is_root(id)
	}

	return groups
}

// editing is frame frame_id's design, read and remembered by the open change, or nil.
editing :: proc(frame_id: i64) -> ^Design {
	frame := find_design(app.designs, frame_id)
	if frame == nil do return nil

	if !read_design(app.designs, frame) {
		toast(tprintf("Can't edit %s: %s", frame.name, frame.err))
		return nil
	}

	tx_touch(frame_id)
	return frame
}

// edited takes what an operation made of frame's document, or says why it couldn't.
edited :: proc(frame: ^Design, doc: design.Document, err: string) -> bool {
	if err != "" {
		toast(err)
		return false
	}

	frame.doc = doc
	uses_gen += 1
	frame.edited = true
	return true
}

// The node of frame's document a renderer id names; layers drawn from components aren't the frame's
// own and are nil.
node_of :: proc(frame: ^Design, id: string) -> design.Node {
	if frame.doc.root == nil do return nil

	return design.find_node(frame.doc.root, id)
}

set_styles :: proc(id: string, styles: design.Styles) {
	tx_begin()

	frame := editing(frame_of_node(id))
	if frame != nil {
		context.allocator = design_alloc()
		// The document may keep the values, which callers make in per-frame memory.
		owned := make(design.Styles)
		for property, value in styles {
			owned[strings.clone(property)] = strings.clone(value)
		}

		doc, _, err := design.update_styles(frame.doc, {id}, owned)
		edited(frame, doc, err)
	}

	tx_commit()
}

move_frames_by :: proc(ids: []string, dx, dy: f64) {
	if dx == 0 && dy == 0 {
		return
	}

	tx_begin()
	for id in with_children(ids) {
		frame := find_design(app.designs, frame_of_node(id))
		if frame == nil do continue

		tx_touch(frame.id)
		frame.x = math.round(frame.x + dx)
		frame.y = math.round(frame.y + dy)
	}

	tx_commit()
}

// Puts the frames of these root ids above the rest of their page, keeping their order.
bring_to_front :: proc(ids: []string) {
	picked := make(map[i64]bool, allocator = tick_alloc())
	for id in ids {
		if is_root(id) do picked[frame_of_node(id)] = true
	}

	top := i64(-1)
	already_on_top := true
	for frame, i in app.frames {
		top = max(top, frame.position)
		in_top_slots := i >= len(app.frames) - len(picked)
		if !picked[frame.id] && in_top_slots {
			already_on_top = false
		}
	}

	if len(picked) == 0 || already_on_top {
		return
	}

	tx_begin()
	for frame in app.frames {
		if !picked[frame.id] do continue

		tx_touch(frame.id)
		top += 1
		frame.position = top
	}

	tx_commit()
}

// Absolutely positioned layers moved by an offset, as they were dragged.
move_nodes_by :: proc(ids: []string, dx, dy: f64) {
	tx_begin()
	context.allocator = design_alloc()

	for group in group_by_frame(ids) {
		frame := editing(group.frame)
		if frame == nil do continue

		for id in group.nodes {
			node := node_of(frame, id)
			if node == nil do continue

			base := design.base_of(node)
			styles := make(design.Styles)

			shift_edge :: proc(
				styles: ^design.Styles,
				near: Maybe(f64),
				far: Maybe(f64),
				near_key, far_key: string,
				delta: f64,
			) {
				far_value, has_far := far.?
				if has_far && near == nil {
					styles[far_key] = design.css_px(far_value - delta)
				} else {
					near_value := near.? or_else 0
					styles[near_key] = design.css_px(near_value + delta)
				}
			}

			shift_edge(&styles, base.x, base.right, "left", "right", dx)
			shift_edge(&styles, base.y, base.bottom, "top", "bottom", dy)

			doc, _, err := design.update_styles(frame.doc, {id}, styles)
			if !edited(frame, doc, err) do break
		}
	}

	tx_commit()
}

// Saves the size (and place, if absolute) the renderer's copy of a layer has after a resize.
commit_node_box :: proc(id: string, edges: render.Snap_Edges) {
	ref, ok := render.node_ref(id)
	if !ok do return

	drawn_frame := &render.state.frames[ref.frame]
	drawn_node := drawn_frame.nodes[ref.node]

	context.allocator = design_alloc()
	styles := make(design.Styles)

	if .Left in edges || .Right in edges {
		styles["width"] = design.css_px(f64(drawn_node.w))
		if drawn_node.absolute {
			styles["left"] = design.css_px(f64(drawn_node.x))
			styles["right"] = ""
		}
	}

	if .Top in edges || .Bottom in edges {
		styles["height"] = design.css_px(f64(drawn_node.h))
		if drawn_node.absolute {
			styles["top"] = design.css_px(f64(drawn_node.y))
			styles["bottom"] = ""
		}
	}

	set_styles(id, styles)
}

// A frame resized: its place on the canvas and its root's size.
commit_frame_box :: proc(frame_id: i64, x, y, w, h: f64) {
	tx_begin()

	frame := editing(frame_id)
	if frame != nil {
		frame.x = x
		frame.y = y

		context.allocator = design_alloc()
		root_id := frame.doc.root.id
		size_styles := design.Styles {
			"width"  = design.css_px(w),
			"height" = design.css_px(h),
		}
		doc, _, err := design.update_styles(frame.doc, {root_id}, size_styles)
		edited(frame, doc, err)
	}

	tx_commit()
}

// remove_design takes frame frame_id off the page; the open change deletes it.
remove_design :: proc(frame_id: i64) {
	tx_touch(frame_id)
	drop_design(app.designs, frame_id)

	for frame, i in app.frames {
		if frame.id == frame_id {
			if is_design(frame) do app.page_designs -= 1
			ordered_remove(&app.frames, i)
			break
		}
	}
}

delete_selection :: proc() {
	if len(app.selection) == 0 do return

	tx_begin()

	groups := group_by_frame(app.selection[:])
	gone := make([dynamic]i64, tick_alloc())
	for group in groups {
		if !group.whole do continue

		append(&gone, group.frame)
		for other in app.frames {
			if is_note(other) && other.parent == group.frame do append(&gone, other.id)
		}
	}
	if !detach_deleted(gone[:]) {
		tx_commit()
		return
	}

	for &group in groups {
		if group.whole {
			captions := make([dynamic]i64, tick_alloc())
			for other in app.frames {
				if is_note(other) && other.parent == group.frame {
					append(&captions, other.id)
				}
			}

			for caption_id in captions {
				remove_design(caption_id)
			}

			remove_design(group.frame)
			continue
		}

		frame := editing(group.frame)
		if frame == nil do continue

		context.allocator = design_alloc()
		doc, _, err := design.delete_nodes(frame.doc, group.nodes[:])
		edited(frame, doc, err)
	}

	clear_selection()
	tx_commit()
}

// detach_deleted detaches the frames the open change deletes in the frames that place them and
// stay, as part of it.
detach_deleted :: proc(gone: []i64) -> bool {
	if len(gone) == 0 do return true

	context.allocator = design_alloc()
	detaching: Detaching
	if err := detach_users(app.designs, gone, &detaching); err != "" {
		toast(tprintf("Can't delete: %s", err))
		return false
	}

	for frame in detaching.frames {
		tx_touch(frame.id)
	}
	detached_frames(detaching)

	tx_detached(detaching.moved)

	return true
}

// detach_instance puts the layers an instance draws in its place, as one undoable change.
detach_instance :: proc(instance_id: string) {
	tx_begin()

	if frame := editing(frame_of_node(instance_id)); frame != nil {
		context.allocator = design_alloc()
		detaching: Detaching
		if err := detach_in(app.designs, frame, instance_id, &detaching); err != "" {
			toast(err)
		} else {
			detached_frames(detaching)
			tx_detached(detaching.moved)
		}
	}

	tx_commit()
}

rename_node :: proc(node, name: string) {
	tx_begin()

	frame := editing(frame_of_node(node))
	if frame != nil {
		context.allocator = design_alloc()
		if is_root(node) {
			// Read under the old name, which their tags still say.
			placers := placing(app.designs, frame.id, tick_alloc())
			frame.name = strings.clone(design.cap_name(name))
			names_gen += 1
			frame.edited = true
			for placer in placers {
				doc, changed, err := design.retag_instances(placer.doc, frame.id, frame.name)
				if (changed || err != "") && editing(placer.id) != nil {
					edited(placer, doc, err)
				}
			}
		} else {
			doc, err := design.rename(frame.doc, node, strings.clone(name))
			edited(frame, doc, err)
		}
	}

	tx_commit()
}

// Duplicates the selection beside itself: frames to the right, layers just after themselves.
duplicate_selection :: proc() {
	if len(app.selection) == 0 do return

	end_text_edit()
	tx_begin()
	picked := make([dynamic]string, tick_alloc())

	for group in group_by_frame(app.selection[:]) {
		frame := editing(group.frame)
		if frame == nil do continue

		context.allocator = design_alloc()
		if group.whole {
			stored: Maybe(design.Stored_Frame)
			if !frame.edited {
				load_stored(frame)
				stored = frame.stored
			}

			copy_x := frame.x + frame_width(frame_key(frame.id)) + DUPLICATE_FRAME_GAP
			copy_frame, err := new_design(
				app.designs,
				app.page,
				frame.name,
				copy_x,
				frame.y,
				doc = frame.doc,
				stored = stored,
			)
			if err != "" {
				toast(err)
				continue
			}

			tx_made(copy_frame.id)
			append(&picked, frame_key(copy_frame.id))
			continue
		}

		for id in group.nodes {
			doc, copied, err := design.duplicate(frame.doc, id, nil)
			if !edited(frame, doc, err) do break

			// A copy placed by coordinates lands beside the original, not on it.
			copied_node := node_of(frame, copied.id)
			if copied_node != nil && design.out_of_flow(design.base_of(copied_node).positioning) {
				copied_base := design.base_of(copied_node)
				styles := make(design.Styles)
				if left, ok := copied_base.x.?; ok {
					styles["left"] = design.css_px(left + DUPLICATE_LAYER_OFFSET)
				}
				if top, ok := copied_base.y.?; ok {
					styles["top"] = design.css_px(top + DUPLICATE_LAYER_OFFSET)
				}

				if len(styles) > 0 {
					moved, _, move_err := design.update_styles(frame.doc, {copied.id}, styles)
					edited(frame, moved, move_err)
				}
			}

			append(&picked, strings.clone(copied.id, tick_alloc()))
		}
	}

	tx_commit()
	select_only(..picked[:])
}

frame_width :: proc(key: string) -> f64 {
	if rect, ok := render.node_world_rect(key); ok {
		return rect[2]
	}

	return FALLBACK_FRAME_WIDTH
}

// The text as the open edit last read or saved it, to tell whether the agent changed it since, and
// with its runs, to tell whether there is anything to save.
text_edit_from: string
text_edit_saved: string
text_edit_from_mem: Swap

text_edit_sync :: proc(text: string) {
	state_length := render.text_edit_state()
	allocator := swap(&text_edit_from_mem)
	text_edit_from = strings.clone(text, allocator)
	text_edit_saved = strings.clone(string(render.state.editor.out[:state_length]), allocator)
}

// text_edit_start opens text id for editing, with the formatting its element writes.
text_edit_start :: proc(id: string) -> bool {
	frame := find_design(app.designs, frame_of_node(id))
	text_node: ^design.Text
	if frame != nil && read_design(app.designs, frame) {
		text_node, _ = node_of(frame, id).(^design.Text)
	}

	if text_node == nil {
		if !render.text_edit_begin(id) do return false

		text_edit_sync("")
		return true
	}

	base := design.text_base(text_node)
	formats := design.text_formats(text_node, tick_alloc())
	if !render.text_edit_begin(id, base, formats, is_note(frame)) do return false

	if !render.state.text_edit.rich {
		// The canvas shows an older drawing, whose runs aren't the text's.
		draw_frame(frame, detail = true)
		if !render.text_edit_begin(id, base, formats, is_note(frame)) do return false
	}

	text_edit_sync(design.plain_text(text_node))
	return true
}

// commit_text_edit saves the edited text with its runs. final: the edit ends, so a text left empty
// goes, and a note with nothing else in it too.
commit_text_edit :: proc(final := false) {
	text_edit := &render.state.text_edit
	if !text_edit.active do return

	id := strings.clone(string(text_edit.id[:]), tick_alloc())
	content := strings.clone(string(text_edit.text[:]), design_alloc())
	state_length := render.text_edit_state()
	unchanged := string(render.state.editor.out[:state_length]) == text_edit_saved
	if content == "" && !final do return
	if content != "" && unchanged do return

	// The agent's writes since the edit began: read the frame again, not the copy from before them.
	outside_refresh()
	frame := find_design(app.designs, frame_of_node(id))
	if frame == nil || !read_design(app.designs, frame) {
		return
	}

	text_node, is_text := node_of(frame, id).(^design.Text)
	if !is_text {
		if !unchanged do commit_instance_text(frame, id, content)
		return
	}

	if content == "" && note_emptied(frame, id) {
		old_text := design.plain_text(text_node)
		agent_wrote := old_text != text_edit_from
		if unchanged && agent_wrote do return

		tx_begin()
		remove_design(frame.id)
		tx_commit()
		return
	}
	if unchanged do return

	old_text := design.plain_text(text_node)
	agent_changed := old_text != text_edit_from

	was := note_text_of(frame)
	tx_begin()
	if editing(frame.id) != nil {
		context.allocator = design_alloc()
		spans := render.text_edit_spans()
		doc, err := design.edit_text(frame.doc, id, old_text, content, spans, text_edit.rich)
		if edited(frame, doc, err) {
			note_rename(frame, was)
			note_height_free(frame)
			if agent_changed do toast("The agent changed this text while you typed. Kept yours.")
		} else {
			draw_frame(frame)
		}
	}

	tx_commit()
	text_edit_sync(content)
}

@(private = "file")
note_text_of :: proc(frame: ^Design) -> string {
	if frame.kind != "note" do return ""

	context.allocator = tick_alloc()
	return note_text(frame)
}

// An instance shows a text of its component through a text prop, which the edit sets.
commit_instance_text :: proc(frame: ^Design, id, content: string) {
	library := &app.designs.library
	instance, param, ok := design.instance_text(frame.doc, library, id)
	if !ok {
		draw_frame(frame)
		return
	}

	shown, has := instance.props[param.name]
	if !has do shown = param.default
	if shown == content do return

	tx_begin()
	if editing(frame.id) != nil {
		context.allocator = design_alloc()
		doc, err := design.set_instance_text(frame.doc, library, id, content)
		if !edited(frame, doc, err) do draw_frame(frame)
	}

	tx_commit()
}

// Texts drawn from a component change through the instance's text props alone.
editable_text :: proc(id: string) -> bool {
	frame := find_design(app.designs, frame_of_node(id))
	if frame == nil || !read_design(app.designs, frame) || node_of(frame, id) != nil {
		return true
	}

	_, _, ok := design.instance_text(frame.doc, &app.designs.library, id)
	return ok
}
