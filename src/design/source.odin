package design

import "core:fmt"
import "core:slice"
import "core:strings"

// A frame is kept as the HTML written for it, with ids added: an id on each element that is a
// layer, data-text-id on an element for the text alone in it, data-slot-ids on an instance for
// the boxes its slot content goes in, and of on an instance for its component. Edits change the
// source only where they apply and read the frame again from it, so the document is always what
// its source says.

// load_source reads a frame's source, with the warnings reading it gave.
load_source :: proc(
	source: string,
	next_id: int,
	states: [dynamic]State,
	lib: ^Library,
) -> (
	Document,
	[dynamic]Warning,
	string,
) {
	fragment, err := parse_source(source, lib)
	if err != "" do return {}, nil, fmt.aprintf("%s: %s", ERR_INVALID, err)

	el: ^Html_Node
	for n in fragment {
		if n.type == .Element {
			if el != nil do return {}, nil, fmt.aprintf("%s: a frame is one root element", ERR_INVALID)
			el = n
		} else if n.type == .Text && strings.trim_space(n.data) != "" {
			return {}, nil, fmt.aprintf("%s: text outside the frame's root", ERR_INVALID)
		}
	}
	if el == nil do return {}, nil, fmt.aprintf("%s: a frame is one root element", ERR_INVALID)

	id, _ := html_attr(el, "id")
	_, n, ierr := parse_node_id(id)
	if ierr != "" || n != 0 do return {}, nil, fmt.aprintf("%s: the root id %q must be <file id>-0", ERR_INVALID, id)
	name, _ := html_attr(el, "data-name")

	root := new(Box)
	root.id, root.name, root.clip, root.align = id, clean_name(name), true, .Stretch
	if root.name == "" do root.name = "Frame"
	root.w, root.h =
		fixed(card_side(el, "data-width", DEFAULT_FRAME_W)), fixed(card_side(el, "data-height", DEFAULT_FRAME_H))

	doc := Document {
		root    = root,
		next_id = max(1, next_id),
		lib     = lib,
	}

	out: [dynamic]Warning
	own := decls_of_attr(el)
	styles := make(Styles)
	white := true
	for o in own do if o.prop == "background-color" || slice.contains(removed_by(o.prop)[:], "background-color") do white = false
	if white do styles["background-color"] = "#ffffff"
	for d in own do styles[d.prop] = d.value
	if len(styles) > 0 {
		styled, res, serr := update_styles(doc, {root.id}, styles, false)
		if serr != "" do return {}, nil, serr
		doc = styled
		append(&out, ..res.warnings[:])
	}
	doc.root.at = el.src

	tree := index_tree(&doc)
	loc, _ := tree_find(tree, doc.root.id)
	ws := new(Warnings)
	p := new_parser(&doc, tree, ws, 0, 0)
	defer parser_free(p)
	p.lib, p.stored, p.holder = lib, true, el
	keep_ids(p, el)
	ctx := tree_child_ctx(tree, doc.root, loc)
	ctx.positioned = true
	nodes := parse_content(p, child_nodes(el), ctx, 1, Scope{ws = p.ws, element = "html"})
	if p.err != "" do return {}, nil, p.err
	append(&doc.root.children, ..nodes[:])
	append(&out, ..warnings_result(ws)[:])

	doc.states = states
	if err := validate(doc); err != "" do return {}, nil, err

	doc.source = source
	for w in out do append(&doc.problems, warning_string(w))
	return doc, out, ""
}

// reload reads source as doc's frame, with doc's states. Warnings are the ones doc
// did not have.
reload :: proc(doc: Document, source: string, next_id: int) -> (Document, [dynamic]Warning, string) {
	out, ws, err := load_source(source, next_id, clone_states(doc.states[:]), doc.lib)
	if err != "" do return {}, nil, err
	out.root.name = doc.root.name

	fresh: [dynamic]Warning
	for w in ws do if !slice.contains(doc.problems[:], warning_string(w)) do append(&fresh, w)
	return out, fresh, ""
}

// reloaded is reload for edits that report no warnings: a new one rejects the edit.
reloaded :: proc(doc: Document, source: string, next_id: int) -> (Document, string) {
	out, fresh, err := reload(doc, source, next_id)
	if err != "" do return {}, err
	if len(fresh) > 0 do return {}, rejected(fresh[:])
	return out, ""
}

splice :: proc(s: string, start, end: int, text: string) -> string {
	return strings.concatenate({s[:start], text, s[end:]})
}

is_html_space :: proc(c: u8) -> bool {return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f'}

// space_before is where the white space before i starts.
space_before :: proc(s: string, i: int) -> int {
	i := i
	for i > 0 && is_html_space(s[i - 1]) do i -= 1
	return i
}

// line_indent is the indentation of the line i is on, when only white space comes before i on it.
line_indent :: proc(s: string, i: int) -> string {
	start := i
	for start > 0 && s[start - 1] != '\n' {
		if s[start - 1] != ' ' && s[start - 1] != '\t' do return ""
		start -= 1
	}
	return s[start:i]
}

// Tag_Attr is an attribute in a start tag: name start to end, and its value's bounds.
Tag_Attr :: struct {
	start, end:             int,
	value_start, value_end: int,
	has_value, quoted:      bool,
}

tag_name_end :: proc(tag: string) -> int {
	i := 1
	for i < len(tag) && !is_html_space(tag[i]) && tag[i] != '>' && tag[i] != '/' do i += 1
	return i
}

tag_attr :: proc(tag, name: string) -> (Tag_Attr, bool) {
	i := tag_name_end(tag)
	for {
		for i < len(tag) && (is_html_space(tag[i]) || tag[i] == '/') do i += 1
		if i >= len(tag) || tag[i] == '>' do return {}, false

		a := Tag_Attr {
			start = i,
		}
		for i < len(tag) && !is_html_space(tag[i]) && tag[i] != '=' && tag[i] != '>' && tag[i] != '/' do i += 1
		key := tag[a.start:i]
		a.end = i

		j := i
		for j < len(tag) && is_html_space(tag[j]) do j += 1
		if j < len(tag) && tag[j] == '=' {
			j += 1
			for j < len(tag) && is_html_space(tag[j]) do j += 1
			if j < len(tag) && (tag[j] == '"' || tag[j] == '\'') {
				q := tag[j]
				a.value_start = j + 1
				close := strings.index_byte(tag[j + 1:], q)
				a.value_end = j + 1 + close if close >= 0 else len(tag)
				a.quoted = true
				i = min(a.value_end + 1, len(tag))
			} else {
				a.value_start = j
				for j < len(tag) && !is_html_space(tag[j]) && tag[j] != '>' do j += 1
				a.value_end = j
				i = j
			}
			a.has_value = true
			a.end = i
		}

		if strings.equal_fold(key, name) do return a, true
	}
}

// tag_value is an attribute's value as written, entities and all.
tag_value :: proc(tag, name: string) -> (string, bool) {
	a, ok := tag_attr(tag, name)
	if !ok do return "", false
	return tag[a.value_start:a.value_end], true
}

// tag_set sets an attribute of a start tag to a value as written; boolean writes it bare.
tag_set :: proc(tag, name, raw: string, boolean := false) -> string {
	if a, ok := tag_attr(tag, name); ok {
		if boolean do return a.has_value ? strings.concatenate({tag[:a.start], name, tag[a.end:]}) : tag
		if a.quoted do return splice(tag, a.value_start, a.value_end, raw)
		return strings.concatenate({tag[:a.start], name, `="`, raw, `"`, tag[a.end:]})
	}
	k := tag_name_end(tag)
	if boolean do return strings.concatenate({tag[:k], " ", name, tag[k:]})
	return strings.concatenate({tag[:k], " ", name, `="`, raw, `"`, tag[k:]})
}

tag_remove :: proc(tag, name: string) -> string {
	a, ok := tag_attr(tag, name)
	if !ok do return tag
	return strings.concatenate({tag[:space_before(tag, a.start)], tag[a.end:]})
}

// restyle changes a style attribute as written: a property set takes the place of what the style
// says of it and goes last; one removed takes only its own declarations.
restyle :: proc(style: string, updates: []Style_Update) -> string {
	style := style

	for u in updates {
		gone := removed_by(u.prop)
		append(&gone, u.prop)
		if u.prop == "background-color" && u.value == "" do append(&gone, "background")

		b := strings.builder_make()
		depth, quote := 0, u8(0)
		seg_start := 0
		last_gone := false
		segs: [dynamic][2]int
		for i := 0; i < len(style); i += 1 {
			c := style[i]
			switch {
			case quote != 0:
				if c == quote do quote = 0
			case c == '"' || c == '\'':
				quote = c
			case c == '(':
				depth += 1
			case c == ')':
				depth = max(depth - 1, 0)
			case c == ';' && depth == 0:
				end := i + 1
				for end < len(style) && is_html_space(style[end]) do end += 1
				append(&segs, [2]int{seg_start, end})
				seg_start = end
				i = end - 1
			}
		}
		if seg_start < len(style) do append(&segs, [2]int{seg_start, len(style)})

		for seg, k in segs {
			text := style[seg[0]:seg[1]]
			prop, _, _ := cut(text, ":")
			if slice.contains(gone[:], strings.to_lower(strings.trim_space(prop))) {
				last_gone = k == len(segs) - 1
				continue
			}
			strings.write_string(&b, text)
		}

		out := strings.to_string(b)
		if last_gone do out = strings.trim_suffix(strings.trim_right(out, " \t\n"), ";")
		if u.value != "" {
			out = strings.trim_right(out, " \t\n")
			if out != "" && !strings.has_suffix(out, ";") do out = strings.concatenate({out, ";"})
			if out != "" do out = strings.concatenate({out, " "})
			out = strings.concatenate({out, u.prop, ": ", escape_attr(u.value)})
		}
		style = out
	}

	return style
}

// element_of is the layer whose element stands for a node in the source: its own, or for a text
// alone in an element, that element's.
element_of :: proc(t: ^Tree, loc: ^Located) -> (^Located, string) {
	if base_of(loc.node).at != {} do return loc, ""
	if _, is_text := loc.node.(^Text); is_text && loc.parent != nil && loc.parent.at != {} do return t.nodes[loc.parent.id], ""
	return nil, fmt.aprintf(
		"%s: %s has no element of its own in the frame's HTML; change the element it is in",
		ERR_INVALID_MOVE,
		base_of(loc.node).id,
	)
}

// insert_among puts html among the children of parent at index, spaced like its siblings.
insert_among :: proc(source: string, parent: ^Box, index: int, html: string) -> string {
	els: [dynamic]Src
	k := 0
	for c, i in parent.children {
		s := base_of(c).at
		if s == {} do continue
		if i < index do k += 1
		append(&els, s)
	}

	if k < len(els) {
		c := els[k]
		return splice(
			source,
			c.start,
			c.start,
			strings.concatenate({html, source[space_before(source, c.start):c.start]}),
		)
	}
	if len(els) > 0 {
		l := els[len(els) - 1]
		return splice(source, l.end, l.end, strings.concatenate({source[space_before(source, l.start):l.start], html}))
	}

	p := parent.at
	indent := line_indent(source, p.start)
	if strings.trim_space(source[p.open_end:p.close_start]) == "" {
		return splice(source, p.open_end, p.close_start, strings.concatenate({"\n", indent, "  ", html, "\n", indent}))
	}
	return splice(source, p.close_start, p.close_start, html)
}

// with_ids is html as written with the ids its parse gave the nodes.
with_ids :: proc(html: string, nodes: []Node, named: map[string]string = nil) -> string {
	Set :: struct {
		name, value: string,
		keep, drop:  bool,
	}
	Edit :: struct {
		src:  Src,
		sets: [dynamic]Set,
	}
	edits: map[int]Edit

	add :: proc(edits: ^map[int]Edit, src: Src, set: Set) {
		e := edits[src.start] or_else Edit{src = src}
		append(&e.sets, set)
		edits[src.start] = e
	}

	visit :: proc(edits: ^map[int]Edit, n: Node, named: map[string]string) {
		b := base_of(n)
		if b.at != {} {
			add(edits, b.at, {"id", b.id, false, false})
			if name, ok := named[b.id]; ok do add(edits, b.at, {"data-name", name, name != "", name == ""})

			#partial switch v in n {
			case ^Box:
				for c in v.children {
					if t, ok := c.(^Text); ok && t.at == {} {
						add(edits, b.at, {"data-text-id", t.id, false, false})
						break
					}
				}
			case ^Instance:
				add(edits, b.at, {"of", root_id(v.component), true, false})
				if len(v.children) > 0 {
					ids: [dynamic]string
					for h in v.children {
						append(&ids, base_of(h).id)
						if box, ok := h.(^Box); ok {
							for c in box.children {
								if t, is_text := c.(^Text); is_text && t.at == {} do add(edits, b.at, {"data-text-id", t.id, false, false})
							}
						}
					}
					add(edits, b.at, {"data-slot-ids", strings.join(ids[:], " "), false, false})
				}
			}
		}

		#partial switch v in n {
		case ^Box:
			for c in v.children do visit(edits, c, named)
		case ^Instance:
			for c in v.children do visit(edits, c, named)
		}
	}

	for n in nodes do visit(&edits, n, named)

	starts: [dynamic]int
	for at in edits do append(&starts, at)
	slice.sort(starts[:])

	out := html
	#reverse for at in starts {
		e := edits[at]
		tag := out[e.src.start:e.src.open_end]
		for s in e.sets {
			if s.drop {
				tag = tag_remove(tag, s.name)
				continue
			}
			if s.keep {
				if _, has := tag_attr(tag, s.name); has do continue
			}
			if s.name == "id" {
				if old, has := tag_value(tag, "id"); has {
					if _, _, err := parse_node_id(old); err != "" {
						_, named := tag_attr(tag, "data-name")
						_, labelled := tag_attr(tag, "aria-label")
						if !named && !labelled do tag = tag_set(tag, "data-name", old)
					}
				}
			}
			tag = tag_set(tag, s.name, escape_attr(s.value))
		}
		out = splice(out, e.src.start, e.src.open_end, tag)
	}
	return out
}

// renumber_source gives the ids in html new ones from doc, recording old→new in ids.
renumber_source :: proc(doc: ^Document, html: string, ids: ^map[string]string) -> string {
	return map_id_attrs(html, Id_Map{doc = doc, ids = ids})
}

Id_Map :: struct {
	// file, set, moves every id to that frame; otherwise doc numbers each id anew.
	file:       i64,
	doc:        ^Document,
	ids:        ^map[string]string,
	components: map[i64]i64,
}

// map_id_attrs rewrites the ids of html's id, data-text-id and data-slot-ids attributes, and the
// components its of attributes name.
map_id_attrs :: proc(html: string, m: Id_Map) -> string {
	ATTRS :: [?]string{` id="`, ` data-text-id="`, ` data-slot-ids="`, ` of="`}

	mapped :: proc(m: Id_Map, id: string) -> string {
		file, n, err := parse_node_id(id)
		if err != "" do return id
		if m.file != 0 do return node_id(m.file, n)
		if m.doc == nil do return id
		_ = file
		if m.ids != nil {
			if done, ok := m.ids[id]; ok do return done
		}
		next := alloc_id(m.doc)
		if m.ids != nil do m.ids[strings.clone(id)] = next
		return next
	}

	b := strings.builder_make_len_cap(0, len(html) + len(html) / 16)
	in_tag, quote := false, u8(0)
	i, done := 0, 0

	scan: for i < len(html) {
		c := html[i]
		switch {
		case quote != 0:
			if c == quote do quote = 0
		case !in_tag:
			if c == '<' && i + 1 < len(html) && html[i + 1] != '/' && html[i + 1] != '!' do in_tag = true
		case c == '>':
			in_tag = false
		case c == '"' || c == '\'':
			quote = c
		case is_html_space(c):
			for attr in ATTRS {
				if !strings.has_prefix(html[i:], attr) do continue
				start := i + len(attr)
				end := strings.index_byte(html[start:], '"')
				if end < 0 do break
				value := html[start:start + end]
				strings.write_string(&b, html[done:start])
				if attr == ` of="` {
					file, _, err := parse_node_id(value)
					if to, ok := m.components[file]; ok && err == "" do value = root_id(to)
					strings.write_string(&b, value)
				} else {
					for part, k in strings.fields(value) {
						if k > 0 do strings.write_byte(&b, ' ')
						strings.write_string(&b, mapped(m, part))
					}
				}
				done = start + end
				i = start + end + 1
				continue scan
			}
		}
		i += 1
	}
	strings.write_string(&b, html[done:])
	return strings.to_string(b)
}

// Source edits. Each takes a document read from its source and returns it read again.

source_insert :: proc(doc: Document, target: Target, src: string, lib: ^Library) -> (Document, Write_Result, string) {
	out := clone_document(doc)
	if lib != nil do out.lib = lib
	t := index_tree(&out)
	parent, loc, index, err := tree_resolve(t, target)
	if err != "" do return {}, {}, err
	if parent.at == {} do return {}, {}, fmt.aprintf("%s: %s holds what an instance puts in a slot; write into the instance instead", ERR_INVALID_MOVE, parent.id)

	ws := new(Warnings)
	p := new_parser(&out, t, ws, 0, len(loc.path))
	defer parser_free(p)
	p.lib = out.lib
	nodes, perr := parse_html(p, src, tree_child_ctx(t, parent, loc))
	if perr != "" do return {}, Write_Result{warnings = warnings_result(ws)}, perr

	html := with_ids(src, nodes[:])
	source := insert_among(out.source, parent, index, html)
	source = text_holder_id(source, parent.at, nodes[:])

	next, fresh, rerr := reload(out, source, out.next_id)
	if rerr != "" do return {}, Write_Result{warnings = warnings_result(ws)}, rerr
	return next, Write_Result{ids = ids_of(nodes[:]), warnings = merge_warnings(warnings_result(ws), fresh)}, ""
}

// text_holder_id keeps the id of a text written alone into an element on that element.
text_holder_id :: proc(source: string, holder: Src, nodes: []Node) -> string {
	if len(nodes) != 1 do return source
	t, ok := nodes[0].(^Text)
	if !ok || t.at != {} do return source
	tag := source[holder.start:holder.open_end]
	return splice(source, holder.start, holder.open_end, tag_set(tag, "data-text-id", t.id))
}

merge_warnings :: proc(a, b: [dynamic]Warning) -> [dynamic]Warning {
	out := a
	outer: for w in b {
		for o in a do if o.property == w.property && o.value == w.value && o.problem == w.problem do continue outer
		append(&out, w)
	}
	return out
}

source_replace :: proc(
	doc: Document,
	found: ^Located,
	t: ^Tree,
	out: ^Document,
	p: ^Doc_Parser,
	nodes: [dynamic]Node,
	src: string,
) -> (
	Document,
	Write_Result,
	string,
) {
	html := with_ids(src, nodes[:], p.named)
	el := base_of(found.node).at
	source: string
	if el == {} {
		holder, herr := element_of(t, found)
		if herr != "" do return {}, {}, herr
		hs := base_of(holder.node).at
		source = splice(out.source, hs.open_end, hs.close_start, html)
		source = text_holder_id(source, hs, nodes[:])
	} else {
		source = splice(out.source, el.start, el.end, html)
	}

	next, fresh, rerr := reload(out^, source, out.next_id)
	ws := warnings_result(p.ws)
	if rerr != "" do return {}, Write_Result{warnings = ws}, rerr
	return next, Write_Result{ids = ids_of(nodes[:]), warnings = merge_warnings(ws, fresh)}, ""
}

source_styles :: proc(doc: Document, node_ids: []string, updates: []Style_Update) -> (Document, Style_Result, string) {
	doc := doc
	t := index_tree(&doc)

	Tag_Edit :: struct {
		src:  Src,
		root: bool,
	}
	edits: [dynamic]Tag_Edit
	ids: for id in node_ids {
		found, err := tree_find(t, id)
		if err != "" do return {}, {}, err
		if found.holder != nil {
			return {}, {}, fmt.aprintf("%s: %s holds what instance %s puts in a slot and takes no styles; style the component's slot", ERR_INVALID_MOVE, id, found.holder.id)
		}
		el, eerr := element_of(t, found)
		if eerr != "" do return {}, {}, eerr
		src := base_of(el.node).at
		for e in edits do if e.src.start == src.start do continue ids
		append(&edits, Tag_Edit{src, located_is_root(el)})
	}
	slice.sort_by(edits[:], proc(a, b: Tag_Edit) -> bool {return a.src.start > b.src.start})

	source := doc.source
	for e in edits {
		tag := source[e.src.start:e.src.open_end]
		style_ups: [dynamic]Style_Update

		for u in updates {
			if u.prop == "display" {
				v := lower(strings.trim_space(u.value))
				if v == "none" {
					if !e.root do tag = tag_set(tag, "hidden", "", true)
					continue
				}
				if v != "" do tag = tag_remove(tag, "hidden")
			}

			if e.root &&
			   (u.prop == "width" || u.prop == "height") &&
			   !strings.has_suffix(u.value, "px") &&
			   u.value != "" {
				side := doc.root.w.px if u.prop == "width" else doc.root.h.px
				tag = tag_set(tag, strings.concatenate({"data-", u.prop}), css_format_number(side))
			}
			append(&style_ups, u)
		}

		style, _ := tag_value(tag, "style")
		next := restyle(style, style_ups[:])
		if next != style {
			tag = tag_remove(tag, "style") if strings.trim_space(next) == "" else tag_set(tag, "style", next)
		}
		source = splice(source, e.src.start, e.src.open_end, tag)
	}

	out, fresh, err := reload(doc, source, doc.next_id)
	if err != "" do return {}, {}, err
	result := Style_Result {
		warnings = fresh,
	}
	if frame_size(out) != frame_size(doc) do result.resized = frame_size(out)
	return out, result, ""
}

// source_content replaces what the element of a text holds, a box around one text included.
source_content :: proc(doc: Document, node_id, html: string, pre_wrap: bool) -> (Document, [dynamic]Warning, string) {
	doc := doc
	t := index_tree(&doc)
	found, err := tree_find(t, node_id)
	if err != "" do return {}, nil, err
	el, eerr := element_of(t, found)
	if eerr != "" do return {}, nil, eerr

	if box, ok := el.node.(^Box); ok {
		alone := false
		if len(box.children) == 1 do _, alone = box.children[0].(^Text)
		if !alone {
			return {}, nil, fmt.aprintf("%s: %s is a %s; set_text only changes text nodes", ERR_NOT_TEXT, node_id, type_of(found.node))
		}
	} else if _, is_text := el.node.(^Text); !is_text {
		return {}, nil, fmt.aprintf("%s: %s is a %s; set_text only changes text nodes", ERR_NOT_TEXT, node_id, type_of(found.node))
	}

	s := base_of(el.node).at
	text, _ := found.node.(^Text)
	if box, ok := el.node.(^Box); ok do text, _ = box.children[0].(^Text)
	source := splice(doc.source, s.open_end, s.close_start, html)
	if text != nil && has_derived_name(text) {
		tag := source[s.start:s.open_end]
		if name, has := tag_value(tag, "data-name"); has && name == escape_attr(text.name) {
			source = splice(source, s.start, s.open_end, tag_remove(tag, "data-name"))
			s.open_end -= len(tag) - len(tag_remove(tag, "data-name"))
		}
	}
	if pre_wrap {
		tag := source[s.start:s.open_end]
		style, _ := tag_value(tag, "style")
		if !strings.contains(style, "white-space") {
			source = splice(
				source,
				s.start,
				s.open_end,
				tag_set(tag, "style", restyle(style, {{"white-space", "pre-wrap"}})),
			)
		}
	}
	return reload(doc, source, doc.next_id)
}

source_rename :: proc(doc: Document, node_id, name: string) -> (Document, string) {
	doc := doc
	t := index_tree(&doc)
	found, err := tree_find(t, node_id)
	if err != "" do return {}, err
	el, eerr := element_of(t, found)
	if eerr != "" do return {}, eerr

	s := base_of(el.node).at
	tag := doc.source[s.start:s.open_end]
	out, rerr := reloaded(
		doc,
		splice(doc.source, s.start, s.open_end, tag_set(tag, "data-name", escape_attr(name))),
		doc.next_id,
	)
	if rerr != "" do return {}, rerr
	if located_is_root(el) do out.root.name = name
	return out, ""
}

// cut_ranges are the source ranges deleting nodes removes, each with the white space before it.
cut_ranges :: proc(doc: ^Document, node_ids: []string) -> ([dynamic][2]int, [dynamic]string, string) {
	t := index_tree(doc)
	ranges: [dynamic][2]int
	removed: [dynamic]string

	for id in node_ids {
		found, err := tree_find(t, id)
		if err != "" do return nil, nil, err
		if found.holder != nil {
			return nil, nil, fmt.aprintf(
				"%s: %s holds what instance %s puts in a slot; delete its children",
				ERR_INVALID_MOVE,
				id,
				found.holder.id,
			)
		}
		if found.parent == nil do return nil, nil, strings.concatenate({ERR_ROOT, ": the frame root cannot be deleted; delete the frame itself"})
		el, eerr := element_of(t, found)
		if eerr != "" do return nil, nil, eerr
		if located_is_root(el) do return nil, nil, strings.concatenate({ERR_ROOT, ": the frame root cannot be deleted; delete the frame itself"})

		s := base_of(el.node).at
		r := [2]int{space_before(doc.source, s.start), s.end}
		inside := false
		for o in ranges do if r[0] >= o[0] && r[1] <= o[1] do inside = true
		if inside do continue

		kept: [dynamic][2]int
		for o in ranges do if !(o[0] >= r[0] && o[1] <= r[1]) do append(&kept, o)
		ranges = kept
		append(&ranges, r)
		for v in all_nodes(el.node) do append(&removed, base_of(v.node).id)
	}

	slice.sort_by(ranges[:], proc(a, b: [2]int) -> bool {return a[0] > b[0]})
	return ranges, removed, ""
}

source_delete :: proc(doc: Document, node_ids: []string) -> (Document, [dynamic]string, string) {
	doc := doc
	ranges, removed, err := cut_ranges(&doc, node_ids)
	if err != "" do return {}, nil, err

	source := doc.source
	for r in ranges do source = splice(source, r[0], r[1], "")
	out, rerr := reloaded(doc, source, doc.next_id)
	if rerr != "" do return {}, nil, rerr
	return out, removed, ""
}

// source_copy is the HTML of a node's element in src with new ids of dst, placed at target.
source_copy :: proc(src, dst: Document, node_id: string, target: Target) -> (Document, Copied, string) {
	src, dst := src, dst
	st := index_tree(&src)
	found, err := tree_find(st, node_id)
	if err != "" do return {}, {}, err
	if found.holder != nil do return {}, {}, fmt.aprintf("%s: %s holds what an instance puts in a slot", ERR_INVALID_MOVE, node_id)
	el, eerr := element_of(st, found)
	if eerr != "" do return {}, {}, eerr
	if located_is_root(el) do return {}, {}, strings.concatenate({ERR_ROOT, ": to copy a whole frame duplicate its file; to copy its content give a parent"})

	same := doc_file_id(src) == doc_file_id(dst)
	if same do dst = src

	out := clone_document(dst)
	t := index_tree(&out)
	parent, loc, index, rerr := tree_resolve(t, target)
	if rerr != "" do return {}, {}, rerr
	if parent.at == {} do return {}, {}, fmt.aprintf("%s: %s holds what an instance puts in a slot", ERR_INVALID_MOVE, parent.id)
	if ferr := check_fits(t, loc, el.node); ferr != "" do return {}, {}, ferr

	s := base_of(el.node).at
	ids := make(map[string]string)
	html := renumber_source(&out, src.source[s.start:s.end], &ids)
	source := insert_among(out.source, parent, index, html)

	next, rerr2 := reloaded(dst, source, out.next_id)
	if rerr2 != "" do return {}, {}, rerr2
	return next, Copied{id = ids[base_of(el.node).id], ids = ids}, ""
}

source_move :: proc(doc: Document, node_id: string, target: Target) -> (Document, string) {
	doc := doc
	t := index_tree(&doc)
	found, err := tree_find(t, node_id)
	if err != "" do return {}, err
	if found.parent == nil {
		return {}, fmt.aprintf("%s: %s cannot be moved: it is the frame root, or holds an instance's slot", ERR_ROOT, node_id)
	}
	el, eerr := element_of(t, found)
	if eerr != "" do return {}, eerr

	target_id := target_node_id(target)
	if target_id == node_id || target_id == base_of(el.node).id do return {}, fmt.aprintf("%s: %s cannot be moved relative to itself", ERR_INVALID_MOVE, node_id)
	parent, loc, _, rerr := tree_resolve(t, target)
	if rerr != "" do return {}, rerr
	if box, ok := el.node.(^Box); ok && (parent == box || slice.contains(loc.path, box)) {
		return {}, fmt.aprintf("%s: %s cannot be moved into its own descendant %s", ERR_INVALID_MOVE, node_id, target_id)
	}
	if depth := len(loc.path) + 1 + subtree_depth(el.node); depth > MAX_DEPTH {
		return {}, err_limit("nodes would nest %d levels deep, over the limit of %d", depth, MAX_DEPTH)
	}

	s := base_of(el.node).at
	html := doc.source[s.start:s.end]
	cut, _, cerr := reload(doc, splice(doc.source, space_before(doc.source, s.start), s.end, ""), doc.next_id)
	if cerr != "" do return {}, cerr

	ct := index_tree(&cut)
	into, _, index, terr := tree_resolve(ct, target)
	if terr != "" do return {}, terr
	if into.at == {} do return {}, fmt.aprintf("%s: %s holds what an instance puts in a slot", ERR_INVALID_MOVE, into.id)
	return reloaded(doc, insert_among(cut.source, into, index, html), doc.next_id)
}

source_with_file_id :: proc(doc: Document, file_id: i64, components: map[i64]i64) -> (Document, string) {
	source := map_id_attrs(doc.source, Id_Map{file = file_id, components = components})
	moved := doc
	moved.problems = nil
	out, _, err := reload(moved, source, doc.next_id)
	return out, err
}

// new_source is the source of an empty frame.
new_source :: proc(file_id: i64, name: string) -> string {
	return fmt.aprintf(
		`<div id="%s" data-name="%s" style="width: %dpx; height: %dpx; display: flex; flex-direction: column"></div>`,
		root_id(file_id),
		escape_attr(name),
		DEFAULT_FRAME_W,
		DEFAULT_FRAME_H,
	)
}

// sync_source writes the layers doc has that its source lacks, such as the ones an edit in a
// state adds to the default, into the source, and reads it again.
sync_source :: proc(doc: Document, added: map[string]bool) -> (Document, string) {
	if len(added) == 0 do return doc, ""
	doc := doc
	t := index_tree(&doc)

	Insert :: struct {
		at:   int,
		html: string,
	}
	inserts: [dynamic]Insert

	for id in added {
		loc, ok := t.nodes[id]
		if !ok || loc.parent == nil || added[loc.parent.id] || loc.parent.at == {} do continue
		w := Html_Writer {
			s   = strings.builder_make(),
			lib = doc.lib,
			doc = doc,
		}
		writer_node(&w, loc.node, tree_parent_ctx(t, loc), 0, "")
		html := strings.trim_right(strings.to_string(w.s), "\n")

		prev: Src
		for k := loc.index - 1; k >= 0; k -= 1 {
			if s := base_of(loc.parent.children[k]).at; s != {} && !added[base_of(loc.parent.children[k]).id] {
				prev = s
				break
			}
		}
		if prev != {} {
			append(
				&inserts,
				Insert {
					prev.end,
					strings.concatenate({doc.source[space_before(doc.source, prev.start):prev.start], html}),
				},
			)
		} else {
			append(&inserts, Insert{loc.parent.at.open_end, strings.concatenate({"\n", html})})
		}
	}

	slice.sort_by(inserts[:], proc(a, b: Insert) -> bool {return a.at > b.at})
	source := doc.source
	for ins in inserts do source = splice(source, ins.at, ins.at, ins.html)
	out, _, err := reload(doc, source, doc.next_id)
	if err != "" do return {}, err
	return out, ""
}
