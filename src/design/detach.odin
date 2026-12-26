package design

import "core:fmt"
import "core:strings"

// Detaching an instance writes its component's layers into the host in its place, as it draws:
// props applied, slot content in its slots, the tag's style on the root. The component's own
// marks go, the instance's stay; nested instances stay instances. The root keeps the instance's
// id and the other layers get new ones, which ids maps from their expanded ids.

Detached :: struct {
	doc: Document,
	ids: map[string]string,
}

detach :: proc(host: Document, instance_id: string, lib: ^Library) -> (Detached, string) {
	instance, found := instance_of(host, instance_id)
	if !found || instance.at == {} {
		return {}, fmt.aprintf("%s: %s is not an instance of the frame", ERR_NOT_INSTANCE, instance_id)
	}

	component, ok := instance_component(lib, instance)
	if !ok || component.doc.source == "" {
		return {}, fmt.aprintf("%s: the component %s of %s is missing", ERR_UNKNOWN_COMPONENT, root_id(instance.component), instance_id)
	}

	host_el, host_err := element_at(host.source, instance.at.start, lib)
	if host_err != "" do return {}, host_err

	component_nodes, parse_err := parse_source(component.doc.source, lib)
	if parse_err != "" do return {}, parse_err

	root_el: ^Html_Node
	for html_node in component_nodes {
		if html_node.type == .Element do root_el = html_node
	}
	if root_el == nil {
		return {}, fmt.aprintf("%s: %s has no root", ERR_INVALID, root_id(component.file))
	}

	detacher := Detacher {
		src         = component.doc.source,
		host_src    = host.source,
		file        = doc_file_id(host),
		next_id     = host.next_id,
		instance_id = instance_id,
		props       = instance.props,
		signature   = signature_of(component.doc),
	}
	for visited in all_nodes(component.doc.root) {
		detacher.nodes[base_of(visited.node).id] = visited.node
	}
	expander := Expander {
		lib = lib,
	}
	// Expanding changes the instance's own slot content.
	copied := clone_node(instance).(^Instance)
	detacher.drawn, _, _ = expander_instance(&expander, copied, {}, {detacher.file}, 0)
	group_content(&detacher, host_el)
	find_slot_targets(&detacher, root_el)

	builder := strings.builder_make()
	strings.write_string(
		&builder,
		detached_root_tag(&detacher, component, instance, host_el, root_el),
	)
	write_children(
		&detacher,
		&builder,
		root_el,
		nil,
		root_breaks_show(component, instance, root_el),
	)
	children_end := strings.builder_len(builder)
	strings.write_string(&builder, detacher.src[root_el.at.close_start:root_el.at.end])

	source := splice(host.source, instance.at.start, instance.at.end, strings.to_string(builder))
	doc, _, err := reload(host, source, detacher.next_id)
	if err != "" do return {}, err

	// A prop on an instance shows or hides it, but on a layer holding just a text it sets the
	// text: an empty hidden layer keeps it a switch, and takes no room.
	prop := base_of(instance).prop
	if _, holds_text := text_of_layer(find_node(doc.root, instance_id)); prop != "" && holds_text {
		detached := strings.to_string(builder)
		switch_id := node_id(detacher.file, detacher.next_id)
		detacher.next_id += 1
		kept := fmt.aprintf(
			`%s<div id="%s" data-name="Keeps %s a switch" hidden></div>%s`,
			detached[:children_end],
			switch_id,
			prop,
			detached[children_end:],
		)
		source = splice(host.source, instance.at.start, instance.at.end, kept)
		doc, _, err = reload(host, source, detacher.next_id)
		if err != "" do return {}, err
	}

	ids := make(map[string]string)
	for old, new_id in detacher.ids {
		ids[derived_id(instance_id, old)] = new_id
	}

	return Detached{doc = doc, ids = ids}, ""
}

// detached_id is where a layer id of a frame points after detach moved it: ids are the ones
// detach gave, by expanded id. Layers inside a nested instance follow that instance.
detached_id :: proc(ids: map[string]string, id: string) -> (string, bool) {
	if new_id, ok := ids[id]; ok do return new_id, true

	for cut := len(id) - 1; cut > 0; cut -= 1 {
		if id[cut] != '/' && id[cut] != '.' do continue

		if new_id, ok := ids[id[:cut]]; ok {
			return strings.concatenate({new_id, id[cut:]}), true
		}
	}

	return id, false
}

@(private = "file")
Detacher :: struct {
	src, host_src: string,
	file:          i64,
	next_id:       int,
	instance_id:   string,
	// drawn is the instance expanded, its own layers included.
	drawn:         ^Box,
	props:         map[string]string,
	signature:     Signature,
	nodes:         map[string]Node,
	// groups are the instance's children by the slot they fill, as written in the host.
	groups:        map[string][dynamic]Piece,
	// slot_targets are the slot boxes content goes in, by slot name.
	slot_targets:  map[string]string,
	// texts are the text props' values by the element they set.
	texts:         map[string]string,
	ids:           map[string]string,
}

// Piece is an instance child: an element, or text written straight in the instance.
@(private = "file")
Piece :: struct {
	html:    string,
	element: bool,
}

element_at :: proc(source: string, start: int, lib: ^Library) -> (^Html_Node, string) {
	find :: proc(html_node: ^Html_Node, start: int) -> ^Html_Node {
		if html_node.type != .Element do return nil
		if html_node.at.start == start do return html_node

		for child := html_node.first_child; child != nil; child = child.next_sibling {
			if found := find(child, start); found != nil do return found
		}

		return nil
	}

	nodes, err := parse_source(source, lib)
	if err != "" do return nil, err

	for html_node in nodes {
		if found := find(html_node, start); found != nil do return found, ""
	}

	return nil, fmt.aprintf("%s: no element at %d", ERR_INVALID, start)
}

@(private = "file")
group_content :: proc(detacher: ^Detacher, el: ^Html_Node) {
	add :: proc(detacher: ^Detacher, name: string, piece: Piece) {
		group := detacher.groups[name]
		append(&group, piece)
		detacher.groups[name] = group
	}

	src := detacher.host_src
	if el.at.open_end == el.at.end do return

	cursor := el.at.open_end
	for child := el.first_child; child != nil; child = child.next_sibling {
		if child.type != .Element || child.at == {} do continue

		if text := src[cursor:child.at.start]; strings.trim_space(text) != "" {
			add(detacher, "", Piece{html = text})
		}

		slot, _ := html_attr(child, "slot")
		add(
			detacher,
			strings.trim_space(slot),
			Piece{html = src[child.at.start:child.at.end], element = true},
		)
		cursor = child.at.end
	}

	if text := src[cursor:el.at.close_start]; strings.trim_space(text) != "" {
		add(detacher, "", Piece{html = text})
	}
}

// find_slot_targets picks the box each slot's content goes in: the first marked with it.
@(private = "file")
find_slot_targets :: proc(detacher: ^Detacher, el: ^Html_Node) {
	for child := el.first_child; child != nil; child = child.next_sibling {
		if child.type != .Element do continue

		id, _ := html_attr(child, "id")
		if box, is_box := detacher.nodes[id].(^Box); is_box && id != "" {
			if slot, has_slot := box.slot.?; has_slot && slot not_in detacher.slot_targets {
				detacher.slot_targets[slot] = id
			}
		}

		find_slot_targets(detacher, child)
	}
}

// shown is whether a component layer draws once the instance's props are set.
@(private = "file")
shown :: proc(detacher: ^Detacher, node: Node) -> bool {
	base := base_of(node)
	value, set := detacher.props[base.prop]
	if base.prop == "" || !set {
		// The elements it is written in have been written, so only its own switch counts.
		if len(base.switches) > 0 do return !base.switches[0].hidden
		return !base.hidden
	}

	param, _ := signature_param(detacher.signature, base.prop)
	text, is_text := text_of_layer(node)
	if is_text && param.type != PARAM_BOOLEAN {
		target := base.id
		if text.at != {} do target = text.id
		detacher.texts[target] = value
		return true
	}

	return value != "false"
}

// written_children are the elements in el as its source has them: those in one the parser added,
// such as a table's tbody, are el's own there.
@(private = "file")
written_children :: proc(el: ^Html_Node) -> [dynamic]^Html_Node {
	found: [dynamic]^Html_Node
	for child := el.first_child; child != nil; child = child.next_sibling {
		if child.type != .Element || child.at == {} do continue

		if child.at.open_end == child.at.start {
			append(&found, ..written_children(child)[:])
			continue
		}
		append(&found, child)
	}

	return found
}

// write_children writes el's content; nested are the slots of a nested instance el that the
// instance fills, which replace what the component put in them. drops_breaks leaves out the line
// breaks between its children, as drop_layout_space does.
@(private = "file")
write_children :: proc(
	detacher: ^Detacher,
	builder: ^strings.Builder,
	el: ^Html_Node,
	nested: map[string][dynamic]Piece = nil,
	drops_breaks := false,
) {
	is_break :: proc(gap: string) -> bool {
		return strings.contains(gap, "\n") && strings.trim_space(gap) == ""
	}

	src := detacher.src
	replaced_default := "" in nested
	cursor := el.at.open_end
	for child in written_children(el) {
		gap := src[cursor:child.at.start]
		if drops_breaks && is_break(gap) do gap = ""
		if !replaced_default || strings.trim_space(gap) == "" {
			strings.write_string(builder, gap)
		}
		cursor = child.at.end

		slot, _ := html_attr(child, "slot")
		if strings.trim_space(slot) in nested do continue

		write_element(detacher, builder, child)
	}

	tail := src[cursor:el.at.close_start]
	if drops_breaks && is_break(tail) do tail = ""
	if !replaced_default || strings.trim_space(tail) == "" {
		strings.write_string(builder, tail)
	}

	for name in sorted_keys(nested) {
		for piece in nested[name] {
			strings.write_string(builder, slotted(piece, name))
		}
	}
}

// root_breaks_show is whether the line breaks in a component's root would show where it is placed.
@(private = "file")
root_breaks_show :: proc(component: Component, instance: ^Instance, root_el: ^Html_Node) -> bool {
	decls := component_decls(component.doc, root_el, instance.placed.decls)
	style := compute_style("div", decls, instance.placed.parent, discard_scope())
	return breaks_show(style.inherit.white_space)
}

// nested_groups are the slots of nested instance el that the instance fills, by slot name.
@(private = "file")
nested_groups :: proc(detacher: ^Detacher, el: ^Html_Node) -> map[string][dynamic]Piece {
	found := make(map[string][dynamic]Piece)
	if _, is_instance := html_attr(el, INSTANCE_TAG_ATTR); !is_instance do return found

	id, _ := html_attr(el, "id")
	prefix := strings.concatenate({id, "/"})
	for name, group in detacher.groups {
		if rest, under := cut_prefix(name, prefix); under && len(group) > 0 {
			found[rest] = group
		}
	}

	return found
}

@(private = "file")
write_element :: proc(detacher: ^Detacher, builder: ^strings.Builder, el: ^Html_Node) {
	src := detacher.src
	tag := src[el.at.start:el.at.open_end]

	id, has_id := html_attr(el, "id")
	node, is_layer := detacher.nodes[id]
	is_layer = is_layer && has_id
	if is_layer {
		if !shown(detacher, node) do return

		new_id := node_id(detacher.file, detacher.next_id)
		detacher.next_id += 1
		detacher.ids[id] = new_id

		tag = tag_set(tag, "id", new_id)
		tag = tag_remove(tag, "data-prop")
		tag = tag_remove(tag, "data-slot")
		tag = tag_remove(tag, "hidden")
	}

	slot: Maybe(string)
	if box, is_box := node.(^Box); is_box && is_layer {
		slot = box.slot
	}
	slot_name, has_slot := slot.?
	filled := has_slot && detacher.slot_targets[slot_name] == id
	filled = filled && len(detacher.groups[slot_name]) > 0
	if filled do tag = laid_out_as_slot(tag, el, holds_absolute_layers(detacher, id))

	content := strings.builder_make()
	text, sets_text := detacher.texts[id]
	if is_layer && sets_text && needs_pre_wrap(text) do tag = keeping_spaces(tag, el)
	switch {
	case is_layer && sets_text:
		strings.write_string(&content, escape_text(text))
	case filled:
		for piece in detacher.groups[slot_name] {
			strings.write_string(&content, slotted(piece, ""))
		}
	case:
		write_children(detacher, &content, el, nested_groups(detacher, el))
	}

	written := strings.to_string(content)
	self_closing := el.at.open_end == el.at.end
	switch {
	case !self_closing:
		strings.write_string(builder, tag)
		strings.write_string(builder, written)
		strings.write_string(builder, src[el.at.close_start:el.at.end])
	case written == "":
		strings.write_string(builder, tag)
	case:
		open := strings.trim_right_space(strings.trim_suffix(strings.trim_suffix(tag, ">"), "/"))
		name := tag[1:tag_name_end(tag)]
		strings.write_string(builder, strings.concatenate({open, ">", written, "</", name, ">"}))
	}
}

// holds_absolute_layers is whether the component's layer id is drawn with absolute layers in it,
// those that instances in its content leave outside them included.
@(private = "file")
holds_absolute_layers :: proc(detacher: ^Detacher, id: string) -> bool {
	drawn := find_node(detacher.drawn, derived_id(detacher.instance_id, id))
	for child in children_of(drawn) {
		if base_of(child).positioning == .Absolute do return true
	}

	return false
}

// laid_out_as_slot lays a filled slot box out as instances fill it: what goes in a slot is
// laid out as in a flex column, never as the box's own text, and is placed against the box.
@(private = "file")
laid_out_as_slot :: proc(tag: string, el: ^Html_Node, holds_absolute: bool) -> string {
	style, _ := html_attr(el, "style")
	decls := parse_style_attr(style)
	flexes := false
	for decl in decls {
		if decl.prop != "display" do continue

		display := trim_lower(decl.value)
		flexes ||= strings.contains(display, "flex") || strings.contains(display, "grid")
	}

	positions := holds_absolute && !has_decl(decls[:], "position")
	if flexes && !positions do return tag

	if !flexes {
		set_decl(&decls, Decl{"display", "flex"})
		if !has_decl(decls[:], "flex-direction") {
			append(&decls, Decl{"flex-direction", "column"})
		}
	}
	if positions do append(&decls, Decl{"position", "relative"})

	return tag_set(tag, "style", escape_attr(style_attr(decls[:])))
}

// keeping_spaces keeps the spaces of a text an instance set, which it draws as given.
@(private = "file")
keeping_spaces :: proc(tag: string, el: ^Html_Node) -> string {
	style, _ := html_attr(el, "style")
	decls := parse_style_attr(style)
	white_space := "pre-wrap"
	for decl in decls {
		if decl.prop == "white-space" && trim_lower(decl.value) == "nowrap" do white_space = "pre"
	}

	set_decl(&decls, Decl{"white-space", white_space})
	return tag_set(tag, "style", escape_attr(style_attr(decls[:])))
}

// slotted is piece filling slot of what it goes in: "" for a box's own content.
@(private = "file")
slotted :: proc(piece: Piece, slot: string) -> string {
	if !piece.element do return piece.html

	open_end := tag_close(piece.html, 1)
	if open_end < 0 do return piece.html

	tag := piece.html[:open_end + 1]
	if slot == "" {
		tag = tag_remove(tag, "slot")
	} else {
		tag = tag_set(tag, "slot", escape_attr(slot))
	}

	return strings.concatenate({tag, piece.html[open_end + 1:]})
}

// detached_root_tag is the component root's start tag as placed where the instance is.
@(private = "file")
detached_root_tag :: proc(
	detacher: ^Detacher,
	component: Component,
	instance: ^Instance,
	host_el, root_el: ^Html_Node,
) -> string {
	root_tag := detacher.src[root_el.at.start:root_el.at.open_end]
	builder := strings.builder_make()
	strings.write_string(&builder, root_tag[:tag_name_end(root_tag)])
	strings.write_string(&builder, strings.concatenate({` id="`, escape_attr(instance.id), `"`}))
	strings.write_string(
		&builder,
		strings.concatenate({` data-name="`, escape_attr(instance.name), `"`}),
	)

	for attr in ([?]string{"data-prop", "slot"}) {
		if value, ok := html_attr(host_el, attr); ok {
			strings.write_string(
				&builder,
				strings.concatenate({" ", attr, `="`, escape_attr(value), `"`}),
			)
		}
	}
	if instance.hidden do strings.write_string(&builder, " hidden")

	to := instance.to
	if to == "" do to = component.doc.root.to
	if to != "" {
		strings.write_string(&builder, strings.concatenate({` data-to="`, escape_attr(to), `"`}))
	}

	decls: [dynamic]Decl
	component_style, _ := html_attr(root_el, "style")
	own_decls := parse_style_attr(component_style)
	// A frame without a display is a flex column.
	if !has_decl(own_decls[:], "display") {
		append(&decls, Decl{"display", "flex"}, Decl{"flex-direction", "column"})
	}
	for decl in own_decls {
		// Its size as a frame is written below.
		if decl.prop == "width" || decl.prop == "height" do continue

		append(&decls, decl)
	}

	instance_style, _ := html_attr(host_el, "style")
	instance_decls := parse_style_attr(instance_style)
	sets_width, sets_height := false, false
	for decl in instance_decls {
		sets_width ||= decl.prop == "width"
		sets_height ||= decl.prop == "height"
		set_decl(&decls, decl)
	}

	// An axis the component hugs on is left to its content, as the instance draws it: a parent
	// that stretches still stretches it, where fit-content would not.
	root := component.doc.root
	if !sets_width && !component.doc.hug_w {
		set_decl(&decls, Decl{"width", css_px(root.w.px)})
	}
	if !sets_height && !component.doc.hug_h {
		set_decl(&decls, Decl{"height", css_px(root.h.px)})
	}

	holds := component_holds(decls[:], instance.placed.part)
	if holds && !has_decl(decls[:], "position") && detacher.drawn.positioning == .Relative {
		append(&decls, Decl{"position", "relative"})
	}

	if style := style_attr(decls[:]); style != "" {
		strings.write_string(&builder, strings.concatenate({` style="`, escape_attr(style), `"`}))
	}

	strings.write_string(&builder, ">")
	return strings.to_string(builder)
}

// set_decl adds decl after the ones it overrides: the same property and its longhands.
@(private = "file")
set_decl :: proc(decls: ^[dynamic]Decl, decl: Decl) {
	prop := normalize_prop(decl.prop)
	removed := removed_by(prop)

	kept := make([dynamic]Decl, 0, len(decls) + 1)
	outer: for old in decls {
		if old.prop == prop do continue
		for longhand in removed {
			if old.prop == longhand do continue outer
		}
		append(&kept, old)
	}
	append(&kept, Decl{prop, decl.value})

	decls^ = kept
}

@(private = "file")
has_decl :: proc(decls: []Decl, prop: string) -> bool {
	for decl in decls {
		if decl.prop == prop do return true
	}
	return false
}
