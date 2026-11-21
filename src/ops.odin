#+feature dynamic-literals
package designobo

import "core:math"
import "core:strconv"
import "core:strings"
import "design"
import "render"

// The edits the canvas and panels make, each as one undoable change of the frames' designs,
// through the same operations the CLI uses.

// Nodes of the selection grouped by the frame they are in.
Frame_Nodes :: struct {
	frame: i64,
	nodes: [dynamic]string,
}

@(private = "file")
DUPLICATE_FRAME_GAP :: 40

@(private = "file")
DUPLICATE_LAYER_OFFSET :: 10

@(private = "file")
FALLBACK_FRAME_WIDTH :: 400

group_by_frame :: proc(ids: []string) -> [dynamic]Frame_Nodes {
	groups := make([dynamic]Frame_Nodes, tick_alloc())
	outer: for id in ids {
		frame_id := frame_of_node(id)
		if frame_id == 0 {
			continue
		}

		for &group in groups {
			if group.frame == frame_id {
				append(&group.nodes, id)
				continue outer
			}
		}

		new_group := Frame_Nodes {
			frame = frame_id,
			nodes = make([dynamic]string, tick_alloc()),
		}
		append(&new_group.nodes, id)
		append(&groups, new_group)
	}

	return groups
}

// editing is frame frame_id's design, read and remembered by the open change, or nil.
editing :: proc(frame_id: i64) -> ^Design {
	frame := find_design(app.designs, frame_id)
	if frame == nil {
		return nil
	}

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
	frame.edited = true
	return true
}

// The node of frame's document a renderer id names; layers drawn from components aren't the frame's
// own and are nil.
node_of :: proc(frame: ^Design, id: string) -> design.Node {
	if frame.doc.root == nil {
		return nil
	}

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
		if frame == nil {
			continue
		}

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
		if is_root(id) {
			picked[frame_of_node(id)] = true
		}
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
		if !picked[frame.id] {
			continue
		}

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
		if frame == nil {
			continue
		}

		for id in group.nodes {
			node := node_of(frame, id)
			if node == nil {
				continue
			}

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
			if !edited(frame, doc, err) {
				break
			}
		}
	}

	tx_commit()
}

// Layers moved among a box's children at index, counted without them, as dropped.
move_nodes_into :: proc(ids: []string, parent: string, index: int) {
	tx_begin()
	context.allocator = design_alloc()

	frame := editing(frame_of_node(parent))
	if frame != nil {
		for id, offset in ids {
			destination := design.Into {
				parent_id = parent,
				index     = index + offset,
			}
			doc, err := design.move(frame.doc, id, destination)
			if !edited(frame, doc, err) {
				break
			}
		}
	}

	tx_commit()
}

// Saves the size (and place, if absolute) the renderer's copy of a layer has after a resize.
commit_node_box :: proc(id: string, edges: render.Snap_Edges) {
	ref, ok := render.node_ref(id)
	if !ok {
		return
	}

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
			ordered_remove(&app.frames, i)
			break
		}
	}
}

delete_selection :: proc() {
	if len(app.selection) == 0 {
		return
	}

	tx_begin()

	for &group in group_by_frame(app.selection[:]) {
		whole_frame := false
		for id in group.nodes {
			if is_root(id) {
				whole_frame = true
			}
		}

		if whole_frame {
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
		if frame == nil {
			continue
		}

		context.allocator = design_alloc()
		doc, _, err := design.delete_nodes(frame.doc, group.nodes[:])
		edited(frame, doc, err)
	}

	clear_selection()
	tx_commit()
}

rename_node :: proc(node, name: string) {
	tx_begin()

	frame := editing(frame_of_node(node))
	if frame != nil {
		context.allocator = design_alloc()
		if is_root(node) {
			frame.name = strings.clone(name)
			frame.edited = true
		} else {
			doc, err := design.rename(frame.doc, node, strings.clone(name))
			edited(frame, doc, err)
		}
	}

	tx_commit()
}

// Duplicates the selection beside itself: frames to the right, layers just after themselves.
duplicate_selection :: proc() {
	if len(app.selection) == 0 {
		return
	}

	end_text_edit()
	tx_begin()
	picked := make([dynamic]string, tick_alloc())

	for group in group_by_frame(app.selection[:]) {
		frame := editing(group.frame)
		if frame == nil {
			continue
		}

		whole_frame := false
		for id in group.nodes {
			if is_root(id) {
				whole_frame = true
			}
		}

		context.allocator = design_alloc()
		if whole_frame {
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
			if !edited(frame, doc, err) {
				break
			}

			// A copy placed by coordinates lands beside the original, not on it.
			copied_node := node_of(frame, copied.id)
			if copied_node != nil && design.base_of(copied_node).absolute {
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

// A new empty frame at a world rect.
create_frame :: proc(x, y, w, h: f64, name := "Frame") -> i64 {
	tx_begin()
	id: i64
	{
		context.allocator = design_alloc()
		size_styles := design.Styles {
			"width"  = design.css_px(math.round(w)),
			"height" = design.css_px(math.round(h)),
		}
		new_frame, err := new_design(app.designs, app.page, name, math.round(x), math.round(y), size_styles)
		if err != "" {
			toast(err)
		} else {
			id = new_frame.id
		}
	}

	if id != 0 {
		tx_made(id)
	}

	tx_commit()
	if id != 0 {
		select_only(frame_key(id))
	}

	return id
}

// Adds a layer, absolutely positioned at world (x, y), to frame frame_id; returns its id.
add_layer :: proc(frame_id: i64, x, y: f64, tag, name, style, content: string) -> string {
	tx_begin()
	id: string

	frame := editing(frame_id)
	if frame != nil {
		context.allocator = design_alloc()
		left := design.css_px(math.round(x - frame.x))
		top := design.css_px(math.round(y - frame.y))
		layer_html := tprintf(
			`<%s data-name="%s" style="position: absolute; left: %s; top: %s; %s">%s</%s>`,
			tag,
			name,
			left,
			top,
			style,
			content,
			tag,
		)
		html := strings.clone(layer_html)

		destination := design.Into {
			parent_id = frame.doc.root.id,
		}
		doc, inserted, err := design.insert_html(frame.doc, destination, html, &app.designs.library)
		applied := edited(frame, doc, err)
		if applied && len(inserted.ids) > 0 {
			id = strings.clone(inserted.ids[0], tick_alloc())
		}
	}

	tx_commit()
	if id != "" {
		select_only(id)
	}

	return id
}

// What text editing leaves: the node's text, and its spans when it has runs in several formats.
commit_text_edit :: proc() {
	text_edit := &render.state.text_edit
	if !text_edit.active {
		return
	}

	id := string(text_edit.id[:])
	state_length := render.text_edit_state()

	// editor.out is the renderer's scratch buffer; the document keeps the text, so it gets a copy.
	edit_state := strings.clone(string(render.state.editor.out[:state_length]), design_alloc())
	head, _, content := strings.partition(edit_state, "\n")
	if len(head) == len(edit_state) {
		return
	}

	frame := find_design(app.designs, frame_of_node(id))
	if frame == nil || !read_design(app.designs, frame) {
		return
	}

	text_node, is_text := node_of(frame, id).(^design.Text)
	if !is_text {
		return
	}

	old_text := design.plain_text(text_node)
	if old_text == content {
		return
	}

	// Runs are "end\tformat" with formats indexing the spans as they were.
	spans := make([dynamic]design.Span, tick_alloc())
	if len(text_node.spans) > 0 {
		from := 0
		for run in strings.split(head, ",", tick_alloc()) {
			end_text, _, format_text := strings.partition(run, "\t")
			end, _ := strconv.parse_int(end_text)
			format, _ := strconv.parse_int(format_text)
			end = clamp(end, from, len(content))
			if end == from {
				continue
			}

			format_index := clamp(format, 0, len(text_node.spans) - 1)
			span := text_node.spans[format_index]
			span.text = content[from:end]
			append(&spans, span)
			from = end
		}
	}

	tx_begin()
	if editing(frame.id) != nil {
		context.allocator = design_alloc()
		has_spans := len(text_node.spans) > 0
		doc, err := design.edit_text(frame.doc, id, old_text, content, spans[:], has_spans)
		edited(frame, doc, err)
	}

	tx_commit()
}
