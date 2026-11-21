#+feature dynamic-literals
package designobo

import "core:math"
import "core:strconv"
import "core:strings"
import d "design"
import r "render"

// The edits the canvas and panels make, each as one undoable change of the frames' designs,
// through the same operations the CLI uses.

// Nodes of the selection grouped by the frame they are in.
Frame_Nodes :: struct {
	frame: i64,
	nodes: [dynamic]string,
}

group_by_frame :: proc(ids: []string) -> [dynamic]Frame_Nodes {
	out := make([dynamic]Frame_Nodes, frame_alloc())
	outer: for id in ids {
		fid := frame_of_node(id)
		if fid == 0 do continue

		for &g in out {
			if g.frame == fid {
				append(&g.nodes, id)
				continue outer
			}
		}

		g := Frame_Nodes {
			frame = fid,
			nodes = make([dynamic]string, frame_alloc()),
		}
		append(&g.nodes, id)
		append(&out, g)
	}

	return out
}

// editing is frame fid's design, read and remembered by the open change, or nil.
editing :: proc(fid: i64) -> ^Design {
	f := find_design(app.designs, fid)
	if f == nil do return nil
	if !read_design(app.designs, f) {
		toast(tprintf("Can't edit %s: %s", f.name, f.err))
		return nil
	}

	tx_touch(fid)
	return f
}

// edited takes what an operation made of f's document, or says why it couldn't.
edited :: proc(f: ^Design, doc: d.Document, err: string) -> bool {
	if err != "" {
		toast(err)
		return false
	}
	f.doc, f.edited = doc, true
	return true
}

// The node of f's document a renderer id names; layers drawn from components or in a state
// aren't the frame's own and are nil.
node_of :: proc(f: ^Design, id: string) -> d.Node {
	if f.doc.root == nil do return nil
	return d.find_node(f.doc.root, id)
}

set_styles :: proc(id: string, styles: d.Styles) {
	tx_begin()
	if f := editing(frame_of_node(id)); f != nil {
		context.allocator = design_alloc()
		// The document may keep the values, which callers make in per-frame memory.
		owned := make(d.Styles)
		for k, v in styles do owned[strings.clone(k)] = strings.clone(v)
		doc, _, err := d.update_styles(f.doc, {id}, owned)
		edited(f, doc, err)
	}
	tx_commit()
}

move_frames_by :: proc(ids: []string, dx, dy: f64) {
	if dx == 0 && dy == 0 do return

	tx_begin()
	for id in with_children(ids) {
		f := find_design(app.designs, frame_of_node(id))
		if f == nil do continue
		tx_touch(f.id)
		f.x = math.round(f.x + dx)
		f.y = math.round(f.y + dy)
	}

	tx_commit()
}

// Puts the frames of these root ids above the rest of their page, keeping their order.
bring_to_front :: proc(ids: []string) {
	picked := make(map[i64]bool, allocator = frame_alloc())
	for id in ids do if is_root(id) do picked[frame_of_node(id)] = true

	top := i64(-1)
	on_top := true
	for f, i in app.frames {
		top = max(top, f.position)
		if !picked[f.id] && i >= len(app.frames) - len(picked) do on_top = false
	}
	if len(picked) == 0 || on_top do return

	tx_begin()
	for f in app.frames {
		if !picked[f.id] do continue
		tx_touch(f.id)
		top += 1
		f.position = top
	}
	tx_commit()
}

// Absolutely positioned layers moved by an offset, as they were dragged.
move_nodes_by :: proc(ids: []string, dx, dy: f64) {
	tx_begin()
	context.allocator = design_alloc()

	for g in group_by_frame(ids) {
		f := editing(g.frame)
		if f == nil do continue

		for id in g.nodes {
			n := node_of(f, id)
			if n == nil do continue

			b := d.base_of(n)
			styles := make(d.Styles)

			shift :: proc(
				styles: ^d.Styles,
				near: Maybe(f64),
				far: Maybe(f64),
				near_key, far_key: string,
				delta: f64,
			) {
				if v, ok := far.?; ok && near == nil {
					styles[far_key] = d.css_px(v - delta)
				} else {
					styles[near_key] = d.css_px((near.? or_else 0) + delta)
				}
			}

			shift(&styles, b.x, b.right, "left", "right", dx)
			shift(&styles, b.y, b.bottom, "top", "bottom", dy)

			doc, _, err := d.update_styles(f.doc, {id}, styles)
			if !edited(f, doc, err) do break
		}
	}

	tx_commit()
}

// Layers moved among a box's children at index, counted without them, as dropped.
move_nodes_into :: proc(ids: []string, parent: string, index: int) {
	tx_begin()
	context.allocator = design_alloc()

	if f := editing(frame_of_node(parent)); f != nil {
		for id, k in ids {
			doc, err := d.move(f.doc, id, d.Into{parent_id = parent, index = index + k})
			if !edited(f, doc, err) do break
		}
	}

	tx_commit()
}

// Saves the size (and place, if absolute) the renderer's copy of a layer has after a resize.
commit_node_box :: proc(id: string, edges: r.Snap_Edges) {
	ref, ok := r.node_ref(id)
	if !ok do return
	n := r.st.frames[ref.frame].nodes[ref.node]

	context.allocator = design_alloc()
	styles := make(d.Styles)

	if .Left in edges || .Right in edges {
		styles["width"] = d.css_px(f64(n.w))
		if n.absolute do styles["left"], styles["right"] = d.css_px(f64(n.x)), ""
	}

	if .Top in edges || .Bottom in edges {
		styles["height"] = d.css_px(f64(n.h))
		if n.absolute do styles["top"], styles["bottom"] = d.css_px(f64(n.y)), ""
	}

	set_styles(id, styles)
}

// A frame resized: its place on the canvas and its root's size.
commit_frame_box :: proc(fid: i64, x, y, w, h: f64) {
	tx_begin()
	if f := editing(fid); f != nil {
		f.x, f.y = x, y
		context.allocator = design_alloc()
		doc, _, err := d.update_styles(f.doc, {f.doc.root.id}, {"width" = d.css_px(w), "height" = d.css_px(h)})
		edited(f, doc, err)
	}
	tx_commit()
}

// remove_design takes frame fid off the page; the open change deletes it.
remove_design :: proc(fid: i64) {
	tx_touch(fid)

	p := app.designs

	drop_design(p, fid)

	for f, i in app.frames {
		if f.id == fid {
			ordered_remove(&app.frames, i)
			break
		}
	}
}

delete_selection :: proc() {
	if len(app.selection) == 0 do return

	tx_begin()

	for &g in group_by_frame(app.selection[:]) {
		whole := false
		for id in g.nodes do if is_root(id) do whole = true

		if whole {
			captions := make([dynamic]i64, frame_alloc())
			for c in app.frames do if is_note(c) && c.parent == g.frame do append(&captions, c.id)
			for c in captions do remove_design(c)
			remove_design(g.frame)
			continue
		}

		f := editing(g.frame)
		if f == nil do continue

		context.allocator = design_alloc()
		doc, _, err := d.delete_nodes(f.doc, g.nodes[:])
		edited(f, doc, err)
	}

	clear_selection()
	tx_commit()
}

rename_node :: proc(node, name: string) {
	tx_begin()
	if f := editing(frame_of_node(node)); f != nil {
		context.allocator = design_alloc()
		if is_root(node) {
			f.name, f.edited = strings.clone(name), true
		} else {
			doc, err := d.rename(f.doc, node, strings.clone(name))
			edited(f, doc, err)
		}
	}
	tx_commit()
}

// Duplicates the selection beside itself: frames to the right, layers just after themselves.
duplicate_selection :: proc() {
	if len(app.selection) == 0 do return

	end_text_edit()
	tx_begin()
	picked := make([dynamic]string, frame_alloc())

	for g in group_by_frame(app.selection[:]) {
		f := editing(g.frame)
		if f == nil do continue

		whole := false
		for id in g.nodes do if is_root(id) do whole = true

		context.allocator = design_alloc()
		if whole {
			stored: Maybe(d.Stored_Frame)
			if !f.edited {
				load_stored(f)
				stored = f.stored
			}

			dup, err := new_design(
				app.designs,
				app.page,
				f.name,
				f.x + frame_width(frame_key(f.id)) + 40,
				f.y,
				doc = f.doc,
				stored = stored,
			)
			if err != "" {
				toast(err)
				continue
			}

			tx_made(dup.id)
			append(&picked, frame_key(dup.id))
			continue
		}

		for id in g.nodes {
			doc, copied, err := d.duplicate(f.doc, id, nil)
			if !edited(f, doc, err) do break

			// A copy placed by coordinates lands beside the original, not on it.
			if n := node_of(f, copied.id); n != nil && d.base_of(n).absolute {
				b := d.base_of(n)
				styles := make(d.Styles)
				if v, ok := b.x.?; ok do styles["left"] = d.css_px(v + 10)
				if v, ok := b.y.?; ok do styles["top"] = d.css_px(v + 10)

				if len(styles) > 0 {
					moved, _, merr := d.update_styles(f.doc, {copied.id}, styles)
					edited(f, moved, merr)
				}
			}

			append(&picked, strings.clone(copied.id, frame_alloc()))
		}
	}

	tx_commit()
	select_only(..picked[:])
}

frame_width :: proc(key: string) -> f64 {
	if b, ok := r.node_world_rect(key); ok do return b[2]
	return 400
}

// A new empty frame at a world rect.
create_frame :: proc(x, y, w, h: f64, name := "Frame") -> i64 {
	tx_begin()
	id: i64
	{
		context.allocator = design_alloc()
		f, err := new_design(
			app.designs,
			app.page,
			name,
			math.round(x),
			math.round(y),
			{"width" = d.css_px(math.round(w)), "height" = d.css_px(math.round(h))},
		)
		if err != "" do toast(err)
		else do id = f.id
	}

	if id != 0 do tx_made(id)
	tx_commit()
	if id != 0 do select_only(frame_key(id))

	return id
}

// Adds a layer, absolutely positioned at world (x, y), to frame fid; returns its id.
add_layer :: proc(fid: i64, x, y: f64, tag, name, style, content: string) -> string {
	tx_begin()
	id: string

	if f := editing(fid); f != nil {
		context.allocator = design_alloc()
		html := strings.clone(
			tprintf(
				`<%s data-name="%s" style="position: absolute; left: %s; top: %s; %s">%s</%s>`,
				tag,
				name,
				d.css_px(math.round(x - f.x)),
				d.css_px(math.round(y - f.y)),
				style,
				content,
				tag,
			),
		)

		doc, res, err := d.insert_html(f.doc, d.Into{parent_id = f.doc.root.id}, html, &app.designs.lib)
		if edited(f, doc, err) && len(res.ids) > 0 do id = strings.clone(res.ids[0], frame_alloc())
	}

	tx_commit()
	if id != "" do select_only(id)

	return id
}

// What text editing leaves: the node's text, and its spans when it has runs in several formats.
commit_text_edit :: proc() {
	te := &r.st.te
	if !te.active do return

	id := string(te.id[:])
	n := r.text_edit_state()

	// ed.out is the renderer's scratch buffer; the document keeps the text, so it gets a copy.
	state := strings.clone(string(r.st.ed.out[:n]), design_alloc())
	head, _, content := strings.partition(state, "\n")
	if len(head) == len(state) do return

	f := find_design(app.designs, frame_of_node(id))
	if f == nil || !read_design(app.designs, f) do return

	t, is_text := node_of(f, id).(^d.Text)
	if !is_text do return

	was := d.plain_text(t)
	if was == content do return

	// Runs are "end\tformat" with formats indexing the spans as they were.
	spans := make([dynamic]d.Span, frame_alloc())
	if len(t.spans) > 0 {
		from := 0
		for part in strings.split(head, ",", frame_alloc()) {
			end_s, _, format_s := strings.partition(part, "\t")
			end, _ := strconv.parse_int(end_s)
			format, _ := strconv.parse_int(format_s)
			end = clamp(end, from, len(content))
			if end == from do continue
			sp := t.spans[clamp(format, 0, len(t.spans) - 1)]
			sp.text = content[from:end]
			append(&spans, sp)
			from = end
		}
	}

	tx_begin()
	if editing(f.id) != nil {
		context.allocator = design_alloc()
		doc, err := d.edit_text(f.doc, id, was, content, spans[:], len(t.spans) > 0)
		edited(f, doc, err)
	}

	tx_commit()
}
