package design

import "core:fmt"
import "core:slice"
import "core:strings"

// A frame is kept as the HTML written for it, with an id added on each element that is a layer
// and of on each instance for its component. A node with no element of its own, a text alone in
// an element or the box an instance's slot content goes in, takes its id from the element's.
// Edits change the source only where they apply and read the frame again from it, so the
// document is always what its source says.

// Roughly, to size a frame's lookups before it's read.
@(private = "file")
BYTES_PER_ELEMENT :: 200

// load_source reads a frame's source, with the warnings reading it gave.
load_source :: proc(
	source: string,
	next_id: int,
	lib: ^Library,
	dark: Maybe(bool) = nil,
) -> (
	Document,
	[dynamic]Warning,
	string,
) {
	fragment, err := parse_source(source, lib)
	if err != "" {
		return {}, nil, fmt.aprintf("%s: %s", ERR_INVALID, err)
	}

	root_el: ^Html_Node
	for html_node in fragment {
		if html_node.type == .Element {
			if root_el != nil {
				return {}, nil, fmt.aprintf("%s: a frame is one root element", ERR_INVALID)
			}

			root_el = html_node
		} else if html_node.type == .Text && strings.trim_space(html_node.data) != "" {
			return {}, nil, fmt.aprintf("%s: text outside the frame's root", ERR_INVALID)
		}
	}
	if root_el == nil {
		return {}, nil, fmt.aprintf("%s: a frame is one root element", ERR_INVALID)
	}

	written_id, _ := html_attr(root_el, "id")
	_, node_number, id_err := parse_node_id(written_id)
	if id_err != "" || node_number != 0 {
		return {}, nil, fmt.aprintf("%s: the root id %q must be <file id>-0", ERR_INVALID, written_id)
	}

	name, _ := html_attr(root_el, "data-name")

	root := new(Box)
	root.id = written_id
	root.name = clean_name(name)
	root.align = .Stretch
	if root.name == "" do root.name = "Frame"
	frame_width := card_side(root_el, "data-width", DEFAULT_FRAME_W)
	frame_height := card_side(root_el, "data-height", DEFAULT_FRAME_H)
	root.w = fixed(frame_width)
	root.h = fixed(frame_height)

	mode, _ := html_attr(root_el, "data-mode")
	mode_dark := mode == "dark"
	doc_dark := dark.? or_else mode_dark
	doc := Document {
		root    = root,
		next_id = max(1, next_id),
		lib     = lib,
		dark    = doc_dark,
	}

	warnings: [dynamic]Warning
	own_decls := decls_of_attr(root_el)
	updates: [dynamic]Style_Update
	for decl in own_decls {
		update := Style_Update{normalize_prop(decl.prop), strings.trim_space(decl.value)}
		append(&updates, update)
	}
	root_style: Style
	if len(updates) > 0 {
		root_warnings, styled := style_root(&doc, updates[:])
		append(&warnings, ..root_warnings[:])
		root_style = styled
	}
	doc.root.at = root_el.at

	tree := index_tree(&doc)
	root_located, _ := tree_find(tree, doc.root.id)
	parse_warnings := new_warnings()
	parser := new_parser(&doc, tree, parse_warnings, 0, 0)
	defer parser_free(parser)
	parser.lib = lib
	parser.stored = true
	parser.holder = root.id
	reserve(&parser.reusable, len(source) / BYTES_PER_ELEMENT)
	reserve(&parser.used, len(source) / BYTES_PER_ELEMENT)
	keep_ids(parser, root_el)

	child_context := tree_child_context(tree, doc.root, root_located)
	child_context.positioned = true
	if len(updates) > 0 {
		// What a box doesn't keep, its children only read from its style.
		child_context.inherit.white_space = root_style.inherit.white_space
		child_context.inherit.nowrap = root_style.inherit.nowrap
		child_context.inherit.list_style = root_style.inherit.list_style
		if style_is_grid(&root_style) do child_context.areas = root_style.areas
	}
	html_scope := Scope {
		warnings = parser.warnings,
		element  = "html",
	}
	drop_layout_space(root_el, child_context.inherit.white_space)
	nodes := parse_content(parser, child_nodes(root_el), child_context, 1, html_scope)
	if parser.err != "" do return {}, nil, parser.err

	append(&doc.root.children, ..nodes[:])
	append(&warnings, ..warnings_result(parse_warnings)[:])

	if err := validate(doc); err != "" {
		return {}, nil, err
	}

	doc.source = source
	for warning in warnings {
		append(&doc.problems, problem_key(warning))
	}

	return doc, warnings, ""
}

// style_root gives a frame's root the styles its element writes, in that order, by the rules a
// frame keeps.
style_root :: proc(doc: ^Document, updates: []Style_Update) -> ([dynamic]Warning, Style) {
	old_root := doc.root
	warnings := new_warnings()
	scope := node_scope(warnings, old_root)
	parent_context := root_parent_context(doc)

	kept: [dynamic]Style_Update
	for update in updates {
		if update.prop == "display" && trim_lower(update.value) == "none" {
			warn(scope, "display", "none", "the frame itself cannot be hidden", "")
			continue
		}
		append(&kept, update)
	}

	old_decls := expand(css_of(old_root, parent_context)[:], discard_scope())
	merged := merge_decls(old_decls[:], kept[:], false, scope)
	style := compute_style("div", merged[:], parent_context, scope)
	if style.ellipsis do check_ellipsis(&style, false, scope)

	root := new(Box)
	root.base = Base {
		id   = old_root.id,
		name = old_root.name,
		w    = SIZE_HUG,
		h    = SIZE_HUG,
	}
	apply_box(&style, root, parent_context, scope)

	written_decls: [dynamic]Decl
	for update in kept {
		if update.value != "" {
			append(&written_decls, Decl{update.prop, update.value})
		}
	}
	warn_inert(root, written_decls[:], scope, true)

	doc.hug_w, doc.hug_h = root_hug(kept[:], doc.hug_w, doc.hug_h)
	doc.root, _ = rebuild_root(old_root, root, scope, doc.hug_w, doc.hug_h)

	return warnings_result(warnings), style
}

// reload reads source as doc's frame. Warnings are the ones doc did not have.
reload :: proc(
	doc: Document,
	source: string,
	next_id: int,
) -> (
	Document,
	[dynamic]Warning,
	string,
) {
	next_doc, warnings, err := load_source(source, next_id, doc.lib)
	if err != "" do return {}, nil, err

	next_doc.root.name = doc.root.name

	fresh: [dynamic]Warning
	for warning in warnings {
		if !slice.contains(doc.problems[:], problem_key(warning)) {
			append(&fresh, warning)
		}
	}

	return next_doc, fresh, ""
}

// reloaded is reload for edits that report no warnings: a new one rejects the edit.
reloaded :: proc(doc: Document, source: string, next_id: int) -> (Document, string) {
	next_doc, fresh, err := reload(doc, source, next_id)
	if err != "" do return {}, err
	if len(fresh) > 0 do return {}, rejected(fresh[:])

	return next_doc, ""
}

splice :: proc(source: string, start, end: int, text: string) -> string {
	return strings.concatenate({source[:start], text, source[end:]})
}

is_html_space :: proc(c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f'
}

// space_before is where the white space before index starts.
space_before :: proc(source: string, index: int) -> int {
	start := index
	for start > 0 && is_html_space(source[start - 1]) {
		start -= 1
	}
	return start
}

// line_indent is the indentation of the line index is on, when only white space comes before index on it.
line_indent :: proc(source: string, index: int) -> string {
	start := index
	for start > 0 && source[start - 1] != '\n' {
		previous := source[start - 1]
		if previous != ' ' && previous != '\t' {
			return ""
		}

		start -= 1
	}
	return source[start:index]
}

// Tag_Attr is an attribute in a start tag: name start to end, and its value's bounds.
Tag_Attr :: struct {
	start, end:             int,
	value_start, value_end: int,
	has_value, quoted:      bool,
}

tag_name_end :: proc(tag: string) -> int {
	i := 1
	for i < len(tag) && !is_html_space(tag[i]) && tag[i] != '>' && tag[i] != '/' {
		i += 1
	}
	return i
}

tag_attr :: proc(tag, name: string) -> (Tag_Attr, bool) {
	pos := tag_name_end(tag)
	for {
		for pos < len(tag) && (is_html_space(tag[pos]) || tag[pos] == '/') {
			pos += 1
		}
		if pos >= len(tag) || tag[pos] == '>' {
			return {}, false
		}

		attr := Tag_Attr {
			start = pos,
		}
		for pos < len(tag) &&
		    !is_html_space(tag[pos]) &&
		    tag[pos] != '=' &&
		    tag[pos] != '>' &&
		    tag[pos] != '/' {
			pos += 1
		}
		key := tag[attr.start:pos]
		attr.end = pos

		cursor := pos
		for cursor < len(tag) && is_html_space(tag[cursor]) {
			cursor += 1
		}
		if cursor < len(tag) && tag[cursor] == '=' {
			cursor += 1
			for cursor < len(tag) && is_html_space(tag[cursor]) {
				cursor += 1
			}

			if cursor < len(tag) && (tag[cursor] == '"' || tag[cursor] == '\'') {
				quote := tag[cursor]
				attr.value_start = cursor + 1
				close_offset := strings.index_byte(tag[cursor + 1:], quote)
				attr.value_end = len(tag)
				if close_offset >= 0 {
					attr.value_end = cursor + 1 + close_offset
				}
				attr.quoted = true
				pos = min(attr.value_end + 1, len(tag))
			} else {
				attr.value_start = cursor
				for cursor < len(tag) && !is_html_space(tag[cursor]) && tag[cursor] != '>' {
					cursor += 1
				}
				attr.value_end = cursor
				pos = cursor
			}

			attr.has_value = true
			attr.end = pos
		}

		if strings.equal_fold(key, name) do return attr, true
	}
}

// tag_value is an attribute's value as written, entities and all.
tag_value :: proc(tag, name: string) -> (string, bool) {
	attr, ok := tag_attr(tag, name)
	if !ok do return "", false

	return tag[attr.value_start:attr.value_end], true
}

// tag_set sets an attribute of a start tag to a value as written; boolean writes it bare.
tag_set :: proc(tag, name, raw: string, boolean := false) -> string {
	if attr, ok := tag_attr(tag, name); ok {
		if boolean {
			if attr.has_value {
				return strings.concatenate({tag[:attr.start], name, tag[attr.end:]})
			}

			return tag
		}
		if attr.quoted && tag[attr.value_start - 1] == '"' {
			return splice(tag, attr.value_start, attr.value_end, raw)
		}

		return strings.concatenate({tag[:attr.start], name, `="`, raw, `"`, tag[attr.end:]})
	}

	name_end := tag_name_end(tag)
	if boolean {
		return strings.concatenate({tag[:name_end], " ", name, tag[name_end:]})
	}

	return strings.concatenate({tag[:name_end], " ", name, `="`, raw, `"`, tag[name_end:]})
}

tag_remove :: proc(tag, name: string) -> string {
	attr, ok := tag_attr(tag, name)
	if !ok do return tag

	cut_start := space_before(tag, attr.start)
	return strings.concatenate({tag[:cut_start], tag[attr.end:]})
}

// tag_restyle changes the style attribute of a start tag, dropping it when nothing is left.
tag_restyle :: proc(tag: string, updates: []Style_Update) -> string {
	raw, _ := tag_value(tag, "style")
	style := html_unescape(raw, true)
	restyled := restyle(style, updates)
	if restyled == style do return tag
	if strings.trim_space(restyled) == "" do return tag_remove(tag, "style")

	return tag_set(tag, "style", escape_attr(restyled))
}

// restyle changes a style, without entities, as written: a property set takes the place of what the style
// says of it and goes last; one removed takes only its own declarations.
restyle :: proc(style: string, updates: []Style_Update) -> string {
	style := style

	for update in updates {
		gone := removed_by(update.prop)
		append(&gone, update.prop)
		if update.prop == "background-color" && update.value == "" {
			append(&gone, "background")
		}

		builder := strings.builder_make()
		depth := 0
		quote := u8(0)
		segment_start := 0
		last_gone := false
		segments: [dynamic][2]int
		for i := 0; i < len(style); i += 1 {
			char := style[i]
			switch {
			case quote != 0:
				if char == quote do quote = 0
			case char == '"' || char == '\'':
				quote = char
			case char == '(':
				depth += 1
			case char == ')':
				depth = max(depth - 1, 0)
			case char == ';' && depth == 0:
				end := i + 1
				for end < len(style) && is_html_space(style[end]) {
					end += 1
				}
				append(&segments, [2]int{segment_start, end})
				segment_start = end
				i = end - 1
			}
		}
		if segment_start < len(style) {
			append(&segments, [2]int{segment_start, len(style)})
		}

		for segment, segment_index in segments {
			text := style[segment[0]:segment[1]]
			prop, _, _ := cut(text, ":")
			prop_name := trim_lower(prop)
			if slice.contains(gone[:], prop_name) {
				last_gone = segment_index == len(segments) - 1
				continue
			}
			strings.write_string(&builder, text)
		}

		restyled := strings.to_string(builder)
		if last_gone {
			trimmed := strings.trim_right(restyled, CSS_SPACE)
			restyled = strings.trim_suffix(trimmed, ";")
		}
		if update.value != "" {
			restyled = strings.trim_right(restyled, CSS_SPACE)
			if restyled != "" && !strings.has_suffix(restyled, ";") {
				restyled = strings.concatenate({restyled, ";"})
			}
			if restyled != "" {
				restyled = strings.concatenate({restyled, " "})
			}
			restyled = strings.concatenate({restyled, update.prop, ": ", update.value})
		}
		style = restyled
	}

	return style
}

// element_of is the layer whose element stands for a node in the source: its own, or for a text
// alone in an element, that element's.
element_of :: proc(tree: ^Tree, located: ^Located) -> (^Located, string) {
	if base_of(located.node).at != {} {
		return located, ""
	}

	_, is_text := located.node.(^Text)
	if is_text && located.parent != nil && located.parent.at != {} {
		return tree.nodes[located.parent.id], ""
	}

	return nil, fmt.aprintf(
		"%s: %s has no element of its own in the frame's HTML; change the element it is in",
		ERR_INVALID_MOVE,
		base_of(located.node).id,
	)
}

// insert_among puts html among the children of parent at index, spaced like its siblings.
insert_among :: proc(source: string, parent: ^Box, index: int, html: string) -> string {
	element_spans: [dynamic]Source_Span
	spans_before := 0
	for child, i in parent.children {
		span := base_of(child).at
		if span == {} {
			continue
		}
		if i < index {
			spans_before += 1
		}
		append(&element_spans, span)
	}

	if spans_before < len(element_spans) {
		next_span := element_spans[spans_before]
		spacing := source[space_before(source, next_span.start):next_span.start]
		return splice(
			source,
			next_span.start,
			next_span.start,
			strings.concatenate({html, spacing}),
		)
	}
	if len(element_spans) > 0 {
		last_span := element_spans[len(element_spans) - 1]
		spacing := source[space_before(source, last_span.start):last_span.start]
		return splice(source, last_span.end, last_span.end, strings.concatenate({spacing, html}))
	}

	parent_span := parent.at
	indent := line_indent(source, parent_span.start)
	inner := source[parent_span.open_end:parent_span.close_start]
	if strings.trim_space(inner) == "" {
		filled := strings.concatenate({"\n", indent, "  ", html, "\n", indent})
		return splice(source, parent_span.open_end, parent_span.close_start, filled)
	}

	return splice(source, parent_span.close_start, parent_span.close_start, html)
}

// with_ids is html with each element of nodes, which were parsed from it, carrying its node's
// id, or what ids renames it to, and an instance's of naming its component. named sets the
// data-name of kept nodes, "" dropping it.
with_ids :: proc(
	html: string,
	nodes: []Node,
	ids: map[string]string = nil,
	named: map[string]string = nil,
) -> string {
	collect :: proc(elements: ^[dynamic]Node, node: Node) {
		if base_of(node).at != {} {
			append(elements, node)
		}
		#partial switch variant in node {
		case ^Box:
			for child in variant.children {
				collect(elements, child)
			}
		case ^Instance:
			for child in variant.children {
				collect(elements, child)
			}
		}
	}

	elements: [dynamic]Node
	for node in nodes {
		collect(&elements, node)
	}
	slice.sort_by(
		elements[:],
		proc(a, b: Node) -> bool {return base_of(a).at.start > base_of(b).at.start},
	)

	out := html
	for node in elements {
		node_base := base_of(node)
		tag := out[node_base.at.start:node_base.at.open_end]
		if old_id, has := tag_value(tag, "id"); has {
			if _, _, err := parse_node_id(old_id); err != "" {
				_, has_name := tag_attr(tag, "data-name")
				_, labelled := tag_attr(tag, "aria-label")
				if !has_name && !labelled {
					tag = tag_set(tag, "data-name", old_id)
				}
			}
		}

		new_id := ids[node_base.id] or_else node_base.id
		tag = tag_set(tag, "id", escape_attr(new_id))
		if name, ok := named[node_base.id]; ok {
			if name == "" {
				tag = tag_remove(tag, "data-name")
			} else {
				tag = tag_set(tag, "data-name", escape_attr(name))
			}
		}
		if instance, ok := node.(^Instance); ok {
			if _, has := tag_attr(tag, "of"); !has {
				tag = tag_set(tag, "of", root_id(instance.component))
			}
		}

		out = splice(out, node_base.at.start, node_base.at.open_end, tag)
	}

	return out
}

// move_ids is html with its id and of attributes in frame file_id, of following components.
move_ids :: proc(html: string, file_id: i64, components: map[i64]i64 = nil) -> string {
	ATTRS :: [?]string{` id="`, ` of="`}
	builder := strings.builder_make_len_cap(0, len(html) + len(html) / 16)
	in_tag := false
	quote := u8(0)
	i := 0
	written := 0

	scan: for i < len(html) {
		char := html[i]
		switch {
		case quote != 0:
			if char == quote do quote = 0
		case !in_tag:
			opens_tag :=
				char == '<' && i + 1 < len(html) && html[i + 1] != '/' && html[i + 1] != '!'
			if opens_tag do in_tag = true
		case char == '>':
			in_tag = false
		case char == '"' || char == '\'':
			quote = char
		case is_html_space(char):
			for attr in ATTRS {
				if !strings.has_prefix(html[i:], attr) {
					continue
				}

				value_start := i + len(attr)
				value_length := strings.index_byte(html[value_start:], '"')
				if value_length < 0 do break

				value := html[value_start:value_start + value_length]
				if attr == ` id="` {
					value = id_in_file(value, file_id)
				} else if old_file, _, err := parse_node_id(value); err == "" {
					if new_file, ok := components[old_file]; ok {
						value = root_id(new_file)
					}
				}

				strings.write_string(&builder, html[written:value_start])
				strings.write_string(&builder, value)
				written = value_start + value_length
				i = value_start + value_length + 1
				continue scan
			}
		}
		i += 1
	}

	strings.write_string(&builder, html[written:])
	return strings.to_string(builder)
}

// Source edits. Each takes a document read from its source and returns it read again.

// insert_html parses HTML into new nodes placed at target, with components of lib written by tag.
insert_html :: proc(
	doc: Document,
	target: Target,
	new_html: string,
	lib: ^Library,
) -> (
	Document,
	Write_Result,
	string,
) {
	edited := clone_document(doc)
	if lib != nil do edited.lib = lib
	tree := index_tree(&edited)
	parent, located, index, err := tree_resolve(tree, target)
	if err != "" do return {}, {}, err

	if parent.at == {} {
		return {}, {}, fmt.aprintf("%s: %s holds what an instance puts in a slot; write into the instance instead", ERR_INVALID_MOVE, parent.id)
	}

	warnings := new(Warnings)
	parser := new_parser(&edited, tree, warnings, 0, len(located.path))
	defer parser_free(parser)
	parser.lib = edited.lib
	parser.holder = parent.id
	child_context := tree_child_context(tree, parent, located)
	nodes, parse_err := parse_html(parser, new_html, child_context)
	if parse_err != "" {
		return {}, Write_Result{warnings = warnings_result(warnings)}, parse_err
	}

	html_with_ids := with_ids(new_html, nodes[:])
	source := insert_among(edited.source, parent, index, html_with_ids)

	next_doc, fresh, reload_err := reload(edited, source, edited.next_id)
	if reload_err != "" {
		return {}, Write_Result{warnings = warnings_result(warnings)}, reload_err
	}

	result := Write_Result {
		ids      = ids_of(nodes[:]),
		warnings = merge_warnings(warnings_result(warnings), fresh),
	}
	return next_doc, result, ""
}

merge_warnings :: proc(first, second: [dynamic]Warning) -> [dynamic]Warning {
	merged := first
	outer: for warning in second {
		for kept in first {
			same :=
				kept.property == warning.property &&
				kept.value == warning.value &&
				kept.problem == warning.problem
			if same do continue outer
		}
		append(&merged, warning)
	}
	return merged
}

// update_styles sets CSS properties on nodes' elements; an empty value removes the property. On
// the frame root, width and height resize the frame.
update_styles :: proc(
	doc: Document,
	node_ids: []string,
	styles: Styles,
) -> (
	Document,
	Style_Result,
	string,
) {
	updates, updates_err := style_updates(styles)
	if updates_err != "" do return {}, {}, updates_err

	if len(node_ids) == 0 {
		return {}, {}, strings.concatenate({ERR_UNKNOWN_NODE, ": no node ids given"})
	}

	doc := doc
	tree := index_tree(&doc)

	Tag_Edit :: struct {
		span: Source_Span,
		root: bool,
	}
	edits: [dynamic]Tag_Edit
	ids: for id in node_ids {
		found, err := tree_find(tree, id)
		if err != "" do return {}, {}, err

		if found.holder != nil {
			return {}, {}, fmt.aprintf("%s: %s holds what instance %s puts in a slot and takes no styles; style the component's slot", ERR_INVALID_MOVE, id, found.holder.id)
		}

		element, element_err := element_of(tree, found)
		if element_err != "" do return {}, {}, element_err

		span := base_of(element.node).at
		for edit in edits {
			if edit.span.start == span.start {
				continue ids
			}
		}
		append(&edits, Tag_Edit{span, located_is_root(element)})
	}
	slice.sort_by(edits[:], proc(a, b: Tag_Edit) -> bool {return a.span.start > b.span.start})

	source := doc.source
	for edit in edits {
		tag := source[edit.span.start:edit.span.open_end]
		tag_updates: [dynamic]Style_Update

		for update in updates {
			if update.prop == "display" {
				display := trim_lower(update.value)
				if display == "none" {
					if !edit.root {
						tag = tag_set(tag, "hidden", "", true)
					}
					continue
				}
				if display != "" {
					tag = tag_remove(tag, "hidden")
				}
			}

			is_side := update.prop == "width" || update.prop == "height"
			root_side_not_in_px :=
				edit.root &&
				is_side &&
				!strings.has_suffix(update.value, "px") &&
				update.value != ""
			if root_side_not_in_px {
				side := doc.root.h.px
				if update.prop == "width" {
					side = doc.root.w.px
				}
				attr_name := strings.concatenate({"data-", update.prop})
				tag = tag_set(tag, attr_name, css_format_number(side))
			}
			append(&tag_updates, update)
		}

		tag = tag_restyle(tag, tag_updates[:])
		source = splice(source, edit.span.start, edit.span.open_end, tag)
	}

	next_doc, fresh, err := reload(doc, source, doc.next_id)
	if err != "" do return {}, {}, err

	result := Style_Result {
		warnings = fresh,
	}
	if frame_size(next_doc) != frame_size(doc) {
		result.resized = frame_size(next_doc)
	}
	return next_doc, result, ""
}

// source_content replaces what the element of a text holds, a box around one text included.
source_content :: proc(
	doc: Document,
	node_id, html: string,
	pre_wrap: bool,
) -> (
	Document,
	[dynamic]Warning,
	string,
) {
	doc := doc
	tree := index_tree(&doc)
	found, err := tree_find(tree, node_id)
	if err != "" do return {}, nil, err

	element, element_err := element_of(tree, found)
	if element_err != "" do return {}, nil, element_err

	if box, ok := element.node.(^Box); ok {
		alone := false
		if len(box.children) == 1 {
			_, alone = box.children[0].(^Text)
		}
		if !alone {
			return {}, nil, fmt.aprintf("%s: %s is a %s; set_text only changes text nodes", ERR_NOT_TEXT, node_id, type_of(found.node))
		}
	} else if _, is_text := element.node.(^Text); !is_text {
		return {}, nil, fmt.aprintf("%s: %s is a %s; set_text only changes text nodes", ERR_NOT_TEXT, node_id, type_of(found.node))
	}

	span := base_of(element.node).at
	text, _ := found.node.(^Text)
	if box, ok := element.node.(^Box); ok {
		text, _ = box.children[0].(^Text)
	}
	source := splice(doc.source, span.open_end, span.close_start, html)

	if text != nil && has_derived_name(text) {
		tag := source[span.start:span.open_end]
		name, has := tag_value(tag, "data-name")
		if has && name == escape_attr(text.name) {
			unnamed_tag := tag_remove(tag, "data-name")
			source = splice(source, span.start, span.open_end, unnamed_tag)
			span.open_end -= len(tag) - len(unnamed_tag)
		}
	}

	if pre_wrap {
		tag := source[span.start:span.open_end]
		style, _ := tag_value(tag, "style")
		if !strings.contains(style, "white-space") {
			wrapped_tag := tag_restyle(tag, {{"white-space", "pre-wrap"}})
			source = splice(source, span.start, span.open_end, wrapped_tag)
		}
	}

	return reload(doc, source, doc.next_id)
}

// rename sets a node's layer name.
rename :: proc(doc: Document, node_id, name: string) -> (Document, string) {
	name := clean_name(name)
	if name == "" {
		return {}, fmt.aprintf("the name of %s cannot be empty", node_id)
	}

	doc := doc
	tree := index_tree(&doc)
	found, err := tree_find(tree, node_id)
	if err != "" do return {}, err

	element, element_err := element_of(tree, found)
	if element_err != "" do return {}, element_err

	span := base_of(element.node).at
	tag := doc.source[span.start:span.open_end]
	named_tag := tag_set(tag, "data-name", escape_attr(name))
	source := splice(doc.source, span.start, span.open_end, named_tag)
	renamed, reload_err := reloaded(doc, source, doc.next_id)
	if reload_err != "" do return {}, reload_err
	if located_is_root(element) do renamed.root.name = name

	return renamed, ""
}

// video_relink points the document's videos of the file at old to the one at path. changed says
// whether it has any.
video_relink :: proc(
	doc: Document,
	old, path: string,
) -> (
	relinked: Document,
	changed: bool,
	err: string,
) {
	spans := make([dynamic]Source_Span, context.temp_allocator)
	for visited in all_nodes(doc.root) {
		image, is_image := visited.node.(^Image)
		if is_image && image.video == old && image.at != {} do append(&spans, image.at)
	}
	if len(spans) == 0 do return doc, false, ""

	slice.sort_by(spans[:], proc(a, b: Source_Span) -> bool {
		return a.start > b.start
	})

	source := doc.source
	for span in spans {
		tag := source[span.start:span.open_end]
		tag = tag_set(tag, "src", escape_attr(path))
		source = splice(source, span.start, span.open_end, tag)
	}

	relinked, err = reloaded(doc, source, doc.next_id)
	return relinked, true, err
}

// cut_ranges are the source ranges deleting nodes removes, each with the white space before it.
cut_ranges :: proc(
	doc: ^Document,
	node_ids: []string,
) -> (
	[dynamic][2]int,
	[dynamic]string,
	string,
) {
	tree := index_tree(doc)
	ranges: [dynamic][2]int
	removed: [dynamic]string

	for id in node_ids {
		found, err := tree_find(tree, id)
		if err != "" do return nil, nil, err

		if found.holder != nil {
			return nil, nil, fmt.aprintf(
				"%s: %s holds what instance %s puts in a slot; delete its children",
				ERR_INVALID_MOVE,
				id,
				found.holder.id,
			)
		}
		if found.parent == nil {
			return nil, nil, strings.concatenate(
				{ERR_ROOT, ": the frame root cannot be deleted; delete the frame itself"},
			)
		}

		element, element_err := element_of(tree, found)
		if element_err != "" do return nil, nil, element_err

		if located_is_root(element) {
			return nil, nil, strings.concatenate(
				{ERR_ROOT, ": the frame root cannot be deleted; delete the frame itself"},
			)
		}

		span := base_of(element.node).at
		new_range := [2]int{space_before(doc.source, span.start), span.end}
		inside := false
		for other in ranges {
			if new_range[0] >= other[0] && new_range[1] <= other[1] {
				inside = true
			}
		}
		if inside do continue

		kept: [dynamic][2]int
		for other in ranges {
			covered := other[0] >= new_range[0] && other[1] <= new_range[1]
			if !covered do append(&kept, other)
		}
		ranges = kept
		append(&ranges, new_range)

		for visited in all_nodes(element.node) {
			append(&removed, base_of(visited.node).id)
		}
	}

	slice.sort_by(ranges[:], proc(a, b: [2]int) -> bool {return a[0] > b[0]})
	return ranges, removed, ""
}

// delete_nodes removes nodes with their descendants and returns every removed id.
delete_nodes :: proc(doc: Document, node_ids: []string) -> (Document, [dynamic]string, string) {
	doc := doc
	ranges, removed, err := cut_ranges(&doc, node_ids)
	if err != "" do return {}, nil, err

	source := doc.source
	for cut_range in ranges {
		source = splice(source, cut_range[0], cut_range[1], "")
	}

	next_doc, reload_err := reloaded(doc, source, doc.next_id)
	if reload_err != "" do return {}, nil, reload_err

	return next_doc, removed, ""
}

// duplicate_to copies a node of source_doc into dest_doc at target, with ids of dest_doc.
// source_doc and dest_doc may be the same frame; dest_doc is returned.
duplicate_to :: proc(
	source_doc, dest_doc: Document,
	node_id: string,
	target: Target,
) -> (
	Document,
	Copied,
	string,
) {
	source_doc := source_doc
	dest_doc := dest_doc
	source_tree := index_tree(&source_doc)
	found, err := tree_find(source_tree, node_id)
	if err != "" do return {}, {}, err

	if found.holder != nil {
		return {}, {}, fmt.aprintf("%s: %s holds what an instance puts in a slot", ERR_INVALID_MOVE, node_id)
	}

	element, element_err := element_of(source_tree, found)
	if element_err != "" do return {}, {}, element_err

	if located_is_root(element) {
		return {}, {}, strings.concatenate({ERR_ROOT, ": to copy a whole frame duplicate its file; to copy its content give a parent"})
	}

	same_frame := doc_file_id(source_doc) == doc_file_id(dest_doc)
	if same_frame do dest_doc = source_doc

	edited := clone_document(dest_doc)
	tree := index_tree(&edited)
	parent, located, index, resolve_err := tree_resolve(tree, target)
	if resolve_err != "" {
		return {}, {}, resolve_err
	}
	if parent.at == {} {
		return {}, {}, fmt.aprintf("%s: %s holds what an instance puts in a slot", ERR_INVALID_MOVE, parent.id)
	}
	if fit_err := check_fits(tree, located, element.node); fit_err != "" {
		return {}, {}, fit_err
	}

	span := base_of(element.node).at
	ids := make(map[string]string)
	for visited in all_nodes(element.node) {
		id := base_of(visited.node).id
		if base_of(visited.node).at != {} {
			ids[id] = alloc_id(&edited)
		} else if owner, part, inner := cut(id, "."); inner {
			owner_id := ids[owner] or_else owner
			ids[id] = strings.concatenate({owner_id, ".", part})
		}
	}

	renamed := with_ids(source_doc.source, {element.node}, ids)
	length_change := len(renamed) - len(source_doc.source)
	html := renamed[span.start:span.end + length_change]
	source := insert_among(edited.source, parent, index, html)

	next_doc, reload_err := reloaded(dest_doc, source, edited.next_id)
	if reload_err != "" do return {}, {}, reload_err

	copied := Copied {
		id  = ids[base_of(element.node).id],
		ids = ids,
	}
	return next_doc, copied, ""
}

// move places a node at target in the same frame; ids do not change.
move :: proc(doc: Document, node_id: string, target: Target) -> (Document, string) {
	doc := doc
	tree := index_tree(&doc)
	found, err := tree_find(tree, node_id)
	if err != "" do return {}, err

	if found.parent == nil {
		return {}, fmt.aprintf("%s: %s cannot be moved: it is the frame root, or holds an instance's slot", ERR_ROOT, node_id)
	}

	element, element_err := element_of(tree, found)
	if element_err != "" do return {}, element_err

	target_id := target_node_id(target)
	element_id := base_of(element.node).id
	if target_id == node_id || target_id == element_id {
		return {}, fmt.aprintf("%s: %s cannot be moved relative to itself", ERR_INVALID_MOVE, node_id)
	}

	parent, located, _, resolve_err := tree_resolve(tree, target)
	if resolve_err != "" do return {}, resolve_err

	box, is_box := element.node.(^Box)
	if is_box && (parent == box || slice.contains(located.path, box)) {
		return {}, fmt.aprintf("%s: %s cannot be moved into its own descendant %s", ERR_INVALID_MOVE, node_id, target_id)
	}

	depth := len(located.path) + 1 + subtree_depth(element.node)
	if depth > MAX_DEPTH {
		return {}, limit_error("nodes would nest %d levels deep, over the limit of %d", depth, MAX_DEPTH)
	}

	span := base_of(element.node).at
	html := doc.source[span.start:span.end]
	cut_start := space_before(doc.source, span.start)
	without := splice(doc.source, cut_start, span.end, "")
	cut_doc, _, cut_err := reload(doc, without, doc.next_id)
	if cut_err != "" do return {}, cut_err

	cut_tree := index_tree(&cut_doc)
	into, _, index, into_err := tree_resolve(cut_tree, target)
	if into_err != "" do return {}, into_err

	if into.at == {} {
		return {}, fmt.aprintf("%s: %s holds what an instance puts in a slot", ERR_INVALID_MOVE, into.id)
	}

	moved_source := insert_among(cut_doc.source, into, index, html)
	return reloaded(doc, moved_source, doc.next_id)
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
