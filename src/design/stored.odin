package design

import "core:fmt"
import "core:strings"

// The stored form of a frame: the HTML get_html writes for its root, pinned, which carries the
// tree with its ids, its instances' props and what goes in their slots.

Stored_Frame :: struct {
	html:    string,
	next_id: int,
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

	return Stored_Frame{html = html, next_id = doc.next_id}, ""
}

stored_with_file_id :: proc(s: Stored_Frame, file_id: i64) -> (Stored_Frame, string) {
	if file_id <= 0 do return {}, fmt.aprintf("%s: file id %d", ERR_INVALID_NODE_ID, file_id)
	return Stored_Frame{html = move_ids(s.html, file_id), next_id = s.next_id}, ""
}

// load_stored is a stored frame read back, its component tags resolved by lib.
load_stored :: proc(s: Stored_Frame, lib: ^Library) -> (Document, string) {
	doc, _, err := load_source(s.html, s.next_id, lib)
	return doc, err
}

frame_card :: proc(head: string) -> (w, h: f64, background: string) {
	w, h = DEFAULT_FRAME_W, DEFAULT_FRAME_H
	start := strings.index_byte(head, '<')
	if start < 0 do return
	end := tag_close(head, start + 1)
	if end < 0 do return
	tag := head[start:end + 1]

	side :: proc(raw: string, fallback: f64) -> f64 {
		v, ok := css_number(strings.trim_suffix(strings.trim_space(raw), "px"))
		return ok && v >= 1 && v <= MAX_FRAME_SIDE ? v : fallback
	}

	if raw, ok := tag_value(tag, "data-width"); ok do w = side(raw, w)
	if raw, ok := tag_value(tag, "data-height"); ok do h = side(raw, h)

	style, _ := tag_value(tag, "style")
	for decl in parse_style_attr(style) {
		switch decl.prop {
		case "width":
			w = side(decl.value, w)
		case "height":
			h = side(decl.value, h)
		case "background", "background-color":
			background = decl.value
		}
	}
	return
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

// keep_ids lets every element in el keep the id it is written with.
keep_ids :: proc(p: ^Doc_Parser, el: ^Html_Node) {
	for c := el.first_child; c != nil; c = c.next_sibling {
		if c.type != .Element do continue
		if id, ok := html_attr(c, "id"); ok {
			p.reusable[id] = true
			if _, n, err := parse_node_id(id); err == "" do p.doc.next_id = max(p.doc.next_id, n + 1)
		}
		keep_ids(p, c)
	}
}
