package design

import "core:fmt"
import "core:strconv"
import "core:strings"

// The stored form of a frame: the HTML get_html writes for its root, pinned, which carries the
// default tree with its ids, its instances' props and what goes in their slots; and rows for
// its states, which HTML has no form for.

Stored_Frame :: struct {
	html:    string,
	next_id: int,
	// states are the frame's state names, in order.
	states:  [dynamic]string,
	// changes are what each state changes, owner its name.
	changes: [dynamic]Change_Row,
}

// Change_Row is one thing a Change sets on layer. kind is css (key the property), text, markup,
// src, hidden (value "true" or "false"), state, prop (key the prop) or child (key the index).
Change_Row :: struct {
	owner, layer, kind, key, value: string,
}

// store_frame is doc as stored; lib writes its instances by their component's tag.
store_frame :: proc(doc: Document, lib: ^Library) -> (Stored_Frame, string) {
	if err := validate(doc); err != "" do return {}, err
	html := doc.source
	if html == "" {
		err: string
		html, err = write_html(doc, doc.root.id, lib, true)
		if err != "" do return {}, err
	} else {
		s := doc.root.at
		tag := html[s.start:s.open_end]
		if name, _ := tag_value(tag, "data-name"); name != escape_attr(doc.root.name) {
			html = splice(html, s.start, s.open_end, tag_set(tag, "data-name", escape_attr(doc.root.name)))
		}
	}

	out := Stored_Frame {
		html    = html,
		next_id = doc.next_id,
	}

	for st in doc.states {
		append(&out.states, st.name)
		for layer in sorted_keys(st.changes) do change_rows(&out.changes, st.name, layer, st.changes[layer])
	}

	return out, ""
}

change_rows :: proc(rows: ^[dynamic]Change_Row, owner, layer: string, c: Change) {
	row :: proc(rows: ^[dynamic]Change_Row, owner, layer, kind, key, value: string) {
		append(rows, Change_Row{owner, layer, kind, key, value})
	}

	for k in sorted_keys(c.css) do row(rows, owner, layer, "css", k, c.css[k])
	if v, ok := c.text.?; ok do row(rows, owner, layer, "text", "", v)
	if v, ok := c.markup.?; ok do row(rows, owner, layer, "markup", "", v)
	if v, ok := c.src.?; ok do row(rows, owner, layer, "src", "", v)
	if v, ok := c.hidden.?; ok do row(rows, owner, layer, "hidden", "", v ? "true" : "false")
	if v, ok := c.state.?; ok do row(rows, owner, layer, "state", "", v)
	for k in sorted_keys(c.props) do row(rows, owner, layer, "prop", k, c.props[k])
	for id, i in c.children do row(rows, owner, layer, "child", fmt.aprintf("%d", i), id)
}

// changes_of gathers the rows of owner back into changes by layer. Children come in the order
// of their key.
changes_of :: proc(rows: []Change_Row, owner: string) -> (map[string]Change, string) {
	out: map[string]Change
	for r in rows {
		if r.owner != owner do continue
		c := out[r.layer]

		switch r.kind {
		case "css":
			c.css[r.key] = r.value
		case "text":
			c.text = r.value
		case "markup":
			c.markup = r.value
		case "src":
			c.src = r.value
		case "hidden":
			c.hidden = r.value == "true"
		case "state":
			c.state = r.value
		case "prop":
			c.props[r.key] = r.value

		case "child":
			i, ok := strconv.parse_int(r.key, 10)
			if !ok || i < 0 || i >= MAX_NODES do return nil, fmt.aprintf("%s: child %q of %q", ERR_INVALID, r.key, r.layer)
			for len(c.children) <= i do append(&c.children, "")
			c.children[i] = r.value

		case:
			return nil, fmt.aprintf("%s: unknown change %q on %q", ERR_INVALID, r.kind, r.layer)
		}

		out[r.layer] = c
	}

	for layer, c in out {
		for id in c.children do if id == "" do return nil, fmt.aprintf("%s: the children of %q skip an index", ERR_INVALID, layer)
	}

	return out, ""
}

stored_with_file_id :: proc(s: Stored_Frame, file_id: i64) -> (Stored_Frame, string) {
	if file_id <= 0 do return {}, fmt.aprintf("%s: file id %d", ERR_INVALID_NODE_ID, file_id)
	file := fmt.aprintf("%d", file_id)

	moved :: proc(id, file: string) -> (string, bool) {
		_, n, err := parse_node_id(id)
		if err != "" do return id, false
		return strings.concatenate({file, "-", fmt.aprintf("%d", n)}), true
	}

	out := Stored_Frame {
		html    = map_id_attrs(s.html, Id_Map{file = file_id}),
		next_id = s.next_id,
		states  = make([dynamic]string, len(s.states)),
		changes = make([dynamic]Change_Row, len(s.changes)),
	}
	for name, k in s.states do out.states[k] = strings.clone(name)

	for row, k in s.changes {
		layer, _ := moved(row.layer, file)
		value := row.value
		if row.kind == "child" do value, _ = moved(row.value, file)
		out.changes[k] = {strings.clone(row.owner), strings.clone(layer), strings.clone(row.kind), strings.clone(row.key), strings.clone(value)}
	}

	return out, ""
}

// load_stored is a stored frame read back, its component tags resolved by lib.
load_stored :: proc(s: Stored_Frame, lib: ^Library) -> (Document, string) {
	states: [dynamic]State
	for name in s.states {
		changes, cerr := changes_of(s.changes[:], name)
		if cerr != "" do return {}, cerr
		append(&states, State{name = name, changes = changes})
	}
	doc, _, err := load_source(s.html, s.next_id, states, lib)
	return doc, err
}

card_side :: proc(el: ^Html_Node, attr: string, fallback: f64) -> f64 {
	raw, _ := html_attr(el, attr)
	if v, ok := css_number(raw); ok && v >= 1 && v <= MAX_FRAME_SIDE do return v
	return fallback
}

decls_of_attr :: proc(el: ^Html_Node) -> [dynamic]Decl {
	style, _ := html_attr(el, "style")
	return parse_style_attr(style)
}

// keep_ids lets every element in el keep the ids it is written with.
keep_ids :: proc(p: ^Doc_Parser, el: ^Html_Node) {
	keep :: proc(p: ^Doc_Parser, el: ^Html_Node, attr: string) {
		value, ok := html_attr(el, attr)
		if !ok do return
		for id in strings.fields(value) {
			p.reusable[id] = true
			if _, n, err := parse_node_id(id); err == "" do p.doc.next_id = max(p.doc.next_id, n + 1)
		}
	}

	keep(p, el, "data-text-id")
	keep(p, el, "data-slot-ids")
	for c := el.first_child; c != nil; c = c.next_sibling {
		if c.type != .Element do continue
		keep(p, c, "id")
		keep_ids(p, c)
	}
}
