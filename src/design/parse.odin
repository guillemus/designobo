#+feature dynamic-literals
package design

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

// Doc_Parser turns one HTML fragment into nodes of doc, numbering them from doc's counter.
Doc_Parser :: struct {
	doc:           ^Document,
	ws:            ^Warnings,
	// reusable are ids of the nodes being replaced: an element that names one keeps it.
	reusable:      map[string]bool,
	// names are the layer names of reusable nodes, kept when an element gives none.
	names:         map[string]string,
	// derived are the reusable texts whose name was made from their old text, so they are named
	// again after their new one.
	derived:       map[string]bool,
	// named are the data-name each kept node's element must have, "" for none.
	named:         map[string]string,
	used:          map[string]bool,
	existing:      map[string]bool,
	viewport:      Dimensions,
	// budget is how many nodes may still be added, depth the depth of the insertion parent.
	budget:        int,
	depth:         int,
	err:           string,
	// styles caches the declarations of each element's style attribute.
	styles:        map[^Html_Node][dynamic]Decl,
	// holder is the element whose content is being read: a text alone in it takes its
	// data-text-id.
	holder:        ^Html_Node,
	// lib resolves component tags; without it they are unknown.
	lib:           ^Library,
	// old_instances are the instances being replaced, whose overrides an element that names one
	// keeps.
	old_instances: map[string]^Instance,
	// by_name are the reusable nodes by data-name, and written counts the names elements without
	// an id give: an element whose name only one old and one new node have keeps the old id, so
	// overrides and settings that point at it survive a rewrite that drops ids.
	by_name:       map[string][dynamic]Node,
	written:       map[string]int,
	// holders are the ids the boxes holding instances' slot content keep, by holder_key.
	holders:       map[string]string,
	// stored reads a frame as the library keeps it: absolute boxes stay where they are written,
	// and what its instances say is kept even when their components no longer take it (a prop,
	// state or slot gone, or the component itself), as it was valid when written.
	stored:        bool,
}

holder_key :: proc(instance, slot: string) -> string {return strings.concatenate({instance, " ", slot})}

// decls_of is the parsed style attribute of el; callers must not modify it.
decls_of :: proc(p: ^Doc_Parser, el: ^Html_Node) -> []Decl {
	if d, ok := p.styles[el]; ok do return d[:]
	style, _ := html_attr(el, "style")
	d := parse_style_attr(style)
	p.styles[el] = d
	return d[:]
}

new_parser :: proc(doc: ^Document, t: ^Tree, ws: ^Warnings, removed: int, parent_depth: int) -> ^Doc_Parser {
	p := new(Doc_Parser)
	p.doc, p.ws = doc, ws
	heap := runtime.heap_allocator()
	p.existing = make(map[string]bool, len(t.nodes), heap)
	p.reusable = make(map[string]bool, allocator = heap)
	p.used = make(map[string]bool, allocator = heap)
	p.styles = make(map[^Html_Node][dynamic]Decl, allocator = heap)
	for id in t.nodes do p.existing[id] = true
	p.viewport = Dimensions{doc.root.w.px, doc.root.h.px}
	p.budget = MAX_NODES - (len(t.nodes) - removed)
	p.depth = parent_depth
	return p
}

// parser_free gives back the parser's lookups, which nothing keeps once it is done.
parser_free :: proc(p: ^Doc_Parser) {
	delete(p.existing)
	delete(p.reusable)
	delete(p.used)
	delete(p.styles)
}

parse_fragment :: proc(src: string) -> ([dynamic]^Html_Node, string) {
	if len(src) > MAX_HTML_BYTES {
		return nil, err_limit(
			"the HTML is %d KiB, over the limit of %d KiB per write; write it in smaller parts",
			len(src) >> 10,
			MAX_HTML_BYTES >> 10,
		)
	}
	if !utf8.valid_string(src) do return nil, "the HTML is not valid UTF-8"
	return html_parse_fragment(src)
}

// parse converts a fragment into the children of a box whose context is ctx.
parse_html :: proc(p: ^Doc_Parser, src: string, ctx: Parent_Ctx) -> ([dynamic]Node, string) {
	fragment, err := parse_source(src, p.lib)
	if err != "" do return nil, err
	if len(p.by_name) > 0 do p.written = written_names(fragment[:])

	// Whatever is written into is taken as positioned: its CSS is not known here.
	ctx := ctx
	ctx.positioned = true
	nodes := parse_content(p, fragment[:], ctx, 1, Scope{ws = p.ws, element = "html"})
	if p.err != "" do return nil, p.err
	if len(nodes) == 0 {
		return nil, strings.concatenate(
			{ERR_NO_NODES, `: write at least one element, such as <div style="...">…</div>`},
		)
	}
	return nodes, ""
}

scope_for :: proc(p: ^Doc_Parser, el: ^Html_Node) -> Scope {
	return Scope{ws = p.ws, node = el}
}

describe_node :: proc(el: ^Html_Node) -> string {
	id, _ := html_attr(el, "id")
	name, _ := html_attr(el, "data-name")
	text: string
	if id == "" && name == "" do text = text_content(el)
	return describe_element(el.data, id, name, text)
}

text_content :: proc(n: ^Html_Node) -> string {
	b := strings.builder_make()
	rec :: proc(b: ^strings.Builder, n: ^Html_Node) {
		if n.type == .Text do strings.write_string(b, n.data)
		for c := n.first_child; c != nil; c = c.next_sibling do rec(b, c)
	}

	rec(&b, n)
	return strings.to_string(b)
}

child_nodes :: proc(n: ^Html_Node) -> []^Html_Node {
	count := 0
	for c := n.first_child; c != nil; c = c.next_sibling do count += 1
	if count == 0 do return nil
	out := make([]^Html_Node, count)
	i := 0
	for c := n.first_child; c != nil; c = c.next_sibling {
		out[i] = c
		i += 1
	}
	return out
}

// parse_content converts the children of a container. In a flex container every element and
// every text run is its own item; in a block container consecutive inline content becomes one
// text.
parse_content :: proc(p: ^Doc_Parser, nodes: []^Html_Node, ctx: Parent_Ctx, depth: int, sc: Scope) -> [dynamic]Node {
	out: [dynamic]Node
	pending: [dynamic]^Html_Node
	flush :: proc(p: ^Doc_Parser, out: ^[dynamic]Node, pending: ^[dynamic]^Html_Node, ctx: Parent_Ctx, depth: int) {
		if len(pending) == 0 do return
		if text := anonymous_text(p, pending[:], ctx, depth); text != nil do append(out, text)
		pending^ = nil
	}

	if ctx.flow do warn_inline_boxes(p, nodes, ctx, sc)

	for n in nodes {
		if p.err != "" do return nil
		#partial switch n.type {
		case .Text:
			if ctx.flow {
				append(&pending, n)
				continue
			}

			if strings.trim_space(n.data) == "" do continue
			if text := anonymous_text(p, {n}, ctx, depth); text != nil do append(&out, text)

		case .Element:
			if ctx.flow && is_inline_content(p, n, ctx) {
				append(&pending, n)
				continue
			}
			flush(p, &out, &pending, ctx, depth)
			for node in parse_element(p, n, ctx, depth) do append(&out, node)
		}
	}

	flush(p, &out, &pending, ctx, depth)

	if len(out) > 1 {
		for n in out {
			text, ok := n.(^Text)
			if !ok || text.at != {} do continue
			warn(
				sc,
				"",
				"",
				strings.concatenate({"the text \"", preview(plain_text(text), 30), "\" sits beside elements, so it has no layer of its own"}),
				"put it in its own element, such as a <span> or a <p>",
			)
			break
		}
	}
	return out
}

// warn_inline_boxes reports inline boxes that CSS would place on a line with their neighbours: a
// block container stacks every box.
warn_inline_boxes :: proc(p: ^Doc_Parser, nodes: []^Html_Node, ctx: Parent_Ctx, sc: Scope) {
	boxes, inline_text := 0, false

	for n in nodes {
		switch {
		case n.type == .Text:
			inline_text = inline_text || strings.trim_space(n.data) != ""
		case n.type != .Element:
		case is_inline_content(p, n, ctx):
			inline_text = inline_text || strings.trim_space(text_content(n)) != ""
		case is_inline_box(p, n, ctx):
			boxes += 1
		}
	}

	if boxes >= 2 || boxes == 1 && inline_text {
		warn(
			sc,
			"display",
			"inline",
			"inline elements with a box or a size are placed on their own line here",
			"put display: flex on the parent to place them in a row",
		)
	}
}

computed :: proc(p: ^Doc_Parser, el: ^Html_Node, ctx: Parent_Ctx, sc: Scope, set: ^map[string]bool = nil) -> Style {
	return compute_style(el.data, decls_of(p, el), ctx, sc, set)
}

SKIPPED_TAGS := map[string][2]string {
	"style"    = {"<style> is not supported", "write every style inline in style=\"…\""},
	"script"   = {"scripts do not run in a design", ""},
	"link"     = {"stylesheets are not supported", "write every style inline in style=\"…\""},
	"input"    = {"form controls are not supported", "draw it with a div, a border and a text"},
	"textarea" = {"form controls are not supported", "draw it with a div, a border and a text"},
	"select"   = {"form controls are not supported", "draw it with a div, a border and a text"},
	"iframe"   = {"iframes are not supported", "use an img"},
	"video"    = {"video is not supported", "use an img of a still of it"},
	"audio"    = {"audio is not supported", ""},
	"canvas"   = {"canvas is not supported", "use an img or an svg"},
	"object"   = {"embedded objects are not supported", "use an img or an svg"},
	"embed"    = {"embedded objects are not supported", "use an img or an svg"},
	"picture"  = {"<picture> is not supported", "use an img"},
	"table"    = {"tables are not supported", "use flex rows and columns"},
}

META_TAGS := map[string]bool {
	"head"     = true,
	"meta"     = true,
	"title"    = true,
	"base"     = true,
	"noscript" = true,
	"template" = true,
}

// is_inline_content reports an element that flows as part of a text: inline, without a box,
// holding only text and other inline content.
is_inline_content :: proc(p: ^Doc_Parser, el: ^Html_Node, ctx: Parent_Ctx) -> bool {
	if el.data == "br" do return true
	if el.data in SKIPPED_TAGS || META_TAGS[el.data] do return false
	style := computed(p, el, ctx, discard_scope())
	st := &style

	// An absolutely positioned element leaves the text: CSS makes it a block.
	if st.display != "inline" || style_has_box(st) || st.position == "absolute" do return false

	child_ctx := ctx
	child_ctx.inherit = st.inherit

	for c := el.first_child; c != nil; c = c.next_sibling {
		if c.type == .Element && !is_inline_content(p, c, child_ctx) do return false
	}

	return true
}

is_inline_box :: proc(p: ^Doc_Parser, el: ^Html_Node, ctx: Parent_Ctx) -> bool {
	style := computed(p, el, ctx, discard_scope())
	st := &style
	return style_is_inline_level(st) && st.display != "none"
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
is_empty_text :: proc(el: ^Html_Node, st: ^Style) -> bool {
	if !TEXT_TAGS[el.data] || st.width != nil || st.height != nil do return false
	for c := el.first_child; c != nil; c = c.next_sibling do if c.type == .Element do return false
	return true
}

// is_text_only reports an element whose content is a text: some text, and only inline content.
is_text_only :: proc(p: ^Doc_Parser, el: ^Html_Node, st: ^Style, ctx: Parent_Ctx) -> bool {
	if strings.trim(text_content(el), " \t\n\r\f") == "" && !is_empty_text(el, st) do return false

	child_ctx := ctx
	child_ctx.inherit = st.inherit

	for c := el.first_child; c != nil; c = c.next_sibling {
		if c.type == .Element && !is_inline_content(p, c, child_ctx) do return false
	}

	return true
}

@(private = "file")
too_deep :: proc(p: ^Doc_Parser) {
	p.err = err_limit("elements nest more than %d levels deep; flatten the structure", MAX_DEPTH)
}

parse_element :: proc(p: ^Doc_Parser, el: ^Html_Node, ctx: Parent_Ctx, depth: int) -> []Node {
	ctx := ctx
	sc := scope_for(p, el)
	tag := el.data

	if META_TAGS[tag] {
		warn(sc, "", "", strings.concatenate({"<", tag, "> was ignored"}), "write only the visible elements")
		return nil
	}

	if skipped, ok := SKIPPED_TAGS[tag]; ok {
		warn(sc, "", "", skipped[0], skipped[1])
		return nil
	}

	if tag == "br" do return nil
	if tag == INSTANCE_TAG {
		if p.depth + depth > MAX_DEPTH {
			too_deep(p)
			return nil
		}

		if node := parse_instance(p, el, ctx, depth); node != nil && p.err == "" do return slice.clone([]Node{node})
		return nil
	}

	if _, ok := html_attr(el, "class"); ok {
		warn(sc, "class", "", "classes are not supported", "write every style inline in style=\"…\"")
	}

	decls := decls_of(p, el)
	if tag == "svg" {
		kept: [dynamic]Decl
		for d in decls do if !SVG_PAINT_PROPS[d.prop] do append(&kept, d)
		decls = kept[:]
	}

	if position_of(decls) == "absolute" && !ctx.positioned {
		warn(
			sc,
			"position",
			"absolute",
			"its parent has no position, so a browser would place it against another box",
			"give its parent position: relative, or move it",
		)
	}

	style := compute_style(tag, decls, ctx, sc)
	st := &style
	// A display: none element is a hidden layer laid out as without it, for a state to show.
	hide := st.display == "none"

	if hide {
		kept: [dynamic]Decl
		for d in decls do if d.prop != "display" do append(&kept, d)
		decls = kept[:]
		st^ = compute_style(tag, decls, ctx, discard_scope())
	}

	if st.display == "contents" {
		warn(sc, "display", "contents", "display: contents is not supported", "drop the element and keep its children")
		return nil
	}

	if p.depth + depth > MAX_DEPTH {
		too_deep(p)
		return nil
	}

	ctx.inline = ctx.flow && style_is_inline_level(st)

	_, slot := html_attr(el, "data-slot")
	textual :=
		!style_is_flex(st) &&
		!style_is_grid(st) &&
		!slot &&
		tag != "img" &&
		tag != "svg" &&
		tag != "hr" &&
		is_text_only(p, el, st, ctx)

	if st.ellipsis && !textual do check_ellipsis(st, false, sc)

	node: Node
	switch {
	case tag == "img":
		node = parse_image(p, el, st, ctx, sc)

	case tag == "svg":
		node = parse_svg(p, el, st, ctx, sc)

	case tag == "hr":
		r := new(Rect)
		r.base = parser_base(p, el, "Divider")
		apply_rect(st, r, ctx, sc, true)
		node = r

	case textual:
		node = text_element(p, el, st, ctx, depth, sc)

	case:
		f := new(Box)
		f.base = parser_base(p, el, box_name(tag))
		apply_box(st, f, ctx, sc)
		f.hidden = f.hidden || hide

		if slot {
			name, _ := html_attr(el, "data-slot")
			f.slot = strings.trim_space(name)
		}

		child_ctx := parser_child_ctx(f, st, ctx)
		holder := p.holder
		p.holder = el
		f.children = parse_content(p, child_nodes(el), child_ctx, depth + 1, sc)
		p.holder = holder

		node = f
	}

	if node == nil || p.err != "" do return nil

	if hide do base_of(node).hidden = true

	warn_inert(node, decls, sc, false)
	return slice.clone([]Node{node})
}

only_text_decls :: proc(decls: []Decl) -> bool {
	for d in expand(decls, discard_scope()) do if !TEXT_PROPS[d.prop] do return false
	return true
}

parser_child_ctx :: proc(f: ^Box, st: ^Style, ctx: Parent_Ctx) -> Parent_Ctx {
	child := box_ctx(f, ctx)
	child.inherit = st.inherit
	child.flow = !style_is_flex(st) && !style_is_grid(st)
	child.positioned = st.position == "relative" || st.position == "absolute"
	return child
}

// parser_base starts a node for an element: its id and layer name.
parser_base :: proc(p: ^Doc_Parser, el: ^Html_Node, fallback_name: string) -> Base {
	fallback_name := fallback_name
	id := id_for(p, el)
	name := name_for(el, "") if el != nil else ""

	if old, ok := p.names[id]; ok && p.reusable[id] {
		switch {
		case p.derived[id] && (name == "" || name == old):
			name = ""
			p.named[id] = ""
		case name == "":
			if old != fallback_name do p.named[id] = old
			fallback_name = old
		}
	}

	b := Base {
		id   = id,
		name = name if name != "" else fallback_name,
		w    = SIZE_HUG,
		h    = SIZE_HUG,
	}

	if el == nil do return b
	b.at = el.src
	if prop, ok := html_attr(el, "data-prop"); ok {
		prop := strings.trim_space(prop)
		if valid_name(prop) {
			b.prop = prop
		} else {
			warn(scope_for(p, el), "data-prop", prop, "a prop is a name like label or showIcon, so it was dropped", "")
		}
	}

	_, b.hidden = html_attr(el, "hidden")

	if to, ok := html_attr(el, "data-to"); ok {
		b.to = strings.trim_space(to)
		if len(b.to) > 100 {
			b.to = ""
			warn(scope_for(p, el), "data-to", to, "names a state such as view=table or a frame, so it was dropped", "")
		}
	}

	return b
}

// inner_id is the id of a node an element holds without being it, kept in its attribute attr.
inner_id :: proc(p: ^Doc_Parser, el: ^Html_Node, attr: string, k := 0) -> string {
	if el != nil {
		if ids, ok := html_attr(el, attr); ok {
			fields := strings.fields(ids, context.temp_allocator)
			if k < len(fields) {
				id := strings.clone(fields[k])
				if p.reusable[id] && !p.used[id] && p.budget > 0 {
					p.budget -= 1
					p.used[id] = true
					return id
				}
			}
		}
	}
	return id_for(p, nil)
}

id_for :: proc(p: ^Doc_Parser, el: ^Html_Node) -> string {
	if p.budget <= 0 {
		p.err = err_limit("the frame would have more than %d nodes; split the design into more frames", MAX_NODES)
		return ""
	}
	p.budget -= 1

	if el != nil {
		id, _ := html_attr(el, "id")
		// get_html of a state's card writes its ids with the state, which names the same layers.
		id, _ = split_state_id(id)
		if id == "" do id = id_by_name(p, el)

		if p.reusable[id] && !p.used[id] {
			p.used[id] = true
			return id
		}

		if p.existing[id] || p.used[id] {
			warn(
				scope_for(p, el),
				"id",
				id,
				"that node is already in the frame, so this element got a new id",
				"use move_nodes or duplicate_nodes to reuse a node",
			)
		}
	}

	return alloc_id(p.doc)
}

// id_by_name is the id of the replaced node an element without id takes by its data-name.
id_by_name :: proc(p: ^Doc_Parser, el: ^Html_Node) -> string {
	name, ok := html_attr(el, "data-name")
	if !ok do return ""

	name = clean_name(name)
	old := p.by_name[name]
	if name == "" || len(old) != 1 || p.written[name] != 1 do return ""

	_, was_instance := old[0].(^Instance)
	if was_instance != (el.data == INSTANCE_TAG) do return ""
	return base_of(old[0]).id
}

written_names :: proc(fragment: []^Html_Node) -> map[string]int {
	counts: map[string]int
	visit :: proc(counts: ^map[string]int, n: ^Html_Node) {
		if n.type == .Element {
			name, named := html_attr(n, "data-name")
			if _, has_id := html_attr(n, "id"); named && !has_id do counts[clean_name(name)] += 1
		}
		for child := n.first_child; child != nil; child = child.next_sibling do visit(counts, child)
	}

	for n in fragment do visit(&counts, n)
	return counts
}

name_for :: proc(el: ^Html_Node, fallback: string) -> string {
	for key in ([]string{"data-name", "aria-label", "alt"}) {
		if name, ok := html_attr(el, key); ok && strings.trim_space(name) != "" do return clean_name(name)
	}

	if id, ok := html_attr(el, "id"); ok && strings.trim_space(id) != "" {
		if _, _, err := parse_node_id(id); err != "" do return clean_name(id)
	}

	return fallback
}

clean_name :: proc(name: string) -> string {
	name := name
	if !is_clean(name) do name = strings.join(strings.fields(name)[:], " ")
	if utf8.rune_count(name) > MAX_NAME_RUNES {
		runes := utf8_runes(name)
		name = utf8.runes_to_string(runes[:MAX_NAME_RUNES])
	}
	return name
}

// is_clean reports a name with no space at its ends and single spaces between its words.
@(private = "file")
is_clean :: proc(name: string) -> bool {
	after_space := true
	for r in name {
		if !unicode.is_space(r) {
			after_space = false
			continue
		}
		if r != ' ' || after_space do return false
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

text_name :: proc(text: string) -> string {
	name := preview(text, 40)
	if name == "" do return "Text"
	return name
}

@(private = "file")
new_text :: proc(p: ^Doc_Parser, in_: Inherited, holder: ^Html_Node) -> ^Text {
	t := new(Text)
	t.id = inner_id(p, holder, "data-text-id")
	t.w, t.h = SIZE_HUG, SIZE_HUG
	t.typography = inherited_typography(in_)
	t.transform = in_.transform
	return t
}

// text_element is an element holding only text. A text has no box, so an element that paints
// one becomes a box around its text.
text_element :: proc(p: ^Doc_Parser, el: ^Html_Node, st: ^Style, ctx: Parent_Ctx, depth: int, sc: Scope) -> Node {
	if !style_has_box(st) {
		t := new(Text)
		t.base = parser_base(p, el, "")
		apply_text(st, t, ctx, sc)
		text_ctx := ctx
		text_ctx.inherit = st.inherit
		fill_text(p, t, child_nodes(el), text_ctx, sc)
		if t.name == "" do t.name = text_name(plain_text(t))
		return t
	}

	// Named after its text like a text would be, not after its tag: it is the text's layer.
	f := new(Box)
	f.base = parser_base(p, el, "")
	apply_box(st, f, ctx, sc)
	child_ctx := parser_child_ctx(f, st, ctx)

	if p.depth + depth + 1 > MAX_DEPTH {
		too_deep(p)
		return nil
	}

	t := new_text(p, st.inherit, el)
	t.max_lines = style_max_lines(st)
	t.no_wrap = st.nowrap && t.max_lines == 0
	if st.ellipsis do check_ellipsis(st, true, sc)
	fill_text(p, t, child_nodes(el), child_ctx, sc)
	t.name = text_name(plain_text(t))
	if f.name == "" do f.name = t.name
	append(&f.children, t)
	return f
}

anonymous_text :: proc(p: ^Doc_Parser, nodes: []^Html_Node, ctx: Parent_Ctx, depth: int) -> Node {
	if strings.trim_space(text_of(nodes)) == "" && !has_preserved_space(nodes, ctx.inherit) do return nil

	if p.depth + depth > MAX_DEPTH {
		too_deep(p)
		return nil
	}

	t := new_text(p, ctx.inherit, p.holder)
	fill_text(p, t, nodes, ctx, Scope{ws = p.ws, element = "text"})
	if plain_text(t) == "" do return nil
	t.name = text_name(plain_text(t))
	return t
}

text_of :: proc(nodes: []^Html_Node) -> string {
	b := strings.builder_make()

	for n in nodes {
		if n.type == .Text {
			strings.write_string(&b, n.data)
			continue
		}
		strings.write_string(&b, text_content(n))
	}

	return strings.to_string(b)
}

has_preserved_space :: proc(nodes: []^Html_Node, in_: Inherited) -> bool {
	return preserves_space(in_.white_space) && text_of(nodes) != ""
}

// Run is a piece of text with the style it inherits.
Run :: struct {
	text: string,
	in_:  Inherited,
	// hard is a <br>.
	hard: bool,
}

collect_runs :: proc(p: ^Doc_Parser, nodes: []^Html_Node, ctx: Parent_Ctx, sc: Scope, runs: ^[dynamic]Run) {
	for n in nodes {
		#partial switch n.type {
		case .Text:
			append(runs, Run{text = n.data, in_ = ctx.inherit})

		case .Element:
			if n.data == "br" {
				append(runs, Run{text = "\n", in_ = ctx.inherit, hard = true})
				continue
			}

			el := scope_for(p, n)
			if _, ok := html_attr(n, "class"); ok {
				warn(el, "class", "", "classes are not supported", "write every style inline in style=\"…\"")
			}

			set := make(map[string]bool, context.temp_allocator)
			st := computed(p, n, ctx, el, &set)

			for prop in sorted_keys(set) {
				if !TEXT_PROPS[prop] && prop != "display" {
					warn(
						el,
						prop,
						"",
						"has no effect on inline text",
						"make it its own element inside a flex row to give it a box or a size",
					)
				}
			}

			if st.display == "none" do continue
			child_ctx := ctx
			child_ctx.inherit = st.inherit
			collect_runs(p, child_nodes(n), child_ctx, sc, runs)
		}
	}
}

preserves_space :: proc(white_space: string) -> bool {
	return white_space == "pre" || white_space == "pre-wrap" || white_space == "break-spaces"
}

// fill_text sets t's content from inline nodes, collapsing white space like CSS and turning
// formatting that differs from t's own style into spans.
fill_text :: proc(p: ^Doc_Parser, t: ^Text, nodes: []^Html_Node, ctx: Parent_Ctx, sc: Scope) {
	bufs := &run_buffers
	reused := !bufs.busy
	runs: [dynamic]Run
	if reused {
		bufs.busy = true
		if bufs.runs.allocator.procedure == nil do bufs.runs = make([dynamic]Run, 0, 16, runtime.heap_allocator())
		clear(&bufs.runs)
		runs = bufs.runs
	}
	defer if reused {
		bufs.runs = runs
		bufs.busy = false
	}

	collect_runs(p, nodes, ctx, sc, &runs)
	set_runs(t, runs[:], sc)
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
	sizes:  [dynamic][3]f64,
	text:   [dynamic]u8,
	busy:   bool,
}

set_runs :: proc(t: ^Text, runs: []Run, sc: Scope) {
	bufs := &span_buffers
	reused := !bufs.busy
	spans: [dynamic]Span
	ranges: [dynamic][2]int
	sizes: [dynamic][3]f64
	text: [dynamic]u8
	if reused {
		bufs.busy = true
		if bufs.text.allocator.procedure == nil {
			heap := runtime.heap_allocator()
			bufs.spans = make([dynamic]Span, 0, 16, heap)
			bufs.ranges = make([dynamic][2]int, 0, 16, heap)
			bufs.sizes = make([dynamic][3]f64, 0, 16, heap)
			bufs.text = make([dynamic]u8, 0, 256, heap)
		}
		clear(&bufs.spans)
		clear(&bufs.ranges)
		clear(&bufs.sizes)
		clear(&bufs.text)
		spans, ranges, sizes, text = bufs.spans, bufs.ranges, bufs.sizes, bufs.text
	}
	defer if reused {
		bufs.spans, bufs.ranges, bufs.sizes, bufs.text = spans, ranges, sizes, text
		bufs.busy = false
	}

	after_space := true

	for r in runs {
		if r.hard {
			trim_last_span(&text, ranges[:])
			after_space = true
		}

		start := len(text)
		if r.hard {
			append(&text, r.text)
		} else {
			collapse_space(&text, r.text, r.in_.white_space, &after_space)
			// The node's own transform is kept as a property; a part that differs is baked in.
			if r.in_.transform != t.transform && len(text) > start {
				context.allocator = context.temp_allocator
				part := apply_transform(string(text[start:]), r.in_.transform)
				resize(&text, start)
				append(&text, part)
			}
		}

		if len(text) == start do continue

		span := span_for("", inherited_typography(r.in_), t.typography)
		append(&sizes, sizing_of(inherited_typography(r.in_)))

		if n := len(spans); n > 0 && same_format(spans[n - 1], span) {
			ranges[n - 1][1] = len(text)
			continue
		}
		append(&spans, span)
		append(&ranges, [2]int{start, len(text)})
	}

	if !preserves_space(last_white_space(runs)) do trim_last_span(&text, ranges[:])

	kept := 0
	for s, i in spans {
		if ranges[i][0] == ranges[i][1] do continue
		spans[kept], ranges[kept] = s, ranges[i]
		kept += 1
	}
	resize(&spans, kept)
	resize(&ranges, kept)

	fit_sizing(t, sizes[:], sc)

	if strings.index_proc(string(text[:]), is_emoji) >= 0 {
		warn(sc, "", "", "emoji are drawn as plain one-colour glyphs, if at all", "use an inline svg icon instead")
	}

	t.text, t.spans = "", nil
	if len(spans) == 0 do return

	all := strings.clone(string(text[:]))

	// Formatting shared by all of the text belongs to the node, as Paper does.
	shared := spans[0]
	for s in spans[1:] {
		if !same_format(shared, s) {
			t.spans = make([dynamic]Span, len(spans), len(spans))
			for &out, i in t.spans {
				out = spans[i]
				out.text = all[ranges[i][0]:ranges[i][1]]
			}
			return
		}
	}

	apply_span_format(t, shared)
	t.text = all
}

// trim_last_span drops the spaces that end the text, which belong to its last span.
@(private = "file")
trim_last_span :: proc(text: ^[dynamic]u8, ranges: [][2]int) {
	n := len(ranges)
	if n == 0 do return
	for len(text) > ranges[n - 1][0] && text[len(text) - 1] == ' ' do pop(text)
	ranges[n - 1][1] = len(text)
}

// is_emoji reports pictographs and the emoji presentation selector; the canvas has no colour
// emoji font.
is_emoji :: proc(r: rune) -> bool {
	return (r >= 0x1F000 && r <= 0x1FAFF) || r == 0xFE0F
}

last_white_space :: proc(runs: []Run) -> string {
	if len(runs) == 0 do return "normal"
	return runs[len(runs) - 1].in_.white_space
}

// apply_span_format moves a span's formatting onto the text, which then owns it.
apply_span_format :: proc(t: ^Text, s: Span) {
	if v, ok := s.font_family.?; ok {
		t.font_family = v
		t.own += {.Font_Family}
	}

	if v, ok := s.font_weight.?; ok {
		t.font_weight = v
		t.own += {.Font_Weight}
	}

	if v, ok := s.italic.?; ok {
		t.italic = v
		t.own += {.Italic}
	}

	if v, ok := s.color.?; ok {
		t.color = v
		t.own += {.Color}
	}

	if v, ok := s.decoration.?; ok {
		t.decoration = v
		t.own += {.Decoration}
	}

	if v, ok := s.font_features.?; ok {
		t.font_features = v
		t.own += {.Font_Features}
	}
}

// sizing_of is the part of a typography a span cannot carry: size, line height, letter spacing.
sizing_of :: proc(ty: Typography) -> [3]f64 {
	return {ty.font_size, round4(ty.line_height), ty.letter_spacing}
}

// fit_sizing gives t the size shared by all of its text. Parts that differ in size cannot be
// spans, so they use the text's.
fit_sizing :: proc(t: ^Text, sizes: [][3]f64, sc: Scope) {
	own := sizing_of(t.typography)
	differs, mixed := false, false

	for size in sizes {
		differs = differs || size != own
		mixed = mixed || size != sizes[0]
	}

	switch {
	case !differs:
	case mixed:
		warn(
			sc,
			"font-size",
			"",
			"parts of a text can only differ in font-weight, font-style, font-family, color and text-decoration; the parts that differ in size, line height or letter spacing use the text's",
			"make the part its own text element inside a flex row",
		)

	case:
		t.font_size, t.line_height, t.letter_spacing = sizes[0][0], sizes[0][1], sizes[0][2]
		t.own += {.Font_Size, .Line_Height, .Letter_Spacing}
	}
}

// span_for is text styled as typo inside a text styled as base.
span_for :: proc(text: string, typo, base: Typography) -> Span {
	span := Span {
		text = text,
	}

	if typo.font_family != base.font_family do span.font_family = typo.font_family
	if typo.font_weight != base.font_weight do span.font_weight = typo.font_weight
	if typo.italic != base.italic do span.italic = typo.italic
	if typo.color != base.color do span.color = typo.color
	if typo.decoration != base.decoration do span.decoration = typo.decoration
	if typo.font_features != base.font_features do span.font_features = typo.font_features

	return span
}

same_format :: proc(a, b: Span) -> bool {
	return(
		a.font_family == b.font_family &&
		a.font_weight == b.font_weight &&
		a.italic == b.italic &&
		a.color == b.color &&
		a.decoration == b.decoration &&
		a.font_features == b.font_features \
	)
}

// collapse_space applies CSS white-space processing to one piece of a text, appending it to out.
// after_space tracks, across pieces, whether the text so far ends a line or a collapsible space.
collapse_space :: proc(out: ^[dynamic]u8, text, white_space: string, after_space: ^bool) {
	if preserves_space(white_space) {
		rest := text
		for {
			i := strings.index(rest, "\r\n")
			if i < 0 do break
			append(out, rest[:i])
			append(out, '\n')
			rest = rest[i + 2:]
		}
		append(out, rest)
		if text != "" do after_space^ = strings.has_suffix(text, "\n")
		return
	}

	start := len(out)
	keep_breaks := white_space == "pre-line"

	for r in text {
		if keep_breaks && r == '\n' {
			for len(out) > start && out[len(out) - 1] == ' ' do pop(out)
			append(out, '\n')
			after_space^ = true
			continue
		}

		if css_is_space(r) {
			if !after_space^ {
				append(out, ' ')
				after_space^ = true
			}
			continue
		}

		bytes, n := utf8.encode_rune(r)
		append(out, ..bytes[:n])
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
		out := make([]rune, len(runes))

		for r, i in runes {
			out[i] = r
			if i == 0 || !unicode.is_letter(runes[i - 1]) && !unicode.is_digit(runes[i - 1]) && runes[i - 1] != '\'' {
				out[i] = unicode.to_title(r)
			}
		}

		return utf8.runes_to_string(out)
	case .None:
	}

	return text
}

parse_image :: proc(p: ^Doc_Parser, el: ^Html_Node, st: ^Style, ctx: Parent_Ctx, sc: Scope) -> Node {
	src, _ := html_attr(el, "src")
	src = strings.trim_space(src)
	if src == "" {
		warn(
			sc,
			"src",
			"",
			"<img> needs a src, so it was skipped",
			"upload the image with upload_file and use its URL",
		)
		return nil
	}

	img := new(Image)
	img.base = parser_base(p, el, "Image")
	img.src = src
	apply_image(st, img, ctx, {attr_length(el, "width"), attr_length(el, "height")}, sc)
	check_image_url(src, "src", sc)

	if img.fill != nil {
		warn(sc, "background", "", "images have no background", "put the background on a box around the image")
		img.fill = nil
	}

	return img
}

// attr_length reads a width or height attribute in px.
attr_length :: proc(el: ^Html_Node, name: string) -> Maybe(f64) {
	value, ok := html_attr(el, name)
	if !ok do return nil

	trimmed := strings.trim_space(value)
	trimmed = strings.trim_suffix(trimmed, "px")

	v, vok := css_number(trimmed)
	if !vok || v <= 0 || !in_range(v) do return nil

	return round2(v)
}

parse_svg :: proc(p: ^Doc_Parser, el: ^Html_Node, st: ^Style, ctx: Parent_Ctx, sc: Scope) -> Node {
	s := new(SVG)
	s.base = parser_base(p, el, "svg")
	s.color, s.own_color = st.inherit.typo.color, st.text.color != nil

	if c, ok := html_attr(el, "color"); ok {
		if parsed, pok := parse_color(c); pok do s.color, s.own_color = parsed, true
	}

	apply_base(st, &s.base, ctx, sc)
	leaf_percent(st, &s.base, sc)

	if s.w.mode == .Fill || s.h.mode == .Fill {
		warn(sc, "width/height", "100%", "an svg needs a size in px", "set width and height in px")
		if s.w.mode == .Fill do s.w = SIZE_HUG
		if s.h.mode == .Fill do s.h = SIZE_HUG
	}

	intrinsic := [2]Maybe(f64){attr_length(el, "width"), attr_length(el, "height")}
	if box, ok := view_box(el); ok {
		w, has_w := intrinsic[0].?
		h, has_h := intrinsic[1].?

		switch {
		case !has_w && !has_h:
			intrinsic = {box.w, box.h}
		case has_w && !has_h && box.w > 0:
			intrinsic[1] = round2(w * box.h / box.w)
		case has_h && !has_w && box.h > 0:
			intrinsic[0] = round2(h * box.w / box.h)
		}
	}
	fix_leaf_size(&s.base, intrinsic, st.aspect, known_width(s.base, ctx), sc, 24)

	markup, err := svg_markup(el, decls_of(p, el), s.w.px, s.h.px, sc)
	if err != "" {
		p.err = err
		return nil
	}

	s.markup = markup
	return s
}

view_box :: proc(el: ^Html_Node) -> (Dimensions, bool) {
	value, ok := html_attr(el, "viewBox")
	if !ok do return {}, false

	parts := strings.fields_proc(value, proc(r: rune) -> bool {return r == ',' || css_is_space(r)})
	if len(parts) != 4 do return {}, false

	w, ok_w := css_number(parts[2])
	h, ok_h := css_number(parts[3])
	if !ok_w || !ok_h || w <= 0 || h <= 0 || !in_range(w) || !in_range(h) do return {}, false

	return Dimensions{w, h}, true
}

// parse_rich_text reads the inner HTML of a text node: inline formatting only, with white space
// preserved as in Paper's set_text_content.
parse_rich_text :: proc(src: string, t: ^Text, in_: Inherited, sc: Scope) -> string {
	fragment, err := parse_fragment(src)
	if err != "" do return err

	in_ := in_
	in_.white_space = "pre-wrap"
	ctx := Parent_Ctx {
		inherit = in_,
		flow    = true,
	}

	p := new(Doc_Parser)
	p.ws = sc.ws
	nodes := flatten_blocks(fragment[:], sc)

	fill_text(p, t, nodes[:], ctx, sc)

	return ""
}

// flatten_blocks keeps the inline content of block elements, one line each.
flatten_blocks :: proc(nodes: []^Html_Node, sc: Scope) -> [dynamic]^Html_Node {
	out: [dynamic]^Html_Node
	for n in nodes {
		if n.type != .Element || default_display(n.data) == "inline" {
			append(&out, n)
			continue
		}

		warn(
			sc,
			"",
			"",
			strings.concatenate({"<", n.data, "> is not inline formatting; its text was kept"}),
			"use only b, strong, i, em, u, s, span and br in a text",
		)

		if len(out) > 0 {
			br := new(Html_Node)
			br.type, br.data = .Element, "br"
			append(&out, br)
		}

		for c in flatten_blocks(child_nodes(n), sc) do append(&out, c)
	}

	return out
}

quote_family :: proc(family: string) -> string {
	if strings.index_proc(
		   family,
		   proc(r: rune) -> bool {return !unicode.is_letter(r) && !unicode.is_digit(r) && r != '-'},
	   ) >=
	   0 {
		return quote_css(family)
	}
	return family
}

// position_of is the position an element's declarations give it.
position_of :: proc(decls: []Decl) -> string {
	position := ""
	for d in decls do if d.prop == "position" do position = lower(strings.trim_space(d.value))
	if position == "fixed" do return "absolute"
	return position
}

// Components.

// HTML lowercases tags and ignores /> on elements it doesn't know, so component tags are
// rewritten before parsing: <Button label="x"/> becomes an instance element that keeps the
// tag's name and closes where the agent closed it. A tag is a component when it is PascalCase,
// or lowercase, not an HTML element and named like a frame of the project.
INSTANCE_TAG :: "designobo-instance"
INSTANCE_TAG_ATTR :: "data-designobo-tag"

is_component_tag :: proc(name: string, lib: ^Library) -> bool {
	if name == "" || !unicode.is_letter(rune(name[0])) do return false
	if unicode.is_upper(rune(name[0])) do return true
	if lib == nil || html_is_atom(lower(name)) || strings.contains(name, "-") do return false
	return len(lib_named(lib, component_key(name))) > 0
}

// rewrite_component_tags marks component tags in src for the HTML parser; quotes, comments and
// svg content pass through as they are.
rewrite_component_tags :: proc(src: string, lib: ^Library, shifts: ^[dynamic]Tag_Shift = nil) -> string {
	if !strings.contains(src, "<") do return src
	out: strings.Builder
	started := false
	// kept is where the part of src not yet written to out starts.
	kept := 0
	svg := 0
	i := 0

	for i < len(src) {
		lt := strings.index_byte(src[i:], '<')
		if lt < 0 do break
		i += lt

		if strings.has_prefix(src[i:], "<!--") {
			end := strings.index(src[i + 4:], "-->")
			if end < 0 do break
			i += 4 + end + 3
			continue
		}

		closing := strings.has_prefix(src[i:], "</")
		start := i + 1
		if closing do start += 1

		name_end := start
		for name_end < len(src) && is_tag_char(src[name_end]) do name_end += 1
		name := src[start:name_end]
		tag_end := tag_close(src, name_end)

		if strings.equal_fold(name, "svg") {
			if closing do svg = max(svg - 1, 0)
			else do svg += 1
		}

		if svg > 0 || !is_component_tag(name, lib) || tag_end < 0 {
			i += 1
			continue
		}

		if !started {
			out = strings.builder_make(0, len(src) + len(src) / 8)
			started = true
		}
		strings.write_string(&out, src[kept:i])

		from := strings.builder_len(out)
		if closing {
			strings.write_string(&out, "</" + INSTANCE_TAG + ">")
			if shifts != nil do append(shifts, Tag_Shift{from, strings.builder_len(out), i, tag_end + 1})
			i = tag_end + 1
			kept = i
			continue
		}

		attrs := src[name_end:tag_end]
		trimmed := strings.trim_right(attrs, " \t\n\r")
		self_closing := strings.has_suffix(trimmed, "/")
		if self_closing do attrs = trimmed[:len(trimmed) - 1]

		strings.write_string(&out, "<" + INSTANCE_TAG + " " + INSTANCE_TAG_ATTR + `="`)
		strings.write_string(&out, name)
		strings.write_string(&out, `"`)
		strings.write_string(&out, attrs)
		strings.write_string(&out, ">")
		if self_closing do strings.write_string(&out, "</" + INSTANCE_TAG + ">")
		if shifts != nil do append(shifts, Tag_Shift{from, strings.builder_len(out), i, tag_end + 1})
		i = tag_end + 1
		kept = i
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
	if len(src) > MAX_HTML_BYTES do return parse_fragment(src)
	shifts: [dynamic]Tag_Shift
	rewritten := rewrite_component_tags(src, lib, &shifts)
	nodes, err := parse_fragment(rewritten)
	if err != "" || len(shifts) == 0 do return nodes, err

	at :: proc(shifts: []Tag_Shift, o: int) -> int {
		k := -1
		for s, i in shifts {
			if s.from > o do break
			k = i
		}
		if k < 0 do return o
		s := shifts[k]
		switch {
		case o >= s.to:
			return o - s.to + s.end
		case o == s.from:
			return s.start
		}
		return s.end
	}
	remap :: proc(n: ^Html_Node, shifts: []Tag_Shift) {
		if n.type == .Element {
			n.src = {at(shifts, n.src.start), at(shifts, n.src.open_end), at(shifts, n.src.close_start), at(shifts, n.src.end)}
		}
		for c := n.first_child; c != nil; c = c.next_sibling do remap(c, shifts)
	}
	for n in nodes do remap(n, shifts[:])
	return nodes, ""
}

is_tag_char :: proc(c: byte) -> bool {
	return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == ':'
}

// tag_close is the index of the > that ends a tag whose attributes start at i, skipping quotes.
tag_close :: proc(src: string, i: int) -> int {
	q: byte

	for j := i; j < len(src); j += 1 {
		c := src[j]
		switch {
		case q != 0:
			if c == q do q = 0
		case c == '"' || c == '\'':
			q = c
		case c == '>':
			return j
		case c == '<':
			return -1
		}
	}

	return -1
}

// INSTANCE_ATTRS are an instance element's attributes that are not props.
INSTANCE_ATTRS := map[string]bool {
	"id"              = true,
	"data-name"       = true,
	"style"           = true,
	"state"           = true,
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
parse_instance :: proc(p: ^Doc_Parser, el: ^Html_Node, ctx: Parent_Ctx, depth: int) -> Node {
	tag, _ := html_attr(el, INSTANCE_TAG_ATTR)
	of, _ := html_attr(el, "of")
	sc := scope_for(p, el)
	sc.element = strings.concatenate({"<", tag, ">"})

	c, err := resolve_component(p.lib, tag, of)
	dangling := false
	if err != "" {
		file, ok := strconv.parse_i64_of_base(strings.trim_suffix(strings.trim_space(of), "-0"), 10)
		if !p.stored || !ok {
			p.err = err
			return nil
		}

		// Nothing to read its props, states and slots against: they stay as written.
		empty := new(Box)
		empty.id = root_id(file)
		c, dangling = Component {
				file = file,
				name = tag,
				doc = Document{root = empty},
			}, true
	}

	if file_id := doc_file_id(p.doc^); !dangling && uses_file(p.lib, c.file, file_id, 0) {
		p.err = fmt.aprintf("%s: <%s> can't go in %s, which it is or places itself", ERR_CYCLE, tag, root_id(file_id))
		return nil
	}

	if !dangling && nesting_depth(p.lib, c.file, 1) > MAX_INSTANCE_DEPTH {
		p.err = fmt.aprintf("%s: <%s> places instances more than %d deep", ERR_INSTANCE_DEPTH, tag, MAX_INSTANCE_DEPTH)
		return nil
	}

	sig := signature_of(c.doc)
	inst := new(Instance)
	inst.base = parser_base(p, el, c.name)
	inst.component = c.file
	state, _ := html_attr(el, "state")
	picks := slice.clone_to_dynamic(strings.fields(state, context.temp_allocator))

	for a in el.attrs {
		if a.namespace != "" || INSTANCE_ATTRS[a.key] || strings.has_prefix(a.key, "data-") || strings.has_prefix(a.key, "aria-") do continue

		if sig_has_axis(sig, a.key) {
			if _, clash := sig_param(sig, a.key); clash {
				p.err = fmt.aprintf(
					"%s: %s has a prop and a state axis named %s; rename one in its frame",
					ERR_UNKNOWN_PROP,
					component_tag(c.name),
					a.key,
				)
				return nil
			}
			append(&picks, strings.concatenate({a.key, "=", strings.trim_space(a.val)}))
			continue
		}

		param, ok := sig_param(sig, a.key)
		if !ok && p.stored {
			inst.props[a.key] = a.val
			continue
		}

		if !ok {
			p.err = unknown_param(c.name, sig, a.key)
			return nil
		}

		value, vok := param_value(param, a.val)
		if !vok {
			p.err = fmt.aprintf("%s: %s=%q of <%s> %s", ERR_UNKNOWN_PROP, param.name, a.val, tag, param_expects(param))
			return nil
		}

		if word := lower(strings.trim_space(value)); param.type == PARAM_TEXT && (word == "true" || word == "false") {
			warn(
				sc,
				a.key,
				value,
				strings.concatenate({param.name, " is a text, so the instance shows the word ", word}),
				"pass the text to show; hide its layer with a state of the component",
			)
		}

		inst.props[param.name] = value
	}

	chosen, serr := choose_states(c, sig, "", picks[:])
	if serr != "" && p.stored {
		chosen, serr = strings.join(picks[:], " "), ""
	}
	if serr != "" {
		p.err = serr
		return nil
	}

	inst.state = chosen

	style := computed(p, el, ctx, sc)
	st := &style
	apply_base(st, &inst.base, ctx, sc)
	inst.sized_w, inst.sized_h = instance_sized(st, ctx)

	for d in decls_of(p, el) {
		if group_of(d.prop, d.value) != .Base {
			add: map[string]string
			add[d.prop] = d.value
			inst.css = merge_change(Change{css = inst.css}, Change{css = add}).css
		}
	}

	holders, herr := slot_content(p, el, inst, c, sig, ctx, depth)
	if herr != "" {
		p.err = herr
		return nil
	}
	inst.children = holders
	return inst
}

// slot_content puts an instance element's children in boxes by the slot they fill: the default
// one, or the one named by their slot attribute.
slot_content :: proc(
	p: ^Doc_Parser,
	el: ^Html_Node,
	inst: ^Instance,
	c: Component,
	sig: Signature,
	ctx: Parent_Ctx,
	depth: int,
) -> (
	[dynamic]Node,
	string,
) {
	order: [dynamic]string
	groups: map[string][dynamic]^Html_Node

	for child in child_nodes(el) {
		if child.type == .Text && strings.trim_space(child.data) == "" do continue
		if child.type != .Text && child.type != .Element do continue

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

	holders: [dynamic]Node
	for name in order {
		key := name
		slot, err := slot_layer(c, name)
		if err != "" && p.stored do slot, err = new(Box), ""
		if err != "" do return nil, err

		holder := new(Box)
		if id, ok := p.holders[holder_key(inst.id, key)]; ok && !p.used[id] && p.budget > 0 {
			p.used[id] = true
			p.budget -= 1
			holder.id = id
		} else {
			holder.id = inner_id(p, el, "data-slot-ids", len(holders))
		}

		holder.name = slot_name(name)
		holder.w, holder.h = SIZE_HUG, SIZE_HUG
		holder.slot = key
		holder.layout, holder.align, holder.justify = slot.layout, slot.align, slot.justify
		holder.wrap, holder.gap, holder.padding = slot.wrap, slot.gap, slot.padding
		holder.grid = slot.grid
		holder.text_style = slot.text_style

		child_ctx := box_ctx(holder, ctx)
		child_ctx.inherit = inherited_with(ctx.inherit, holder.text_style)
		child_ctx.positioned = true

		outer := p.holder
		p.holder = el
		defer p.holder = outer
		holder.children = parse_content(
			p,
			groups[name][:],
			child_ctx,
			depth + 1,
			Scope{ws = p.ws, element = strings.concatenate({"<", component_tag(c.name), ">"})},
		)

		if p.err != "" do return nil, p.err
		append(&holders, holder)
	}

	return holders, ""
}

slot_name :: proc(name: string) -> string {
	if name == "" do return "slot"
	return strings.concatenate({"slot ", name})
}

unknown_state :: proc(name: string, sig: Signature, state: string) -> string {
	if len(sig.states) == 0 {
		return fmt.aprintf(
			"%s: %s has no states; give it one with write_html state=%q on its frame",
			ERR_UNKNOWN_STATE,
			component_tag(name),
			state,
		)
	}

	axes := signature_axes(sig)
	if len(axes) == 1 && axes[0].name == IMPLICIT_AXIS {
		return fmt.aprintf(
			"%s %q: %s's states are %s",
			ERR_UNKNOWN_STATE,
			state,
			component_tag(name),
			strings.join(axes[0].values[:], ", "),
		)
	}

	parts: [dynamic]string
	for axis in axes do append(&parts, strings.concatenate({axis.name, ": ", strings.join(axis.values[:], "|")}))

	return fmt.aprintf(
		"%s %q: %s's states are %s",
		ERR_UNKNOWN_STATE,
		state,
		component_tag(name),
		strings.join(parts[:], "; "),
	)
}

unknown_param :: proc(name: string, sig: Signature, key: string) -> string {
	if len(sig.params) == 0 {
		return fmt.aprintf(
			"%s %q: %s takes none; mark a layer of it with data-prop=%q",
			ERR_UNKNOWN_PROP,
			key,
			component_tag(name),
			key,
		)
	}

	names: [dynamic]string
	for p in sig.params do append(&names, p.name)

	return fmt.aprintf(
		"%s %q: %s takes %s, and state",
		ERR_UNKNOWN_PROP,
		key,
		signature_string(sig, name),
		strings.join(names[:], ", "),
	)
}

unknown_slot :: proc(name: string, sig: Signature, slot: string) -> string {
	if len(sig.slots) == 0 {
		return fmt.aprintf(
			"%s: %s takes no children; mark a box of it with data-slot",
			ERR_UNKNOWN_SLOT,
			component_tag(name),
		)
	}

	named: [dynamic]string
	for s in sig.slots do append(&named, s if s != "" else "the default slot (children without slot)")
	what := "the default slot"
	if slot != "" do what = strings.concatenate({"slot ", slot})

	return fmt.aprintf(
		"%s: %s has no %s; it has %s",
		ERR_UNKNOWN_SLOT,
		component_tag(name),
		what,
		strings.join(named[:], ", "),
	)
}
