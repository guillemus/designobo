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
	if err := validate(doc); err != "" {
		return {}, err
	}

	html := doc.source
	if html == "" {
		err: string
		html, err = write_html(doc, doc.root.id, lib, true)
		if err != "" {
			return {}, err
		}
	} else {
		root_span := doc.root.at
		root_tag := html[root_span.start:root_span.open_end]
		escaped_name := escape_attr(doc.root.name)
		if stored_name, _ := tag_value(root_tag, "data-name"); stored_name != escaped_name {
			renamed_tag := tag_set(root_tag, "data-name", escaped_name)
			html = splice(html, root_span.start, root_span.open_end, renamed_tag)
		}
	}
	if len(html) > MAX_HTML_BYTES {
		return {}, limit_error("the frame's HTML would be %d KiB, over the limit of %d KiB", len(html) >> 10, MAX_HTML_BYTES >> 10)
	}

	stored := Stored_Frame {
		html    = html,
		next_id = doc.next_id,
	}
	return stored, ""
}

stored_with_file_id :: proc(stored: Stored_Frame, file_id: i64) -> (Stored_Frame, string) {
	if file_id <= 0 {
		return {}, fmt.aprintf("%s: file id %d", ERR_INVALID_NODE_ID, file_id)
	}

	moved := Stored_Frame {
		html    = move_ids(stored.html, file_id),
		next_id = stored.next_id,
	}
	return moved, ""
}

// load_stored is a stored frame read back, its component tags resolved by lib.
load_stored :: proc(stored: Stored_Frame, lib: ^Library) -> (Document, string) {
	doc, _, err := load_source(stored.html, stored.next_id, lib)
	return doc, err
}

frame_card :: proc(head: string) -> (f64, f64, string) {
	width: f64 = DEFAULT_FRAME_W
	height: f64 = DEFAULT_FRAME_H
	background: string

	start := strings.index_byte(head, '<')
	if start < 0 {
		return width, height, background
	}

	end := tag_close(head, start + 1)
	if end < 0 {
		return width, height, background
	}

	tag := head[start:end + 1]

	parse_side :: proc(raw: string, fallback: f64) -> f64 {
		number := strings.trim_suffix(strings.trim_space(raw), "px")
		side, ok := css_number(number)
		if ok && side >= 1 && side <= MAX_FRAME_SIDE {
			return side
		}
		return fallback
	}

	if raw, ok := tag_value(tag, "data-width"); ok {
		width = parse_side(raw, width)
	}
	if raw, ok := tag_value(tag, "data-height"); ok {
		height = parse_side(raw, height)
	}

	style, _ := tag_value(tag, "style")
	for decl in parse_style_attr(style) {
		switch decl.prop {
		case "width":
			width = parse_side(decl.value, width)
		case "height":
			height = parse_side(decl.value, height)
		case "background", "background-color":
			background = decl.value
		}
	}

	return width, height, background
}

card_side :: proc(el: ^Html_Node, attr: string, fallback: f64) -> f64 {
	raw, _ := html_attr(el, attr)
	side, ok := css_number(raw)
	if ok && side >= 1 && side <= MAX_FRAME_SIDE {
		return side
	}
	return fallback
}

decls_of_attr :: proc(el: ^Html_Node) -> [dynamic]Decl {
	style, _ := html_attr(el, "style")
	return parse_style_attr(style)
}

// keep_ids lets every element in el keep the id it is written with.
keep_ids :: proc(parser: ^Document_Parser, el: ^Html_Node) {
	for child := el.first_child; child != nil; child = child.next_sibling {
		if child.type != .Element {
			continue
		}

		if id, ok := html_attr(child, "id"); ok {
			parser.reusable[id] = true
			if _, node_number, err := parse_node_id(id); err == "" {
				parser.doc.next_id = max(parser.doc.next_id, node_number + 1)
			}
		}

		keep_ids(parser, child)
	}
}
