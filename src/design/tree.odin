#+feature dynamic-literals
package design

import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"

// Node ids are "<frame file id>-<n>", so an id alone locates its frame.

node_id :: proc(file_id: i64, n: int) -> string {
	return strings.concatenate({fmt.aprintf("%d", file_id), "-", fmt.aprintf("%d", n)})
}

root_id :: proc(file_id: i64) -> string {return node_id(file_id, 0)}

parse_node_id :: proc(id: string) -> (file_id: i64, n: int, err: string) {
	bad :: proc(id: string) -> (i64, int, string) {
		return 0, 0, fmt.aprintf("%s %q: node ids look like 12-3", ERR_INVALID_NODE_ID, id)
	}

	head, part, inner := cut(id, ".")
	if inner {
		if part == "" do return bad(id)
		for c in part do if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '_' || c == '.') do return bad(id)
	}
	file, number, ok := cut(head, "-")
	if !ok do return bad(id)
	f, fok := strconv.parse_i64_of_base(file, 10)
	if !fok || f <= 0 || fmt.aprintf("%d", f) != file do return bad(id)
	v, vok := strconv.parse_int(number, 10)
	if !vok || v < 0 || fmt.aprintf("%d", v) != number do return bad(id)

	return f, v, ""
}

// id_in_file is a node id with another frame file's id, its number and inner part kept.
id_in_file :: proc(id: string, file_id: i64) -> string {
	if _, _, err := parse_node_id(id); err != "" do return id
	_, rest, _ := cut(id, "-")
	return fmt.aprintf("%d-%s", file_id, rest)
}

// file_id_of returns the id of the frame file a node id belongs to, derived and state ids included.
file_id_of :: proc(node_id: string) -> (i64, string) {
	layer, _ := split_state_id(node_id)
	own, _, _ := cut(layer, "/")
	file_id, _, err := parse_node_id(own)
	if err != "" do return 0, fmt.aprintf("%s %q: node ids look like 12-3", ERR_INVALID_NODE_ID, node_id)
	return file_id, ""
}

// A layer of an expanded instance has a derived id: the instance's id, then the layer's id in its
// component, such as 12-7/40-3. Derived ids are only in what is drawn, never stored.

derived_id :: proc(instance_id, inner: string) -> string {return strings.concatenate({instance_id, "/", inner})}

// parse_layer_id checks a node id or a derived one, in a state or not.
parse_layer_id :: proc(id: string) -> string {
	layer, state, in_state := cut(id, "@")
	if in_state && state != "default" && !valid_state_name(state) {
		return fmt.aprintf("%s %q: a state follows @, such as 12-3@loading", ERR_INVALID_NODE_ID, id)
	}

	for part in strings.split(layer, "/") {
		if _, _, err := parse_node_id(part); err != "" {
			return fmt.aprintf("%s %q: node ids look like 12-3", ERR_INVALID_NODE_ID, id)
		}
	}

	return ""
}

doc_file_id :: proc(d: Document) -> i64 {
	file_id, _ := file_id_of(d.root.id)
	return file_id
}

alloc_id :: proc(d: ^Document) -> string {
	id := node_id(doc_file_id(d^), d.next_id)
	d.next_id += 1
	return id
}

// A layer as one of its frame's states shows it is its id, "@" and the state, such as
// 12-4@view=list. The canvas draws each state as a card with these ids.

state_id :: proc(id, state: string) -> string {
	if state == "" || state == "default" do return id
	return strings.concatenate({id, "@", state})
}

// split_state_id splits a node id into the layer's id and the state it names, "" for the default.
split_state_id :: proc(id: string) -> (layer, state: string) {
	layer, state, _ = cut(strings.trim_space(id), "@")
	if state == "default" do state = ""
	return
}

base_of :: proc(n: Node) -> ^Base {
	switch v in n {
	case ^Box:
		return &v.base
	case ^Rect:
		return &v.base
	case ^Text:
		return &v.base
	case ^Image:
		return &v.base
	case ^SVG:
		return &v.base
	case ^Instance:
		return &v.base
	}
	panic("design: unknown node")
}

type_of :: proc(n: Node) -> string {
	switch _ in n {
	case ^Box:
		return "box"
	case ^Rect:
		return "rect"
	case ^Text:
		return "text"
	case ^Image:
		return "image"
	case ^SVG:
		return "svg"
	case ^Instance:
		return "instance"
	}
	panic("design: unknown node")
}

children_of :: proc(n: Node) -> []Node {
	#partial switch v in n {
	case ^Box:
		return v.children[:]
	case ^Instance:
		return v.children[:]
	}
	return nil
}

// walk visits n and its descendants depth first; returning false skips a node's children.
walk :: proc(n: Node, data: rawptr, visit: proc(n: Node, depth: int, data: rawptr) -> bool, depth := 0) {
	if !visit(n, depth, data) do return
	for child in children_of(n) do walk(child, data, visit, depth + 1)
}

Visited :: struct {
	node:  Node,
	depth: int,
}

// all_nodes lists n and its descendants depth first, for walks that visit every node.
all_nodes :: proc(n: Node) -> [dynamic]Visited {
	out: [dynamic]Visited
	rec :: proc(out: ^[dynamic]Visited, n: Node, depth: int) {
		append(out, Visited{n, depth})
		for child in children_of(n) do rec(out, child, depth + 1)
	}
	rec(&out, n, 0)
	return out
}

Located :: struct {
	node:   Node,
	parent: ^Box,
	index:  int,
	// path holds the ancestors, root first.
	path:   []^Box,
	// holder is the instance whose slot box this is; such a box has no parent box.
	holder: ^Instance,
}

located_is_root :: proc(l: ^Located) -> bool {return l.parent == nil && l.holder == nil}

// Tree indexes a document for one operation.
Tree :: struct {
	doc:   ^Document,
	nodes: map[string]^Located,
}

index_tree :: proc(doc: ^Document) -> ^Tree {
	t := new(Tree)
	t.doc = doc
	t.nodes = make(map[string]^Located)

	rec :: proc(t: ^Tree, n: Node, parent: ^Box, holder: ^Instance, index: int, path: []^Box) {
		l := new(Located)
		l^ = Located{n, parent, index, path, holder}
		t.nodes[base_of(n).id] = l

		#partial switch v in n {
		case ^Box:
			child_path := make([]^Box, len(path) + 1)
			copy(child_path, path)
			child_path[len(path)] = v
			for child, i in v.children do rec(t, child, v, nil, i, child_path)
		case ^Instance:
			for child, i in v.children do rec(t, child, nil, v, i, path)
		}
	}

	rec(t, doc.root, nil, nil, 0, nil)
	return t
}

find_node :: proc(n: Node, id: string) -> Node {
	if n == nil do return nil
	if base_of(n).id == id do return n
	#partial switch v in n {
	case ^Box:
		for c in v.children do if found := find_node(c, id); found != nil do return found
	case ^Instance:
		for c in v.children do if found := find_node(c, id); found != nil do return found
	}
	return nil
}

tree_find :: proc(t: ^Tree, id: string) -> (^Located, string) {
	file_id, err := file_id_of(id)
	if err != "" do return nil, err

	own := doc_file_id(t.doc^)
	if file_id != own {
		return nil, fmt.aprintf("%s: %s belongs to frame %d, not to frame %d", ERR_UNKNOWN_NODE, id, file_id, own)
	}

	found, ok := t.nodes[id]
	if !ok {
		return nil, fmt.aprintf(
			"%s: %s is not in frame %d; call get_tree to see its current nodes",
			ERR_UNKNOWN_NODE,
			id,
			file_id,
		)
	}

	return found, ""
}

tree_box :: proc(t: ^Tree, id: string) -> (^Box, ^Located, string) {
	found, err := tree_find(t, id)
	if err != "" do return nil, nil, err

	box, ok := found.node.(^Box)
	if !ok {
		return nil, nil, fmt.aprintf(
			"%s: %s is a %s and cannot have children; use a box",
			ERR_NOT_BOX,
			id,
			type_of(found.node),
		)
	}

	return box, found, ""
}

count_nodes :: proc(n: Node) -> int {
	total := 1
	for child in children_of(n) do total += count_nodes(child)
	return total
}

subtree_depth :: proc(n: Node) -> int {
	deepest := 0
	for child in children_of(n) do deepest = max(deepest, subtree_depth(child) + 1)
	return deepest
}

clone_node :: proc(n: Node) -> Node {
	switch v in n {
	case ^Box:
		c := new(Box)
		c^ = v^
		c.paint = clone_paint(v.paint)
		c.base = clone_base(v.base)
		c.grid.columns = slice.clone_to_dynamic(v.grid.columns[:])
		c.grid.rows = slice.clone_to_dynamic(v.grid.rows[:])
		c.children = make([dynamic]Node, len(v.children))
		for child, i in v.children do c.children[i] = clone_node(child)
		return c

	case ^Rect:
		c := new(Rect)
		c^ = v^
		c.base = clone_base(v.base)
		c.paint = clone_paint(v.paint)
		return c

	case ^Text:
		c := new(Text)
		c^ = v^
		c.base = clone_base(v.base)
		c.spans = slice.clone_to_dynamic(v.spans[:])
		return c

	case ^Image:
		c := new(Image)
		c^ = v^
		c.base = clone_base(v.base)
		c.paint = clone_paint(v.paint)
		return c

	case ^SVG:
		c := new(SVG)
		c^ = v^
		c.base = clone_base(v.base)
		return c

	case ^Instance:
		c := new(Instance)
		c^ = v^
		c.base = clone_base(v.base)
		c.props = clone_map(v.props)
		c.css = clone_map(v.css)
		c.children = make([dynamic]Node, len(v.children))
		for child, i in v.children do c.children[i] = clone_node(child)
		return c
	}
	panic("design: unknown node")
}

// Go shared the base's slices and maps between clones and never wrote through them; Odin's
// dynamic arrays append in place, so clones get their own.
clone_base :: proc(b: Base) -> Base {
	b := b
	b.transforms = slice.clone_to_dynamic(b.transforms[:])
	return b
}

clone_changes :: proc(changes: map[string]Change) -> map[string]Change {
	if changes == nil do return nil

	out := make(map[string]Change)
	for id, change in changes {
		change := change
		change.css = clone_map(change.css)
		change.props = clone_map(change.props)
		change.children = slice.clone_to_dynamic(change.children[:])
		out[id] = change
	}

	return out
}

clone_states :: proc(states: []State) -> [dynamic]State {
	out: [dynamic]State
	for s in states do append(&out, State{s.name, clone_changes(s.changes)})
	return out
}

clone_paint :: proc(p: Paint) -> Paint {
	p := p
	p.shadows = slice.clone_to_dynamic(p.shadows[:])

	if gradient, ok := p.fill.(Linear_Gradient); ok {
		gradient.stops = slice.clone_to_dynamic(gradient.stops[:])
		p.fill = gradient
	}

	return p
}

clone_document :: proc(doc: Document) -> Document {
	root, _ := clone_node(doc.root).(^Box)
	out := doc
	out.root = root
	out.states = clone_states(doc.states[:])
	return out
}

insert_at :: proc(children: ^[dynamic]Node, index: int, nodes: ..Node) {
	index := min(max(index, 0), len(children))
	inject_at(children, index, ..nodes)
}

// Warning is input that was not converted exactly, with what an agent needs to fix it.
Warning :: struct {
	// element describes where it happened: the tag with its id or name, or a node id.
	element:    string,
	property:   string,
	value:      string,
	problem:    string,
	suggestion: string,
	// more counts other elements with the same problem, reported once.
	more:       int,
}

warning_string :: proc(w: Warning) -> string {
	s := strings.builder_make()
	strings.write_string(&s, w.element)

	if w.property != "" {
		fmt.sbprintf(&s, " %s", w.property)
		if w.value != "" do fmt.sbprintf(&s, ": %s", w.value)
	}

	fmt.sbprintf(&s, " — %s", w.problem)
	if w.suggestion != "" do fmt.sbprintf(&s, "; %s", w.suggestion)

	if w.more == 1 {
		strings.write_string(&s, " (also on 1 more element)")
	} else if w.more > 1 {
		fmt.sbprintf(&s, " (also on %d more elements)", w.more)
	}

	return strings.to_string(s)
}

rejected :: proc(ws: []Warning) -> string {
	if len(ws) == 0 do return ""
	s := strings.builder_make()
	if len(ws) == 1 {
		strings.write_string(&s, "rejected, nothing was written: 1 problem. Fix it and write again:")
	} else {
		fmt.sbprintf(&s, "rejected, nothing was written: %d problems. Fix them and write again:", len(ws))
	}
	for w in ws do fmt.sbprintf(&s, "\n  %s", warning_string(w))
	return strings.to_string(s)
}

Warnings :: struct {
	list:    [dynamic]Warning,
	index:   map[string]int,
	dropped: int,
}

warnings_add :: proc(ws: ^Warnings, w: Warning) {
	if ws.index == nil do ws.index = make(map[string]int)

	key := strings.concatenate({w.property, "\x00", w.value, "\x00", w.problem})

	if i, ok := ws.index[key]; ok {
		if ws.list[i].element != w.element do ws.list[i].more += 1
		return
	}

	if len(ws.list) >= MAX_WARNINGS {
		ws.dropped += 1
		return
	}

	ws.index[key] = len(ws.list)
	append(&ws.list, w)
}

warnings_result :: proc(ws: ^Warnings) -> [dynamic]Warning {
	if ws.dropped == 0 do return ws.list
	append(&ws.list, Warning{element = "html", problem = fmt.aprintf("%d more warnings were left out", ws.dropped)})
	return ws.list
}

// Scope reports warnings about one element or node.
Scope :: struct {
	ws:      ^Warnings,
	element: string,
	// node is described as the element when a warning needs it.
	node:    ^Html_Node,
}

warn :: proc(s: Scope, property, value, problem, suggestion: string) {
	if is_discard(s) do return
	element := s.element
	if element == "" && s.node != nil do element = describe_node(s.node)
	warnings_add(
		s.ws,
		Warning{element = element, property = property, value = value, problem = problem, suggestion = suggestion},
	)
}
