package design

import "core:fmt"
import "core:strings"

expand_frame :: proc(doc: Document, lib: ^Library) -> Document {
	if !needs_expansion(doc) do return doc

	e := Expander {
		lib = lib,
	}

	// A frame that fits its content keeps doing so, so the renderer lays it out instead of
	// drawing the stored size.
	root := expander_frame(&e, doc, {doc_file_id(doc)}, 0)
	if doc.hug_w do root.w = SIZE_HUG
	if doc.hug_h do root.h = SIZE_HUG

	drop_hidden(root)
	return Document{root = root, next_id = doc.next_id}
}

// needs_expansion reports a document that draws differently from how it is stored.
needs_expansion :: proc(doc: Document) -> bool {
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

// expander_frame is a frame's tree with its instances expanded. Ids are the frame's own,
// derived inside instances; hidden layers are still in it, so props can show them.
expander_frame :: proc(e: ^Expander, doc: Document, stack: []i64, depth: int) -> ^Box {
	root := clone_node(doc.root).(^Box)
	e.nodes += count_nodes(root)
	instances_in(e, root, inherited_with(root_inherited(), root.text_style), stack, depth)
	return root
}

// instances_in expands the instances in box, whose children inherit in.
instances_in :: proc(e: ^Expander, box: ^Box, in_: Inherited, stack: []i64, depth: int) {
	for child, i in box.children {
		#partial switch c in child {
		case ^Instance:
			box.children[i] = expander_instance(e, c, in_, stack, depth)
		case ^Box:
			instances_in(e, c, inherited_with(in_, c.text_style), stack, depth)
		}
	}
}

with_stack :: proc(stack: []i64, file: i64) -> []i64 {
	out := make([]i64, len(stack) + 1)
	copy(out, stack)
	out[len(stack)] = file
	return out
}

// expander_component is an instance's component tree with its props and the style its tag
// gives the root, its ids still the component's own.
expander_component :: proc(e: ^Expander, c: Component, inst: ^Instance, stack: []i64, depth: int) -> ^Box {
	doc := c.doc
	if len(inst.css) > 0 && doc.source != "" {
		if styled, _, err := update_styles(doc, {doc.root.id}, inst.css); err == "" do doc = styled
	}

	root := expander_frame(e, doc, with_stack(stack, c.file), depth + 1)
	return apply_props(root, inst.props, signature_of(c.doc))
}

// expander_instance is an instance's component with its props and slot content, placed where
// the instance is, which passes down in_.
//
// Layers keep their inherited text styles resolved, so each part is moved from what it was
// resolved against to where it is drawn, as CSS inheritance would: the component, written as a
// frame of its own, to the instance's place; slot content, written in the host, to its slot box.
expander_instance :: proc(e: ^Expander, inst: ^Instance, in_: Inherited, stack: []i64, depth: int) -> ^Box {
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

	root := expander_component(e, c, inst, stack, depth)
	propagate_text({root}, root_inherited(), in_)
	slots := slot_boxes(root)
	prefix_ids(root, inst.id)

	for child in inst.children {
		holder, is_box := child.(^Box)
		if !is_box do continue

		name := holder.slot.? or_else ""
		target, found := slots[name]
		if strings.contains(name, "/") do target, found = nested_slot(root, inst.id, name)
		if !found || len(holder.children) == 0 do continue

		content := new(Box)
		content.children = holder.children
		written := inherited_with(in_, holder.text_style)
		instances_in(e, content, written, stack, depth)

		if at, has := inherited_at(root, target, in_).?; has do propagate_text(content.children[:], written, at)
		target.children = content.children
	}

	place(root, inst)
	if !inst.sized_w && c.doc.hug_w do root.w = SIZE_HUG
	if !inst.sized_h && c.doc.hug_h do root.h = SIZE_HUG

	return root
}

// nested_slot finds the slot box of an instance nested in an expanded component, by the slot's
// name with the nested instance's id path (41-2/footer): a box of that instance's own layers.
nested_slot :: proc(root: ^Box, instance_id, name: string) -> (^Box, bool) {
	i := strings.last_index(name, "/")
	prefix, slot := strings.concatenate({derived_id(instance_id, name[:i]), "/"}), name[i + 1:]

	for v in all_nodes(root) {
		box, ok := v.node.(^Box)
		if !ok do continue

		own, under := cut_prefix(box.id, prefix)
		if under && !strings.contains(own, "/") {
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
	box.name = strings.concatenate({inst.name, " (", reason, ")"})
	if !inst.sized_w do box.w = fixed(160)
	if !inst.sized_h do box.h = fixed(40)

	typo := DEFAULT_TYPOGRAPHY
	typo.font_size, typo.color = 12, Color{185, 28, 28, 255}
	t := new(Text)
	t.id, t.name, t.w, t.h = strings.concatenate({inst.id, "/missing"}), reason, SIZE_HUG, SIZE_HUG
	t.typography = typo
	t.text = strings.concatenate({inst.name, ": ", reason})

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
		if b.prop == "" || !ok || strings.contains(b.id, "/") do continue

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

// slot_boxes are a component's own slot boxes by name.
slot_boxes :: proc(root: ^Box) -> map[string]^Box {
	slots := make(map[string]^Box)

	for v in all_nodes(root) {
		box, ok := v.node.(^Box)
		if !ok || strings.contains(box.id, "/") do continue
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

tree_instance :: proc(t: ^Tree, id: string) -> (^Instance, ^Located, string) {
	found, err := tree_find(t, id)
	if err != "" do return nil, nil, err
	inst, ok := found.node.(^Instance)
	if !ok do return nil, nil, fmt.aprintf("%s: %s is a %s", ERR_NOT_INSTANCE, id, type_of(found.node))
	return inst, found, ""
}

// instance_of finds an instance of a frame's own layers.
instance_of :: proc(doc: Document, id: string) -> (^Instance, bool) {
	doc := doc
	inst, _, err := tree_instance(index_tree(&doc), id)
	return inst, err == ""
}

merge_css :: proc(old, add: map[string]string) -> map[string]string {
	css := make(map[string]string)
	for k, v in old do css[k] = v

	for prop, value in add {
		prop := normalize_prop(prop)
		for longhand in removed_by(prop) do if longhand != prop do delete_key(&css, longhand)
		css[prop] = value
	}

	return css
}
