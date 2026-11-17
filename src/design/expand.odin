#+feature dynamic-literals
package design

import "core:strings"

// expand_doc is a frame as it is drawn: in its default state, each instance replaced by its
// component's layers, and hidden layers left out. An instance's root keeps the instance's id and
// its other layers get derived ids. Expanded documents are only drawn: they are never stored
// and break the invariants encode checks.
expand_doc :: proc(doc: Document, lib: ^Library) -> Document {
	return expand_state(doc, "", lib)
}

expand_state :: proc(doc: Document, state: string, lib: ^Library) -> Document {
	if !needs_expansion(doc, state) do return doc
	return expand_with(doc, state, nil, lib)
}

expand_with :: proc(doc: Document, state: string, props: map[string]string, lib: ^Library) -> Document {
	e := Expander {
		lib = lib,
	}

	// Each state is a card of its own, at the size the state gives the frame.
	root, size := expander_frame(&e, doc, state, {doc_file_id(doc)}, 0)
	root = apply_props(root, props, signature_of(doc))

	// A frame that fits its content keeps doing so in every state that doesn't size it, so the
	// renderer lays it out instead of drawing the stored size.
	if v, ok := size.w.?; ok {
		root.w = v
	} else if doc.hug_w {
		root.w = SIZE_HUG
	}

	if v, ok := size.h.?; ok {
		root.h = v
	} else if doc.hug_h {
		root.h = SIZE_HUG
	}

	drop_hidden(root)
	return Document{root = root, next_id = doc.next_id}
}

// needs_expansion reports a document that draws differently in state from how it is stored.
needs_expansion :: proc(doc: Document, state: string) -> bool {
	if state != "" do return true

	for v in all_nodes(doc.root) {
		_, instance := v.node.(^Instance)
		if instance || base_of(v.node).hidden do return true
	}

	return false
}

Expander :: struct {
	lib:   ^Library,
	nodes: int,
}

// Past this many expanded layers, further instances draw as placeholders.
MAX_EXPANDED_NODES :: 4 * MAX_NODES

// Root_Size is a size a state gives a component's root, on each axis it sets.
Root_Size :: struct {
	w, h: Maybe(Size),
}

// expander_frame is a frame's tree in a state, its instances expanded. Ids are the frame's own,
// derived inside instances; hidden layers are still in it, so states can show them. It also
// returns the size the state gives the root, for instances.
expander_frame :: proc(e: ^Expander, doc: Document, state: string, stack: []i64, depth: int) -> (^Box, Root_Size) {
	root := clone_node(doc.root).(^Box)
	e.nodes += count_nodes(root)
	picks := fields(state)
	picked: [dynamic]State
	for s in doc.states do if contains_string(picks[:], s.name) do append(&picked, s)

	// What the states set on the frame's instances applies before those expand.
	settings := make(map[string]Change)
	for s in picked {
		for id, change in settings_of(s.changes) do settings[id] = merge_change(settings[id], change)
	}

	instances_in(e, root, inherited_with(root_inherited(), root.text_style), stack, depth, settings)

	size: Root_Size
	for s in picked {
		changes, sized := take_root_size(s.changes, doc.root.id)
		if w, ok := sized.w.?; ok do size.w = w
		if h, ok := sized.h.?; ok do size.h = h
		root = apply_changes(root, changes)
	}

	return root, size
}

// instances_in expands the instances in box, whose children inherit in.
instances_in :: proc(e: ^Expander, box: ^Box, in_: Inherited, stack: []i64, depth: int, settings: map[string]Change) {
	for child, i in box.children {
		#partial switch c in child {
		case ^Instance:
			settle(c, settings)
			box.children[i] = expander_instance(e, c, in_, stack, depth, settings)
		case ^Box:
			instances_in(e, c, inherited_with(in_, c.text_style), stack, depth, settings)
		}
	}
}

// settle gives an instance, a clone, the state and props a state of its frame sets on it.
settle :: proc(inst: ^Instance, settings: map[string]Change) {
	change, ok := settings[inst.id]
	if !ok do return
	if picks, has := change.state.?; has do inst.state = apply_picks(inst.state, picks)
	if len(change.props) > 0 && inst.props == nil do inst.props = make(map[string]string)
	for k, v in change.props do inst.props[k] = v
}

// settings_of are the changes that set instances' state or props.
settings_of :: proc(changes: map[string]Change) -> map[string]Change {
	out: map[string]Change

	for id, change in changes {
		if !change_sets_instance(change) do continue
		if out == nil do out = make(map[string]Change)

		out[id] = Change {
			state = change.state,
			props = change.props,
		}
	}

	return out
}

with_stack :: proc(stack: []i64, file: i64) -> []i64 {
	out := make([]i64, len(stack) + 1)
	copy(out, stack)
	out[len(stack)] = file
	return out
}

// expander_component is an instance's component tree in its state, with its props and the
// style its tag gives the root, its ids still the component's own.
expander_component :: proc(
	e: ^Expander,
	c: Component,
	inst: ^Instance,
	stack: []i64,
	depth: int,
) -> (
	^Box,
	Root_Size,
) {
	root, size := expander_frame(e, c.doc, inst.state, with_stack(stack, c.file), depth + 1)
	root = apply_props(root, inst.props, signature_of(c.doc))

	if len(inst.css) > 0 {
		changes := make(map[string]Change)
		changes[root.id] = Change {
			css = inst.css,
		}
		root = apply_changes(root, changes)
	}

	return root, size
}

// expander_instance is an instance's component in its state, with its props and slot
// content, placed where the instance is, which passes down in_. host are the settings of the
// frame the instance is in, which reach its slot content.
//
// Layers keep their inherited text styles resolved, so each part is moved from what it was
// resolved against to where it is drawn, as CSS inheritance would: the component, written as a
// frame of its own, to the instance's place; slot content, written in the host, to its slot box.
expander_instance :: proc(
	e: ^Expander,
	inst: ^Instance,
	in_: Inherited,
	stack: []i64,
	depth: int,
	host: map[string]Change,
) -> ^Box {
	in_stack := false
	for f in stack do if f == inst.component do in_stack = true

	c, ok := lookup(e.lib, inst.component)
	switch {
	case !ok:
		return placeholder(inst, "missing component")
	case depth >= MAX_INSTANCE_DEPTH:
		return placeholder(inst, "nested too deep")
	case in_stack:
		return placeholder(inst, "places itself")
	case e.nodes > MAX_EXPANDED_NODES:
		return placeholder(inst, "too many layers")
	}

	root, size := expander_component(e, c, inst, stack, depth)
	propagate_text({root}, root_inherited(), in_)
	slots := slot_boxes(root)
	prefix_ids(root, inst.id)

	for child in inst.children {
		holder, is_box := child.(^Box)
		if !is_box do continue

		name := holder.slot.? or_else ""
		target, found := slots[name]
		if contains(name, "/") do target, found = nested_slot(root, inst.id, name)
		if !found || len(holder.children) == 0 do continue

		content := new(Box)
		content.children = holder.children
		written := inherited_with(in_, holder.text_style)
		instances_in(e, content, written, stack, depth, host)

		if at, has := inherited_at(root, target, in_).?; has do propagate_text(content.children[:], written, at)
		target.children = content.children
	}

	place(root, inst)
	if !inst.sized_w {
		if v, has := size.w.?; has {
			root.w = v
		} else if c.doc.hug_w {
			root.w = SIZE_HUG
		}
	}

	if !inst.sized_h {
		if v, has := size.h.?; has {
			root.h = v
		} else if c.doc.hug_h {
			root.h = SIZE_HUG
		}
	}

	return root
}

// nested_slot finds the slot box of an instance nested in an expanded component, by the slot's
// name with the nested instance's id path (41-2/footer): a box of that instance's own layers.
nested_slot :: proc(root: ^Box, instance_id, name: string) -> (^Box, bool) {
	i := strings.last_index(name, "/")
	prefix, slot := concat(derived_id(instance_id, name[:i]), "/"), name[i + 1:]

	for v in all_nodes(root) {
		box, ok := v.node.(^Box)
		if !ok do continue

		own, under := cut_prefix(box.id, prefix)
		if under && !contains(own, "/") {
			if s, has := box.slot.?; has && s == slot do return box, true
		}
	}

	return nil, false
}

// inherited_at is what the children of target, a box in root's tree, inherit when root's parent
// passes down in_.
inherited_at :: proc(root, target: ^Box, in_: Inherited) -> Maybe(Inherited) {
	rec :: proc(b, target: ^Box, in_: Inherited, found: ^Maybe(Inherited)) {
		in_ := inherited_with(in_, b.text_style)
		if b == target do found^ = in_

		for child in b.children {
			if box, ok := child.(^Box); ok && found^ == nil do rec(box, target, in_, found)
		}
	}

	found: Maybe(Inherited)
	rec(root, target, in_, &found)

	return found
}

// place puts an expanded component's root where its instance is.
place :: proc(root: ^Box, inst: ^Instance) {
	b := &root.base
	b.id, b.name, b.prop, b.hidden = inst.id, inst.name, inst.prop, inst.hidden
	b.absolute, b.x, b.y, b.right, b.bottom = inst.absolute, inst.x, inst.y, inst.right, inst.bottom
	b.min_w, b.max_w, b.min_h, b.max_h = inst.min_w, inst.max_w, inst.min_h, inst.max_h
	b.align_self = inst.align_self
	b.margin, b.z = inst.margin, inst.z
	// A component's root is a frame root, a stacking context, also where it is placed.
	b.isolate = b.isolate || under_content(root)
	b.grid_column, b.grid_row, b.justify_self = inst.grid_column, inst.grid_row, inst.justify_self

	if len(inst.transforms) > 0 do b.transforms, b.origin = inst.transforms, inst.origin
	if inst.to != "" do b.to = inst.to
	if inst.opacity != nil do b.opacity = inst.opacity
	if inst.sized_w do b.w = inst.w
	if inst.sized_h do b.h = inst.h
}

// placeholder draws an instance that can't be expanded.
placeholder :: proc(inst: ^Instance, reason: string) -> ^Box {
	box := new(Box)
	box.base = inst.base

	box.fill = Solid {
		color = Color{254, 242, 242, 255},
	}
	box.stroke = Stroke {
		color = Color{239, 68, 68, 255},
		width = Sides{1, 1, 1, 1},
	}

	box.layout, box.align, box.justify, box.padding = .Column, .Center, .Center, Sides{8, 12, 8, 12}
	box.name = concat(inst.name, " (", reason, ")")
	if !inst.sized_w do box.w = fixed(160)
	if !inst.sized_h do box.h = fixed(40)

	typo := DEFAULT_TYPOGRAPHY
	typo.font_size, typo.color = 12, Color{185, 28, 28, 255}
	t := new(Text)
	t.id, t.name, t.w, t.h = concat(inst.id, "/missing"), reason, SIZE_HUG, SIZE_HUG
	t.typography = typo
	t.text = concat(inst.name, ": ", reason)

	box.children = make([dynamic]Node)
	append(&box.children, t)

	return box
}

// apply_props sets an instance's values on its component's own layers: those without a derived
// id. Whether a prop is a text comes from the signature: a nested instance marked with
// data-prop has expanded into a box by now, which may look like a text.
apply_props :: proc(root: ^Box, props: map[string]string, sig: Signature) -> ^Box {
	if len(props) == 0 do return root

	for v in all_nodes(root) {
		n := v.node
		b := base_of(n)
		value, ok := props[b.prop]
		if b.prop == "" || !ok || contains(b.id, "/") do continue

		param, _ := sig_param(sig, b.prop)

		if text, is_text := text_of_layer(n); is_text && param.type != PARAM_BOOLEAN {
			derived := has_derived_name(text)
			text.text, text.spans = value, nil

			// A text hidden by default is optional: setting it shows it.
			b.hidden = false
			if derived do text.name = text_name(text.text)

			continue
		}

		b.hidden = value == "false"
	}

	return root
}

// apply_changes applies a state's changes to a tree, in tree order. Changes to layers that are
// gone are skipped.
apply_changes :: proc(root: ^Box, changes: map[string]Change) -> ^Box {
	if len(changes) == 0 do return root

	move_children(root, changes)

	doc := Document {
		root    = root,
		next_id = 1 << 30,
	}

	order: [dynamic]string

	for v in all_nodes(root) {
		id := base_of(v.node).id
		if id in changes do append(&order, id)
	}

	for id in order {
		change := changes[id]
		if hidden, ok := change.hidden.?; ok {
			if found, has := index_tree(&doc).nodes[id]; has do base_of(found.node).hidden = hidden
		}

		if t, ok := change.text.?; ok {
			if next, _, err := set_text(doc, id, t, false); err == "" do doc = next
		}

		if found, has := index_tree(&doc).nodes[id]; has do set_content(found.node, change)

		if len(change.css) > 0 {
			styles := make(Styles)
			for prop, value in change.css do styles[prop] = value
			if next, _, err := update_styles(doc, {id}, styles, false); err == "" do doc = next
		}
	}

	return doc.root
}

// set_content gives an svg or an image what a change draws in it instead.
set_content :: proc(n: Node, change: Change) {
	if svg, ok := n.(^SVG); ok {
		if markup, has := change.markup.?; has do svg.markup = resize_svg(markup, svg.w.px, svg.h.px)
	}

	if img, ok := n.(^Image); ok {
		if src, has := change.src.?; has do img.src = src
	}
}

// slot_boxes are a component's own slot boxes by name.
slot_boxes :: proc(root: ^Box) -> map[string]^Box {
	slots := make(map[string]^Box)

	for v in all_nodes(root) {
		box, ok := v.node.(^Box)
		if !ok || contains(box.id, "/") do continue
		if name, has := box.slot.?; has && name not_in slots do slots[name] = box
	}

	return slots
}

prefix_ids :: proc(root: ^Box, instance_id: string) {
	for v in all_nodes(root) {
		b := base_of(v.node)
		b.id = derived_id(instance_id, b.id)
	}

	root.id = instance_id
}

drop_hidden :: proc(n: Node) {
	box, ok := n.(^Box)
	if !ok do return

	kept := make([dynamic]Node, 0, len(box.children))
	for child in box.children do if !base_of(child).hidden do append(&kept, child)
	box.children = kept
	for child in box.children do drop_hidden(child)
}

state_named :: proc(doc: Document, name: string) -> (State, bool) {
	if name == "" do return {}, false
	for s in doc.states do if s.name == name do return s, true
	return {}, false
}

tree_instance :: proc(t: ^Tree, id: string) -> (^Instance, ^Located, string) {
	found, err := tree_find(t, id)
	if err != "" do return nil, nil, err
	inst, ok := found.node.(^Instance)
	if !ok do return nil, nil, errf("%s: %s is a %s", ERR_NOT_INSTANCE, id, type_of(found.node))
	return inst, found, ""
}

// instance_of finds an instance of a frame's own layers.
instance_of :: proc(doc: Document, id: string) -> (^Instance, bool) {
	doc := doc
	inst, _, err := tree_instance(index_tree(&doc), id)
	return inst, err == ""
}

// merge_change adds a change to an earlier one: a shorthand replaces the longhands set before.
merge_change :: proc(old, add: Change) -> Change {
	old := old
	if add.text != nil do old.text = add.text
	if add.markup != nil do old.markup = add.markup
	if add.src != nil do old.src = add.src
	if add.hidden != nil do old.hidden = add.hidden

	if picks, ok := add.state.?; ok {
		before := old.state.? or_else ""
		old.state = merge_picks(before, picks)
	}

	if add.children != nil do old.children = clone_array(add.children)

	if len(add.props) > 0 {
		props := make(map[string]string)
		for k, v in old.props do props[k] = v
		for k, v in add.props do props[k] = v
		old.props = props
	}

	if len(add.css) > 0 {
		css := make(map[string]string)
		for k, v in old.css do css[k] = v

		for prop, value in add.css {
			prop := normalize_prop(prop)
			for longhand in removed_by(prop) do if longhand != prop do delete_key(&css, longhand)
			css[prop] = value
		}

		old.css = css
	}

	return old
}
