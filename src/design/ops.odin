#+feature dynamic-literals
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
new_document :: proc(file_id: i64, name: string, styles: Styles, lib: ^Library = nil) -> (Document, [dynamic]Warning, string) {
	if file_id <= 0 do return {}, nil, fmt.aprintf("%s: file id %d", ERR_INVALID_NODE_ID, file_id)

	name := clean_name(name)
	if name == "" do name = "Frame"

	doc, _, lerr := load_source(new_source(file_id, name), 1, nil, lib)
	if lerr != "" do return {}, nil, lerr
	if len(styles) == 0 do return doc, nil, ""

	updated, result, err := update_styles(doc, {doc.root.id}, styles, true)
	if err != "" do return {}, nil, err
	return updated, result.warnings, ""
}

// with_file_id moves a document to another frame file, as when the file is duplicated: every
// id keeps its number with the new file id. Instances of components moved too follow them.
with_file_id :: proc(doc: Document, file_id: i64, components: map[i64]i64 = nil) -> (Document, string) {
	if file_id <= 0 do return {}, fmt.aprintf("%s: file id %d", ERR_INVALID_NODE_ID, file_id)

	out := clone_document(doc)
	ids := make(map[string]string)

	for v in all_nodes(out.root) {
		b := base_of(v.node)
		if inst, ok := v.node.(^Instance); ok do inst.component = components[inst.component] or_else inst.component
		_, number, err := parse_node_id(b.id)
		if err != "" do return {}, err

		ids[b.id] = node_id(file_id, number)
		b.id = ids[b.id]
	}

	// States name the layers they change by id.
	for &st in out.states {
		changes := make(map[string]Change)

		for layer, c in st.changes {
			c := c
			for &child in c.children do child = ids[child] or_else child
			changes[ids[layer] or_else layer] = c
		}

		st.changes = changes
	}

	if doc.source != "" {
		moved := out
		moved.problems = nil
		next, _, err := reload(moved, map_id_attrs(doc.source, Id_Map{file = file_id, components = components}), doc.next_id)
		return next, err
	}
	return out, ""
}

frame_size :: proc(doc: Document) -> Dimensions {
	return Dimensions{doc.root.w.px, doc.root.h.px}
}

root_parent_ctx :: proc(doc: ^Document) -> Parent_Ctx {
	return Parent_Ctx{inherit = root_inherited(), layout = .None, viewport = frame_size(doc^)}
}

// tree_child_ctx is what the children of f, found at loc, resolve against.
tree_child_ctx :: proc(t: ^Tree, f: ^Box, loc: ^Located) -> Parent_Ctx {
	ctx := root_parent_ctx(t.doc)
	for ancestor in loc.path do ctx = box_ctx(ancestor, ctx)
	return box_ctx(f, ctx)
}

tree_parent_ctx :: proc(t: ^Tree, loc: ^Located) -> Parent_Ctx {
	if loc.parent == nil {
		ctx := root_parent_ctx(t.doc)
		for ancestor in loc.path do ctx = box_ctx(ancestor, ctx)
		return ctx
	}
	return tree_child_ctx(t, loc.parent, t.nodes[loc.parent.id])
}

// tree_resolve finds where a target points: the parent box and the index among its children.
tree_resolve :: proc(t: ^Tree, target: Target) -> (^Box, ^Located, int, string) {
	switch v in target {
	case Into:
		parent, loc, err := tree_box(t, v.parent_id)
		if err != "" do return nil, nil, 0, err

		index := len(parent.children)
		if i, ok := v.index.?; ok do index = min(max(i, 0), len(parent.children))
		return parent, loc, index, ""

	case Before_Node:
		return tree_besides(t, v.id, 0)

	case After_Node:
		return tree_besides(t, v.id, 1)
	}

	panic("design: unknown target")
}

// tree_besides points next to a sibling: offset 0 is before it, 1 after it.
tree_besides :: proc(t: ^Tree, id: string, offset: int) -> (^Box, ^Located, int, string) {
	sibling, err := tree_find(t, id)
	if err != "" do return nil, nil, 0, err

	if sibling.holder != nil {
		return nil, nil, 0, fmt.aprintf(
			"%s: %s holds what instance %s puts in a slot; write into it instead",
			ERR_INVALID_MOVE,
			id,
			sibling.holder.id,
		)
	}

	if sibling.parent == nil {
		return nil, nil, 0, fmt.aprintf(
			"%s: %s is the frame root, which has no siblings; target it as the parent",
			ERR_ROOT,
			id,
		)
	}

	return sibling.parent, t.nodes[sibling.parent.id], sibling.index + offset, ""
}

target_node_id :: proc(target: Target) -> string {
	switch v in target {
	case Into:
		return v.parent_id
	case Before_Node:
		return v.id
	case After_Node:
		return v.id
	}
	panic("design: unknown target")
}

// checked returns the document when it is within every limit.
checked :: proc(doc: Document) -> (Document, string) {
	if err := validate(doc); err != "" do return {}, err
	return doc, ""
}

// drop_src forgets where nodes are in the HTML they were parsed from, for a document without
// a source.
drop_src :: proc(n: Node) {
	for v in all_nodes(n) do base_of(v.node).at = {}
}

ids_of :: proc(nodes: []Node) -> []string {
	ids := make([]string, len(nodes))
	for n, i in nodes do ids[i] = base_of(n).id
	return ids
}

// insert_html parses HTML into new nodes placed at target, with components of lib written by tag.
insert_html :: proc(doc: Document, target: Target, src: string, lib: ^Library) -> (Document, Write_Result, string) {
	if doc.source != "" do return source_insert(doc, target, src, lib)
	out := clone_document(doc)
	t := index_tree(&out)
	parent, loc, index, err := tree_resolve(t, target)
	if err != "" do return {}, {}, err

	ws := new(Warnings)
	p := new_parser(&out, t, ws, 0, len(loc.path))
	defer parser_free(p)
	p.lib = lib
	nodes, perr := parse_html(p, src, tree_child_ctx(t, parent, loc))
	if perr != "" do return {}, Write_Result{warnings = warnings_result(ws)}, perr
	for n in nodes do drop_src(n)

	insert_at(&parent.children, index, ..nodes[:])
	result, cerr := checked(out)
	if cerr != "" do return {}, Write_Result{warnings = warnings_result(ws)}, cerr

	return result, Write_Result{ids = ids_of(nodes[:]), warnings = warnings_result(ws)}, ""
}

// replace_html puts the nodes parsed from HTML where node_id is. Elements whose id is in the
// replaced subtree keep it, and a single new root keeps the replaced node's id.
replace_html :: proc(doc: Document, node_id, src: string, lib: ^Library) -> (Document, Write_Result, string) {
	out := clone_document(doc)
	t := index_tree(&out)
	found, err := tree_find(t, node_id)
	if err != "" do return {}, {}, err

	if found.holder != nil {
		return {}, {}, fmt.aprintf("%s: %s holds what instance %s puts in a slot; replace its children, or the instance", ERR_INVALID_MOVE, node_id, found.holder.id)
	}

	if found.parent == nil {
		return {}, {}, strings.concatenate({ERR_ROOT, ": the frame root cannot be replaced; write its children with insert, or change it with update_styles"})
	}

	ws := new(Warnings)
	p := new_parser(&out, t, ws, count_nodes(found.node), len(found.path) - 1)
	defer parser_free(p)
	if lib != nil do out.lib = lib
	p.lib = lib if doc.source == "" else out.lib

	for v in all_nodes(found.node) {
		n := v.node
		b := base_of(n)

		if inst, ok := n.(^Instance); ok {
			p.old_instances[inst.id] = inst
			for h in inst.children do if box, is_box := h.(^Box); is_box do p.holders[holder_key(inst.id, box.slot.? or_else "")] = box.id
		}

		p.reusable[b.id] = true
		p.names[b.id] = b.name

		list := p.by_name[b.name]
		append(&list, n)
		p.by_name[b.name] = list

		if text, ok := n.(^Text); ok && has_derived_name(text) do p.derived[text.id] = true
		if box, ok := n.(^Box); ok && len(box.children) == 1 {
			if text, is_text := box.children[0].(^Text); is_text && has_derived_name(text) && box.name == text.name do p.derived[box.id] = true
		}
	}

	nodes, perr := parse_html(p, src, tree_parent_ctx(t, found))
	if perr != "" do return {}, Write_Result{warnings = warnings_result(ws)}, perr

	if len(nodes) == 1 && !p.used[node_id] {
		base_of(nodes[0]).id = node_id
	}
	if doc.source != "" do return source_replace(doc, found, t, &out, p, nodes, src)
	for n in nodes do drop_src(n)

	parent := found.parent
	ordered_remove(&parent.children, found.index)
	insert_at(&parent.children, found.index, ..nodes[:])

	result, cerr := checked(out)
	if cerr != "" do return {}, Write_Result{warnings = warnings_result(ws)}, cerr
	return result, Write_Result{ids = ids_of(nodes[:]), warnings = warnings_result(ws)}, ""
}

Style_Update :: struct {
	prop:  string,
	// value is empty to remove the property.
	value: string,
}

style_updates :: proc(styles: Styles) -> ([dynamic]Style_Update, string) {
	updates := make([dynamic]Style_Update, 0, len(styles))

	for key, raw in styles {
		prop := normalize_prop(key)
		if prop == "" do return nil, "style names cannot be empty"
		value := strings.trim_space(raw)
		append(&updates, Style_Update{prop, value})
	}

	// A map has no order, so what sets more goes first and narrower properties refine it, as an
	// agent means: border-color, then border-bottom, then border-bottom-color. Removals go first:
	// a state's diff from its default removes what another property in it sets anew, such as
	// border-color beside border.
	slice.sort_by(updates[:], proc(a, b: Style_Update) -> bool {
		is_shorthand :: proc(prop: string) -> bool {
			longhands := longhands_of(prop)
			return len(longhands) > 1 || longhands[0] != prop
		}

		if ra, rb := a.value == "", b.value == ""; ra != rb do return ra
		if na, nb := len(removed_by(a.prop)), len(removed_by(b.prop)); na != nb do return na > nb
		if sa, sb := is_shorthand(a.prop), is_shorthand(b.prop); sa != sb do return sa
		return a.prop < b.prop
	})

	return updates, ""
}

// removed_by lists the longhands a property sets, through nested shorthands.
removed_by :: proc(prop: string) -> [dynamic]string {
	out: [dynamic]string

	for longhand in longhands_of(prop) {
		if longhand == prop {
			append(&out, prop)
			continue
		}

		for l in removed_by(longhand) do append(&out, l)
	}

	return out
}

merge_decls :: proc(current: []Decl, updates: []Style_Update, hidden: bool, sc: Scope) -> [dynamic]Decl {
	// Every box's current CSS says display: flex, with flex-direction: column for a column.
	// Setting display starts the box over as CSS reads it: a flex row unless the update gives a
	// direction. On a hidden node display only shows it again, as it was.
	direction := hidden
	for u in updates do if u.prop == "flex-direction" || u.prop == "flex-flow" do direction = true

	merged := make([dynamic]Decl, len(current))
	copy(merged[:], current)

	for u in updates {
		removed := removed_by(u.prop)
		if u.prop == "display" && !direction do append(&removed, "flex-direction")

		kept := make([dynamic]Decl, 0, len(merged))
		for d in merged do if !slice.contains(removed[:], d.prop) do append(&kept, d)
		merged = kept

		if u.value != "" {
			for d in expand({Decl{u.prop, u.value}}, sc) do append(&merged, d)
		}
	}

	return merged
}

node_scope :: proc(ws: ^Warnings, n: Node) -> Scope {
	b := base_of(n)
	return Scope{ws = ws, element = fmt.aprintf("%s %s %q", type_of(n), b.id, b.name)}
}

// update_styles applies CSS properties to nodes with the same mapping as HTML writes. An empty
// value removes the property. On the frame root, width and height resize the frame. Unchecked,
// it also works on expanded trees, which are only drawn.
update_styles :: proc(
	doc: Document,
	node_ids: []string,
	styles: Styles,
	check: bool,
) -> (
	Document,
	Style_Result,
	string,
) {
	updates, err := style_updates(styles)
	if err != "" do return {}, {}, err
	if len(node_ids) == 0 do return {}, {}, strings.concatenate({ERR_UNKNOWN_NODE, ": no node ids given"})

	if doc.source != "" do return source_styles(doc, node_ids, updates[:])
	show: Maybe(bool)
	updates, show = display_updates(updates[:], check)
	out := clone_document(doc)
	ws := new(Warnings)
	result: Style_Result

	for id in node_ids {
		t := index_tree(&out)
		found, ferr := tree_find(t, id)
		if ferr != "" do return {}, {}, ferr

		if found.holder != nil {
			return {}, {}, fmt.aprintf("%s: %s holds what instance %s puts in a slot and takes no styles; style the component's slot", ERR_INVALID_MOVE, id, found.holder.id)
		}

		sc := node_scope(ws, found.node)
		ctx := tree_parent_ctx(t, found)

		merged := merge_decls(
			expand(css_of(found.node, ctx)[:], discard_scope())[:],
			updates[:],
			base_of(found.node).hidden,
			sc,
		)

		rebuilt := rebuild(found.node, merged[:], ctx, sc)
		if text, ok := found.node.(^Text); ok {
			style := compute_style("p", merged[:], ctx, discard_scope())
			if style_has_box(&style) do rebuilt = box_around_text(&out, text, merged[:], ctx, sc)
		}

		set: [dynamic]Decl
		for u in updates do if u.value != "" do append(&set, Decl{u.prop, u.value})
		warn_inert(rebuilt, set[:], sc, true)

		if v, ok := show.?; ok {
			if found.parent == nil {
				if !v do warn(sc, "display", "none", "the frame itself cannot be hidden", "")
			} else {
				base_of(rebuilt).hidden = !v
			}
		}

		if inst, ok := rebuilt.(^Instance); ok do override_root(inst, updates[:])

		if found.parent == nil {
			out.hug_w, out.hug_h = root_hug(updates[:], out.hug_w, out.hug_h)

			visible := compute_style("div", merged[:], ctx, discard_scope()).visible
			root, resized := rebuild_root(found.node.(^Box), rebuilt.(^Box), sc, out.hug_w, out.hug_h, visible)
			out.root = root
			if resized do result.resized = frame_size(out)
			rebuilt = root
		} else {
			found.parent.children[found.index] = rebuilt
		}

		#partial switch r in rebuilt {
		case ^Box:
			if old, ok := found.node.(^Box); ok {
				restyle_children(old, r, t, found, updates[:])
			} else if inner, is_text := r.children[0].(^Text); is_text {
				clear_span_format(inner, updates[:])
			}

		case ^Text:
			clear_span_format(r, updates[:])
		}
	}

	// Without updates this is resized itself.
	if check {
		cerr: string
		out, cerr = checked(out)
		if cerr != "" do return {}, {}, cerr
	}

	result.warnings = warnings_result(ws)
	return out, result, ""
}

// display_updates takes display: none out of updates as hiding the nodes, which keep their
// layout for when they show again. Explicit, any other display shows a hidden node, so a state
// can show a layer its default hides.
display_updates :: proc(updates: []Style_Update, explicit: bool) -> ([dynamic]Style_Update, Maybe(bool)) {
	show: Maybe(bool)
	out: [dynamic]Style_Update

	for u in updates {
		if u.prop == "display" {
			value := lower(strings.trim_space(u.value))
			switch {
			case value == "none":
				show = false
				continue
			case value != "" && explicit:
				show = true
			}
		}

		append(&out, u)
	}
	return out, show
}

// override_root keeps the updates to an instance beyond its place and size as overrides of its
// component's root, as its tag's style does; an empty value drops the override.
override_root :: proc(inst: ^Instance, updates: []Style_Update) {
	css := clone_map(inst.css)

	for u in updates {
		if group_of(u.prop, u.value) == .Base do continue

		if u.value == "" {
			for longhand in removed_by(u.prop) do delete_key(&css, longhand)
			delete_key(&css, u.prop)
			continue
		}

		add := make(map[string]string)
		add[u.prop] = u.value
		css = merge_change(Change{css = css}, Change{css = add}).css
	}

	inst.css = css if len(css) > 0 else nil
}

// box_around_text is what a text styled with a fill, border or padding becomes, as write_html
// makes of such an element: a box that keeps the text's id, name and placement, around the text
// with a new id. set_text on the box changes its text.
box_around_text :: proc(doc: ^Document, text: ^Text, decls: []Decl, ctx: Parent_Ctx, sc: Scope) -> ^Box {
	style := compute_style("p", decls, ctx, sc)
	st := &style
	f := new(Box)
	f.id, f.name, f.w, f.h, f.prop, f.hidden, f.to =
		text.id, text.name, SIZE_HUG, SIZE_HUG, text.prop, text.hidden, text.to
	apply_box(st, f, ctx, sc)

	// The box holds the text styles a box can, so later ones on the box reach its text as they
	// would on the element; the text keeps only its own, such as white-space.
	own: [dynamic]Decl
	for d in decls do if group_of(d.prop, d.value) == .Text && css_text_prop(d.prop) == {} do append(&own, d)

	child_ctx := box_ctx(f, ctx)
	child_ctx.inherit = st.inherit

	inner := new(Text)
	inner^ = text^
	inner.id, inner.prop, inner.hidden, inner.to = alloc_id(doc), "", false, ""
	f.children = make([dynamic]Node)
	append(&f.children, rebuild(inner, own[:], child_ctx, sc))

	return f
}

// rebuild makes a node of the same kind from CSS declarations, keeping its identity and content.
rebuild :: proc(n: Node, decls: []Decl, ctx: Parent_Ctx, sc: Scope) -> Node {
	style := compute_style(tag_of(n), decls, ctx, sc)
	st := &style

	if _, is_text := n.(^Text); st.ellipsis && !is_text do check_ellipsis(st, false, sc)

	b := base_of(n)
	base := Base {
		id     = b.id,
		name   = b.name,
		w      = SIZE_HUG,
		h      = SIZE_HUG,
		prop   = b.prop,
		hidden = b.hidden,
		to     = b.to,
	}

	switch v in n {
	case ^Box:
		f := new(Box)
		f.base, f.children, f.slot = base, v.children, v.slot
		apply_box(st, f, ctx, sc)
		return f

	case ^Rect:
		r := new(Rect)
		r.base = base
		apply_rect(st, r, ctx, sc, false)
		return r

	case ^Text:
		t := new(Text)
		t.base, t.text, t.spans = base, v.text, slice.clone_to_dynamic(v.spans[:])
		apply_text(st, t, ctx, sc)
		return t

	case ^Image:
		img := new(Image)
		img.base, img.src = base, v.src
		apply_image(st, img, ctx, size_of(v.base), sc)

		if img.fill != nil {
			warn(sc, "background", "", "images have no background", "put the background on a box around the image")
			img.fill = nil
		}
		return img

	case ^SVG:
		s := new(SVG)
		s.base, s.color, s.own_color = base, st.inherit.typo.color, st.text.color != nil
		apply_base(st, &s.base, ctx, sc)
		leaf_percent(st, &s.base, sc)

		if s.w.mode == .Fill || s.h.mode == .Fill {
			warn(sc, "width/height", "100%", "an svg needs a size in px", "set width and height in px")
			s.w, s.h = SIZE_HUG, SIZE_HUG
		}
		fix_leaf_size(&s.base, size_of(v.base), st.aspect, nil, sc, 24)
		s.markup = resize_svg(v.markup, s.w.px, s.h.px)
		return s

	case ^Instance:
		inst := clone_node(v).(^Instance)
		inst.base = base
		apply_base(st, &inst.base, ctx, sc)
		inst.sized_w, inst.sized_h = instance_sized(st, ctx)
		return inst
	}

	panic("design: unknown node")
}

size_of :: proc(b: Base) -> [2]Maybe(f64) {
	size: [2]Maybe(f64)
	if b.w.mode == .Fixed do size[0] = b.w.px
	if b.h.mode == .Fixed do size[1] = b.h.px
	return size
}

// resize_svg sets the root width and height of stored markup.
resize_svg :: proc(markup: string, w, h: f64) -> string {
	nodes, err := parse_fragment(markup)
	if err != "" || len(nodes) != 1 || nodes[0].data != "svg" do return markup

	root := nodes[0]
	set_attr(&root.attrs, "width", css_format_number(w))
	set_attr(&root.attrs, "height", css_format_number(h))

	s := strings.builder_make()
	if rerr := html_render(&s, root); rerr != "" do return markup
	return strings.to_string(s)
}

// root_hug is whether a frame's instances hug their content after updates to its root: width
// or height fit-content makes them, a size in px stops it.
root_hug :: proc(updates: []Style_Update, w, h: bool) -> (bool, bool) {
	w, h := w, h

	for u in updates {
		fit := strings.has_suffix(u.value, "fit-content") || u.value == "max-content" || u.value == "min-content"

		switch {
		case u.value == "":
		case u.prop == "width":
			w = fit
		case u.prop == "height":
			h = fit
		}
	}

	return w, h
}

// rebuild_root keeps what a frame always is: a fixed size. A root that hugs on an axis keeps its
// px size there for the canvas card. The card always clips; a root clips where it is placed as
// an instance unless it is written overflow: visible.
rebuild_root :: proc(old, root: ^Box, sc: Scope, hug_w, hug_h, visible: bool) -> (^Box, bool) {
	root.clip = !visible

	if root.absolute || root.x != nil || root.y != nil {
		warn(sc, "position", "", "a frame's position is its place on the canvas", "move frames on the canvas")
		root.absolute = false
		root.x, root.y, root.right, root.bottom = nil, nil, nil, nil
	}

	Side :: struct {
		name:     string,
		dst, was: ^Size,
		hug:      bool,
	}

	for side in ([]Side{{"width", &root.w, &old.w, hug_w}, {"height", &root.h, &old.h, hug_h}}) {
		if side.dst.mode != .Fixed && side.hug {
			side.dst^ = side.was^
			continue
		}

		if side.dst.mode != .Fixed {
			warn(
				sc,
				side.name,
				"",
				"frames have a fixed size, or fit-content to make instances hug",
				strings.concatenate({"set ", side.name, " in px, such as 1440px"}),
			)
			side.dst^ = side.was^
			continue
		}

		if side.dst.px < 1 || side.dst.px > MAX_FRAME_SIDE {
			warn(sc, side.name, css_px(side.dst.px), fmt.aprintf("frames are 1 to %dpx", MAX_FRAME_SIDE), "")
			side.dst^ = side.was^
			continue
		}

		side.dst.px = round2(side.dst.px)
	}

	return root, root.w != old.w || root.h != old.h
}

// restyle_children carries a box's change to its subtree: inherited text styles flow down as
// CSS inheritance would, and children re-resolve their placement when the layout changed.
restyle_children :: proc(old, updated: ^Box, t: ^Tree, loc: ^Located, updates: []Style_Update) {
	old_ctx := tree_child_ctx(t, old, loc)
	new_ctx := tree_child_ctx(t, updated, loc)
	propagate_text(updated.children[:], old_ctx.inherit, new_ctx.inherit)
	// A box around one text is that text's layer, as write_html makes of a text with padding or
	// a fill: text styles set on it reach the text even where the text wrote its own.
	if len(updated.children) == 1 {
		if text, ok := updated.children[0].(^Text); ok {
			props: Text_Props
			for u in updates do if u.value != "" do props |= css_text_prop(u.prop)
			text.own &~= props
			inherit_change(text, old_ctx.inherit, new_ctx.inherit, props)
			clear_span_format(text, updates)
		}
	}

	if old_ctx.layout != new_ctx.layout || old_ctx.border != new_ctx.border {
		for child in updated.children do rebase(child, old_ctx, new_ctx)
	}
}

// rebase re-resolves a node's placement and size for a new parent context.
rebase :: proc(n: Node, from, to: Parent_Ctx) {
	if from.layout == to.layout && from.border == to.border do return

	b := base_of(n)
	style := compute_style(tag_of(n), base_css(n, from)[:], to, discard_scope())
	st := &style

	base := Base {
		id     = b.id,
		name   = b.name,
		w      = SIZE_HUG,
		h      = SIZE_HUG,
		prop   = b.prop,
		hidden = b.hidden,
		to     = b.to,
	}

	apply_base(st, &base, to, discard_scope())
	b^ = base
}

// propagate_text updates what nodes inherited: a value equal to the old inherited one was
// inherited, since text nodes store resolved styles.
propagate_text :: proc(nodes: []Node, old_in, new_in: Inherited) {
	for n in nodes {
		#partial switch v in n {
		case ^Text:
			inherit_change(v, old_in, new_in, {})
		case ^Box:
			propagate_text(v.children[:], inherited_with(old_in, v.text_style), inherited_with(new_in, v.text_style))
		case ^SVG:
			if !v.own_color && v.color == old_in.typo.color do v.color = new_in.typo.color
		case ^Instance:
			propagate_text(v.children[:], old_in, new_in)
		}
	}
}

inherit_change :: proc(t: ^Text, old_in, new_in: Inherited, force: Text_Props) {
	typo, was, now := &t.typography, old_in.typo, new_in.typo

	// A property follows the inherited value when the text did not write it itself and still
	// holds the old inherited one, or is forced to. Texts stored before own existed count as
	// inheriting.
	follows :: proc(t: ^Text, force: Text_Props, prop: Text_Prop, equal: bool) -> bool {
		return prop not_in t.own && (equal || prop in force)
	}

	if follows(t, force, .Color, typo.color == was.color) do typo.color = now.color
	if follows(t, force, .Font_Family, typo.font_family == was.font_family) do typo.font_family = now.font_family
	if follows(t, force, .Font_Weight, typo.font_weight == was.font_weight) do typo.font_weight = now.font_weight
	if follows(t, force, .Italic, typo.italic == was.italic) do typo.italic = now.italic
	if follows(t, force, .Letter_Spacing, typo.letter_spacing == was.letter_spacing) do typo.letter_spacing = now.letter_spacing
	if follows(t, force, .Text_Align, typo.text_align == was.text_align) do typo.text_align = now.text_align
	if follows(t, force, .Decoration, typo.decoration == was.decoration) do typo.decoration = now.decoration
	if follows(t, force, .Font_Features, typo.font_features == was.font_features) do typo.font_features = now.font_features

	old_size := typo.font_size
	if follows(t, force, .Font_Size, typo.font_size == was.font_size) do typo.font_size = now.font_size

	if follows(
		t,
		force,
		.Line_Height,
		round4(typo.line_height) == round4(line_height_multiple(old_in.line_height, old_size)),
	) {
		typo.line_height = line_height_multiple(new_in.line_height, typo.font_size)
	}

	if follows(t, force, .Transform, t.transform == old_in.transform) do t.transform = new_in.transform
}

// clear_span_format makes text styles set on a text node apply to all of it, spans included.
clear_span_format :: proc(t: ^Text, updates: []Style_Update) {
	if len(t.spans) == 0 do return

	for u in updates {
		for &span in t.spans {
			switch u.prop {
			case "color":
				span.color = nil
			case "font-weight", "font":
				span.font_weight = nil
			case "font-style":
				span.italic = nil
			case "font-family":
				span.font_family = nil
			case "text-decoration",
			     "text-decoration-line",
			     "text-decoration-style",
			     "text-decoration-color",
			     "text-decoration-thickness":
				span.decoration = nil
			case "font-variant-numeric", "font-feature-settings":
				span.font_features = nil
			}
		}
	}

	normalize_spans(t)
}

// normalize_spans merges spans with the same formatting and folds formatting shared by all of
// them into the node.
normalize_spans :: proc(t: ^Text) {
	spans: [dynamic]Span

	for span in t.spans {
		if n := len(spans); n > 0 && same_format(spans[n - 1], span) {
			spans[n - 1].text = strings.concatenate({spans[n - 1].text, span.text})
			continue
		}

		append(&spans, span)
	}

	if len(spans) == 1 {
		apply_span_format(t, spans[0])
		t.text, t.spans = spans[0].text, nil
		return
	}

	t.spans = spans
}

// set_text replaces a text node's content with plain text or inline-formatted HTML (b, strong,
// i, em, u, s, span with color, font-weight, font-style, font-family, text-decoration, br).
// White space is kept as written. Unchecked, it also works on expanded trees.
set_text :: proc(doc: Document, node_id, content: string, check: bool) -> (Document, [dynamic]Warning, string) {
	if doc.source != "" {
		ws := new(Warnings)
		probe := new(Text)
		if perr := parse_rich_text(content, probe, root_inherited(), Scope{ws = ws, element = node_id}); perr != "" do return {}, nil, perr
		out, fresh, err := source_content(doc, node_id, content, needs_pre_wrap(plain_text(probe)) || strings.contains(plain_text(probe), "\n"))
		if err != "" do return {}, nil, err
		return out, merge_warnings(warnings_result(ws), fresh), ""
	}
	out := clone_document(doc)
	t := index_tree(&out)
	found, err := tree_find(t, node_id)
	if err != "" do return {}, nil, err

	// A box around one text, such as a padded button, is that text's layer: its text changes.
	holder: ^Box
	if box, is_box := found.node.(^Box); is_box && len(box.children) == 1 {
		if _, is_text := box.children[0].(^Text); is_text {
			holder = box
			found = t.nodes[base_of(box.children[0]).id]
		}
	}

	text, ok := found.node.(^Text)
	if !ok do return {}, nil, fmt.aprintf("%s: %s is a %s; set_text only changes text nodes", ERR_NOT_TEXT, node_id, type_of(found.node))

	ws := new(Warnings)
	derived := has_derived_name(text)
	holder_derived := holder != nil && holder.name == text.name
	in_ := tree_parent_ctx(t, found).inherit
	in_.typo = text.typography
	in_.line_height = Line_Height {
		value = text.line_height,
	}
	in_.transform = text.transform

	if perr := parse_rich_text(content, text, in_, node_scope(ws, text)); perr != "" do return {}, nil, perr
	if derived do text.name = text_name(plain_text(text))
	if holder_derived && derived do holder.name = text.name

	if check {
		cerr: string
		out, cerr = checked(out)
		if cerr != "" do return {}, nil, cerr
	}

	return out, warnings_result(ws), ""
}

// edit_text sets a text node's content the way the canvas's text editing draws it, for the
// text was it started from. Spans, when given, are the whole text with each run's formatting;
// runs of the same formatting merge, and one left folds into the node. Without spans (has_spans
// false) the text keeps the node's formatting. White space is kept.
edit_text :: proc(doc: Document, node_id, was, content: string, spans: []Span, has_spans: bool) -> (Document, string) {
	out := clone_document(doc)
	t := index_tree(&out)
	found, err := tree_find(t, node_id)
	if err != "" do return {}, err

	text, ok := found.node.(^Text)
	if !ok do return {}, fmt.aprintf("%s: %s is a %s", ERR_NOT_TEXT, node_id, type_of(found.node))
	// A save retried after its answer was lost finds its own text.
	if current := plain_text(text); current != was && current != content do return {}, fmt.aprintf("%s: %s", ERR_TEXT_CHANGED, node_id)
	// Text emptied on the canvas goes, like in Figma, in the same save and undo step.
	if content == "" {
		next, _, derr := delete_nodes(doc, {node_id})
		return next, derr
	}

	if doc.source != "" {
		edited := new(Text)
		edited^ = text^
		switch {
		case !has_spans:
			edited.text, edited.spans = content, nil
		case:
			edited.spans = make([dynamic]Span, len(spans))
			copy(edited.spans[:], spans)
			normalize_spans(edited)
		}
		next, fresh, serr := source_content(doc, node_id, rich_text(edited), needs_pre_wrap(plain_text(edited)))
		if serr != "" do return {}, serr
		if len(fresh) > 0 do return {}, rejected(fresh[:])
		return next, ""
	}

	derived := has_derived_name(text)

	switch {
	case !has_spans:
		text.text, text.spans = content, nil
	case len(spans) == 0:
		text.text, text.spans = "", nil
	case:
		text.spans = make([dynamic]Span, len(spans))
		copy(text.spans[:], spans)
		normalize_spans(text)
	}

	if derived do text.name = text_name(plain_text(text))
	return checked(out)
}

// has_derived_name reports a text still named after its own text, which no one chose by hand:
// the name is made from the text, so comparing the two needs no stored flag.
has_derived_name :: proc(t: ^Text) -> bool {
	return t.name == text_name(plain_text(t))
}

// rename sets a node's layer name.
rename :: proc(doc: Document, node_id, name: string) -> (Document, string) {
	name := clean_name(name)
	if name == "" do return {}, fmt.aprintf("the name of %s cannot be empty", node_id)
	if doc.source != "" do return source_rename(doc, node_id, name)

	out := clone_document(doc)
	t := index_tree(&out)
	found, err := tree_find(t, node_id)
	if err != "" do return {}, err

	base_of(found.node).name = name
	return out, ""
}

// delete_nodes removes nodes with their descendants and returns every removed id.
delete_nodes :: proc(doc: Document, node_ids: []string) -> (Document, [dynamic]string, string) {
	if doc.source != "" do return source_delete(doc, node_ids)
	out := clone_document(doc)
	removed := make(map[string]bool)
	removed_ids: [dynamic]string

	for id in node_ids {
		if removed[id] do continue

		t := index_tree(&out)
		found, err := tree_find(t, id)
		if err != "" do return {}, nil, err

		if found.holder != nil {
			return {}, nil, fmt.aprintf("%s: %s holds what instance %s puts in a slot; delete its children", ERR_INVALID_MOVE, id, found.holder.id)
		}
		if found.parent == nil do return {}, nil, strings.concatenate({ERR_ROOT, ": the frame root cannot be deleted; delete the frame itself"})

		for v in all_nodes(found.node) {
			removed[base_of(v.node).id] = true
			append(&removed_ids, base_of(v.node).id)
		}

		ordered_remove(&found.parent.children, found.index)
	}

	return out, removed_ids, ""
}

// duplicate copies a node with new ids to target, or right after the node without one.
duplicate :: proc(doc: Document, node_id: string, target: Maybe(Target)) -> (Document, Copied, string) {
	doc := doc
	t := index_tree(&doc)
	found, err := tree_find(t, node_id)
	if err != "" do return {}, {}, err

	dest, ok := target.?
	if !ok {
		if !located_is_root(found) && found.parent == nil {
			return {}, {}, fmt.aprintf("%s: %s holds what an instance puts in a slot", ERR_INVALID_MOVE, node_id)
		}

		if found.parent == nil {
			return {}, {}, strings.concatenate({ERR_ROOT, ": to copy a whole frame duplicate its file; to copy its content give a parent"})
		}
		dest = After_Node{node_id}
	}

	return duplicate_to(doc, doc, node_id, dest)
}

// duplicate_to copies a node of src into dst at target, with ids of dst. src and dst may be the
// same frame; dst is returned.
duplicate_to :: proc(src, dst: Document, node_id: string, target: Target) -> (Document, Copied, string) {
	if src.source != "" && dst.source != "" do return source_copy(src, dst, node_id, target)
	src, dst := src, dst
	src_tree := index_tree(&src)
	found, err := tree_find(src_tree, node_id)
	if err != "" do return {}, {}, err
	from := tree_parent_ctx(src_tree, found)
	copied := clone_node(found.node)

	if doc_file_id(src) == doc_file_id(dst) do dst = src

	out := clone_document(dst)
	t := index_tree(&out)
	parent, loc, index, rerr := tree_resolve(t, target)
	if rerr != "" do return {}, {}, rerr

	if ferr := check_fits(t, loc, copied); ferr != "" do return {}, {}, ferr

	ids := make(map[string]string)
	renumber(&out, copied, &ids)
	if box, ok := copied.(^Box); ok && found.holder != nil do box.slot = nil
	rebase(copied, from, tree_child_ctx(t, parent, loc))
	insert_at(&parent.children, index, copied)

	result, cerr := checked(out)
	if cerr != "" do return {}, {}, cerr
	return result, Copied{id = base_of(copied).id, ids = ids}, ""
}

check_fits :: proc(t: ^Tree, parent_loc: ^Located, n: Node) -> string {
	if total := len(t.nodes) + count_nodes(n); total > MAX_NODES {
		return err_limit(
			"the frame would have %d nodes, over the limit of %d; split it into more frames",
			total,
			MAX_NODES,
		)
	}

	if depth := len(parent_loc.path) + 1 + subtree_depth(n); depth > MAX_DEPTH {
		return err_limit(
			"nodes would nest %d levels deep, over the limit of %d; flatten the structure",
			depth,
			MAX_DEPTH,
		)
	}

	return ""
}

// move places a node at target in the same frame; ids do not change.
move :: proc(doc: Document, node_id: string, target: Target) -> (Document, string) {
	if doc.source != "" do return source_move(doc, node_id, target)
	out := clone_document(doc)
	t := index_tree(&out)
	found, err := tree_find(t, node_id)
	if err != "" do return {}, err
	if found.parent == nil {
		return {}, fmt.aprintf("%s: %s cannot be moved: it is the frame root, or holds an instance's slot", ERR_ROOT, node_id)
	}

	target_id := target_node_id(target)
	if target_id == node_id do return {}, fmt.aprintf("%s: %s cannot be moved relative to itself", ERR_INVALID_MOVE, node_id)
	parent, loc, _, rerr := tree_resolve(t, target)
	if rerr != "" do return {}, rerr
	if box, ok := found.node.(^Box); ok && (parent == box || slice.contains(loc.path, box)) {
		return {}, fmt.aprintf("%s: %s cannot be moved into its own descendant %s", ERR_INVALID_MOVE, node_id, target_id)
	}
	if depth := len(loc.path) + 1 + subtree_depth(found.node); depth > MAX_DEPTH {
		return {}, err_limit("nodes would nest %d levels deep, over the limit of %d", depth, MAX_DEPTH)
	}

	from := tree_parent_ctx(t, found)
	ordered_remove(&found.parent.children, found.index)

	t = index_tree(&out)
	index: int
	parent, loc, index, rerr = tree_resolve(t, target)
	if rerr != "" do return {}, rerr

	rebase(found.node, from, tree_child_ctx(t, parent, loc))
	insert_at(&parent.children, index, found.node)

	return out, ""
}

// move_to moves a node from src to target in another frame, where it gets new ids. It returns
// both changed documents.
move_to :: proc(src, dst: Document, node_id: string, target: Target) -> (Document, Document, Copied, string) {
	src := src
	if doc_file_id(src) == doc_file_id(dst) {
		return {}, {}, {}, fmt.aprintf("%s: both nodes are in frame %d; use a move within it", ERR_INVALID_MOVE, doc_file_id(src))
	}

	t := index_tree(&src)
	found, err := tree_find(t, node_id)
	if err != "" do return {}, {}, {}, err
	if found.parent == nil {
		return {}, {}, {}, fmt.aprintf("%s: %s cannot be moved: it is the frame root, or holds an instance's slot", ERR_ROOT, node_id)
	}

	new_dst, copied, derr := duplicate_to(src, dst, node_id, target)
	if derr != "" do return {}, {}, {}, derr
	new_src, _, rerr := delete_nodes(src, {node_id})
	if rerr != "" do return {}, {}, {}, rerr
	return new_src, new_dst, copied, ""
}
// css_text_prop is the text style property a CSS longhand sets, if any.
css_text_prop :: proc(prop: string) -> Text_Props {
	switch prop {
	case "color":
		return {.Color}
	case "font-family":
		return {.Font_Family}
	case "font-size":
		return {.Font_Size}
	case "font-weight":
		return {.Font_Weight}
	case "font-style":
		return {.Italic}
	case "line-height":
		return {.Line_Height}
	case "letter-spacing":
		return {.Letter_Spacing}
	case "text-align":
		return {.Text_Align}
	case "text-decoration",
	     "text-decoration-line",
	     "text-decoration-style",
	     "text-decoration-color",
	     "text-decoration-thickness":
		return {.Decoration}
	case "text-transform":
		return {.Transform}
	case "font-variant-numeric", "font-feature-settings":
		return {.Font_Features}
	}
	return {}
}
