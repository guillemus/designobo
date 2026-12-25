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
	// instance describes an instance's component and props.
	instance:       string,
	// marks are the layer's component marks, such as prop label.
	marks:          [dynamic]string,
}

// tree_summary describes a subtree to depth levels below the node (0 is the node alone).
// Instances are listed expanded, their layers with derived ids. Hidden layers are listed, marked.
tree_summary :: proc(
	doc: Document,
	node_id: string,
	depth: int,
	lib: ^Library,
) -> (
	Summary,
	string,
) {
	instances_by_id := make(map[string]^Instance)
	for visited in all_nodes(doc.root) {
		if instance, ok := visited.node.(^Instance); ok {
			instances_by_id[instance.id] = instance
		}
	}

	expanded := doc
	if len(instances_by_id) > 0 {
		expander := Expander {
			lib = lib,
		}
		root := expander_frame(&expander, doc, {doc_file_id(doc)}, 0)
		expanded = Document {
			root    = root,
			next_id = doc.next_id,
		}
	}

	tree := index_tree(&expanded)
	found, err := tree_find(tree, node_id)
	if err != "" do return {}, err

	Annotate :: struct {
		instances_by_id: map[string]^Instance,
		lib:             ^Library,
	}
	annotation := Annotate{instances_by_id, lib}

	annotate_instance :: proc(summary: ^Summary, data: rawptr) {
		annotation := (^Annotate)(data)
		if instance, ok := annotation.instances_by_id[summary.id]; ok {
			summary.type = "instance"
			summary.instance = describe(instance, annotation.lib)
		}
	}

	summary_depth := min(max(depth, 0), MAX_TREE_DEPTH)
	summary := summarize(found.node, summary_depth, &annotation, annotate_instance)

	return summary, ""
}

summarize :: proc(
	node: Node,
	depth: int,
	data: rawptr,
	annotate: proc(summary: ^Summary, data: rawptr),
) -> Summary {
	TEXT_PREVIEW_LENGTH :: 40

	base := base_of(node)
	summary := Summary {
		id   = base.id,
		name = base.name,
		type = type_of(node),
	}
	if base.prop != "" {
		append(&summary.marks, strings.concatenate({"prop ", base.prop}))
	}

	if box, ok := node.(^Box); ok {
		if slot_name, has_slot := box.slot.?; has_slot {
			slot_mark := strings.concatenate({"slot ", slot_name})
			append(&summary.marks, strings.trim_space(slot_mark))
		}
	}

	if base.hidden {
		append(&summary.marks, "hidden")
	}
	if base.to != "" {
		append(&summary.marks, strings.concatenate({"to ", base.to}))
	}
	if annotate != nil {
		annotate(&summary, data)
	}
	if base.w.mode == .Fixed {
		summary.w = base.w.px
	}
	if base.h.mode == .Fixed {
		summary.h = base.h.px
	}
	if text_node, ok := node.(^Text); ok {
		summary.text = preview(plain_text(text_node), TEXT_PREVIEW_LENGTH)
	}

	children := children_of(node)
	summary.child_count = len(children)
	if depth == 0 do return summary

	for child in children {
		append(&summary.children, summarize(child, depth - 1, data, annotate))
	}

	return summary
}

// summary_string is the summary as indented lines, one node each.
summary_string :: proc(summary: Summary) -> string {
	write_summary :: proc(out: ^strings.Builder, summary: Summary, indent: int) {
		fmt.sbprintf(
			out,
			"%s%s %s %q",
			strings.repeat("  ", indent),
			summary.type,
			summary.id,
			summary.name,
		)

		if summary.w != nil || summary.h != nil {
			size := strings.concatenate(
				{" ", summary_size(summary.w), "×", summary_size(summary.h)},
			)
			strings.write_string(out, size)
		}
		if summary.text != "" && summary.text != summary.name {
			fmt.sbprintf(out, " %q", summary.text)
		}
		if summary.instance != "" {
			strings.write_string(out, strings.concatenate({" → ", summary.instance}))
		}
		if len(summary.marks) > 0 {
			marks := strings.join(summary.marks[:], ", ")
			strings.write_string(out, strings.concatenate({" [", marks, "]"}))
		}

		children_listed := len(summary.children) > 0
		if summary.child_count == 1 && !children_listed {
			strings.write_string(out, " (1 child)")
		} else if summary.child_count > 1 && !children_listed {
			fmt.sbprintf(out, " (%d children)", summary.child_count)
		}

		strings.write_string(out, "\n")
		for child in summary.children {
			write_summary(out, child, indent + 1)
		}
	}

	out := strings.builder_make()
	write_summary(&out, summary, 0)

	return strings.to_string(out)
}

summary_size :: proc(size: Maybe(f64)) -> string {
	if px, ok := size.?; ok {
		return css_format_number(px)
	}

	return "?"
}

Node_Ref :: struct {
	id, name, type: string,
}

ref_of :: proc(node: Node) -> Node_Ref {
	base := base_of(node)
	return Node_Ref{base.id, base.name, type_of(node)}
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
	tree := index_tree(&doc)
	found, err := tree_find(tree, node_id)
	if err != "" do return {}, err

	location := Location {
		node  = found.node,
		index = found.index,
	}

	for ancestor in found.path {
		append(&location.ancestors, ref_of(ancestor))
	}

	return location, ""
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

	for visited in all_nodes(doc.root) {
		text_node := visited.node.(^Text) or_continue

		base := Font_Face{text_node.font_family, text_node.font_weight, text_node.italic}
		if len(text_node.spans) == 0 do seen[base] = true

		for span in text_node.spans {
			face := base
			if family, ok := span.font_family.?; ok do face.family = family
			if weight, ok := span.font_weight.?; ok do face.weight = weight
			if italic, ok := span.italic.?; ok do face.italic = italic
			seen[face] = true
		}
	}

	faces := make([dynamic]Font_Face, 0, len(seen))
	for face in seen {
		append(&faces, face)
	}

	slice.sort_by(faces[:], proc(a, b: Font_Face) -> bool {
		if a.family != b.family {
			return a.family < b.family
		}
		if a.weight != b.weight {
			return a.weight < b.weight
		}

		return !a.italic && b.italic
	})

	return faces
}

// image_urls lists the images a document paints, in document order.
image_urls :: proc(doc: Document) -> [dynamic]string {
	urls: [dynamic]string

	add_url :: proc(urls: ^[dynamic]string, url: string) {
		if url != "" && !slice.contains(urls[:], url) {
			append(urls, url)
		}
	}

	add_paint_urls :: proc(urls: ^[dynamic]string, paint: Paint) {
		if image, ok := paint.fill.(Image_Fill); ok {
			add_url(urls, image.src)
		}
		for layer in paint.layers {
			if image, ok := layer.(Image_Fill); ok {
				add_url(urls, image.src)
			}
		}
	}

	for visited in all_nodes(doc.root) {
		paint: ^Paint
		#partial switch node in visited.node {
		case ^Image:
			add_url(&urls, node.src)
		case ^Box:
			paint = &node.paint
		case ^Rect:
			paint = &node.paint
		case ^Text:
			for span_box in node.boxes do add_paint_urls(&urls, span_box.paint)
		}

		if paint != nil do add_paint_urls(&urls, paint^)
	}

	return urls
}
