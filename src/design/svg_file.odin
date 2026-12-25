package design

import "core:strings"

// An svg file drawn as an image, unlike an <svg> in a page, keeps its own stylesheet and filters:
// nothing outside reaches into it. resvg draws them as a browser does.

@(private = "file")
SVG_FILE_DROPPED := []string {
	"script",
	"title",
	"desc",
	"metadata",
	"foreignObject",
	"image",
	"feImage",
}

is_svg_file :: proc(bytes: []u8) -> bool {
	_, ok := svg_file_root(bytes)
	return ok
}

// svg_file_root is an svg file from its <svg> on, past an XML declaration, a doctype and comments.
@(private = "file")
svg_file_root :: proc(bytes: []u8) -> (string, bool) {
	start := strings.trim_prefix(string(bytes), "\ufeff")
	start = strings.trim_left_space(start)

	for strings.has_prefix(start, "<?") || strings.has_prefix(start, "<!") {
		close := ">"
		if strings.has_prefix(start, "<!--") do close = "-->"
		end := strings.index(start, close)
		if end < 0 do return "", false

		start = strings.trim_left_space(start[end + len(close):])
	}

	return start, strings.has_prefix(start, "<svg")
}

// svg_file_markup is an svg file as the renderer draws it: without what it can't draw or would load
// from elsewhere, and with its size on the root.
svg_file_markup :: proc(bytes: []u8) -> (markup: string, size: Dimensions, ok: bool) {
	source := svg_file_root(bytes) or_return
	nodes, err := html_parse_fragment(source)
	if err != "" || len(nodes) == 0 || nodes[0].data != "svg" do return "", {}, false

	root := svg_file_copy(nodes[0])
	size = svg_natural(root)
	set_attr(&root.attrs, "xmlns", "http://www.w3.org/2000/svg")
	set_attr(&root.attrs, "width", css_format_number(size.w))
	set_attr(&root.attrs, "height", css_format_number(size.h))
	if _, has_view := html_attr(root, "viewBox"); !has_view {
		view := []string{"0 0", css_format_number(size.w), css_format_number(size.h)}
		set_attr(&root.attrs, "viewBox", strings.join(view, " "))
	}

	builder := strings.builder_make()
	if html_render(&builder, root) != "" do return "", {}, false

	return strings.to_string(builder), size, true
}

@(private = "file")
svg_file_copy :: proc(node: ^Html_Node) -> ^Html_Node {
	copy := new(Html_Node)
	copy.type = node.type
	copy.data = node.data
	copy.namespace = node.namespace

	// SVG2 gives href precedence even when we discard its external URL.
	_, plain := html_attr(node, "href")
	written := false
	for attr in node.attrs {
		attr := attr
		if attr.key == "href" || attr.key == "xlink:href" {
			if written || (plain && (attr.namespace != "" || attr.key != "href")) do continue
			if !strings.has_prefix(strings.trim_space(attr.value), "#") do continue
			written = true

			attr.key = "href"
			attr.namespace = ""
		}
		if attr.namespace != "" || strings.contains(attr.key, ":") do continue

		append(&copy.attrs, attr)
	}

	for child := node.first_child; child != nil; child = child.next_sibling {
		if child.type != .Element && child.type != .Text do continue
		if strings.contains(child.data, ":") && child.type == .Element do continue

		dropped := false
		for name in SVG_FILE_DROPPED {
			dropped ||= child.type == .Element && child.data == name
		}
		if !dropped do html_append_child(copy, svg_file_copy(child))
	}

	return copy
}
