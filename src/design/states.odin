#+feature dynamic-literals
package design

import "core:fmt"
import "core:slice"
import "core:strings"

// A state is stored as changes to the default tree, so editing the default reaches every state
// where the state doesn't say otherwise. Edits in a state run on the frame as the state draws it
// and keep only what then differs: styles, text, which layers show and where they sit. A layer
// added in a state joins the default tree hidden. Screens and components have the same states:
// the canvas draws each as a card of its own, and an instance picks one per axis.

ERR_STATE_NAME ::
	ERR_UNKNOWN_STATE +
	": a state is named like loading, empty or error, or axis=value such as variant=outline or size=24"

state_names :: proc(doc: Document) -> []string {
	names := make([]string, len(doc.states))
	for s, i in doc.states do names[i] = s.name
	return names
}

// state_document is the frame as it is in a state, with the same ids, as a document of its own.
// Changes to layers of instances inside it are left out: they are only drawn.
state_document :: proc(doc: Document, name: string) -> (Document, string) {
	s, ok := state_named(doc, name)
	if !ok do return {}, unknown_frame_state(doc, name)

	out := clone_document(doc)
	out.states = nil
	out.source = ""
	out.problems = nil

	own := make(map[string]Change)
	for id, change in s.changes do if !strings.contains(id, "/") do own[id] = change
	size: Root_Size
	own, size = take_root_size(own, doc.root.id)
	settle_own(out.root, own)
	out.root = apply_changes(out.root, own)

	if v, has := size.w.?; has {
		out.hug_w = v.mode == .Hug
		if v.mode == .Fixed do out.root.w = v
	}

	if v, has := size.h.?; has {
		out.hug_h = v.mode == .Hug
		if v.mode == .Fixed do out.root.h = v
	}

	return out, ""
}

// A state may size the frame's root, px or fit-content: its instances in that state take the
// size unless they set their own, while the frame's card keeps the default one.

// take_root_size takes the root's width and height out of a state's changes.
take_root_size :: proc(changes: map[string]Change, root_id: string) -> (map[string]Change, Root_Size) {
	change, ok := changes[root_id]
	_, has_w := change.css["width"]
	_, has_h := change.css["height"]
	if !ok || !has_w && !has_h do return changes, {}

	size := Root_Size {
		w = state_size(change.css["width"]),
		h = state_size(change.css["height"]),
	}

	out := clone_map(changes)
	change.css = clone_map(change.css)
	delete_key(&change.css, "width")
	delete_key(&change.css, "height")
	out[root_id] = change
	return out, size
}

state_size :: proc(value: string) -> Maybe(Size) {
	if value == "fit-content" do return SIZE_HUG
	if v, ok := css_number(strings.trim_suffix(value, "px")); ok && v > 0 do return fixed(v)
	return nil
}

// root_size_css is a frame's root size as a state keeps it.
root_size_css :: proc(doc: Document) -> (w, h: string) {
	w, h = css_px(doc.root.w.px), css_px(doc.root.h.px)
	if doc.hug_w do w = "fit-content"
	if doc.hug_h do h = "fit-content"
	return
}

unknown_frame_state :: proc(doc: Document, name: string) -> string {
	if len(doc.states) == 0 do return fmt.aprintf("%s %q: this frame has no states", ERR_UNKNOWN_STATE, name)
	return fmt.aprintf(
		"%s %q: this frame's states are %s",
		ERR_UNKNOWN_STATE,
		name,
		strings.join(state_names(doc), ", "),
	)
}

Edit_Proc :: proc(doc: Document, data: rawptr) -> (Document, string)

// edit_state runs edit on the frame in state name, which it creates when missing, and keeps
// what differs from the default as the state. An empty name edits the default. The edit runs on
// the state's HTML as the frame draws it.
edit_state :: proc(doc: Document, name: string, data: rawptr, edit: Edit_Proc) -> (Document, string) {
	if name == "" || name == "default" do return edit(doc, data)
	if !valid_state_name(name) do return {}, ERR_STATE_NAME

	base := clone_document(doc)
	index := -1
	for s, i in base.states do if s.name == name {index = i; break}

	if index < 0 {
		append(&base.states, State{name = name})
		index = len(base.states) - 1
	}

	drawn, err := state_document(base, name)
	if err != "" do return {}, err
	html, werr := write_html(drawn, drawn.root.id, base.lib, true)
	if werr != "" do return {}, werr
	before, _, lerr := load_source(html, drawn.next_id, nil, base.lib)
	if lerr != "" do return {}, lerr
	after, eerr := edit(before, data)
	if eerr != "" do return {}, eerr

	base.next_id = max(base.next_id, after.next_id)
	base, err = carry_to_default(base, after)
	if err != "" do return {}, err
	changes, cerr := state_changes(&base, after, name)
	if cerr != "" do return {}, cerr

	// Layers of instances keep what the state said of them, under what this edit says.
	for id, change in base.states[index].changes {
		if strings.contains(id, "/") do changes[id] = merge_change(change, changes[id])
	}
	if len(changes) == 0 do changes = nil
	base.states[index].changes = changes
	return checked(base)
}

// state_changes is what after, the frame edited in a state, changes on base, the default tree.
state_changes :: proc(base: ^Document, after: Document, name: string) -> (map[string]Change, string) {
	after := after
	bt, at := index_tree(base), index_tree(&after)
	changes := make(map[string]Change)

	Ctx :: struct {
		bt, at:  ^Tree,
		changes: ^map[string]Change,
		name:    string,
		problem: string,
	}
	ctx := Ctx{bt, at, &changes, name, ""}

	walk(
		base.root,
		&ctx,
		proc(n: Node, _: int, data: rawptr) -> bool {
			c := (^Ctx)(data)
			if c.problem != "" do return false

			id := base_of(n).id
			was := c.bt.nodes[id]
			now, ok := c.at.nodes[id]
			if !ok {
				if !base_of(n).hidden do c.changes[id] = Change {
					hidden = true,
				}
				return false
			}

			change, err := layer_change(c.bt, was, c.at, now, c.name)
			if err != "" {
				c.problem = err
				return false
			}
			if !change_empty(change) do c.changes[id] = change

			_, is_inst := n.(^Instance)
			return !is_inst
		},
	)

	if ctx.problem != "" do return nil, ctx.problem

	was_w, was_h := root_size_css(base^)
	now_w, now_h := root_size_css(after)
	size := make(map[string]string)
	if was_w != now_w do size["width"] = now_w
	if was_h != now_h do size["height"] = now_h
	if len(size) > 0 do changes[base.root.id] = merge_change(changes[base.root.id], Change{css = size})
	return changes, ""
}

// carry_to_default writes into the default's source what an edit in a state changes in every
// state: where a click goes, and the layers it added, which join the default hidden after the
// sibling they follow.
carry_to_default :: proc(base, after: Document) -> (Document, string) {
	base, after := base, after
	at := index_tree(&after)

	source := base.source
	tos: [dynamic]Src
	for v in all_nodes(base.root) {
		b := base_of(v.node)
		now, ok := at.nodes[b.id]
		if ok && b.at != {} && base_of(now.node).to != b.to do append(&tos, b.at)
	}
	#reverse for s in tos {
		tag := source[s.start:s.open_end]
		id, _ := tag_value(tag, "id")
		to := base_of(at.nodes[id].node).to
		tag = tag_remove(tag, "data-to") if to == "" else tag_set(tag, "data-to", escape_attr(to))
		source = splice(source, s.start, s.open_end, tag)
	}
	if source != base.source {
		next, _, err := reload(base, source, base.next_id)
		if err != "" do return {}, err
		base = next
	}

	added: [dynamic]^Located
	Ctx :: struct {
		bt:    ^Tree,
		at:    ^Tree,
		added: ^[dynamic]^Located,
	}
	ctx := Ctx{index_tree(&base), at, &added}
	walk(after.root, &ctx, proc(n: Node, _: int, data: rawptr) -> bool {
		c := (^Ctx)(data)
		if base_of(n).id in c.bt.nodes do return true
		append(c.added, c.at.nodes[base_of(n).id])
		return false
	})

	for loc in added {
		id := base_of(loc.node).id
		s := base_of(loc.node).at
		if loc.parent == nil || loc.holder != nil {
			return {}, strings.concatenate({ERR_STATE_EDIT, ": slot content changes the same in every state; edit it in the default"})
		}

		bt := index_tree(&base)
		parent, ok := bt.nodes[loc.parent.id]
		box, is_box := node_box(parent, ok)
		if !is_box || box.at == {} || s == {} do return {}, fmt.aprintf("%s: %s goes in a layer the default doesn't have", ERR_STATE_EDIT, id)

		index := 0
		for sibling in loc.parent.children[:loc.index] {
			for c, i in box.children do if base_of(c).id == base_of(sibling).id {index = i + 1; break}
		}

		tag := after.source[s.start:s.open_end]
		html := strings.concatenate({tag_set(tag, "hidden", "", true), after.source[s.open_end:s.end]})
		next, _, err := reload(base, insert_among(base.source, box, index, html), base.next_id)
		if err != "" do return {}, err
		base = next
	}
	return base, ""
}

node_box :: proc(loc: ^Located, ok: bool) -> (^Box, bool) {
	if !ok do return nil, false
	box, is_box := loc.node.(^Box)
	return box, is_box
}

// layer_change is how one layer differs in a state from the default.
layer_change :: proc(bt: ^Tree, was: ^Located, at: ^Tree, now: ^Located, state: string) -> (Change, string) {
	id := base_of(was.node).id
	if (was.holder == nil) != (now.holder == nil) || was.holder != nil && was.holder.id != now.holder.id {
		return {}, strings.concatenate({ERR_STATE_EDIT, ": slot content changes the same in every state; edit it in the default"})
	}
	if type_of(was.node) != type_of(now.node) {
		return {}, fmt.aprintf("%s: %s would become a %s in state %s; make it one in the default first", ERR_STATE_EDIT, id, type_of(now.node), state)
	}

	change: Change
	if a, ok := was.node.(^Box); ok {
		b := now.node.(^Box)
		if ids := child_ids(b); !slice.equal(child_ids(a)[:], ids[:]) do change.children = ids
	}

	if a, ok := was.node.(^Instance); ok {
		b := now.node.(^Instance)
		if a.component != b.component {
			return {}, fmt.aprintf("%s: a state can't make instance %s another component; place both in the default and hide one in each", ERR_STATE_EDIT, id)
		}

		if picks := picks_diff(a.state, b.state); picks != "" do change.state = picks

		for key, value in b.props {
			if old, has := a.props[key]; !has || old != value {
				if change.props == nil do change.props = make(map[string]string)
				change.props[key] = value
			}
		}

		for key in sorted_keys(a.props) {
			if key not_in b.props {
				return {}, fmt.aprintf("%s: instance %s sets %s in the default; a state can't unset it, so give it a value", ERR_STATE_EDIT, id, key)
			}
		}
	}

	if base_of(was.node).hidden != base_of(now.node).hidden do change.hidden = base_of(now.node).hidden
	if a, ok := was.node.(^Text); ok {
		b := now.node.(^Text)
		if rich_text(a) != rich_text(b) do change.text = rich_text(b)
	}

	if a, ok := was.node.(^SVG); ok {
		// Markup carries the svg's size, which the CSS diff already keeps.
		b := now.node.(^SVG)
		if resize_svg(a.markup, b.w.px, b.h.px) != resize_svg(b.markup, b.w.px, b.h.px) do change.markup = b.markup
	}
	if a, ok := was.node.(^Image); ok {
		if b := now.node.(^Image); a.src != b.src do change.src = b.src
	}

	css := css_diff(css_of(was.node, tree_parent_ctx(bt, was))[:], css_of(now.node, tree_parent_ctx(at, now))[:])
	if located_is_root(was) {
		delete_key(&css, "width")
		delete_key(&css, "height")
	}
	if len(css) > 0 do change.css = css
	return change, ""
}

// picks_diff are the picks that turn an instance's state from into to, default picks clearing
// the axes to doesn't pick.
picks_diff :: proc(from, to: string) -> string {
	picks: [dynamic]string
	was, now := strings.fields(from), strings.fields(to)
	for pick in now do if !slice.contains(was[:], pick) do append(&picks, pick)

	for pick in was {
		axis, _ := state_axis(pick)
		kept := false
		for p in now {
			other, _ := state_axis(p)
			if other == axis do kept = true
		}
		if !kept do append(&picks, axis_pick(axis, "default"))
	}

	return strings.join(picks[:], " ")
}

// settle_own gives a frame's own instances the state and props that changes set on them.
settle_own :: proc(root: ^Box, changes: map[string]Change) {
	settings := settings_of(changes)
	if len(settings) == 0 do return

	for v in all_nodes(root) {
		if inst, ok := v.node.(^Instance); ok {
			if change, has := settings[inst.id]; has {
				one := make(map[string]Change)
				one[inst.id] = change
				settle(inst, one)
			}
		}
	}
}

// css_diff is what turns declarations a into b: changed or new properties, and removed ones as "".
css_diff :: proc(a, b: []Decl) -> map[string]string {
	before := make(map[string]string)
	for d in a do before[d.prop] = d.value
	after := make(map[string]string)
	for d in b do after[d.prop] = d.value

	diff := make(map[string]string)
	for prop, value in after {
		if old, has := before[prop]; !has || old != value do diff[prop] = value
	}
	for prop in before do if prop not_in after do diff[prop] = ""

	return diff
}

// add_state adds state name, a copy of state from ("" for the default, which changes nothing),
// for edits to make its own.
add_state :: proc(doc: Document, name, from: string) -> (Document, string) {
	if !valid_state_name(name) do return {}, ERR_STATE_NAME
	if _, ok := state_named(doc, name); ok do return {}, fmt.aprintf("%s: the frame already has state %s", ERR_INVALID, name)

	state := State {
		name = name,
	}

	if from != "" && from != "default" {
		source, ok := state_named(doc, from)
		if !ok do return {}, unknown_frame_state(doc, from)
		state.changes = clone_changes(source.changes)
	}

	out := clone_document(doc)
	append(&out.states, state)
	return checked(out)
}

// child_ids is never nil, so a box emptied in a state is a change of its children.
child_ids :: proc(box: ^Box) -> [dynamic]string {
	ids := make([dynamic]string, len(box.children), max(len(box.children), 1))
	for child, i in box.children do ids[i] = base_of(child).id
	return ids
}

// move_children puts the layers that changes move into the boxes that list them, in that order.
// A box's other children keep their place after the sibling they followed; layers the default
// has since deleted are skipped, and so is a move into the layer's own subtree, which edits to
// the default can make.
move_children :: proc(root: ^Box, changes: map[string]Change) {
	lists := make(map[string][dynamic]string)
	listed := make(map[string]bool)

	for id, change in changes {
		if change.children != nil {
			lists[id] = change.children
			for child in change.children do listed[child] = true
		}
	}

	if len(lists) == 0 do return

	nodes := make(map[string]Node)
	boxes := make(map[string]^Box)
	box_order: [dynamic]^Box

	walk(root, &nodes, proc(n: Node, _: int, data: rawptr) -> bool {
		(^map[string]Node)(data)[base_of(n).id] = n
		_, instance := n.(^Instance)
		return !instance
	})

	for _, n in nodes {
		if box, ok := n.(^Box); ok {
			boxes[box.id] = box
			append(&box_order, box)
		}
	}

	inside :: proc(n: Node, id: string) -> bool {
		for v in all_nodes(n) do if base_of(v.node).id == id do return true
		return false
	}

	for id in sorted_keys(lists) {
		box, ok := boxes[id]
		if !ok do continue

		next: [dynamic]Node
		for child in lists[id] {
			if n, has := nodes[child]; has && !inside(n, id) do append(&next, n)
		}

		moved := make(map[string]bool)
		for n in next do moved[base_of(n).id] = true

		kept: [dynamic]Node
		for child in box.children do if !listed[base_of(child).id] do append(&kept, child)

		for child in kept {
			at := 0
			before := -1
			for c, i in box.children do if c == child {before = i; break}

			outer: for k := before - 1; k >= 0; k -= 1 {
				for c, i in next {
					if c == box.children[k] {
						at = i + 1
						break outer
					}
				}
			}

			insert_at(&next, at, child)
		}

		for other in box_order {
			if other == box do continue
			if other.id in lists do continue
			rest := make([dynamic]Node, 0, len(other.children))
			for c in other.children do if !moved[base_of(c).id] do append(&rest, c)
			other.children = rest
		}

		box.children = next
	}
}

// in_state is an expanded document of a frame in a state with every id ending in @ and the
// state, as the state's card has them on the canvas.
in_state :: proc(doc: Document, state: string) -> Document {
	if state == "" do return doc

	out := clone_document(doc)
	out.source = ""

	for v in all_nodes(out.root) {
		b := base_of(v.node)
		b.id = state_id(b.id, state)
	}

	return out
}
