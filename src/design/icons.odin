package design

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sync"

// Lucide icons (https://lucide.dev, ISC) by name, as the lucide script writes them:
// <i data-lucide="arrow-right"></i>. Each becomes an svg drawn in currentColor, 24 px unless
// sized; stroke-width and size attributes work as in lucide.

@(private = "file")
LUCIDE_DATA :: #load("../../assets/icons/lucide.tsv", string)

@(private = "file")
lucide: struct {
	once:  sync.Once,
	icons: map[string]string,
}

lucide_icon :: proc(name: string) -> (string, bool) {
	// Built once for the whole process, so never on the first caller's allocator (a parse arena).
	sync.once_do(&lucide.once, proc() {
		lucide.icons = make(map[string]string, 4096, runtime.heap_allocator())
		data := LUCIDE_DATA
		for line in strings.split_lines_iterator(&data) {
			name, tab, inner := strings.partition(line, "\t")
			if tab != "" do lucide.icons[name] = inner
		}
	})

	return lucide.icons[name]
}

// expand_icons turns each element with data-lucide into the icon's svg, keeping its attributes.
expand_icons :: proc(nodes: []^Html_Node) {
	for node in nodes {
		expand_icon(node)
	}
}

@(private = "file")
expand_icon :: proc(el: ^Html_Node) {
	if el.type != .Element do return

	for child := el.first_child; child != nil; child = child.next_sibling {
		expand_icon(child)
	}

	name, has_icon := html_attr(el, "data-lucide")
	if !has_icon do return

	name = strings.to_lower(strings.trim_space(name))
	inner, found := lucide_icon(name)
	if !found do return

	stroke_width := "2"
	if width, ok := html_attr(el, "stroke-width"); ok do stroke_width = width
	size := "24"
	if attr_size, ok := html_attr(el, "size"); ok do size = attr_size

	markup := fmt.tprintf(
		`<svg viewBox="0 0 24 24" width="%s" height="%s" fill="none" stroke="currentColor" stroke-width="%s" stroke-linecap="round" stroke-linejoin="round">%s</svg>`,
		size,
		size,
		stroke_width,
		inner,
	)
	parsed, err := html_parse_fragment(markup)
	if err != "" || len(parsed) != 1 do return

	svg := parsed[0]
	for svg_attr in svg.attrs {
		if _, has := html_attr(el, svg_attr.key); !has do append(&el.attrs, svg_attr)
	}
	if _, named := html_attr(el, "data-name"); !named {
		append(&el.attrs, Html_Attr{key = "data-name", value = name})
	}

	el.data = "svg"
	el.namespace = svg.namespace
	el.svg_inner = svg.svg_inner
	el.first_child = nil
	el.last_child = nil
	for child := svg.first_child; child != nil; {
		next := child.next_sibling
		child.prev_sibling = nil
		child.next_sibling = nil
		at_clear(child)
		html_append_child(el, child)
		child = next
	}
}

// at_clear forgets where an icon's elements are: that's in the icon's own markup, not in the source.
@(private = "file")
at_clear :: proc(el: ^Html_Node) {
	el.at = {}
	for child := el.first_child; child != nil; child = child.next_sibling {
		at_clear(child)
	}
}
