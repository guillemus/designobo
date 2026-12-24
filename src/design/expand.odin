package design

import "core:fmt"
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
	lib:   ^Library,
	nodes: int,
}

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
	instances_in(expander, root.children[:], inherited, stack, depth)

	return root
}

// instances_in expands the instances among layers, which inherit in_.
instances_in :: proc(
	expander: ^Expander,
	layers: []Node,
	in_: Inherited,
	stack: []i64,
	depth: int,
) {
	for child, i in layers {
		#partial switch layer in child {
		case ^Instance:
			layers[i] = expander_instance(expander, layer, in_, stack, depth)
		case ^Box:
			box_inherited := inherited_with(in_, layer.text_style)
			instances_in(expander, layer.children[:], box_inherited, stack, depth)
		case ^Text:
			instances_in(expander, layer.children[:], text_inherited(in_, layer), stack, depth)
		}
	}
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

// expander_component is an instance's component tree with its props and the style its tag
// gives the root, its ids still the component's own.
expander_component :: proc(
	expander: ^Expander,
	component: Component,
	instance: ^Instance,
	stack: []i64,
	depth: int,
	dark: bool,
) -> ^Box {
	doc := component.doc
	if doc.dark != dark && doc.source != "" && strings.contains(doc.source, "var(") {
		moded, _, err := load_source(doc.source, doc.next_id, doc.lib, dark)
		if err == "" {
			moded.root.name = doc.root.name
			doc = moded
		}
	}
	if len(instance.css) > 0 && doc.source != "" {
		styled, _, err := update_styles(doc, {doc.root.id}, instance.css)
		if err == "" do doc = styled
	}

	component_stack := with_stack(stack, component.file)
	root := expander_frame(expander, doc, component_stack, depth + 1)

	return apply_props(root, instance.props, signature_of(component.doc))
}

// expander_instance is an instance's component with its props and slot content, placed where
// the instance is, which passes down in_.
//
// Layers keep their inherited text styles resolved, so each part is moved from what it was
// resolved against to where it is drawn, as CSS inheritance would: the component, written as a
// frame of its own, to the instance's place; slot content, written in the host, to its slot box.
expander_instance :: proc(
	expander: ^Expander,
	instance: ^Instance,
	in_: Inherited,
	stack: []i64,
	depth: int,
) -> ^Box {
	in_stack := false
	for file in stack {
		if file == instance.component do in_stack = true
	}

	component, ok := instance_component(expander.lib, instance)
	switch {
	case !ok:
		return placeholder(instance, "missing component")
	case depth >= MAX_INSTANCE_DEPTH:
		return placeholder(instance, "nested too deep")
	case in_stack:
		return placeholder(instance, "places itself")
	case expander.nodes > MAX_EXPANDED_NODES:
		return placeholder(instance, "too many layers")
	}

	root := expander_component(expander, component, instance, stack, depth, in_.dark)
	propagate_text({root}, root_inherited(expander_theme(expander), in_.dark), in_)
	slots := slot_boxes(root)
	prefix_ids(root, instance.id)
	slots_inherit := slots_inherited(root, in_)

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
		instances_in(expander, content.children[:], written, stack, depth)

		if slot_inherited, has := slots_inherit[target]; has {
			propagate_text(content.children[:], written, slot_inherited)
		}
		target.children = content.children
	}

	place(root, instance)
	if !instance.sized_w && component.doc.hug_w {
		root.w = SIZE_HUG
	}
	if !instance.sized_h && component.doc.hug_h {
		root.h = SIZE_HUG
	}

	return root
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

	for child in root.children {
		if base_of(child).positioning == .Absolute do return true
	}

	return false
}

// place puts an expanded component's root where its instance is.
place :: proc(root: ^Box, instance: ^Instance) {
	relative := placed_relative(root)
	base := &root.base
	base.id = instance.id
	base.name = instance.name
	base.prop = instance.prop
	base.hidden = instance.hidden

	base.positioning = instance.positioning
	if base.positioning == .Static && relative do base.positioning = .Relative
	base.x = instance.x
	base.y = instance.y
	base.right = instance.right
	base.bottom = instance.bottom

	base.min_w = instance.min_w
	base.max_w = instance.max_w
	base.min_h = instance.min_h
	base.max_h = instance.max_h

	base.align_self = instance.align_self
	base.margin = instance.margin
	base.z = instance.z
	// A component's root is a frame root, a stacking context, also where it is placed.
	base.isolate = base.isolate || under_content(root)

	base.grid_column = instance.grid_column
	base.grid_row = instance.grid_row
	base.justify_self = instance.justify_self

	if len(instance.transforms) > 0 {
		base.transforms = instance.transforms
		base.origin = instance.origin
	}
	if instance.backface_hidden do base.backface_hidden = true
	if instance.invisible {
		walk(root, nil, proc(node: Node, depth: int, data: rawptr) -> bool {
			base_of(node).invisible = true
			return true
		})
	}
	if instance.to != "" do base.to = instance.to
	if instance.opacity != nil do base.opacity = instance.opacity
	if instance.sized_w do base.w = instance.w
	if instance.sized_h do base.h = instance.h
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

	return box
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

		text, is_text := text_of_layer(node)
		if is_text && param.type != PARAM_BOOLEAN {
			derived := has_derived_name(text)
			text.text = value
			text.spans = nil
			text.children = nil

			// A text hidden by default is optional: setting it shows it.
			base.hidden = false
			if derived {
				text.name = text_name(text.text)
			}

			continue
		}

		base.hidden = value == "false"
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
