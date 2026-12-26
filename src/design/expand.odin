package design

import "core:fmt"
import "core:slice"
import "core:strings"

expand_frame :: proc(doc: Document, lib: ^Library) -> Document {
	if !needs_expansion(doc) do return doc

	expander := Expander {
		lib = lib,
	}

	// A frame that fits its content keeps doing so, so the renderer lays it out instead of
	// drawing the stored size.
	root := expander_frame(&expander, doc, {doc_file_id(doc)}, 0)
	if doc.hug_w do root.w = SIZE_HUG
	if doc.hug_h do root.h = SIZE_HUG

	drop_hidden(root)

	return Document{root = root, next_id = doc.next_id}
}

// needs_expansion reports a document that draws differently from how it is stored.
needs_expansion :: proc(doc: Document) -> bool {
	for visited in all_nodes(doc.root) {
		_, instance := visited.node.(^Instance)
		if instance || base_of(visited.node).hidden {
			return true
		}
	}

	return false
}

Expander :: struct {
	lib:    ^Library,
	nodes:  int,
	// placed are the components read so far, by file: one placed again in a place like it is copied
	// instead of read from its source.
	placed: map[i64][dynamic]Placed_Component,
}

// Placed_Component is what component_in_place read for a place, before props and slots.
Placed_Component :: struct {
	placement: ^Placement,
	theme:     ^Theme,
	dark:      bool,
	root:      ^Box,
	contents:  bool,
	// holds is component_holds: where it doesn't, what is around the place counts too.
	holds:     bool,
}

// The most places kept of one component, as looking through them takes time too.
MAX_PLACES_KEPT :: 8

expander_theme :: proc(expander: ^Expander) -> ^Theme {
	if expander.lib == nil do return nil

	return expander.lib.theme
}

// Past this many expanded layers, further instances draw as placeholders.
MAX_EXPANDED_NODES :: 4 * MAX_NODES

// expander_frame is a frame's tree with its instances expanded. Ids are the frame's own,
// derived inside instances; hidden layers are still in it, so props can show them.
expander_frame :: proc(expander: ^Expander, doc: Document, stack: []i64, depth: int) -> ^Box {
	root := clone_node(doc.root).(^Box)
	expander.nodes += count_nodes(root)

	inherited := inherited_with(
		root_inherited(expander_theme(expander), doc.dark),
		root.text_style,
	)
	instances_in(expander, &root.children, inherited, stack, depth, true)

	return root
}

// instances_in expands the instances among a layer's children, which inherit in_. An instance can
// leave absolute layers outside it: they go after the child they come from when the layer holds
// them, as the parser does with those of an element, and are the result when it doesn't.
instances_in :: proc(
	expander: ^Expander,
	children: ^[dynamic]Node,
	in_: Inherited,
	stack: []i64,
	depth: int,
	holds: bool,
) -> [dynamic]Node {
	expanded := make([dynamic]Node, 0, len(children))
	all_left: [dynamic]Node
	for child in children {
		left: [dynamic]Node
		#partial switch layer in child {
		case ^Instance:
			root, contents, root_left := expander_instance(expander, layer, in_, stack, depth)
			left = root_left
			if contents {
				for node in root.children do base_of(node).outside = layer.outside
				mark_left(root.children[:], layer.in_slots[:])
				append(&expanded, ..root.children[:])
			} else {
				root.outside = layer.outside
				append(&expanded, root)
			}
		case ^Box:
			box_inherited := inherited_with(in_, layer.text_style)
			left = instances_in(
				expander,
				&layer.children,
				box_inherited,
				stack,
				depth,
				holds_absolute(layer),
			)
			if layer.hidden do left = nil
			append(&expanded, child)
		case ^Text:
			inherited := text_inherited(in_, layer)
			left = instances_in(expander, &layer.children, inherited, stack, depth, false)
			append(&expanded, child)
		case:
			append(&expanded, child)
		}

		mark_left(left[:], base_of(child).in_slots[:])
		if box, is_box := child.(^Box); is_box && box.slot != nil do mark_left(left[:], {box.id})

		if !holds {
			append(&all_left, ..left[:])
			continue
		}

		for node in left do base_of(node).outside = false
		append(&expanded, ..left[:])
	}
	children^ = expanded

	return all_left
}

// mark_left has layers left outside one written in slots go when those are filled, as it does.
@(private = "file")
mark_left :: proc(left: []Node, slots: []string) {
	for node in left do append(&base_of(node).in_slots, ..slots)
}

// holds_absolute reports a box the parser places absolute layers from further inside against: one
// with a position whose content it reads as a list of layers.
@(private = "file")
holds_absolute :: proc(box: ^Box) -> bool {
	in_rows := box.table == .Table || box.table == .Row
	return box.positioning != .Static && !box.flow_text && !in_rows
}

// component_holds is whether a component's root styled with decls holds its absolute layers where
// it is placed, as its frame does. One without a box of its own or laid out as rows can't.
component_holds :: proc(decls: []Decl, part: Placed_Part) -> bool {
	switch part {
	case .Row_Group, .Row:
		return false
	case .Cell, .Caption:
		return true
	case .None:
	}

	switch display_of(decls) {
	case "contents", "table", "inline-table":
		return false
	}

	return true
}

// text_inherited is what the layers on a text's lines inherit, in a parent that passes down in_.
@(private = "file")
text_inherited :: proc(in_: Inherited, text: ^Text) -> Inherited {
	typography := text_base(text)
	line_height := typography.line_height
	if typography.line_height_px do line_height *= typography.font_size

	inherited := in_
	inherited.typo = typography
	inherited.line_height = Line_Height{line_height, typography.line_height_px}
	inherited.transform = text.transform

	return inherited
}

with_stack :: proc(stack: []i64, file: i64) -> []i64 {
	extended := make([]i64, len(stack) + 1)
	copy(extended, stack)
	extended[len(stack)] = file

	return extended
}

// expander_component is an instance's component tree where the instance places it, with its
// props, its ids still the component's own. The component's source is read again there, as a div
// with its root's style and then the tag's: what a style means depends on the parent. The second
// result is whether it is display: contents, when only the box's children are drawn.
expander_component :: proc(
	expander: ^Expander,
	component: Component,
	instance: ^Instance,
	in_: Inherited,
	stack: []i64,
	depth: int,
) -> (
	root: ^Box,
	contents: bool,
	read: bool,
) {
	holds: bool
	root, contents, holds, read = expander_place(expander, component, instance, in_)
	if !read do return nil, false, false

	expander.nodes += count_nodes(root)

	show_layers(root, instance.props)

	component_stack := with_stack(stack, component.file)
	left := instances_in(
		expander,
		&root.children,
		inherited_with(in_, root.text_style),
		component_stack,
		depth + 1,
		holds,
	)
	// Its own come after those of its instances, as once detached.
	own_at := len(root.children)
	for node, i in root.children {
		if base_of(node).outside {
			own_at = i
			break
		}
	}
	inject_at(&root.children, own_at, ..left[:])

	return apply_props(root, instance.props, signature_of(component.doc)), contents, true
}

// expander_place is component_in_place, copying what it read before for a place like this one.
expander_place :: proc(
	expander: ^Expander,
	component: Component,
	instance: ^Instance,
	in_: Inherited,
) -> (
	root: ^Box,
	contents: bool,
	holds: bool,
	read: bool,
) {
	places := expander.placed[component.file]
	for place in places {
		same_theme := place.theme == in_.theme && place.dark == in_.dark
		if !same_theme || !same_place(place.placement, instance.placed) do continue
		if place.holds || same_context(place.placement.containing, instance.placed.containing) {
			return clone_node(place.root).(^Box), place.contents, place.holds, true
		}
	}

	root, contents, holds, read = component_in_place(component, instance, in_)
	if !read || len(places) >= MAX_PLACES_KEPT do return root, contents, holds, read

	place := Placed_Component {
		placement = instance.placed,
		theme     = in_.theme,
		dark      = in_.dark,
		root      = clone_node(root).(^Box),
		contents  = contents,
		holds     = holds,
	}
	append(&places, place)
	expander.placed[component.file] = places

	return root, contents, holds, true
}

// same_place reports two places where a component reads the same. Margins don't matter to that.
same_place :: proc(a, b: ^Placement) -> bool {
	if a == b do return true
	if a == nil || b == nil || a.atom != b.atom do return false
	if a.part != b.part || a.valign != b.valign do return false
	if !slice.equal(a.decls, b.decls) do return false

	return same_context(a.parent, b.parent)
}

// same_context reports two parents whose children resolve the same. What a grid knows of its cells
// isn't compared.
@(private = "file")
same_context :: proc(parent, other: Parent_Context) -> bool {
	if parent.grid != nil || other.grid != nil do return false
	if len(parent.areas) > 0 || len(other.areas) > 0 do return false

	same_sides :=
		parent.inner_w == other.inner_w &&
		parent.inner_h == other.inner_h &&
		parent.outer_w == other.outer_w &&
		parent.outer_h == other.outer_h &&
		parent.border == other.border &&
		parent.viewport == other.viewport
	same_layout :=
		parent.layout == other.layout &&
		parent.align == other.align &&
		parent.justify_items == other.justify_items &&
		parent.flow == other.flow &&
		parent.inline == other.inline &&
		parent.wrap_back == other.wrap_back &&
		parent.positioned == other.positioned
	return same_sides && same_layout && parent.inherit == other.inherit
}

component_in_place :: proc(
	component: Component,
	instance: ^Instance,
	in_: Inherited,
) -> (
	root: ^Box,
	contents: bool,
	holds: bool,
	read: bool,
) {
	if instance.placed == nil do return nil, false, false, false

	fragment, err := parse_source(component.doc.source, component.doc.lib)
	if err != "" do return nil, false, false, false

	root_el: ^Html_Node
	for html_node in fragment {
		if html_node.type == .Element do root_el = html_node
	}
	if root_el == nil do return nil, false, false, false

	// The parser numbers its nodes on a document of its own.
	doc := component.doc
	doc.dark = in_.dark
	doc.root = new_clone(component.doc.root^)
	doc.root.children = nil
	parser := new_parser(&doc, index_tree(&doc), new_warnings(), 0, 0)
	defer parser_free(parser)
	parser.lib = component.doc.lib
	parser.stored = true
	parser.component_root = root_el
	parser.viewport = instance.placed.parent.viewport
	parser.containing = instance.placed.containing
	parser.reusable[component.doc.root.id] = true
	keep_ids(parser, root_el)
	decls := component_decls(component.doc, root_el, instance.placed.decls)
	parser.styles[root_el] = decls

	parent := instance.placed.parent
	parent.inherit.theme = in_.theme
	parent.inherit.dark = in_.dark
	root_style := computed(parser, root_el, parent, discard_scope())
	drop_layout_space(root_el, root_style.inherit.white_space)

	nodes: []Node
	is_part := instance.placed.part != .None
	contents = !is_part && display_of(decls) == "contents"
	only_text := contents && root_el.first_child != nil
	for child in child_nodes(root_el) do only_text &&= child.type == .Text
	if is_part {
		nodes = component_part(parser, root_el, instance.placed, parent)
		contents = instance.placed.part == .Row_Group
	} else if only_text {
		// Its text is in a line of the parent's font.
		text := anonymous_text(parser, {root_el}, parent, 0)
		if text != nil do nodes = slice.clone([]Node{text})
	} else {
		nodes = parse_element(parser, root_el, parent, 0)
	}
	if parser.err != "" do return nil, false, false, false
	holds = component_holds(decls, instance.placed.part)
	for node in parser.hoisted do base_of(node).outside = true

	if contents {
		root = new(Box)
		root.id = component.doc.root.id
		append(&root.children, ..nodes)
		append(&root.children, ..parser.hoisted[:])
		return root, true, holds, true
	}

	if len(nodes) != 1 do return nil, false, false, false

	if instance.placed.atom do atom_set(parser, root_el, nodes[0], parent)
	root, read = nodes[0].(^Box)
	if read do append(&root.children, ..parser.hoisted[:])

	return root, false, holds, read
}

// component_decls are what styles a component's root where it is placed: a frame's flex column,
// the size the component has as a frame unless it fits its content, its own style and the tag's.
component_decls :: proc(doc: Document, root_el: ^Html_Node, placed: []Decl) -> []Decl {
	own_decls := decls_of_attr(root_el)
	sets_display := false
	for decl in own_decls do sets_display ||= decl.prop == "display"

	decls: [dynamic]Decl
	// As in its frame, a root that sets its display starts over: display: flex is a row.
	if !sets_display {
		append(&decls, Decl{"display", "flex"}, Decl{"flex-direction", "column"})
	}
	if !doc.hug_w do append(&decls, Decl{"width", css_px(doc.root.w.px)})
	if !doc.hug_h do append(&decls, Decl{"height", css_px(doc.root.h.px)})

	for decl in own_decls {
		// A frame's own sides are px, or fit its content.
		is_side := decl.prop == "width" || decl.prop == "height"
		in_frame := strings.contains(decl.value, "%") || strings.contains(decl.value, "content")
		if is_side && in_frame do continue

		append(&decls, decl)
	}
	append(&decls, ..placed)

	return decls[:]
}

// expander_instance is an instance's component with its props and slot content, placed where
// the instance is, which passes down in_.
//
// Layers keep their inherited text styles resolved, so each part is moved from what it was
// resolved against to where it is drawn, as CSS inheritance would: the component, written as a
// frame of its own, to the instance's place; slot content, written in the host, to its slot box.
// The second result is whether its children take its place, as display: contents does, and the
// third its absolute layers that go against a box around it.
expander_instance :: proc(
	expander: ^Expander,
	instance: ^Instance,
	in_: Inherited,
	stack: []i64,
	depth: int,
) -> (
	^Box,
	bool,
	[dynamic]Node,
) {
	in_stack := false
	for file in stack {
		if file == instance.component do in_stack = true
	}

	component, ok := instance_component(expander.lib, instance)
	switch {
	case !ok:
		return placeholder(instance, "missing component"), false, nil
	case depth >= MAX_INSTANCE_DEPTH:
		return placeholder(instance, "nested too deep"), false, nil
	case in_stack:
		return placeholder(instance, "places itself"), false, nil
	case expander.nodes > MAX_EXPANDED_NODES:
		return placeholder(instance, "too many layers"), false, nil
	}

	root, contents, read := expander_component(expander, component, instance, in_, stack, depth)
	if !read do return placeholder(instance, "unreadable component"), false, nil

	slots: map[string]^Box
	slots_inherit: map[^Box]Inherited
	if len(instance.children) > 0 {
		slots = slot_boxes(root)
		slots_inherit = slots_inherited(root, in_)
	}
	prefix_ids(root, instance.id)

	for child in instance.children {
		holder := child.(^Box) or_continue

		name := holder.slot.? or_else ""
		target, found := slots[name]
		if strings.contains(name, "/") {
			target, found = nested_slot(root, instance.id, name)
		}
		if !found || len(holder.children) == 0 {
			continue
		}

		content := new(Box)
		content.children = holder.children
		written := inherited_with(in_, holder.text_style)
		instances_in(expander, &content.children, written, stack, depth, true)

		if slot_inherited, has := slots_inherit[target]; has {
			propagate_text(content.children[:], written, slot_inherited)
		}
		target.children = content.children
		drop_written_in(root, target.id)
		// Its content's absolute layers go against it, as once detached.
		position_for_layers(target)
	}

	kept := make([dynamic]Node, 0, len(root.children))
	left: [dynamic]Node
	for node in root.children {
		if base_of(node).outside {
			append(&left, node)
		} else {
			append(&kept, node)
		}
	}
	root.children = kept

	if contents {
		if instance.hidden do return new(Box), true, nil
		return root, true, left
	}

	place(root, instance)
	if root.hidden do left = nil

	return root, false, left
}

// nested_slot finds the slot box of an instance nested in an expanded component, by the slot's
// name with the nested instance's id path (41-2/footer): a box of that instance's own layers.
nested_slot :: proc(root: ^Box, instance_id, name: string) -> (^Box, bool) {
	slash := strings.last_index(name, "/")
	nested_id := derived_id(instance_id, name[:slash])
	prefix := strings.concatenate({nested_id, "/"})
	slot := name[slash + 1:]

	for visited in all_nodes(root) {
		box := visited.node.(^Box) or_continue

		own, under := cut_prefix(box.id, prefix)
		if under && !strings.contains(own, "/") {
			box_slot, has_slot := box.slot.?
			if has_slot && box_slot == slot {
				return box, true
			}
		}
	}

	return nil, false
}

slots_inherited :: proc(root: ^Box, in_: Inherited) -> map[^Box]Inherited {
	search :: proc(box: ^Box, parent_inherited: Inherited, found: ^map[^Box]Inherited) {
		inherited := inherited_with(parent_inherited, box.text_style)
		if box.slot != nil && box not_in found {
			found[box] = inherited
		}

		for child in box.children {
			if child_box, is_box := child.(^Box); is_box {
				search(child_box, inherited, found)
			}
		}
	}

	found := make(map[^Box]Inherited)
	search(root, in_, &found)

	return found
}

// placed_relative is whether a component's root is positioned where it is placed too: written
// position: relative, or the containing block of absolute layers, as a frame root is.
placed_relative :: proc(root: ^Box) -> bool {
	if root.positioning == .Relative do return true
	if root.table == .Table || root.table == .Row do return false

	for child in root.children {
		if base_of(child).positioning == .Absolute do return true
	}

	return false
}

// position_for_layers has a box that has no position hold the absolute layers in it, if any.
@(private = "file")
position_for_layers :: proc(box: ^Box) {
	if box.made_relative do box.positioning = .Static
	box.made_relative = box.positioning == .Static && placed_relative(box)
	if box.made_relative do box.positioning = .Relative
}

// drop_written_in removes the absolute layers written in the slot box slot_id and placed outside
// it, which go with what they were written in once it is filled.
@(private = "file")
drop_written_in :: proc(node: Node, slot_id: string) {
	children: ^[dynamic]Node
	box: ^Box
	#partial switch container in node {
	case ^Box:
		box = container
		children = &container.children
	case ^Text:
		children = &container.children
	case:
		return
	}

	kept := make([dynamic]Node, 0, len(children))
	for child in children {
		if slice.contains(base_of(child).in_slots[:], slot_id) do continue

		drop_written_in(child, slot_id)
		append(&kept, child)
	}
	if len(kept) == len(children) do return

	children^ = kept
	if box != nil && box.made_relative do position_for_layers(box)
}

// place makes an expanded component's root its instance.
place :: proc(root: ^Box, instance: ^Instance) {
	base := &root.base
	position_for_layers(root)
	base.id = instance.id
	base.name = instance.name
	base.prop = instance.prop
	base.switches = instance.switches
	base.in_slots = instance.in_slots
	base.hidden ||= instance.hidden
	if instance.to != "" do base.to = instance.to
	if root.fill == nil do root.fill = instance.placed.row_fill
	// Its frame may have collapsed its margins with its neighbours'.
	if instance.margin != instance.placed.margin do base.margin = instance.margin
}

// placeholder draws an instance that can't be expanded.
placeholder :: proc(instance: ^Instance, reason: string) -> ^Box {
	box := new(Box)
	box.base = instance.base

	box.fill = Solid {
		color = Color{254, 242, 242, 255},
	}
	box.stroke = Stroke {
		color = Color{239, 68, 68, 255},
		width = Sides{1, 1, 1, 1},
	}

	box.layout = .Column
	box.align = .Center
	box.justify = .Center
	box.padding = Sides{8, 12, 8, 12}
	box.name = strings.concatenate({instance.name, " (", reason, ")"})
	if !instance.sized_w do box.w = fixed(160)
	if !instance.sized_h do box.h = fixed(40)

	typography := DEFAULT_TYPOGRAPHY
	typography.font_size = 12
	typography.color = Color{185, 28, 28, 255}

	text := new(Text)
	text.id = strings.concatenate({instance.id, "/missing"})
	text.name = reason
	text.w = SIZE_HUG
	text.h = SIZE_HUG
	text.typography = typography
	text.text = strings.concatenate({instance.name, ": ", reason})

	box.children = make([dynamic]Node)
	append(&box.children, text)

	part := Placed_Part.None
	if instance.placed != nil do part = instance.placed.part
	switch part {
	case .None:
	case .Caption:
		box.table = .Caption
	case .Cell:
		box.table = .Cell
		box.cell = Cell {
			col_span = 1,
			row_span = 1,
		}
	case .Row, .Row_Group:
		box.table = .Cell
		box.cell = Cell {
			col_span = 1,
			row_span = 1,
		}
		box.id = strings.concatenate({instance.id, "/cell"})

		row := new(Box)
		row.id = instance.id
		row.name = box.name
		row.hidden = instance.hidden
		row.w = SIZE_HUG
		row.h = SIZE_HUG
		row.layout = .None
		row.table = .Row
		append(&row.children, box)
		return row
	}

	return box
}

// show_layers shows and hides a component's own layers by an instance's values before its instances
// expand, as one that leaves only its children has no layer to hide then.
@(private = "file")
show_layers :: proc(root: ^Box, props: map[string]string) {
	if len(props) == 0 do return

	for visited in all_nodes(root) {
		base := base_of(visited.node)
		if strings.contains(base.id, "/") do continue

		if len(base.switches) > 0 {
			base.hidden = switched_off(base.switches[:], props)
			continue
		}

		value, set := props[base.prop]
		if base.prop == "" || !set do continue
		if _, is_text := text_of_layer(visited.node); is_text do continue

		base.hidden = value == "false"
	}
}

// switched_off is whether any of switches hides its layer once props are set.
@(private = "file")
switched_off :: proc(switches: []Switch, props: map[string]string) -> bool {
	for switch_ in switches {
		hidden := switch_.hidden
		if value, set := props[switch_.prop]; set && switch_.prop != "" do hidden = value == "false"
		if hidden do return true
	}

	return false
}

// apply_props sets an instance's values on its component's own layers: those without a derived
// id. Whether a prop is a text comes from the signature: a nested instance marked with
// data-prop has expanded into a box by now, which may look like a text.
apply_props :: proc(root: ^Box, props: map[string]string, signature: Signature) -> ^Box {
	if len(props) == 0 do return root

	for visited in all_nodes(root) {
		node := visited.node
		base := base_of(node)
		value, ok := props[base.prop]
		if base.prop == "" || !ok || strings.contains(base.id, "/") {
			continue
		}

		param, _ := signature_param(signature, base.prop)

		around: []Switch
		if len(base.switches) > 0 do around = base.switches[1:]
		off_around := switched_off(around, props)

		text, is_text := text_of_layer(node)
		if is_text && param.type != PARAM_BOOLEAN {
			derived := has_derived_name(text)
			text.text = value
			text.spans = nil
			text.children = nil

			// A text hidden by default is optional: setting it shows it.
			base.hidden = off_around
			if derived {
				text.name = text_name(text.text)
			}

			continue
		}

		base.hidden = value == "false" || off_around
	}

	return root
}

// slot_boxes are a component's own slot boxes by name.
slot_boxes :: proc(root: ^Box) -> map[string]^Box {
	slots := make(map[string]^Box)

	for visited in all_nodes(root) {
		box, ok := visited.node.(^Box)
		if !ok || strings.contains(box.id, "/") {
			continue
		}

		name, has_slot := box.slot.?
		if has_slot && name not_in slots {
			slots[name] = box
		}
	}

	return slots
}

prefix_ids :: proc(root: ^Box, instance_id: string) {
	for visited in all_nodes(root) {
		base := base_of(visited.node)
		base.id = derived_id(instance_id, base.id)
		for &slot_id in base.in_slots do slot_id = derived_id(instance_id, slot_id)
	}

	root.id = instance_id
}

drop_hidden :: proc(node: Node) {
	if text, is_text := node.(^Text); is_text {
		drop_hidden_atoms(text)
		return
	}

	box, ok := node.(^Box)
	if !ok do return

	kept := make([dynamic]Node, 0, len(box.children))
	for child in box.children {
		if !base_of(child).hidden do append(&kept, child)
	}
	box.children = kept

	for child in box.children {
		drop_hidden(child)
	}
}

tree_instance :: proc(tree: ^Tree, id: string) -> (^Instance, ^Located, string) {
	found, err := tree_find(tree, id)
	if err != "" do return nil, nil, err

	instance, ok := found.node.(^Instance)
	if !ok {
		return nil, nil, fmt.aprintf("%s: %s is a %s", ERR_NOT_INSTANCE, id, type_of(found.node))
	}

	return instance, found, ""
}

// instance_of finds an instance of a frame's own layers.
instance_of :: proc(doc: Document, id: string) -> (^Instance, bool) {
	doc := doc
	instance, _, err := tree_instance(index_tree(&doc), id)
	return instance, err == ""
}

merge_css :: proc(old, add: map[string]string) -> map[string]string {
	css := make(map[string]string)
	for k, v in old {
		css[k] = v
	}

	for prop, value in add {
		prop := normalize_prop(prop)
		for longhand in removed_by(prop) {
			if longhand != prop do delete_key(&css, longhand)
		}

		css[prop] = value
	}

	return css
}

// drop_hidden_atoms takes the hidden atomic inlines out of a text, with their characters.
drop_hidden_atoms :: proc(text: ^Text) {
	hidden := false
	for child in text.children {
		hidden ||= base_of(child).hidden
	}
	if !hidden {
		for child in text.children {
			drop_hidden(child)
		}
		return
	}

	kept := make([dynamic]Node, 0, len(text.children))
	next := 0
	drop :: proc(part: string, children: []Node, kept: ^[dynamic]Node, next: ^int) -> string {
		builder := strings.builder_make()
		for character in part {
			if character != OBJECT_CHAR {
				strings.write_rune(&builder, character)
				continue
			}

			if next^ < len(children) && !base_of(children[next^]).hidden {
				strings.write_rune(&builder, character)
				append(kept, children[next^])
			}
			next^ += 1
		}
		return strings.to_string(builder)
	}

	if len(text.spans) == 0 {
		text.text = drop(text.text, text.children[:], &kept, &next)
	} else {
		spans := make([dynamic]Span, len(text.spans))
		for span, i in text.spans {
			spans[i] = span
			spans[i].text = drop(span.text, text.children[:], &kept, &next)
		}
		text.spans = spans
	}
	text.children = kept

	for child in text.children {
		drop_hidden(child)
	}
}
