#+feature dynamic-literals
package design

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

// Document_Parser turns one HTML fragment into nodes of doc, numbering them from doc's counter.
Document_Parser :: struct {
	doc:            ^Document,
	warnings:       ^Warnings,
	// reusable are ids of the nodes being replaced: an element that names one keeps it.
	reusable:       map[string]bool,
	// names are the layer names of reusable nodes, kept when an element gives none.
	names:          map[string]string,
	// derived are the reusable texts whose name was made from their old text, so they are named
	// again after their new one.
	derived:        map[string]bool,
	// named are the data-name each kept node's element must have, "" for none.
	named:          map[string]string,
	used:           map[string]bool,
	existing:       map[string]bool,
	viewport:       Dimensions,
	// budget is how many nodes may still be added, depth the depth of the insertion parent.
	budget:         int,
	depth:          int,
	err:            string,
	// styles caches the declarations of each element's style attribute.
	styles:         map[^Html_Node][]Decl,
	lists:          map[^Html_Node]List_Count,
	// holder is the id of the node whose content is being read: a text alone in it is its
	// inner node "text".
	holder:         string,
	// containing is what the children of the nearest positioned ancestor resolve against;
	// hoisted are absolute elements below it whose parent has no position, which CSS places
	// against that ancestor.
	containing:     Parent_Context,
	hoisted:        [dynamic]Node,
	// lib resolves component tags; without it they are unknown.
	lib:            ^Library,
	// old_instances are the instances being replaced, whose overrides an element that names one
	// keeps.
	old_instances:  map[string]^Instance,
	// by_name are the reusable nodes by data-name, and written counts the names elements without
	// an id give: an element whose name only one old and one new node have keeps the old id, so
	// overrides and settings that point at it survive a rewrite that drops ids.
	by_name:        map[string][dynamic]Node,
	written:        map[string]int,
	// stored reads a frame as the database keeps it: absolute boxes stay where they are written,
	// and what its instances say is kept even when their components no longer take it (a prop or
	// slot gone, or the component itself), as it was valid when written.
	stored:         bool,
	// component_root is the element of a component being read where an instance places it.
	component_root: ^Html_Node,
}

// decls_of is the parsed style attribute of el; callers must not modify it.
decls_of :: proc(parser: ^Document_Parser, el: ^Html_Node) -> []Decl {
	if cached, ok := parser.styles[el]; ok {
		return cached
	}

	style, _ := html_attr(el, "style")
	if el.data != "ol" && el.data != "li" {
		decls := style_attr_decls(style)
		parser.styles[el] = decls
		return decls
	}

	decls := parse_style_attr(style)
	// The type attribute of a list is a hint the style attribute overrides.
	if el.data == "ol" || el.data == "li" {
		if type, ok := html_attr(el, "type"); ok {
			if list_style, known := list_type(strings.trim_space(type)); known {
				inject_at(&decls, 0, Decl{"list-style-type", list_style})
			}
		}
	}
	parser.styles[el] = decls[:]

	return decls[:]
}

new_parser :: proc(
	doc: ^Document,
	tree: ^Tree,
	warnings: ^Warnings,
	removed: int,
	parent_depth: int,
) -> ^Document_Parser {
	parser := new(Document_Parser)
	parser.doc = doc
	parser.warnings = warnings

	heap := runtime.heap_allocator()
	parser.existing = make(map[string]bool, len(tree.nodes), heap)
	parser.reusable = make(map[string]bool, allocator = heap)
	parser.used = make(map[string]bool, allocator = heap)
	parser.styles = make(map[^Html_Node][]Decl, allocator = heap)
	parser.lists = make(map[^Html_Node]List_Count, allocator = heap)
	for id in tree.nodes {
		parser.existing[id] = true
	}

	parser.viewport = Dimensions{doc.root.w.px, doc.root.h.px}
	parser.budget = MAX_NODES - (len(tree.nodes) - removed)
	parser.depth = parent_depth

	return parser
}

// parser_free gives back the parser's lookups, which nothing keeps once it is done.
parser_free :: proc(parser: ^Document_Parser) {
	delete(parser.existing)
	delete(parser.reusable)
	delete(parser.used)
	delete(parser.styles)
	delete(parser.lists)
}

parse_fragment :: proc(src: string) -> ([dynamic]^Html_Node, string) {
	if len(src) > MAX_HTML_BYTES {
		return nil, limit_error(
			"the HTML is %d KiB, over the limit of %d KiB per write; write it in smaller parts",
			len(src) >> 10,
			MAX_HTML_BYTES >> 10,
		)
	}
	if !is_ascii(src) && !utf8.valid_string(src) do return nil, "the HTML is not valid UTF-8"

	return html_parse_fragment(src)
}

// parse converts a fragment into the children of a box whose context is parent.
parse_html :: proc(
	parser: ^Document_Parser,
	src: string,
	parent: Parent_Context,
) -> (
	[dynamic]Node,
	string,
) {
	fragment, err := parse_source(src, parser.lib)
	if err != "" do return nil, err

	if len(parser.by_name) > 0 {
		parser.written = written_names(fragment[:])
	}

	// Whatever is written into is taken as positioned: its CSS is not known here.
	parent := parent
	parent.positioned = true
	html_scope := Scope {
		warnings = parser.warnings,
		element  = "html",
	}
	nodes := parse_content(parser, fragment[:], parent, 1, html_scope)
	if parser.err != "" do return nil, parser.err

	if len(nodes) == 0 {
		return nil, strings.concatenate(
			{ERR_NO_NODES, `: write at least one element, such as <div style="...">…</div>`},
		)
	}

	return nodes, ""
}

scope_for :: proc(parser: ^Document_Parser, el: ^Html_Node) -> Scope {
	return Scope{warnings = parser.warnings, node = el}
}

describe_node :: proc(el: ^Html_Node) -> string {
	id, _ := html_attr(el, "id")
	name, _ := html_attr(el, "data-name")

	text: string
	if id == "" && name == "" {
		text = text_content(el)
	}

	return describe_element(el.data, id, name, text)
}

text_content :: proc(node: ^Html_Node) -> string {
	write_text :: proc(builder: ^strings.Builder, node: ^Html_Node) {
		if node.type == .Text {
			strings.write_string(builder, node.data)
		}
		for child := node.first_child; child != nil; child = child.next_sibling {
			write_text(builder, child)
		}
	}

	builder := strings.builder_make()
	write_text(&builder, node)

	return strings.to_string(builder)
}

// breaks_show reports a white-space under which line breaks show instead of collapsing.
breaks_show :: proc(white_space: string) -> bool {
	return preserves_space(white_space) || white_space == "pre-line"
}

// drop_layout_space takes out of a frame's or a component's root the line breaks its source has
// between the root's children, which nobody wrote as text, where white_space would show them.
// Elsewhere they collapse as in any element: to a space between inline children.
drop_layout_space :: proc(root: ^Html_Node, white_space: string) {
	if !breaks_show(white_space) do return

	next: ^Html_Node
	for child := root.first_child; child != nil; child = next {
		next = child.next_sibling
		if child.type != .Text || !strings.contains(child.data, "\n") do continue
		if strings.trim_space(child.data) != "" do continue

		if child.prev_sibling != nil {
			child.prev_sibling.next_sibling = next
		} else {
			root.first_child = next
		}
		if next != nil {
			next.prev_sibling = child.prev_sibling
		} else {
			root.last_child = child.prev_sibling
		}
	}
}

child_nodes :: proc(node: ^Html_Node) -> []^Html_Node {
	count := 0
	for child := node.first_child; child != nil; child = child.next_sibling {
		count += 1
	}
	if count == 0 do return nil

	children := make([]^Html_Node, count)
	i := 0
	for child := node.first_child; child != nil; child = child.next_sibling {
		children[i] = child
		i += 1
	}

	return children
}

// parse_content converts the children of a container. In a flex container every element and
// every text run is its own item; in a block container consecutive inline content becomes one
// text.
parse_content :: proc(
	parser: ^Document_Parser,
	nodes: []^Html_Node,
	parent: Parent_Context,
	depth: int,
	scope: Scope,
) -> [dynamic]Node {
	flush :: proc(
		parser: ^Document_Parser,
		out: ^[dynamic]Node,
		pending: ^[dynamic]^Html_Node,
		parent: Parent_Context,
		depth: int,
	) {
		if len(pending) == 0 do return

		text := anonymous_text(parser, pending[:], parent, depth)
		if text != nil do append(out, text)

		pending^ = nil
	}

	out: [dynamic]Node
	pending: [dynamic]^Html_Node
	orders: [dynamic]int

	outer_containing := parser.containing
	if parent.positioned do parser.containing = parent
	defer parser.containing = outer_containing

	nodes := nodes
	if parent.flow {
		nodes = orphan_parts(parser, nodes)
		warn_inline_boxes(parser, nodes, parent, scope)
	}

	for html_node in nodes {
		if parser.err != "" do return nil

		#partial switch html_node.type {
		case .Text:
			if parent.flow {
				append(&pending, html_node)
				continue
			}

			if strings.trim_space(html_node.data) == "" {
				continue
			}

			text := anonymous_text(parser, {html_node}, parent, depth)
			if text != nil do append(&out, text)

		case .Element:
			if parent.flow && is_inline_content(parser, html_node, parent) {
				append(&pending, html_node)
				continue
			}

			// The text of display: contents is in an item of its parent's font.
			if !parent.flow &&
			   html_node.data != INSTANCE_TAG &&
			   element_display(parser, html_node) == "contents" {
				if _, hidden := html_attr(html_node, "hidden"); hidden do continue
				only_text := html_node.first_child != nil
				for child := html_node.first_child; child != nil; child = child.next_sibling {
					only_text &&= child.type == .Text
				}
				if only_text {
					text := anonymous_text(parser, {html_node}, parent, depth)
					if text != nil do append(&out, text)
					continue
				}
			}

			flush(parser, &out, &pending, parent, depth)
			order := parent.flow ? 0 : order_of(decls_of(parser, html_node))
			hoisted := len(parser.hoisted)
			for node in parse_element(parser, html_node, parent, depth) {
				for len(orders) < len(out) do append(&orders, 0)
				append(&out, node)
				append(&orders, order)
			}
			if parent.positioned && len(parser.hoisted) > hoisted {
				append(&out, ..parser.hoisted[hoisted:])
				resize(&parser.hoisted, hoisted)
			}
		}
	}

	flush(parser, &out, &pending, parent, depth)

	if slice.any_of_proc(orders[:], proc(order: int) -> bool {return order != 0}) {
		Ordered :: struct {
			order: int,
			node:  Node,
		}
		for len(orders) < len(out) do append(&orders, 0)
		items := make([]Ordered, len(out))
		for node, i in out do items[i] = {orders[i], node}
		slice.stable_sort_by(items, proc(a, b: Ordered) -> bool {return a.order < b.order})
		for item, i in items do out[i] = item.node
	}

	if len(out) > 1 {
		for node in out {
			text, ok := node.(^Text)
			if !ok || text.at != {} || only_atoms(text) {
				continue
			}

			text_preview := preview(plain_text(text), 30)
			warn(
				scope,
				"",
				"",
				strings.concatenate(
					{
						"the text \"",
						text_preview,
						"\" sits beside elements, so it has no layer of its own",
					},
				),
				"put it in its own element, such as a <span> or a <p>",
			)
			break
		}
	}

	return out
}

// warn_inline_boxes reports inline boxes that CSS would place on a line with their neighbours: a
// block container stacks every box.
warn_inline_boxes :: proc(
	parser: ^Document_Parser,
	nodes: []^Html_Node,
	parent: Parent_Context,
	scope: Scope,
) {
	boxes := 0
	inline_text := false

	for node in nodes {
		switch {
		case node.type == .Text:
			inline_text = inline_text || strings.trim_space(node.data) != ""
		case node.type != .Element:
		case is_atomic_inline(parser, node, parent):
			inline_text = true
		case is_inline_content(parser, node, parent):
			inline_text = inline_text || strings.trim_space(text_content(node)) != ""
		case is_inline_box(parser, node, parent):
			boxes += 1
		}
	}

	if boxes >= 2 || (boxes == 1 && inline_text) {
		warn(
			scope,
			"display",
			"inline",
			"inline elements with a box or a size are placed on their own line here",
			"put display: flex on the parent to place them in a row",
		)
	}
}

computed :: proc(
	parser: ^Document_Parser,
	el: ^Html_Node,
	parent: Parent_Context,
	scope: Scope,
	set: ^map[string]bool = nil,
) -> Style {
	return compute_style(el.data, decls_of(parser, el), parent, scope, set)
}

SKIPPED_TAGS := map[string][2]string {
	"style"  = {"<style> is not supported", "write every style inline in style=\"…\""},
	"script" = {"scripts do not run in a design", ""},
	"link"   = {"stylesheets are not supported", "write every style inline in style=\"…\""},
	"iframe" = {"iframes are not supported", "use an img"},
	"audio"  = {"audio is not supported", ""},
	"canvas" = {"canvas is not supported", "use an img or an svg"},
	"object" = {"embedded objects are not supported", "use an img or an svg"},
	"embed"  = {"embedded objects are not supported", "use an img or an svg"},
}

META_TAGS := map[string]bool {
	"head"     = true,
	"meta"     = true,
	"title"    = true,
	"base"     = true,
	"noscript" = true,
	"template" = true,
}

// drop_inline_size takes away what an inline element in a block doesn't use: its size, limits and
// vertical margins.
drop_inline_size :: proc(style: ^Style) {
	style.width = nil
	style.height = nil
	style.min_w = nil
	style.max_w = nil
	style.min_h = nil
	style.max_h = nil
	style.min_w_pct = 0
	style.max_w_pct = 0
	style.percent_min_h = {}
	style.percent_max_h = {}
	style.content_limits = {}
	style.aspect = nil
	style.margin.px[0] = 0
	style.margin.px[2] = 0
}

// is_inline_content reports an element that flows as part of a text: inline, holding only text and
// other inline content. One with a box does where it shares its line, or an element around it
// does (joined); alone it is a layer of its own.
is_inline_content :: proc(
	parser: ^Document_Parser,
	el: ^Html_Node,
	parent: Parent_Context,
	joined := false,
) -> bool {
	if el.data == "br" do return true

	if el.data in SKIPPED_TAGS || META_TAGS[el.data] {
		return false
	}

	if is_atomic_inline(parser, el, parent) do return true
	if el.data == INSTANCE_TAG do return false

	style := computed(parser, el, parent, discard_scope())

	// An absolutely positioned element leaves the text: CSS makes it a block. One with
	// display: contents has no box, so only what it holds counts.
	joined := joined
	if style.display == "contents" {
		if _, hidden := html_attr(el, "hidden"); hidden do return false
	} else {
		if style.display != "inline" || out_of_flow(style.position) do return false

		if style_has_box(&style) {
			joined ||= shares_line(parser, el, parent)
			if !joined || style.percent_padding != {} || !has_line_content(parser, el, parent) {
				return false
			}
		}
	}

	child_context := parent
	child_context.inherit = style.inherit

	for child := el.first_child; child != nil; child = child.next_sibling {
		if child.type != .Element do continue

		joined ||= shares_line(parser, el, parent)
		if !is_inline_content(parser, child, child_context, joined) do return false
	}

	return true
}

// has_line_content reports text or an atomic inline in el, or el being one.
has_line_content :: proc(
	parser: ^Document_Parser,
	el: ^Html_Node,
	parent: Parent_Context,
) -> bool {
	if strings.trim(text_content(el), CSS_SPACE) != "" do return true

	return is_atomic_inline(parser, el, parent) || has_atom(parser, el, parent)
}

// shares_line reports an inline element with other inline content on its line: text or inline
// elements beside it, up to a block or a line break.
shares_line :: proc(parser: ^Document_Parser, el: ^Html_Node, parent: Parent_Context) -> bool {
	for forward in ([2]bool{false, true}) {
		sibling := el
		for {
			if forward {
				sibling = sibling.next_sibling
			} else {
				sibling = sibling.prev_sibling
			}
			if sibling == nil do break

			if sibling.type == .Text {
				if strings.trim(sibling.data, CSS_SPACE) != "" do return true
				continue
			}
			if sibling.type != .Element do continue

			skipped := sibling.data in SKIPPED_TAGS || META_TAGS[sibling.data]
			if sibling.data == "br" || skipped do break
			if !is_inline_box(parser, sibling, parent) do break
			if has_line_content(parser, sibling, parent) do return true
		}
	}

	return false
}

// is_atomic_inline reports an element that sits on a line of text as one piece: an
// inline-block, inline-flex or inline-grid element, an image or an svg.
is_atomic_inline :: proc(
	parser: ^Document_Parser,
	el: ^Html_Node,
	parent: Parent_Context,
) -> bool {
	// Text written with set_text is formatting only.
	if parser.doc == nil || el.type != .Element do return false

	switch {
	case el.data in SKIPPED_TAGS, META_TAGS[el.data]:
		return false
	case el.data == "br", el.data == "source", el.data == "picture":
		return false
	}
	if _, is_slot := html_attr(el, "data-slot"); is_slot do return false

	style := computed(parser, el, parent, discard_scope())
	if out_of_flow(style.position) do return false
	if el.data == INSTANCE_TAG do style.display = instance_display(parser, el)

	switch style.display {
	case "inline-block", "inline-flex", "inline-grid", "inline-table":
		return true
	case "inline":
		return el.data == "img" || el.data == "svg" || el.data == "video"
	}

	return false
}

// instance_display is how the component an instance element places displays there: as the tag's
// style says, or its root's.
instance_display :: proc(parser: ^Document_Parser, el: ^Html_Node) -> string {
	if display := display_of(decls_of(parser, el)); display != "" do return display

	tag, _ := html_attr(el, INSTANCE_TAG_ATTR)
	of, _ := html_attr(el, "of")
	component, err := resolve_component(parser.lib, tag, of)
	if err != "" do return ""

	span := component.doc.root.at
	if span.open_end > len(component.doc.source) do return ""

	style, _ := tag_value(component.doc.source[span.start:span.open_end], "style")
	return display_of(parse_style_attr(style)[:])
}

// display_of is the display decls set, or "".
display_of :: proc(decls: []Decl) -> string {
	display := ""
	for decl in decls {
		if decl.prop == "display" do display = trim_lower(decl.value)
	}

	return display
}

// has_atom reports an atomic inline among el's inline content.
has_atom :: proc(parser: ^Document_Parser, el: ^Html_Node, parent: Parent_Context) -> bool {
	for child := el.first_child; child != nil; child = child.next_sibling {
		if child.type != .Element do continue
		if is_atomic_inline(parser, child, parent) do return true

		child_context := parent
		child_context.inherit = computed(parser, child, parent, discard_scope()).inherit
		if has_atom(parser, child, child_context) do return true
	}

	return false
}

is_inline_box :: proc(parser: ^Document_Parser, el: ^Html_Node, parent: Parent_Context) -> bool {
	style := computed(parser, el, parent, discard_scope())
	return style_is_inline_level(&style) && style.display != "none"
}

// TEXT_TAGS hold text in HTML: empty, one is an empty text to fill with set_text later, not a
// box. Other empty elements, and empty text elements with a size of their own (a dot, a
// spacer), are boxes.
TEXT_TAGS := map[string]bool {
	"p"          = true,
	"span"       = true,
	"h1"         = true,
	"h2"         = true,
	"h3"         = true,
	"h4"         = true,
	"h5"         = true,
	"h6"         = true,
	"label"      = true,
	"a"          = true,
	"b"          = true,
	"strong"     = true,
	"i"          = true,
	"em"         = true,
	"small"      = true,
	"u"          = true,
	"s"          = true,
	"code"       = true,
	"mark"       = true,
	"figcaption" = true,
	"blockquote" = true,
}

// is_empty_text is a text element with no elements inside; get_html writes a text without
// characters as an empty <p>.
is_empty_text :: proc(el: ^Html_Node, style: ^Style) -> bool {
	if !TEXT_TAGS[el.data] || style.width != nil || style.height != nil {
		return false
	}

	for child := el.first_child; child != nil; child = child.next_sibling {
		if child.type == .Element do return false
	}

	return true
}

// is_text_only reports an element whose content is a text: some text, and only inline content.
is_text_only :: proc(
	parser: ^Document_Parser,
	el: ^Html_Node,
	style: ^Style,
	parent: Parent_Context,
) -> bool {
	// A <br> makes a line even without text, as in CSS.
	child_context := parent
	child_context.inherit = style.inherit

	has_text := strings.trim(text_content(el), CSS_SPACE) != "" || has_line_break(el)
	has_text = has_text || has_atom(parser, el, child_context)
	if !has_text && !is_empty_text(el, style) {
		return false
	}

	for child := el.first_child; child != nil; child = child.next_sibling {
		if child.type == .Element && !is_inline_content(parser, child, child_context) {
			return false
		}
	}

	return true
}

has_line_break :: proc(el: ^Html_Node) -> bool {
	for child := el.first_child; child != nil; child = child.next_sibling {
		if child.type != .Element do continue
		if child.data == "br" || has_line_break(child) do return true
	}

	return false
}

too_deep :: proc(parser: ^Document_Parser) {
	parser.err = limit_error(
		"elements nest more than %d levels deep; flatten the structure",
		MAX_DEPTH,
	)
}

// MARKERLESS_TAGS are elements drawn whole, without a marker as list items.
MARKERLESS_TAGS := map[string]bool {
	"button"   = true,
	"img"      = true,
	"input"    = true,
	"select"   = true,
	"svg"      = true,
	"textarea" = true,
	"video"    = true,
}

// mark_hoisted has the layers hoisted out of el, those from first on, show, hide and be replaced
// with it. el itself, when hoisted, isn't among them yet.
mark_hoisted :: proc(parser: ^Document_Parser, el: ^Html_Node, first: int) {
	if len(parser.hoisted) == first || el == parser.component_root do return

	id, _ := html_attr(el, "id")
	_, is_slot := html_attr(el, "data-slot")
	prop, _ := html_attr(el, "data-prop")
	prop = strings.trim_space(prop)
	_, hidden := html_attr(el, "hidden")
	hidden ||= element_display(parser, el) == "none"

	for node in parser.hoisted[first:] {
		base := base_of(node)
		if is_slot && id != "" do append(&base.in_slots, id)
		if prop == "" && !hidden do continue

		if len(base.switches) == 0 do append(&base.switches, Switch{base.prop, base.hidden})
		append(&base.switches, Switch{prop, hidden})
		base.hidden ||= hidden
	}
}

// parser_hoists reports an absolute element placed against the box around its parent that has a
// position. Without one around it stays in its parent.
@(private = "file")
parser_hoists :: proc(parser: ^Document_Parser, decls: []Decl) -> bool {
	return parser.containing.positioned && inset_axes(decls) == {true, true}
}

parse_element :: proc(
	parser: ^Document_Parser,
	el: ^Html_Node,
	parent: Parent_Context,
	depth: int,
) -> []Node {
	parent := parent
	scope := scope_for(parser, el)
	tag := el.data

	if META_TAGS[tag] {
		warn(
			scope,
			"",
			"",
			strings.concatenate({"<", tag, "> was ignored"}),
			"write only the visible elements",
		)
		return nil
	}

	if skipped, ok := SKIPPED_TAGS[tag]; ok {
		warn(scope, "", "", skipped[0], skipped[1])
		return nil
	}

	// A <picture> draws its <img>; its sources only choose among files.
	if tag == "br" || tag == "source" do return nil

	kind, is_control := CONTROL_KINDS[tag]
	input := ""
	if tag == "input" {
		type, drawn := input_type(el)
		if !drawn {
			if type != "hidden" {
				warn(
					scope,
					"type",
					type,
					"this input type is not supported",
					"use a text input, checkbox or radio",
				)
			}
			return nil
		}
		input = type
		if is_button_input(type) do kind = .Button
	}

	if icon, ok := html_attr(el, "data-lucide"); ok && tag != "svg" {
		warn(
			scope,
			"data-lucide",
			icon,
			"no lucide icon has that name",
			"use a name from lucide.dev/icons, such as arrow-right or circle-check",
		)
	}

	if tag == INSTANCE_TAG {
		if parser.depth + depth > MAX_DEPTH {
			too_deep(parser)
			return nil
		}

		decls := decls_of(parser, el)
		leaves_parent := position_of(decls) == .Absolute && !parent.positioned
		if leaves_parent && parser_hoists(parser, decls) {
			containing := parser.containing
			containing.inherit = parent.inherit
			append(&parser.hoisted, ..parse_element(parser, el, containing, depth))
			return nil
		}

		instance_node := parse_instance(parser, el, parent, depth)
		if instance_node != nil && parser.err == "" {
			return slice.clone([]Node{instance_node})
		}

		return nil
	}

	if _, ok := html_attr(el, "class"); ok {
		warn(
			scope,
			"class",
			"",
			"classes are not supported",
			"write every style inline in style=\"…\"",
		)
	}

	decls := decls_of(parser, el)
	if tag == "svg" {
		decls = svg_box_decls(decls)
	}

	styled := is_control && styles_frame(decls)
	accent := accent_of(decls)
	_, disabled := html_attr(el, "disabled")
	if is_control {
		_, checked := html_attr(el, "checked")
		defaults := control_defaults(
			kind,
			input,
			styled,
			checked,
			disabled,
			accent.? or_else ACCENT,
		)
		all: [dynamic]Decl
		append(&all, ..defaults[:])
		append(&all, ..decls)
		decls = all[:]
	}

	is_component := el == parser.component_root
	leaves_parent := position_of(decls) == .Absolute && !parent.positioned && !is_component
	if leaves_parent && parser_hoists(parser, decls) {
		containing := parser.containing
		containing.inherit = parent.inherit
		append(&parser.hoisted, ..parse_element(parser, el, containing, depth))
		return nil
	}

	hoisted := len(parser.hoisted)
	defer mark_hoisted(parser, el, hoisted)

	if leaves_parent {
		warn(
			scope,
			"position",
			"absolute",
			"its parent has no position, so a browser would place it against another box",
			"give its parent position: relative, or move it",
		)
	}

	style := compute_style(tag, decls, parent, scope)
	if href, is_link := link_href(el); is_link do style.inherit.link = href
	// A display: none element is a hidden layer laid out as without it, for a prop to show.
	hide := style.display == "none"

	// A table's parts are blocks as flex and grid items and out of the flow, and orphan_parts
	// gives the others a table. An image or a control is laid out as a block instead of a table.
	replaced := tag == "img" || tag == "svg" || tag == "video" || is_control
	switch {
	case style.display == "inline-table" && replaced:
		style.display = "inline-block"
	case style_is_table(&style) && replaced:
		style.display = "block"
	case style_is_table_part(&style):
		style.display = "block"
	}

	if hide {
		kept: [dynamic]Decl
		for decl in decls {
			if decl.prop != "display" do append(&kept, decl)
		}
		decls = kept[:]
		style = compute_style(tag, decls, parent, discard_scope())
	}

	if style.display == "contents" {
		if _, hidden := html_attr(el, "hidden"); hidden || replaced do return nil

		inner := parent
		inner.inherit = style.inherit
		return parse_content(parser, child_nodes(el), inner, depth, scope)[:]
	}

	if parser.depth + depth > MAX_DEPTH {
		too_deep(parser)
		return nil
	}

	parent.inline = parent.flow && style_is_inline_level(&style) && !out_of_flow(style.position)
	if parent.flow && style.display == "inline" && !replaced && !out_of_flow(style.position) {
		drop_inline_size(&style)
	}

	_, is_slot := html_attr(el, "data-slot")
	textual :=
		!style_is_flex(&style) &&
		!style_is_grid(&style) &&
		!style_is_table(&style) &&
		!is_slot &&
		!is_component &&
		tag != "img" &&
		tag != "video" &&
		tag != "svg" &&
		tag != "hr" &&
		!is_control &&
		is_text_only(parser, el, &style, parent)

	if style.ellipsis && !textual do check_ellipsis(&style, false, scope)

	node: Node
	switch {
	case tag == "img":
		node = parse_image(parser, el, &style, parent, scope)

	case tag == "video":
		node = parse_video(parser, el, &style, parent, scope)

	case tag == "svg":
		node = parse_svg(parser, el, &style, parent, scope)

	case tag == "hr":
		divider := new(Rect)
		divider.base = parser_base(parser, el, "Divider")
		apply_rect(&style, divider, parent, scope, true)
		node = divider

	case is_control:
		control_box, _ := parse_control(
			parser,
			el,
			&style,
			parent,
			depth,
			scope,
			kind,
			input,
			styled,
			disabled,
			accent,
		)
		if control_box != nil do node = control_box
	case style_is_table(&style):
		node = table_box(parser, el, &style, parent, depth, scope)

	case textual:
		node = text_element(parser, el, &style, parent, depth, scope)

	case:
		box := new(Box)
		box.base = parser_base(parser, el, box_name(tag))
		apply_box(&style, box, parent, scope)
		box.hidden = box.hidden || hide

		if is_slot {
			slot_attr, _ := html_attr(el, "data-slot")
			box.slot = strings.trim_space(slot_attr)
		}

		child_context := parser_child_context(box, &style, parent)
		box.flow = child_context.flow
		// A component's root holds its absolute layers, as a frame does.
		if is_component do child_context.positioned = true
		outer_holder := parser.holder
		parser.holder = box.id
		box.children = parse_content(parser, child_nodes(el), child_context, depth + 1, scope)
		parser.holder = outer_holder
		if child_context.flow {
			if style.ellipsis && style_max_lines(&style) == 1 do truncate_lines(box)
			collapse_margins(box, parent, &style)
		}

		node = box
	}

	if node == nil || parser.err != "" {
		return nil
	}

	if hide do base_of(node).hidden = true
	is_list := tag == "ul" || tag == "ol" || tag == "menu"
	if list, is_box := node.(^Box); is_box && is_list && style.inherit.list_style != .None {
		if list.padding[3] == 0 {
			warn(
				scope,
				"padding-left",
				"",
				"list padding is reset, so the markers hang outside the list's box",
				"give the list padding-left, such as 24px",
			)
		}
	}

	marker := list_marker(parser, el, &style, hide)
	if marker != nil && !MARKERLESS_TAGS[tag] {
		#partial switch layer in node {
		case ^Box:
			layer.marker = marker
		case ^Text:
			layer.marker = marker
			if layer.max_lines > 1 {
				warn(
					scope,
					"-webkit-line-clamp",
					"",
					"a list item does not clamp: that takes display: -webkit-box, which draws no marker",
					"clamp a <p> inside the list item",
				)
				layer.max_lines = 0
			}
		}
	}

	if style.line_clamp > 0 do clamp_inner_text(node, style.line_clamp, scope)

	warn_inert(node, decls, scope, false)

	return slice.clone([]Node{node})
}

// truncate_lines gives the lines of a block container the ellipsis its style asks for.
truncate_lines :: proc(box: ^Box) {
	for child in box.children {
		text := child.(^Text) or_continue
		if text.at != {} do continue

		text.max_lines = 1
		text.no_wrap = false
	}
}

// clamp_inner_text passes a box's line clamp to the only text in it.
clamp_inner_text :: proc(node: Node, lines: int, scope: Scope) {
	box, is_box := node.(^Box)
	if !is_box do return

	if len(box.children) == 1 {
		if text, is_text := box.children[0].(^Text); is_text {
			if text.max_lines == 0 do text.max_lines = lines
			return
		}
	}

	warn(
		scope,
		"-webkit-line-clamp",
		"",
		"clamps a box only when a text is all it holds, so it was ignored",
		"clamp each text instead",
	)
}

// collapse_margins gives a block container's children the vertical margins CSS collapses, as the
// flex column a block becomes needs them: adjoining margins of siblings join into one, an empty
// child's two join with those around it, and the first and last child's join the box's own when
// no padding, border or set height separates them and the box isn't a flex item or clipped.
collapse_margins :: proc(box: ^Box, parent: Parent_Context, style: ^Style) {
	Chain :: struct {
		most, least: f64,
	}
	add :: proc(chain: ^Chain, margin: f64) {
		chain.most = max(chain.most, margin)
		chain.least = min(chain.least, margin)
	}

	empty :: proc(node: Node) -> bool {
		box, is_box := node.(^Box)
		if !is_box || len(box.children) > 0 || box.padding[0] != 0 || box.padding[2] != 0 {
			return false
		}

		pads := box.percents.padding
		if box.aspect > 0 || pads[0] > 0 || pads[2] > 0 || box.percents.min_h > 0 do return false

		no_height := box.h.mode == .Hug || (box.h.mode == .Fixed && box.h.px == 0)
		return no_height && (box.min_h.? or_else 0) == 0
	}

	contained :=
		!parent.flow ||
		parent.inline ||
		out_of_flow(box.positioning) ||
		box.clip ||
		style.align_content != nil ||
		style.display == "flow-root"
	through_top := !contained && box.padding[0] == 0
	own_height := box.h.mode != .Hug || box.aspect > 0 || (box.min_h.? or_else 0) != 0
	through_bottom := !contained && box.padding[2] == 0 && !own_height

	chain: Chain
	if through_top do add(&chain, box.margin.px[0])

	// The margins since the last child that isn't empty: the first takes the whole chain.
	run: [dynamic]^Base
	defer delete(run)
	last: ^Base
	for child in box.children {
		base := base_of(child)
		if base.hidden || out_of_flow(base.positioning) do continue

		add(&chain, base.margin.px[0])
		append(&run, base)
		if empty(child) {
			add(&chain, base.margin.px[2])
			continue
		}

		for member in run[:len(run) - 1] {
			member.margin.px[0] = 0
			member.margin.px[2] = 0
		}
		base.margin.px[0] = 0
		if last != nil do last.margin.px[2] = 0

		if last == nil && through_top {
			box.margin.px[0] = chain.most + chain.least
		} else {
			run[0].margin.px[0] = chain.most + chain.least
		}

		clear(&run)
		last = base
		chain = {}
		add(&chain, base.margin.px[2])
	}

	for member in run {
		member.margin.px[0] = 0
		member.margin.px[2] = 0
	}
	if through_bottom {
		add(&chain, box.margin.px[2])
		if last != nil do last.margin.px[2] = 0
		box.margin.px[2] = chain.most + chain.least
	} else if last != nil {
		last.margin.px[2] = chain.most + chain.least
	} else if len(run) > 0 {
		run[0].margin.px[0] = chain.most + chain.least
	}
}

parser_child_context :: proc(box: ^Box, style: ^Style, parent: Parent_Context) -> Parent_Context {
	child_context := box_context(box, parent)
	child_context.inherit = style.inherit
	child_context.flow = !style_is_flex(style) && !style_is_grid(style)
	child_context.positioned = style.position != .Static
	if style_is_grid(style) do child_context.areas = style.areas

	return child_context
}

MAX_CLICK_TARGET_LENGTH :: 100

// parser_base starts a node for an element: its id and layer name.
parser_base :: proc(parser: ^Document_Parser, el: ^Html_Node, fallback_name: string) -> Base {
	fallback_name := fallback_name
	id := id_for(parser, el)

	name := ""
	if el != nil do name = name_for(el, "")

	old_name, has_old_name := parser.names[id]
	if has_old_name && parser.reusable[id] {
		switch {
		case parser.derived[id] && (name == "" || name == old_name):
			name = ""
			parser.named[id] = ""
		case name == "":
			if old_name != fallback_name {
				parser.named[id] = old_name
			}
			fallback_name = old_name
		}
	}

	layer_name := fallback_name
	if name != "" do layer_name = name

	base := Base {
		id   = id,
		name = layer_name,
		w    = SIZE_HUG,
		h    = SIZE_HUG,
	}

	if el == nil do return base

	// An element the parser added, such as a table's tbody, has an empty span: nothing to edit.
	if el.at.open_end > el.at.start do base.at = el.at
	if prop, ok := html_attr(el, "data-prop"); ok {
		prop := strings.trim_space(prop)
		if valid_name(prop) {
			base.prop = prop
		} else {
			warn(
				scope_for(parser, el),
				"data-prop",
				prop,
				"a prop is a name like label or showIcon, so it was dropped",
				"",
			)
		}
	}

	_, base.hidden = html_attr(el, "hidden")

	if to, ok := html_attr(el, "data-to"); ok {
		base.to = strings.trim_space(to)
		if len(base.to) > MAX_CLICK_TARGET_LENGTH {
			base.to = ""
			warn(scope_for(parser, el), "data-to", to, "names a frame, so it was dropped", "")
		}
	}

	return base
}

// inner_id is the id of a node that a node holds without an element of its own: the holder's
// id, a dot and what it is, such as 12-3.text.
inner_id :: proc(parser: ^Document_Parser, holder, part: string) -> string {
	if holder == "" do return id_for(parser, nil)

	if parser.budget <= 0 {
		parser.err = limit_error(
			"the frame would have more than %d nodes; split the design into more frames",
			MAX_NODES,
		)
		return ""
	}

	parser.budget -= 1

	return strings.concatenate({holder, ".", part})
}

id_for :: proc(parser: ^Document_Parser, el: ^Html_Node) -> string {
	if parser.budget <= 0 {
		parser.err = limit_error(
			"the frame would have more than %d nodes; split the design into more frames",
			MAX_NODES,
		)
		return ""
	}
	parser.budget -= 1

	if el != nil {
		id, _ := html_attr(el, "id")
		if id == "" do id = id_by_name(parser, el)

		if parser.reusable[id] && !parser.used[id] {
			parser.used[id] = true
			return id
		}

		if parser.existing[id] || parser.used[id] {
			warn(
				scope_for(parser, el),
				"id",
				id,
				"that node is already in the frame, so this element got a new id",
				"use move_nodes or duplicate_nodes to reuse a node",
			)
		}
	}

	return alloc_id(parser.doc)
}

// id_by_name is the id of the replaced node an element without id takes by its data-name.
id_by_name :: proc(parser: ^Document_Parser, el: ^Html_Node) -> string {
	name, ok := html_attr(el, "data-name")
	if !ok do return ""

	name = clean_name(name)
	old_nodes := parser.by_name[name]
	if name == "" || len(old_nodes) != 1 || parser.written[name] != 1 {
		return ""
	}

	_, was_instance := old_nodes[0].(^Instance)
	is_instance := el.data == INSTANCE_TAG
	if was_instance != is_instance do return ""

	return base_of(old_nodes[0]).id
}

written_names :: proc(fragment: []^Html_Node) -> map[string]int {
	visit :: proc(counts: ^map[string]int, node: ^Html_Node) {
		if node.type == .Element {
			name, named := html_attr(node, "data-name")
			_, has_id := html_attr(node, "id")
			if named && !has_id do counts[clean_name(name)] += 1
		}

		for child := node.first_child; child != nil; child = child.next_sibling {
			visit(counts, child)
		}
	}

	counts: map[string]int
	for node in fragment {
		visit(&counts, node)
	}

	return counts
}

name_for :: proc(el: ^Html_Node, fallback: string) -> string {
	for key in ([]string{"data-name", "aria-label", "alt"}) {
		name, ok := html_attr(el, key)
		if ok && strings.trim_space(name) != "" {
			return clean_name(name)
		}
	}

	id, has_id := html_attr(el, "id")
	if has_id && strings.trim_space(id) != "" {
		if _, _, err := parse_node_id(id); err != "" {
			return clean_name(id)
		}
	}

	return fallback
}

clean_name :: proc(name: string) -> string {
	name := name
	if !is_clean(name) {
		name = strings.join(strings.fields(name)[:], " ")
	}

	return cap_name(name)
}

cap_name :: proc(name: string) -> string {
	count := 0
	for _, i in name {
		if count == MAX_NAME_RUNES do return name[:i]

		count += 1
	}

	return name
}

// is_clean reports a name with no space at its ends and single spaces between its words.
@(private = "file")
is_clean :: proc(name: string) -> bool {
	after_space := true
	for character in name {
		if !unicode.is_space(character) {
			after_space = false
			continue
		}

		if character != ' ' || after_space do return false

		after_space = true
	}

	return !after_space || name == ""
}

SEMANTIC_TAGS := map[string]bool {
	"header"     = true,
	"footer"     = true,
	"nav"        = true,
	"main"       = true,
	"section"    = true,
	"article"    = true,
	"aside"      = true,
	"button"     = true,
	"a"          = true,
	"ul"         = true,
	"ol"         = true,
	"menu"       = true,
	"li"         = true,
	"form"       = true,
	"label"      = true,
	"figure"     = true,
	"figcaption" = true,
	"blockquote" = true,
	"h1"         = true,
	"h2"         = true,
	"h3"         = true,
	"h4"         = true,
	"h5"         = true,
	"h6"         = true,
	"dl"         = true,
	"dt"         = true,
	"dd"         = true,
}

box_name :: proc(tag: string) -> string {
	if SEMANTIC_TAGS[tag] do return tag

	return "Box"
}

// only_atoms reports a text that holds atomic inlines and no characters: its layers are theirs.
only_atoms :: proc(text: ^Text) -> bool {
	if len(text.children) == 0 do return false

	content, _ := strings.replace_all(plain_text(text), OBJECT_STRING, "", context.temp_allocator)
	return strings.trim_space(content) == ""
}

text_name :: proc(text: string) -> string {
	text, _ := strings.replace_all(text, OBJECT_STRING, " ", context.temp_allocator)
	name := preview(strings.trim_space(text), 40)
	if name == "" do return "Text"

	return name
}

@(private = "file")
new_text :: proc(parser: ^Document_Parser, inherited: Inherited, holder: string) -> ^Text {
	text := new(Text)
	text.id = inner_id(parser, holder, "text")
	text.w = SIZE_HUG
	text.h = SIZE_HUG
	text.typography = inherited_typography(inherited)
	text.transform = inherited.transform

	return text
}

// text_element is an element holding only text. A text has no box, so an element that paints
// one becomes a box around its text.
text_element :: proc(
	parser: ^Document_Parser,
	el: ^Html_Node,
	style: ^Style,
	parent: Parent_Context,
	depth: int,
	scope: Scope,
) -> Node {
	clips := style_clips(style^) && style_max_lines(style) == 0
	if !style_has_box(style) && !clips {
		text := new(Text)
		text.base = parser_base(parser, el, "")
		_, text.lists = html_attr(el, "data-lists")
		apply_text(style, text, parent, scope)

		text_context := parent
		text_context.inherit = style.inherit
		// Its atomic inlines' percentages are of the text's width.
		if text.w.mode == .Fixed {
			text_context.inner_w = text.w.px
		} else if parent.layout != .Column || (!parent.flow && parent.align != .Stretch) {
			text_context.inner_w = nil
		}
		fill_text(parser, text, child_nodes(el), text_context, scope, depth)
		if text.name == "" {
			text.name = text_name(plain_text(text))
		}

		return text
	}

	// Named after its text like a text would be, not after its tag: it is the text's layer.
	box := new(Box)
	box.base = parser_base(parser, el, "")
	apply_box(style, box, parent, scope)
	child_context := parser_child_context(box, style, parent)
	box.flow_text = child_context.flow

	if parser.depth + depth + 1 > MAX_DEPTH {
		too_deep(parser)
		return nil
	}

	text := new_text(parser, style.inherit, box.id)
	text.max_lines = style_max_lines(style)
	text.no_wrap = style.nowrap && text.max_lines == 0
	if style.ellipsis do check_ellipsis(style, true, scope)

	fill_text(parser, text, child_nodes(el), child_context, scope, depth + 1)
	text.name = text_name(plain_text(text))
	if box.name == "" do box.name = text.name
	append(&box.children, text)

	return box
}

anonymous_text :: proc(
	parser: ^Document_Parser,
	nodes: []^Html_Node,
	parent: Parent_Context,
	depth: int,
) -> Node {
	has_text := strings.trim_space(text_of(nodes)) != ""
	for node in nodes {
		if has_text do break
		if node.type != .Element do continue
		has_text = is_atomic_inline(parser, node, parent) || has_atom(parser, node, parent)
	}
	if !has_text && !has_preserved_space(nodes, parent.inherit) {
		return nil
	}

	if parser.depth + depth > MAX_DEPTH {
		too_deep(parser)
		return nil
	}

	text := new_text(parser, parent.inherit, parser.holder)
	parser.holder = ""
	text_scope := Scope {
		warnings = parser.warnings,
		element  = "text",
	}
	fill_text(parser, text, nodes, parent, text_scope, depth)
	if plain_text(text) == "" do return nil

	text.name = text_name(plain_text(text))

	return text
}

text_of :: proc(nodes: []^Html_Node) -> string {
	builder := strings.builder_make()

	for node in nodes {
		if node.type == .Text {
			strings.write_string(&builder, node.data)
			continue
		}

		strings.write_string(&builder, text_content(node))
	}

	return strings.to_string(builder)
}

has_preserved_space :: proc(nodes: []^Html_Node, inherited: Inherited) -> bool {
	return preserves_space(inherited.white_space) && text_of(nodes) != ""
}

// Run is a piece of text with the style it inherits.
Run :: struct {
	text:      string,
	inherited: Inherited,
	// hard is a <br>.
	hard:      bool,
	// atom is an atomic inline, which the text holds as a child.
	atom:      Node,
	// box is 1 + the inline box of the text it is in, 0 for none.
	box:       int,
}

collect_runs :: proc(
	parser: ^Document_Parser,
	text: ^Text,
	nodes: []^Html_Node,
	parent: Parent_Context,
	scope: Scope,
	runs: ^[dynamic]Run,
	depth: int,
) {
	for node in nodes {
		#partial switch node.type {
		case .Text:
			append(runs, Run{text = node.data, inherited = parent.inherit, box = parent.span_box})

		case .Element:
			if node.data == "br" {
				line_break := Run {
					text      = "\n",
					inherited = parent.inherit,
					hard      = true,
					box       = parent.span_box,
				}
				append(runs, line_break)
				continue
			}

			if is_atomic_inline(parser, node, parent) {
				if atom := parse_atom(parser, node, parent, depth); atom != nil {
					atom_run := Run {
						text      = OBJECT_STRING,
						inherited = parent.inherit,
						atom      = atom,
						box       = parent.span_box,
					}
					append(runs, atom_run)
				}
				continue
			}

			element_scope := scope_for(parser, node)
			if _, ok := html_attr(node, "class"); ok {
				warn(
					element_scope,
					"class",
					"",
					"classes are not supported",
					"write every style inline in style=\"…\"",
				)
			}

			set_props := make(map[string]bool, context.temp_allocator)
			style := computed(parser, node, parent, element_scope, &set_props)

			boxed := style_has_box(&style) || style.margin.px[1] != 0 || style.margin.px[3] != 0
			boxed &&= style.display != "contents" && style.display != "none"

			for prop in sorted_keys(set_props) {
				if style.display == "contents" do break
				if boxed && is_span_box_prop(prop) do continue
				if !TEXT_PROPS[prop] && prop != "display" && prop != "vertical-align" {
					warn(
						element_scope,
						prop,
						"",
						"has no effect on inline text",
						"make it its own element inside a flex row to give it a box or a size",
					)
				}
			}

			if style.display == "none" do continue

			child_context := parent
			child_context.inherit = style.inherit
			if href, is_link := link_href(node); is_link do child_context.inherit.link = href
			if boxed {
				append(&text.boxes, span_box_for(text, &style, child_context, element_scope))
				child_context.span_box = len(text.boxes)
			}
			collect_runs(parser, text, child_nodes(node), child_context, scope, runs, depth)
		}
	}
}

// is_span_box_prop reports a property an inline box of a text takes.
is_span_box_prop :: proc(prop: string) -> bool {
	switch prop {
	case "box-shadow":
		return true
	}

	// Vertical margins do nothing here in CSS either.
	for prefix in ([]string{"background", "-webkit-background", "border", "padding", "margin", "outline"}) {
		if strings.has_prefix(prop, prefix) do return true
	}

	return false
}

// span_box_for is the inline box of an element of text styled as style, whose content inherits
// inner.
@(private = "file")
span_box_for :: proc(text: ^Text, style: ^Style, inner: Parent_Context, scope: Scope) -> Span_Box {
	span_box := Span_Box {
		parent       = inner.span_box,
		format       = run_span(text, inner.inherit),
		margin_left  = style.margin.px[3],
		margin_right = style.margin.px[1],
	}
	apply_paint(style, &span_box.paint, nil, scope)
	span_box.padding = style.padding + inside_stroke(span_box.paint)

	return span_box
}

// run_span is the format of a run of text inheriting inherited.
@(private = "file")
run_span :: proc(text: ^Text, inherited: Inherited) -> Span {
	span := span_for("", inherited_typography(inherited), text.typography)
	if inherited.shift != 0 do span.shift = round2(inherited.shift)
	span.align = inherited.align
	if inherited.link != text.link do span.link = inherited.link

	return span
}

// parse_atom reads an atomic inline of a text whose content resolves against parent: a box,
// image or svg sized to its content, placed on the line by its vertical-align.
parse_atom :: proc(
	parser: ^Document_Parser,
	el: ^Html_Node,
	parent: Parent_Context,
	depth: int,
) -> Node {
	atom_context := parent
	atom_context.layout = .Column
	atom_context.align = .Start
	atom_context.flow = true
	atom_context.grid = nil
	atom_context.areas = nil
	atom_context.inner_h = nil
	atom_context.span_box = 0

	if parser.depth + depth + 1 > MAX_DEPTH {
		too_deep(parser)
		return nil
	}

	parsed := parse_element(parser, el, atom_context, depth + 1)
	if len(parsed) != 1 do return nil

	atom_set(parser, el, parsed[0], atom_context)
	if instance, is_instance := parsed[0].(^Instance); is_instance do instance.placed.atom = true

	return parsed[0]
}

// atom_set places node, read from el, on its line of text.
atom_set :: proc(parser: ^Document_Parser, el: ^Html_Node, node: Node, parent: Parent_Context) {
	style := computed(parser, el, parent, discard_scope())
	base := base_of(node)
	base.align_self = nil
	base.valign = {
		shift = round2(baseline_shift(&style, parent.inherit)),
		align = inline_align(style.vertical_align),
	}
	if box, ok := node.(^Box); ok {
		box.inline_block = style.display == "inline-block" && box.layout == .Column
	}
}

preserves_space :: proc(white_space: string) -> bool {
	return white_space == "pre" || white_space == "pre-wrap" || white_space == "break-spaces"
}

// fill_text sets text's content from inline nodes, collapsing white space like CSS and turning
// formatting that differs from text's own style into spans.
fill_text :: proc(
	parser: ^Document_Parser,
	text: ^Text,
	nodes: []^Html_Node,
	parent: Parent_Context,
	scope: Scope,
	depth := 0,
) {
	buffers := &run_buffers
	reused := !buffers.busy
	runs: [dynamic]Run
	if reused {
		buffers.busy = true
		if buffers.runs.allocator.procedure == nil {
			buffers.runs = make([dynamic]Run, 0, 16, runtime.heap_allocator())
		}

		clear(&buffers.runs)
		runs = buffers.runs
	}
	defer if reused {
		buffers.runs = runs
		buffers.busy = false
	}

	text.link = parent.inherit.link
	text.boxes = nil
	collect_runs(parser, text, nodes, parent, scope, &runs, depth)
	set_runs(text, runs[:], scope)
	if text.max_lines == 0 do text.no_wrap = runs_nowrap(runs[:])
}

// runs_nowrap reports runs whose text all stays on one line.
@(private = "file")
runs_nowrap :: proc(runs: []Run) -> bool {
	nowrap := false
	for run in runs {
		blank := run.atom == nil && strings.trim(run.text, CSS_SPACE) == ""
		if blank do continue
		if !run.inherited.nowrap do return false

		nowrap = true
	}

	return nowrap
}

@(private = "file", thread_local)
run_buffers: struct {
	runs: [dynamic]Run,
	busy: bool,
}

@(private = "file", thread_local)
span_buffers: struct {
	spans:  [dynamic]Span,
	ranges: [dynamic][2]int,
	text:   [dynamic]u8,
	busy:   bool,
}

set_runs :: proc(text: ^Text, runs: []Run, scope: Scope) {
	buffers := &span_buffers
	reused := !buffers.busy
	spans: [dynamic]Span
	ranges: [dynamic][2]int
	content: [dynamic]u8
	if reused {
		buffers.busy = true
		if buffers.text.allocator.procedure == nil {
			heap := runtime.heap_allocator()
			buffers.spans = make([dynamic]Span, 0, 16, heap)
			buffers.ranges = make([dynamic][2]int, 0, 16, heap)
			buffers.text = make([dynamic]u8, 0, 256, heap)
		}

		clear(&buffers.spans)
		clear(&buffers.ranges)
		clear(&buffers.text)
		spans = buffers.spans
		ranges = buffers.ranges
		content = buffers.text
	}
	defer if reused {
		buffers.spans = spans
		buffers.ranges = ranges
		buffers.text = content
		buffers.busy = false
	}

	after_space := true
	text.children = nil

	for run in runs {
		if run.hard {
			trim_last_span(&content, ranges[:])
			after_space = true
		}

		start := len(content)
		switch {
		case run.atom != nil:
			append(&content, OBJECT_STRING)
			after_space = false
			append(&text.children, run.atom)
		case run.hard:
			append(&content, run.text)
		case:
			run_text := run.text
			if strings.contains(run_text, OBJECT_STRING) {
				run_text, _ = strings.replace_all(run_text, OBJECT_STRING, "")
			}
			collapse_space(&content, run_text, run.inherited.white_space, &after_space)
			// The node's own transform is kept as a property; a part that differs is baked in.
			if run.inherited.transform != text.transform && len(content) > start {
				context.allocator = context.temp_allocator
				part := apply_transform(string(content[start:]), run.inherited.transform)
				resize(&content, start)
				append(&content, part)
			}
		}

		if len(content) == start do continue

		span := run_span(text, run.inherited)
		span.box = run.box

		span_count := len(spans)
		if span_count > 0 && same_format(spans[span_count - 1], span) {
			ranges[span_count - 1][1] = len(content)
			continue
		}

		append(&spans, span)
		append(&ranges, [2]int{start, len(content)})
	}

	if !preserves_space(last_white_space(runs)) {
		trim_last_span(&content, ranges[:])
	}

	kept := 0
	for span, i in spans {
		if ranges[i][0] == ranges[i][1] {
			continue
		}

		spans[kept] = span
		ranges[kept] = ranges[i]
		kept += 1
	}
	resize(&spans, kept)
	resize(&ranges, kept)

	text.text = ""
	text.spans = nil
	text.folded = nil
	if len(spans) == 0 do return

	all_text := strings.clone(string(content[:]))

	// Formatting shared by all of the text belongs to the node, as Paper does, except what the node
	// cannot take: a vertical-align keyword, and a font size or line height, which would set the
	// line's strut.
	shared := spans[0]
	keep_spans := shared.align != nil || shared.font_size != nil || shared.line_height != nil
	keep_spans ||= shared.box != 0
	for span in spans[1:] {
		keep_spans ||= !same_format(shared, span)
	}
	if keep_spans {
		text.spans = make([dynamic]Span, len(spans), len(spans))
		for &text_span, i in text.spans {
			text_span = spans[i]
			text_span.text = all_text[ranges[i][0]:ranges[i][1]]
		}

		return
	}

	if shared != {} {
		text.folded = new(Folded_Format)
		text.folded^ = {
			base = text.typography,
			span = shared,
		}
	}

	apply_span_format(text, shared)
	text.text = all_text
}

// trim_last_span drops the spaces that end the text, which belong to its last span.
@(private = "file")
trim_last_span :: proc(text: ^[dynamic]u8, ranges: [][2]int) {
	if len(ranges) == 0 do return

	last_idx := len(ranges) - 1
	for len(text) > ranges[last_idx][0] && text[len(text) - 1] == ' ' {
		pop(text)
	}
	ranges[last_idx][1] = len(text)
}

last_white_space :: proc(runs: []Run) -> string {
	if len(runs) == 0 do return "normal"

	return runs[len(runs) - 1].inherited.white_space
}

// apply_span_format moves a span's formatting onto the text, which then owns it.
apply_span_format :: proc(text: ^Text, span: Span) {
	if value, ok := span.font_family.?; ok {
		text.font_family = value
		text.own += {.Font_Family}
	}

	if value, ok := span.font_weight.?; ok {
		text.font_weight = value
		text.own += {.Font_Weight}
	}

	if value, ok := span.italic.?; ok {
		text.italic = value
		text.own += {.Italic}
	}

	if value, ok := span.color.?; ok {
		text.color = value
		text.own += {.Color}
	}

	if value, ok := span.decoration.?; ok {
		text.decoration = value
		text.own += {.Decoration}
	}

	if value, ok := span.font_features.?; ok {
		text.font_features = value
		text.own += {.Font_Features}
	}

	if value, ok := span.font_size.?; ok {
		text.font_size = value
		text.own += {.Font_Size}
	}

	if value, ok := span.letter_spacing.?; ok {
		text.letter_spacing = value
		text.own += {.Letter_Spacing}
	}

	if value, ok := span.word_spacing.?; ok {
		text.word_spacing = value
		text.own += {.Word_Spacing}
	}

	if value, ok := span.shadows.?; ok {
		text.shadows = value
		text.own += {.Shadows}
	}

	if value, ok := span.stroke.?; ok {
		text.stroke = value
		text.own += {.Stroke}
	}

	if value, ok := span.weight_axis.?; ok {
		text.weight_axis = value
		text.own += {.Weight_Axis}
	}
}

// span_for is text styled as typography inside a text styled as base.
span_for :: proc(text: string, typography, base: Typography) -> Span {
	span := Span {
		text = text,
	}

	if typography.font_family != base.font_family {
		span.font_family = typography.font_family
	}
	if typography.font_weight != base.font_weight {
		span.font_weight = typography.font_weight
	}
	if typography.italic != base.italic {
		span.italic = typography.italic
	}
	if typography.color != base.color {
		span.color = typography.color
	}
	if typography.decoration != base.decoration {
		span.decoration = typography.decoration
	}
	if typography.font_features != base.font_features {
		span.font_features = typography.font_features
	}
	if typography.font_size != base.font_size {
		span.font_size = typography.font_size
	}
	if typography.letter_spacing != base.letter_spacing {
		span.letter_spacing = typography.letter_spacing
	}
	if typography.word_spacing != base.word_spacing {
		span.word_spacing = typography.word_spacing
	}
	if typography.shadows != base.shadows {
		span.shadows = typography.shadows
	}
	if typography.stroke != base.stroke {
		span.stroke = typography.stroke
	}
	if typography.weight_axis != base.weight_axis {
		span.weight_axis = typography.weight_axis
	}
	line_height := line_height_of(typography)
	if line_height != line_height_of(base) {
		span.line_height = line_height
	}

	return span
}

// line_height_of is a typography's line height as it was written, which a span of another size
// inherits.
line_height_of :: proc(typography: Typography) -> Line_Height {
	if typography.line_height == 0 || !typography.line_height_px {
		return {value = round4(typography.line_height)}
	}

	return {round2(typography.line_height * typography.font_size), true}
}

same_format :: proc(a, b: Span) -> bool {
	return(
		a.font_family == b.font_family &&
		a.font_weight == b.font_weight &&
		a.italic == b.italic &&
		a.color == b.color &&
		a.decoration == b.decoration &&
		a.font_features == b.font_features &&
		a.font_size == b.font_size &&
		a.line_height == b.line_height &&
		a.letter_spacing == b.letter_spacing &&
		a.word_spacing == b.word_spacing &&
		a.shadows == b.shadows &&
		a.stroke == b.stroke &&
		a.weight_axis == b.weight_axis &&
		a.shift == b.shift &&
		a.align == b.align &&
		a.link == b.link &&
		a.box == b.box \
	)
}

// collapse_space applies CSS white-space processing to one piece of a text, appending it to out.
// after_space tracks, across pieces, whether the text so far ends a line or a collapsible space.
collapse_space :: proc(out: ^[dynamic]u8, text, white_space: string, after_space: ^bool) {
	if preserves_space(white_space) {
		rest := text
		for {
			crlf := strings.index(rest, "\r\n")
			if crlf < 0 do break

			append(out, rest[:crlf])
			append(out, '\n')
			rest = rest[crlf + 2:]
		}
		append(out, rest)

		if text != "" do after_space^ = strings.has_suffix(text, "\n")

		return
	}

	start := len(out)
	keep_breaks := white_space == "pre-line"

	for character in text {
		if keep_breaks && character == '\n' {
			for len(out) > start && out[len(out) - 1] == ' ' {
				pop(out)
			}
			append(out, '\n')
			after_space^ = true
			continue
		}

		if css_is_space(character) {
			if !after_space^ {
				append(out, ' ')
				after_space^ = true
			}
			continue
		}

		bytes, byte_count := utf8.encode_rune(character)
		append(out, ..bytes[:byte_count])
		after_space^ = false
	}
}

apply_transform :: proc(text: string, transform: Text_Transform) -> string {
	switch transform {
	case .Uppercase:
		return strings.to_upper(text)
	case .Lowercase:
		return strings.to_lower(text)

	case .Capitalize:
		runes := utf8_runes(text)
		titled := make([]rune, len(runes))

		for character, i in runes {
			titled[i] = character

			starts_word := i == 0
			if i > 0 {
				previous := runes[i - 1]
				starts_word =
					!unicode.is_letter(previous) && !unicode.is_digit(previous) && previous != '\''
			}
			if starts_word {
				titled[i] = unicode.to_title(character)
			}
		}

		return utf8.runes_to_string(titled)
	case .None:
	}

	return text
}

parse_image :: proc(
	parser: ^Document_Parser,
	el: ^Html_Node,
	style: ^Style,
	parent: Parent_Context,
	scope: Scope,
) -> Node {
	src, _ := html_attr(el, "src")
	src = strings.trim_space(src)
	if src == "" {
		warn(
			scope,
			"src",
			"",
			"<img> needs a src, so it was skipped",
			"use an absolute file path, or add the image with add-image",
		)
		return nil
	}

	image := new(Image)
	image.base = parser_base(parser, el, "Image")
	image.src = src
	check_image_url(src, "src", scope)
	image_box(el, style, image, parent, scope)
	return image
}

// STILL_PREFIX starts the src of a <video> without a poster: the still of its file, which the app
// keeps and the html never names.
STILL_PREFIX :: "video:"

// parse_video reads a <video> as an image, of its poster or its still, that knows the file it plays.
// Its src may be on a <source> inside, as in HTML.
parse_video :: proc(
	parser: ^Document_Parser,
	el: ^Html_Node,
	style: ^Style,
	parent: Parent_Context,
	scope: Scope,
) -> Node {
	video := strings.trim_space(html_attr(el, "src") or_else "")
	for child := el.first_child; child != nil && video == ""; child = child.next_sibling {
		if child.type == .Element && child.data == "source" {
			video = strings.trim_space(html_attr(child, "src") or_else "")
		}
	}

	if !strings.has_prefix(video, "/") || strings.has_prefix(video, "//") {
		warn(
			scope,
			"src",
			video,
			"<video> needs the path of a video file on this Mac, so it was skipped",
			"use an absolute file path to an mp4 or mov",
		)
		return nil
	}

	image := new(Image)
	image.base = parser_base(parser, el, "Video")
	image.video = video
	image.src = strings.trim_space(html_attr(el, "poster") or_else "")
	if image.src == "" {
		image.src = strings.concatenate({STILL_PREFIX, video})
	} else {
		check_image_url(image.src, "poster", scope)
	}

	image_box(el, style, image, parent, scope)
	return image
}

image_box :: proc(
	el: ^Html_Node,
	style: ^Style,
	image: ^Image,
	parent: Parent_Context,
	scope: Scope,
) {
	intrinsic := size_hints(el)
	if image_natural != nil do image.natural, _ = image_natural(image.src)
	apply_image(style, image, parent, intrinsic, scope)

	if _, is_image := image.fill.(Image_Fill); is_image {
		warn(
			scope,
			"background-image",
			"",
			"images have no background image",
			"put the background on a box around the image",
		)
		image.fill = nil
	}
}

// attr_length reads a width or height attribute in px.
attr_length :: proc(el: ^Html_Node, name: string) -> Maybe(f64) {
	value, ok := html_attr(el, name)
	if !ok do return nil

	trimmed := strings.trim_space(value)
	trimmed = strings.trim_suffix(trimmed, "px")

	length, length_ok := css_number(trimmed)
	if !length_ok || length <= 0 || !in_range(length) {
		return nil
	}

	return round2(length)
}

SVG_FALLBACK_SIZE :: 24

// svg_natural is the size an svg asks for: its attributes', or its viewBox's.
svg_natural :: proc(el: ^Html_Node) -> Dimensions {
	intrinsic := [2]Maybe(f64){attr_length(el, "width"), attr_length(el, "height")}
	if view, ok := view_box(el); ok {
		width, has_width := intrinsic[0].?
		height, has_height := intrinsic[1].?

		switch {
		case !has_width && !has_height:
			intrinsic = {view.w, view.h}
		case has_width && !has_height && view.w > 0:
			intrinsic[1] = round2(width * view.h / view.w)
		case has_height && !has_width && view.h > 0:
			intrinsic[0] = round2(height * view.w / view.h)
		}
	}

	natural := Dimensions{SVG_FALLBACK_SIZE, SVG_FALLBACK_SIZE}
	natural.w = intrinsic[0].? or_else natural.w
	natural.h = intrinsic[1].? or_else natural.h

	return natural
}

parse_svg :: proc(
	parser: ^Document_Parser,
	el: ^Html_Node,
	style: ^Style,
	parent: Parent_Context,
	scope: Scope,
) -> Node {
	svg_node := new(SVG)
	svg_node.base = parser_base(parser, el, "svg")
	svg_node.color = style.inherit.typo.color
	svg_node.own_color = style.text.color != nil

	if color_attr, ok := html_attr(el, "color"); ok {
		if strings.contains(color_attr, "var(") {
			color_attr, _ = resolve_decl_vars({"color", color_attr}, style.inherit, scope)
		}
		if parsed, parsed_ok := parse_color(color_attr); parsed_ok {
			svg_node.color = parsed
			svg_node.own_color = true
		}
	}

	natural := svg_natural(el)
	svg_node.natural = natural
	image_natural_base(style, &svg_node.base, parent, size_hints(el), scope)
	apply_paint(style, &svg_node.paint, fixed_size(svg_node.base), scope)
	svg_node.padding = padding_of(style, &svg_node.base, parent) + inside_stroke(svg_node.paint)
	if style.content_box do add_padding_to_sizes(&svg_node.base, svg_node.padding, parent)

	markup, err := svg_markup(
		el,
		decls_of(parser, el),
		svg_node.w.px if svg_node.w.mode == .Fixed else natural.w,
		svg_node.h.px if svg_node.h.mode == .Fixed else natural.h,
		style.inherit,
		scope,
	)
	if err != "" {
		parser.err = err
		return nil
	}

	svg_node.markup = markup

	return svg_node
}

// size_hints are an image's width and height attributes, which size it where its style, auto too,
// doesn't.
size_hints :: proc(el: ^Html_Node) -> [2]Maybe(f64) {
	hints := [2]Maybe(f64){attr_length(el, "width"), attr_length(el, "height")}
	for decl in decls_of_attr(el) {
		switch decl.prop {
		case "width":
			hints[0] = nil
		case "height":
			hints[1] = nil
		}
	}

	return hints
}

view_box :: proc(el: ^Html_Node) -> (Dimensions, bool) {
	value, ok := html_attr(el, "viewBox")
	if !ok do return {}, false

	return view_box_size(value)
}

// view_box_size is the size a viewBox's value gives.
view_box_size :: proc(value: string) -> (Dimensions, bool) {
	is_separator :: proc(character: rune) -> bool {
		return character == ',' || css_is_space(character)
	}

	parts := strings.fields_proc(value, is_separator)
	if len(parts) != 4 do return {}, false

	width, width_ok := css_number(parts[2])
	height, height_ok := css_number(parts[3])
	invalid :=
		!width_ok ||
		!height_ok ||
		width <= 0 ||
		height <= 0 ||
		!in_range(width) ||
		!in_range(height)
	if invalid do return {}, false

	return Dimensions{width, height}, true
}

// parse_rich_text reads the inner HTML of a text node: inline formatting only, with white space
// preserved as in Paper's set_text_content.
parse_rich_text :: proc(src: string, text: ^Text, inherited: Inherited, scope: Scope) -> string {
	fragment, err := parse_fragment(src)
	if err != "" do return err

	inherited := inherited
	inherited.white_space = "pre-wrap"
	text_context := Parent_Context {
		inherit = inherited,
		flow    = true,
	}

	parser := new(Document_Parser)
	parser.warnings = scope.warnings
	nodes := flatten_blocks(fragment[:], scope)

	fill_text(parser, text, nodes[:], text_context, scope)

	return ""
}

// flatten_blocks keeps the inline content of block elements, one line each.
flatten_blocks :: proc(nodes: []^Html_Node, scope: Scope) -> [dynamic]^Html_Node {
	out: [dynamic]^Html_Node
	for node in nodes {
		if node.type != .Element || default_display(node.data) == "inline" {
			append(&out, node)
			continue
		}

		warn(
			scope,
			"",
			"",
			strings.concatenate({"<", node.data, "> is not inline formatting; its text was kept"}),
			"use only b, strong, i, em, u, s, span and br in a text",
		)

		if len(out) > 0 {
			line_break := new(Html_Node)
			line_break.type = .Element
			line_break.data = "br"
			append(&out, line_break)
		}

		for child in flatten_blocks(child_nodes(node), scope) {
			append(&out, child)
		}
	}

	return out
}

quote_family :: proc(family: string) -> string {
	needs_quotes :: proc(character: rune) -> bool {
		return !unicode.is_letter(character) && !unicode.is_digit(character) && character != '-'
	}

	if strings.index_proc(family, needs_quotes) >= 0 {
		return quote_css(family)
	}

	return family
}

// position_of is the position an element's declarations give it: the last valid one.
// inset_axes reports which axes an element sets an inset on: horizontal, vertical.
inset_axes :: proc(decls: []Decl) -> (axes: [2]bool) {
	for decl in decls {
		if trim_lower(decl.value) == "auto" do continue

		switch decl.prop {
		case "inset":
			axes = {true, true}
		case "left", "right", "inset-inline", "inset-inline-start", "inset-inline-end":
			axes[0] = true
		case "top", "bottom", "inset-block", "inset-block-start", "inset-block-end":
			axes[1] = true
		}
	}

	return axes
}

order_of :: proc(decls: []Decl) -> int {
	order := 0
	for decl in decls {
		if decl.prop != "order" do continue
		if value, ok := strconv.parse_int(strings.trim_space(decl.value)); ok do order = value
	}

	return order
}

position_of :: proc(decls: []Decl) -> Positioning {
	position := Positioning.Static
	for decl in decls {
		if decl.prop != "position" do continue
		if keyword, ok := positioning_keyword(trim_lower(decl.value)); ok do position = keyword
	}

	return position
}

positioning_keyword :: proc(value: string) -> (Positioning, bool) {
	switch value {
	case "static":
		return .Static, true
	case "relative":
		return .Relative, true
	case "absolute":
		return .Absolute, true
	case "sticky":
		return .Sticky, true
	case "fixed":
		return .Fixed, true
	}

	return .Static, false
}

// Components.

// HTML lowercases tags and ignores /> on elements it doesn't know, so component tags are
// rewritten before parsing: <Button label="x"/> becomes an instance element that keeps the
// tag's name and closes where the agent closed it. A tag is a component when it is PascalCase,
// or lowercase, not an HTML element and named like a frame of the project.
INSTANCE_TAG :: "designobo-instance"
INSTANCE_TAG_ATTR :: "data-designobo-tag"

is_component_tag :: proc(name: string, lib: ^Library) -> bool {
	if name == "" || !unicode.is_letter(rune(name[0])) {
		return false
	}
	if unicode.is_upper(rune(name[0])) {
		return true
	}
	if lib == nil || html_is_atom(lower(name)) || strings.contains(name, "-") {
		return false
	}

	return len(lib_named(lib, component_key(name))) > 0
}

// rewrite_component_tags marks component tags in src for the HTML parser; quotes, comments and
// svg content pass through as they are.
rewrite_component_tags :: proc(
	src: string,
	lib: ^Library,
	shifts: ^[dynamic]Tag_Shift = nil,
) -> string {
	if !strings.contains(src, "<") do return src

	out: strings.Builder
	started := false
	// kept is where the part of src not yet written to out starts.
	kept := 0
	svg_depth := 0
	cursor := 0

	for cursor < len(src) {
		next_open := strings.index_byte(src[cursor:], '<')
		if next_open < 0 do break

		cursor += next_open

		if strings.has_prefix(src[cursor:], "<!--") {
			comment_end := strings.index(src[cursor + 4:], "-->")
			if comment_end < 0 do break

			cursor += 4 + comment_end + 3
			continue
		}

		closing := strings.has_prefix(src[cursor:], "</")
		start := cursor + 1
		if closing do start += 1

		name_end := start
		for name_end < len(src) && is_tag_char(src[name_end]) {
			name_end += 1
		}
		name := src[start:name_end]

		if len(name) == len("svg") && strings.equal_fold(name, "svg") {
			if closing {
				svg_depth = max(svg_depth - 1, 0)
			} else {
				svg_depth += 1
			}
		}

		if svg_depth > 0 || !is_component_tag(name, lib) {
			cursor += 1
			continue
		}

		tag_end := tag_close(src, name_end)
		if tag_end < 0 {
			cursor += 1
			continue
		}

		if !started {
			out = strings.builder_make(0, len(src) + len(src) / 8)
			started = true
		}
		strings.write_string(&out, src[kept:cursor])

		from := strings.builder_len(out)
		after_tag := tag_end + 1
		if closing {
			strings.write_string(&out, "</" + INSTANCE_TAG + ">")
			if shifts != nil {
				shift := Tag_Shift {
					from  = from,
					to    = strings.builder_len(out),
					start = cursor,
					end   = after_tag,
				}
				append(shifts, shift)
			}

			cursor = after_tag
			kept = cursor
			continue
		}

		attrs := src[name_end:tag_end]
		trimmed := strings.trim_right(attrs, CSS_SPACE)
		self_closing := strings.has_suffix(trimmed, "/")
		if self_closing {
			attrs = trimmed[:len(trimmed) - 1]
		}

		strings.write_string(&out, "<" + INSTANCE_TAG + " " + INSTANCE_TAG_ATTR + `="`)
		strings.write_string(&out, name)
		strings.write_string(&out, `"`)
		strings.write_string(&out, attrs)
		strings.write_string(&out, ">")
		if self_closing {
			strings.write_string(&out, "</" + INSTANCE_TAG + ">")
		}

		if shifts != nil {
			shift := Tag_Shift {
				from  = from,
				to    = strings.builder_len(out),
				start = cursor,
				end   = after_tag,
			}
			append(shifts, shift)
		}

		cursor = after_tag
		kept = cursor
	}

	if !started do return src

	strings.write_string(&out, src[kept:])

	return strings.to_string(out)
}

// Tag_Shift is a component tag rewritten for the parser: where it is in the rewritten text and
// where it was written.
Tag_Shift :: struct {
	from, to, start, end: int,
}

// parse_source parses HTML as written, component tags included, with each element's place in src.
parse_source :: proc(src: string, lib: ^Library) -> ([dynamic]^Html_Node, string) {
	written_offset :: proc(shifts: []Tag_Shift, offset: int) -> int {
		last_before := -1
		for shift, i in shifts {
			if shift.from > offset do break

			last_before = i
		}
		if last_before < 0 do return offset

		shift := shifts[last_before]
		switch {
		case offset >= shift.to:
			return offset - shift.to + shift.end
		case offset == shift.from:
			return shift.start
		}

		return shift.end
	}

	remap :: proc(node: ^Html_Node, shifts: []Tag_Shift) {
		if node.type == .Element {
			node.at = {
				written_offset(shifts, node.at.start),
				written_offset(shifts, node.at.open_end),
				written_offset(shifts, node.at.close_start),
				written_offset(shifts, node.at.end),
			}
		}

		for child := node.first_child; child != nil; child = child.next_sibling {
			remap(child, shifts)
		}
	}

	if len(src) > MAX_HTML_BYTES do return parse_fragment(src)

	shifts: [dynamic]Tag_Shift
	rewritten := rewrite_component_tags(src, lib, &shifts)
	nodes, err := parse_fragment(rewritten)
	if err == "" do expand_icons(nodes[:])
	if err != "" || len(shifts) == 0 {
		return nodes, err
	}

	for node in nodes {
		remap(node, shifts[:])
	}

	return nodes, ""
}

is_tag_char :: proc(c: byte) -> bool {
	is_letter := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
	is_digit := c >= '0' && c <= '9'
	return is_letter || is_digit || c == '-' || c == ':'
}

// tag_close is the index of the > that ends a tag whose attributes start at attrs_start, skipping
// quotes.
tag_close :: proc(src: string, attrs_start: int) -> int {
	cursor := attrs_start
	for {
		cursor = tag_skip(src, cursor)
		if cursor >= len(src) do return -1

		stop := src[cursor]
		switch stop {
		case '>':
			return cursor
		case '<':
			return -1
		case:
			quote_end := strings.index_byte(src[cursor + 1:], stop)
			if quote_end < 0 do return -1

			cursor += quote_end + 2
		}
	}
}

// INSTANCE_ATTRS are an instance element's attributes that are not props.
INSTANCE_ATTRS := map[string]bool {
	"id"              = true,
	"data-name"       = true,
	"style"           = true,
	"of"              = true,
	"slot"            = true,
	"class"           = true,
	INSTANCE_TAG_ATTR = true,
	"hidden"          = true,
	"data-prop"       = true,
	"aria-label"      = true,
	"data-to"         = true,
}

// parse_instance turns an instance element into an instance of its component.
parse_instance :: proc(
	parser: ^Document_Parser,
	el: ^Html_Node,
	parent: Parent_Context,
	depth: int,
) -> Node {
	tag, _ := html_attr(el, INSTANCE_TAG_ATTR)
	of, _ := html_attr(el, "of")
	scope := scope_for(parser, el)
	scope.element = strings.concatenate({"<", tag, ">"})

	component, err := resolve_component(parser.lib, tag, of)
	dangling := false
	if err != "" {
		file_text := strings.trim_suffix(strings.trim_space(of), "-0")
		file, ok := strconv.parse_i64_of_base(file_text, 10)
		if !parser.stored || !ok {
			parser.err = err
			return nil
		}

		// Nothing to read its props and slots against: they stay as written.
		empty := new(Box)
		empty.id = root_id(file)
		component = Component {
			file = file,
			name = tag,
			doc = Document{root = empty},
		}
		dangling = true
	}

	file_id := doc_file_id(parser.doc^)
	if !dangling && uses_file(parser.lib, component.file, file_id, 0) {
		parser.err = fmt.aprintf(
			"%s: <%s> can't go in %s, which it is or places itself",
			ERR_CYCLE,
			tag,
			root_id(file_id),
		)
		return nil
	}

	if !dangling &&
	   !parser.stored &&
	   nesting_depth(parser.lib, component.file, 1) > MAX_INSTANCE_DEPTH {
		parser.err = fmt.aprintf(
			"%s: <%s> places instances more than %d deep",
			ERR_INSTANCE_DEPTH,
			tag,
			MAX_INSTANCE_DEPTH,
		)
		return nil
	}

	signature := signature_of(component.doc)
	instance := new(Instance)
	instance.base = parser_base(parser, el, component.name)
	instance.component = component.file
	instance.tag = tag

	for attr in el.attrs {
		not_a_prop :=
			attr.namespace != "" ||
			INSTANCE_ATTRS[attr.key] ||
			strings.has_prefix(attr.key, "data-") ||
			strings.has_prefix(attr.key, "aria-")
		if not_a_prop do continue

		param, ok := signature_param(signature, attr.key)
		if !ok && parser.stored {
			instance.props[attr.key] = attr.value
			continue
		}

		if !ok {
			parser.err = unknown_param(component.name, signature, attr.key)
			return nil
		}

		value, value_ok := param_value(param, attr.value)
		if !value_ok {
			parser.err = fmt.aprintf(
				"%s: %s=%q of <%s> %s",
				ERR_UNKNOWN_PROP,
				param.name,
				attr.value,
				tag,
				param_expects(param),
			)
			return nil
		}

		word := trim_lower(value)
		is_boolean_word := word == "true" || word == "false"
		if param.type == PARAM_TEXT && is_boolean_word {
			warn(
				scope,
				attr.key,
				value,
				strings.concatenate(
					{param.name, " is a text, so the instance shows the word ", word},
				),
				"pass the text to show; hide its layer with a show/hide prop of the component",
			)
		}

		instance.props[param.name] = value
	}

	style := computed(parser, el, parent, scope)
	apply_base(&style, &instance.base, parent, scope)
	instance.sized_w, instance.sized_h = instance_sized(&style, parent)
	instance.hidden ||= style.display == "none"
	instance.placed = new_clone(
		Placement {
			parent = parent,
			containing = parser.containing,
			decls = slice.clone(decls_of(parser, el)),
			margin = instance.margin,
		},
	)

	for decl in decls_of(parser, el) {
		if styles_root(decl.prop, decl.value) {
			added: map[string]string
			added[decl.prop] = decl.value
			instance.css = merge_css(instance.css, added)
		}
	}

	holders, holders_err := slot_content(parser, el, instance, component, signature, parent, depth)
	if holders_err != "" {
		parser.err = holders_err
		return nil
	}

	instance.children = holders

	return instance
}

// slot_content puts an instance element's children in boxes by the slot they fill: the default
// one, or the one named by their slot attribute.
slot_content :: proc(
	parser: ^Document_Parser,
	el: ^Html_Node,
	instance: ^Instance,
	component: Component,
	signature: Signature,
	parent: Parent_Context,
	depth: int,
) -> (
	[dynamic]Node,
	string,
) {
	order: [dynamic]string
	groups: map[string][dynamic]^Html_Node

	for child in child_nodes(el) {
		if child.type == .Text && strings.trim_space(child.data) == "" {
			continue
		}
		if child.type != .Text && child.type != .Element {
			continue
		}

		name := ""
		if child.type == .Element {
			name, _ = html_attr(child, "slot")
			name = strings.trim_space(name)
		}

		if name not_in groups do append(&order, name)
		group := groups[name]
		append(&group, child)
		groups[name] = group
	}

	if len(order) == 0 do return nil, ""

	component := component
	tree := index_tree(&component.doc)

	holders: [dynamic]Node
	for name in order {
		key := name
		slot, err := slot_layer(component, signature, tree, name)
		if err != "" && parser.stored {
			slot = new(Box)
			err = ""
		}
		if err != "" do return nil, err

		holder := new(Box)
		part := "slot"
		if name != "" {
			if valid_name(name) {
				part = strings.concatenate({"slot-", name})
			} else {
				part = fmt.aprintf("slot%d", len(holders))
			}
		}
		holder.id = inner_id(parser, instance.id, part)

		holder.name = slot_name(name)
		holder.w = SIZE_HUG
		holder.h = SIZE_HUG
		holder.slot = key
		holder.layout = slot.layout
		holder.align = slot.align
		holder.justify = slot.justify
		holder.wrap = slot.wrap
		holder.gap = slot.gap
		holder.padding = slot.padding
		holder.grid = slot.grid
		holder.text_style = slot.text_style

		child_context := box_context(holder, parent)
		child_context.inherit = inherited_with(parent.inherit, holder.text_style)
		child_context.positioned = true

		outer_holder := parser.holder
		parser.holder = holder.id
		defer parser.holder = outer_holder

		component_element := strings.concatenate({"<", component_tag(component.name), ">"})
		component_scope := Scope {
			warnings = parser.warnings,
			element  = component_element,
		}
		holder.children = parse_content(
			parser,
			groups[name][:],
			child_context,
			depth + 1,
			component_scope,
		)

		if parser.err != "" do return nil, parser.err

		append(&holders, holder)
	}

	return holders, ""
}

slot_name :: proc(name: string) -> string {
	if name == "" do return "slot"

	return strings.concatenate({"slot ", name})
}

unknown_param :: proc(name: string, signature: Signature, key: string) -> string {
	if len(signature.params) == 0 {
		return fmt.aprintf(
			"%s %q: %s takes none; mark a layer of it with data-prop=%q",
			ERR_UNKNOWN_PROP,
			key,
			component_tag(name),
			key,
		)
	}

	names: [dynamic]string
	for param in signature.params {
		append(&names, param.name)
	}

	return fmt.aprintf(
		"%s %q: %s takes %s",
		ERR_UNKNOWN_PROP,
		key,
		signature_string(signature, name),
		strings.join(names[:], ", "),
	)
}

unknown_slot :: proc(name: string, signature: Signature, slot: string) -> string {
	if len(signature.slots) == 0 {
		return fmt.aprintf(
			"%s: %s takes no children; mark a box of it with data-slot",
			ERR_UNKNOWN_SLOT,
			component_tag(name),
		)
	}

	named: [dynamic]string
	for signature_slot in signature.slots {
		label := signature_slot
		if label == "" do label = "the default slot (children without slot)"
		append(&named, label)
	}

	what := "default slot"
	if slot != "" {
		what = strings.concatenate({"slot ", slot})
	}

	return fmt.aprintf(
		"%s: %s has no %s; it has %s",
		ERR_UNKNOWN_SLOT,
		component_tag(name),
		what,
		strings.join(named[:], ", "),
	)
}
