package design

import "core:fmt"
import "core:strings"

// write_html is get_html; pinned writes instances by their component's id as well as its tag,
// as a stored frame keeps them, so renaming frames leaves it readable.
write_html :: proc(
	doc: Document,
	node_id: string,
	library: ^Library,
	pinned: bool,
) -> (
	string,
	string,
) {
	doc := doc
	tree := index_tree(&doc)
	found, err := tree_find(tree, node_id)
	if err != "" do return "", err

	if doc.source != "" {
		if element, element_err := element_of(tree, found); element_err == "" {
			source_range := base_of(element.node).at
			return doc.source[source_range.start:source_range.end], ""
		}
	}

	writer := Html_Writer {
		builder = strings.builder_make(),
		lib     = library,
		doc     = doc,
		pinned  = pinned,
	}

	parent := tree_parent_context(tree, found)
	writer_node(&writer, found.node, parent, 0, "")
	return strings.to_string(writer.builder), ""
}

Html_Writer :: struct {
	builder: strings.Builder,
	lib:     ^Library,
	doc:     Document,
	pinned:  bool,
}

is_caption :: proc(node: Node) -> bool {
	box, ok := node.(^Box)
	return ok && box.table == .Caption
}

// box_tag is the element a box is written as: a list item's <li>, a list of them <ul> or <ol>,
// so that nested lists parse back as they were.
box_tag :: proc(box: ^Box) -> string {
	switch box.table {
	case .Table:
		return "table"
	case .Row:
		return "tr"
	case .Cell:
		return "th" if box.cell.header else "td"
	case .Caption:
		return "caption"
	case .None:
	}

	if box.marker != nil do return "li"

	tag := "div"
	for child in box.children {
		marker := base_of(child).marker
		if marker == nil do continue

		if !marker_symbol(marker.kind) do return "ol"
		tag = "ul"
	}

	return tag
}

// block_item is a list item box laid out as a block, which CSS can write as a list item; any
// other layout needs a display that ends it.
block_item :: proc(box: ^Box) -> bool {
	return(
		box.layout == .Column &&
		!box.wrap &&
		!box.reversed &&
		box.gap == 0 &&
		box.align == .Stretch &&
		box.justify == .Start \
	)
}

// writer_node writes node; extra are attributes its parent gives it, such as the slot it fills.
writer_node :: proc(
	writer: ^Html_Writer,
	node: Node,
	parent: Parent_Context,
	indent: int,
	extra: string,
) {
	builder := &writer.builder
	base := base_of(node)
	indentation := strings.repeat("  ", indent)
	strings.write_string(builder, indentation)

	if instance, ok := node.(^Instance); ok {
		writer_instance(writer, instance, parent, indent, extra)
		return
	}

	escaped_id := escape_attr(base.id)
	escaped_name := escape_attr(base.name)
	marks := mark_attrs(node)
	attrs := strings.concatenate(
		{` id="`, escaped_id, `" data-name="`, escaped_name, `"`, extra, marks},
	)
	decls := css_of(node, parent)

	if control_box, ok := node.(^Box); ok && control_box.control != nil {
		writer_control(
			writer,
			control_box,
			attrs,
			control_export_decls(control_box, decls[:], parent)[:],
			parent,
			indent,
		)
		return
	}

	if marker := base.marker; marker != nil && !marker_symbol(marker.kind) {
		attrs = fmt.aprintf(`%s value="%d"`, attrs, marker.number)
	}

	box, is_box := node.(^Box)
	if is_box && box == writer.doc.root {
		decls = hug_decls(decls[:], writer.doc)

		// The size the canvas card keeps while instances hug.
		if writer.doc.hug_w {
			width := css_format_number(box.w.px)
			attrs = strings.concatenate({attrs, ` data-width="`, width, `"`})
		}
		if writer.doc.hug_h {
			height := css_format_number(box.h.px)
			attrs = strings.concatenate({attrs, ` data-height="`, height, `"`})
		}
	}

	if box, ok := node.(^Box); ok && box.table == .Cell {
		if box.cell.col_span > 1 {
			attrs = fmt.aprintf(`%s colspan="%d"`, attrs, box.cell.col_span)
		}
		if box.cell.row_span > 1 {
			attrs = fmt.aprintf(`%s rowspan="%d"`, attrs, box.cell.row_span)
		}
	}

	if style := style_attr(decls[:]); style != "" {
		attrs = strings.concatenate({attrs, ` style="`, escape_attr(style), `"`})
	}

	switch layer in node {
	case ^Box:
		tag := box_tag(layer)
		if len(layer.children) == 0 {
			empty_div := strings.concatenate({"<", tag, attrs, "></", tag, ">\n"})
			strings.write_string(builder, empty_div)
			return
		}

		opening_tag := strings.concatenate({"<", tag, attrs, ">\n"})
		strings.write_string(builder, opening_tag)

		child_indent := indent + 1
		child_context := box_context(layer, parent)
		if layer.table != .Table {
			for child in layer.children {
				writer_node(writer, child, child_context, child_indent, "")
			}
		} else {
			for child in layer.children {
				if is_caption(child) do writer_node(writer, child, child_context, child_indent, "")
			}
			for col in layer.cols {
				width := ""
				if col.width > 0 do width = strings.concatenate({` style="width: `, css_px(col.width), `"`})
				if col.percent > 0 {
					width = strings.concatenate(
						{` style="width: `, css_format_number(col.percent), `%"`},
					)
				}
				col_tag := fmt.aprintf(
					`%s<col span="%d"%s>`,
					strings.repeat("  ", indent + 1),
					col.span,
					width,
				)
				strings.write_string(builder, col_tag)
				strings.write_string(builder, "\n")
			}

			// The HTML parser would add a tbody to a table's rows, so one is written.
			strings.write_string(
				builder,
				strings.concatenate({strings.repeat("  ", indent + 1), "<tbody>\n"}),
			)
			for child in layer.children {
				if !is_caption(child) do writer_node(writer, child, child_context, indent + 2, "")
			}
			strings.write_string(
				builder,
				strings.concatenate({strings.repeat("  ", indent + 1), "</tbody>\n"}),
			)
		}

		closing_tag := strings.concatenate({indentation, "</", tag, ">\n"})
		strings.write_string(builder, closing_tag)

	case ^Rect:
		strings.write_string(builder, strings.concatenate({"<hr", attrs, ">\n"}))

	case ^Text:
		// A <p> can't hold the boxes of its atomic inlines.
		tag := "li" if layer.marker != nil else "p" if len(layer.children) == 0 else "div"
		atoms := make([]string, len(layer.children))
		atom_context := atom_context(layer, parent)
		for child, i in layer.children {
			atom_writer := Html_Writer {
				builder = strings.builder_make(),
				lib     = writer.lib,
				doc     = writer.doc,
				pinned  = writer.pinned,
			}
			writer_node(&atom_writer, child, atom_context, 0, "")
			atoms[i] = strings.trim_right_space(strings.to_string(atom_writer.builder))
		}
		link := layer.link
		if layer.folded != nil && link == "" do link = layer.folded.span.link

		paragraph := strings.concatenate(
			{"<", tag, attrs, ">", rich_text(layer, atoms, link), "</", tag, ">\n"},
		)
		strings.write_string(builder, paragraph)

	case ^Image:
		image_tag := strings.concatenate({`<img src="`, escape_attr(layer.src), `"`, attrs, ">\n"})
		if layer.video != "" {
			poster := ""
			if !strings.has_prefix(layer.src, STILL_PREFIX) {
				poster = strings.concatenate({` poster="`, escape_attr(layer.src), `"`})
			}
			image_tag = strings.concatenate(
				{`<video src="`, escape_attr(layer.video), `"`, poster, attrs, "></video>\n"},
			)
		}
		strings.write_string(builder, image_tag)

	case ^SVG:
		markup :=
			cut_prefix(layer.markup, "<svg") or_else strings.concatenate(
				{">", layer.markup, "</svg>"},
			)

		strings.write_string(builder, strings.concatenate({"<svg", attrs, markup, "\n"}))

	case ^Instance:
	}
}

// hug_decls writes fit-content for the root sizes a frame's instances hug on.
hug_decls :: proc(decls: []Decl, doc: Document) -> [dynamic]Decl {
	hugged := make([dynamic]Decl, len(decls))
	copy(hugged[:], decls)

	for &decl in hugged {
		hugs_width := decl.prop == "width" && doc.hug_w
		hugs_height := decl.prop == "height" && doc.hug_h
		if hugs_width || hugs_height do decl.value = "fit-content"
	}

	return hugged
}

// mark_attrs are the component marks of a layer.
mark_attrs :: proc(node: Node) -> string {
	base := base_of(node)
	builder := strings.builder_make()

	if base.prop != "" {
		strings.write_string(
			&builder,
			strings.concatenate({` data-prop="`, escape_attr(base.prop), `"`}),
		)
	}

	if box, ok := node.(^Box); ok {
		slot_name, has_slot := box.slot.?
		if has_slot && slot_name == "" {
			strings.write_string(&builder, " data-slot")
		} else if has_slot {
			strings.write_string(
				&builder,
				strings.concatenate({` data-slot="`, escape_attr(slot_name), `"`}),
			)
		}
	}

	if text, ok := node.(^Text); ok && text.lists {
		strings.write_string(&builder, " data-lists")
	}

	if base.hidden do strings.write_string(&builder, " hidden")
	if base.to != "" {
		strings.write_string(
			&builder,
			strings.concatenate({` data-to="`, escape_attr(base.to), `"`}),
		)
	}

	return strings.to_string(builder)
}

// writer_instance writes an instance compactly: its component's tag, props and slot content.
writer_instance :: proc(
	writer: ^Html_Writer,
	instance: ^Instance,
	parent: Parent_Context,
	indent: int,
	extra: string,
) {
	builder := &writer.builder

	tag := "Component"
	component_id := root_id(instance.component)
	named_like_component := false
	if component, ok := instance_component(writer.lib, instance); ok {
		tag = component_tag(component.name)
		named_like_component = instance.name == component.name

		same_named := lib_named(writer.lib, component_key(component.name))
		if len(same_named) == 1 && !writer.pinned {
			component_id = ""
		}
	}

	attrs := strings.builder_make()
	strings.write_string(&attrs, strings.concatenate({` id="`, escape_attr(instance.id), `"`}))
	if !named_like_component {
		strings.write_string(
			&attrs,
			strings.concatenate({` data-name="`, escape_attr(instance.name), `"`}),
		)
	}

	strings.write_string(&attrs, extra)
	if component_id != "" {
		strings.write_string(&attrs, strings.concatenate({` of="`, component_id, `"`}))
	}

	for key in sorted_keys(instance.props) {
		escaped_value := escape_attr(instance.props[key])
		strings.write_string(&attrs, strings.concatenate({" ", key, `="`, escaped_value, `"`}))
	}

	strings.write_string(&attrs, mark_attrs(instance))
	instance_decls := css_of(instance, parent)
	if style := style_attr(instance_decls[:]); style != "" {
		strings.write_string(&attrs, strings.concatenate({` style="`, escape_attr(style), `"`}))
	}

	Content :: struct {
		node:   Node,
		parent: Parent_Context,
		slot:   string,
	}

	content: [dynamic]Content
	for child in instance.children {
		holder := child.(^Box) or_continue

		slot_name := holder.slot.? or_else ""
		slot_attr := ""
		if slot_name != "" {
			slot_attr = strings.concatenate({` slot="`, escape_attr(slot_name), `"`})
		}

		holder_context := box_context(holder, parent)
		for holder_child in holder.children {
			append(&content, Content{holder_child, holder_context, slot_attr})
		}
	}

	attrs_text := strings.to_string(attrs)
	if len(content) == 0 {
		strings.write_string(builder, strings.concatenate({"<", tag, attrs_text, "/>\n"}))
		return
	}

	strings.write_string(builder, strings.concatenate({"<", tag, attrs_text, ">\n"}))
	for item in content {
		writer_node(writer, item.node, item.parent, indent + 1, item.slot)
	}

	indentation := strings.repeat("  ", indent)
	strings.write_string(builder, strings.concatenate({indentation, "</", tag, ">\n"}))
}

// atom_context is what the atomic inlines of text resolve against, parent being the text's.
atom_context :: proc(text: ^Text, parent: Parent_Context) -> Parent_Context {
	atom_context := parent
	atom_context.inherit.typo = text.typography
	atom_context.inherit.transform = text.transform
	atom_context.layout = .Column
	atom_context.align = .Start
	atom_context.flow = true
	atom_context.inline = true
	atom_context.grid = nil
	return atom_context
}

// atom_text is text with each OBJECT_CHAR replaced by the HTML of its atom, in order.
atom_text :: proc(text: string, atoms: []string, next: ^int) -> string {
	if !strings.contains(text, OBJECT_STRING) do return escape_text(text)

	builder := strings.builder_make()
	rest := text
	for {
		at := strings.index(rest, OBJECT_STRING)
		if at < 0 do break

		strings.write_string(&builder, escape_text(rest[:at]))
		if next^ < len(atoms) do strings.write_string(&builder, atoms[next^])
		next^ += 1
		rest = rest[at + len(OBJECT_STRING):]
	}
	strings.write_string(&builder, escape_text(rest))

	return strings.to_string(builder)
}

// rich_text is a text's content as inline HTML; atoms are the HTML of its children.
// link is for all of the text, when the element written around it isn't one.
rich_text :: proc(text: ^Text, atoms: []string = nil, link := "") -> string {
	next := 0
	if len(text.spans) == 0 {
		content := atom_text(text.text, atoms, &next)
		if link == "" do return content

		return strings.concatenate({`<a href="`, escape_attr(link), `">`, content, "</a>"})
	}

	builder := strings.builder_make()
	open := 0
	for span in text.spans {
		boxes_change(&builder, text, open, span.box, link)
		open = span.box

		format := span
		inner_link := link
		if span.box != 0 {
			format = span_inside(text, span)
			inner_link = ""
		}
		decls := span_decls(format, text_base(text))

		span_link := format.link
		if span_link == "" do span_link = inner_link

		content := atom_text(span.text, atoms, &next)
		if len(decls) == 0 && span_link == "" {
			strings.write_string(&builder, content)
			continue
		}

		tag := span_tag_write(&builder, decls[:], span_link)
		strings.write_string(&builder, strings.concatenate({content, "</", tag, ">"}))
	}
	boxes_change(&builder, text, open, 0, link)

	return strings.to_string(builder)
}

// span_tag_write opens the element of a run or an inline box, and is its tag.
@(private = "file")
span_tag_write :: proc(builder: ^strings.Builder, decls: []Decl, link: string) -> string {
	tag := "span"
	href := ""
	if link != "" {
		tag = "a"
		href = strings.concatenate({` href="`, escape_attr(link), `"`})
	}

	style := ""
	if len(decls) > 0 {
		style = strings.concatenate({` style="`, escape_attr(style_attr(decls)), `"`})
	}
	strings.write_string(builder, strings.concatenate({"<", tag, href, style, ">"}))

	return tag
}

// boxes_change closes the inline boxes around a run in the box from that the next one, in the box
// to, isn't in, and opens those only the next one is in. link is for all of the text.
@(private = "file")
boxes_change :: proc(builder: ^strings.Builder, text: ^Text, from, to: int, link: string) {
	box := from
	for box != 0 && !box_holds(text, box, to) {
		tag := "span"
		if box_link(text, box, link) != "" do tag = "a"
		strings.write_string(builder, strings.concatenate({"</", tag, ">"}))
		box = text.boxes[box - 1].parent
	}

	opened: [dynamic]int
	for inner := to; inner != box; inner = text.boxes[inner - 1].parent {
		append(&opened, inner)
	}
	#reverse for inner in opened {
		span_box := text.boxes[inner - 1]
		format := span_box.format
		if span_box.parent != 0 {
			format.box = span_box.parent
			format = span_inside(text, format)
		}

		decls := span_decls(format, text_base(text))
		append(&decls, ..paint_css(span_box.paint)[:])
		padding := span_box.padding - inside_stroke(span_box.paint)
		add_padding(&decls, padding, {})
		if span_box.margin_left != 0 {
			append(&decls, Decl{"margin-left", css_px(span_box.margin_left)})
		}
		if span_box.margin_right != 0 {
			append(&decls, Decl{"margin-right", css_px(span_box.margin_right)})
		}
		span_tag_write(builder, decls[:], box_link(text, inner, link))
	}
}

// box_link is the link an inline box of text is written with: its own when the box around it has
// another, link being for all of the text.
@(private = "file")
box_link :: proc(text: ^Text, box: int, link: string) -> string {
	span_box := text.boxes[box - 1]
	if span_box.parent == 0 {
		if span_box.format.link == "" do return link

		return span_box.format.link
	}

	if span_box.format.link == text.boxes[span_box.parent - 1].format.link do return ""

	return span_box.format.link
}

// box_holds reports the inline box outer of text being inner or around it.
@(private = "file")
box_holds :: proc(text: ^Text, outer, inner: int) -> bool {
	for box := inner; box != 0; box = text.boxes[box - 1].parent {
		if box == outer do return true
	}

	return false
}

// span_inside is the format of a run in an inline box as written inside the box's element, which
// passes its own format down.
@(private = "file")
span_inside :: proc(text: ^Text, span: Span) -> Span {
	outer := text.boxes[span.box - 1].format
	base := text_base(text)
	inside := span_for("", span_typography(base, span), span_typography(base, outer))
	inside.line_height = nil
	if span.line_height != outer.line_height {
		inside.line_height = span.line_height.? or_else line_height_of(base)
	}
	shift := span.shift.? or_else 0
	outer_shift := outer.shift.? or_else 0
	if shift != outer_shift do inside.shift = round2(shift - outer_shift)
	if span.align != outer.align do inside.align = span.align
	if span.link != outer.link do inside.link = span.link

	return inside
}

// span_typography is base with a span's format on it.
@(private = "file")
span_typography :: proc(base: Typography, span: Span) -> Typography {
	formatted := Text {
		typography = base,
	}
	apply_span_format(&formatted, span)

	return formatted.typography
}

// span_decls is the style that gives a run its format inside an element styled as base.
@(private = "file")
span_decls :: proc(span: Span, base: Typography) -> [dynamic]Decl {
	decls: [dynamic]Decl
	if font_family, ok := span.font_family.?; ok {
		append(&decls, Decl{"font-family", quote_family(font_family)})
	}
	if font_weight, ok := span.font_weight.?; ok {
		append(&decls, Decl{"font-weight", fmt.aprintf("%d", font_weight)})
	}
	if italic, ok := span.italic.?; ok {
		font_style := "normal"
		if italic do font_style = "italic"
		append(&decls, Decl{"font-style", font_style})
	}
	if color, ok := span.color.?; ok {
		append(&decls, Decl{"color", color_css(color)})
	}
	if decoration, ok := span.decoration.?; ok {
		decoration_decls(&decls, decoration)
	}
	if font_features, ok := span.font_features.?; ok {
		for decl in features_css(font_features, base.font_features) {
			append(&decls, decl)
		}
	}
	if font_size, ok := span.font_size.?; ok {
		append(&decls, Decl{"font-size", css_px(font_size)})
	}
	if line_height, ok := span.line_height.?; ok {
		value := line_height_css(line_height.value)
		if line_height.px do value = css_px(line_height.value)
		append(&decls, Decl{"line-height", value})
	}
	if letter_spacing, ok := span.letter_spacing.?; ok {
		append(&decls, Decl{"letter-spacing", css_px(letter_spacing)})
	}
	if word_spacing, ok := span.word_spacing.?; ok {
		append(&decls, Decl{"word-spacing", css_px(word_spacing)})
	}
	if shadows, ok := span.shadows.?; ok {
		append(&decls, Decl{"text-shadow", text_shadows_css(shadows)})
	}
	if stroke, ok := span.stroke.?; ok {
		append(&decls, Decl{"-webkit-text-stroke", text_stroke_css(stroke)})
	}
	if weight_axis, ok := span.weight_axis.?; ok {
		append(&decls, Decl{"font-variation-settings", weight_axis_css(weight_axis)})
	}
	if shift, ok := span.shift.?; ok {
		append(&decls, Decl{"vertical-align", css_px(shift)})
	}
	if align, ok := span.align.?; ok {
		append(&decls, Decl{"vertical-align", INLINE_ALIGN_NAMES[align]})
	}

	return decls
}

escape_attr :: proc(value: string) -> string {
	if !strings.contains_any(value, `&"`) {
		return value
	}

	builder := strings.builder_make()
	for i in 0 ..< len(value) {
		switch value[i] {
		case '&':
			strings.write_string(&builder, "&amp;")
		case '"':
			strings.write_string(&builder, "&quot;")
		case:
			strings.write_byte(&builder, value[i])
		}
	}

	return strings.to_string(builder)
}

// escape_text is Go's html.EscapeString, with line breaks as <br>.
escape_text :: proc(text: string) -> string {
	builder := strings.builder_make()
	for i in 0 ..< len(text) {
		switch text[i] {
		case '&':
			strings.write_string(&builder, "&amp;")
		case '\'':
			strings.write_string(&builder, "&#39;")
		case '<':
			strings.write_string(&builder, "&lt;")
		case '>':
			strings.write_string(&builder, "&gt;")
		case '"':
			strings.write_string(&builder, "&#34;")
		case '\n':
			strings.write_string(&builder, "<br>")
		case:
			strings.write_byte(&builder, text[i])
		}
	}

	return strings.to_string(builder)
}

style_attr :: proc(decls: []Decl) -> string {
	parts := make([]string, len(decls))
	for decl, i in decls {
		parts[i] = strings.concatenate({decl.prop, ": ", decl.value})
	}

	return strings.join(parts, "; ")
}

flex_css :: proc(base: Base, grow: f64) -> string {
	shrink := base.shrink.? or_else 1
	basis, has_basis := base.basis.?
	if !has_basis && shrink == 1 do return css_format_number(grow)

	basis_css := "0"
	if has_basis {
		basis_css = "auto"
		if base.basis_min do basis_css = "min-content"
		if basis.mode != .Hug do basis_css = side_css(basis.px, base.percents.basis)
	}

	return strings.join({css_format_number(grow), css_format_number(shrink), basis_css}, " ")
}

// grow_of is a fill's weight against its siblings that fill.
grow_of :: proc(node: Node) -> f64 {
	if grow := base_of(node).grow; grow > 0 {
		return grow
	}

	return 1
}

@(private = "file")
add_decl :: proc(decls: ^[dynamic]Decl, prop, value: string) {
	append(decls, Decl{prop, value})
}

// css_of is a node's inline style in the HTML subset, relative to its parent's context.
css_of :: proc(node: Node, parent: Parent_Context) -> [dynamic]Decl {
	decls: [dynamic]Decl

	box, is_box := node.(^Box)
	switch {
	case is_box && box.table == .Table && parent.inline:
		add_decl(&decls, "display", "inline-table")
	case is_box && box.table != .None:
	// The tag of a table part carries its display.
	case is_box && box.marker != nil && block_item(box):
	// An <li> is a list item, which any other display would end.
	case is_box && parent.inline && box.inline_block && block_item(box):
		add_decl(&decls, "display", "inline-block")
	case is_box && parent.inline && box.layout == .Grid:
		add_decl(&decls, "display", "inline-grid")
	case is_box && parent.inline:
		add_decl(&decls, "display", "inline-flex")
		flex_direction_css(&decls, box)
	case is_box && box.layout == .Grid:
		add_decl(&decls, "display", "grid")
	case is_box:
		add_decl(&decls, "display", "flex")
		flex_direction_css(&decls, box)
	}

	for decl in base_css(node, parent) {
		append(&decls, decl)
	}

	switch layer in node {
	case ^Box:
		if layer.table == .Table {
			table_css(&decls, layer)
		} else if layer.layout == .Grid {
			for decl in grid_css(layer) {
				append(&decls, decl)
			}
		}
		if layer.table != .Table do gap_css(&decls, layer)
		if align, ok := layer.grid.align_content.?; ok && layer.wrap {
			add_decl(&decls, "align-content", safe_css(layer.safe_content, justify_css(align)))
		}

		border := inside_stroke(layer.paint)
		padding: Sides
		for i in 0 ..< 4 {
			padding[i] = max(layer.padding[i] - border[i], 0)
		}
		add_padding(&decls, padding, layer.percents.padding)
		if layer.table == .Cell {
			add_decl(&decls, "vertical-align", VALIGN_NAMES[layer.cell.valign])
		}

		switch {
		case layer.table != .None:
		case layer.align == .Stretch:
		case layer.layout == .Grid:
			value := safe_css(layer.safe_align, grid_align_css(layer.align))
			add_decl(&decls, "align-items", value)
		case:
			value := safe_css(layer.safe_align, align_css(layer.align))
			add_decl(&decls, "align-items", value)
		}

		if layer.justify != .Start && layer.table == .None {
			value := safe_css(layer.safe_justify, justify_css(layer.justify))
			add_decl(&decls, "justify-content", value)
		}
		for decl in paint_css(layer.paint) {
			append(&decls, decl)
		}

		// Absolute children are placed against their box; in a browser that takes this.
		if layer.positioning == .Static {
			for child in layer.children {
				if base_of(child).positioning == .Absolute {
					add_decl(&decls, "position", "relative")
					break
				}
			}
		}

		switch {
		case layer.clip_x:
			add_decl(&decls, "overflow-x", "clip")
		case layer.clip_y:
			add_decl(&decls, "overflow-y", "clip")
		case layer.clip_only:
			add_decl(&decls, "overflow", "clip")
		case layer.clip:
			add_decl(&decls, "overflow", "hidden")
		}

		for decl in text_style_css(layer.text_style, parent.inherit.typo.font_features) {
			append(&decls, decl)
		}

	case ^Rect:
		// An <hr> has browser margins and an inset border the rect does not.
		if layer.margin == {} {
			add_decl(&decls, "margin", "0")
		}

		add_decl(&decls, "border", "0")
		for decl in paint_css(layer.paint) {
			append(&decls, decl)
		}

	case ^Text:
		if parent.inline do add_decl(&decls, "display", "inline-block")
		for decl in typography_css(layer.typography, layer.own, parent.inherit) {
			append(&decls, decl)
		}

		if layer.transform != parent.inherit.transform || .Transform in layer.own {
			add_decl(&decls, "text-transform", TRANSFORM_NAMES[layer.transform])
		}

		switch {
		case layer.max_lines == 1:
			add_decl(&decls, "white-space", "nowrap")
			add_decl(&decls, "overflow", "hidden")
			add_decl(&decls, "text-overflow", "ellipsis")

		case layer.max_lines > 1:
			// Browsers clamp only a vertical -webkit-box.
			add_decl(&decls, "display", "-webkit-box")
			add_decl(&decls, "-webkit-box-orient", "vertical")
			add_decl(&decls, "overflow", "hidden")
			add_decl(&decls, "-webkit-line-clamp", fmt.aprintf("%d", layer.max_lines))
		}

		if layer.max_lines != 1 {
			if needs_pre_wrap(plain_text(layer)) {
				add_decl(&decls, "white-space", "pre-wrap")
			} else if layer.no_wrap {
				add_decl(&decls, "white-space", "nowrap")
			}
		}

	case ^Image:
		if layer.fit != image_default_fit(layer) {
			add_decl(&decls, "object-fit", FIT_NAMES[layer.fit])
		}
		if layer.position != POSITION_CENTER || layer.offset != {} {
			position := background_position_css(layer.position, layer.offset)
			add_decl(&decls, "object-position", position)
		}
		border := inside_stroke(layer.paint)
		padding: Sides
		for i in 0 ..< 4 {
			padding[i] = max(layer.padding[i] - border[i], 0)
		}
		add_padding(&decls, padding, layer.percents.padding)
		for decl in paint_css(layer.paint) {
			append(&decls, decl)
		}

	case ^SVG:
		if layer.color != parent.inherit.typo.color || layer.own_color {
			add_decl(&decls, "color", color_css(layer.color))
		}
		border := inside_stroke(layer.paint)
		padding: Sides
		for i in 0 ..< 4 {
			padding[i] = max(layer.padding[i] - border[i], 0)
		}
		add_padding(&decls, padding, layer.percents.padding)
		for decl in paint_css(layer.paint) {
			append(&decls, decl)
		}

	case ^Instance:
		// On the axis its parent stretches it, fit-content also aligns it.
		hugs := "auto"
		if layer.align_self != nil || layer.justify_self != nil do hugs = "fit-content"
		if layer.sized_w && layer.w.mode == .Hug && !layer.min_content_w && !layer.max_content_w {
			add_decl(&decls, "width", hugs)
		}
		if layer.sized_h && layer.h.mode == .Hug {
			add_decl(&decls, "height", hugs)
		}

		for prop in sorted_keys(layer.css) {
			value := layer.css[prop]
			if value != "" do add_decl(&decls, prop, value)
		}
	}

	return decls
}

root_id_of :: proc(id: string) -> string {
	file_id, _, err := parse_node_id(id)
	if err != "" do return ""

	return root_id(file_id)
}

needs_pre_wrap :: proc(text: string) -> bool {
	return(
		strings.has_prefix(text, " ") ||
		strings.has_suffix(text, " ") ||
		strings.contains(text, "  ") ||
		strings.contains(text, "\t") ||
		strings.contains(text, " \n") ||
		strings.contains(text, "\n ") \
	)
}

flex_direction_css :: proc(decls: ^[dynamic]Decl, box: ^Box) {
	direction := "row" if box.layout == .Row else "column"
	if box.reversed do direction = strings.concatenate({direction, "-reverse"})
	if direction != "row" do add_decl(decls, "flex-direction", direction)

	if box.wrap do add_decl(decls, "flex-wrap", "wrap-reverse" if box.wrap_back else "wrap")
}

gap_css :: proc(decls: ^[dynamic]Decl, box: ^Box) {
	// A column's gap is the one between its rows.
	gaps := [2]f64{box.gap, box.gap}
	if across, ok := box.grid.row_gap.?; ok && (box.wrap || box.layout == .Grid) {
		gaps[1 if box.layout == .Column else 0] = across
	}
	if gaps == {} && box.percents.gap == {} do return

	row := side_css(gaps[0], box.percents.gap[0])
	column := side_css(gaps[1], box.percents.gap[1])
	value := row
	if row != column do value = strings.concatenate({row, " ", column})
	add_decl(decls, "gap", value)
}

safe_css :: proc(safe: bool, value: string) -> string {
	return strings.concatenate({"safe ", value}) if safe else value
}

CONTENT_SIZE_NAMES := [Content_Size]string {
	.None        = "auto",
	.Min_Content = "min-content",
	.Max_Content = "max-content",
	.Fit_Content = "fit-content",
}

// limited_css is a percentage with what min(), max() or clamp() keep it between.
limited_css :: proc(size: Size, percent: string) -> string {
	switch {
	case size.lo > 0 && size.hi > 0:
		parts := []string{"clamp(", css_px(size.lo), ", ", percent, ", ", css_px(size.hi), ")"}
		return strings.concatenate(parts)
	case size.lo > 0:
		return strings.concatenate({"max(", percent, ", ", css_px(size.lo), ")"})
	case size.hi > 0:
		return strings.concatenate({"min(", percent, ", ", css_px(size.hi), ")"})
	}

	return percent
}

// side_css is a length of px plus a percentage.
side_css :: proc(px, percent: f64) -> string {
	return calc_css({value = px, px = true, percent = percent})
}

percent_sides_css :: proc(px, percents: Sides) -> [4]string {
	sides: [4]string
	for &side, i in sides do side = side_css(px[i], percents[i])

	return sides
}

add_padding :: proc(decls: ^[dynamic]Decl, padding, percents: Sides) {
	switch {
	case percents != {}:
		sides := percent_sides_css(padding, percents)
		add_decl(decls, "padding", strings.join(sides[:], " "))
	case padding != {}:
		add_decl(decls, "padding", box_value(padding))
	}
}

// base_css is placement and size.
base_css :: proc(node: Node, parent: Parent_Context) -> [dynamic]Decl {
	base := base_of(node)
	decls: [dynamic]Decl

	if base.positioning != .Static {
		add_decl(&decls, "position", POSITION_NAMES[base.positioning])

		border: Sides
		if base.positioning == .Absolute do border = parent.border

		Offset :: struct {
			prop:  string,
			value: Maybe(f64),
			side:  int,
		}

		offsets := []Offset {
			{"left", base.x, 3},
			{"top", base.y, 0},
			{"right", base.right, 1},
			{"bottom", base.bottom, 2},
		}
		for offset in offsets {
			if value, ok := offset.value.?; ok {
				px := value - border[offset.side]
				add_decl(&decls, offset.prop, side_css(px, base.percents.inset[offset.side]))
			}
		}
	}

	width_is_main := parent.layout != .Column
	in_flex :=
		!out_of_flow(base.positioning) &&
		parent.layout != .None &&
		parent.layout != .Grid &&
		parent.layout != .Table

	Side :: struct {
		prop: string,
		size: Size,
		main: bool,
	}

	sides := []Side{{"width", base.w, width_is_main}, {"height", base.h, !width_is_main}}
	for side in sides {
		switch side.size.mode {
		case .Fixed:
			add_decl(&decls, side.prop, css_px(side.size.px))

		case .Fill:
			if side.main && in_flex {
				add_decl(&decls, "flex", flex_css(base^, grow_of(node)))
				if side.size.px > 0 do add_decl(&decls, side.prop, css_px(side.size.px))
			} else {
				add_decl(&decls, side.prop, "100%")
			}

		case .Percent:
			size := Calc_Value {
				value   = side.size.offset,
				px      = true,
				percent = side.size.percent,
			}
			add_decl(&decls, side.prop, limited_css(side.size, calc_css(size)))

		case .Hug:
			if side.prop == "width" && base.min_content_w do add_decl(&decls, "width", "min-content")
			if side.prop == "width" && base.max_content_w do add_decl(&decls, "width", "max-content")
		}
	}

	if base.text_trim != {} {
		trim := "trim-both"
		if base.text_trim[1] == .None do trim = "trim-start"
		if base.text_trim[0] == .None do trim = "trim-end"
		above := TEXT_EDGE_NAMES[max(base.text_trim[0], Text_Edge.Text)]
		below := TEXT_EDGE_NAMES[max(base.text_trim[1], Text_Edge.Text)]
		add_decl(&decls, "text-box", strings.concatenate({trim, " ", above, " ", below}))
	}

	limit_props := [4]string{"min-width", "max-width", "min-height", "max-height"}
	for content, i in base.content_limits {
		if content != .None do add_decl(&decls, limit_props[i], CONTENT_SIZE_NAMES[content])
	}

	is_root := parent.layout == .None && !out_of_flow(base.positioning)
	flexes := in_flex || is_root
	if shrink, ok := base.shrink.?; ok && flexes && base.w.mode != .Fill && base.h.mode != .Fill {
		add_decl(&decls, "flex-shrink", css_format_number(shrink))
	}
	if basis, ok := base.basis.?; ok && in_flex && base.w.mode != .Fill && base.h.mode != .Fill {
		basis_css := side_css(basis.px, base.percents.basis)
		if basis.mode == .Hug do basis_css = "content"
		if base.basis_min do basis_css = "min-content"
		add_decl(&decls, "flex-basis", basis_css)
	}

	if base.aspect > 0 {
		ratio := css_format_number(round4(base.aspect))
		if base.aspect_inner do ratio = strings.concatenate({"auto ", ratio})
		add_decl(&decls, "aspect-ratio", ratio)
	}

	Limit :: struct {
		prop:    string,
		value:   Maybe(f64),
		percent: f64,
	}

	limits := []Limit {
		{"min-width", base.min_w, 0},
		{"max-width", base.max_w, 0},
		{"min-height", base.min_h, base.percents.min_h},
		{"max-height", base.max_h, base.percents.max_h},
	}
	for limit in limits {
		if value, ok := limit.value.?; ok {
			add_decl(&decls, limit.prop, side_css(value, limit.percent))
		}
	}
	if base.min_w_pct > 0 {
		min_w := Calc_Value {
			value   = base.min_w_offset,
			px      = true,
			percent = base.min_w_pct * 100,
		}
		add_decl(&decls, "min-width", calc_css(min_w))
	}
	if base.max_w_pct > 0 {
		max_w := Calc_Value {
			value   = base.max_w_offset,
			px      = true,
			percent = base.max_w_pct * 100,
		}
		add_decl(&decls, "max-width", calc_css(max_w))
	}

	if align, ok := base.align_self.?; ok {
		align_self: string
		if parent.layout == .Grid {
			align_self = grid_align_css(align)
		} else {
			align_self = align_css(align)
		}

		add_decl(&decls, "align-self", safe_css(base.safe_align_self, align_self))
	}

	if align, ok := base.valign.align.?; ok {
		add_decl(&decls, "vertical-align", INLINE_ALIGN_NAMES[align])
	} else if base.valign.shift != 0 {
		add_decl(&decls, "vertical-align", css_px(base.valign.shift))
	}

	if opacity, ok := base.opacity.?; ok {
		add_decl(&decls, "opacity", css_format_number(opacity))
	}
	effects_css(&decls, base.effects)
	if base.percents.margin != {} {
		sides := percent_sides_css(base.margin.px, base.percents.margin)
		for auto, side in base.margin.auto {
			if auto do sides[side] = "auto"
		}
		add_decl(&decls, "margin", strings.join(sides[:], " "))
	} else if base.margin != {} {
		add_decl(&decls, "margin", margin_value(base.margin))
	}
	if z_index, ok := base.z.?; ok {
		add_decl(&decls, "z-index", fmt.aprintf("%d", z_index))
	}

	// The frame's root is the page, a stacking context in the renderer: say so to browsers when
	// it matters, as it does under negative z-index children.
	is_frame_root := base.id == root_id_of(base.id)
	if base.isolate || (is_frame_root && under_content(node)) {
		add_decl(&decls, "isolation", "isolate")
	}
	if base.marker != nil {
		add_decl(&decls, "list-style-type", MARKER_NAMES[base.marker.kind])
	}
	if len(base.transforms) > 0 {
		add_decl(&decls, "transform", transform_css(base.transforms[:]))
	}
	if origin, ok := base.origin.?; ok {
		add_decl(&decls, "transform-origin", origin_css(origin))
	}
	if base.perspective > 0 {
		add_decl(&decls, "perspective", css_px(base.perspective))
	}
	if origin, ok := base.perspective_origin.?; ok {
		add_decl(&decls, "perspective-origin", origin_css(origin))
	}
	if base.backface_hidden do add_decl(&decls, "backface-visibility", "hidden")
	if base.invisible != parent.inherit.invisible {
		add_decl(&decls, "visibility", "hidden" if base.invisible else "visible")
	}

	if parent.layout == .Grid && !out_of_flow(base.positioning) {
		if column := grid_place_css(base.grid_column); column != "" {
			add_decl(&decls, "grid-column", column)
		}
		if row := grid_place_css(base.grid_row); row != "" {
			add_decl(&decls, "grid-row", row)
		}
		if align, ok := base.justify_self.?; ok {
			value := safe_css(base.safe_justify_self, grid_align_css(align))
			add_decl(&decls, "justify-self", value)
		}
	}

	return decls
}

VALIGN_NAMES := [Valign]string {
	.Top      = "top",
	.Middle   = "middle",
	.Bottom   = "bottom",
	.Baseline = "baseline",
}

// table_css writes what a table sets beyond its tag: its spacing or collapsing, and fixed layout.
table_css :: proc(decls: ^[dynamic]Decl, table: ^Box) {
	if table.collapse {
		add_decl(decls, "border-collapse", "collapse")
	} else if table.spacing != {2, 2} {
		spacing := strings.concatenate({css_px(table.spacing[0]), " ", css_px(table.spacing[1])})
		add_decl(decls, "border-spacing", spacing)
	}
	if table.fixed_layout do add_decl(decls, "table-layout", "fixed")
}

align_css :: proc(align: Align) -> string {
	switch align {
	case .Start:
		return "flex-start"
	case .Center:
		return "center"
	case .End:
		return "flex-end"
	case .Stretch:
		return "stretch"
	case .Baseline:
		return "baseline"
	}

	return "flex-start"
}

justify_css :: proc(justify: Justify) -> string {
	#partial switch justify {
	case .Start:
		return "flex-start"
	case .End:
		return "flex-end"
	}

	return JUSTIFY_NAMES[justify]
}

// box_value writes 1 to 4 CSS box values, shortest first.
box_value :: proc(sides: [4]f64) -> string {
	values := [4]string{css_px(sides[0]), css_px(sides[1]), css_px(sides[2]), css_px(sides[3])}
	return short_box(values)
}

margin_value :: proc(margin: Margin) -> string {
	values: [4]string
	for i in 0 ..< 4 {
		if margin.auto[i] {
			values[i] = "auto"
		} else {
			values[i] = css_px(margin.px[i])
		}
	}

	return short_box(values)
}

short_box :: proc(values: [4]string) -> string {
	switch {
	case values[0] == values[1] && values[1] == values[2] && values[2] == values[3]:
		return values[0]
	case values[0] == values[2] && values[1] == values[3]:
		return strings.concatenate({values[0], " ", values[1]})
	case values[1] == values[3]:
		return strings.concatenate({values[0], " ", values[1], " ", values[2]})
	}

	return strings.concatenate({values[0], " ", values[1], " ", values[2], " ", values[3]})
}

paint_css :: proc(paint: Paint) -> [dynamic]Decl {
	decls: [dynamic]Decl

	if solid, is_solid := paint.fill.(Solid); is_solid {
		add_decl(&decls, "background-color", color_css(solid.color))
	} else if paint.fill != nil {
		if paint.under.a > 0 {
			add_decl(&decls, "background-color", color_css(paint.under))
		}

		images, sizes, positions, repeats: [dynamic]string
		tiled := false
		for fill in ([]Fill{paint.fill}) {
			fill_layer_css(fill, &images, &sizes, &positions, &repeats, &tiled)
		}
		for fill in paint.layers {
			fill_layer_css(fill, &images, &sizes, &positions, &repeats, &tiled)
		}
		// The colour is drawn inside the last layer's box, which can be one with no image.
		last_clip := paint.fill_clips[min(len(paint.layers), MAX_FILLS - 1)]
		if paint.under.a > 0 && last_clip != paint.bg_clip {
			append(&images, "none")
			append(&sizes, "auto")
			append(&positions, "0% 0%")
			append(&repeats, "repeat")
		}

		add_decl(&decls, "background-image", strings.join(images[:], ", "))
		if tiled {
			add_decl(&decls, "background-size", strings.join(sizes[:], ", "))
			add_decl(&decls, "background-position", strings.join(positions[:], ", "))
			add_decl(&decls, "background-repeat", strings.join(repeats[:], ", "))
		}
	}

	if stroke, ok := paint.stroke.?; ok {
		widths := stroke.width
		uniform := widths[0] == widths[1] && widths[1] == widths[2] && widths[2] == widths[3]
		color := color_css(stroke.color)
		style := STROKE_STYLES[stroke.style]

		switch {
		case uniform && stroke.align != .Inside:
			outline := strings.concatenate({css_px(widths[0]), " ", style, " ", color})
			add_decl(&decls, "outline", outline)
			if stroke.align == .Center {
				add_decl(&decls, "outline-offset", css_px(-widths[0] / 2))
			}

		case uniform && stroke.side_colors == nil && stroke.side_styles == nil:
			border := strings.concatenate({css_px(widths[0]), " ", style, " ", color})
			add_decl(&decls, "border", border)

		case:
			for side, i in SIDES {
				if widths[i] > 0 {
					prop := strings.concatenate({"border-", side})
					side_color := color_css(stroke_side_color(stroke, i))
					side_style := style
					if styles, ok := stroke.side_styles.?; ok {
						side_style = STROKE_STYLES[styles[i]]
					}
					border := strings.concatenate(
						{css_px(widths[i]), " ", side_style, " ", side_color},
					)
					add_decl(&decls, prop, border)
				}
			}
		}
	}

	if paint.radius_pct != {} || paint.radius_pct_y != {} {
		across, down: [4]string
		for i in 0 ..< 4 {
			across[i] = side_css(paint.radius[i], paint.radius_pct[i])
			down[i] = across[i]
			if paint.radius_y[i] != 0 || paint.radius_pct_y[i] != 0 {
				down[i] = side_css(paint.radius_y[i], paint.radius_pct_y[i])
			}
		}
		value := strings.join(across[:], " ")
		if down != across {
			value = strings.concatenate({value, " / ", strings.join(down[:], " ")})
		}
		add_decl(&decls, "border-radius", value)
	} else if paint.radius != {} {
		value := radius_value(paint.radius)
		if paint.radius_y != {} {
			value = strings.concatenate({value, " / ", radius_value(paint.radius_y)})
		}
		add_decl(&decls, "border-radius", value)
	}
	CLIPS :: [Background_Clip]string {
		.Border_Box  = "border-box",
		.Padding_Box = "padding-box",
		.Content_Box = "content-box",
	}
	ORIGINS :: [Background_Origin]string {
		.Border_Box  = "border-box",
		.Padding_Box = "padding-box",
		.Content_Box = "content-box",
	}
	clip_names := CLIPS
	origin_names := ORIGINS
	fill_count := 1 + min(len(paint.layers), MAX_FILLS - 1)
	color_alone := false
	if _, is_solid := paint.fill.(Solid); is_solid || paint.fill == nil do color_alone = true
	clips, origins: [dynamic]string
	same_clips := true
	same_origins := true
	for i in 0 ..< fill_count {
		append(&clips, clip_names[paint.fill_clips[i]])
		append(&origins, origin_names[paint.fill_origins[i]])
		if paint.fill_clips[i] != paint.bg_clip do same_clips = false
		if paint.fill_origins[i] != paint.fill_origins[0] do same_origins = false
	}
	switch {
	case paint.text_clip:
		add_decl(&decls, "background-clip", "text")
	case !color_alone && !same_clips:
		if paint.under.a > 0 && paint.fill_clips[fill_count - 1] != paint.bg_clip {
			append(&clips, clip_names[paint.bg_clip])
		}
		add_decl(&decls, "background-clip", strings.join(clips[:], ", "))
	case paint.bg_clip != .Border_Box:
		add_decl(&decls, "background-clip", clip_names[paint.bg_clip])
	}
	if !color_alone {
		if !same_origins {
			add_decl(&decls, "background-origin", strings.join(origins[:], ", "))
		} else if paint.fill_origins[0] != .Padding_Box {
			add_decl(&decls, "background-origin", origins[0])
		}
	}
	if outline, ok := paint.outline.?; ok {
		value := strings.concatenate(
			{
				css_px(outline.width),
				" ",
				STROKE_STYLES[outline.style],
				" ",
				color_css(outline.color),
			},
		)
		add_decl(&decls, "outline", value)
		if outline.offset != 0 do add_decl(&decls, "outline-offset", css_px(outline.offset))
	}
	if len(paint.shadows) > 0 {
		add_decl(&decls, "box-shadow", shadows_css(paint.shadows[:]))
	}

	return decls
}

// shadows_css writes shadows as a box-shadow value.
shadows_css :: proc(shadows: []Shadow) -> string {
	parts := make([]string, len(shadows))
	for shadow, i in shadows {
		parts[i] = strings.concatenate(
			{
				css_px(shadow.x),
				" ",
				css_px(shadow.y),
				" ",
				css_px(shadow.blur),
				" ",
				css_px(shadow.spread),
				" ",
				color_css(shadow.color),
			},
		)
		if shadow.inset {
			parts[i] = strings.concatenate({"inset ", parts[i]})
		}
	}

	return strings.join(parts, ", ")
}

radius_value :: proc(corners: Corners) -> string {
	uniform := corners[0] == corners[1] && corners[1] == corners[2] && corners[2] == corners[3]
	if uniform do return css_px(corners[0])

	return strings.concatenate(
		{
			css_px(corners[0]),
			" ",
			css_px(corners[1]),
			" ",
			css_px(corners[2]),
			" ",
			css_px(corners[3]),
		},
	)
}

// fill_layer_css writes one background layer's image, size, position and repeat; tiled is set
// once any layer needs more than its image.
fill_layer_css :: proc(
	fill: Fill,
	images, sizes, positions, repeats: ^[dynamic]string,
	tiled: ^bool,
) {
	repeat_css :: proc(repeat: [2]bool) -> string {
		switch repeat {
		case {false, false}:
			return "no-repeat"
		case {true, false}:
			return "repeat-x"
		case {false, true}:
			return "repeat-y"
		}
		return "repeat"
	}

	size_css :: proc(size: [2]f64, pct: [2]bool) -> string {
		parts: [2]string
		for axis in 0 ..< 2 {
			switch {
			case pct[axis]:
				parts[axis] = css_percent(size[axis] * 100)
			case size[axis] > 0:
				parts[axis] = css_px(size[axis])
			case:
				parts[axis] = "auto"
			}
		}
		return strings.concatenate({parts[0], " ", parts[1]})
	}

	#partial switch layer in fill {
	case Gradient:
		append(images, gradient_css(layer))
		size := "auto"
		if layer.tile.sized do size = size_css(layer.tile.size, layer.tile.size_pct)
		append(sizes, size)
		position := at_css(layer.tile.position)
		if layer.tile.offset != {} {
			fraction: Position
			offset := layer.tile.offset
			for axis in 0 ..< 2 {
				at := layer.tile.position[axis]
				if at.percent {
					fraction[axis] = at.value / 100
				} else {
					offset[axis] = at.value
				}
			}
			position = background_position_css(fraction, offset)
		}
		append(positions, position)
		append(repeats, repeat_css(layer.tile.repeat))
		if layer.tile.sized ||
		   layer.tile.repeat != {true, true} ||
		   layer.tile.position != {{0, true}, {0, true}} {
			tiled^ = true
		}

	case Image_Fill:
		append(images, strings.concatenate({"url(", quote_css(layer.src), ")"}))
		size := "cover"
		switch {
		case layer.sized:
			size = size_css(layer.size, layer.size_pct)
		case layer.fit == .Contain:
			size = "contain"
		case layer.fit == .Fill:
			size = "100% 100%"
		}
		append(sizes, size)
		append(positions, background_position_css(layer.position, layer.offset))
		append(repeats, repeat_css(layer.repeat))
		tiled^ = true
	}
}

at_css :: proc(at: [2]Length) -> string {
	return origin_css(at)
}

gradient_css :: proc(gradient: Gradient) -> string {
	parts: [dynamic]string

	prelude: string
	switch gradient.kind {
	case .Linear:
		switch gradient.corner {
		case {1, -1}:
			prelude = "to top right"
		case {1, 1}:
			prelude = "to bottom right"
		case {-1, 1}:
			prelude = "to bottom left"
		case {-1, -1}:
			prelude = "to top left"
		case:
			prelude = strings.concatenate({css_format_number(gradient.angle), "deg"})
		}
	case .Radial:
		words: [dynamic]string
		if gradient.circle do append(&words, "circle")
		switch gradient.extent {
		case .Farthest_Corner:
		case .Farthest_Side:
			append(&words, "farthest-side")
		case .Closest_Corner:
			append(&words, "closest-corner")
		case .Closest_Side:
			append(&words, "closest-side")
		case .Sized:
			append(&words, length_css(gradient.radius[0]))
			if !gradient.circle do append(&words, length_css(gradient.radius[1]))
		}
		append(&words, "at", at_css(gradient.at))
		prelude = strings.join(words[:], " ")
	case .Conic:
		prelude = strings.concatenate(
			{"from ", css_format_number(gradient.angle), "deg at ", at_css(gradient.at)},
		)
	}

	switch gradient.space {
	case .Srgb:
	case .Linear_Srgb:
		prelude = strings.concatenate({prelude, " in srgb-linear"})
	case .Oklab:
		prelude = strings.concatenate({prelude, " in oklab"})
	case .Oklch:
		prelude = strings.concatenate({prelude, " in oklch"})
	}
	append(&parts, prelude)

	for stop in gradient.stops {
		part := color_css(stop.color)
		if position, ok := stop.pos.?; ok {
			at: string
			switch {
			case stop.px:
				at = css_px(position)
			case gradient.kind == .Conic:
				at = strings.concatenate({css_format_number(round2(position * 360)), "deg"})
			case:
				at = css_percent(position * 100, context.temp_allocator)
			}
			part = strings.concatenate({part, " ", at})
			if stop.hint do part = at
		}

		append(&parts, part)
	}

	name: string
	switch gradient.kind {
	case .Linear:
		name = "linear-gradient("
	case .Radial:
		name = "radial-gradient("
	case .Conic:
		name = "conic-gradient("
	}
	if gradient.repeating do name = strings.concatenate({"repeating-", name})

	joined := strings.join(parts[:], ", ")
	return strings.concatenate({name, joined, ")"})
}

text_style_css :: proc(text_style: Text_Style, parent_features: Font_Features) -> [dynamic]Decl {
	decls: [dynamic]Decl

	if color, ok := text_style.color.?; ok {
		add_decl(&decls, "color", color_css(color))
	}
	if font_family, ok := text_style.font_family.?; ok {
		add_decl(&decls, "font-family", quote_family(font_family))
	}
	if font_size, ok := text_style.font_size.?; ok {
		add_decl(&decls, "font-size", css_px(font_size))
	}
	if font_weight, ok := text_style.font_weight.?; ok {
		add_decl(&decls, "font-weight", fmt.aprintf("%d", font_weight))
	}
	if italic, ok := text_style.italic.?; ok {
		font_style := "normal"
		if italic do font_style = "italic"
		add_decl(&decls, "font-style", font_style)
	}

	if line_height, ok := text_style.line_height.?; ok {
		switch {
		case line_height == {}:
			add_decl(&decls, "line-height", "normal")
		case line_height.px:
			add_decl(&decls, "line-height", css_px(line_height.value))
		case:
			add_decl(&decls, "line-height", css_format_float(round4(line_height.value)))
		}
	}

	if letter_spacing, ok := text_style.letter_spacing.?; ok {
		add_decl(&decls, "letter-spacing", css_px(letter_spacing))
	}
	if word_spacing, ok := text_style.word_spacing.?; ok {
		add_decl(&decls, "word-spacing", css_px(word_spacing))
	}
	if text_indent, ok := text_style.text_indent.?; ok {
		add_decl(&decls, "text-indent", indent_css(text_indent))
	}
	if text_align_last, ok := text_style.text_align_last.?; ok {
		add_decl(&decls, "text-align-last", TEXT_ALIGN_LAST_NAMES[text_align_last])
	}
	if text_align, ok := text_style.text_align.?; ok {
		add_decl(&decls, "text-align", TEXT_ALIGN_NAMES[text_align])
	}
	if decoration, ok := text_style.decoration.?; ok {
		decoration_decls(&decls, decoration)
	}
	if text_transform, ok := text_style.text_transform.?; ok {
		add_decl(&decls, "text-transform", TRANSFORM_NAMES[text_transform])
	}
	if wrap, ok := text_style.wrap.?; ok {
		wrap_css(&decls, wrap, {}, true)
	}
	if shadows, ok := text_style.shadows.?; ok {
		add_decl(&decls, "text-shadow", text_shadows_css(shadows))
	}
	if stroke, ok := text_style.stroke.?; ok {
		add_decl(&decls, "-webkit-text-stroke", text_stroke_css(stroke))
	}
	if weight_axis, ok := text_style.weight_axis.?; ok {
		add_decl(&decls, "font-variation-settings", weight_axis_css(weight_axis))
	}

	if font_features, ok := text_style.font_features.?; ok {
		features := features_css(font_features, parent_features)
		if len(features) == 0 do features = features_css(font_features, "")

		for decl in features {
			append(&decls, decl)
		}
	}

	return decls
}

text_stroke_css :: proc(stroke: Text_Stroke) -> string {
	color := "currentcolor"
	if own, ok := stroke.color.?; ok do color = color_css(own)

	return strings.concatenate({css_px(stroke.width), " ", color})
}

weight_axis_css :: proc(weight: int) -> string {
	if weight == 0 do return "normal"

	return fmt.aprintf("'wght' %d", weight)
}

indent_css :: proc(indent: Text_Indent) -> string {
	if indent.pct == 0 do return css_px(indent.px)
	if indent.px == 0 do return css_percent(indent.pct * 100)

	return fmt.aprintf("calc(%s + %s)", css_px(indent.px), css_percent(indent.pct * 100))
}

// wrap_css writes the parts of wrap that differ from the parent's, or all of them when owned.
wrap_css :: proc(decls: ^[dynamic]Decl, wrap, parent: Text_Wrap, own: bool) {
	if wrap.word_break != parent.word_break || own {
		add_decl(decls, "word-break", WORD_BREAK_NAMES[wrap.word_break])
	}
	if wrap.overflow_wrap != parent.overflow_wrap || own {
		add_decl(decls, "overflow-wrap", OVERFLOW_WRAP_NAMES[wrap.overflow_wrap])
	}
	if wrap.style != parent.style || own {
		add_decl(decls, "text-wrap-style", WRAP_STYLE_NAMES[wrap.style])
	}
}

// typography_css is what a text declares: what differs from what it inherits, and what it owns.
typography_css :: proc(
	typography: Typography,
	own: Text_Props,
	inherited: Inherited,
) -> [dynamic]Decl {
	decls: [dynamic]Decl

	parent := inherited.typo
	if typography.color != parent.color || .Color in own {
		add_decl(&decls, "color", color_css(typography.color))
	}
	if typography.font_family != parent.font_family || .Font_Family in own {
		add_decl(&decls, "font-family", quote_family(typography.font_family))
	}
	if typography.font_size != parent.font_size || .Font_Size in own {
		add_decl(&decls, "font-size", css_px(typography.font_size))
	}
	if typography.font_weight != parent.font_weight || .Font_Weight in own {
		add_decl(&decls, "font-weight", fmt.aprintf("%d", typography.font_weight))
	}
	if typography.italic != parent.italic || .Italic in own {
		font_style := "normal"
		if typography.italic do font_style = "italic"
		add_decl(&decls, "font-style", font_style)
	}

	inherited_line_height := line_height_multiple(inherited.line_height, typography.font_size)
	line_height_differs := round4(typography.line_height) != round4(inherited_line_height)
	if line_height_differs || .Line_Height in own {
		add_decl(&decls, "line-height", line_height_css(typography.line_height))
	}

	if typography.letter_spacing != parent.letter_spacing || .Letter_Spacing in own {
		add_decl(&decls, "letter-spacing", css_px(typography.letter_spacing))
	}
	if typography.word_spacing != parent.word_spacing || .Word_Spacing in own {
		add_decl(&decls, "word-spacing", css_px(typography.word_spacing))
	}
	if typography.text_indent != parent.text_indent || .Text_Indent in own {
		add_decl(&decls, "text-indent", indent_css(typography.text_indent))
	}
	if typography.text_align_last != parent.text_align_last || .Text_Align_Last in own {
		add_decl(&decls, "text-align-last", TEXT_ALIGN_LAST_NAMES[typography.text_align_last])
	}
	if typography.text_align != parent.text_align || .Text_Align in own {
		add_decl(&decls, "text-align", TEXT_ALIGN_NAMES[typography.text_align])
	}
	if typography.decoration != parent.decoration || .Decoration in own {
		decoration_decls(&decls, typography.decoration)
	}
	wrap_css(&decls, typography.wrap, parent.wrap, .Wrap in own)
	if typography.shadows != parent.shadows || .Shadows in own {
		add_decl(&decls, "text-shadow", text_shadows_css(typography.shadows))
	}
	if typography.stroke != parent.stroke || .Stroke in own {
		add_decl(&decls, "-webkit-text-stroke", text_stroke_css(typography.stroke))
	}
	if typography.weight_axis != parent.weight_axis || .Weight_Axis in own {
		add_decl(&decls, "font-variation-settings", weight_axis_css(typography.weight_axis))
	}

	features := features_css(typography.font_features, parent.font_features)
	if len(features) == 0 && .Font_Features in own {
		features = features_css(typography.font_features, "")
	}

	for decl in features {
		append(&decls, decl)
	}

	return decls
}

// under_content reports a descendant with negative z-index, which CSS paints under the box
// unless the box is a stacking context.
under_content :: proc(node: Node) -> bool {
	box := node.(^Box) or_return

	for child in box.children {
		z_index, has_z_index := base_of(child).z.?
		if (has_z_index && z_index < 0) || under_content(child) {
			return true
		}
	}

	return false
}

line_height_css :: proc(multiple: f64) -> string {
	if multiple == 0 do return "normal"

	return css_format_float(round4(multiple))
}

_ :: fmt
