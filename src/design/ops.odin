package design

import "core:fmt"
import "core:slice"
import "core:strings"

// Target is where nodes go in a frame.
Target :: union {
	Into,
	Before_Node,
	After_Node,
}

// Into places nodes among a box's children: at index (clamped), or at the end without one.
Into :: struct {
	parent_id: string,
	index:     Maybe(int),
}

Before_Node :: struct {
	id: string,
}

After_Node :: struct {
	id: string,
}

// Write_Result is what an HTML write made.
Write_Result :: struct {
	// ids are the new top-level nodes, in order.
	ids:      []string,
	warnings: [dynamic]Warning,
}

// Style_Result is what an update_styles call changed besides the nodes.
Style_Result :: struct {
	warnings: [dynamic]Warning,
	// resized is the frame's new size when the update changed it, for the canvas layout.
	resized:  Maybe(Dimensions),
}

// Copied maps a duplicated or moved subtree to its new ids.
Copied :: struct {
	id:  string,
	ids: map[string]string,
}

// new_document creates a frame for a file that already exists; every node id carries the file
// id. Styles are CSS as in update_styles; width and height default to 1440×900.
new_document :: proc(
	file_id: i64,
	name: string,
	styles: Styles,
	lib: ^Library = nil,
) -> (
	Document,
	[dynamic]Warning,
	string,
) {
	if file_id <= 0 {
		return {}, nil, fmt.aprintf("%s: file id %d", ERR_INVALID_NODE_ID, file_id)
	}

	name := clean_name(name)
	if name == "" do name = "Frame"

	doc, _, load_err := load_source(new_source(file_id, name), 1, lib)
	if load_err != "" do return {}, nil, load_err
	if len(styles) == 0 do return doc, nil, ""

	updated, result, err := update_styles(doc, {doc.root.id}, styles)
	if err != "" do return {}, nil, err

	return updated, result.warnings, ""
}

// with_file_id moves a document to another frame file, as when the file is duplicated: every
// id keeps its number with the new file id. Instances of components moved too follow them.
with_file_id :: proc(
	doc: Document,
	file_id: i64,
	components: map[i64]i64 = nil,
) -> (
	Document,
	string,
) {
	if file_id <= 0 {
		return {}, fmt.aprintf("%s: file id %d", ERR_INVALID_NODE_ID, file_id)
	}

	moved := doc
	moved.problems = nil
	moved_source := move_ids(doc.source, file_id, components)
	reloaded, _, err := reload(moved, moved_source, doc.next_id)

	return reloaded, err
}

frame_size :: proc(doc: Document) -> Dimensions {
	return Dimensions{doc.root.w.px, doc.root.h.px}
}

root_parent_context :: proc(doc: ^Document) -> Parent_Context {
	theme: ^Theme
	if doc.lib != nil do theme = doc.lib.theme

	inherit := root_inherited(theme, doc.dark)

	return Parent_Context{inherit = inherit, layout = .None, viewport = frame_size(doc^)}
}

// tree_child_context is what the children of box, found at location, resolve against.
tree_child_context :: proc(tree: ^Tree, box: ^Box, location: ^Located) -> Parent_Context {
	parent_context := root_parent_context(tree.doc)
	for ancestor in location.path {
		parent_context = box_context(ancestor, parent_context)
	}

	return box_context(box, parent_context)
}

tree_parent_context :: proc(tree: ^Tree, location: ^Located) -> Parent_Context {
	if location.parent == nil {
		parent_context := root_parent_context(tree.doc)
		for ancestor in location.path {
			parent_context = box_context(ancestor, parent_context)
		}

		return parent_context
	}

	parent_location := tree.nodes[location.parent.id]
	return tree_child_context(tree, location.parent, parent_location)
}

// tree_resolve finds where a target points: the parent box and the index among its children.
tree_resolve :: proc(tree: ^Tree, target: Target) -> (^Box, ^Located, int, string) {
	switch destination in target {
	case Into:
		parent, location, err := tree_box(tree, destination.parent_id)
		if err != "" do return nil, nil, 0, err

		wanted_index := destination.index.? or_else len(parent.children)
		index := min(max(wanted_index, 0), len(parent.children))

		return parent, location, index, ""

	case Before_Node:
		return tree_besides(tree, destination.id, 0)

	case After_Node:
		return tree_besides(tree, destination.id, 1)
	}

	panic("design: unknown target")
}

// tree_besides points next to a sibling: offset 0 is before it, 1 after it.
tree_besides :: proc(tree: ^Tree, id: string, offset: int) -> (^Box, ^Located, int, string) {
	sibling, err := tree_find(tree, id)
	if err != "" do return nil, nil, 0, err

	if sibling.holder != nil {
		return nil, nil, 0, fmt.aprintf(
			"%s: %s holds what instance %s puts in a slot; write into it instead",
			ERR_INVALID_MOVE,
			id,
			sibling.holder.id,
		)
	}

	if sibling.text != nil {
		return nil, nil, 0, fmt.aprintf(
			"%s: %s sits in the text %s; place it next to the text, or write the text's html",
			ERR_INVALID_MOVE,
			id,
			sibling.text.id,
		)
	}

	if sibling.parent == nil {
		return nil, nil, 0, fmt.aprintf(
			"%s: %s is the frame root, which has no siblings; target it as the parent",
			ERR_ROOT,
			id,
		)
	}

	parent_location := tree.nodes[sibling.parent.id]
	return sibling.parent, parent_location, sibling.index + offset, ""
}

target_node_id :: proc(target: Target) -> string {
	switch destination in target {
	case Into:
		return destination.parent_id
	case Before_Node:
		return destination.id
	case After_Node:
		return destination.id
	}

	panic("design: unknown target")
}

// checked returns the document when it is within every limit.
checked :: proc(doc: Document) -> (Document, string) {
	if err := validate(doc); err != "" {
		return {}, err
	}

	return doc, ""
}


ids_of :: proc(nodes: []Node) -> []string {
	ids := make([]string, len(nodes))
	for node, i in nodes {
		ids[i] = base_of(node).id
	}

	return ids
}


// replace_html puts the nodes parsed from HTML where node_id is. Elements whose id is in the
// replaced subtree keep it, and a single new root keeps the replaced node's id.
replace_html :: proc(
	doc: Document,
	node_id, src: string,
	lib: ^Library,
) -> (
	Document,
	Write_Result,
	string,
) {
	edited := clone_document(doc)
	tree := index_tree(&edited)
	found, err := tree_find(tree, node_id)
	if err != "" do return {}, {}, err

	if found.holder != nil {
		return {}, {}, fmt.aprintf("%s: %s holds what instance %s puts in a slot; replace its children, or the instance", ERR_INVALID_MOVE, node_id, found.holder.id)
	}

	if found.parent == nil {
		return {}, {}, strings.concatenate({ERR_ROOT, ": the frame root cannot be replaced; write its children with insert, or change it with update_styles"})
	}

	parse_warnings := new(Warnings)
	replaced_count := count_nodes(found.node)
	parent_depth := len(found.path) - 1
	parser := new_parser(&edited, tree, parse_warnings, replaced_count, parent_depth)
	defer parser_free(parser)

	if lib != nil do edited.lib = lib
	parser.lib = edited.lib
	parser.holder = found.parent.id

	for visited in all_nodes(found.node) {
		node := visited.node
		base := base_of(node)

		if instance, ok := node.(^Instance); ok {
			parser.old_instances[instance.id] = instance
		}

		parser.reusable[base.id] = true
		parser.names[base.id] = base.name

		same_name_nodes := parser.by_name[base.name]
		append(&same_name_nodes, node)
		parser.by_name[base.name] = same_name_nodes

		text_node, is_text := node.(^Text)
		if is_text && has_derived_name(text_node) {
			parser.derived[text_node.id] = true
		}

		box, is_box := node.(^Box)
		if is_box && len(box.children) == 1 {
			child_text, child_is_text := box.children[0].(^Text)
			child_is_derived_text :=
				child_is_text && has_derived_name(child_text) && box.name == child_text.name
			if child_is_derived_text {
				parser.derived[box.id] = true
			}
		}
	}

	parent_context := tree_parent_context(tree, found)
	nodes, parse_err := parse_html(parser, src, parent_context)
	if parse_err != "" {
		return {}, Write_Result{warnings = warnings_result(parse_warnings)}, parse_err
	}

	if len(nodes) == 1 && !parser.used[node_id] {
		base_of(nodes[0]).id = node_id
	}

	html := with_ids(src, nodes[:], named = parser.named)
	replaced_span := base_of(found.node).at
	source: string
	if replaced_span == {} {
		holder, holder_err := element_of(tree, found)
		if holder_err != "" do return {}, {}, holder_err

		holder_span := base_of(holder.node).at
		source = splice(edited.source, holder_span.open_end, holder_span.close_start, html)
	} else {
		source = splice(edited.source, replaced_span.start, replaced_span.end, html)
	}

	next, fresh, reload_err := reload(edited, source, edited.next_id)
	if reload_err != "" {
		return {}, Write_Result{warnings = warnings_result(parse_warnings)}, reload_err
	}

	result := Write_Result {
		ids      = ids_of(nodes[:]),
		warnings = merge_warnings(warnings_result(parse_warnings), fresh),
	}

	return next, result, ""
}

Style_Update :: struct {
	prop:  string,
	// value is empty to remove the property.
	value: string,
}

// Not nested in the sort callback below, which crashes the compiler (odin-lang/Odin#8740).
is_shorthand :: proc(prop: string) -> bool {
	longhands := longhands_of(prop)
	return len(longhands) > 1 || longhands[0] != prop
}

style_updates :: proc(styles: Styles) -> ([dynamic]Style_Update, string) {
	updates := make([dynamic]Style_Update, 0, len(styles))

	for key, raw in styles {
		prop := normalize_prop(key)
		if prop == "" do return nil, "style names cannot be empty"

		value := strings.trim_space(raw)
		for update in updates {
			if update.prop == prop && update.value != value {
				return nil, fmt.aprintf(
					"%s is set twice, to %q and %q: set it once",
					prop,
					min(update.value, value),
					max(update.value, value),
				)
			}
		}
		append(&updates, Style_Update{prop, value})
	}

	// A map has no order, so what sets more goes first and narrower properties refine it, as an
	// agent means: border-color, then border-bottom, then border-bottom-color. Removals go first,
	// so a property set anew beside one removed stays, such as border-color beside border.
	slice.sort_by(updates[:], proc(a, b: Style_Update) -> bool {
		a_is_removal := a.value == ""
		b_is_removal := b.value == ""
		if a_is_removal != b_is_removal do return a_is_removal

		a_sets_count := len(removed_by(a.prop))
		b_sets_count := len(removed_by(b.prop))
		if a_sets_count != b_sets_count do return a_sets_count > b_sets_count

		a_is_shorthand := is_shorthand(a.prop)
		b_is_shorthand := is_shorthand(b.prop)
		if a_is_shorthand != b_is_shorthand do return a_is_shorthand

		return a.prop < b.prop
	})

	return updates, ""
}

// removed_by lists the longhands a property sets, through nested shorthands.
removed_by :: proc(prop: string) -> [dynamic]string {
	removed: [dynamic]string

	for longhand in longhands_of(prop) {
		if longhand == prop {
			append(&removed, prop)
			continue
		}

		for nested in removed_by(longhand) {
			append(&removed, nested)
		}
	}

	return removed
}

merge_decls :: proc(
	current: []Decl,
	updates: []Style_Update,
	hidden: bool,
	scope: Scope,
) -> [dynamic]Decl {
	// Every box's current CSS says display: flex, with flex-direction: column for a column.
	// Setting display starts the box over as CSS reads it: a flex row unless the update gives a
	// direction. On a hidden node display only shows it again, as it was.
	has_direction := hidden
	for style_update in updates {
		if style_update.prop == "flex-direction" || style_update.prop == "flex-flow" {
			has_direction = true
		}
	}

	merged := make([dynamic]Decl, len(current))
	copy(merged[:], current)

	for style_update in updates {
		removed := removed_by(style_update.prop)
		if style_update.prop == "display" && !has_direction {
			append(&removed, "flex-direction")
		}

		kept := make([dynamic]Decl, 0, len(merged))
		for decl in merged {
			if !slice.contains(removed[:], decl.prop) {
				append(&kept, decl)
			}
		}
		merged = kept

		if style_update.value != "" {
			for decl in expand({Decl{style_update.prop, style_update.value}}, scope) {
				append(&merged, decl)
			}
		}
	}

	return merged
}

node_scope :: proc(warnings: ^Warnings, node: Node) -> Scope {
	base := base_of(node)
	element := fmt.aprintf("%s %s %q", type_of(node), base.id, base.name)

	return Scope{warnings = warnings, element = element, node_id = base.id}
}

// root_hug is whether a frame's instances hug their content after updates to its root: width
// or height fit-content makes them, a size in px stops it.
root_hug :: proc(updates: []Style_Update, w, h: bool) -> (bool, bool) {
	w := w
	h := h

	for style_update in updates {
		value := style_update.value
		fits_content :=
			strings.has_suffix(value, "fit-content") ||
			value == "max-content" ||
			value == "min-content"

		switch {
		case value == "":
		case style_update.prop == "width":
			w = fits_content
		case style_update.prop == "height":
			h = fits_content
		}
	}

	return w, h
}

// rebuild_root keeps what a frame always is: a fixed size. A root that hugs on an axis keeps its
// px size there for the canvas card. The card always clips; placed as an instance, a root clips
// only when written overflow: hidden, as a browser would.
rebuild_root :: proc(old, root: ^Box, scope: Scope, hug_w, hug_h: bool) -> (^Box, bool) {
	// A relative root stays one, the containing block of its absolute children; it can't move.
	has_offsets := root.x != nil || root.y != nil || root.right != nil || root.bottom != nil
	positioned := has_offsets || (root.positioning != .Static && root.positioning != .Relative)
	if positioned {
		warn(
			scope,
			"position",
			"",
			"a frame's position is its place on the canvas",
			"move frames on the canvas",
		)
		if root.positioning != .Relative do root.positioning = .Static
		root.x = nil
		root.y = nil
		root.right = nil
		root.bottom = nil
	}

	Side :: struct {
		name:           string,
		size, old_size: ^Size,
		hug:            bool,
	}

	sides := []Side{{"width", &root.w, &old.w, hug_w}, {"height", &root.h, &old.h, hug_h}}
	for side in sides {
		if side.size.mode != .Fixed && side.hug {
			side.size^ = side.old_size^
			continue
		}

		if side.size.mode != .Fixed {
			warn(
				scope,
				side.name,
				"",
				"frames have a fixed size, or fit-content to make instances hug",
				strings.concatenate({"set ", side.name, " in px, such as 1440px"}),
			)
			side.size^ = side.old_size^
			continue
		}

		out_of_range := side.size.px < 1 || side.size.px > MAX_FRAME_SIDE
		if out_of_range {
			warn(
				scope,
				side.name,
				css_px(side.size.px),
				fmt.aprintf("frames are 1 to %dpx", MAX_FRAME_SIDE),
				"",
			)
			side.size^ = side.old_size^
			continue
		}

		side.size.px = round2(side.size.px)
	}

	resized := root.w != old.w || root.h != old.h

	return root, resized
}

// propagate_text updates what nodes inherited: a value equal to the old inherited one was
// inherited, since text nodes store resolved styles.
propagate_text :: proc(nodes: []Node, old_inherited, new_inherited: Inherited) {
	for child in nodes {
		#partial switch node in child {
		case ^Text:
			inherit_change(node, old_inherited, new_inherited)
			if marker := node.marker; marker != nil {
				marker.typography = marker_typography(marker.kind, node.typography)
			}
			propagate_text(node.children[:], old_inherited, new_inherited)

		case ^Box:
			old_box_inherited := inherited_with(old_inherited, node.text_style)
			new_box_inherited := inherited_with(new_inherited, node.text_style)
			if control := node.control; control != nil {
				control.typography = inherited_typography(new_box_inherited)
				control.transform = new_box_inherited.transform
			}
			if marker := node.marker; marker != nil {
				item := inherited_typography(new_box_inherited)
				marker.typography = marker_typography(marker.kind, item)
			}
			propagate_text(node.children[:], old_box_inherited, new_box_inherited)

		case ^SVG:
			if !node.own_color && node.color == old_inherited.typo.color {
				node.color = new_inherited.typo.color
			}

		case ^Instance:
			propagate_text(node.children[:], old_inherited, new_inherited)
		}
	}
}

inherit_change :: proc(text: ^Text, old_inherited, new_inherited: Inherited) {
	typo := &text.typography
	was := old_inherited.typo
	now := new_inherited.typo

	// A property follows the inherited value when the text did not write it itself and still
	// holds the old inherited one.
	follows :: proc(text: ^Text, prop: Text_Prop, equal: bool) -> bool {
		return prop not_in text.own && equal
	}

	if follows(text, .Color, typo.color == was.color) {
		typo.color = now.color
	}
	if follows(text, .Font_Family, typo.font_family == was.font_family) {
		typo.font_family = now.font_family
	}
	if follows(text, .Font_Weight, typo.font_weight == was.font_weight) {
		typo.font_weight = now.font_weight
	}
	if follows(text, .Italic, typo.italic == was.italic) {
		typo.italic = now.italic
	}
	if follows(text, .Letter_Spacing, typo.letter_spacing == was.letter_spacing) {
		typo.letter_spacing = now.letter_spacing
	}
	if follows(text, .Word_Spacing, typo.word_spacing == was.word_spacing) {
		typo.word_spacing = now.word_spacing
	}
	if follows(text, .Text_Indent, typo.text_indent == was.text_indent) {
		typo.text_indent = now.text_indent
	}
	if follows(text, .Text_Align_Last, typo.text_align_last == was.text_align_last) {
		typo.text_align_last = now.text_align_last
	}
	if follows(text, .Text_Align, typo.text_align == was.text_align) {
		typo.text_align = now.text_align
	}
	if follows(text, .Decoration, typo.decoration == was.decoration) {
		typo.decoration = now.decoration
	}
	if follows(text, .Font_Features, typo.font_features == was.font_features) {
		typo.font_features = now.font_features
	}
	if follows(text, .Wrap, typo.wrap == was.wrap) {
		typo.wrap = now.wrap
	}
	if follows(text, .Shadows, typo.shadows == was.shadows) {
		typo.shadows = now.shadows
	}
	if follows(text, .Stroke, typo.stroke == was.stroke) {
		typo.stroke = now.stroke
	}
	if follows(text, .Weight_Axis, typo.weight_axis == was.weight_axis) {
		typo.weight_axis = now.weight_axis
	}

	old_size := typo.font_size
	if follows(text, .Font_Size, typo.font_size == was.font_size) {
		typo.font_size = now.font_size
	}

	old_line_height := line_height_multiple(old_inherited.line_height, old_size)
	line_height_was_inherited := round4(typo.line_height) == round4(old_line_height)
	if follows(text, .Line_Height, line_height_was_inherited) {
		typo.line_height = line_height_multiple(new_inherited.line_height, typo.font_size)
	}

	if follows(text, .Transform, text.transform == old_inherited.transform) {
		text.transform = new_inherited.transform
	}
}

// text_base is the style of a text's own element, which its spans are relative to.
text_base :: proc(text: ^Text) -> Typography {
	if text.folded != nil do return text.folded.base

	return text.typography
}

// text_formats are the formats of a text's runs as its element holds them, one per span, or one
// for all of the text.
text_formats :: proc(text: ^Text, allocator := context.allocator) -> []Span {
	if len(text.spans) > 0 {
		formats := make([]Span, len(text.spans), allocator)
		copy(formats, text.spans[:])
		return formats
	}

	formats := make([]Span, 1, allocator)
	if text.folded != nil do formats[0] = text.folded.span

	return formats
}

// merge_spans joins neighbours with the same formatting.
merge_spans :: proc(spans: []Span) -> [dynamic]Span {
	merged: [dynamic]Span
	for span in spans {
		merged_count := len(merged)
		if merged_count > 0 && same_format(merged[merged_count - 1], span) {
			last := &merged[merged_count - 1]
			last.text = strings.concatenate({last.text, span.text})
			continue
		}

		append(&merged, span)
	}

	return merged
}

// set_text replaces a text node's content with plain text or inline-formatted HTML (b, strong,
// i, em, u, s, span with color, font-weight, font-style, font-family, text-decoration, br).
// White space is kept as written.
set_text :: proc(doc: Document, node_id, content: string) -> (Document, [dynamic]Warning, string) {
	parse_warnings := new(Warnings)
	probe := new(Text)
	scope := Scope {
		warnings = parse_warnings,
		element  = node_id,
	}
	themed := doc
	parse_err := parse_rich_text(content, probe, root_parent_context(&themed).inherit, scope)
	if parse_err != "" do return {}, nil, parse_err

	plain := plain_text(probe)
	pre_wrap := needs_pre_wrap(plain) || strings.contains(plain, "\n")
	edited, fresh, err := source_content(doc, node_id, content, pre_wrap)
	if err != "" do return {}, nil, err

	return edited, merge_warnings(warnings_result(parse_warnings), fresh), ""
}

// edit_text sets a text node's content the way the canvas's text editing draws it, for the
// text was it started from. Spans, when given, are the whole text with each run's formatting,
// relative to text_base; runs of the same formatting merge. Without spans (has_spans false) the
// text has no formatting but its element's. White space is kept.
edit_text :: proc(
	doc: Document,
	node_id, was, content: string,
	spans: []Span,
	has_spans: bool,
) -> (
	Document,
	string,
) {
	doc := doc
	tree := index_tree(&doc)
	found, err := tree_find(tree, node_id)
	if err != "" do return {}, err

	text, ok := found.node.(^Text)
	if !ok {
		return {}, fmt.aprintf("%s: %s is a %s", ERR_NOT_TEXT, node_id, type_of(found.node))
	}

	// A save retried after its answer was lost finds its own text.
	current := plain_text(text)
	if current != was && current != content {
		return {}, fmt.aprintf("%s: %s", ERR_TEXT_CHANGED, node_id)
	}

	// Text emptied on the canvas goes, like in Figma, in the same save and undo step.
	if content == "" {
		next, _, delete_err := delete_nodes(doc, {node_id})
		return next, delete_err
	}

	edited := new(Text)
	edited^ = text^
	switch {
	case !has_spans:
		edited.text = content
		edited.spans = nil
	case:
		edited.spans = merge_spans(spans)
	}

	// Its atomic inlines stay as written, where the edit left their characters.
	if strings.count(plain_text(edited), OBJECT_STRING) != len(text.children) {
		return {}, fmt.aprintf("%s: %s holds elements in its text; change its html to remove them", ERR_INVALID, node_id)
	}
	atoms := make([]string, len(text.children))
	for child, i in text.children {
		at := base_of(child).at
		if at != {} do atoms[i] = doc.source[at.start:at.end]
	}
	edited_html := rich_text(edited, atoms)
	pre_wrap := needs_pre_wrap(plain_text(edited))
	next, fresh, source_err := source_content(doc, node_id, edited_html, pre_wrap)
	if source_err != "" do return {}, source_err
	if len(fresh) > 0 do return {}, rejected(fresh[:])

	return next, ""
}

// instance_text is the text prop an instance of the frame sets on node_id, a text drawn from its
// component; texts that aren't a text prop of the instance's own component have none.
instance_text :: proc(
	doc: Document,
	lib: ^Library,
	node_id: string,
) -> (
	instance: ^Instance,
	param: Param,
	ok: bool,
) {
	instance_id, _, inner := strings.partition(node_id, "/")
	if inner == "" || strings.contains(inner, "/") {
		return nil, {}, false
	}

	instance = instance_of(doc, instance_id) or_return
	component := lookup(lib, instance.component) or_return

	for marked in signature_of(component.doc).params {
		if marked.type != PARAM_TEXT do continue

		text, is_text := text_of_layer(find_node(component.doc.root, marked.layer))
		if is_text && text.id == inner {
			return instance, marked, true
		}
	}

	return nil, {}, false
}

// set_instance_text sets the text prop an instance shows in node_id, a text drawn from its component.
set_instance_text :: proc(
	doc: Document,
	lib: ^Library,
	node_id, content: string,
) -> (
	Document,
	string,
) {
	instance, param, ok := instance_text(doc, lib, node_id)
	if !ok {
		return {}, fmt.aprintf("%s: %s is not a text prop of an instance", ERR_NOT_TEXT, node_id)
	}

	span := instance.at
	tag := doc.source[span.start:span.open_end]
	set_tag := tag_set(tag, param.name, escape_attr(content))
	return reloaded(doc, splice(doc.source, span.start, span.open_end, set_tag), doc.next_id)
}

// has_derived_name reports a text still named after its own text, which no one chose by hand:
// the name is made from the text, so comparing the two needs no stored flag.
has_derived_name :: proc(text: ^Text) -> bool {
	return text.name == text_name(plain_text(text))
}


// duplicate copies a node with new ids to target, or right after the node without one.
duplicate :: proc(
	doc: Document,
	node_id: string,
	target: Maybe(Target),
) -> (
	Document,
	Copied,
	string,
) {
	doc := doc
	tree := index_tree(&doc)
	found, err := tree_find(tree, node_id)
	if err != "" do return {}, {}, err

	destination, ok := target.?
	if !ok {
		if !located_is_root(found) && found.parent == nil {
			return {}, {}, fmt.aprintf("%s: %s holds what an instance puts in a slot", ERR_INVALID_MOVE, node_id)
		}

		if found.parent == nil {
			return {}, {}, strings.concatenate({ERR_ROOT, ": to copy a whole frame duplicate its file; to copy its content give a parent"})
		}

		destination = After_Node{node_id}
	}

	return duplicate_to(doc, doc, node_id, destination)
}


check_fits :: proc(tree: ^Tree, parent_location: ^Located, node: Node) -> string {
	total := len(tree.nodes) + count_nodes(node)
	if total > MAX_NODES {
		return limit_error(
			"the frame would have %d nodes, over the limit of %d; split it into more frames",
			total,
			MAX_NODES,
		)
	}

	depth := len(parent_location.path) + 1 + subtree_depth(node)
	if depth > MAX_DEPTH {
		return limit_error(
			"nodes would nest %d levels deep, over the limit of %d; flatten the structure",
			depth,
			MAX_DEPTH,
		)
	}

	return ""
}


// move_to moves a node from src to target in another frame, where it gets new ids. It returns
// both changed documents.
move_to :: proc(
	src, dst: Document,
	node_id: string,
	target: Target,
) -> (
	Document,
	Document,
	Copied,
	string,
) {
	src := src
	if doc_file_id(src) == doc_file_id(dst) {
		return {}, {}, {}, fmt.aprintf("%s: both nodes are in frame %d; use a move within it", ERR_INVALID_MOVE, doc_file_id(src))
	}

	tree := index_tree(&src)
	found, err := tree_find(tree, node_id)
	if err != "" do return {}, {}, {}, err

	if found.parent == nil {
		return {}, {}, {}, fmt.aprintf("%s: %s cannot be moved: it is the frame root, or holds an instance's slot", ERR_ROOT, node_id)
	}

	new_dst, copied, duplicate_err := duplicate_to(src, dst, node_id, target)
	if duplicate_err != "" do return {}, {}, {}, duplicate_err

	new_src, _, delete_err := delete_nodes(src, {node_id})
	if delete_err != "" do return {}, {}, {}, delete_err

	return new_src, new_dst, copied, ""
}
