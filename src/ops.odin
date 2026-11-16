package designobo

import "core:fmt"
import "core:math"
import "core:mem/virtual"
import "core:strconv"
import "core:strings"
import r "render"

// The edits the canvas and panels make, each as one undoable change.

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

move_frames_by :: proc(ids: []string, dx, dy: f64) {
	if dx == 0 && dy == 0 do return
	tx_begin()
	for id in ids {
		fid := frame_of_node(id)
		i := frame_index(fid)
		if i < 0 do continue
		tx_touch(fid)
		app.frames[i].x = f64(i64(app.frames[i].x + dx))
		app.frames[i].y = f64(i64(app.frames[i].y + dy))
	}
	tx_commit()
}

Offset :: struct {
	nodes:  []string,
	dx, dy: f64,
}

// Absolutely positioned layers moved by an offset, as they were dragged.
move_nodes_by :: proc(ids: []string, dx, dy: f64) {
	tx_begin()
	for g in group_by_frame(ids) {
		o := Offset{g.nodes[:], dx, dy}
		edit_doc(g.frame, proc(root: ^Json_Object, data: rawptr) -> bool {
			o := (^Offset)(data)
			for id in o.nodes {
				n, _, _ := doc_node(root, id)
				if n == nil || n == root do continue
				shift :: proc(n: ^Json_Object, key, far: string, d: f64) {
					if v, ok := json_num(n, key); ok {
						json_set(n, key, json_number(v + d))
					} else if v, ok := json_num(n, far); ok {
						json_set(n, far, json_number(v - d))
					} else {
						json_set(n, key, json_number(d))
					}
				}
				shift(n, "x", "right", o.dx)
				shift(n, "y", "bottom", o.dy)
			}
			return true
		}, &o)
	}
	tx_commit()
}

Into :: struct {
	nodes:  []string,
	parent: string,
	index:  int,
}

// Layers moved among a box's children at index, counted without them, as dropped.
move_nodes_into :: proc(ids: []string, parent: string, index: int) {
	fid := frame_of_node(parent)
	if fid == 0 do return
	tx_begin()
	o := Into{ids, parent, index}
	edit_doc(fid, proc(root: ^Json_Object, data: rawptr) -> bool {
		o := (^Into)(data)
		target, _, _ := doc_node(root, o.parent)
		if target == nil do return false
		moved := make([dynamic]Json, frame_alloc())
		for id in o.nodes {
			n, p, i := doc_node(root, id)
			if n == nil || p == nil do continue
			kids := json_children(p)
			ordered_remove(&kids.items, i)
			append(&moved, n)
		}
		kids := json_children(target)
		if kids == nil {
			kids = new(Json_Array)
			json_set(target, "children", kids)
		}
		at := clamp(o.index, 0, len(kids.items))
		for m, k in moved do inject_at(&kids.items, at + k, m)
		return true
	}, &o)
	tx_commit()
}

// Saves the size (and place, if absolute) the renderer's copy of a layer has after a resize.
commit_node_box :: proc(id: string, edges: r.Snap_Edges) {
	ref, ok := r.st.node_ids[id]
	if !ok do return
	fr := &r.st.frames[ref.frame]
	n := fr.nodes[ref.node]
	Box :: struct {
		id:     string,
		n:      r.Node,
		edges:  r.Snap_Edges,
	}
	b := Box{id, n, edges}
	tx_begin()
	edit_doc(frame_of_node(id), proc(root: ^Json_Object, data: rawptr) -> bool {
		b := (^Box)(data)
		o, _, _ := doc_node(root, b.id)
		if o == nil do return false
		if .Left in b.edges || .Right in b.edges {
			json_set(o, "w", json_number(f64(b.n.w)))
			if b.n.absolute {
				json_set(o, "x", json_number(f64(b.n.x)))
				json_remove(o, "right")
			}
		}
		if .Top in b.edges || .Bottom in b.edges {
			json_set(o, "h", json_number(f64(b.n.h)))
			if b.n.absolute {
				json_set(o, "y", json_number(f64(b.n.y)))
				json_remove(o, "bottom")
			}
		}
		return true
	}, &b)
	tx_commit()
}

Frame_Box :: struct {
	w, h: f64,
}

// A frame resized: its place on the canvas and its root's size.
commit_frame_box :: proc(fid: i64, x, y, w, h: f64) {
	i := frame_index(fid)
	if i < 0 do return
	tx_begin()
	tx_touch(fid)
	app.frames[i].x, app.frames[i].y = x, y
	b := Frame_Box{w, h}
	edit_doc(fid, proc(root: ^Json_Object, data: rawptr) -> bool {
		b := (^Frame_Box)(data)
		json_set(root, "w", json_number(b.w))
		json_set(root, "h", json_number(b.h))
		return true
	}, &b)
	tx_commit()
}

delete_selection :: proc() {
	if len(app.selection) == 0 do return
	tx_begin()
	for &g in group_by_frame(app.selection[:]) {
		whole := false
		for id in g.nodes do if is_root(id) do whole = true
		if whole {
			tx_touch(g.frame)
			i := frame_index(g.frame)
			delete(app.frames[i].name)
			delete(app.frames[i].doc)
			ordered_remove(&app.frames, i)
			continue
		}
		edit_doc(g.frame, proc(root: ^Json_Object, data: rawptr) -> bool {
			nodes := (^[dynamic]string)(data)
			for id in nodes {
				_, p, i := doc_node(root, id)
				if p == nil do continue
				ordered_remove(&json_children(p).items, i)
			}
			return true
		}, &g.nodes)
	}
	clear_selection()
	tx_commit()
}

Set_Prop :: struct {
	node:  string,
	key:   string,
	value: Json, // nil removes it
}

set_prop :: proc(node, key: string, value: Json) {
	fid := frame_of_node(node)
	if fid == 0 do return
	tx_begin()
	p := Set_Prop{node, key, value}
	edit_doc(fid, proc(root: ^Json_Object, data: rawptr) -> bool {
		p := (^Set_Prop)(data)
		o, _, _ := doc_node(root, p.node)
		if o == nil do return false
		if p.value == nil do json_remove(o, p.key)
		else do json_set(o, p.key, json_clone(p.value))
		return true
	}, &p)
	tx_commit()
}

rename_node :: proc(node, name: string) {
	if is_root(node) {
		fid := frame_of_node(node)
		i := frame_index(fid)
		if i < 0 do return
		tx_begin()
		tx_touch(fid)
		delete(app.frames[i].name)
		app.frames[i].name = strings.clone(name)
		tx_commit()
		return
	}
	set_prop(node, "name", strings.clone(name, frame_alloc()))
}

// Duplicates the selection beside itself: frames to the right, layers just after themselves.
duplicate_selection :: proc() {
	if len(app.selection) == 0 do return
	end_text_edit()
	tx_begin()
	picked := make([dynamic]string, frame_alloc())
	for g in group_by_frame(app.selection[:]) {
		whole := false
		for id in g.nodes do if is_root(id) do whole = true
		if whole {
			i := frame_index(g.frame)
			f := app.frames[i]
			w := frame_width(frame_key(f.id))
			id := insert_frame(app.page, f.name, f.x + w + 40, f.y, "{}")
			tx_touch(id)
			append(&app.frames, Frame_Row{id, strings.clone(f.name), f.x + w + 40, f.y, renumber_doc(f.doc, id)})
			append(&picked, frame_key(id))
			continue
		}
		Dup :: struct {
			fid:   i64,
			nodes: []string,
			out:   ^[dynamic]string,
		}
		d := Dup{g.frame, g.nodes[:], &picked}
		edit_doc(g.frame, proc(root: ^Json_Object, data: rawptr) -> bool {
			d := (^Dup)(data)
			for id in d.nodes {
				n, p, i := doc_node(root, id)
				if p == nil do continue
				c := json_clone(n).(^Json_Object)
				renumber(c, root, d.fid)
				if abs, _ := json_get(c, "absolute"); abs == Json(true) {
					if x, ok := json_num(c, "x"); ok do json_set(c, "x", json_number(x + 10))
					if y, ok := json_num(c, "y"); ok do json_set(c, "y", json_number(y + 10))
				}
				inject_at(&json_children(p).items, i + 1, c)
				append(d.out, strings.clone(json_str(c, "id"), frame_alloc()))
			}
			return true
		}, &d)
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
	id := insert_frame(app.page, name, x, y, "{}")
	doc := fmt.aprintf(`{{"id":"%d-0","name":"%s","w":%d,"h":%d,"fill":"#ffffff","clip":true,"nextId":1}}`, id, name, i64(w), i64(h))
	tx_touch(id)
	append(&app.frames, Frame_Row{id, strings.clone(name), f64(i64(x)), f64(i64(y)), doc})
	tx_commit()
	select_only(frame_key(id))
	return id
}

New_Layer :: struct {
	fid:  i64,
	json: string,
	x, y: f64,
	id:   string,
}

// Adds a layer (JSON without id or place), absolutely positioned at world (x, y), to the frame
// there; returns its id.
add_layer :: proc(fid: i64, x, y: f64, json: string) -> string {
	i := frame_index(fid)
	if i < 0 do return ""
	f := app.frames[i]
	l := New_Layer {
		fid  = fid,
		json = json,
		x    = math.round(x - f.x),
		y    = math.round(y - f.y),
	}
	tx_begin()
	edit_doc(fid, proc(root: ^Json_Object, data: rawptr) -> bool {
		l := (^New_Layer)(data)
		v, ok := json_parse(l.json)
		if !ok do return false
		o := v.(^Json_Object)
		json_set(o, "id", next_node_id(root, l.fid))
		json_set(o, "x", json_number(l.x))
		json_set(o, "y", json_number(l.y))
		kids := json_children(root)
		if kids == nil {
			kids = new(Json_Array)
			json_set(root, "children", kids)
		}
		append(&kids.items, o)
		l.id = strings.clone(json_str(o, "id"), frame_alloc())
		return true
	}, &l)
	tx_commit()
	select_only(l.id)
	return l.id
}

// What text editing leaves: the node's text, and its spans when it has runs in several formats.
commit_text_edit :: proc() {
	te := &r.st.te
	if !te.active do return
	id := string(te.id[:])
	n := r.text_edit_state()
	state := string(r.st.ed.out[:n])
	nl := strings.index_byte(state, '\n')
	if nl < 0 do return
	Text_Change :: struct {
		id:   string,
		head: string,
		text: string,
	}
	c := Text_Change{id, strings.clone(state[:nl], frame_alloc()), strings.clone(state[nl + 1:], frame_alloc())}
	fid := frame_of_node(id)
	if fid == 0 do return
	tx_begin()
	edit_doc(fid, proc(root: ^Json_Object, data: rawptr) -> bool {
		c := (^Text_Change)(data)
		o, _, _ := doc_node(root, c.id)
		if o == nil do return false
		spans_v, has_spans := json_get(o, "spans")
		spans, _ := spans_v.(^Json_Array)
		plain := !has_spans || spans == nil || len(spans.items) == 0
		old := plain ? json_str(o, "text") : spans_text(o)
		if old == c.text do return false
		// A layer named after its text, as new and imported ones are, keeps following it.
		if name := json_str(o, "name"); name == old || name == "Text" || name == "" {
			cut := min(len(c.text), 80)
			for cut < len(c.text) && cut > 0 && c.text[cut] & 0xC0 == 0x80 do cut -= 1
			json_set(o, "name", strings.clone(c.text[:cut]))
		}
		if plain {
			json_set(o, "text", c.text)
			json_remove(o, "source")
			return true
		}
		// Runs are "end\tformat" with formats indexing the spans as they were.
		out := new(Json_Array)
		from := 0
		for part in strings.split(c.head, ",", frame_alloc()) {
			tab := strings.index_byte(part, '\t')
			if tab < 0 do continue
			end, _ := strconv.parse_int(part[:tab])
			format, _ := strconv.parse_int(part[tab + 1:])
			end = clamp(end, from, len(c.text))
			if end == from do continue
			format = clamp(format, 0, len(spans.items) - 1)
			sp := json_clone(spans.items[format]).(^Json_Object)
			json_set(sp, "text", strings.clone(c.text[from:end]))
			append(&out.items, sp)
			from = end
		}
		json_set(o, "spans", out)
		return true
	}, &c)
	tx_commit()
}

// A copy of a frame's document whose layers all have ids of the new frame.
renumber_doc :: proc(doc: string, fid: i64) -> string {
	arena := edit_alloc()
	defer virtual.arena_destroy(&arena)
	out: string
	{
		context.allocator = virtual.arena_allocator(&arena)
		v, ok := json_parse(doc)
		root, _ := v.(^Json_Object)
		if !ok || root == nil do return strings.clone(doc, r.st.alloc)
		json_set(root, "nextId", json_number(1))
		renumber(root, root, fid)
		out = json_string_of(root)
	}
	return strings.clone(out)
}
