package design

import "core:fmt"
import "core:slice"
import "core:strings"

// Summary is a node in a tree summary. Sizes are present only when they are fixed px: nothing
// here runs layout.
Summary :: struct {
	id, name, type: string,
	// text previews a text node's content.
	text:           string,
	w, h:           Maybe(f64),
	children:       [dynamic]Summary,
	// child_count is the number of children, listed or not.
	child_count:    int,
	// instance describes an instance's component, state and props.
	instance:       string,
	// marks are the layer's component marks, such as prop label.
	marks:          [dynamic]string,
}

// tree_summary describes a subtree to depth levels below the node (0 is the node alone).
// Instances are listed expanded, their layers with derived ids, in the state node_id names
// (12-4@loading): the ids it lists are in that state too. Hidden layers are listed, marked.
tree_summary :: proc(doc: Document, node_id: string, depth: int, lib: ^Library) -> (Summary, string) {
	node_id, state := split_state_id(node_id)
	if state != "" {
		if _, ok := state_named(doc, state); !ok do return {}, unknown_frame_state(doc, state)
	}
	// Instances are described with the state and props the state gives them, as it draws them.
	settings := make(map[string]Change)
	picks := fields(state)
	for s in doc.states {
		if contains_string(picks[:], s.name) {
			for id, change in settings_of(s.changes) do settings[id] = merge_change(settings[id], change)
		}
	}
	insts := make(map[string]^Instance)
	for v in all_nodes(doc.root) {
		if inst, ok := v.node.(^Instance); ok {
			settled := clone_node(inst).(^Instance)
			settle(settled, settings)
			insts[inst.id] = settled
		}
	}

	expanded := doc
	if len(insts) > 0 || state != "" {
		e := Expander {
			lib   = lib,
			theme = doc.theme,
		}
		root, _ := expander_frame(&e, doc, state, {doc_file_id(doc)}, 0, nil)
		expanded = Document {
			root      = root,
			next_id   = doc.next_id,
			theme     = doc.theme,
			root_text = doc.root_text,
		}
	}
	t := index_tree(&expanded)
	found, err := tree_find(t, node_id)
	if err != "" do return {}, err
	Annotate :: struct {
		insts: map[string]^Instance,
		lib:   ^Library,
	}
	ann := Annotate{insts, lib}
	summary := summarize(found.node, min(max(depth, 0), MAX_TREE_DEPTH), &ann, proc(s: ^Summary, data: rawptr) {
		a := (^Annotate)(data)
		if inst, ok := a.insts[s.id]; ok {
			s.type = "instance"
			s.instance = describe(inst, a.lib)
		}
	})
	if state != "" do summary_in_state(&summary, state)
	return summary, ""
}

summary_in_state :: proc(s: ^Summary, state: string) {
	s.id = state_id(s.id, state)
	for &c in s.children do summary_in_state(&c, state)
}

summarize :: proc(n: Node, depth: int, data: rawptr, annotate: proc(s: ^Summary, data: rawptr)) -> Summary {
	b := base_of(n)
	s := Summary {
		id   = b.id,
		name = b.name,
		type = type_of(n),
	}
	if b.prop != "" {
		mark := concat("prop ", b.prop)
		if b.control.type != "" do mark = concat(mark, " (", b.control.type, ")")
		append(&s.marks, mark)
	}
	if box, ok := n.(^Box); ok {
		if name, has := box.slot.?; has do append(&s.marks, trim_space(concat("slot ", name)))
	}
	if b.hidden do append(&s.marks, "hidden")
	if b.to != "" do append(&s.marks, concat("to ", b.to))
	if annotate != nil do annotate(&s, data)
	if b.w.mode == .Fixed do s.w = b.w.px
	if b.h.mode == .Fixed do s.h = b.h.px
	if t, ok := n.(^Text); ok do s.text = preview(plain_text(t), 40)

	children := children_of(n)
	s.child_count = len(children)
	if depth == 0 do return s
	for child in children do append(&s.children, summarize(child, depth - 1, data, annotate))
	return s
}

// summary_string is the summary as indented lines, one node each.
summary_string :: proc(s: Summary) -> string {
	rec :: proc(out: ^strings.Builder, s: Summary, indent: int) {
		fmt.sbprintf(out, "%s%s %s %s", repeat("  ", indent), s.type, s.id, quote(s.name))
		if s.w != nil || s.h != nil do strings.write_string(out, concat(" ", summary_size(s.w), "×", summary_size(s.h)))
		if s.text != "" && s.text != s.name do strings.write_string(out, concat(" ", quote(s.text)))
		if s.instance != "" do strings.write_string(out, concat(" → ", s.instance))
		if len(s.marks) > 0 do strings.write_string(out, concat(" [", strings.join(s.marks[:], ", "), "]"))
		if s.child_count == 1 && len(s.children) == 0 {
			strings.write_string(out, " (1 child)")
		} else if s.child_count > 1 && len(s.children) == 0 {
			fmt.sbprintf(out, " (%d children)", s.child_count)
		}
		strings.write_string(out, "\n")
		for child in s.children do rec(out, child, indent + 1)
	}
	out := strings.builder_make()
	rec(&out, s, 0)
	return strings.to_string(out)
}

summary_size :: proc(v: Maybe(f64)) -> string {
	if x, ok := v.?; ok do return format_number(x)
	return "?"
}

Node_Ref :: struct {
	id, name, type: string,
}

ref_of :: proc(n: Node) -> Node_Ref {
	b := base_of(n)
	return Node_Ref{b.id, b.name, type_of(n)}
}

// Location is a node and where it sits in its frame.
Location :: struct {
	node:      Node,
	// ancestors run from the frame root to the parent; empty for the root.
	ancestors: [dynamic]Node_Ref,
	index:     int,
}

locate :: proc(doc: Document, node_id: string) -> (Location, string) {
	doc := doc
	t := index_tree(&doc)
	found, err := tree_find(t, node_id)
	if err != "" do return {}, err
	loc := Location {
		node  = found.node,
		index = found.index,
	}
	for ancestor in found.path do append(&loc.ancestors, ref_of(ancestor))
	return loc, ""
}

// Font_Face is a font the renderer loads.
Font_Face :: struct {
	family: string,
	weight: int,
	italic: bool,
}

// fonts lists the faces a document's text uses, sorted.
fonts :: proc(doc: Document) -> [dynamic]Font_Face {
	seen := make(map[Font_Face]bool)
	for v in all_nodes(doc.root) {
		t, ok := v.node.(^Text)
		if !ok do continue
		base := Font_Face{t.font_family, t.font_weight, t.italic}
		if len(t.spans) == 0 do seen[base] = true
		for span in t.spans {
			face := base
			face.family = get2(span.font_family, face.family)
			face.weight = get2(span.font_weight, face.weight)
			face.italic = get2(span.italic, face.italic)
			seen[face] = true
		}
	}
	faces := make([dynamic]Font_Face, 0, len(seen))
	for face in seen do append(&faces, face)
	slice.sort_by(faces[:], proc(a, b: Font_Face) -> bool {
		if a.family != b.family do return a.family < b.family
		if a.weight != b.weight do return a.weight < b.weight
		return !a.italic && b.italic
	})
	return faces
}

// image_urls lists the images a document paints, in document order.
image_urls :: proc(doc: Document) -> [dynamic]string {
	urls: [dynamic]string
	add :: proc(urls: ^[dynamic]string, url: string) {
		if url != "" && !contains_string(urls[:], url) do append(urls, url)
	}
	for v in all_nodes(doc.root) {
		fill: Fill
		#partial switch n in v.node {
		case ^Image:
			add(&urls, n.src)
		case ^Box:
			fill = n.fill
		case ^Rect:
			fill = n.fill
		}
		if image, ok := fill.(Image_Fill); ok do add(&urls, image.src)
	}
	return urls
}

// Styled is a node with the inline CSS get_html writes for it, which update_styles reads back
// the same way, so an editor can show and change a node in the same terms.
Styled :: struct {
	node:          Node,
	css:           map[string]string,
	// parent_layout is .None for the frame root.
	parent_layout: Layout,
	// ancestors run from the frame root to the parent.
	ancestors:     [dynamic]string,
}

styled_node :: proc(doc: Document, node_id: string) -> (Styled, string) {
	doc := doc
	t := index_tree(&doc)
	found, err := tree_find(t, node_id)
	if err != "" do return {}, err
	ctx := tree_parent_ctx(t, found)
	css := make(map[string]string)
	for d in css_of(found.node, ctx) do css[d.prop] = d.value
	styled := Styled {
		node          = found.node,
		css           = css,
		parent_layout = ctx.layout,
	}
	for ancestor in found.path do append(&styled.ancestors, ancestor.id)
	return styled, ""
}
