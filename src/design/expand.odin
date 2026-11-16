#+feature dynamic-literals
package design

import "core:fmt"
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

// expand_args is a frame as the canvas's controls set it: in the states picks name, one per
// axis, with props, as an instance of it shows them.
expand_args :: proc(doc: Document, picks: []string, props: map[string]string, lib: ^Library) -> (Document, string) {
	sig := signature_of(doc)
	state, err := choose_states(Component{file = doc_file_id(doc), doc = doc}, sig, "", picks)
	if err != "" do return {}, err
	checked_props := make(map[string]string)
	for key, value in props {
		param, ok := sig_param(sig, key)
		if !ok do return {}, concat(ERR_UNKNOWN_PROP, " ", quote(key))
		v, vok := param_value(param, value)
		if !vok do return {}, errf("%s: %s %s", ERR_UNKNOWN_PROP, param.name, param_expects(param))
		checked_props[param.name] = v
	}
	return expand_with(doc, state, checked_props, lib), ""
}

expand_with :: proc(doc: Document, state: string, props: map[string]string, lib: ^Library) -> Document {
	e := Expander {
		lib   = lib,
		theme = doc.theme,
	}
	// Each state is a card of its own, at the size the state gives the frame.
	root, size := expander_frame(&e, doc, state, {doc_file_id(doc)}, 0, nil)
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
	out := Document {
		root      = root,
		next_id   = doc.next_id,
		theme     = doc.theme,
		theme_key = doc.theme_key,
		root_text = doc.root_text,
	}
	// Components were resolved against their own frames' themes; they draw in this one's.
	if e.stale do out = retheme(out)
	return out
}

// expanded_json is an expanded document as the renderer reads it.
expanded_json :: proc(doc: Document) -> (string, string) {
	if doc.root == nil do return "", errf("%s: document has no root", ERR_INVALID)
	w := jw_make()
	extra := Root_Extra {
		next_id   = doc.next_id,
		root_text = doc.root_text,
	}
	write_node(&w, doc.root, true, &extra)
	return jw_string_of(&w), ""
}

// canvas_json is a stored frame as the canvas draws it, in a state or the default (""): the
// stored JSON itself when it draws as stored, else expanded. A state's ids end in @ and the
// state, as its card has them on the canvas. stored is what encode gave for doc, or "" to
// encode it here.
canvas_json :: proc(stored: string, doc: Document, state: string, lib: ^Library) -> (string, string) {
	if !needs_expansion(doc, state) {
		if stored != "" do return stored, ""
		return encode(doc)
	}
	encoded, err := expanded_json(in_state(expand_state(doc, state, lib), state))
	if err != "" do return "", fmt.aprintf("expand frame %d: %s", doc_file_id(doc), err)
	return encoded, ""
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
	theme: Theme,
	nodes: int,
	// stale is set by a component resolved against another theme than theme.
	stale: bool,
}

// Past this many expanded layers, further instances draw as placeholders.
MAX_EXPANDED_NODES :: 4 * MAX_NODES

// Root_Size is a size a state gives a component's root, on each axis it sets.
Root_Size :: struct {
	w, h: Maybe(Size),
}

// expander_frame is a frame's tree in a state, its instances expanded. Ids are the frame's own,
// derived inside instances; hidden layers are still in it, so states and overrides can show
// them. settings are what an instance of the frame sets on instances inside it, by their id in
// it. It also returns the size the state gives the root, for instances.
expander_frame :: proc(e: ^Expander, doc: Document, state: string, stack: []i64, depth: int, settings: map[string]Change) -> (^Box, Root_Size) {
	root := clone_node(doc.root).(^Box)
	e.nodes += count_nodes(root)
	picks := fields(state)
	picked: [dynamic]State
	for s in doc.states do if contains_string(picks[:], s.name) do append(&picked, s)

	// The states' settings on nested instances apply before those expand; an outer instance's win.
	merged := make(map[string]Change)
	for s in picked {
		for id, change in settings_of(s.changes) do merged[id] = merge_change(merged[id], change)
	}
	for id, change in settings do merged[id] = merge_change(merged[id], change)
	instances_in(e, root, inherited_with(root_inherited(doc.root_text), root.text_style), stack, depth, merged)

	size: Root_Size
	for s in picked {
		changes, sized := take_root_size(s.changes, doc.root.id)
		if w, ok := sized.w.?; ok do size.w = w
		if h, ok := sized.h.?; ok do size.h = h
		root = apply_changes(root, changes, e.theme, doc.root_text)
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

// settle gives a nested instance, a clone, the state and props an outer instance sets on it,
// and passes down what it sets deeper in.
settle :: proc(inst: ^Instance, settings: map[string]Change) {
	for key, change in settings {
		if key == inst.id {
			if picks, ok := change.state.?; ok do inst.state = apply_picks(inst.state, picks)
			if len(change.props) > 0 && inst.props == nil do inst.props = make(map[string]string)
			for k, v in change.props do inst.props[k] = v
			continue
		}
		inner, ok := cut_prefix(key, concat(inst.id, "/"))
		if !ok do continue
		if inst.overrides == nil do inst.overrides = make(map[string]Change)
		inst.overrides[inner] = merge_change(inst.overrides[inner], Change{state = change.state, props = change.props})
	}
}

// settings_of are the overrides that set nested instances' state or props.
settings_of :: proc(overrides: map[string]Change) -> map[string]Change {
	out: map[string]Change
	for id, change in overrides {
		if !change_sets_instance(change) do continue
		if out == nil do out = make(map[string]Change)
		out[id] = Change{state = change.state, props = change.props}
	}
	return out
}

with_stack :: proc(stack: []i64, file: i64) -> []i64 {
	out := make([]i64, len(stack) + 1)
	copy(out, stack)
	out[len(stack)] = file
	return out
}

// expander_component is an instance's component tree in its state, with its props and
// overrides, its ids still the component's own.
expander_component :: proc(e: ^Expander, c: Component, inst: ^Instance, stack: []i64, depth: int) -> (^Box, Root_Size) {
	e.stale = e.stale || c.doc.theme_key != e.theme.key
	root, size := expander_frame(e, c.doc, inst.state, with_stack(stack, c.file), depth + 1, settings_of(inst.overrides))
	root = apply_props(root, inst.props, signature_of(c.doc))
	return apply_changes(root, inst.overrides, e.theme, c.doc.root_text), size
}

// expander_instance is an instance's component in its state, with its props, overrides and slot
// content, placed where the instance is, which passes down in_. host are the settings of the
// frame the instance is in, which reach its slot content.
//
// Layers keep their inherited text styles resolved, so each part is moved from what it was
// resolved against to where it is drawn, as CSS inheritance would: the component, written as a
// frame of its own, to the instance's place; slot content, written in the host, to its slot box.
expander_instance :: proc(e: ^Expander, inst: ^Instance, in_: Inherited, stack: []i64, depth: int, host: map[string]Change) -> ^Box {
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
	propagate_text({root}, root_inherited(c.doc.root_text), in_)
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
	b.id, b.name, b.prop, b.control, b.hidden = inst.id, inst.name, inst.prop, inst.control, inst.hidden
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

// apply_changes applies a state's or an instance's changes to a tree, in tree order. Changes to
// layers that are gone are skipped: the component changed since.
apply_changes :: proc(root: ^Box, changes: map[string]Change, theme: Theme, text: Root_Text) -> ^Box {
	if len(changes) == 0 do return root
	changes := placed_roots(changes)
	move_children(root, changes)

	doc := Document {
		root      = root,
		next_id   = 1 << 30,
		theme     = theme,
		root_text = text,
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

// placed_roots keys a change to a placed instance's root, written by its derived id such as
// 12-7/40-0, by the instance's own id, which its expanded root takes.
placed_roots :: proc(changes: map[string]Change) -> map[string]Change {
	out: map[string]Change
	for id, change in changes {
		i := strings.last_index(id, "/")
		if i < 0 || !is_root_id(id[i + 1:]) do continue
		if out == nil do out = clone_map(changes)
		delete_key(&out, id)
		out[id[:i]] = merge_change(out[id[:i]], change)
	}
	if out == nil do return changes
	return out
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

// detach replaces an instance by its component's layers as plain nodes of the frame, nested
// instances included, as it looks now.
detach :: proc(doc: Document, instance_id: string, lib: ^Library) -> (Document, string) {
	out := clone_document(doc)
	if err := detach_in(&out, instance_id, lib); err != "" do return {}, err
	return checked(out)
}

// detach_component detaches every instance of component file in doc, and returns how many.
detach_component :: proc(doc: Document, file: i64, lib: ^Library) -> (Document, int, string) {
	ids := instances(doc, file)
	if len(ids) == 0 do return doc, 0, ""
	out := clone_document(doc)
	for id in ids {
		if err := detach_in(&out, id, lib); err != "" do return {}, 0, err
	}
	result, err := checked(out)
	return result, len(ids), err
}

detach_in :: proc(doc: ^Document, instance_id: string, lib: ^Library) -> string {
	t := index_tree(doc)
	inst, found, err := tree_instance(t, instance_id)
	if err != "" do return err
	if found.parent == nil do return errf("%s: %s has no parent box", ERR_INVALID_MOVE, instance_id)

	e := Expander {
		lib = lib,
	}
	expanded := expander_instance(&e, inst, tree_child_ctx(t, found.parent, t.nodes[found.parent.id]).inherit, {doc_file_id(doc^)}, 0, nil)
	drop_hidden(expanded)
	for v in all_nodes(expanded) {
		b := base_of(v.node)
		if contains(b.id, "/") {
			b.id = alloc_id(doc)
			b.prop, b.control = "", {}
			if box, ok := v.node.(^Box); ok do box.slot = nil
		}
	}
	found.parent.children[found.index] = expanded
	return ""
}

// slot_holder is the box of an instance that holds what it puts in a slot, added when missing.
// The slot may be a nested instance's, as sidebar/footer.
slot_holder :: proc(doc: Document, instance_id, slot: string, lib: ^Library) -> (Document, string, string) {
	out := clone_document(doc)
	t := index_tree(&out)
	inst, _, err := tree_instance(t, instance_id)
	if err != "" do return {}, "", err

	c, ok := lookup(lib, inst.component)
	if !ok do return {}, "", errf("%s: %s's component is gone", ERR_UNKNOWN_COMPONENT, instance_id)
	key, box, serr := slot_layer(c, slot, lib)
	if serr != "" do return {}, "", serr
	for child in inst.children {
		if holder, is_box := child.(^Box); is_box {
			if name := holder.slot.? or_else ""; name == key do return doc, holder.id, ""
		}
	}

	holder := new(Box)
	holder.id, holder.name, holder.w, holder.h, holder.slot = alloc_id(&out), slot_name(slot), SIZE_HUG, SIZE_HUG, key
	holder.layout, holder.align, holder.justify = box.layout, box.align, box.justify
	holder.wrap, holder.gap, holder.padding, holder.text_style = box.wrap, box.gap, box.padding, box.text_style
	holder.grid = box.grid
	append(&inst.children, holder)
	result, cerr := checked(out)
	return result, holder.id, cerr
}

// expanded_layer finds a layer of an instance's expanded component by its derived id, and the
// slot it is when it is a slot box of the component or of an instance nested in it.
expanded_layer :: proc(doc: Document, layer_id: string, lib: ^Library) -> (Node, Maybe(string), string) {
	doc := doc
	instance_id, inner, ok := split_derived_id(layer_id)
	if !ok do return nil, nil, errf("%s: %s is not a layer of an instance", ERR_UNKNOWN_NODE, layer_id)
	inst, _, err := tree_instance(index_tree(&doc), instance_id)
	if err != "" do return nil, nil, err
	node, cerr := component_layer(inst, inner, doc_file_id(doc), lib, doc.theme)
	if cerr != "" do return nil, nil, cerr
	slot: Maybe(string)
	if box, is_box := node.(^Box); is_box {
		slot = box.slot
		// A nested instance's slot box is named with that instance's id path.
		if name, is_slot := box.slot.?; is_slot && contains(inner, "/") {
			slot = concat(inner[:strings.last_index(inner, "/")], "/", name)
		}
	}
	return node, slot, ""
}

component_layer :: proc(inst: ^Instance, inner: string, host: i64, lib: ^Library, theme: Theme) -> (Node, string) {
	c, ok := lookup(lib, inst.component)
	if !ok do return nil, errf("%s: %s's component is gone", ERR_UNKNOWN_COMPONENT, inst.id)
	e := Expander {
		lib   = lib,
		theme = theme,
	}
	root, _ := expander_component(&e, c, inst, {host}, 0)
	d := Document {
		root = root,
	}
	found, has := index_tree(&d).nodes[inner]
	if !has {
		return nil, errf("%s: %s is not a layer of %s; get_tree on %s lists them", ERR_UNKNOWN_NODE, derived_id(inst.id, inner), component_tag(c.name), inst.id)
	}
	return found.node, ""
}

// override_layer changes one layer of an instance by its derived id, keeping the change when
// the component changes. New text for a text prop sets the prop instead.
override_layer :: proc(doc: Document, layer_id: string, change: Change, lib: ^Library) -> (Document, string) {
	change := change
	instance_id, inner, ok := split_derived_id(layer_id)
	if !ok do return {}, errf("%s: %s is not a layer of an instance", ERR_UNKNOWN_NODE, layer_id)
	out := clone_document(doc)
	inst, _, err := tree_instance(index_tree(&out), instance_id)
	if err != "" do return {}, err
	node, cerr := component_layer(inst, inner, doc_file_id(out), lib, out.theme)
	if cerr != "" do return {}, cerr

	if t, has := change.text.?; has {
		if _, is_text := text_of_layer(node); !is_text do return {}, errf("%s: %s is a %s", ERR_NOT_TEXT, layer_id, type_of(node))
		if prop := base_of(node).prop; prop != "" && !contains(inner, "/") {
			c, _ := lookup(lib, inst.component)
			param, _ := sig_param(signature_of(c.doc), prop)
			plain, plain_ok := plain_content(t)
			value, valid := param_value(param, plain)
			if plain_ok && valid && param.type != PARAM_BOOLEAN {
				if inst.props == nil do inst.props = make(map[string]string)
				inst.props[prop] = value
				change.text = nil
			}
		}
	}

	if !change_empty(change) {
		if inst.overrides == nil do inst.overrides = make(map[string]Change)
		inst.overrides[inner] = merge_change(inst.overrides[inner], change)
	}
	return checked(out)
}

// reset_overrides drops an instance's overrides, or only those of one layer.
reset_overrides :: proc(doc: Document, instance_id, inner: string) -> (Document, string) {
	out := clone_document(doc)
	inst, _, err := tree_instance(index_tree(&out), instance_id)
	if err != "" do return {}, err
	if inner == "" {
		inst.overrides = nil
	} else {
		delete_key(&inst.overrides, inner)
	}
	return checked(out)
}

// set_instance changes what an instance shows: its state and props. An empty value removes a
// prop, so the component's own shows.
set_instance :: proc(doc: Document, instance_id: string, state: Maybe(string), props: map[string]string, lib: ^Library) -> (Document, string) {
	out := clone_document(doc)
	inst, _, err := tree_instance(index_tree(&out), instance_id)
	if err != "" do return {}, err
	c, ok := lookup(lib, inst.component)
	if !ok do return {}, errf("%s: %s's component is gone", ERR_UNKNOWN_COMPONENT, instance_id)
	sig := signature_of(c.doc)

	if s, has := state.?; has {
		// One pick changes its axis; default alone clears every axis.
		current := inst.state
		s = trim_space(s)
		if s == "" || s == "default" do current, s = "", ""
		chosen, serr := choose_states(c, sig, current, fields(s)[:])
		if serr != "" do return {}, serr
		inst.state = chosen
	}
	for key, value in props {
		param, found := sig_param(sig, key)
		if !found do return {}, unknown_param(c.name, sig, key)
		if value == "" {
			delete_key(&inst.props, param.name)
			continue
		}
		v, vok := param_value(param, value)
		if !vok do return {}, errf("%s: %s %s", ERR_UNKNOWN_PROP, param.name, param_expects(param))
		if inst.props == nil do inst.props = make(map[string]string)
		inst.props[param.name] = v
	}
	if len(inst.props) == 0 do inst.props = nil
	return checked(out)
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

// style_change turns update_styles values into a change: its CSS, and display: none as hiding
// the layer (any other display shows it), as update_styles does.
style_change :: proc(styles: Styles) -> (Change, string) {
	change: Change
	css := make(map[string]string)
	for key, raw in styles {
		prop := normalize_prop(key)
		if prop == "" do return {}, "style names cannot be empty"
		value, err := style_value(prop, raw)
		if err != "" do return {}, err
		if prop == "display" && value != "" {
			hidden := equal_fold(trim_space(value), "none")
			change.hidden = hidden
			if hidden do continue
		}
		css[prop] = value
	}
	if len(css) > 0 do change.css = css
	return change, ""
}

// plain_content is set_text content without formatting, which a text prop can hold.
plain_content :: proc(src: string) -> (string, bool) {
	t := new(Text)
	t.typography = DEFAULT_TYPOGRAPHY
	if err := parse_rich_text(src, t, root_inherited({}), discard_scope()); err != "" do return "", false
	return t.text, len(t.spans) == 0
}
