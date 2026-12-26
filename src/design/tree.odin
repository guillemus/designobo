package design

import "core:fmt"
import "core:slice"
import "core:strings"

// Node ids are "<frame file id>-<n>", so an id alone locates its frame.

node_id :: proc(file_id: i64, node_number: int) -> string {
	file_text := fmt.aprintf("%d", file_id)
	number_text := fmt.aprintf("%d", node_number)
	return strings.concatenate({file_text, "-", number_text})
}

root_id :: proc(file_id: i64) -> string {
	return node_id(file_id, 0)
}

parse_node_id :: proc(id: string) -> (file_id: i64, node_number: int, err: string) {
	invalid_id :: proc(id: string) -> (i64, int, string) {
		return 0, 0, fmt.aprintf("%s %q: node ids look like 12-3", ERR_INVALID_NODE_ID, id)
	}

	head, inner_part, has_inner := cut(id, ".")
	if has_inner {
		if inner_part == "" do return invalid_id(id)

		for c in inner_part {
			is_letter := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
			is_digit := c >= '0' && c <= '9'
			is_symbol := c == '-' || c == '_' || c == '.'
			if !is_letter && !is_digit && !is_symbol {
				return invalid_id(id)
			}
		}
	}

	file_text, number_text, ok := cut(head, "-")
	if !ok do return invalid_id(id)

	parsed_file_id, file_ok := id_number(file_text)
	if !file_ok || parsed_file_id == 0 do return invalid_id(id)

	parsed_number, number_ok := id_number(number_text)
	if !number_ok do return invalid_id(id)

	return parsed_file_id, int(parsed_number), ""
}

// id_number reads a number written the one way ids are: digits, with no zeros in front.
@(private = "file")
id_number :: proc(text: string) -> (i64, bool) {
	MAX_DIGITS :: 19

	if text == "" || len(text) > MAX_DIGITS || (text[0] == '0' && len(text) > 1) do return 0, false

	number: u64
	for i in 0 ..< len(text) {
		if text[i] < '0' || text[i] > '9' do return 0, false

		number = number * 10 + u64(text[i] - '0')
	}

	return i64(number), number <= u64(max(i64))
}

// id_in_file is a node id with another frame file's id, its number and inner part kept.
id_in_file :: proc(id: string, file_id: i64) -> string {
	if _, _, err := parse_node_id(id); err != "" {
		return id
	}

	_, rest, _ := cut(id, "-")
	return fmt.aprintf("%d-%s", file_id, rest)
}

// file_id_of returns the id of the frame file a node id belongs to, derived ids included.
file_id_of :: proc(node_id: string) -> (i64, string) {
	own, _, _ := cut(strings.trim_space(node_id), "/")
	file_id, _, err := parse_node_id(own)
	if err != "" {
		return 0, fmt.aprintf("%s %q: node ids look like 12-3", ERR_INVALID_NODE_ID, node_id)
	}

	return file_id, ""
}

// A layer of an expanded instance has a derived id: the instance's id, then the layer's id in its
// component, such as 12-7/40-3. Derived ids are only in what is drawn, never stored.

derived_id :: proc(instance_id, inner: string) -> string {
	return strings.concatenate({instance_id, "/", inner})
}

// parse_layer_id checks a node id or a derived one.
parse_layer_id :: proc(id: string) -> string {
	for part in strings.split(id, "/") {
		if _, _, err := parse_node_id(part); err != "" {
			return fmt.aprintf("%s %q: node ids look like 12-3", ERR_INVALID_NODE_ID, id)
		}
	}

	return ""
}

doc_file_id :: proc(doc: Document) -> i64 {
	file_id, _ := file_id_of(doc.root.id)
	return file_id
}

alloc_id :: proc(doc: ^Document) -> string {
	id := node_id(doc_file_id(doc^), doc.next_id)
	doc.next_id += 1
	return id
}

base_of :: proc(node: Node) -> ^Base {
	switch variant in node {
	case ^Box:
		return &variant.base
	case ^Rect:
		return &variant.base
	case ^Text:
		return &variant.base
	case ^Image:
		return &variant.base
	case ^SVG:
		return &variant.base
	case ^Instance:
		return &variant.base
	}
	panic("design: unknown node")
}

type_of :: proc(node: Node) -> string {
	switch variant in node {
	case ^Box:
		return "box"
	case ^Rect:
		return "rect"
	case ^Text:
		return "text"
	case ^Image:
		if variant.video != "" do return "video"

		return "image"
	case ^SVG:
		return "svg"
	case ^Instance:
		return "instance"
	}
	panic("design: unknown node")
}

children_of :: proc(node: Node) -> []Node {
	#partial switch variant in node {
	case ^Box:
		return variant.children[:]
	case ^Instance:
		return variant.children[:]
	case ^Text:
		return variant.children[:]
	}
	return nil
}

// walk visits node and its descendants depth first; returning false skips a node's children.
walk :: proc(
	node: Node,
	data: rawptr,
	visit: proc(n: Node, depth: int, data: rawptr) -> bool,
	depth := 0,
) {
	if !visit(node, depth, data) do return

	for child in children_of(node) {
		walk(child, data, visit, depth + 1)
	}
}

Visited :: struct {
	node:  Node,
	depth: int,
}

// all_nodes lists node and its descendants depth first, for walks that visit every node.
all_nodes :: proc(node: Node) -> [dynamic]Visited {
	out: [dynamic]Visited

	collect :: proc(out: ^[dynamic]Visited, node: Node, depth: int) {
		append(out, Visited{node, depth})
		for child in children_of(node) {
			collect(out, child, depth + 1)
		}
	}

	collect(&out, node, 0)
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
	// text is the text that holds an atomic inline; parent and index are then the text's.
	text:   ^Text,
}

located_is_root :: proc(located: ^Located) -> bool {
	return located.parent == nil && located.holder == nil
}

// Tree indexes a document for one operation.
Tree :: struct {
	doc:   ^Document,
	nodes: map[string]^Located,
}

index_tree :: proc(doc: ^Document) -> ^Tree {
	tree := new(Tree)
	tree.doc = doc
	tree.nodes = make(map[string]^Located)

	index_node :: proc(
		tree: ^Tree,
		node: Node,
		parent: ^Box,
		holder: ^Instance,
		index: int,
		path: []^Box,
		text: ^Text = nil,
	) {
		located := new(Located)
		located^ = Located {
			node   = node,
			parent = parent,
			index  = index,
			path   = path,
			holder = holder,
			text   = text,
		}
		tree.nodes[base_of(node).id] = located

		#partial switch variant in node {
		case ^Box:
			child_path := make([]^Box, len(path) + 1)
			copy(child_path, path)
			child_path[len(path)] = variant
			for child, i in variant.children {
				index_node(tree, child, variant, nil, i, child_path)
			}
		case ^Instance:
			for child, i in variant.children {
				index_node(tree, child, nil, variant, i, path)
			}
		case ^Text:
			for child in variant.children {
				index_node(tree, child, parent, holder, index, path, variant)
			}
		}
	}

	index_node(tree, doc.root, nil, nil, 0, nil)
	return tree
}

find_node :: proc(node: Node, id: string) -> Node {
	if node == nil do return nil

	if base_of(node).id == id {
		return node
	}

	#partial switch variant in node {
	case ^Box:
		for child in variant.children {
			if found := find_node(child, id); found != nil {
				return found
			}
		}
	case ^Instance:
		for child in variant.children {
			if found := find_node(child, id); found != nil {
				return found
			}
		}
	case ^Text:
		for child in variant.children {
			if found := find_node(child, id); found != nil {
				return found
			}
		}
	}

	return nil
}

tree_find :: proc(tree: ^Tree, id: string) -> (^Located, string) {
	file_id, err := file_id_of(id)
	if err != "" do return nil, err

	own_file_id := doc_file_id(tree.doc^)
	if file_id != own_file_id {
		return nil, fmt.aprintf(
			"%s: %s belongs to frame %d, not to frame %d",
			ERR_UNKNOWN_NODE,
			id,
			file_id,
			own_file_id,
		)
	}

	found, ok := tree.nodes[id]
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

tree_box :: proc(tree: ^Tree, id: string) -> (^Box, ^Located, string) {
	found, err := tree_find(tree, id)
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

count_nodes :: proc(node: Node) -> int {
	total := 1
	for child in children_of(node) {
		total += count_nodes(child)
	}
	return total
}

subtree_depth :: proc(node: Node) -> int {
	deepest := 0
	for child in children_of(node) {
		deepest = max(deepest, subtree_depth(child) + 1)
	}
	return deepest
}

clone_node :: proc(node: Node) -> Node {
	switch source in node {
	case ^Box:
		clone := new(Box)
		clone^ = source^
		clone.paint = clone_paint(source.paint)
		clone.base = clone_base(source.base)
		clone.grid.columns = slice.clone_to_dynamic(source.grid.columns[:])
		clone.grid.rows = slice.clone_to_dynamic(source.grid.rows[:])
		clone.grid.auto_rows = slice.clone_to_dynamic(source.grid.auto_rows[:])
		clone.grid.auto_columns = slice.clone_to_dynamic(source.grid.auto_columns[:])
		if source.control != nil do clone.control = new_clone(source.control^)
		clone.children = make([dynamic]Node, len(source.children))
		for child, i in source.children {
			clone.children[i] = clone_node(child)
		}
		return clone

	case ^Rect:
		clone := new(Rect)
		clone^ = source^
		clone.base = clone_base(source.base)
		clone.paint = clone_paint(source.paint)
		return clone

	case ^Text:
		clone := new(Text)
		clone^ = source^
		clone.base = clone_base(source.base)
		clone.spans = slice.clone_to_dynamic(source.spans[:])
		clone.boxes = slice.clone_to_dynamic(source.boxes[:])
		for &span_box in clone.boxes do span_box.paint = clone_paint(span_box.paint)
		clone.children = make([dynamic]Node, len(source.children))
		for child, i in source.children {
			clone.children[i] = clone_node(child)
		}
		return clone

	case ^Image:
		clone := new(Image)
		clone^ = source^
		clone.base = clone_base(source.base)
		clone.paint = clone_paint(source.paint)
		return clone

	case ^SVG:
		clone := new(SVG)
		clone^ = source^
		clone.base = clone_base(source.base)
		return clone

	case ^Instance:
		clone := new(Instance)
		clone^ = source^
		clone.base = clone_base(source.base)
		clone.props = clone_map(source.props)
		clone.css = clone_map(source.css)
		clone.children = make([dynamic]Node, len(source.children))
		for child, i in source.children {
			clone.children[i] = clone_node(child)
		}
		return clone
	}
	panic("design: unknown node")
}

// Go shared the base's slices and maps between clones and never wrote through them; Odin's
// dynamic arrays append in place, so clones get their own.
clone_base :: proc(base: Base) -> Base {
	base := base
	base.transforms = slice.clone_to_dynamic(base.transforms[:])
	base.switches = slice.clone_to_dynamic(base.switches[:])
	base.in_slots = slice.clone_to_dynamic(base.in_slots[:])
	base.effects = clone_effects(base.effects)
	if base.marker != nil {
		marker := new(Marker)
		marker^ = base.marker^
		base.marker = marker
	}
	return base
}

clone_paint :: proc(paint: Paint) -> Paint {
	paint := paint
	paint.shadows = slice.clone_to_dynamic(paint.shadows[:])

	paint.fill = clone_fill(paint.fill)
	paint.layers = slice.clone_to_dynamic(paint.layers[:])
	for &layer in paint.layers do layer = clone_fill(layer)

	return paint
}

clone_fill :: proc(fill: Fill) -> Fill {
	if gradient, ok := fill.(Gradient); ok {
		gradient.stops = slice.clone_to_dynamic(gradient.stops[:])
		return gradient
	}

	return fill
}

clone_document :: proc(doc: Document) -> Document {
	root, _ := clone_node(doc.root).(^Box)
	out := doc
	out.root = root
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
	node_id:    string,
	property:   string,
	value:      string,
	problem:    string,
	suggestion: string,
	// more counts other elements with the same problem, reported once.
	more:       int,
}

warning_string :: proc(warning: Warning) -> string {
	builder := strings.builder_make()
	strings.write_string(&builder, warning.element)

	if warning.property != "" {
		fmt.sbprintf(&builder, " %s", warning.property)
		if warning.value != "" {
			fmt.sbprintf(&builder, ": %s", warning.value)
		}
	}

	fmt.sbprintf(&builder, " — %s", warning.problem)
	if warning.suggestion != "" {
		fmt.sbprintf(&builder, "; %s", warning.suggestion)
	}

	if warning.more == 1 {
		strings.write_string(&builder, " (also on 1 more element)")
	} else if warning.more > 1 {
		fmt.sbprintf(&builder, " (also on %d more elements)", warning.more)
	}

	return strings.to_string(builder)
}

problem_key :: proc(warning: Warning) -> string {
	place := warning.node_id
	if place == "" do place = warning.element

	return fmt.aprintf(
		"%s\x00%s\x00%s\x00%s\x00%d",
		place,
		warning.property,
		warning.value,
		warning.problem,
		warning.more,
	)
}

rejected :: proc(warnings: []Warning) -> string {
	if len(warnings) == 0 do return ""

	builder := strings.builder_make()
	if len(warnings) == 1 {
		strings.write_string(
			&builder,
			"rejected, nothing was written: 1 problem. Fix it and write again:",
		)
	} else {
		fmt.sbprintf(
			&builder,
			"rejected, nothing was written: %d problems. Fix them and write again:",
			len(warnings),
		)
	}

	for warning in warnings {
		fmt.sbprintf(&builder, "\n  %s", warning_string(warning))
	}

	return strings.to_string(builder)
}

Warnings :: struct {
	list:    [dynamic]Warning,
	index:   map[string]int,
	dropped: int,
}

// new_warnings collects warnings, or nothing on a thread that only draws.
new_warnings :: proc() -> ^Warnings {
	if drawing_only() do return &DISCARD_WARNINGS

	return new(Warnings)
}

warnings_add :: proc(warnings: ^Warnings, warning: Warning) {
	if warnings.index == nil {
		warnings.index = make(map[string]int)
	}

	key := strings.concatenate({warning.property, "\x00", warning.value, "\x00", warning.problem})

	if existing_idx, ok := warnings.index[key]; ok {
		existing := &warnings.list[existing_idx]
		if existing.element != warning.element {
			existing.more += 1
		}
		return
	}

	if len(warnings.list) >= MAX_WARNINGS {
		warnings.dropped += 1
		return
	}

	warnings.index[key] = len(warnings.list)
	append(&warnings.list, warning)
}

warnings_result :: proc(warnings: ^Warnings) -> [dynamic]Warning {
	if warnings.dropped == 0 do return warnings.list

	dropped_note := Warning {
		element = "html",
		problem = fmt.aprintf("%d more warnings were left out", warnings.dropped),
	}
	append(&warnings.list, dropped_note)
	return warnings.list
}

// Scope reports warnings about one element or node.
Scope :: struct {
	warnings: ^Warnings,
	element:  string,
	node_id:  string,
	// node is described as the element when a warning needs it.
	node:     ^Html_Node,
}

warn :: proc(scope: Scope, property, value, problem, suggestion: string) {
	if is_discard(scope) do return

	element := scope.element
	if element == "" && scope.node != nil {
		element = describe_node(scope.node)
	}

	node_id := scope.node_id
	if node_id == "" && scope.node != nil {
		node_id, _ = html_attr(scope.node, "id")
	}

	warning := Warning {
		element    = element,
		node_id    = node_id,
		property   = property,
		value      = value,
		problem    = problem,
		suggestion = suggestion,
	}
	warnings_add(scope.warnings, warning)
}
